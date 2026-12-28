import Foundation

enum ThemeMode: String, Codable, CaseIterable, Identifiable {
    case system, dark, light, amoled
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .system: return "Adaptive"
        case .dark: return "Dark Theme"
        case .light: return "Light Theme"
        case .amoled: return "AMOLED Black"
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
        case .autoVideo: return "Auto Video"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        }
    }
}

enum ContentKind: String, Codable, CaseIterable, Identifiable {
    case live, movie, series
    var id: String { rawValue }
}

enum PlaylistType: String, Codable, CaseIterable, Identifiable {
    case m3uUrl, xtream
    var id: String { rawValue }
    var label: String { self == .m3uUrl ? "M3U URL" : "Xtream Codes" }
}

struct MediaItemModel: Identifiable, Codable, Hashable {
    var id: String
    var urlString: String
    var title: String
    var subtitle: String
    var folderName: String
    var fileExtension: String
    var durationSec: Double
    var sizeBytes: Int64
    var width: Int
    var height: Int
    var dateAdded: Date
    var isMusic: Bool
    var artworkURL: String?
    var customHeaders: [String: String] = [:]
    var isLive: Bool = false

    var url: URL? { URL(string: urlString) }

    var resolutionBadge: String? {
        if height >= 2160 || width >= 3840 { return "4K" }
        if height >= 1440 { return "2K" }
        if height >= 1080 { return "1080p" }
        if height >= 720 { return "720p" }
        if height > 0 { return "\(height)p" }
        return nil
    }
}

struct IptvPlaylist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var type: PlaylistType
    var url: String
    var username: String = ""
    var password: String = ""
    var lastSynced: Date?
    var channelCount: Int = 0
}

struct IptvChannel: Identifiable, Codable, Hashable {
    var id: String
    var playlistId: UUID
    var kind: ContentKind
    var name: String
    var groupTitle: String
    var logoUrl: String?
    var streamUrl: String
    var seriesId: String?
    var containerExtension: String?
    var userAgent: String = ""
    var referer: String = ""
    var isFavorite: Bool = false
}

struct XtreamEpisode: Identifiable, Hashable {
    var id: String
    var season: Int
    var episodeNum: Int
    var title: String
    var containerExtension: String
    var streamUrl: String
}

struct EpgProgramme: Identifiable, Codable, Hashable {
    var id: String
    var channelId: String
    var title: String
    var description: String
    var start: Date
    var end: Date
}

struct SavedStream: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var userAgent: String = ""
    var referer: String = ""
    var headers: [String: String] = [:]
    var isLive: Bool = false
    var createdAt: Date = Date()
}

struct SubtitleCue: Identifiable, Hashable {
    var id: Int
    var startSec: Double
    var endSec: Double
    var text: String
}

struct PlaybackProgress: Codable, Hashable {
    var positionSec: Double
    var durationSec: Double
    var lastPlayedAt: Date
    var isFavorite: Bool
}

struct EqBandSetting: Codable, Hashable, Identifiable {
    var id: Int { frequencyHz }
    var frequencyHz: Int
    var label: String
    var gainDb: Float // -12...+12
}

struct FormatUtils {
    static func duration(_ sec: Double) -> String {
        guard sec.isFinite, sec > 0 else { return "00:00" }
        let total = Int(sec.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func isSupportedStreamURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") ||
            lower.hasPrefix("rtsp://") || lower.hasPrefix("rtmp://")
    }
}
