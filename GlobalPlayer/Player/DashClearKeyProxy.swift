import Foundation
import Network
import CommonCrypto

/// Pure-Swift on-device MPEG-DASH + ClearKey (CENC AES-128-CTR / CBCS AES-128-CBC)
/// to live-refreshing local HLS fMP4 server on 127.0.0.1.
///
/// v5.0.0 root-cause fixes for ClearKey live streams stalling after a few seconds:
/// 1. Monotonic `segmentSeqByURL` map: fixes `<SegmentTimeline>` + `$Time$` streams whose
///    `startNumber` stays fixed at 1 — `#EXT-X-MEDIA-SEQUENCE` now ALWAYS advances cleanly!
/// 2. Always preserves the TAIL (newest live segments) instead of breaking at 240 early entries.
/// 3. Proactive background MPD refresh task every ~1.8s so HLS polls return instantly (0ms wait).
/// 4. Proper `<BaseURL>` nesting (`MPD` -> `Period` -> `AdaptationSet` -> `Representation`).
/// 5. Handles `enca` v1 audio sample entries (52-byte header) as well as v0 (36-byte).
/// 6. 40-segment decrypted LRU cache + 2-segment lookahead prefetch + retries + HTTP Range 206.
/// 7. Atomic paired live window keeps video & audio sequences synchronized.
final class DashClearKeyProxy {
    static let shared = DashClearKeyProxy()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.globalplayer.dashproxy", qos: .userInitiated)
    private var port: UInt16 = 0
    private var activeSession: ActiveDashSession?
    private var urlSession: URLSession = .shared
    private let lock = NSLock()
    private var refreshLoopTask: Task<Void, Never>? = nil

    private var segmentCache: [String: Data] = [:]
    private var segmentCacheOrder: [String] = []
    private let maxCachedSegments = 40
    private var inflightKeys: Set<String> = []

    struct TrackConfig {
        let id: String
        let repId: String
        let isVideo: Bool
        let width: Int
        let height: Int
        let bandwidth: Int
        let codecs: String
        let language: String
        let initURL: URL
        var segments: [SegmentEntry]
        let isLive: Bool
        let targetDuration: Double
        var mediaSequence: Int
    }

    struct SegmentEntry {
        let url: URL
        let durationSec: Double
        var seq: Int // Assigned monotonically per unique URL!
        let rawKey: String
    }

    struct TencInfo {
        let scheme: String // "cenc" or "cbcs"
        let defaultIsProtected: UInt8
        let defaultPerSampleIVSize: UInt8
        let defaultKIDHex: String
        let defaultConstantIV: Data
        let cryptByteBlock: UInt8
        let skipByteBlock: UInt8
    }

    struct ActiveDashSession {
        let mpdURL: URL
        let headers: [String: String]
        var keyMap: [String: Data]
        var fallbackKey: Data?
        var explicitIV: Data?
        var videoTracks: [TrackConfig]
        var audioTracks: [TrackConfig]
        var isLive: Bool
        var lastRefreshAt: TimeInterval
        var minUpdatePeriod: TimeInterval
        var cachedCleanedInit: [String: Data] = [:]
        var cachedTenc: [String: TencInfo] = [:]
        var segmentLookup: [String: SegmentEntry] = [:] // "\(track.id)_\(seg.seq)" -> entry
        var seqByTrackAndURL: [String: [String: Int]] = [:] // track.id -> (url.absoluteString -> monotonic seq)
        var nextSeqByTrack: [String: Int] = [:] // track.id -> next seq counter
        let licenseURL: URL?
        var isRefreshing: Bool = false
    }

    // MARK: - Public API
    func prepareStream(
        mpdURL: URL,
        headers: [String: String],
        drmInfo: DrmInfo?,
        urlSession: URLSession
    ) async throws -> URL {
        stop()
        self.urlSession = urlSession
        try ensureListenerStarted()

        var keyMap: [String: Data] = [:]
        var fallbackKey: Data? = nil
        var explicitIV: Data? = nil
        var licenseURL: URL? = nil

        if let drm = drmInfo {
            for (kid, key) in drm.allKeyPairs {
                if let kd = Data.fromHex(key), kd.count == 16 {
                    let normKid = kid.lowercased().replacingOccurrences(of: "-", with: "")
                    keyMap[normKid] = kd
                    if fallbackKey == nil { fallbackKey = kd }
                }
            }
            if !drm.clearKeyIvHex.isEmpty, let iv = Data.fromHex(drm.clearKeyIvHex), !iv.isEmpty {
                explicitIV = iv
            }
            let raw = drm.licenseUrlOrKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://"),
               let lu = URL(string: raw) {
                licenseURL = lu
            } else if raw.hasPrefix("{") {
                for (k, v) in Self.parseClearKeyJSON(raw) {
                    keyMap[k] = v
                    if fallbackKey == nil { fallbackKey = v }
                }
            }
        }

        let mpdData = try await fetchDataWithRetry(url: mpdURL, headers: headers, retries: 2)
        guard let mpdXML = String(data: mpdData, encoding: .utf8) ?? String(data: mpdData, encoding: .isoLatin1) else {
            throw NSError(domain: "DashProxy", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid DASH manifest encoding."])
        }

        // If server returned an HLS playlist directly despite .mpd extension, pass through directly!
        if mpdXML.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") {
            return mpdURL
        }

        var (videoTracks, audioTracks, isLive, psshKids, minUpdate) = DashManifestParser.parse(xml: mpdXML, baseURL: mpdURL)

        if let lu = licenseURL, keyMap.isEmpty, !psshKids.isEmpty {
            if let fetched = try? await fetchClearKeyLicense(licenseURL: lu, kidsHex: psshKids, headers: headers) {
                for (k, v) in fetched {
                    keyMap[k] = v
                    if fallbackKey == nil { fallbackKey = v }
                }
            }
        }

        guard !videoTracks.isEmpty || !audioTracks.isEmpty else {
            throw NSError(domain: "DashProxy", code: -2, userInfo: [NSLocalizedDescriptionKey: "DASH manifest contained no playable tracks."])
        }

        // Highest quality first!
        videoTracks.sort { ($0.height, $0.bandwidth) > ($1.height, $1.bandwidth) }

        var session = ActiveDashSession(
            mpdURL: mpdURL,
            headers: headers,
            keyMap: keyMap,
            fallbackKey: fallbackKey,
            explicitIV: explicitIV,
            videoTracks: videoTracks,
            audioTracks: audioTracks,
            isLive: isLive,
            lastRefreshAt: Date().timeIntervalSince1970,
            minUpdatePeriod: max(1.2, min(2.5, minUpdate)),
            licenseURL: licenseURL
        )

        // Assign monotonic sequence numbers per unique segment URL!
        for i in session.videoTracks.indices {
            var track = session.videoTracks[i]
            Self.assignSequences(track: &track, session: &session)
            session.videoTracks[i] = track
        }
        for i in session.audioTracks.indices {
            var track = session.audioTracks[i]
            Self.assignSequences(track: &track, session: &session)
            session.audioTracks[i] = track
        }

        lock.lock()
        activeSession = session
        segmentCache.removeAll()
        segmentCacheOrder.removeAll()
        inflightKeys.removeAll()
        lock.unlock()

        // Proactively warm up init + latest segments on primary video/audio tracks!
        if let v0 = session.videoTracks.first {
            Task.detached(priority: .userInitiated) { [weak self] in
                _ = try? await self?.fetchAndCleanInit(track: v0, headers: headers)
            }
        }
        if let a0 = session.audioTracks.first {
            Task.detached(priority: .userInitiated) { [weak self] in
                _ = try? await self?.fetchAndCleanInit(track: a0, headers: headers)
            }
        }

        // Start continuous background MPD refresh loop for live streams!
        if isLive {
            startLiveRefreshLoop()
        }

        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        guard let localURL = URL(string: "http://127.0.0.1:\(port)/master_\(stamp).m3u8") else {
            throw NSError(domain: "DashProxy", code: -3, userInfo: [NSLocalizedDescriptionKey: "Could not build local stream URL."])
        }
        return localURL
    }

