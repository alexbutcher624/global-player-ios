import Foundation
import Network

/// Pure-Swift live HTTP MPEG-TS (.ts) -> rolling local HLS (.m3u8) transmuxer on 127.0.0.1.
/// Lets iOS hardware `AVPlayer` play raw Xtream / Livebox MPEG-TS live streams with
/// **100% genuine Apple System Picture-in-Picture (PiP)** — identical to local video files!
final class LocalLiveTsProxy {
    static let shared = LocalLiveTsProxy()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.globalplayer.tsproxy", qos: .userInitiated)
    private var port: UInt16 = 0
    private var streamTask: Task<Void, Never>? = nil
    private let lock = NSLock()

    struct TsSegment {
        let seq: Int
        let durationSec: Double
        let data: Data
    }

    private var segments: [TsSegment] = []
    private var nextSeq: Int = 1
    private var isStopped: Bool = true
    private var streamFailed: Bool = false

    func start(sourceURL: URL, headers: [String: String], urlSession: URLSession) async throws -> URL {
        stop()
        try ensureListenerStarted()

        lock.lock()
        segments.removeAll()
        nextSeq = 1
        isStopped = false
        streamFailed = false
        lock.unlock()

        streamTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.pumpStream(url: sourceURL, headers: headers, session: urlSession)
        }

        // Wait up to 6.5s for at least 1 real TS segment (~2s) so AVPlayer starts instantly!
        let deadline = Date().addingTimeInterval(6.5)
        while Date() < deadline {
            lock.lock()
            let ready = !segments.isEmpty
            let failed = streamFailed
            lock.unlock()
            if ready { break }
            if failed {
                stop()
                throw NSError(domain: "TsProxy", code: -2, userInfo: [NSLocalizedDescriptionKey: "Stream closed before sending MPEG-TS data."])
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }

        lock.lock()
        let hasSeg = !segments.isEmpty
        lock.unlock()
        guard hasSeg else {
            stop()
            throw NSError(domain: "TsProxy", code: -3, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for live MPEG-TS segments."])
        }

        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        guard let localURL = URL(string: "http://127.0.0.1:\(port)/live_\(stamp).m3u8") else {
            stop()
            throw NSError(domain: "TsProxy", code: -4, userInfo: [NSLocalizedDescriptionKey: "Could not construct local HLS URL."])
        }
        return localURL
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
        lock.lock()
        isStopped = true
        segments.removeAll()
        lock.unlock()
    }

    private func pumpStream(url: URL, headers: [String: String], session: URLSession) async {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue(headers["User-Agent"] ?? "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/5.0)", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        do {
            let (asyncBytes, resp) = try await session.bytes(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                lock.lock(); streamFailed = true; lock.unlock()
                return
            }

            var carry = Data()
            carry.reserveCapacity(1024 * 1024)
            var currentChunk = Data()
            currentChunk.reserveCapacity(2 * 1024 * 1024)
            var chunkStart = Date().timeIntervalSince1970
            var synced = false

            var readBuf = [UInt8]()
            readBuf.reserveCapacity(65536)

            for try await byte in asyncBytes {
                if Task.isCancelled { break }
                readBuf.append(byte)
                if readBuf.count < 32768 { continue }
                carry.append(contentsOf: readBuf)
                readBuf.removeAll(keepingCapacity: true)

                // Find 188-byte MPEG-TS packet sync (0x47 at i, i+188, i+376)
                if !synced {
                    if let syncIdx = findSyncOffset(carry) {
                        if syncIdx > 0 { carry.removeFirst(syncIdx) }
                        synced = true
                    } else {
                        if carry.count > 4096 { carry.removeAll(keepingCapacity: true) }
                        continue
                    }
                }

                // Consume complete 188-byte packets
                let fullPackets = carry.count / 188
                guard fullPackets > 0 else { continue }
                let consumeCount = fullPackets * 188
                let batch = carry.prefix(consumeCount)
                carry.removeFirst(consumeCount)

                let bytesArr = [UInt8](batch)
                var p = 0
                while p + 188 <= bytesArr.count {
                    // Check sync byte; resync if corrupted
                    if bytesArr[p] != 0x47 {
                        synced = false
                        break
                    }
                    let pid = ((Int(bytesArr[p + 1]) & 0x1F) << 8) | Int(bytesArr[p + 2])
                    let now = Date().timeIntervalSince1970
                    let elapsed = now - chunkStart

                    // Slice cleanly on PAT (PID 0x0000) after ~1.8s (or hard cap at 3.5s / 3MB)
                    if !currentChunk.isEmpty && ((elapsed >= 1.8 && pid == 0x0000) || elapsed >= 3.5 || currentChunk.count >= 3_000_000) {
                        let dur = max(1.0, min(6.0, elapsed))
                        pushSegment(data: currentChunk, duration: dur)
                        currentChunk.removeAll(keepingCapacity: true)
                        chunkStart = now
                    }
                    currentChunk.append(contentsOf: bytesArr[p..<(p + 188)])
                    p += 188
                }
            }
        } catch {
            lock.lock(); streamFailed = true; lock.unlock()
        }
    }

    private func findSyncOffset(_ data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 377 else { return nil }
        let limit = bytes.count - 376
        for i in 0..<limit {
            if bytes[i] == 0x47 && bytes[i + 188] == 0x47 && bytes[i + 376] == 0x47 {
                return i
            }
        }
        return nil
    }

    private func pushSegment(data: Data, duration: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else { return }
        let seg = TsSegment(seq: nextSeq, durationSec: duration, data: data)
        nextSeq += 1
        segments.append(seg)
        if segments.count > 12 {
            segments.removeFirst(segments.count - 12)
        }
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
            throw NSError(domain: "TsProxy", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to start local live TS proxy."])
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, err in
            guard let self, let data, err == nil,
                  let req = String(data: data, encoding: .utf8),
                  let firstLine = req.components(separatedBy: "\r\n").first else { conn.cancel(); return }
            let parts = firstLine.components(separatedBy: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = parts[1].components(separatedBy: "?").first ?? parts[1]

            if path.hasPrefix("/live_") && path.hasSuffix(".m3u8") {
                self.lock.lock()
                let snap = self.segments
                self.lock.unlock()
                let target = max(2, Int(ceil(snap.map(\.durationSec).max() ?? 3.0)))
                let mediaSeq = snap.first?.seq ?? 1
                var lines = [
                    "#EXTM3U",
                    "#EXT-X-VERSION:3",
                    "#EXT-X-TARGETDURATION:\(target)",
                    "#EXT-X-MEDIA-SEQUENCE:\(mediaSeq)"
                ]
                for s in snap {
                    lines.append(String(format: "#EXTINF:%.3f,", s.durationSec))
                    lines.append("/ts_\(s.seq).ts")
                }
                let body = Data((lines.joined(separator: "\n") + "\n").utf8)
                self.sendResponse(conn: conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: body)
            } else if path.hasPrefix("/ts_") && path.hasSuffix(".ts") {
                let numStr = String(path.dropFirst(4).dropLast(3))
                let seq = Int(numStr) ?? -1
                self.lock.lock()
                let seg = self.segments.first(where: { $0.seq == seq })
                self.lock.unlock()
                if let seg {
                    self.sendResponse(conn: conn, status: "200 OK", contentType: "video/mp2t", body: seg.data)
                } else {
                    self.sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                }
            } else {
                self.sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
            }
        }
    }

    private func sendResponse(conn: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-cache\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }
}
