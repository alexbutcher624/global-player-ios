import Foundation

enum ThemeMode: String, Codable, CaseIterable, Identifiable {
    case system, dark, light, amoled
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .system: return "Adaptive"
        case .dark: return "Dark"
        case .light: return "Light"
        case .amoled: return "AMOLED"
        }
    }
    var subtitle: String {
        switch self {
        case .system: return "Matches iOS"
        case .dark: return "Liquid slate"
        case .light: return "Crisp glass"
        case .amoled: return "True black"
        }
    }
    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .amoled: return "sparkle"
        }
    }
}

enum AccentSeed: String, Codable, CaseIterable, Identifiable {
    case crimson, gold, emerald, velvet, copper, mono, rose, teal, indigo, sky, cobalt, mint, coral, lavender
    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }

    var hex: UInt32 {
        switch self {
        case .crimson: return 0xF43F5E
        case .gold: return 0xF5B942
        case .emerald: return 0x10B981
        case .velvet: return 0xA78BFA
        case .copper: return 0xFB923C
        case .mono: return 0xF4F4F5
        case .rose: return 0xFB7185
        case .teal: return 0x14B8A6
        case .indigo: return 0x818CF8
        case .sky: return 0x38BDF8
        case .cobalt: return 0x3B82F6
        case .mint: return 0x34D399
        case .coral: return 0xFF6B57
        case .lavender: return 0xC084FC
        }
    }

    var backgroundHex: UInt32 {
        switch self {
        case .gold: return 0x0C0A07
        case .emerald: return 0x080C0A
        case .velvet: return 0x0A080E
        case .copper: return 0x0C0907
        case .rose: return 0x0C080A
        case .teal: return 0x080C0C
        case .indigo: return 0x09090E
        case .sky: return 0x090B0E
        case .cobalt: return 0x080A10
        case .mint: return 0x080D0B
        case .coral: return 0x0D0808
        case .lavender: return 0x0B080F
        default: return 0x09090B
        }
    }

    var cardHex: UInt32 {
        switch self {
        case .gold: return 0x17130E
        case .emerald: return 0x111815
        case .velvet: return 0x15111C
        case .copper: return 0x18120E
        case .rose: return 0x181115
        case .teal: return 0x111818
        case .indigo: return 0x13131C
        case .sky: return 0x12161C
        case .cobalt: return 0x111622
        case .mint: return 0x111A16
        case .coral: return 0x1A1111
        case .lavender: return 0x17111F
        default: return 0x141417
        }
    }
}

/// Internal tuning profile for Global Engine — no raw VLC/AVPlayer labels exposed to users.
enum PlaybackProfile: String, Codable, CaseIterable, Identifiable {
    case adaptive, lowLatency, stable, compatibility
    var id: String { rawValue }
    var label: String {
        switch self {
        case .adaptive: return "Adaptive"
        case .lowLatency: return "Low Latency"
        case .stable: return "Smooth Buffer"
        case .compatibility: return "Max Compat"
        }
    }
    var detail: String {
        switch self {
        case .adaptive: return "Global Engine chooses the fastest decoder, ClearKey decryptor & fallback chain automatically."
        case .lowLatency: return "Minimal buffer (~800 ms) for fast channel zapping and live sports."
        case .stable: return "Larger buffer (~3500 ms) for high-bitrate 4K or unstable IPTV networks."
        case .compatibility: return "Prioritizes full software decoding for rare/legacy codecs and broken streams."
        }
    }
}

enum DeinterlaceMode: String, Codable, CaseIterable, Identifiable {
    case auto, on, off
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum XtreamLiveExt: String, Codable, CaseIterable, Identifiable {
    case auto, ts, m3u8
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto (.ts ↔ .m3u8)"
        case .ts: return "MPEG-TS (.ts)"
        case .m3u8: return "HLS (.m3u8)"
        }
    }
}

enum DrmScheme: String, Codable, Hashable {
    case none, clearkey, widevine, playready, fairplay
    var badge: String? {
        switch self {
        case .none: return nil
        case .clearkey: return "CK"
        case .widevine: return "WV"
        case .playready: return "PR"
        case .fairplay: return "FP"
        }
    }
    var displayName: String {
        switch self {
        case .none: return "None"
        case .clearkey: return "ClearKey"
        case .widevine: return "Widevine"
        case .playready: return "PlayReady"
        case .fairplay: return "FairPlay"
        }
    }
}