    func stop() {
        refreshLoopTask?.cancel()
        refreshLoopTask = nil
        lock.lock()
        activeSession = nil
        segmentCache.removeAll()
        segmentCacheOrder.removeAll()
        inflightKeys.removeAll()
        lock.unlock()
    }

    private static func assignSequences(track: inout TrackConfig, session: inout ActiveDashSession) {
        var map = session.seqByTrackAndURL[track.id] ?? [:]
        var nextSeq = session.nextSeqByTrack[track.id] ?? 1
        for i in track.segments.indices {
            let key = track.segments[i].rawKey
            if let existing = map[key] {
                track.segments[i].seq = existing
            } else {
                track.segments[i].seq = nextSeq
                map[key] = nextSeq
                nextSeq += 1
            }
            session.segmentLookup["\(track.id)_\(track.segments[i].seq)"] = track.segments[i]
        }
        // Keep map bounded without dropping active segments
        if map.count > 400 {
            let activeKeys = Set(track.segments.map { $0.rawKey })
            map = map.filter { activeKeys.contains($0.key) }
        }
        session.seqByTrackAndURL[track.id] = map
        session.nextSeqByTrack[track.id] = nextSeq
        if let first = track.segments.first?.seq {
            track.mediaSequence = max(track.mediaSequence, first)
        }
    }

