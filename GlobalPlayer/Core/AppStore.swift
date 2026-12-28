import SwiftUI
import Foundation
import CryptoKit

let defaultPlayerShortcuts: [String] = [
    "quality", "speed", "loop", "mute", "rotate", "eq",
    "screenshot", "ab", "mirror", "night", "pip", "queue", "sleep", "lock", "info"
]

struct AppSettings: Codable, Equatable {
    // Appearance & Themes
    var themeMode: ThemeMode = .dark
    var accentSeed: AccentSeed = .crimson
    var gridColumns: Int = 2
    var showThumbnails: Bool = true
    // Picture-in-Picture (PiP)
    var autoPipOnHome: Bool = true
    var autoPipForStreams: Bool = true
    var pipAspectRatio: PipAspectRatio = .autoVideo
    var pipShowSubtitles: Bool = false
    var autoBackgroundPlay: Bool = true
    // Library & List
    var videoViewMode: VideoViewMode = .folders
    var videoLayoutMode: LayoutMode = .list
    var videoSortField: SortField = .title
    var videoSortAscending: Bool = true
    var showFloatingLastPlayedFab: Bool = true
    var displayLengthOverThumbnail: Bool = true
    var showFieldExtension: Bool = true
    var showFieldResolution: Bool = true
    var showFieldSize: Bool = true
    var showFieldPath: Bool = false
    var newVideoThresholdDays: Int = 7
    // Player & Controls
    var resumeMode: ResumeMode = .ask
    var autoRotateByAspect: Bool = true
    var defaultHighestQuality: Bool = true
    var defaultZoomMode: ZoomMode = .fit
    var defaultLoopMode: LoopMode = .off
    var defaultSpeed: Float = 1.0
    var rememberPlaybackSpeed: Bool = false
    var mirrorVideoHorizontal: Bool = false
    var showRemainingTime: Bool = false
    var showClockAndBatteryInHud: Bool = true
    var showPrevNextButtons: Bool = true
    var showFfRwButtons: Bool = true
    var showInterfaceOnStartup: Bool = true
    var hudAutoHideSec: Int = 4
    var seekIncrementSec: Int = 10
    var keepScreenOn: Bool = true
    var developerStatsOverlay: Bool = false
    var enabledShortcutIds: [String] = defaultPlayerShortcuts
    // Gestures
    var gestureSeekSwipe: Bool = true
    var seekSensitivity: Float = 0.7
    var gestureBrightnessSwipe: Bool = true
    var gestureVolumeSwipe: Bool = true
    var swapLeftRightGestures: Bool = false
    var gesturePinchZoom: Bool = true
    var gestureLongPressSpeedEnabled: Bool = true
    var gestureLongPressSpeed: Float = 2.0
    // Audio & EQ
    var preferredAudioLanguage: String = "en"
    var audioBoostEnabled: Bool = true
    var audioDelayMs: Int = 0
    var nightModeDrc: Bool = false
    var eqEnabled: Bool = false
    var eqPreset: String = "Flat"
    var eqBands: [EqBandSetting] = [
        EqBandSetting(frequencyHz: 60, label: "60", gainDb: 0),
        EqBandSetting(frequencyHz: 230, label: "230", gainDb: 0),
        EqBandSetting(frequencyHz: 910, label: "910", gainDb: 0),
        EqBandSetting(frequencyHz: 3600, label: "3.6k", gainDb: 0),
        EqBandSetting(frequencyHz: 14000, label: "14k", gainDb: 0)
    ]
    // Subtitles
    var preferredSubtitleLanguage: String = "en"
    var subtitleSizeSp: Float = 20
    var subtitleBold: Bool = false
    var subtitleBorderEnabled: Bool = true
    var subtitleBgOpacity: Float = 0.35
    var subtitleVerticalOffset: Float = 0.08
    var subtitleDelaySec: Double = 0
    // IPTV & Active selection
    var activePlaylistId: UUID? = nil
    var iptvHideEmptyGroups: Bool = true
    var iptvShowChannelNumbers: Bool = true
    // Network & Proxy
    var clipboardLinkDetection: Bool = true
    var proxyType: ProxyType = .off
    var proxyHost: String = ""
    var proxyPort: Int = 8080
    var proxyUsername: String = ""
    var proxyPassword: String = ""
    var proxyBypassLan: Bool = true
    var customUserAgent: String = "GlobalPlayer-iOS/1.0"
    // Privacy & Vault
    var incognitoMode: Bool = false
    var pauseWatchHistory: Bool = false
    var vaultPinHash: String = ""
    var vaultUseBiometrics: Bool = true
    var lastPlayedId: String? = nil