struct DrmInfo: Codable, Hashable {
    var scheme: DrmScheme = .none
    var licenseUrlOrKey: String = ""
    var keyIdHex: String = ""
    var keyHex: String = ""
    var clearKeyIvHex: String = ""
    var extraKeys: [String: String] = [:] // lowercase 32-char KID hex -> lowercase 32-char KEY hex

    var allKeyPairs: [String: String] {
        var map = extraKeys
        let k1 = keyIdHex.lowercased().replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
        let v1 = keyHex.lowercased().replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
        if !k1.isEmpty && !v1.isEmpty { map[k1] = v1 }
        return map
    }

    var isSupportedNativelyOnIOS: Bool {
        switch scheme {
        case .none, .fairplay, .clearkey: return true
        case .widevine, .playready: return false
        }
    }

    var iosNote: String {
        switch scheme {
        case .none:
            return "Unencrypted stream — handled seamlessly by Global Engine."
        case .fairplay:
            return "Apple FairPlay DRM — hardware-decrypted inside Global Engine."
        case .clearkey:
            return "ClearKey CENC/CBCS — decrypted natively inside Global Engine using CommonCrypto AES-128 and transmuxed to live HLS on-device."
        case .widevine:
            return "Widevine L1/L3 detected. Apple does not ship a Widevine CDM or hardware TEE on iOS/iPadOS, so Widevine-encrypted streams cannot be decrypted on iOS by any player."
        case .playready:
            return "Microsoft PlayReady detected. Apple does not ship a PlayReady CDM on iOS/iPadOS, so PlayReady-encrypted streams cannot be decrypted on iOS by any player."
        }
    }
}

enum MediaSourceType: String, Codable, Hashable {
    case photos, musicLibrary, linkedFolder, sandbox, vault, stream, iptv
    var label: String {
        switch self {
        case .photos: return "Photos"
        case .musicLibrary: return "Music Library"
        case .linkedFolder: return "Folder"
        case .sandbox: return "Files"
        case .vault: return "Vault"
        case .stream: return "Stream"
        case .iptv: return "IPTV"
        }
    }
    var icon: String {
        switch self {
        case .photos: return "photo.on.rectangle"
        case .musicLibrary: return "music.note"
        case .linkedFolder: return "folder.fill"
        case .sandbox: return "doc.fill"
        case .vault: return "lock.fill"
        case .stream: return "link"
        case .iptv: return "tv"
        }
    }
}

enum LoopMode: String, Codable, CaseIterable, Identifiable {
    case off, one, all
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off"
        case .one: return "Loop One"
        case .all: return "Loop All"
        }
    }
    var icon: String {
        switch self {
        case .off: return "repeat"
        case .one: return "repeat.1"
        case .all: return "repeat"
        }
    }
}

enum ZoomMode: String, Codable, CaseIterable, Identifiable {
    case fit, crop, stretch
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fit: return "Fit"
        case .crop: return "Crop"
        case .stretch: return "Stretch"
        }
    }
}

enum AspectPreset: String, Codable, CaseIterable, Identifiable {
    case auto, r16x9, r4x3, r21x9, r1x1
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .r16x9: return "16:9"
        case .r4x3: return "4:3"
        case .r21x9: return "21:9"
        case .r1x1: return "1:1"
        }
    }
    var ratioString: String? {
        switch self {
        case .auto: return nil
        case .r16x9: return "16:9"
        case .r4x3: return "4:3"
        case .r21x9: return "21:9"
        case .r1x1: return "1:1"
        }
    }
}

enum ResumeMode: String, Codable, CaseIterable, Identifiable {
    case ask, yes, no
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum SortField: String, Codable, CaseIterable, Identifiable {
    case title, dateAdded, duration, size
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "Title"
        case .dateAdded: return "Date"
        case .duration: return "Length"
        case .size: return "Size"
        }
    }
}