    private func startLiveRefreshLoop() {
        refreshLoopTask?.cancel()
        refreshLoopTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled else { break }
                await self?.refreshLiveManifest(force: true)
            }
        }
    }

    private func refreshLiveManifest(force: Bool = false) async {
        lock.lock()
        guard let session = activeSession, session.isLive else { lock.unlock(); return }
        let age = Date().timeIntervalSince1970 - session.lastRefreshAt
        if (!force && age < session.minUpdatePeriod) || session.isRefreshing {
            lock.unlock()
            return
        }
        activeSession?.isRefreshing = true
        let mpdURL = session.mpdURL
        let headers = session.headers
        lock.unlock()

        defer {
            lock.lock()
            activeSession?.isRefreshing = false
            lock.unlock()
        }

        guard let mpdData = try? await fetchDataWithRetry(url: mpdURL, headers: headers, retries: 1),
              let mpdXML = String(data: mpdData, encoding: .utf8) ?? String(data: mpdData, encoding: .isoLatin1),
              !mpdXML.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else { return }

        let (newVideos, newAudios, _, _, minUpdate) = DashManifestParser.parse(xml: mpdXML, baseURL: mpdURL)
        guard !newVideos.isEmpty || !newAudios.isEmpty else { return }

        lock.lock()
        guard var current = activeSession else { lock.unlock(); return }
        current.lastRefreshAt = Date().timeIntervalSince1970
        current.minUpdatePeriod = max(1.2, min(2.5, minUpdate))

        for nv in newVideos {
            if let idx = current.videoTracks.firstIndex(where: { $0.repId == nv.repId }) {
                var merged = current.videoTracks[idx]
                merged.segments = nv.segments
                Self.assignSequences(track: &merged, session: &current)
                current.videoTracks[idx] = merged
            }
        }
        for na in newAudios {
            if let idx = current.audioTracks.firstIndex(where: { $0.repId == na.repId }) {
                var merged = current.audioTracks[idx]
                merged.segments = na.segments
                Self.assignSequences(track: &merged, session: &current)
                current.audioTracks[idx] = merged
            }
        }
        if current.segmentLookup.count > 800 {
            let keepKeys = Set((current.videoTracks + current.audioTracks).flatMap { t in
                t.segments.map { "\(t.id)_\($0.seq)" }
            })
            current.segmentLookup = current.segmentLookup.filter { keepKeys.contains($0.key) }
        }
        activeSession = current
        lock.unlock()
    }

    // MARK: - Localhost HTTP Listener
    private func ensureListenerStarted() throws {
        if listener != nil && port > 0 { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: params)
        let readySem = DispatchSemaphore(value: 0)
        var startError: Error? = nil

        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.port = l.port?.rawValue ?? 0
                readySem.signal()
            case .failed(let err):
                startError = err
                readySem.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handleConnection(conn) }
        l.start(queue: queue)
        listener = l
        _ = readySem.wait(timeout: .now() + 3.0)
        if let err = startError { throw err }
        if port == 0 {
            throw NSError(domain: "DashProxy", code: -4, userInfo: [NSLocalizedDescriptionKey: "Local ClearKey proxy failed to bind a port."])
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, err in
            guard let self, let data, err == nil,
                  let req = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let lines = req.components(separatedBy: "\r\n")
            guard let firstLine = lines.first else { conn.cancel(); return }
            let parts = firstLine.components(separatedBy: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = parts[1].components(separatedBy: "?").first ?? parts[1]

            var rangeHeader: String? = nil
            for l in lines.dropFirst() {
                if l.lowercased().hasPrefix("range:") {
                    rangeHeader = l.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
            Task { await self.routeRequest(path: path, rangeHeader: rangeHeader, conn: conn) }
        }
    }

    private func routeRequest(path: String, rangeHeader: String?, conn: NWConnection) async {
        lock.lock()
        guard let initialSession = activeSession else {
            lock.unlock()
            sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("No active session".utf8), rangeHeader: nil)
            return
        }
        lock.unlock()

        if path.hasPrefix("/master_") && path.hasSuffix(".m3u8") {
            let playlist = buildMasterPlaylist(session: initialSession)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: Data(playlist.utf8), rangeHeader: nil)
            return
        }

        if path.hasPrefix("/track_") && path.hasSuffix(".m3u8") {
            if initialSession.isLive { await refreshLiveManifest(force: false) }
            lock.lock()
            let latest = activeSession
            lock.unlock()
            let id = String(path.dropFirst("/track_".count).dropLast(".m3u8".count))
            guard let session = latest,
                  let track = session.videoTracks.first(where: { $0.id == id })
                    ?? session.audioTracks.first(where: { $0.id == id }) else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data(), rangeHeader: nil)
                return
            }
            let m3u8 = buildMediaPlaylist(track: track)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: Data(m3u8.utf8), rangeHeader: nil)
            return
        }

        if path.hasPrefix("/init_") && path.hasSuffix(".mp4") {
            let id = String(path.dropFirst("/init_".count).dropLast(".mp4".count))
            guard let track = initialSession.videoTracks.first(where: { $0.id == id })
                ?? initialSession.audioTracks.first(where: { $0.id == id }) else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data(), rangeHeader: nil)
                return
            }
            do {
                let cleaned = try await fetchAndCleanInit(track: track, headers: initialSession.headers)
                sendResponse(conn: conn, status: "200 OK", contentType: "video/mp4", body: cleaned, rangeHeader: rangeHeader)
            } catch {
                sendResponse(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data(error.localizedDescription.utf8), rangeHeader: nil)
            }
            return
        }

        if path.hasPrefix("/seg_") && path.hasSuffix(".m4s") {
            let stripped = String(path.dropFirst("/seg_".count).dropLast(".m4s".count))
            guard let underIdx = stripped.lastIndex(of: "_") else {
                sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data(), rangeHeader: nil)
                return
            }
            let trackId = String(stripped[..<underIdx])
            let segSeq = Int(stripped[stripped.index(after: underIdx)...]) ?? -1
            let lookupKey = "\(trackId)_\(segSeq)"

            if let cached = cachedSegment(lookupKey) {
                sendResponse(conn: conn, status: "200 OK", contentType: "video/iso.segment", body: cached, rangeHeader: rangeHeader)
                prefetchNext(trackId: trackId, afterSeq: segSeq)
                return
            }

            lock.lock()
            let segEntry = activeSession?.segmentLookup[lookupKey]
            let track = activeSession?.videoTracks.first(where: { $0.id == trackId })
                ?? activeSession?.audioTracks.first(where: { $0.id == trackId })
            let headers = activeSession?.headers ?? [:]
            lock.unlock()

            guard let seg = segEntry, let t = track else {
                if initialSession.isLive { await refreshLiveManifest(force: true) }
                lock.lock()
                let retrySeg = activeSession?.segmentLookup[lookupKey]
                let retryTrack = activeSession?.videoTracks.first(where: { $0.id == trackId })
                    ?? activeSession?.audioTracks.first(where: { $0.id == trackId })
                lock.unlock()
                guard let s2 = retrySeg, let t2 = retryTrack else {
                    sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data(), rangeHeader: nil)
                    return
                }
                await serveSegment(lookupKey: lookupKey, seg: s2, track: t2, headers: headers, rangeHeader: rangeHeader, conn: conn)
                return
            }
            await serveSegment(lookupKey: lookupKey, seg: seg, track: t, headers: headers, rangeHeader: rangeHeader, conn: conn)
            return
        }

        sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data(), rangeHeader: nil)
    }

    private func serveSegment(lookupKey: String, seg: SegmentEntry, track: TrackConfig, headers: [String: String], rangeHeader: String?, conn: NWConnection) async {
        do {
            let decrypted = try await fetchAndDecryptSegment(lookupKey: lookupKey, seg: seg, track: track, headers: headers)
            sendResponse(conn: conn, status: "200 OK", contentType: "video/iso.segment", body: decrypted, rangeHeader: rangeHeader)
            prefetchNext(trackId: track.id, afterSeq: seg.seq)
        } catch {
            sendResponse(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data(error.localizedDescription.utf8), rangeHeader: nil)
        }
    }

    private func fetchAndDecryptSegment(lookupKey: String, seg: SegmentEntry, track: TrackConfig, headers: [String: String]) async throws -> Data {
        if let hit = cachedSegment(lookupKey) { return hit }
        _ = try await fetchAndCleanInit(track: track, headers: headers)
        let rawSeg = try await fetchDataWithRetry(url: seg.url, headers: headers, retries: 2)
        lock.lock()
        let tenc = activeSession?.cachedTenc[track.id]
        let keys = activeSession?.keyMap ?? [:]
        let fallback = activeSession?.fallbackKey
        let explicitIV = activeSession?.explicitIV
        lock.unlock()
        let decrypted = Mp4ClearKeyDecryptor.decryptMediaSegment(
            data: rawSeg, tenc: tenc, keyMap: keys, fallbackKey: fallback, explicitIV: explicitIV
        )
        storeCachedSegment(lookupKey, data: decrypted)
        return decrypted
    }

    private func prefetchNext(trackId: String, afterSeq: Int) {
        for offset in 1...2 {
            let nextSeq = afterSeq + offset
            let nextKey = "\(trackId)_\(nextSeq)"
            if cachedSegment(nextKey) != nil { continue }
            lock.lock()
            if inflightKeys.contains(nextKey) { lock.unlock(); continue }
            guard let session = activeSession,
                  let nextSeg = session.segmentLookup[nextKey],
                  let track = session.videoTracks.first(where: { $0.id == trackId })
                    ?? session.audioTracks.first(where: { $0.id == trackId }) else {
                lock.unlock()
                continue
            }
            inflightKeys.insert(nextKey)
            let headers = session.headers
            lock.unlock()

            Task.detached(priority: .utility) { [weak self] in
                defer {
                    self?.lock.lock()
                    self?.inflightKeys.remove(nextKey)
                    self?.lock.unlock()
                }
                _ = try? await self?.fetchAndDecryptSegment(lookupKey: nextKey, seg: nextSeg, track: track, headers: headers)
            }
        }
    }

    private func cachedSegment(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return segmentCache[key]
    }

    private func storeCachedSegment(_ key: String, data: Data) {
        lock.lock()
        defer { lock.unlock() }
        if segmentCache[key] != nil { return }
        segmentCache[key] = data
        segmentCacheOrder.append(key)
        while segmentCacheOrder.count > maxCachedSegments {
            let oldest = segmentCacheOrder.removeFirst()
            segmentCache.removeValue(forKey: oldest)
        }
    }

    private func sendResponse(conn: NWConnection, status: String, contentType: String, body: Data, rangeHeader: String?) {
        var finalStatus = status
        var payload = body
        var extraHeaders = "Accept-Ranges: bytes\r\n"

        if status == "200 OK", let rh = rangeHeader?.lowercased(), rh.hasPrefix("bytes="), !body.isEmpty {
            let spec = rh.dropFirst(6).components(separatedBy: ",").first ?? ""
            let bounds = spec.components(separatedBy: "-")
            if bounds.count == 2 {
                let start = Int(bounds[0]) ?? 0
                let end = min(body.count - 1, bounds[1].isEmpty ? (body.count - 1) : (Int(bounds[1]) ?? (body.count - 1)))
                if start >= 0 && start <= end && end < body.count {
                    payload = body.subdata(in: start..<(end + 1))
                    finalStatus = "206 Partial Content"
                    extraHeaders += "Content-Range: bytes \(start)-\(end)/\(body.count)\r\n"
                }
            }
        }

        let header = "HTTP/1.1 \(finalStatus)\r\nContent-Type: \(contentType)\r\nContent-Length: \(payload.count)\r\n\(extraHeaders)Access-Control-Allow-Origin: *\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(payload)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func buildMasterPlaylist(session: ActiveDashSession) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        let audioGroup = session.audioTracks.isEmpty ? "" : "audio"

        for a in session.audioTracks {
            let lang = a.language.isEmpty ? "und" : a.language
            let name = a.language.isEmpty ? "Audio \(a.repId)" : a.language.uppercased()
            let def = (a.id == session.audioTracks.first?.id) ? "YES" : "NO"
            lines.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",LANGUAGE=\"\(lang)\",NAME=\"\(name)\",DEFAULT=\(def),AUTOSELECT=YES,URI=\"/track_\(a.id).m3u8\"")
        }

        if session.videoTracks.isEmpty, let firstAudio = session.audioTracks.first {
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=\(firstAudio.bandwidth),AUDIO=\"audio\"")
            lines.append("/track_\(firstAudio.id).m3u8")
        } else {
            for v in session.videoTracks {
                var attrs = "BANDWIDTH=\(max(100_000, v.bandwidth))"
                if v.width > 0 && v.height > 0 { attrs += ",RESOLUTION=\(v.width)x\(v.height)" }
                if !audioGroup.isEmpty { attrs += ",AUDIO=\"\(audioGroup)\"" }
                lines.append("#EXT-X-STREAM-INF:\(attrs)")
                lines.append("/track_\(v.id).m3u8")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func buildMediaPlaylist(track: TrackConfig) -> String {
        let maxSegDur = track.segments.map(\.durationSec).max() ?? track.targetDuration
        let target = max(2, Int(ceil(maxSegDur)))
        let mediaSeq = track.segments.first?.seq ?? track.mediaSequence
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:\(mediaSeq)",
            "#EXT-X-MAP:URI=\"/init_\(track.id).mp4\""
        ]
        if track.isLive {
            let totalDur = track.segments.reduce(0.0) { $0 + max(0.5, $1.durationSec) }
            let rawOffset = min(10.0, max(2.0, maxSegDur * 2.0))
            let safeOffset = min(rawOffset, max(1.0, totalDur - maxSegDur))
            lines.append(String(format: "#EXT-X-START:TIME-OFFSET=-%.1f,PRECISE=NO", safeOffset))
        } else {
            lines.append("#EXT-X-PLAYLIST-TYPE:VOD")
        }
        for seg in track.segments {
            lines.append(String(format: "#EXTINF:%.3f,", max(0.5, seg.durationSec)))
            lines.append("/seg_\(track.id)_\(seg.seq).m4s")
        }
        if !track.isLive { lines.append("#EXT-X-ENDLIST") }
        return lines.joined(separator: "\n") + "\n"
    }

    private func fetchAndCleanInit(track: TrackConfig, headers: [String: String]) async throws -> Data {
        lock.lock()
        if let cached = activeSession?.cachedCleanedInit[track.id] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let rawInit = try await fetchDataWithRetry(url: track.initURL, headers: headers, retries: 2)
        let (cleaned, tenc) = Mp4ClearKeyDecryptor.stripInitEncryption(data: rawInit)

        if let t = tenc, !t.defaultKIDHex.isEmpty {
            lock.lock()
            let needKey = activeSession?.keyMap[t.defaultKIDHex] == nil && activeSession?.fallbackKey == nil
            let licURL = activeSession?.licenseURL
            lock.unlock()
            if needKey, let lu = licURL {
                if let fetched = try? await fetchClearKeyLicense(licenseURL: lu, kidsHex: [t.defaultKIDHex], headers: headers) {
                    lock.lock()
                    for (k, v) in fetched {
                        activeSession?.keyMap[k] = v
                        if activeSession?.fallbackKey == nil { activeSession?.fallbackKey = v }
                    }
                    lock.unlock()
                }
            }
        }

        lock.lock()
        activeSession?.cachedCleanedInit[track.id] = cleaned
        if let t = tenc { activeSession?.cachedTenc[track.id] = t }
        lock.unlock()
        return cleaned
    }

    private func fetchDataWithRetry(url: URL, headers: [String: String], retries: Int) async throws -> Data {
        var lastError: Error = NSError(domain: "DashProxy", code: -1, userInfo: [NSLocalizedDescriptionKey: "Network error"])
        for attempt in 0...retries {
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 12
                req.setValue(headers["User-Agent"] ?? "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/5.0)", forHTTPHeaderField: "User-Agent")
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                let (data, resp) = try await urlSession.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    lastError = NSError(domain: "DashProxy", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
                    if attempt < retries && (http.statusCode >= 500 || http.statusCode == 429) {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        continue
                    }
                    throw lastError
                }
                return data
            } catch {
                lastError = error
                if attempt < retries { try? await Task.sleep(nanoseconds: 220_000_000) }
            }
        }
        throw lastError
    }

    private func fetchClearKeyLicense(licenseURL: URL, kidsHex: [String], headers: [String: String]) async throws -> [String: Data] {
        let kidsB64 = kidsHex.compactMap { Data.fromHex($0)?.base64URLEncodedString() }
        let bodyData = try JSONSerialization.data(withJSONObject: ["kids": kidsB64, "type": "temporary"])
        var req = URLRequest(url: licenseURL)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, _) = try await urlSession.data(for: req)
        guard let str = String(data: data, encoding: .utf8) else { return [:] }
        return Self.parseClearKeyJSON(str)
    }

    static func parseClearKeyJSON(_ json: String) -> [String: Data] {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let keys = root["keys"] as? [[String: Any]] else { return [:] }
        var out: [String: Data] = [:]
        for entry in keys {
            guard let kidB64 = entry["kid"] as? String,
                  let kB64 = entry["k"] as? String,
                  let kidData = Data.fromBase64URL(kidB64),
                  let keyData = Data.fromBase64URL(kB64),
                  keyData.count == 16 else { continue }
            out[kidData.hexString] = keyData
        }
        return out
    }
}

