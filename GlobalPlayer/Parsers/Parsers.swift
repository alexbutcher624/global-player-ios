import Foundation

enum M3uParser {
    static func parse(content: String, playlistId: UUID) -> [IptvChannel] {
        var channels: [IptvChannel] = []
        let lines = content.components(separatedBy: .newlines)
        var currentName = ""
        var currentGroup = "Uncategorized"
        var currentLogo: String? = nil
        var currentUA = ""
        var currentRef = ""

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTINF:") {
                currentGroup = extractAttr("group-title", from: line) ?? "Uncategorized"
                currentLogo = extractAttr("tvg-logo", from: line)
                if let commaIdx = line.lastIndex(of: ",") {
                    currentName = String(line[line.index(after: commaIdx)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    currentName = "Channel \(channels.count + 1)"
                }
            } else if line.hasPrefix("#EXTVLCOPT:http-user-agent=") {
                currentUA = String(line.dropFirst("#EXTVLCOPT:http-user-agent=".count))
            } else if line.hasPrefix("#EXTVLCOPT:http-referrer=") {
                currentRef = String(line.dropFirst("#EXTVLCOPT:http-referrer=".count))
            } else if !line.hasPrefix("#") {
                let kind = inferKind(url: line, group: currentGroup)
                let id = "\(playlistId.uuidString)_\(channels.count)_\(line.hashValue)"
                channels.append(IptvChannel(
                    id: id,
                    playlistId: playlistId,
                    kind: kind,
                    name: currentName.isEmpty ? "Stream \(channels.count + 1)" : currentName,
                    groupTitle: currentGroup,
                    logoUrl: currentLogo,
                    streamUrl: line,
                    userAgent: currentUA,
                    referer: currentRef
                ))
                currentName = ""
                currentGroup = "Uncategorized"
                currentLogo = nil
                currentUA = ""
                currentRef = ""
            }
        }
        return channels
    }

    private static func extractAttr(_ attr: String, from line: String) -> String? {
        let pattern = "\(attr)=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: nsRange),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        let value = String(line[range]).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private static func inferKind(url: String, group: String) -> ContentKind {
        let g = group.lowercased()
        let u = url.lowercased()
        if g.contains("series") || u.contains("/series/") { return .series }
        if g.contains("movie") || g.contains("vod") || u.contains("/movie/") { return .movie }
        return .live
    }
}