enum VideoViewMode: String, Codable, CaseIterable, Identifiable {
    case folders, files
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum LayoutMode: String, Codable, CaseIterable, Identifiable {
    case list, grid
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum ProxyType: String, Codable, CaseIterable, Identifiable {
    case off, http, socks5
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off"
        case .http: return "HTTP / HTTPS"
        case .socks5: return "SOCKS5"
        }
    }
}

enum SearchScope: String, Codable, CaseIterable, Identifiable {
    case all, videos, music, iptv, streams
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "All"
        case .videos: return "Videos"
        case .music: return "Music"
        case .iptv: return "Playlists"
        case .streams: return "Streams"
        }
    }
}

enum PipAspectRatio: String, Codable, CaseIterable, Identifiable {
    case autoVideo, ratio16x9, ratio4x3
    var id: String { rawValue }
    var label: String {
        switch self {
        case .autoVideo: return "Auto (Video)"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        }
    }
}

enum PlayerShortcut: String, Codable, CaseIterable, Identifiable {
    case quality, nightMode, loop, speed, eq, audioDelay, subDelay, aspect, snapshot, sleep, abRepeat, deinterlace, boost, skipIntro, bookmark, floatingPip
    var id: String { rawValue }
    var label: String {
        switch self {
        case .quality: return "Quality"
        case .nightMode: return "Night"
        case .loop: return "Loop"
        case .speed: return "Speed"
        case .eq: return "EQ"
        case .audioDelay: return "A-Sync"
        case .subDelay: return "S-Sync"
        case .aspect: return "Aspect"
        case .snapshot: return "Snap"
        case .sleep: return "Sleep"
        case .abRepeat: return "A–B"
        case .deinterlace: return "Deint."
        case .boost: return "Boost"
        case .skipIntro: return "+85s"
        case .bookmark: return "Mark"
        case .floatingPip: return "PiP"
        }
    }
    var icon: String {
        switch self {
        case .quality: return "sparkles.tv"
        case .nightMode: return "moon.fill"
        case .loop: return "repeat"
        case .speed: return "gauge.with.dots.needle.67percent"
        case .eq: return "slider.vertical.3"
        case .audioDelay: return "waveform.badge.magnifyingglass"
        case .subDelay: return "captions.bubble"
        case .aspect: return "aspectratio"
        case .snapshot: return "camera"
        case .sleep: return "moon.zzz"
        case .abRepeat: return "repeat.circle"
        case .deinterlace: return "line.3.horizontal.decrease"
        case .boost: return "speaker.wave.3.fill"
        case .skipIntro: return "goforward.plus"
        case .bookmark: return "bookmark.fill"
        case .floatingPip: return "pip.enter"
        }
    }
    static let defaultOrder: [PlayerShortcut] = [.quality, .nightMode, .loop, .speed, .eq, .aspect, .boost, .abRepeat, .skipIntro, .bookmark, .snapshot, .sleep]
}

struct MediaItemModel: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var uriString: String
    var alternateUriString: String? = nil
    var isVideo: Bool
    var isLive: Bool = false
    var isRemote: Bool = false
    var durationMs: Int64 = 0
    var sizeBytes: Int64 = 0
    var dateAdded: TimeInterval = 0
    var folderName: String = "Files"
    var artist: String = ""
    var album: String = ""
    var artworkUrl: String? = nil
    var resolutionLabel: String = ""
    var codecLabel: String = ""
    var httpHeaders: [String: String] = [:]
    var drmInfo: DrmInfo? = nil
    var sourceType: MediaSourceType = .sandbox
    var phAssetLocalId: String? = nil
    var mediaLibraryPersistentId: UInt64? = nil
    var bookmarkId: String? = nil
    var contentGroup: String = "Local"
    var iptvSourceId: String? = nil
    var stalkerCmd: String? = nil
    var tvgId: String = ""

    var fileExtension: String {
        if let clean = uriString.components(separatedBy: "|").first,
           let url = URL(string: clean) {
            return url.pathExtension.lowercased()
        }
        return (uriString as NSString).pathExtension.lowercased()
    }
}

struct LinkedFolderBookmark: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var bookmarkData: Data
    var addedAt: TimeInterval = Date().timeIntervalSince1970
}