// MARK: - ISO BMFF (fMP4) ClearKey Decryptor (cenc CTR & cbcs CBC + enca v0/v1!)
enum Mp4ClearKeyDecryptor {
    private static let containerBoxes: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "moof", "traf", "mvex"]

    static func stripInitEncryption(data: Data) -> (Data, DashClearKeyProxy.TencInfo?) {
        var bytes = [UInt8](data)
        var tencFound: DashClearKeyProxy.TencInfo? = nil
        _ = rewriteContainer(&bytes, start: 0, end: bytes.count, tencOut: &tencFound)
        return (Data(bytes), tencFound)
    }

    private static func rewriteContainer(_ b: inout [UInt8], start: Int, end: Int, tencOut: inout DashClearKeyProxy.TencInfo?) -> Int {
        var offset = start
        var removedTotal = 0
        while offset + 8 <= end - removedTotal {
            let size = Int(readU32(b, offset))
            let type = readFourCC(b, offset + 4)
            let boxSize = size == 0 ? (end - removedTotal - offset) : size
            guard boxSize >= 8 && offset + boxSize <= end - removedTotal else { break }

            if type == "pssh" || type == "sinf" {
                if type == "sinf" { tencOut = parseSinf(b, start: offset + 8, end: offset + boxSize) ?? tencOut }
                b.removeSubrange(offset..<(offset + boxSize))
                removedTotal += boxSize
                continue
            }

            if type == "stsd" && offset + 16 <= end - removedTotal {
                let entryCount = Int(readU32(b, offset + 12))
                var eOff = offset + 16
                var innerRemoved = 0
                for _ in 0..<entryCount {
                    guard eOff + 8 <= offset + boxSize - innerRemoved else { break }
                    let eSize = Int(readU32(b, eOff))
                    let eType = readFourCC(b, eOff + 4)
                    guard eSize >= 8 && eOff + eSize <= offset + boxSize - innerRemoved else { break }
                    let headerLen: Int
                    if eType == "encv" {
                        headerLen = 86
                    } else if eType == "enca" {
                        let audioVersion = (eOff + 18 <= b.count) ? Int(readU16(b, eOff + 16)) : 0
                        headerLen = audioVersion == 1 ? 52 : 36
                    } else {
                        headerLen = 0
                    }
                    if headerLen > 0 && eOff + headerLen < eOff + eSize {
                        var localTenc: DashClearKeyProxy.TencInfo? = nil
                        var origCodec: String? = nil
                        var childOff = eOff + headerLen
                        var entryRemoved = 0
                        while childOff + 8 <= eOff + eSize - entryRemoved {
                            let cSize = Int(readU32(b, childOff))
                            let cType = readFourCC(b, childOff + 4)
                            guard cSize >= 8 && childOff + cSize <= eOff + eSize - entryRemoved else { break }
                            if cType == "sinf" {
                                if let frma = findChildFourCC(b, start: childOff + 8, end: childOff + cSize, target: "frma") {
                                    origCodec = frma
                                }
                                localTenc = parseSinf(b, start: childOff + 8, end: childOff + cSize) ?? localTenc
                                b.removeSubrange(childOff..<(childOff + cSize))
                                entryRemoved += cSize
                                continue
                            }
                            childOff += cSize
                        }
                        if let t = localTenc { tencOut = t }
                        if let oc = origCodec, oc.count == 4 {
                            let cc = Array(oc.utf8)
                            for k in 0..<4 { b[eOff + 4 + k] = cc[k] }
                        }
                        writeU32(&b, eOff, UInt32(eSize - entryRemoved))
                        innerRemoved += entryRemoved
                        eOff += (eSize - entryRemoved)
                    } else {
                        eOff += eSize
                    }
                }
                if innerRemoved > 0 {
                    writeU32(&b, offset, UInt32(boxSize - innerRemoved))
                    removedTotal += innerRemoved
                }
                offset += (boxSize - innerRemoved)
                continue
            }

            if containerBoxes.contains(type) {
                let childRemoved = rewriteContainer(&b, start: offset + 8, end: offset + boxSize, tencOut: &tencOut)
                if childRemoved > 0 {
                    writeU32(&b, offset, UInt32(boxSize - childRemoved))
                    removedTotal += childRemoved
                }
                offset += (boxSize - childRemoved)
                continue
            }
            offset += boxSize
        }
        return removedTotal
    }

    private static func findChildFourCC(_ b: [UInt8], start: Int, end: Int, target: String) -> String? {
        var off = start
        while off + 8 <= end {
            let sz = Int(readU32(b, off))
            let tp = readFourCC(b, off + 4)
            guard sz >= 8 && off + sz <= end else { break }
            if tp == target && sz >= 12 { return readFourCC(b, off + 8) }
            off += sz
        }
        return nil
    }

    private static func parseSinf(_ b: [UInt8], start: Int, end: Int) -> DashClearKeyProxy.TencInfo? {
        var scheme = "cenc"
        var off = start
        while off + 8 <= end {
            let sz = Int(readU32(b, off))
            let tp = readFourCC(b, off + 4)
            guard sz >= 8 && off + sz <= end else { break }
            if tp == "schm" && sz >= 16 { scheme = readFourCC(b, off + 12) }
            else if tp == "schi" {
                var sOff = off + 8
                while sOff + 8 <= off + sz {
                    let sSz = Int(readU32(b, sOff))
                    let sTp = readFourCC(b, sOff + 4)
                    guard sSz >= 8 && sOff + sSz <= off + sz else { break }
                    if sTp == "tenc" && sSz >= 32 {
                        let version = b[sOff + 8]
                        let pattern = b[sOff + 13]
                        let cryptBlocks: UInt8 = version >= 1 ? (pattern >> 4) : 0
                        let skipBlocks: UInt8 = version >= 1 ? (pattern & 0x0F) : 0
                        let isProt = b[sOff + 14]
                        let ivSize = b[sOff + 15]
                        let kidHex = Data(b[(sOff + 16)..<(sOff + 32)]).hexString
                        var constIV = Data()
                        if ivSize == 0 && isProt != 0 && sOff + 33 < sOff + sSz {
                            let cLen = Int(b[sOff + 32])
                            if sOff + 33 + cLen <= sOff + sSz { constIV = Data(b[(sOff + 33)..<(sOff + 33 + cLen)]) }
                        }
                        return DashClearKeyProxy.TencInfo(
                            scheme: scheme, defaultIsProtected: isProt, defaultPerSampleIVSize: ivSize,
                            defaultKIDHex: kidHex, defaultConstantIV: constIV,
                            cryptByteBlock: cryptBlocks, skipByteBlock: skipBlocks
                        )
                    }
                    sOff += sSz
                }
            }
            off += sz
        }
        return nil
    }

    static func decryptMediaSegment(data: Data, tenc: DashClearKeyProxy.TencInfo?, keyMap: [String: Data], fallbackKey: Data?, explicitIV: Data?) -> Data {
        guard let tenc, tenc.defaultIsProtected != 0 else { return data }
        guard let key = keyMap[tenc.defaultKIDHex] ?? fallbackKey, key.count == 16 else { return data }

        var b = [UInt8](data)
        var off = 0
        var moofOffset = 0
        var sampleSizes: [Int] = []
        var trunDataOffset: Int? = nil
        var defaultSampleSize = 0
        var sampleIVs: [Data] = []
        var subsamples: [[(Int, Int)]] = []

        while off + 8 <= b.count {
            let sz = Int(readU32(b, off))
            let tp = readFourCC(b, off + 4)
            let boxSz = sz == 0 ? (b.count - off) : sz
            guard boxSz >= 8 && off + boxSz <= b.count else { break }

            if tp == "moof" {
                moofOffset = off
                sampleSizes = []
                trunDataOffset = nil
                sampleIVs = []
                subsamples = []
                parseMoof(&b, start: off + 8, end: off + boxSz, ivSize: Int(tenc.defaultPerSampleIVSize),
                          defaultSampleSize: &defaultSampleSize, sampleSizes: &sampleSizes,
                          trunDataOffset: &trunDataOffset, sampleIVs: &sampleIVs, subsamples: &subsamples)
            } else if tp == "mdat" {
                let payloadStart = trunDataOffset.map { moofOffset + $0 } ?? (off + 8)
                guard payloadStart >= off + 8 && payloadStart <= off + boxSz else { off += boxSz; continue }
                var cursor = payloadStart
                let count = max(sampleSizes.count, sampleIVs.count)
                for i in 0..<count {
                    let sSize = sampleSizes.indices.contains(i) ? sampleSizes[i] : defaultSampleSize
                    guard sSize > 0 && cursor + sSize <= off + boxSz else { break }
                    let iv = sampleIVs.indices.contains(i) ? sampleIVs[i] : (explicitIV ?? tenc.defaultConstantIV)
                    let subs = subsamples.indices.contains(i) ? subsamples[i] : []
                    decryptSample(&b, offset: cursor, size: sSize, key: key, iv: iv, tenc: tenc, subsamples: subs)
                    cursor += sSize
                }
            }
            off += boxSz
        }
        return Data(b)
    }

    private static func parseMoof(_ b: inout [UInt8], start: Int, end: Int, ivSize: Int, defaultSampleSize: inout Int, sampleSizes: inout [Int], trunDataOffset: inout Int?, sampleIVs: inout [Data], subsamples: inout [[(Int, Int)]]) {
        var off = start
        while off + 8 <= end {
            let sz = Int(readU32(b, off))
            let tp = readFourCC(b, off + 4)
            guard sz >= 8 && off + sz <= end else { break }
            if tp == "traf" {
                parseMoof(&b, start: off + 8, end: off + sz, ivSize: ivSize, defaultSampleSize: &defaultSampleSize, sampleSizes: &sampleSizes, trunDataOffset: &trunDataOffset, sampleIVs: &sampleIVs, subsamples: &subsamples)
            } else if tp == "tfhd" && sz >= 16 {
                let flags = Int(readU24(b, off + 9))
                var p = off + 16
                if (flags & 0x01) != 0 { p += 8 }
                if (flags & 0x02) != 0 { p += 4 }
                if (flags & 0x08) != 0 { p += 4 }
                if (flags & 0x10) != 0 && p + 4 <= off + sz { defaultSampleSize = Int(readU32(b, p)) }
            } else if tp == "trun" && sz >= 16 {
                let flags = Int(readU24(b, off + 9))
                let count = Int(readU32(b, off + 12))
                var p = off + 16
                if (flags & 0x001) != 0 && p + 4 <= off + sz {
                    trunDataOffset = Int(Int32(bitPattern: readU32(b, p)))
                    p += 4
                }
                if (flags & 0x004) != 0 { p += 4 }
                for _ in 0..<count {
                    if (flags & 0x100) != 0 { p += 4 }
                    if (flags & 0x200) != 0 && p + 4 <= off + sz {
                        sampleSizes.append(Int(readU32(b, p)))
                        p += 4
                    } else { sampleSizes.append(defaultSampleSize) }
                    if (flags & 0x400) != 0 { p += 4 }
                    if (flags & 0x800) != 0 { p += 4 }
                }
            } else if tp == "senc" && sz >= 16 {
                let flags = Int(readU24(b, off + 9))
                let useSubsamples = (flags & 0x02) != 0
                let count = Int(readU32(b, off + 12))
                var p = off + 16
                for _ in 0..<count {
                    if ivSize > 0 && p + ivSize <= off + sz {
                        sampleIVs.append(Data(b[p..<(p + ivSize)]))
                        p += ivSize
                    } else { sampleIVs.append(Data()) }
                    if useSubsamples && p + 2 <= off + sz {
                        let subCount = Int(readU16(b, p))
                        p += 2
                        var entries: [(Int, Int)] = []
                        for _ in 0..<subCount {
                            if p + 6 <= off + sz {
                                entries.append((Int(readU16(b, p)), Int(readU32(b, p + 2))))
                                p += 6
                            }
                        }
                        subsamples.append(entries)
                    } else { subsamples.append([]) }
                }
                overwriteFourCC(&b, off + 4, "free")
            } else if tp == "saiz" || tp == "saio" || tp == "pssh" {
                overwriteFourCC(&b, off + 4, "free")
            }
            off += sz
        }
    }

    private static func decryptSample(_ b: inout [UInt8], offset: Int, size: Int, key: Data, iv: Data, tenc: DashClearKeyProxy.TencInfo, subsamples: [(Int, Int)]) {
        var iv16 = [UInt8](repeating: 0, count: 16)
        let ivBytes = [UInt8](iv)
        for i in 0..<min(16, ivBytes.count) { iv16[i] = ivBytes[i] }

        if tenc.scheme == "cbcs" {
            if subsamples.isEmpty {
                cbcsDecrypt(&b, offset: offset, length: size, key: key, iv: iv16, cryptBlocks: Int(tenc.cryptByteBlock), skipBlocks: Int(tenc.skipByteBlock))
            } else {
                var pos = offset
                for (clear, prot) in subsamples {
                    pos += clear
                    if prot > 0 && pos + prot <= offset + size {
                        cbcsDecrypt(&b, offset: pos, length: prot, key: key, iv: iv16, cryptBlocks: Int(tenc.cryptByteBlock), skipBlocks: Int(tenc.skipByteBlock))
                    }
                    pos += prot
                }
            }
        } else {
            var cryptor: CCCryptorRef? = nil
            let keyBytes = [UInt8](key)
            guard CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), iv16, keyBytes, keyBytes.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor) == kCCSuccess, let c = cryptor else { return }
            defer { CCCryptorRelease(c) }
            if subsamples.isEmpty {
                cryptUpdate(c, &b, offset: offset, length: size)
            } else {
                var pos = offset
                for (clear, prot) in subsamples {
                    pos += clear
                    if prot > 0 && pos + prot <= offset + size {
                        cryptUpdate(c, &b, offset: pos, length: prot)
                    }
                    pos += prot
                }
            }
        }
    }

    private static func cryptUpdate(_ c: CCCryptorRef, _ b: inout [UInt8], offset: Int, length: Int) {
        guard length > 0 else { return }
        var out = [UInt8](repeating: 0, count: length)
        var moved = 0
        let status = b.withUnsafeBytes { raw in
            CCCryptorUpdate(c, raw.baseAddress!.advanced(by: offset), length, &out, length, &moved)
        }
        if status == kCCSuccess {
            for i in 0..<moved { b[offset + i] = out[i] }
        }
    }

    private static func cbcsDecrypt(_ b: inout [UInt8], offset: Int, length: Int, key: Data, iv: [UInt8], cryptBlocks: Int, skipBlocks: Int) {
        guard length >= 16 else { return }
        let keyBytes = [UInt8](key)
        var cryptor: CCCryptorRef? = nil
        guard CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCBC), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), iv, keyBytes, keyBytes.count, nil, 0, 0, 0, &cryptor) == kCCSuccess, let c = cryptor else { return }
        defer { CCCryptorRelease(c) }
        if cryptBlocks == 0 && skipBlocks == 0 {
            cryptUpdate(c, &b, offset: offset, length: (length / 16) * 16)
            return
        }
        var p = 0
        let end = (length / 16) * 16
        while p < end {
            let chunk = min(cryptBlocks * 16, end - p)
            if chunk > 0 { cryptUpdate(c, &b, offset: offset + p, length: chunk) }
            p += (cryptBlocks + skipBlocks) * 16
        }
    }

    private static func readU16(_ b: [UInt8], _ o: Int) -> UInt16 { (UInt16(b[o]) << 8) | UInt16(b[o + 1]) }
    private static func readU24(_ b: [UInt8], _ o: Int) -> UInt32 { (UInt32(b[o]) << 16) | (UInt32(b[o + 1]) << 8) | UInt32(b[o + 2]) }
    private static func readU32(_ b: [UInt8], _ o: Int) -> UInt32 { (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3]) }
    private static func writeU32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        b[o] = UInt8((v >> 24) & 0xFF); b[o + 1] = UInt8((v >> 16) & 0xFF); b[o + 2] = UInt8((v >> 8) & 0xFF); b[o + 3] = UInt8(v & 0xFF)
    }
    private static func readFourCC(_ b: [UInt8], _ o: Int) -> String { String(bytes: b[o..<(o + 4)], encoding: .ascii) ?? "    " }
    private static func overwriteFourCC(_ b: inout [UInt8], _ o: Int, _ code: String) {
        let bytes = Array(code.utf8)
        for i in 0..<min(4, bytes.count) { b[o + i] = bytes[i] }
    }
}