enum SubtitleParser {
    static func parse(_ content: String) -> [SubtitleCue] {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var idx = 0

        for block in blocks {
            let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let timingIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timingIdx].components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTime(parts[0]),
                  let end = parseTime(parts[1].components(separatedBy: " ").first ?? parts[1]) else { continue }
            let textLines = lines[(timingIdx + 1)...].joined(separator: "\n")
            let cleaned = stripTags(textLines)
            guard !cleaned.isEmpty else { continue }
            cues.append(SubtitleCue(id: idx, startSec: start, endSec: max(end, start + 0.1), text: cleaned))
            idx += 1
        }
        return cues.sorted { $0.startSec < $1.startSec }
    }

    static func parseTime(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.components(separatedBy: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + s
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60 + s
        }
        return nil
    }

    private static func stripTags(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<[^>]+>|\\{[^}]+\\}") else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class XtreamClient {
    private let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    func fetchChannels(playlist: IptvPlaylist, kind: ContentKind) async throws -> [IptvChannel] {
        let base = normalizedBase(playlist.url)
        let u = playlist.username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? playlist.username
        let p = playlist.password.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? playlist.password

        let catAction: String
        let streamAction: String
        switch kind {
        case .live: catAction = "get_live_categories"; streamAction = "get_live_streams"
        case .movie: catAction = "get_vod_categories"; streamAction = "get_vod_streams"
        case .series: catAction = "get_series_categories"; streamAction = "get_series"
        }

        async let catsData = fetchJSON(urlString: "\(base)/player_api.php?username=\(u)&password=\(p)&action=\(catAction)")
        async let itemsData = fetchJSON(urlString: "\(base)/player_api.php?username=\(u)&password=\(p)&action=\(streamAction)")

        var catMap: [String: String] = [:]
        if let arr = (try? await catsData) as? [[String: Any]] {
            for obj in arr {
                if let cid = str(obj["category_id"]), let name = str(obj["category_name"]) {
                    catMap[cid] = name
                }
            }
        }

        guard let list = try await itemsData as? [[String: Any]] else { return [] }
        return list.compactMap { obj in
            let name = str(obj["name"]) ?? "Untitled"
            let catId = str(obj["category_id"]) ?? ""
            let group = catMap[catId] ?? "General"
            let logo = str(obj["stream_icon"]) ?? str(obj["cover"])
            switch kind {
            case .live:
                guard let sid = str(obj["stream_id"]) else { return nil }
                return IptvChannel(
                    id: "\(playlist.id.uuidString)_live_\(sid)",
                    playlistId: playlist.id,
                    kind: .live,
                    name: name,
                    groupTitle: group,
                    logoUrl: logo,
                    streamUrl: "\(base)/live/\(u)/\(p)/\(sid).m3u8"
                )
            case .movie:
                guard let sid = str(obj["stream_id"]) else { return nil }
                let ext = str(obj["container_extension"]) ?? "mp4"
                return IptvChannel(
                    id: "\(playlist.id.uuidString)_movie_\(sid)",
                    playlistId: playlist.id,
                    kind: .movie,
                    name: name,
                    groupTitle: group,
                    logoUrl: logo,
                    streamUrl: "\(base)/movie/\(u)/\(p)/\(sid).\(ext)",
                    containerExtension: ext
                )
            case .series:
                guard let sid = str(obj["series_id"]) else { return nil }
                return IptvChannel(
                    id: "\(playlist.id.uuidString)_series_\(sid)",
                    playlistId: playlist.id,
                    kind: .series,
                    name: name,
                    groupTitle: group,
                    logoUrl: logo,
                    streamUrl: "",
                    seriesId: sid
                )
            }
        }
    }

    func fetchSeriesEpisodes(playlist: IptvPlaylist, seriesId: String) async throws -> [XtreamEpisode] {
        let base = normalizedBase(playlist.url)
        let u = playlist.username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? playlist.username
        let p = playlist.password.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? playlist.password
        guard let root = try await fetchJSON(urlString: "\(base)/player_api.php?username=\(u)&password=\(p)&action=get_series_info&series_id=\(seriesId)") as? [String: Any],
              let seasons = root["episodes"] as? [String: Any] else { return [] }

        var episodes: [XtreamEpisode] = []
        for (seasonKey, val) in seasons {
            let sNum = Int(seasonKey) ?? 1
            guard let arr = val as? [[String: Any]] else { continue }
            for obj in arr {
                guard let epId = str(obj["id"]) else { continue }
                let epNum = Int(str(obj["episode_num"]) ?? "0") ?? 0
                let title = str(obj["title"]) ?? "Episode \(epNum)"
                let ext = str(obj["container_extension"]) ?? "mp4"
                episodes.append(XtreamEpisode(
                    id: epId,
                    season: sNum,
                    episodeNum: epNum,
                    title: title,
                    containerExtension: ext,
                    streamUrl: "\(base)/series/\(u)/\(p)/\(epId).\(ext)"
                ))
            }
        }
        return episodes.sorted { ($0.season, $0.episodeNum) < ($1.season, $1.episodeNum) }
    }

    private func fetchJSON(urlString: String) async throws -> Any {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        let (data, _) = try await session.data(from: url)
        return try JSONSerialization.jsonObject(with: data)
    }

    private func normalizedBase(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func str(_ value: Any?) -> String? {
        if let s = value as? String { return s.isEmpty ? nil : s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }
}

final class XmltvParser: NSObject, XMLParserDelegate {
    private var programmes: [EpgProgramme] = []
    private var currentChannel = ""
    private var currentStart = Date()
    private var currentEnd = Date()
    private var currentElement = ""
    private var titleBuf = ""
    private var descBuf = ""

    static func parse(data: Data) -> [EpgProgramme] {
        let delegate = XmltvParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.programmes
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        if elementName == "programme" {
            currentChannel = attributeDict["channel"] ?? ""
            currentStart = Self.parseXmltvDate(attributeDict["start"] ?? "") ?? Date()
            currentEnd = Self.parseXmltvDate(attributeDict["stop"] ?? "") ?? currentStart.addingTimeInterval(3600)
            titleBuf = ""
            descBuf = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentElement == "title" { titleBuf += string }
        else if currentElement == "desc" { descBuf += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "programme" {
            programmes.append(EpgProgramme(
                id: "\(currentChannel)_\(Int(currentStart.timeIntervalSince1970))",
                channelId: currentChannel,
                title: titleBuf.trimmingCharacters(in: .whitespacesAndNewlines),
                description: descBuf.trimmingCharacters(in: .whitespacesAndNewlines),
                start: currentStart,
                end: currentEnd
            ))
        }
        currentElement = ""
    }

    private static func parseXmltvDate(_ raw: String) -> Date? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss Z"
        if let d = f.date(from: cleaned) { return d }
        f.dateFormat = "yyyyMMddHHmmss"
        return f.date(from: String(cleaned.prefix(14)))
    }
}