enum NetworkProtocol: String, Codable, CaseIterable, Identifiable {
    case smb, ftp, sftp, webdav, http
    var id: String { rawValue }
    var scheme: String {
        switch self {
        case .smb: return "smb"
        case .ftp: return "ftp"
        case .sftp: return "sftp"
        case .webdav: return "http"
        case .http: return "https"
        }
    }
    var label: String {
        switch self {
        case .smb: return "SMB"
        case .ftp: return "FTP"
        case .sftp: return "SFTP"
        case .webdav: return "WebDAV"
        case .http: return "HTTP/S"
        }
    }
    var defaultPort: Int {
        switch self {
        case .smb: return 445
        case .ftp: return 21
        case .sftp: return 22
        case .webdav: return 80
        case .http: return 443
        }
    }
    var icon: String {
        switch self {
        case .smb: return "externaldrive.connected.to.line.below"
        case .ftp, .sftp: return "server.rack"
        case .webdav: return "cloud"
        case .http: return "globe"
        }
    }
}

struct NetworkLocation: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var proto: NetworkProtocol
    var host: String
    var port: Int? = nil
    var path: String = "/"
    var username: String = ""
    var password: String = ""

    var builtURLString: String {
        let auth: String
        if !username.isEmpty {
            let u = username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? username
            if !password.isEmpty {
                let pw = password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? password
                auth = "\(u):\(pw)@"
            } else {
                auth = "\(u)@"
            }
        } else {
            auth = ""
        }
        let portPart = (port != nil && port != proto.defaultPort) ? ":\(port!)" : ""
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        return "\(proto.scheme)://\(auth)\(host)\(portPart)\(cleanPath)"
    }
}

enum IptvSourceType: String, Codable, CaseIterable, Identifiable {
    case m3uUrl, m3uFile, xtream, stalker, m3uSnippet, pls, xspf
    var id: String { rawValue }
    var shortBadge: String {
        switch self {
        case .m3uUrl: return "M3U"
        case .m3uFile: return "FILE"
        case .xtream: return "XTREAM"
        case .stalker: return "STALKER"
        case .m3uSnippet: return "SNIPPET"
        case .pls: return "PLS"
        case .xspf: return "XSPF"
        }
    }
    var icon: String {
        switch self {
        case .m3uUrl, .m3uFile, .m3uSnippet: return "list.bullet.rectangle"
        case .xtream: return "server.rack"
        case .stalker: return "tv.circle"
        case .pls, .xspf: return "doc.text"
        }
    }
}

enum IptvKind: String, Codable {
    case live, movie, series
}

struct IptvSource: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var type: IptvSourceType
    var urlOrPath: String
    var username: String = ""
    var password: String = ""
    var macAddress: String = ""
    var serialNumber: String = ""
    var deviceId: String = ""
    var deviceId2: String = ""
    var signature: String = ""
    var stalkerEndpoint: String = ""
    var rawSnippet: String = ""
    var epgUrl: String = ""
    var preferredLiveExt: XtreamLiveExt = .auto
    var lastUpdated: TimeInterval = Date().timeIntervalSince1970
    var itemCount: Int = 0
}

struct PlaylistItem: Identifiable, Codable, Hashable {
    var id: String
    var sourceId: String
    var title: String
    var streamUrl: String
    var alternateUrl: String? = nil
    var group: String = "General"
    var logoUrl: String? = nil
    var kind: IptvKind = .live
    var tvgId: String = ""
    var httpHeaders: [String: String] = [:]
    var drmInfo: DrmInfo? = nil
    var seriesId: String? = nil
    var containerExt: String? = nil
    var rating: String? = nil
    var stalkerCmd: String? = nil

    var drmBadge: String? { drmInfo?.scheme.badge }