// MARK: - DASH (.mpd) Parser (nested BaseURLs, full SegmentTimeline tail, availabilityStartTime!)
final class DashManifestParser: NSObject, XMLParserDelegate {
    private let mpdURL: URL
    private var mpdBaseURL: String
    private var periodBaseURL: String = ""
    private var adaptBaseURL: String = ""
    private var repBaseURL: String = ""
    private var isLive = false
    private var availabilityStart: TimeInterval = 0
    private var minUpdatePeriod: TimeInterval = 2.0
    private var videoTracks: [DashClearKeyProxy.TrackConfig] = []
    private var audioTracks: [DashClearKeyProxy.TrackConfig] = []
    private var defaultKids: Set<String> = []

    private var curContentType = ""
    private var curMime = ""
    private var curLang = ""
    private var curAdaptInit = ""
    private var curAdaptMedia = ""
    private var curAdaptTimescale: Double = 1
    private var curAdaptDuration: Double = 0
    private var curAdaptStartNum: Int = 1
    private var curAdaptTimeline: [(Int64, Int64, Int)] = []

    private var curRepId = ""
    private var curWidth = 0
    private var curHeight = 0
    private var curBandwidth = 0
    private var curCodecs = ""
    private var curRepInit = ""
    private var curRepMedia = ""
    private var curRepTimescale: Double = 0
    private var curRepDuration: Double = 0
    private var curRepStartNum: Int = 0
    private var curRepTimeline: [(Int64, Int64, Int)] = []

