import Foundation

/// Full MAG250/254/270 Stalker & Ministra Portal client.
/// Auto-probes standard portal endpoints (/portal.php, /server/load.php, /c/portal.php),
/// authenticates via MAC address handshake, loads Live/VOD/Series catalogs, and resolves
/// fresh temporary playback URLs on-demand via `create_link`.
enum StalkerClient {
    struct HandshakeResult {
        let endpointURL: String
        let token: String
    }

    static func normalizeMac(_ raw: String) -> String {
        let clean = raw.uppercased().replacingOccurrences(of: "-", with: ":").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean
    }

    static func candidateEndpoints(for rawHost: String) -> [String] {
        var s = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://\(s)"
        }
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix(".php") {
            return [s]
        }
        var base = s
        if base.lowercased().hasSuffix("/c") {
            base = String(base.dropLast(2))
        }
        return [
            "\(base)/portal.php",
            "\(base)/server/load.php",
            "\(base)/stalker_portal/server/load.php",
            "\(base)/c/portal.php"
        ]
    }

    static func handshake(source: IptvSource, session: URLSession) async throws -> HandshakeResult {
        let mac = normalizeMac(source.macAddress)
        guard !mac.isEmpty else {
            throw NSError(domain: "Stalker", code: -1, userInfo: [NSLocalizedDescriptionKey: "MAC address is required for Stalker Portal."])
        }
        let endpoints = !source.stalkerEndpoint.isEmpty ? [source.stalkerEndpoint] : candidateEndpoints(for: source.urlOrPath)
        var lastError: String = "Portal did not respond."

        for ep in endpoints {
            let urlStr = "\(ep)?type=stb&action=handshake&token=&JsHttpRequest=1-xml"
            guard let url = URL(string: urlStr) else { continue }
            var req = makeRequest(url: url, mac: mac, token: nil)
            req.timeoutInterval = 14
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let js = root["js"] as? [String: Any],
                   let token = js["token"] as? String, !token.isEmpty {
                    // Send profile registration (best effort, some portals require it)
                    await sendProfile(endpoint: ep, mac: mac, token: token, source: source, session: session)
                    return HandshakeResult(endpointURL: ep, token: token)
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
        throw NSError(domain: "Stalker", code: -2, userInfo: [NSLocalizedDescriptionKey: "Stalker handshake failed: \(lastError)"])
    }

    private static func sendProfile(endpoint: String, mac: String, token: String, source: IptvSource, session: URLSession) async {
        var comps = URLComponents(string: endpoint)
        var queryItems = [
            URLQueryItem(name: "type", value: "stb"),
            URLQueryItem(name: "action", value: "get_profile"),
            URLQueryItem(name: "hd", value: "1"),
            URLQueryItem(name: "stb_type", value: "MAG250"),
            URLQueryItem(name: "JsHttpRequest", value: "1-xml")
        ]
        if !source.serialNumber.isEmpty { queryItems.append(URLQueryItem(name: "sn", value: source.serialNumber)) }
        if !source.deviceId.isEmpty { queryItems.append(URLQueryItem(name: "device_id", value: source.deviceId)) }
        if !source.deviceId2.isEmpty { queryItems.append(URLQueryItem(name: "device_id2", value: source.deviceId2)) }
        if !source.signature.isEmpty { queryItems.append(URLQueryItem(name: "signature", value: source.signature)) }
        comps?.queryItems = queryItems
        guard let url = comps?.url else { return }
        let req = makeRequest(url: url, mac: mac, token: token)
        _ = try? await session.data(for: req)
    }

    static func fetchAll(source: IptvSource, session: URLSession) async throws -> ([PlaylistItem], String) {
        let hs = try await handshake(source: source, session: session)
        let mac = normalizeMac(source.macAddress)
        var items: [PlaylistItem] = []

        // 1. Live TV genres + all channels
        let genres = await fetchJsArray("\(hs.endpointURL)?type=itv&action=get_genres&JsHttpRequest=1-xml", mac: mac, token: hs.token, session: session)
        var genreMap: [String: String] = [:]
        for g in genres {
            let gid = strVal(g["id"])
            let title = strVal(g["title"])
            if !gid.isEmpty && !title.isEmpty { genreMap[gid] = title }
        }

        let liveChannels = await fetchDataArray("\(hs.endpointURL)?type=itv&action=get_all_channels&JsHttpRequest=1-xml", mac: mac, token: hs.token, session: session)
        for ch in liveChannels {
            let cid = strVal(ch["id"])
            let name = strVal(ch["name"])
            let cmd = strVal(ch["cmd"])
            guard !cid.isEmpty && !cmd.isEmpty else { continue }
            let gid = strVal(ch["tv_genre_id"])
            let logo = strVal(ch["logo"])
            let direct = extractCleanStreamURL(cmd)
            items.append(
                PlaylistItem(
                    id: "\(source.id)_st_live_\(cid)",
                    sourceId: source.id,
                    title: name.isEmpty ? "Channel \(cid)" : name,
                    streamUrl: direct,
                    group: genreMap[gid] ?? "Live TV",
                    logoUrl: logo.isEmpty ? nil : logo,
                    kind: .live,
                    tvgId: strVal(ch["xmltv_id"]),
                    stalkerCmd: cmd
                )
            )
        }

        // 2. VOD categories + first 3 pages of movies (fast load)
        let vodCats = await fetchJsArray("\(hs.endpointURL)?type=vod&action=get_categories&JsHttpRequest=1-xml", mac: mac, token: hs.token, session: session)
        var vodMap: [String: String] = [:]
        for c in vodCats {
            let id = strVal(c["id"])
            if !id.isEmpty { vodMap[id] = strVal(c["title"]) }
        }
        for page in 1...3 {
            let rows = await fetchDataArray("\(hs.endpointURL)?type=vod&action=get_ordered_list&category=*&p=\(page)&JsHttpRequest=1-xml", mac: mac, token: hs.token, session: session)
            if rows.isEmpty { break }
            for m in rows {
                let mid = strVal(m["id"])
                let name = strVal(m["name"])
                let cmd = strVal(m["cmd"])
                guard !mid.isEmpty && !cmd.isEmpty else { continue }
                let cid = strVal(m["category_id"])
                let poster = strVal(m["screenshot_uri"])
                items.append(
                    PlaylistItem(
                        id: "\(source.id)_st_vod_\(mid)",
                        sourceId: source.id,
                        title: name.isEmpty ? "Movie \(mid)" : name,
                        streamUrl: extractCleanStreamURL(cmd),
                        group: vodMap[cid] ?? "Movies",
                        logoUrl: poster.isEmpty ? nil : poster,
                        kind: .movie,
                        rating: strVal(m["rating_imdb"]).isEmpty ? nil : strVal(m["rating_imdb"]),
                        stalkerCmd: cmd
                    )
                )
            }
        }

        if items.isEmpty {
            throw NSError(domain: "Stalker", code: -3, userInfo: [NSLocalizedDescriptionKey: "Connected to Stalker Portal, but no channels or movies were returned for this MAC address."])
        }
        return (items, hs.endpointURL)
    }

    /// Resolves a fresh temporary playback URL right before playing a Stalker channel/movie.
    static func createLink(source: IptvSource, cmd: String, kind: IptvKind, session: URLSession) async throws -> URL {
        let hs = try await handshake(source: source, session: session)
        let mac = normalizeMac(source.macAddress)
        let typeParam = (kind == .movie) ? "vod" : ((kind == .series) ? "series" : "itv")
        guard var comps = URLComponents(string: hs.endpointURL) else {
            throw NSError(domain: "Stalker", code: -4, userInfo: [NSLocalizedDescriptionKey: "Invalid portal endpoint."])
        }
        comps.queryItems = [
            URLQueryItem(name: "type", value: typeParam),
            URLQueryItem(name: "action", value: "create_link"),
            URLQueryItem(name: "cmd", value: cmd),
            URLQueryItem(name: "series", value: ""),
            URLQueryItem(name: "forced_storage", value: "0"),
            URLQueryItem(name: "disable_ad", value: "0"),
            URLQueryItem(name: "JsHttpRequest", value: "1-xml")
        ]
        guard let url = comps.url else {
            throw NSError(domain: "Stalker", code: -4, userInfo: [NSLocalizedDescriptionKey: "Could not encode create_link URL."])
        }
        let req = makeRequest(url: url, mac: mac, token: hs.token)
        let (data, _) = try await session.data(for: req)
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let js = root["js"] as? [String: Any],
           let rawCmd = js["cmd"] as? String {
            let cleaned = extractCleanStreamURL(rawCmd)
            if let finalUrl = URL(string: cleaned) {
                return finalUrl
            }
        }
        let fallback = extractCleanStreamURL(cmd)
        if let u = URL(string: fallback) { return u }
        throw NSError(domain: "Stalker", code: -5, userInfo: [NSLocalizedDescriptionKey: "Stalker portal returned no playable stream link."])
    }

    static func extractCleanStreamURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["ffmpeg ", "ffrt ", "ffrt2 ", "ffrt3 ", "ffrt4 ", "auto "] {
            if s.lowercased().hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        if let httpRange = s.range(of: "http://", options: .caseInsensitive) ?? s.range(of: "https://", options: .caseInsensitive) {
            return String(s[httpRange.lowerBound...]).components(separatedBy: " ").first ?? s
        }
        return s
    }

    private static func makeRequest(url: URL, mac: String, token: String?) -> URLRequest {
        var req = URLRequest(url: url)
        let encodedMac = mac.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mac
        req.setValue("mac=\(encodedMac); stb_lang=en; timezone=GMT", forHTTPHeaderField: "Cookie")
        req.setValue("Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3", forHTTPHeaderField: "User-Agent")
        req.setValue("Model: MAG250; Link: WiFi", forHTTPHeaderField: "X-User-Agent")
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private static func fetchJsArray(_ urlStr: String, mac: String, token: String, session: URLSession) async -> [[String: Any]] {
        guard let url = URL(string: urlStr) else { return [] }
        let req = makeRequest(url: url, mac: mac, token: token)
        guard let (data, _) = try? await session.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["js"] as? [[String: Any]] else { return [] }
        return arr
    }

    private static func fetchDataArray(_ urlStr: String, mac: String, token: String, session: URLSession) async -> [[String: Any]] {
        guard let url = URL(string: urlStr) else { return [] }
        let req = makeRequest(url: url, mac: mac, token: token)
        guard let (data, _) = try? await session.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let arr = js["data"] as? [[String: Any]] else { return [] }
        return arr
    }

    private static func strVal(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }
}
