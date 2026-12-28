import Foundation
import Network
import CommonCrypto

/// Pure-Swift on-device MPEG-DASH + ClearKey (CENC AES-128-CTR / CBCS AES-128-CBC)
/// to local HLS fMP4 transmuxing server running on 127.0.0.1.
/// Lets iOS/iPadOS play ClearKey-encrypted and clear DASH (.mpd) streams natively
/// right inside Global Player with zero external dependencies.
final class DashClearKeyProxy {
    static let shared = DashClearKeyProxy()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.globalplayer.dashproxy", qos: .userInitiated)
    private var port: UInt16 = 0
    private var activeSession: ActiveDashSession?
    private var urlSession: URLSession = .shared
    private let lock = NSLock()

    struct TrackConfig {
        let id: String
        let isVideo: Bool
        let width: Int
        let height: Int
        let bandwidth: Int
        let codecs: String
        let language: String
        let initURL: URL
        let segments: [SegmentEntry]
        let isLive: Bool
        let targetDuration: Double
        var tencInfo: TencInfo? = nil
    }

    struct SegmentEntry {
        let url: URL
        let durationSec: Double
        let number: Int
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
        var keyMap: [String: Data] // lowercase 32-char KID hex -> 16-byte AES key
        var fallbackKey: Data?
        var explicitIV: Data?
        var videoTracks: [TrackConfig]
        var audioTracks: [TrackConfig]
        var isLive: Bool
        var cachedCleanedInit: [String: Data] = [:]
        var cachedTenc: [String: TencInfo] = [:]
        let licenseURL: URL?
    }