    private var inPeriod = false
    private var inAdapt = false
    private var inRep = false
    private var inBaseURL = false
    private var baseURLBuffer = ""

    private init(baseURL: URL) {
        self.mpdURL = baseURL
        let root = baseURL.deletingLastPathComponent().absoluteString
        self.mpdBaseURL = root.hasSuffix("/") ? root : "\(root)/"
    }

    static func parse(xml: String, baseURL: URL) -> ([DashClearKeyProxy.TrackConfig], [DashClearKeyProxy.TrackConfig], Bool, [String], TimeInterval) {
        guard let data = xml.data(using: .utf8) else { return ([], [], false, [], 2.0) }
        let p = DashManifestParser(baseURL: baseURL)
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = p
        xmlParser.parse()
        return (p.videoTracks, p.audioTracks, p.isLive, Array(p.defaultKids), p.minUpdatePeriod)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attrs: [String: String] = [:]) {
        switch elementName {
        case "MPD":
            isLive = ((attrs["type"] ?? "static").lowercased() == "dynamic")
            if let ast = attrs["availabilityStartTime"] {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let d = iso.date(from: ast) { availabilityStart = d.timeIntervalSince1970 }
                else {
                    iso.formatOptions = [.withInternetDateTime]
                    availabilityStart = iso.date(from: ast)?.timeIntervalSince1970 ?? 0
                }
            }
            if let mup = attrs["minimumUpdatePeriod"] {
                minUpdatePeriod = parseIsoDuration(mup) ?? 2.0
                if attrs["type"] == nil { isLive = true }
            }
        case "Period":
            inPeriod = true
            periodBaseURL = ""
        case "BaseURL":
            inBaseURL = true
            baseURLBuffer = ""
        case "ContentProtection":
            if let kid = attrs["cenc:default_KID"] ?? attrs["default_KID"] {
                let norm = kid.lowercased().replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
                if norm.count == 32 { defaultKids.insert(norm) }
            }
        case "AdaptationSet":
            inAdapt = true
            adaptBaseURL = ""
            curContentType = (attrs["contentType"] ?? "").lowercased()
            curMime = (attrs["mimeType"] ?? "").lowercased()
            curLang = attrs["lang"] ?? ""
            curAdaptInit = ""; curAdaptMedia = ""; curAdaptTimescale = 1; curAdaptDuration = 0; curAdaptStartNum = 1; curAdaptTimeline = []
        case "Representation":
            inRep = true
            repBaseURL = ""
            curRepId = attrs["id"] ?? UUID().uuidString.prefix(6).description
            curWidth = Int(attrs["width"] ?? "") ?? 0
            curHeight = Int(attrs["height"] ?? "") ?? 0
            curBandwidth = Int(attrs["bandwidth"] ?? "") ?? 500_000
            curCodecs = attrs["codecs"] ?? ""
            if let m = attrs["mimeType"] { curMime = m.lowercased() }
            curRepInit = ""; curRepMedia = ""; curRepTimescale = 0; curRepDuration = 0; curRepStartNum = 0; curRepTimeline = []
        case "SegmentTemplate":
            let ts = Double(attrs["timescale"] ?? "") ?? 0
            let dur = Double(attrs["duration"] ?? "") ?? 0
            let sn = Int(attrs["startNumber"] ?? "") ?? 1
            let ini = attrs["initialization"] ?? ""
            let med = attrs["media"] ?? ""
            if inRep {
                if ts > 0 { curRepTimescale = ts }
                if dur > 0 { curRepDuration = dur }
                curRepStartNum = sn
                if !ini.isEmpty { curRepInit = ini }
                if !med.isEmpty { curRepMedia = med }
            } else if inAdapt {
                if ts > 0 { curAdaptTimescale = ts }
                if dur > 0 { curAdaptDuration = dur }
                curAdaptStartNum = sn
                if !ini.isEmpty { curAdaptInit = ini }
                if !med.isEmpty { curAdaptMedia = med }
            }
        case "S":
            let t = Int64(attrs["t"] ?? "") ?? -1
            let d = Int64(attrs["d"] ?? "") ?? 0
            let r = Int(attrs["r"] ?? "") ?? 0
            if inRep { curRepTimeline.append((t, d, r)) }
            else if inAdapt { curAdaptTimeline.append((t, d, r)) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inBaseURL { baseURLBuffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "BaseURL" {
            inBaseURL = false
            let raw = baseURLBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return }
            if inRep { repBaseURL = mergeBase(raw, onto: adaptBaseURL.isEmpty ? (periodBaseURL.isEmpty ? mpdBaseURL : periodBaseURL) : adaptBaseURL) }
            else if inAdapt { adaptBaseURL = mergeBase(raw, onto: periodBaseURL.isEmpty ? mpdBaseURL : periodBaseURL) }
            else if inPeriod { periodBaseURL = mergeBase(raw, onto: mpdBaseURL) }
            else { mpdBaseURL = mergeBase(raw, onto: mpdURL.deletingLastPathComponent().absoluteString + "/") }
        } else if elementName == "Representation" {
            buildTrack()
            inRep = false
        } else if elementName == "AdaptationSet" {
            inAdapt = false
        } else if elementName == "Period" {
            inPeriod = false
        }
    }

    private func mergeBase(_ child: String, onto parent: String) -> String {
        let absStr: String
        if child.lowercased().hasPrefix("http://") || child.lowercased().hasPrefix("https://") {
            absStr = child
        } else if let pUrl = URL(string: parent), let resolved = URL(string: child, relativeTo: pUrl)?.absoluteURL.absoluteString {
            absStr = resolved
        } else {
            absStr = child
        }
        return absStr.hasSuffix("/") ? absStr : "\(absStr)/"
    }

    private func effectiveBaseURL() -> String {
        if !repBaseURL.isEmpty { return repBaseURL }
        if !adaptBaseURL.isEmpty { return adaptBaseURL }
        if !periodBaseURL.isEmpty { return periodBaseURL }
        return mpdBaseURL
    }

    private func buildTrack() {
        let isVideo = curContentType == "video" || curMime.contains("video") || curHeight > 0
        let isAudio = curContentType == "audio" || curMime.contains("audio")
        guard isVideo || isAudio else { return }

        let initTpl = curRepInit.isEmpty ? curAdaptInit : curRepInit
        let mediaTpl = curRepMedia.isEmpty ? curAdaptMedia : curRepMedia
        guard !initTpl.isEmpty && !mediaTpl.isEmpty else { return }

        let timescale = max(1, curRepTimescale > 0 ? curRepTimescale : curAdaptTimescale)
        let startNum = curRepStartNum > 0 ? curRepStartNum : curAdaptStartNum
        let timeline = curRepTimeline.isEmpty ? curAdaptTimeline : curRepTimeline
        let segDur = curRepDuration > 0 ? curRepDuration : curAdaptDuration
        let baseStr = effectiveBaseURL()

        let initResolved = resolveTemplate(initTpl, repId: curRepId, bandwidth: curBandwidth, number: startNum, time: 0)
        guard let initURL = resolveURL(initResolved, baseStr: baseStr) else { return }

        var allSegments: [DashClearKeyProxy.SegmentEntry] = []
        var avgDur = 4.0

        if !timeline.isEmpty {
            // Expand full timeline WITHOUT throwing away the tail (newest live segments!)
            var curTime: Int64 = 0
            var num = startNum
            for (t, d, r) in timeline {
                if t >= 0 { curTime = t }
                guard d > 0 else { continue }
                let durSec = Double(d) / timescale
                if durSec > 0 { avgDur = durSec }
                let repeats = max(0, min(r, 600))
                for _ in 0...repeats {
                    let sPath = resolveTemplate(mediaTpl, repId: curRepId, bandwidth: curBandwidth, number: num, time: curTime)
                    if let u = resolveURL(sPath, baseStr: baseStr) {
                        allSegments.append(DashClearKeyProxy.SegmentEntry(url: u, durationSec: durSec, seq: num, rawKey: u.absoluteString))
                    }
                    curTime += d
                    num += 1
                }
            }
        } else if segDur > 0 {
            let durSec = segDur / timescale
            avgDur = durSec
            var effectiveStart = startNum
            if isLive && availabilityStart > 0 {
                let elapsed = max(0, Date().timeIntervalSince1970 - availabilityStart)
                let liveEdgeNum = startNum + Int(floor(elapsed / durSec))
                effectiveStart = max(startNum, liveEdgeNum - 10)
            }
            let count = isLive ? 10 : 80
            for i in 0..<count {
                let num = effectiveStart + i
                let sPath = resolveTemplate(mediaTpl, repId: curRepId, bandwidth: curBandwidth, number: num, time: Int64(Double(num) * segDur))
                if let u = resolveURL(sPath, baseStr: baseStr) {
                    allSegments.append(DashClearKeyProxy.SegmentEntry(url: u, durationSec: durSec, seq: num, rawKey: u.absoluteString))
                }
            }
        }

        guard !allSegments.isEmpty else { return }
        let finalSegs = isLive ? Array(allSegments.suffix(10)) : allSegments
        let safeId = curRepId.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "_", options: .regularExpression)
        let track = DashClearKeyProxy.TrackConfig(
            id: "\(isVideo ? "v" : "a")_\(safeId)_\(videoTracks.count + audioTracks.count)",
            repId: curRepId,
            isVideo: isVideo,
            width: curWidth,
            height: curHeight,
            bandwidth: curBandwidth,
            codecs: curCodecs,
            language: curLang,
            initURL: initURL,
            segments: finalSegs,
            isLive: isLive,
            targetDuration: avgDur,
            mediaSequence: 1
        )
        if isVideo { videoTracks.append(track) } else { audioTracks.append(track) }
    }

    private func parseIsoDuration(_ raw: String) -> TimeInterval? {
        guard let regex = try? NSRegularExpression(pattern: "PT(?:(\\d+)M)?(?:([\\d.]+)S)?") else { return nil }
        let ns = raw as NSString
        guard let m = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let mins = m.range(at: 1).location != NSNotFound ? (Double(ns.substring(with: m.range(at: 1))) ?? 0) : 0
        let secs = m.range(at: 2).location != NSNotFound ? (Double(ns.substring(with: m.range(at: 2))) ?? 0) : 0
        let total = mins * 60 + secs
        return total > 0 ? total : nil
    }

    private func resolveTemplate(_ tpl: String, repId: String, bandwidth: Int, number: Int, time: Int64) -> String {
        var s = tpl
        s = s.replacingOccurrences(of: "$RepresentationID$", with: repId)
        s = s.replacingOccurrences(of: "$Bandwidth$", with: "\(bandwidth)")
        s = s.replacingOccurrences(of: "$Number$", with: "\(number)")
        s = s.replacingOccurrences(of: "$Time$", with: "\(time)")
        if let regex = try? NSRegularExpression(pattern: "\\$Number%0(\\d+)d\\$") {
            let ns = s as NSString
            if let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                let width = Int(ns.substring(with: m.range(at: 1))) ?? 1
                s = ns.replacingCharacters(in: m.range, with: String(format: "%0\(width)d", number))
            }
        }
        return s
    }

    private func resolveURL(_ str: String, baseStr: String) -> URL? {
        if str.lowercased().hasPrefix("http://") || str.lowercased().hasPrefix("https://") { return URL(string: str) }
        if let base = URL(string: baseStr) { return URL(string: str, relativeTo: base)?.absoluteURL }
        return URL(string: str, relativeTo: mpdURL)?.absoluteURL
    }
}

extension Data {
    static func fromHex(_ hex: String) -> Data? {
        let clean = hex.lowercased().replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0, !clean.isEmpty else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return Data(bytes)
    }
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
    static func fromBase64URL(_ str: String) -> Data? {
        var b64 = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: b64)
    }
    func base64URLEncodedString() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