    func toMediaItem() -> MediaItemModel {
        let lowerExt = (containerExt ?? (streamUrl as NSString).pathExtension).lowercased()
        let resTag: String
        if kind == .live {
            resTag = streamUrl.lowercased().contains(".mpd") ? "DASH" : "LIVE"
        } else {
            resTag = lowerExt.isEmpty ? "VOD" : lowerExt.uppercased()
        }
        return MediaItemModel(
            id: id,
            title: title,
            uriString: streamUrl,
            alternateUriString: alternateUrl,
            isVideo: true,
            isLive: kind == .live,
            isRemote: true,
            folderName: group,
            artworkUrl: logoUrl,
            resolutionLabel: resTag,
            codecLabel: drmBadge ?? "",
            httpHeaders: httpHeaders,
            drmInfo: drmInfo,
            sourceType: .iptv,
            contentGroup: group,
            iptvSourceId: sourceId,
            stalkerCmd: stalkerCmd,
            tvgId: tvgId
        )
    }
}

struct SeriesEpisode: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var season: Int
    var episodeNum: Int
    var streamUrl: String
    var durationLabel: String = ""
    var containerExt: String = "mp4"
    var stalkerCmd: String? = nil
}

struct EpgSource: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var url: String
    var lastUpdated: TimeInterval = 0
}

struct EpgEntry: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var channelId: String
    var title: String
    var description: String = ""
    var start: TimeInterval
    var end: TimeInterval

    var isNow: Bool {
        let now = Date().timeIntervalSince1970
        return now >= start && now <= end
    }
    var progress: Double {
        let now = Date().timeIntervalSince1970
        guard end > start else { return 0 }
        return min(1, max(0, (now - start) / (end - start)))
    }
}

struct SubtitleCue: Identifiable, Hashable {
    let id = UUID()
    let startMs: Int64
    let endMs: Int64
    let text: String
}

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let timeMs: Int64
    let text: String
}

struct RecentStream: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var urlString: String
    var headers: [String: String] = [:]
    var drmInfo: DrmInfo? = nil
    var playedAt: TimeInterval = Date().timeIntervalSince1970

    func toMediaItem() -> MediaItemModel {
        let lower = urlString.lowercased()
        let isLive = lower.contains(".m3u8") || lower.contains(".mpd") || lower.hasPrefix("rtsp") || lower.hasPrefix("rtmp")
        return MediaItemModel(
            id: "stream_\(id)",
            title: title.isEmpty ? (URL(string: urlString)?.lastPathComponent ?? "Stream") : title,
            uriString: urlString,
            isVideo: true,
            isLive: isLive,
            isRemote: true,
            folderName: "Streams",
            codecLabel: drmInfo?.scheme.badge ?? "",
            httpHeaders: headers,
            drmInfo: drmInfo,
            sourceType: .stream,
            contentGroup: "Streams"
        )
    }
}

struct WatchPosition: Codable, Hashable {
    var positionMs: Int64
    var durationMs: Int64
    var updatedAt: TimeInterval
}

enum SubtitleColorPreset: String, Codable, CaseIterable, Identifiable {
    case white, yellow, cyan, green
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var hex: UInt32 {
        switch self {
        case .white: return 0xFFFFFF
        case .yellow: return 0xFFE14D
        case .cyan: return 0x67E8F9
        case .green: return 0x86EFAC
        }
    }
}

struct VideoBookmark: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var mediaId: String
    var positionMs: Int64
    var label: String
    var createdAt: TimeInterval = Date().timeIntervalSince1970
}

struct XtreamAccountInfo: Codable, Hashable {
    var status: String = ""
    var expDateText: String = ""
    var activeCons: String = "0"
    var maxConnections: String = "1"
}

struct IndexedPlaylistItem: Identifiable, Hashable {
    let item: PlaylistItem
    let titleLower: String
    let groupLower: String
    var id: String { item.id }
}

struct AppConstants {
    static let developerCredit = "Developed by Gautam Jangid ."
    static let telegramHandle = "@Gautamkumar718"
    static let telegramDeepLink = "tg://resolve?domain=Gautamkumar718"
    static let telegramWebLink = "https://t.me/Gautamkumar718"
    static let legalDisclaimer = "Global Player is a media player only and does not provide any content."
    static let appVersion = "6.1.0"
    static let eqFrequencies: [String] = ["31", "62", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
}

enum Formatters {
    static func duration(_ ms: Int64) -> String {
        guard ms > 0 else { return "0:00" }
        let total = ms / 1000
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    static func fileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    static func clock(_ timestamp: TimeInterval) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: Date(timeIntervalSince1970: timestamp))
    }
}