    // MARK: - Public API
    func prepareStream(
        mpdURL: URL,
        headers: [String: String],
        drmInfo: DrmInfo?,
        urlSession: URLSession
    ) async throws -> URL {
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
                let parsed = Self.parseClearKeyJSON(raw)
                for (k, v) in parsed {
                    keyMap[k] = v
                    if fallbackKey == nil { fallbackKey = v }
                }
            }
        }

        // Fetch MPD manifest
        let mpdData = try await fetchData(url: mpdURL, headers: headers)
        guard let mpdXML = String(data: mpdData, encoding: .utf8) ?? String(data: mpdData, encoding: .isoLatin1) else {
            throw NSError(domain: "DashProxy", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid DASH manifest encoding."])
        }

        var (videoTracks, audioTracks, isLive, psshKids) = DashManifestParser.parse(xml: mpdXML, baseURL: mpdURL)

        // If ClearKey license URL is configured and we have KIDs (from MPD or playlist), fetch keys now
        if let lu = licenseURL, keyMap.isEmpty, !psshKids.isEmpty {
            if let fetched = try? await fetchClearKeyLicense(licenseURL: lu, kidsHex: psshKids, headers: headers) {
                for (k, v) in fetched {
                    keyMap[k] = v
                    if fallbackKey == nil { fallbackKey = v }
                }
            }
        }

        guard !videoTracks.isEmpty || !audioTracks.isEmpty else {
            throw NSError(domain: "DashProxy", code: -2, userInfo: [NSLocalizedDescriptionKey: "DASH manifest contained no playable video or audio tracks."])
        }

        // Sort highest quality first so default matches user preference
        videoTracks.sort { ($0.height, $0.bandwidth) > ($1.height, $1.bandwidth) }

        let session = ActiveDashSession(
            mpdURL: mpdURL,
            headers: headers,
            keyMap: keyMap,
            fallbackKey: fallbackKey,
            explicitIV: explicitIV,
            videoTracks: videoTracks,
            audioTracks: audioTracks,
            isLive: isLive,
            licenseURL: licenseURL
        )
        lock.lock()
        activeSession = session
        lock.unlock()

        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        guard let localURL = URL(string: "http://127.0.0.1:\(port)/master_\(stamp).m3u8") else {
            throw NSError(domain: "DashProxy", code: -3, userInfo: [NSLocalizedDescriptionKey: "Could not build local stream URL."])
        }
        return localURL
    }

    func stop() {
        lock.lock()
        activeSession = nil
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
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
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
                  let req = String(data: data, encoding: .utf8),
                  let firstLine = req.components(separatedBy: "\r\n").first else {
                conn.cancel()
                return
            }
            let parts = firstLine.components(separatedBy: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = parts[1].components(separatedBy: "?").first ?? parts[1]

            Task {
                await self.routeRequest(path: path, conn: conn)
            }
        }
    }

    private func routeRequest(path: String, conn: NWConnection) async {
        lock.lock()
        guard let session = activeSession else {
            lock.unlock()
            sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("No active session".utf8))
            return
        }
        lock.unlock()

        if path.hasPrefix("/master_") && path.hasSuffix(".m3u8") {
            let playlist = buildMasterPlaylist(session: session)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: Data(playlist.utf8))
            return
        }

        if path.hasPrefix("/track_") && path.hasSuffix(".m3u8") {
            let id = String(path.dropFirst("/track_".count).dropLast(".m3u8".count))
            guard let track = (session.videoTracks + session.audioTracks).first(where: { $0.id == id }) else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let m3u8 = buildMediaPlaylist(track: track)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: Data(m3u8.utf8))
            return
        }

        if path.hasPrefix("/init_") && path.hasSuffix(".mp4") {
            let id = String(path.dropFirst("/init_".count).dropLast(".mp4".count))
            guard let track = (session.videoTracks + session.audioTracks).first(where: { $0.id == id }) else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            do {
                let cleaned = try await fetchAndCleanInit(track: track, headers: session.headers)
                sendResponse(conn: conn, status: "200 OK", contentType: "video/mp4", body: cleaned)
            } catch {
                sendResponse(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data(error.localizedDescription.utf8))
            }
            return
        }

        if path.hasPrefix("/seg_") && path.hasSuffix(".m4s") {
            let stripped = String(path.dropFirst("/seg_".count).dropLast(".m4s".count))
            guard let underIdx = stripped.lastIndex(of: "_") else {
                sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }
            let id = String(stripped[..<underIdx])
            let segIdx = Int(stripped[stripped.index(after: underIdx)...]) ?? -1
            guard let track = (session.videoTracks + session.audioTracks).first(where: { $0.id == id }),
                  track.segments.indices.contains(segIdx) else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let seg = track.segments[segIdx]
            do {
                // Ensure init has been parsed so tenc metadata exists
                _ = try await fetchAndCleanInit(track: track, headers: session.headers)
                let rawSeg = try await fetchData(url: seg.url, headers: session.headers)
                lock.lock()
                let tenc = activeSession?.cachedTenc[track.id]
                let keys = activeSession?.keyMap ?? [:]
                let fallback = activeSession?.fallbackKey
                let explicitIV = activeSession?.explicitIV
                lock.unlock()
                let decrypted = Mp4ClearKeyDecryptor.decryptMediaSegment(
                    data: rawSeg,
                    tenc: tenc,
                    keyMap: keys,
                    fallbackKey: fallback,
                    explicitIV: explicitIV
                )
                sendResponse(conn: conn, status: "200 OK", contentType: "video/iso.segment", body: decrypted)
            } catch {
                sendResponse(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data(error.localizedDescription.utf8))
            }
            return
        }

        sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
    }

    private func sendResponse(conn: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func buildMasterPlaylist(session: ActiveDashSession) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        let audioGroup = session.audioTracks.isEmpty ? "" : "audio"

        for a in session.audioTracks {
            let lang = a.language.isEmpty ? "und" : a.language
            let name = a.language.isEmpty ? "Audio \(a.id)" : a.language.uppercased()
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
        let target = max(2, Int(ceil(track.targetDuration)))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:\(track.segments.first?.number ?? 0)",
            "#EXT-X-MAP:URI=\"/init_\(track.id).mp4\""
        ]
        if !track.isLive { lines.append("#EXT-X-PLAYLIST-TYPE:VOD") }
        for (i, seg) in track.segments.enumerated() {
            lines.append(String(format: "#EXTINF:%.3f,", max(0.5, seg.durationSec)))
            lines.append("/seg_\(track.id)_\(i).m4s")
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

        let rawInit = try await fetchData(url: track.initURL, headers: headers)
        let (cleaned, tenc) = Mp4ClearKeyDecryptor.stripInitEncryption(data: rawInit)

        // If we got a KID from tenc and have a license URL but no key yet, fetch it now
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

    private func fetchData(url: URL, headers: [String: String]) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 18
        req.setValue(headers["User-Agent"] ?? "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/3.0)", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await urlSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "DashProxy", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) fetching stream segment."])
        }
        return data
    }

    private func fetchClearKeyLicense(licenseURL: URL, kidsHex: [String], headers: [String: String]) async throws -> [String: Data] {
        let kidsB64 = kidsHex.compactMap { Data.fromHex($0)?.base64URLEncodedString() }
        let bodyObj: [String: Any] = ["kids": kidsB64, "type": "temporary"]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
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
              let keys = root["keys"] as? [[String: Any]] else {
            return [:]
        }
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

// MARK: - Pure-Swift ISO BMFF (fMP4) ClearKey Decryptor (cenc CTR & cbcs CBC)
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
                // Parse tenc inside sinf before removing
                if type == "sinf" {
                    tencOut = parseSinf(b, start: offset + 8, end: offset + boxSize) ?? tencOut
                }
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
                    let headerLen = (eType == "encv") ? 86 : ((eType == "enca") ? 36 : 0)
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
            if tp == "schm" && sz >= 16 {
                scheme = readFourCC(b, off + 12)
            } else if tp == "schi" {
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
                            if sOff + 33 + cLen <= sOff + sSz {
                                constIV = Data(b[(sOff + 33)..<(sOff + 33 + cLen)])
                            }
                        }
                        return DashClearKeyProxy.TencInfo(
                            scheme: scheme,
                            defaultIsProtected: isProt,
                            defaultPerSampleIVSize: ivSize,
                            defaultKIDHex: kidHex,
                            defaultConstantIV: constIV,
                            cryptByteBlock: cryptBlocks,
                            skipByteBlock: skipBlocks
                        )
                    }
                    sOff += sSz
                }
            }
            off += sz
        }
        return nil
    }

    static func decryptMediaSegment(
        data: Data,
        tenc: DashClearKeyProxy.TencInfo?,
        keyMap: [String: Data],
        fallbackKey: Data?,
        explicitIV: Data?
    ) -> Data {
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

    private static func parseMoof(
        _ b: inout [UInt8], start: Int, end: Int, ivSize: Int,
        defaultSampleSize: inout Int,
        sampleSizes: inout [Int],
        trunDataOffset: inout Int?,
        sampleIVs: inout [Data],
        subsamples: inout [[(Int, Int)]]
    ) {
        var off = start
        while off + 8 <= end {
            let sz = Int(readU32(b, off))
            let tp = readFourCC(b, off + 4)
            guard sz >= 8 && off + sz <= end else { break }
            if tp == "traf" {
                parseMoof(&b, start: off + 8, end: off + sz, ivSize: ivSize,
                          defaultSampleSize: &defaultSampleSize, sampleSizes: &sampleSizes,
                          trunDataOffset: &trunDataOffset, sampleIVs: &sampleIVs, subsamples: &subsamples)
            } else if tp == "tfhd" && sz >= 16 {
                let flags = Int(readU24(b, off + 9))
                var p = off + 16
                if (flags & 0x01) != 0 { p += 8 }
                if (flags & 0x02) != 0 { p += 4 }
                if (flags & 0x08) != 0 { p += 4 }
                if (flags & 0x10) != 0 && p + 4 <= off + sz {
                    defaultSampleSize = Int(readU32(b, p))
                }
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
                    } else {
                        sampleSizes.append(defaultSampleSize)
                    }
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
                    } else {
                        sampleIVs.append(Data())
                    }
                    if useSubsamples && p + 2 <= off + sz {
                        let subCount = Int(readU16(b, p))
                        p += 2
                        var entries: [(Int, Int)] = []
                        for _ in 0..<subCount {
                            if p + 6 <= off + sz {
                                let clear = Int(readU16(b, p))
                                let prot = Int(readU32(b, p + 2))
                                entries.append((clear, prot))
                                p += 6
                            }
                        }
                        subsamples.append(entries)
                    } else {
                        subsamples.append([])
                    }
                }
                // Neutralize senc in place (keeps trun data_offset exact!)
                overwriteFourCC(&b, off + 4, "free")
            } else if tp == "saiz" || tp == "saio" || tp == "pssh" {
                overwriteFourCC(&b, off + 4, "free")
            }
            off += sz
        }
    }

    private static func decryptSample(
        _ b: inout [UInt8], offset: Int, size: Int, key: Data, iv: Data,
        tenc: DashClearKeyProxy.TencInfo, subsamples: [(Int, Int)]
    ) {
        var iv16 = [UInt8](repeating: 0, count: 16)
        let ivBytes = [UInt8](iv)
        for i in 0..<min(16, ivBytes.count) { iv16[i] = ivBytes[i] }

        if tenc.scheme == "cbcs" {
            // AES-128-CBC pattern decryption
            if subsamples.isEmpty {
                cbcsDecrypt(&b, offset: offset, length: size, key: key, iv: iv16,
                            cryptBlocks: Int(tenc.cryptByteBlock), skipBlocks: Int(tenc.skipByteBlock))
            } else {
                var pos = offset
                for (clear, prot) in subsamples {
                    pos += clear
                    if prot > 0 && pos + prot <= offset + size {
                        cbcsDecrypt(&b, offset: pos, length: prot, key: key, iv: iv16,
                                    cryptBlocks: Int(tenc.cryptByteBlock), skipBlocks: Int(tenc.skipByteBlock))
                    }
                    pos += prot
                }
            }
        } else {
            // CENC AES-128-CTR
            var cryptor: CCCryptorRef? = nil
            let keyBytes = [UInt8](key)
            guard CCCryptorCreateWithMode(
                CCOperation(kCCDecrypt),
                CCMode(kCCModeCTR),
                CCAlgorithm(kCCAlgorithmAES),
                CCPadding(ccNoPadding),
                iv16,
                keyBytes,
                keyBytes.count,
                nil, 0, 0,
                CCModeOptions(kCCModeOptionCTR_BE),
                &cryptor
            ) == kCCSuccess, let c = cryptor else { return }
            defer { CCCryptorRelease(c) }

            if subsamples.isEmpty {
                ctrUpdate(c, &b, offset: offset, length: size)
            } else {
                var pos = offset
                for (clear, prot) in subsamples {
                    pos += clear
                    if prot > 0 && pos + prot <= offset + size {
                        ctrUpdate(c, &b, offset: pos, length: prot)
                    }
                    pos += prot
                }
            }
        }
    }

    private static func ctrUpdate(_ c: CCCryptorRef, _ b: inout [UInt8], offset: Int, length: Int) {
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
        guard CCCryptorCreateWithMode(
            CCOperation(kCCDecrypt),
            CCMode(kCCModeCBC),
            CCAlgorithm(kCCAlgorithmAES),
            CCPadding(ccNoPadding),
            iv,
            keyBytes,
            keyBytes.count,
            nil, 0, 0, 0,
            &cryptor
        ) == kCCSuccess, let c = cryptor else { return }
        defer { CCCryptorRelease(c) }

        if cryptBlocks == 0 && skipBlocks == 0 {
            let fullLen = (length / 16) * 16
            ctrUpdate(c, &b, offset: offset, length: fullLen)
            return
        }
        var p = 0
        let end = (length / 16) * 16
        while p < end {
            let chunk = min(cryptBlocks * 16, end - p)
            if chunk > 0 { ctrUpdate(c, &b, offset: offset + p, length: chunk) }
            p += (cryptBlocks + skipBlocks) * 16
        }
    }

    private static func readU16(_ b: [UInt8], _ o: Int) -> UInt16 {
        (UInt16(b[o]) << 8) | UInt16(b[o + 1])
    }
    private static func readU24(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 16) | (UInt32(b[o + 1]) << 8) | UInt32(b[o + 2])
    }
    private static func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }
    private static func writeU32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        b[o] = UInt8((v >> 24) & 0xFF)
        b[o + 1] = UInt8((v >> 16) & 0xFF)
        b[o + 2] = UInt8((v >> 8) & 0xFF)
        b[o + 3] = UInt8(v & 0xFF)
    }
    private static func readFourCC(_ b: [UInt8], _ o: Int) -> String {
        String(bytes: b[o..<(o + 4)], encoding: .ascii) ?? "    "
    }
    private static func overwriteFourCC(_ b: inout [UInt8], _ o: Int, _ code: String) {
        let bytes = Array(code.utf8)
        for i in 0..<min(4, bytes.count) { b[o + i] = bytes[i] }
    }
}

