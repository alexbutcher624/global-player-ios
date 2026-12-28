import Foundation

struct ParsedPipeURL {
    let urlString: String
    let headers: [String: String]
}

enum PipeURLParser {
    /// Parses IPTV pipe syntax: `https://example.com/live.m3u8|User-Agent=Foo&Referer=Bar&Cookie=a=b`
    static func parse(_ raw: String) -> ParsedPipeURL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pipeIdx = trimmed.firstIndex(of: "|") else {
            return ParsedPipeURL(urlString: trimmed, headers: [:])
        }
        let baseURL = String(trimmed[..<pipeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let paramPart = String(trimmed[trimmed.index(after: pipeIdx)...])
        var headers: [String: String] = [:]
        for pair in paramPart.components(separatedBy: "&") {
            let trimmedPair = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmedPair.firstIndex(of: "=") else { continue }
            let key = String(trimmedPair[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawVal = String(trimmedPair[trimmedPair.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = rawVal.removingPercentEncoding ?? rawVal
            if !key.isEmpty && !val.isEmpty {
                headers[normalizeHeaderKey(key)] = val
            }
        }
        return ParsedPipeURL(urlString: baseURL, headers: headers)
    }

    private static func normalizeHeaderKey(_ raw: String) -> String {
        switch raw.lowercased() {
        case "user-agent", "useragent", "ua": return "User-Agent"
        case "referer", "referrer": return "Referer"
        case "origin": return "Origin"
        case "cookie": return "Cookie"
        case "authorization", "auth": return "Authorization"
        case "x-forwarded-for": return "X-Forwarded-For"
        default: return raw
        }
    }
}

enum PlaylistAutoParser {
    static func parse(content: String, sourceId: String) -> M3uParser.ParseResult {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("[playlist]") {
            return M3uParser.ParseResult(items: PlsParser.parse(content: trimmed, sourceId: sourceId), epgUrl: nil)
        }
        if lower.contains("<playlist") && lower.contains("<tracklist") {
            return M3uParser.ParseResult(items: XspfParser.parse(content: trimmed, sourceId: sourceId), epgUrl: nil)
        }
        return M3uParser.parse(content: trimmed, sourceId: sourceId)
    }
}

enum M3uParser {
    struct ParseResult {
        var items: [PlaylistItem]
        var epgUrl: String?
    }

    static func parse(content: String, sourceId: String) -> ParseResult {
        var items: [PlaylistItem] = []
        var epgUrl: String? = nil

        var pendingTitle = ""
        var pendingGroup = "General"
        var pendingLogo: String? = nil
        var pendingTvgId = ""
        var pendingHeaders: [String: String] = [:]
        var pendingDrm: DrmInfo? = nil

        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTM3U") {
                epgUrl = extractAttribute(line, name: "url-tvg") ?? extractAttribute(line, name: "x-tvg-url")
                continue
            }

            if line.hasPrefix("#EXTINF") {
                pendingGroup = extractAttribute(line, name: "group-title") ?? pendingGroup
                pendingLogo = extractAttribute(line, name: "tvg-logo")
                pendingTvgId = extractAttribute(line, name: "tvg-id") ?? ""
                pendingTitle = extractInfTitleIgnoringQuotes(line)
                if pendingTitle.isEmpty {
                    pendingTitle = extractAttribute(line, name: "tvg-name") ?? "Channel"
                }
                continue
            }

            if line.hasPrefix("#EXTGRP:") {
                let grp = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
                if !grp.isEmpty { pendingGroup = grp }
                continue
            }

            if line.hasPrefix("#EXTVLCOPT:") {
                let opt = String(line.dropFirst("#EXTVLCOPT:".count))
                let optLower = opt.lowercased()
                if optLower.hasPrefix("http-user-agent=") {
                    pendingHeaders["User-Agent"] = String(opt.dropFirst("http-user-agent=".count))
                } else if optLower.hasPrefix("http-referrer=") {
                    pendingHeaders["Referer"] = String(opt.dropFirst("http-referrer=".count))
                } else if optLower.hasPrefix("http-origin=") {
                    pendingHeaders["Origin"] = String(opt.dropFirst("http-origin=".count))
                } else if optLower.hasPrefix("http-cookie=") {
                    pendingHeaders["Cookie"] = String(opt.dropFirst("http-cookie=".count))
                }
                continue
            }

            if line.hasPrefix("#EXTHTTP:") {
                let jsonStr = String(line.dropFirst("#EXTHTTP:".count)).trimmingCharacters(in: .whitespaces)
                if let d = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String] {
                    for (k, v) in obj { pendingHeaders[k] = v }
                }
                continue
            }

            if line.hasPrefix("#KODIPROP:") {
                let prop = String(line.dropFirst("#KODIPROP:".count))
                let lower = prop.lowercased()
                if lower.hasPrefix("inputstream.adaptive.license_type=") {
                    let typeVal = String(prop.dropFirst("inputstream.adaptive.license_type=".count)).lowercased()
                    var info = pendingDrm ?? DrmInfo()
                    if typeVal.contains("clearkey") || typeVal.contains("org.w3.clearkey") {
                        info.scheme = .clearkey
                    } else if typeVal.contains("widevine") {
                        info.scheme = .widevine
                    } else if typeVal.contains("playready") {
                        info.scheme = .playready
                    } else if typeVal.contains("fairplay") {
                        info.scheme = .fairplay
                    }
                    pendingDrm = info
                } else if lower.hasPrefix("inputstream.adaptive.license_key=") {
                    let keyVal = String(prop.dropFirst("inputstream.adaptive.license_key=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    var info = pendingDrm ?? DrmInfo()
                    info.licenseUrlOrKey = keyVal
                    if info.scheme == .none && (keyVal.hasPrefix("{") || keyVal.contains(":")) && !keyVal.lowercased().hasPrefix("http") {
                        info.scheme = .clearkey
                    }
                    if info.scheme == .clearkey {
                        populateClearKeyFields(&info, raw: keyVal)
                    }
                    pendingDrm = info
                } else if lower.hasPrefix("inputstream.adaptive.stream_headers=") {
                    let rawHdr = String(prop.dropFirst("inputstream.adaptive.stream_headers=".count))
                    let parsed = PipeURLParser.parse("x|\(rawHdr)")
                    for (k, v) in parsed.headers { pendingHeaders[k] = v }
                }
                continue
            }

            if line.hasPrefix("#") { continue }

            // Actual stream URL line
            let parsed = PipeURLParser.parse(line)
            guard !parsed.urlString.isEmpty else { continue }
            var mergedHeaders = pendingHeaders
            for (k, v) in parsed.headers { mergedHeaders[k] = v }

            let lowerUrl = parsed.urlString.lowercased()
            let lowerGroup = pendingGroup.lowercased()
            let kind: IptvKind
            if lowerUrl.contains("/series/") || lowerGroup.contains("series") {
                kind = .series
            } else if lowerUrl.contains("/movie/") || lowerGroup.contains("movie") || lowerGroup.contains("vod") || lowerGroup.contains("film") {
                kind = .movie
            } else {
                kind = .live
            }

            let title = pendingTitle.isEmpty ? (URL(string: parsed.urlString)?.lastPathComponent ?? "Stream") : pendingTitle
            let stableId = "\(sourceId)_\(items.count)_\(abs(parsed.urlString.hashValue))"
            items.append(
                PlaylistItem(
                    id: stableId,
                    sourceId: sourceId,
                    title: title,
                    streamUrl: parsed.urlString,
                    group: pendingGroup.isEmpty ? "General" : pendingGroup,
                    logoUrl: pendingLogo,
                    kind: kind,
                    tvgId: pendingTvgId,
                    httpHeaders: mergedHeaders,
                    drmInfo: pendingDrm
                )
            )

            // Reset per-item metadata
            pendingTitle = ""
            pendingGroup = "General"
            pendingLogo = nil
            pendingTvgId = ""
            pendingHeaders = [:]
            pendingDrm = nil
        }

        return ParseResult(items: items, epgUrl: epgUrl)
    }

    static func populateClearKeyFields(_ info: inout DrmInfo, raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            let dict = DashClearKeyProxy.parseClearKeyJSON(trimmed)
            for (kid, keyData) in dict {
                if info.keyIdHex.isEmpty {
                    info.keyIdHex = kid
                    info.keyHex = keyData.hexString
                } else {
                    info.extraKeys[kid] = keyData.hexString
                }
            }
            return
        }
        guard !trimmed.lowercased().hasPrefix("http") else { return }
        for pair in trimmed.components(separatedBy: ",") {
            let parts = pair.trimmingCharacters(in: .whitespaces).components(separatedBy: ":")
            guard parts.count >= 2 else { continue }
            let kidNorm = normalizeKeyToHex(parts[0])
            let keyNorm = normalizeKeyToHex(parts[1])
            guard !kidNorm.isEmpty && !keyNorm.isEmpty else { continue }
            if info.keyIdHex.isEmpty {
                info.keyIdHex = kidNorm
                info.keyHex = keyNorm
            } else {
                info.extraKeys[kidNorm] = keyNorm
            }
            if parts.count >= 3 {
                let ivNorm = normalizeKeyToHex(parts[2])
                if !ivNorm.isEmpty { info.clearKeyIvHex = ivNorm }
            }
        }
    }

    private static func normalizeKeyToHex(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "")
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if cleaned.count == 32 && cleaned.unicodeScalars.allSatisfy({ hexChars.contains($0) }) {
            return cleaned.lowercased()
        }
        if let d = Data.fromBase64URL(cleaned), d.count == 16 {
            return d.hexString
        }
        return cleaned.lowercased()
    }

    /// Correctly skips commas inside double-quoted `#EXTINF` attributes like `group-title="News, UK"`.
    private static func extractInfTitleIgnoringQuotes(_ line: String) -> String {
        var inQuotes = false
        var lastCommaOutsideQuotes: String.Index? = nil
        var idx = line.startIndex
        while idx < line.endIndex {
            let c = line[idx]
            if c == "\"" {
                inQuotes.toggle()
            } else if c == "," && !inQuotes {
                lastCommaOutsideQuotes = idx
            }
            idx = line.index(after: idx)
        }
        guard let comma = lastCommaOutsideQuotes else { return "" }
        return String(line[line.index(after: comma)...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractAttribute(_ line: String, name: String) -> String? {
        let pattern = "\(name)=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let val = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}

enum PlsParser {
    static func parse(content: String, sourceId: String) -> [PlaylistItem] {
        var files: [Int: String] = [:]
        var titles: [Int: String] = [:]
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).lowercased()
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("file"), let n = Int(key.dropFirst(4)) { files[n] = val }
            else if key.hasPrefix("title"), let n = Int(key.dropFirst(5)) { titles[n] = val }
        }
        return files.keys.sorted().compactMap { n in
            guard let url = files[n], !url.isEmpty else { return nil }
            let title = titles[n] ?? "Stream \(n)"
            return PlaylistItem(id: "\(sourceId)_pls_\(n)", sourceId: sourceId, title: title, streamUrl: url, group: "Playlist", kind: .live)
        }
    }
}

enum XspfParser {
    static func parse(content: String, sourceId: String) -> [PlaylistItem] {
        let helper = XspfDelegate(sourceId: sourceId)
        guard let data = content.data(using: .utf8) else { return [] }
        let xml = XMLParser(data: data)
        xml.delegate = helper
        xml.parse()
        return helper.items
    }

    private final class XspfDelegate: NSObject, XMLParserDelegate {
        let sourceId: String
        var items: [PlaylistItem] = []
        var curTag = ""
        var curTitle = ""
        var curLoc = ""
        var curImg = ""
        init(sourceId: String) { self.sourceId = sourceId }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            curTag = elementName.lowercased()
            if curTag == "track" { curTitle = ""; curLoc = ""; curImg = "" }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            switch curTag {
            case "title": curTitle += string
            case "location": curLoc += string
            case "image": curImg += string
            default: break
            }
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName.lowercased() == "track" {
                let loc = curLoc.trimmingCharacters(in: .whitespacesAndNewlines)
                if !loc.isEmpty {
                    let t = curTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let img = curImg.trimmingCharacters(in: .whitespacesAndNewlines)
                    items.append(PlaylistItem(
                        id: "\(sourceId)_xspf_\(items.count)",
                        sourceId: sourceId,
                        title: t.isEmpty ? "Stream" : t,
                        streamUrl: loc,
                        group: "Playlist",
                        logoUrl: img.isEmpty ? nil : img,
                        kind: .live
                    ))
                }
            }
            curTag = ""
        }
    }
}

enum XtreamClient {
    struct Credentials {
        let base: String
        let rawUser: String
        let rawPass: String
        var encUser: String { rawUser.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? rawUser }
        var encPass: String { rawPass.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? rawPass }
        var apiBase: String { "\(base)/player_api.php?username=\(encUser)&password=\(encPass)" }
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://\(s)"
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Accepts either bare `http://host:port` + credentials OR a pasted `get.php` / `player_api.php` URL.
    static func resolveCredentials(source: IptvSource) -> Credentials {
        let normalized = normalizeBaseURL(source.urlOrPath)
        var user = source.username.trimmingCharacters(in: .whitespacesAndNewlines)
        var pass = source.password.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = normalized

        if let comps = URLComponents(string: normalized),
           let scheme = comps.scheme,
           let host = comps.host {
            let lowerPath = comps.path.lowercased()
            if lowerPath.contains("get.php") || lowerPath.contains("player_api.php") || lowerPath.contains("panel_api.php") {
                let portPart = comps.port.map { ":\($0)" } ?? ""
                base = "\(scheme)://\(host)\(portPart)"
                if let qItems = comps.queryItems {
                    if user.isEmpty, let u = qItems.first(where: { $0.name.lowercased() == "username" })?.value {
                        user = u.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if pass.isEmpty, let p = qItems.first(where: { $0.name.lowercased() == "password" })?.value {
                        pass = p.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
        }
        while base.hasSuffix("/") { base.removeLast() }
        return Credentials(base: base, rawUser: user, rawPass: pass)
    }

    static func fetchAll(
        source: IptvSource,
        session: URLSession,
        preferredExt: XtreamLiveExt
    ) async throws -> [PlaylistItem] {
        let creds = resolveCredentials(source: source)
        let primaryExt = (preferredExt == .m3u8) ? "m3u8" : "ts"
        let altExt = (preferredExt == .m3u8) ? "ts" : "m3u8"

        // Fetch sequentially with brief spacing so max_connections=1 and rate-limited panels
        // never drop get_vod_streams or get_series!
        let liveCatRows = await fetchJsonRows("\(creds.apiBase)&action=get_live_categories", session: session)
        let liveCats = buildCategoryMap(liveCatRows)
        try? await Task.sleep(nanoseconds: 120_000_000)

        let liveRows = await fetchJsonRows("\(creds.apiBase)&action=get_live_streams", session: session)
        var items: [PlaylistItem] = parseLiveRows(liveRows, sourceId: source.id, creds: creds, cats: liveCats, primaryExt: primaryExt, altExt: altExt)

        try? await Task.sleep(nanoseconds: 180_000_000)
        let vodItems = await fetchVodItemsInternal(sourceId: source.id, creds: creds, session: session)
        items.append(contentsOf: vodItems)

        try? await Task.sleep(nanoseconds: 180_000_000)
        let seriesItems = await fetchSeriesItemsInternal(sourceId: source.id, creds: creds, session: session)
        items.append(contentsOf: seriesItems)

        if items.isEmpty {
            throw NSError(domain: "XtreamClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Server returned no channels, movies, or series. Check host, username, and password."])
        }
        return items
    }

    static func fetchVodItems(source: IptvSource, session: URLSession) async -> [PlaylistItem] {
        let creds = resolveCredentials(source: source)
        return await fetchVodItemsInternal(sourceId: source.id, creds: creds, session: session)
    }

    static func fetchSeriesItems(source: IptvSource, session: URLSession) async -> [PlaylistItem] {
        let creds = resolveCredentials(source: source)
        return await fetchSeriesItemsInternal(sourceId: source.id, creds: creds, session: session)
    }

    private static func fetchVodItemsInternal(sourceId: String, creds: Credentials, session: URLSession) async -> [PlaylistItem] {
        let vodCatRows = await fetchJsonRows("\(creds.apiBase)&action=get_vod_categories", session: session)
        let vodCats = buildCategoryMap(vodCatRows)
        try? await Task.sleep(nanoseconds: 120_000_000)

        var vodRows = await fetchJsonRows("\(creds.apiBase)&action=get_vod_streams", session: session)

        // Fallback: if panel disables or drops global get_vod_streams, fetch category-by-category!
        if vodRows.isEmpty && !vodCatRows.isEmpty {
            var seenIds = Set<String>()
            var collected: [[String: Any]] = []
            for cat in vodCatRows.prefix(40) {
                let cid = stringVal(cat["category_id"])
                guard !cid.isEmpty else { continue }
                let encCid = cid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cid
                let catRows = await fetchJsonRows("\(creds.apiBase)&action=get_vod_streams&category_id=\(encCid)", session: session)
                for r in catRows {
                    let sid = stringVal(r["stream_id"]).ifEmpty(stringVal(r["vod_id"])).ifEmpty(stringVal(r["id"]))
                    if !sid.isEmpty && seenIds.insert(sid).inserted {
                        collected.append(r)
                    }
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            vodRows = collected
        }

        return parseVodRows(vodRows, sourceId: sourceId, creds: creds, cats: vodCats)
    }

    private static func fetchSeriesItemsInternal(sourceId: String, creds: Credentials, session: URLSession) async -> [PlaylistItem] {
        let seriesCatRows = await fetchJsonRows("\(creds.apiBase)&action=get_series_categories", session: session)
        let seriesCats = buildCategoryMap(seriesCatRows)
        try? await Task.sleep(nanoseconds: 120_000_000)

        var seriesRows = await fetchJsonRows("\(creds.apiBase)&action=get_series", session: session)

        // Fallback: if global get_series returns empty, fetch per category!
        if seriesRows.isEmpty && !seriesCatRows.isEmpty {
            var seenIds = Set<String>()
            var collected: [[String: Any]] = []
            for cat in seriesCatRows.prefix(40) {
                let cid = stringVal(cat["category_id"])
                guard !cid.isEmpty else { continue }
                let encCid = cid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cid
                let catRows = await fetchJsonRows("\(creds.apiBase)&action=get_series&category_id=\(encCid)", session: session)
                for r in catRows {
                    let sid = stringVal(r["series_id"]).ifEmpty(stringVal(r["id"]))
                    if !sid.isEmpty && seenIds.insert(sid).inserted {
                        collected.append(r)
                    }
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            seriesRows = collected
        }

        return parseSeriesRows(seriesRows, sourceId: sourceId, cats: seriesCats)
    }

    private static func parseLiveRows(
        _ rows: [[String: Any]],
        sourceId: String,
        creds: Credentials,
        cats: [String: String],
        primaryExt: String,
        altExt: String
    ) -> [PlaylistItem] {
        var out: [PlaylistItem] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            let sid = stringVal(row["stream_id"]).ifEmpty(stringVal(row["id"]))
            guard !sid.isEmpty else { continue }
            let name = stringVal(row["name"]).ifEmpty(stringVal(row["title"])).ifEmpty("Channel \(sid)")
            let catId = stringVal(row["category_id"])
            let group = cats[catId] ?? "Live TV"
            let icon = stringVal(row["stream_icon"])
            let epgId = stringVal(row["epg_channel_id"])
            out.append(
                PlaylistItem(
                    id: "\(sourceId)_live_\(sid)",
                    sourceId: sourceId,
                    title: name,
                    streamUrl: "\(creds.base)/live/\(creds.encUser)/\(creds.encPass)/\(sid).\(primaryExt)",
                    alternateUrl: "\(creds.base)/live/\(creds.encUser)/\(creds.encPass)/\(sid).\(altExt)",
                    group: group,
                    logoUrl: icon.isEmpty ? nil : icon,
                    kind: .live,
                    tvgId: epgId,
                    containerExt: primaryExt
                )
            )
        }
        return out
    }

    private static func parseVodRows(
        _ rows: [[String: Any]],
        sourceId: String,
        creds: Credentials,
        cats: [String: String]
    ) -> [PlaylistItem] {
        var out: [PlaylistItem] = []
        out.reserveCapacity(rows.count)
        var seen = Set<String>()
        for row in rows {
            let sid = stringVal(row["stream_id"]).ifEmpty(stringVal(row["vod_id"])).ifEmpty(stringVal(row["id"]))
            guard !sid.isEmpty, seen.insert(sid).inserted else { continue }
            let name = stringVal(row["name"]).ifEmpty(stringVal(row["title"])).ifEmpty("Movie \(sid)")
            let catId = stringVal(row["category_id"])
            let group = cats[catId] ?? "Movies"
            let icon = stringVal(row["stream_icon"])
                .ifEmpty(stringVal(row["movie_image"]))
                .ifEmpty(stringVal(row["cover"]))
                .ifEmpty(stringVal(row["cover_big"]))
            var ext = stringVal(row["container_extension"]).ifEmpty(stringVal(row["ext"])).lowercased()
            if ext.hasPrefix(".") { ext.removeFirst() }
            if ext.isEmpty || ext == "null" { ext = "mp4" }
            let rating = stringVal(row["rating"])
            out.append(
                PlaylistItem(
                    id: "\(sourceId)_vod_\(sid)",
                    sourceId: sourceId,
                    title: name,
                    streamUrl: "\(creds.base)/movie/\(creds.encUser)/\(creds.encPass)/\(sid).\(ext)",
                    group: group,
                    logoUrl: icon.isEmpty ? nil : icon,
                    kind: .movie,
                    containerExt: ext,
                    rating: rating.isEmpty ? nil : rating
                )
            )
        }
        return out
    }

    private static func parseSeriesRows(
        _ rows: [[String: Any]],
        sourceId: String,
        cats: [String: String]
    ) -> [PlaylistItem] {
        var out: [PlaylistItem] = []
        out.reserveCapacity(rows.count)
        var seen = Set<String>()
        for row in rows {
            let sid = stringVal(row["series_id"]).ifEmpty(stringVal(row["id"]))
            guard !sid.isEmpty, seen.insert(sid).inserted else { continue }
            let name = stringVal(row["name"]).ifEmpty(stringVal(row["title"])).ifEmpty("Series \(sid)")
            let catId = stringVal(row["category_id"])
            let group = cats[catId] ?? "Series"
            let cover = stringVal(row["cover"])
                .ifEmpty(stringVal(row["cover_big"]))
                .ifEmpty(stringVal(row["stream_icon"]))
                .ifEmpty(stringVal(row["movie_image"]))
            let rating = stringVal(row["rating"])
            out.append(
                PlaylistItem(
                    id: "\(sourceId)_ser_\(sid)",
                    sourceId: sourceId,
                    title: name,
                    streamUrl: "",
                    group: group,
                    logoUrl: cover.isEmpty ? nil : cover,
                    kind: .series,
                    seriesId: sid,
                    rating: rating.isEmpty ? nil : rating
                )
            )
        }
        return out
    }

    static func fetchSeriesEpisodes(source: IptvSource, seriesId: String, session: URLSession) async throws -> [SeriesEpisode] {
        let creds = resolveCredentials(source: source)
        guard let url = URL(string: "\(creds.apiBase)&action=get_series_info&series_id=\(seriesId)") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 45
        req.setValue("IPTVSmartersPro/1.0 (iOS; GlobalPlayer/6.0)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: req)
        let cleaned = stripLeadingJunk(data)
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let episodesDict = root["episodes"] as? [String: Any] else { return [] }
        var out: [SeriesEpisode] = []
        for (seasonKey, val) in episodesDict {
            let sNum = Int(seasonKey) ?? 1
            let list: [[String: Any]]
            if let arr = val as? [[String: Any]] {
                list = arr
            } else if let obj = val as? [String: Any] {
                list = sortedDictValues(obj)
            } else {
                continue
            }
            for ep in list {
                let eid = stringVal(ep["id"])
                guard !eid.isEmpty else { continue }
                let eNum = Int(stringVal(ep["episode_num"])) ?? 1
                var ext = stringVal(ep["container_extension"]).lowercased()
                if ext.hasPrefix(".") { ext.removeFirst() }
                if ext.isEmpty || ext == "null" { ext = "mp4" }
                let title = stringVal(ep["title"]).ifEmpty("S\(sNum)E\(eNum)")
                let info = ep["info"] as? [String: Any]
                let dur = stringVal(info?["duration"])
                out.append(SeriesEpisode(
                    id: eid,
                    title: title,
                    season: sNum,
                    episodeNum: eNum,
                    streamUrl: "\(creds.base)/series/\(creds.encUser)/\(creds.encPass)/\(eid).\(ext)",
                    durationLabel: dur,
                    containerExt: ext
                ))
            }
        }
        return out.sorted { ($0.season, $0.episodeNum) < ($1.season, $1.episodeNum) }
    }

    static func fetchAccountInfo(source: IptvSource, session: URLSession) async -> XtreamAccountInfo? {
        let creds = resolveCredentials(source: source)
        guard let url = URL(string: creds.apiBase) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("IPTVSmartersPro/1.0 (iOS; GlobalPlayer/6.0)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: req) else { return nil }
        let cleaned = stripLeadingJunk(data)
        guard let root = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let info = root["user_info"] as? [String: Any] else { return nil }
        let status = stringVal(info["status"])
        let activeCons = stringVal(info["active_cons"])
        let maxCons = stringVal(info["max_connections"])
        let expRaw = stringVal(info["exp_date"])
        var expText = "Unlimited"
        if let ts = Double(expRaw), ts > 1_000_000 {
            let df = DateFormatter()
            df.dateStyle = .medium
            expText = df.string(from: Date(timeIntervalSince1970: ts))
        }
        return XtreamAccountInfo(status: status, expDateText: expText, activeCons: activeCons, maxConnections: maxCons)
    }

    private static func fetchJsonRows(_ urlStr: String, session: URLSession) async -> [[String: Any]] {
        guard let url = URL(string: urlStr) else { return [] }
        let backoffs: [UInt64] = [500_000_000, 1_200_000_000]
        for attempt in 0...2 {
            var req = URLRequest(url: url)
            req.timeoutInterval = 90
            req.setValue("IPTVSmartersPro/1.0 (iOS; GlobalPlayer/6.0)", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if http.statusCode == 429 || (500..<600).contains(http.statusCode) {
                        if attempt < backoffs.count {
                            try? await Task.sleep(nanoseconds: backoffs[attempt])
                            continue
                        }
                        return []
                    }
                    guard (200..<300).contains(http.statusCode) else { return [] }
                }
                let cleaned = stripLeadingJunk(data)
                guard !cleaned.isEmpty else {
                    if attempt < backoffs.count {
                        try? await Task.sleep(nanoseconds: backoffs[attempt])
                        continue
                    }
                    return []
                }
                let parsed = parseRows(from: cleaned)
                if !parsed.isEmpty { return parsed }
                return []
            } catch {
                if attempt < backoffs.count {
                    try? await Task.sleep(nanoseconds: backoffs[attempt])
                    continue
                }
                return []
            }
        }
        return []
    }

    private static func stripLeadingJunk(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        var start = data.startIndex
        // Skip UTF-8 BOM
        if data.count >= 3 && data[start] == 0xEF && data[data.index(start, offsetBy: 1)] == 0xBB && data[data.index(start, offsetBy: 2)] == 0xBF {
            start = data.index(start, offsetBy: 3)
        }
        // Skip leading whitespace or PHP notices before first '[' or '{'
        while start < data.endIndex {
            let b = data[start]
            if b == 0x5B || b == 0x7B { break } // '[' or '{'
            start = data.index(after: start)
        }
        return start < data.endIndex ? data[start...] : Data()
    }

    private static func parseRows(from data: Data) -> [[String: Any]] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let arr = json as? [[String: Any]] {
            return arr
        }
        if let dict = json as? [String: Any] {
            for key in ["data", "streams", "movies", "vod", "series", "results", "categories", "items"] {
                if let nestedArr = dict[key] as? [[String: Any]] {
                    return nestedArr
                }
                if let nestedObj = dict[key] as? [String: Any] {
                    let vals = sortedDictValues(nestedObj)
                    if !vals.isEmpty { return vals }
                }
            }
            return sortedDictValues(dict)
        }
        return []
    }

    private static func sortedDictValues(_ dict: [String: Any]) -> [[String: Any]] {
        let sortedKeys = dict.keys.sorted { a, b in
            if let ia = Int(a), let ib = Int(b) { return ia < ib }
            return a < b
        }
        var out: [[String: Any]] = []
        for k in sortedKeys {
            if let row = dict[k] as? [String: Any] {
                out.append(row)
            }
        }
        return out
    }

    private static func buildCategoryMap(_ rows: [[String: Any]]) -> [String: String] {
        var map: [String: String] = [:]
        for r in rows {
            let id = stringVal(r["category_id"]).ifEmpty(stringVal(r["id"]))
            let name = stringVal(r["category_name"]).ifEmpty(stringVal(r["name"]))
            if !id.isEmpty && !name.isEmpty { map[id] = name }
        }
        return map
    }

    private static func stringVal(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : self
    }
}

enum SubtitleParser {
    static func parse(_ content: String) -> [SubtitleCue] {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        for block in blocks {
            let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[arrowIdx].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1]) else { continue }
            let textLines = Array(lines[(arrowIdx + 1)...]).joined(separator: "\n")
            let cleaned = stripTags(textLines)
            if !cleaned.isEmpty { cues.append(SubtitleCue(startMs: start, endMs: end, text: cleaned)) }
        }
        return cues.sorted { $0.startMs < $1.startMs }
    }

    private static func parseTimestamp(_ raw: String) -> Int64? {
        let token = raw.trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
        let clean = token.replacingOccurrences(of: ",", with: ".")
        let parts = clean.components(separatedBy: ":")
        guard parts.count >= 2 else { return nil }
        let secParts = parts.last!.components(separatedBy: ".")
        let secs = Int64(secParts[0]) ?? 0
        let ms: Int64
        if secParts.count > 1 {
            let frac = secParts[1].padding(toLength: 3, withPad: "0", startingAt: 0)
            ms = Int64(frac.prefix(3)) ?? 0
        } else { ms = 0 }
        let mins = Int64(parts[parts.count - 2]) ?? 0
        let hrs = parts.count >= 3 ? (Int64(parts[parts.count - 3]) ?? 0) : 0
        return ((hrs * 3600 + mins * 60 + secs) * 1000) + ms
    }

    private static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{[^}]+\\}", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum LyricsParser {
    static func parseLrc(_ content: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,3}))?\\]") else { return [] }
        for raw in content.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let text = regex.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns.length), withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            for m in matches {
                let min = Int64(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Int64(ns.substring(with: m.range(at: 2))) ?? 0
                var ms: Int64 = 0
                if m.range(at: 3).location != NSNotFound {
                    let frac = ns.substring(with: m.range(at: 3)).padding(toLength: 3, withPad: "0", startingAt: 0)
                    ms = Int64(frac.prefix(3)) ?? 0
                }
                lines.append(LyricLine(timeMs: (min * 60 + sec) * 1000 + ms, text: text))
            }
        }
        return lines.sorted { $0.timeMs < $1.timeMs }
    }
}

final class XmltvParser: NSObject, XMLParserDelegate {
    private var entries: [EpgEntry] = []
    private var currentChannel = ""
    private var currentStart: TimeInterval = 0
    private var currentEnd: TimeInterval = 0
    private var currentTitle = ""
    private var currentDesc = ""
    private var currentTag = ""

    static func parse(data: Data) -> [EpgEntry] {
        let p = XmltvParser()
        let xml = XMLParser(data: data)
        xml.delegate = p
        xml.parse()
        return p.entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentTag = elementName
        if elementName == "programme" {
            currentChannel = attributeDict["channel"] ?? ""
            currentStart = parseXmltvDate(attributeDict["start"] ?? "")
            currentEnd = parseXmltvDate(attributeDict["stop"] ?? "")
            currentTitle = ""
            currentDesc = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentTag == "title" { currentTitle += string }
        else if currentTag == "desc" { currentDesc += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "programme" && !currentTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entries.append(
                EpgEntry(
                    channelId: currentChannel,
                    title: currentTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                    description: currentDesc.trimmingCharacters(in: .whitespacesAndNewlines),
                    start: currentStart,
                    end: currentEnd
                )
            )
        }
        currentTag = ""
    }

    private func parseXmltvDate(_ raw: String) -> TimeInterval {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMddHHmmss Z"
        if let d = df.date(from: raw) { return d.timeIntervalSince1970 }
        df.dateFormat = "yyyyMMddHHmmss"
        return df.date(from: String(raw.prefix(14)))?.timeIntervalSince1970 ?? 0
    }
}