    var proxyDictionary: [AnyHashable: Any]? {
        let host = proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard proxyType != .off, !host.isEmpty, (1...65535).contains(proxyPort) else { return nil }
        switch proxyType {
        case .off:
            return nil
        case .http:
            return [
                kCFNetworkProxiesHTTPEnable: true,
                kCFNetworkProxiesHTTPProxy: host,
                kCFNetworkProxiesHTTPPort: proxyPort,
                "HTTPSEnable": true,
                "HTTPSProxy": host,
                "HTTPSPort": proxyPort
            ]
        case .socks5:
            return [
                "SOCKSEnable": true,
                "SOCKSProxy": host,
                "SOCKSPort": proxyPort
            ]
        }
    }
}

final class AppStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet { saveSettings() }
    }
    @Published var progressMap: [String: PlaybackProgress] = [:] {
        didSet { saveCodable(progressMap, key: Keys.progress) }
    }
    @Published var savedStreams: [SavedStream] = [] {
        didSet { saveCodable(savedStreams, key: Keys.streams) }
    }
    @Published var playlists: [IptvPlaylist] = [] {
        didSet { saveCodable(playlists, key: Keys.playlists) }
    }
    @Published var searchHistory: [String] = [] {
        didSet { saveCodable(searchHistory, key: Keys.searchHistory) }
    }
    @Published var localVideos: [MediaItemModel] = []
    @Published var localMusic: [MediaItemModel] = []
    @Published var vaultItems: [MediaItemModel] = []
    @Published var cachedChannels: [IptvChannel] = []
    @Published var cachedEpg: [EpgProgramme] = []

    // Global presentation state
    @Published var showEqualizerSheet: Bool = false
    @Published var activePlayerQueue: [MediaItemModel] = []
    @Published var activePlayerIndex: Int = 0
    @Published var presentVideoPlayer: Bool = false
    @Published var presentNowPlaying: Bool = false

    private enum Keys {
        static let settings = "gp_settings_v1"
        static let progress = "gp_progress_v1"
        static let streams = "gp_streams_v1"
        static let playlists = "gp_playlists_v1"
        static let searchHistory = "gp_search_history_v1"
    }

    init() {
        let loadedSettings: AppSettings = Self.loadCodable(key: Keys.settings) ?? AppSettings()
        self.settings = loadedSettings
        self.progressMap = Self.loadCodable(key: Keys.progress) ?? [:]
        self.savedStreams = Self.loadCodable(key: Keys.streams) ?? []
        self.playlists = Self.loadCodable(key: Keys.playlists) ?? []
        self.searchHistory = Self.loadCodable(key: Keys.searchHistory) ?? []
        self.cachedChannels = Self.loadChannelsFromDisk()
        rescanSandboxMedia()
    }

    var activePlaylist: IptvPlaylist? {
        if let id = settings.activePlaylistId, let found = playlists.first(where: { $0.id == id }) {
            return found
        }
        return playlists.first
    }

    func makeURLSession() -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 60
        if let proxy = settings.proxyDictionary {
            cfg.connectionProxyDictionary = proxy
        }
        cfg.httpAdditionalHeaders = ["User-Agent": settings.customUserAgent]
        return URLSession(configuration: cfg)
    }

    // History records complete queries only and drops partial prefixes like "O", "Od", "Ody"
    func recordSearchQuery(_ raw: String) {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return }
        let lower = clean.lowercased()
        searchHistory.removeAll { existing in
            let el = existing.lowercased()
            return el == lower || (lower.hasPrefix(el) && el.count < lower.count)
        }
        searchHistory.insert(clean, at: 0)
        if searchHistory.count > 25 { searchHistory = Array(searchHistory.prefix(25)) }
    }

    func deleteSearchQuery(_ q: String) {
        searchHistory.removeAll { $0 == q }
    }

    func updateProgress(id: String, positionSec: Double, durationSec: Double) {
        guard !settings.incognitoMode, !settings.pauseWatchHistory else { return }
        var entry = progressMap[id] ?? PlaybackProgress(positionSec: 0, durationSec: durationSec, lastPlayedAt: Date(), isFavorite: false)
        entry.positionSec = positionSec
        if durationSec > 0 { entry.durationSec = durationSec }
        entry.lastPlayedAt = Date()
        progressMap[id] = entry
        settings.lastPlayedId = id
    }

    func toggleFavorite(id: String) {
        var entry = progressMap[id] ?? PlaybackProgress(positionSec: 0, durationSec: 0, lastPlayedAt: Date(), isFavorite: false)
        entry.isFavorite.toggle()
        progressMap[id] = entry
    }

    func resetSettings() {
        settings = AppSettings()
    }

    func setVaultPin(_ pin: String) {
        settings.vaultPinHash = Self.sha256Hex("gp_vault_salt:" + pin)
    }

    func verifyVaultPin(_ pin: String) -> Bool {
        !settings.vaultPinHash.isEmpty && settings.vaultPinHash == Self.sha256Hex("gp_vault_salt:" + pin)
    }

    static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // Directories inside app sandbox
    var documentsDir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    var videosDir: URL { ensureDir(documentsDir.appendingPathComponent("Videos", isDirectory: true)) }
    var musicDir: URL { ensureDir(documentsDir.appendingPathComponent("Music", isDirectory: true)) }
    var vaultDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = ensureDir(appSupport.appendingPathComponent("Vault", isDirectory: true))
        var vals = URLResourceValues()
        vals.isExcludedFromBackup = true
        try? dir.setResourceValues(vals)
        return dir
    }

    private var channelsCacheFile: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ensureDir(appSupport).appendingPathComponent("iptv_channels_cache.json")
    }

    func replaceChannels(for playlistId: UUID, kind: ContentKind? = nil, with newItems: [IptvChannel]) {
        if let kind = kind {
            cachedChannels.removeAll { $0.playlistId == playlistId && $0.kind == kind }
        } else {
            cachedChannels.removeAll { $0.playlistId == playlistId }
        }
        cachedChannels.append(contentsOf: newItems)
        if let idx = playlists.firstIndex(where: { $0.id == playlistId }) {
            playlists[idx].channelCount = cachedChannels.filter { $0.playlistId == playlistId }.count
            playlists[idx].lastSynced = Date()
        }
        saveChannelsToDisk()
    }

    func removePlaylist(_ playlist: IptvPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        cachedChannels.removeAll { $0.playlistId == playlist.id }
        if settings.activePlaylistId == playlist.id {
            settings.activePlaylistId = playlists.first?.id
        }
        saveChannelsToDisk()
    }

    func rescanSandboxMedia() {
        let videoExts: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "ts", "flv", "wmv", "3gp", "ogv"]
        let audioExts: Set<String> = ["mp3", "m4a", "aac", "flac", "alac", "wav", "opus", "ogg", "wma", "aiff"]

        // Scan both Documents root (Files app drops) and Videos/Music subfolders
        var vids: [MediaItemModel] = []
        var songs: [MediaItemModel] = []
        vids.append(contentsOf: scanDirectory(documentsDir, allowed: videoExts, isMusic: false, recursive: false))
        vids.append(contentsOf: scanDirectory(videosDir, allowed: videoExts, isMusic: false, recursive: true))
        songs.append(contentsOf: scanDirectory(documentsDir, allowed: audioExts, isMusic: true, recursive: false))
        songs.append(contentsOf: scanDirectory(musicDir, allowed: audioExts, isMusic: true, recursive: true))

        localVideos = vids
        localMusic = songs
        vaultItems = scanDirectory(vaultDir, allowed: videoExts.union(audioExts), isMusic: false, recursive: true)
    }

    func importFile(from url: URL, into destination: URL) throws -> URL {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        let target = uniqueDestination(dir: destination, filename: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: target)
        rescanSandboxMedia()
        return target
    }

    func deleteItem(_ item: MediaItemModel) {
        if let url = item.url {
            try? FileManager.default.removeItem(at: url)
            rescanSandboxMedia()
        }
    }

    private func scanDirectory(_ dir: URL, allowed: Set<String>, isMusic: Bool, recursive: Bool) -> [MediaItemModel] {
        let fm = FileManager.default
        let opts: FileManager.DirectoryEnumerationOptions = recursive ? [.skipsHiddenFiles] : [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .isRegularFileKey], options: opts) else {
            return []
        }
        var results: [MediaItemModel] = []
        for case let fileURL as URL in en {
            guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            let ext = fileURL.pathExtension.lowercased()
            guard allowed.contains(ext) else { continue }
            let title = fileURL.deletingPathExtension().lastPathComponent
            let folder = fileURL.deletingLastPathComponent().lastPathComponent
            results.append(MediaItemModel(
                id: fileURL.path,
                urlString: fileURL.absoluteString,
                title: title,
                subtitle: folder,
                folderName: folder,
                fileExtension: ext,
                durationSec: 0,
                sizeBytes: Int64(vals.fileSize ?? 0),
                width: 0,
                height: 0,
                dateAdded: vals.creationDate ?? Date(),
                isMusic: isMusic,
                artworkURL: nil
            ))
        }
        return results
    }

    private func uniqueDestination(dir: URL, filename: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(filename)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            candidate = dir.appendingPathComponent(name)
            n += 1
        }
        return candidate
    }

    private func ensureDir(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func saveSettings() { saveCodable(settings, key: Keys.settings) }
    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
    private static func loadCodable<T: Decodable>(key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func saveChannelsToDisk() {
        let url = channelsCacheFile
        let snapshot = cachedChannels
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func loadChannelsFromDisk() -> [IptvChannel] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let file = appSupport.appendingPathComponent("iptv_channels_cache.json")
        guard let data = try? Data(contentsOf: file),
              let items = try? JSONDecoder().decode([IptvChannel].self, from: data) else { return [] }
        return items
    }
}