// MARK: - Lightweight Pure-Swift DASH (.mpd) XML Parser
final class DashManifestParser: NSObject, XMLParserDelegate {
    private let baseURL: URL
    private var mpdBaseURL: String = ""
    private var isLive = false
    private var videoTracks: [DashClearKeyProxy.TrackConfig] = []
    private var audioTracks: [DashClearKeyProxy.TrackConfig] = []
    private var defaultKids: Set<String> = []

    // Current parsing context
    private var curContentType = ""
    private var curMime = ""
    private var curLang = ""
    private var curAdaptInit = ""
    private var curAdaptMedia = ""
    private var curAdaptTimescale: Double = 1
    private var curAdaptDuration: Double = 0
    private var curAdaptStartNum: Int = 1
    private var curAdaptTimeline: [(Int64, Int64, Int)] = [] // (t, d, r)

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
    private var inRep = false
    private var inAdapt = false
    private var inBaseURL = false
    private var baseURLBuffer = ""

    private init(baseURL: URL) {
        self.baseURL = baseURL
        self.mpdBaseURL = baseURL.deletingLastPathComponent().absoluteString
        if !self.mpdBaseURL.hasSuffix("/") { self.mpdBaseURL += "/" }
    }

    static func parse(xml: String, baseURL: URL) -> ([DashClearKeyProxy.TrackConfig], [DashClearKeyProxy.TrackConfig], Bool, [String]) {
        guard let data = xml.data(using: .utf8) else { return ([], [], false, []) }
        let parserObj = DashManifestParser(baseURL: baseURL)
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parserObj
        xmlParser.parse()
        return (parserObj.videoTracks, parserObj.audioTracks, parserObj.isLive, Array(parserObj.defaultKids))
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attrs: [String: String] = [:]) {
        switch elementName {
        case "MPD":
            let type = (attrs["type"] ?? "static").lowercased()
            isLive = (type == "dynamic")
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
            curContentType = (attrs["contentType"] ?? "").lowercased()
            curMime = (attrs["mimeType"] ?? "").lowercased()
            curLang = attrs["lang"] ?? ""
            curAdaptInit = ""
            curAdaptMedia = ""
            curAdaptTimescale = 1
            curAdaptDuration = 0
            curAdaptStartNum = 1
            curAdaptTimeline = []
        case "Representation":
            inRep = true
            curRepId = attrs["id"] ?? UUID().uuidString.prefix(6).description
            curWidth = Int(attrs["width"] ?? "") ?? 0
            curHeight = Int(attrs["height"] ?? "") ?? 0
            curBandwidth = Int(attrs["bandwidth"] ?? "") ?? 500_000
            curCodecs = attrs["codecs"] ?? ""
            if let m = attrs["mimeType"] { curMime = m.lowercased() }
            curRepInit = ""
            curRepMedia = ""
            curRepTimescale = 0
            curRepDuration = 0
            curRepStartNum = 0
            curRepTimeline = []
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
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inBaseURL { baseURLBuffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "BaseURL" {
            inBaseURL = false
            let trimmed = baseURLBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !inAdapt && !inRep && !trimmed.isEmpty {
                if trimmed.lowercased().hasPrefix("http") {
                    mpdBaseURL = trimmed.hasSuffix("/") ? trimmed : "\(trimmed)/"
                } else if let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL.absoluteString {
                    mpdBaseURL = resolved.hasSuffix("/") ? resolved : "\(resolved)/"
                }
            }
        } else if elementName == "Representation" {
            buildTrack()
            inRep = false
        } else if elementName == "AdaptationSet" {
            inAdapt = false
        }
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

        let initResolved = resolveTemplate(initTpl, repId: curRepId, bandwidth: curBandwidth, number: startNum, time: 0)
        guard let initURL = resolveURL(initResolved) else { return }

        var segments: [DashClearKeyProxy.SegmentEntry] = []
        var avgDur = 4.0

        if !timeline.isEmpty {
            var curTime: Int64 = 0
            var num = startNum
            for (t, d, r) in timeline {
                if t >= 0 { curTime = t }
                let repeats = max(0, min(r, 120))
                let durSec = Double(d) / timescale
                if durSec > 0 { avgDur = durSec }
                for _ in 0...repeats {
                    let sPath = resolveTemplate(mediaTpl, repId: curRepId, bandwidth: curBandwidth, number: num, time: curTime)
                    if let u = resolveURL(sPath) {
                        segments.append(DashClearKeyProxy.SegmentEntry(url: u, durationSec: durSec, number: num))
                    }
                    curTime += d
                    num += 1
                    if segments.count >= 180 { break }
                }
                if segments.count >= 180 { break }
            }
        } else if segDur > 0 {
            let durSec = segDur / timescale
            avgDur = durSec
            let count = isLive ? 10 : 60
            for i in 0..<count {
                let num = startNum + i
                let sPath = resolveTemplate(mediaTpl, repId: curRepId, bandwidth: curBandwidth, number: num, time: Int64(Double(num) * segDur))
                if let u = resolveURL(sPath) {
                    segments.append(DashClearKeyProxy.SegmentEntry(url: u, durationSec: durSec, number: num))
                }
            }
        }

        guard !segments.isEmpty else { return }
        let safeId = curRepId.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "_", options: .regularExpression)
        let track = DashClearKeyProxy.TrackConfig(
            id: "\(isVideo ? "v" : "a")_\(safeId)_\(videoTracks.count + audioTracks.count)",
            isVideo: isVideo,
            width: curWidth,
            height: curHeight,
            bandwidth: curBandwidth,
            codecs: curCodecs,
            language: curLang,
            initURL: initURL,
            segments: isLive ? Array(segments.suffix(12)) : segments,
            isLive: isLive,
            targetDuration: avgDur
        )
        if isVideo { videoTracks.append(track) } else { audioTracks.append(track) }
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
                let formatted = String(format: "%0\(width)d", number)
                s = ns.replacingCharacters(in: m.range, with: formatted)
            }
        }
        return s
    }

    private func resolveURL(_ str: String) -> URL? {
        if str.lowercased().hasPrefix("http://") || str.lowercased().hasPrefix("https://") {
            return URL(string: str)
        }
        if let base = URL(string: mpdBaseURL) {
            return URL(string: str, relativeTo: base)?.absoluteURL
        }
        return URL(string: str, relativeTo: baseURL)?.absoluteURL
    }
}

// MARK: - Data Hex & Base64URL Helpers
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

    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    static func fromBase64URL(_ str: String) -> Data? {
        var b64 = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: b64)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
