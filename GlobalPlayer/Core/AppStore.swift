import Foundation
import Combine
import Photos
import MediaPlayer
import CryptoKit
import AVFoundation

private final class PermissiveSessionDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    // Theme & Appearance
    @Published var themeMode: ThemeMode { didSet { save() } }
    @Published var accentSeed: AccentSeed { didSet { save() } }

    // Global Engine Tuning (no raw VLC/AVPlayer labels exposed)
    @Published var playbackProfile: PlaybackProfile { didSet { save() } }
    @Published var hwDecoding: Bool { didSet { save() } }
    @Published var deinterlaceMode: DeinterlaceMode { didSet { save() } }
    @Published var networkCachingMs: Int { didSet { save() } }
    @Published var xtreamLiveExt: XtreamLiveExt { didSet { save() } }
    @Published var autoPipEnabled: Bool { didSet { save() } }
    @Published var pipAspectRatio: PipAspectRatio { didSet { save() } }
    @Published var defaultLoopMode: LoopMode { didSet { save() } }
    @Published var resumeMode: ResumeMode { didSet { save() } }
    @Published var defaultSpeed: Float { didSet { save() } }
    @Published var seekStepSeconds: Int { didSet { save() } }
    @Published var backgroundAudioEnabled: Bool { didSet { save() } }
    @Published var autoRotateByVideo: Bool { didSet { save() } }
    @Published var gestureBrightnessEnabled: Bool { didSet { save() } }
    @Published var gestureVolumeEnabled: Bool { didSet { save() } }
    @Published var gestureSeekEnabled: Bool { didSet { save() } }
    @Published var doubleTapSeekEnabled: Bool { didSet { save() } }
    @Published var longPress2xEnabled: Bool { didSet { save() } }
    @Published var pinSubtitlesOutsideZoom: Bool { didSet { save() } }
    @Published var subtitleFontSize: Double { didSet { save() } }
    @Published var subtitleBgOpacity: Double { didSet { save() } }
    @Published var subtitleColorPreset: SubtitleColorPreset { didSet { save() } }
    @Published var subtitleBottomPadding: Double { didSet { save() } }
    @Published var eqBands: [Float] { didSet { save() } }
    @Published var eqPreampDb: Float { didSet { save() } }
    @Published var eqPresetName: String { didSet { save() } }
    @Published var shortcutOrder: [PlayerShortcut] { didSet { save() } }

    // Night Mode & Screen Dimmer (stored separately to keep PersistedState 100% backwards-compatible)
    @Published var nightModeEnabled: Bool { didSet { UserDefaults.standard.set(nightModeEnabled, forKey: "gp_night_mode_enabled") } }
    @Published var screenDimLevel: Double { didSet { UserDefaults.standard.set(screenDimLevel, forKey: "gp_screen_dim_level") } }
    @Published var nightModeWarmth: Double { didSet { UserDefaults.standard.set(nightModeWarmth, forKey: "gp_night_mode_warmth") } }

    // Proxy Settings
    @Published var proxyType: ProxyType { didSet { save() } }
    @Published var proxyHost: String { didSet { save() } }
    @Published var proxyPort: String { didSet { save() } }
    @Published var proxyUsername: String { didSet { save() } }
    @Published var proxyPassword: String { didSet { save() } }

    // View & Sort State
    @Published var videoViewMode: VideoViewMode { didSet { save() } }
    @Published var videoLayoutMode: LayoutMode { didSet { save() } }
    @Published var videoSortField: SortField { didSet { save() } }
    @Published var videoSortAscending: Bool { didSet { save() } }
    @Published var iptvLayoutMode: LayoutMode { didSet { save() } }
    @Published var iptvSortAZ: Bool { didSet { save() } }
    @Published var autoScanPhotos: Bool { didSet { save() } }
    @Published var autoScanMusicLibrary: Bool { didSet { save() } }

    // Library Data
    @Published var videos: [MediaItemModel] = []
    @Published var musicTracks: [MediaItemModel] = []
    @Published var vaultItems: [MediaItemModel] = []
    @Published var isScanningMedia: Bool = false
    @Published var photoAuthStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var musicAuthStatus: MPMediaLibraryAuthorizationStatus = MPMediaLibrary.authorizationStatus()

    // Persisted Sources & State
    @Published var linkedFolders: [LinkedFolderBookmark] = [] { didSet { save() } }
    @Published var networkLocations: [NetworkLocation] = [] { didSet { save() } }
    @Published var iptvSources: [IptvSource] = [] { didSet { save() } }
    @Published var activeIptvSourceId: String? = nil { didSet { save() } }
    @Published var iptvItems: [PlaylistItem] = [] {
        didSet { rebuildSearchIndex(for: iptvItems) }
    }
    var indexedIptvItems: [IndexedPlaylistItem] = []
    @Published var iptvFavorites: Set<String> = [] { didSet { save() } }
    @Published var hiddenIptvGroups: Set<String> = [] { didSet { save() } }
    @Published var recentChannels: [PlaylistItem] = [] { didSet { save() } }
    @Published var bookmarks: [VideoBookmark] = [] { didSet { save() } }
    @Published var xtreamAccountInfo: [String: XtreamAccountInfo] = [:] { didSet { save() } }
    @Published var epgSources: [EpgSource] = [] { didSet { save() } }
    @Published var epgEntries: [EpgEntry] = []
    @Published var recentStreams: [RecentStream] = [] { didSet { save() } }
    @Published var watchPositions: [String: WatchPosition] = [:] { didSet { save() } }
    @Published var lastPlayedMedia: MediaItemModel? = nil { didSet { save() } }
    @Published var searchHistory: [SearchScope: [String]] = [:] { didSet { save() } }

    // Vault
    @Published var vaultPinHash: String? = nil { didSet { save() } }
    @Published var vaultFaceIdEnabled: Bool = true { didSet { save() } }
    @Published var vaultUnlocked: Bool = false

    // Active Player Routing
    @Published var activeVideoItem: MediaItemModel? = nil
    @Published var activeVideoQueue: [MediaItemModel] = []
    @Published var isShowingVideoPlayer: Bool = false
    @Published var isShowingNowPlaying: Bool = false
    @Published var toastMessage: String? = nil

    private let defaultsKey = "gp_ios_v3_state"
    private let legacyKey = "gp_ios_v2_state"
    private var isBootstrapping = true
    private var activeSecurityURLs: [String: URL] = [:]
    private let tlsDelegate = PermissiveSessionDelegate()

    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "flv", "wmv", "webm", "ts", "mts", "m2ts",
        "mpg", "mpeg", "3gp", "3g2", "ogv", "vob", "asf", "rm", "rmvb", "divx", "f4v", "mxf"
    ]
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "wma", "aiff", "aif", "alac",
        "ape", "ac3", "eac3", "dts", "mka", "amr", "caf", "wv", "tak", "mpc"
    ]

    struct PersistedState: Codable {
        var themeMode: ThemeMode = .dark
        var accentSeed: AccentSeed = .crimson
        var playbackProfile: PlaybackProfile = .adaptive
        var hwDecoding: Bool = true
        var deinterlaceMode: DeinterlaceMode = .auto
        var networkCachingMs: Int = 1500
        var xtreamLiveExt: XtreamLiveExt = .auto
        var autoPipEnabled: Bool = true
        var pipAspectRatio: PipAspectRatio = .autoVideo
        var defaultLoopMode: LoopMode = .off
        var resumeMode: ResumeMode = .ask
        var defaultSpeed: Float = 1.0
        var seekStepSeconds: Int = 10
        var backgroundAudioEnabled: Bool = true
        var autoRotateByVideo: Bool = true
        var gestureBrightnessEnabled: Bool = true
        var gestureVolumeEnabled: Bool = true
        var gestureSeekEnabled: Bool = true
        var doubleTapSeekEnabled: Bool = true
        var longPress2xEnabled: Bool = true
        var pinSubtitlesOutsideZoom: Bool = true
        var subtitleFontSize: Double = 18
        var subtitleBgOpacity: Double = 0.55
        var subtitleColorPreset: SubtitleColorPreset = .white
        var subtitleBottomPadding: Double = 38
        var eqBands: [Float] = Array(repeating: 0, count: 10)
        var eqPreampDb: Float = 0
        var eqPresetName: String = "Flat"
        var shortcutOrder: [PlayerShortcut] = PlayerShortcut.defaultOrder
        var proxyType: ProxyType = .off
        var proxyHost: String = ""
        var proxyPort: String = ""
        var proxyUsername: String = ""
        var proxyPassword: String = ""
        var videoViewMode: VideoViewMode = .folders
        var videoLayoutMode: LayoutMode = .list
        var videoSortField: SortField = .dateAdded
        var videoSortAscending: Bool = false
        var iptvLayoutMode: LayoutMode = .list
        var iptvSortAZ: Bool = false
        var autoScanPhotos: Bool = true
        var autoScanMusicLibrary: Bool = true
        var linkedFolders: [LinkedFolderBookmark] = []
        var networkLocations: [NetworkLocation] = []
        var iptvSources: [IptvSource] = []
        var activeIptvSourceId: String? = nil
        var iptvFavorites: [String] = []
        var hiddenIptvGroups: [String] = []
        var recentChannels: [PlaylistItem] = []
        var bookmarks: [VideoBookmark] = []
        var xtreamAccountInfo: [String: XtreamAccountInfo] = [:]
        var epgSources: [EpgSource] = []
        var recentStreams: [RecentStream] = []
        var watchPositions: [String: WatchPosition] = [:]
        var lastPlayedMedia: MediaItemModel? = nil
        var searchHistory: [String: [String]] = [:]
        var vaultPinHash: String? = nil
        var vaultFaceIdEnabled: Bool = true
    }

    init() {
        var s = PersistedState()
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) {
            s = decoded
        } else if let legacy = UserDefaults.standard.data(forKey: legacyKey),
                  let decoded = try? JSONDecoder().decode(PersistedState.self, from: legacy) {
            s = decoded
        }
        self.themeMode = s.themeMode
        self.accentSeed = s.accentSeed
        self.playbackProfile = s.playbackProfile
        self.hwDecoding = s.hwDecoding
        self.deinterlaceMode = s.deinterlaceMode
        self.networkCachingMs = s.networkCachingMs
        self.xtreamLiveExt = s.xtreamLiveExt
        self.autoPipEnabled = s.autoPipEnabled
        self.pipAspectRatio = s.pipAspectRatio
        self.defaultLoopMode = s.defaultLoopMode
        self.resumeMode = s.resumeMode
        self.defaultSpeed = s.defaultSpeed
        self.seekStepSeconds = s.seekStepSeconds
        self.backgroundAudioEnabled = s.backgroundAudioEnabled
        self.autoRotateByVideo = s.autoRotateByVideo
        self.gestureBrightnessEnabled = s.gestureBrightnessEnabled
        self.gestureVolumeEnabled = s.gestureVolumeEnabled
        self.gestureSeekEnabled = s.gestureSeekEnabled
        self.doubleTapSeekEnabled = s.doubleTapSeekEnabled
        self.longPress2xEnabled = s.longPress2xEnabled
        self.pinSubtitlesOutsideZoom = s.pinSubtitlesOutsideZoom
        self.subtitleFontSize = s.subtitleFontSize
        self.subtitleBgOpacity = s.subtitleBgOpacity
        self.subtitleColorPreset = s.subtitleColorPreset
        self.subtitleBottomPadding = s.subtitleBottomPadding
        self.eqBands = s.eqBands.count == 10 ? s.eqBands : Array(repeating: 0, count: 10)
        self.eqPreampDb = s.eqPreampDb
        self.eqPresetName = s.eqPresetName
        self.shortcutOrder = s.shortcutOrder.isEmpty ? PlayerShortcut.defaultOrder : s.shortcutOrder
        self.nightModeEnabled = UserDefaults.standard.bool(forKey: "gp_night_mode_enabled")
        self.screenDimLevel = UserDefaults.standard.object(forKey: "gp_screen_dim_level") as? Double ?? 0.0
        self.nightModeWarmth = UserDefaults.standard.object(forKey: "gp_night_mode_warmth") as? Double ?? 0.22
        self.proxyType = s.proxyType
        self.proxyHost = s.proxyHost
        self.proxyPort = s.proxyPort
        self.proxyUsername = s.proxyUsername
        self.proxyPassword = s.proxyPassword
        self.videoViewMode = s.videoViewMode
        self.videoLayoutMode = s.videoLayoutMode
        self.videoSortField = s.videoSortField
        self.videoSortAscending = s.videoSortAscending
        self.iptvLayoutMode = s.iptvLayoutMode
        self.iptvSortAZ = s.iptvSortAZ
        self.autoScanPhotos = s.autoScanPhotos
        self.autoScanMusicLibrary = s.autoScanMusicLibrary
        self.linkedFolders = s.linkedFolders
        self.networkLocations = s.networkLocations
        self.iptvSources = s.iptvSources
        self.activeIptvSourceId = s.activeIptvSourceId
        self.iptvFavorites = Set(s.iptvFavorites)
        self.hiddenIptvGroups = Set(s.hiddenIptvGroups)
        self.recentChannels = s.recentChannels
        self.bookmarks = s.bookmarks
        self.xtreamAccountInfo = s.xtreamAccountInfo
        self.epgSources = s.epgSources
        self.recentStreams = s.recentStreams
        self.watchPositions = s.watchPositions
        self.lastPlayedMedia = s.lastPlayedMedia
        self.vaultPinHash = s.vaultPinHash
        self.vaultFaceIdEnabled = s.vaultFaceIdEnabled
        var mappedHistory: [SearchScope: [String]] = [:]
        for (k, v) in s.searchHistory {
            if let scope = SearchScope(rawValue: k) { mappedHistory[scope] = v }
        }
        self.searchHistory = mappedHistory
        self.isBootstrapping = false

        ensureSandboxDirectories()
        loadCachedIptv()
        Task { await scanAllMediaSources() }
    }

    private func save() {
        guard !isBootstrapping else { return }
        var hist: [String: [String]] = [:]
        for (k, v) in searchHistory { hist[k.rawValue] = v }
        let state = PersistedState(
            themeMode: themeMode,
            accentSeed: accentSeed,
            playbackProfile: playbackProfile,
            hwDecoding: hwDecoding,
            deinterlaceMode: deinterlaceMode,
            networkCachingMs: networkCachingMs,
            xtreamLiveExt: xtreamLiveExt,
            autoPipEnabled: autoPipEnabled,
            pipAspectRatio: pipAspectRatio,
            defaultLoopMode: defaultLoopMode,
            resumeMode: resumeMode,
            defaultSpeed: defaultSpeed,
            seekStepSeconds: seekStepSeconds,
            backgroundAudioEnabled: backgroundAudioEnabled,
            autoRotateByVideo: autoRotateByVideo,
            gestureBrightnessEnabled: gestureBrightnessEnabled,
            gestureVolumeEnabled: gestureVolumeEnabled,
            gestureSeekEnabled: gestureSeekEnabled,
            doubleTapSeekEnabled: doubleTapSeekEnabled,
            longPress2xEnabled: longPress2xEnabled,
            pinSubtitlesOutsideZoom: pinSubtitlesOutsideZoom,
            subtitleFontSize: subtitleFontSize,
            subtitleBgOpacity: subtitleBgOpacity,
            subtitleColorPreset: subtitleColorPreset,
            subtitleBottomPadding: subtitleBottomPadding,
            eqBands: eqBands,
            eqPreampDb: eqPreampDb,
            eqPresetName: eqPresetName,
            shortcutOrder: shortcutOrder,
            proxyType: proxyType,
            proxyHost: proxyHost,
            proxyPort: proxyPort,
            proxyUsername: proxyUsername,
            proxyPassword: proxyPassword,
            videoViewMode: videoViewMode,
            videoLayoutMode: videoLayoutMode,
            videoSortField: videoSortField,
            videoSortAscending: videoSortAscending,
            iptvLayoutMode: iptvLayoutMode,
            iptvSortAZ: iptvSortAZ,
            autoScanPhotos: autoScanPhotos,
            autoScanMusicLibrary: autoScanMusicLibrary,
            linkedFolders: linkedFolders,
            networkLocations: networkLocations,
            iptvSources: iptvSources,
            activeIptvSourceId: activeIptvSourceId,
            iptvFavorites: Array(iptvFavorites),
            hiddenIptvGroups: Array(hiddenIptvGroups),
            recentChannels: recentChannels,
            bookmarks: bookmarks,
            xtreamAccountInfo: xtreamAccountInfo,
            epgSources: epgSources,
            recentStreams: recentStreams,
            watchPositions: watchPositions,
            lastPlayedMedia: lastPlayedMedia,
            searchHistory: hist,
            vaultPinHash: vaultPinHash,
            vaultFaceIdEnabled: vaultFaceIdEnabled
        )
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func rebuildSearchIndex(for items: [PlaylistItem]) {
        Task.detached(priority: .utility) { [weak self] in
            let indexed = items.map {
                IndexedPlaylistItem(
                    item: $0,
                    titleLower: $0.title.lowercased(),
                    groupLower: $0.group.lowercased()
                )
            }
            await MainActor.run {
                self?.indexedIptvItems = indexed
            }
        }
    }

    func recordRecentChannel(_ ch: PlaylistItem) {
        recentChannels.removeAll { $0.id == ch.id }
        recentChannels.insert(ch, at: 0)
        recentChannels = Array(recentChannels.prefix(20))
    }

    func toggleHideGroup(_ group: String) {
        if hiddenIptvGroups.contains(group) { hiddenIptvGroups.remove(group) }
        else { hiddenIptvGroups.insert(group) }
    }

    func addBookmark(mediaId: String, positionMs: Int64, label: String = "") {
        let lbl = label.isEmpty ? "Moment at \(Formatters.duration(positionMs))" : label
        bookmarks.insert(VideoBookmark(mediaId: mediaId, positionMs: positionMs, label: lbl), at: 0)
        showToast("Bookmarked \(Formatters.duration(positionMs))")
    }

    func removeBookmark(_ id: String) {
        bookmarks.removeAll { $0.id == id }
    }

    func bookmarksFor(mediaId: String) -> [VideoBookmark] {
        bookmarks.filter { $0.mediaId == mediaId }.sorted { $0.positionMs < $1.positionMs }
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            if self.toastMessage == message { self.toastMessage = nil }
        }
    }

    // MARK: - Directories
    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }
    var videosDir: URL { documentsURL.appendingPathComponent("Videos", isDirectory: true) }
    var musicDir: URL { documentsURL.appendingPathComponent("Music", isDirectory: true) }
    var vaultDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent(".vault", isDirectory: true)
    }
    var iptvCacheDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("IptvCache", isDirectory: true)
    }

    private func ensureSandboxDirectories() {
        let fm = FileManager.default
        for dir in [videosDir, musicDir, vaultDir, iptvCacheDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Permissions
    func requestPhotosAndScan() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.photoAuthStatus = status
                if status == .authorized || status == .limited {
                    self.autoScanPhotos = true
                    await self.scanAllMediaSources()
                }
            }
        }
    }

    func requestMusicLibraryAndScan() {
        MPMediaLibrary.requestAuthorization { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.musicAuthStatus = status
                if status == .authorized {
                    self.autoScanMusicLibrary = true
                    await self.scanAllMediaSources()
                }
            }
        }
    }

    // MARK: - Auto Device Media Scanner
    func scanAllMediaSources() async {
        isScanningMedia = true
        photoAuthStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        musicAuthStatus = MPMediaLibrary.authorizationStatus()

        let docURL = documentsURL
        let vDir = videosDir
        let mDir = musicDir
        let vtDir = vaultDir
        let foldersSnapshot = linkedFolders
        let scanPhotos = autoScanPhotos && (photoAuthStatus == .authorized || photoAuthStatus == .limited)
        let scanMusic = autoScanMusicLibrary && (musicAuthStatus == .authorized)

        var newActiveSecurity: [String: URL] = [:]
        var folderURLs: [(LinkedFolderBookmark, URL)] = []
        for b in foldersSnapshot {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: b.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let ok = url.startAccessingSecurityScopedResource()
                if ok || FileManager.default.isReadableFile(atPath: url.path) {
                    newActiveSecurity[b.id] = url
                    folderURLs.append((b, url))
                }
            }
        }
        for (id, oldUrl) in activeSecurityURLs where newActiveSecurity[id] == nil {
            oldUrl.stopAccessingSecurityScopedResource()
        }
        activeSecurityURLs = newActiveSecurity

        let result = await Task.detached(priority: .userInitiated) { () -> ([MediaItemModel], [MediaItemModel], [MediaItemModel]) in
            var foundVideos: [MediaItemModel] = []
            var foundAudio: [MediaItemModel] = []
            var foundVault: [MediaItemModel] = []
            var seenKeys = Set<String>()

            for (root, label) in [(vDir, "Videos"), (mDir, "Music"), (docURL, "Documents")] {
                for item in Self.scanDirectory(root, defaultFolder: label, sourceType: .sandbox, bookmarkId: nil) {
                    if seenKeys.insert(item.uriString).inserted {
                        if item.isVideo { foundVideos.append(item) } else { foundAudio.append(item) }
                    }
                }
            }

            for (bm, url) in folderURLs {
                for item in Self.scanDirectory(url, defaultFolder: bm.name, sourceType: .linkedFolder, bookmarkId: bm.id) {
                    if seenKeys.insert(item.uriString).inserted {
                        if item.isVideo { foundVideos.append(item) } else { foundAudio.append(item) }
                    }
                }
            }

            foundVault = Self.scanDirectory(vtDir, defaultFolder: "Vault", sourceType: .vault, bookmarkId: nil)

            if scanPhotos {
                let opts = PHFetchOptions()
                opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                PHAsset.fetchAssets(with: .video, options: opts).enumerateObjects { asset, _, _ in
                    let resources = PHAssetResource.assetResources(for: asset)
                    let filename = resources.first?.originalFilename ?? "Video_\(asset.localIdentifier.prefix(6)).mov"
                    let title = (filename as NSString).deletingPathExtension
                    var bytes: Int64 = 0
                    if let res = resources.first, let sz = res.value(forKey: "fileSize") as? CLong { bytes = Int64(sz) }
                    let resLabel = (asset.pixelWidth >= 3840 || asset.pixelHeight >= 2160) ? "4K" : ((asset.pixelWidth >= 1920 || asset.pixelHeight >= 1080) ? "1080p" : ((asset.pixelWidth >= 1280 || asset.pixelHeight >= 720) ? "720p" : "\(asset.pixelHeight)p"))
                    let ext = (filename as NSString).pathExtension.uppercased()
                    let item = MediaItemModel(
                        id: "ph_\(asset.localIdentifier)",
                        title: title.isEmpty ? filename : title,
                        uriString: "phasset://\(asset.localIdentifier)",
                        isVideo: true,
                        durationMs: Int64(asset.duration * 1000),
                        sizeBytes: bytes,
                        dateAdded: asset.creationDate?.timeIntervalSince1970 ?? 0,
                        folderName: "Photo Library",
                        resolutionLabel: resLabel,
                        codecLabel: ext,
                        sourceType: .photos,
                        phAssetLocalId: asset.localIdentifier
                    )
                    if seenKeys.insert(item.id).inserted { foundVideos.append(item) }
                }
            }

            if scanMusic {
                if let items = MPMediaQuery.songs().items {
                    for m in items {
                        guard let assetUrl = m.assetURL else { continue }
                        let title = m.title ?? assetUrl.deletingPathExtension().lastPathComponent
                        let item = MediaItemModel(
                            id: "mp_\(m.persistentID)",
                            title: title,
                            uriString: assetUrl.absoluteString,
                            isVideo: false,
                            durationMs: Int64(m.playbackDuration * 1000),
                            sizeBytes: 0,
                            dateAdded: m.dateAdded.timeIntervalSince1970,
                            folderName: m.albumTitle ?? "Unknown Album",
                            artist: m.artist ?? "Unknown Artist",
                            album: m.albumTitle ?? "Unknown Album",
                            codecLabel: "LOCAL",
                            sourceType: .musicLibrary,
                            mediaLibraryPersistentId: m.persistentID
                        )
                        if seenKeys.insert(item.id).inserted { foundAudio.append(item) }
                    }
                }
            }

            return (foundVideos, foundAudio, foundVault)
        }.value

        videos = result.0
        musicTracks = result.1
        vaultItems = result.2
        isScanningMedia = false
    }

    nonisolated private static func scanDirectory(_ root: URL, defaultFolder: String, sourceType: MediaSourceType, bookmarkId: String?) -> [MediaItemModel] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .nameKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var items: [MediaItemModel] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            let isVid = videoExtensions.contains(ext)
            let isAud = audioExtensions.contains(ext)
            guard isVid || isAud else { continue }
            let vals = try? fileURL.resourceValues(forKeys: Set(keys))
            guard vals?.isRegularFile == true else { continue }
            let parentName = fileURL.deletingLastPathComponent().lastPathComponent
            let folder = (fileURL.deletingLastPathComponent().path == root.path) ? defaultFolder : parentName
            items.append(MediaItemModel(
                id: "\(sourceType.rawValue)_\(fileURL.path.hashValue)_\(abs(fileURL.lastPathComponent.hashValue))",
                title: fileURL.deletingPathExtension().lastPathComponent,
                uriString: fileURL.absoluteString,
                isVideo: isVid,
                sizeBytes: Int64(vals?.fileSize ?? 0),
                dateAdded: vals?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                folderName: folder,
                codecLabel: ext.uppercased(),
                sourceType: sourceType,
                bookmarkId: bookmarkId
            ))
        }
        return items
    }

    // MARK: - Linked Folders
    func addLinkedFolder(url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            showToast("Could not save folder access permission.")
            return
        }
        let name = url.lastPathComponent.isEmpty ? "Linked Folder" : url.lastPathComponent
        if !linkedFolders.contains(where: { $0.name == name }) {
            linkedFolders.append(LinkedFolderBookmark(name: name, bookmarkData: data))
        }
        showToast("Linked \"\(name)\"")
        Task { await scanAllMediaSources() }
    }

    func removeLinkedFolder(_ folder: LinkedFolderBookmark) {
        if let url = activeSecurityURLs.removeValue(forKey: folder.id) {
            url.stopAccessingSecurityScopedResource()
        }
        linkedFolders.removeAll { $0.id == folder.id }
        Task { await scanAllMediaSources() }
    }

    // MARK: - Import / Delete
    func importMediaFiles(urls: [URL], intoVault: Bool = false) {
        let fm = FileManager.default
        var imported = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()
            let destDir = intoVault ? vaultDir : (Self.audioExtensions.contains(ext) ? musicDir : videosDir)
            let target = uniqueDestination(dir: destDir, filename: url.lastPathComponent)
            if (try? fm.copyItem(at: url, to: target)) != nil { imported += 1 }
        }
        if imported > 0 {
            showToast(intoVault ? "Locked \(imported) file(s) in Vault" : "Imported \(imported) file(s)")
            Task { await scanAllMediaSources() }
        }
    }

    private func uniqueDestination(dir: URL, filename: String) -> URL {
        let fm = FileManager.default
        var target = dir.appendingPathComponent(filename)
        var counter = 1
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        while fm.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent(ext.isEmpty ? "\(base)_\(counter)" : "\(base)_\(counter).\(ext)")
            counter += 1
        }
        return target
    }

    func deleteLocalMedia(_ item: MediaItemModel) {
        guard item.sourceType == .sandbox || item.sourceType == .vault,
              let url = URL(string: item.uriString) else { return }
        try? FileManager.default.removeItem(at: url)
        Task { await scanAllMediaSources() }
    }

    // MARK: - Resolve Playable URL (PHAsset + Stalker create_link + File + Stream)
    func resolvePlayableURL(for item: MediaItemModel) async -> URL? {
        // On-demand Stalker Portal token resolution!
        if let cmd = item.stalkerCmd, !cmd.isEmpty,
           let sid = item.iptvSourceId,
           let src = iptvSources.first(where: { $0.id == sid }),
           src.type == .stalker {
            let kind: IptvKind = item.isLive ? .live : .movie
            if let fresh = try? await StalkerClient.createLink(source: src, cmd: cmd, kind: kind, session: makeNetworkSession()) {
                return fresh
            }
        }
        if let localId = item.phAssetLocalId {
            return await withCheckedContinuation { continuation in
                let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil)
                guard let asset = fetch.firstObject else { continuation.resume(returning: nil); return }
                let opts = PHVideoRequestOptions()
                opts.isNetworkAccessAllowed = true
                opts.deliveryMode = .highQualityFormat
                PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { avAsset, _, _ in
                    continuation.resume(returning: (avAsset as? AVURLAsset)?.url)
                }
            }
        }
        if let url = URL(string: item.uriString) { return url }
        if let encoded = item.uriString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let u = URL(string: encoded) { return u }
        return URL(fileURLWithPath: item.uriString)
    }

    // MARK: - Playback Triggers
    func openVideo(_ item: MediaItemModel, queue: [MediaItemModel]? = nil) {
        lastPlayedMedia = item
        activeVideoItem = item
        activeVideoQueue = queue ?? [item]
        isShowingVideoPlayer = true
    }

    func recordPosition(id: String, positionMs: Int64, durationMs: Int64) {
        guard durationMs > 5000 else { return }
        if positionMs >= durationMs - 3000 { watchPositions.removeValue(forKey: id) }
        else { watchPositions[id] = WatchPosition(positionMs: positionMs, durationMs: durationMs, updatedAt: Date().timeIntervalSince1970) }
    }

    // MARK: - Prefix-Free Scoped Search History
    func recordSearchQuery(_ raw: String, scope: SearchScope) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        var list = searchHistory[scope] ?? []
        let ql = q.lowercased()
        list.removeAll { existing in
            let el = existing.lowercased()
            return el == ql || ql.hasPrefix(el) || el.hasPrefix(ql)
        }
        list.insert(q, at: 0)
        searchHistory[scope] = Array(list.prefix(15))
    }

    func clearSearchHistory(scope: SearchScope) { searchHistory[scope] = [] }

    // MARK: - IPTV & EPG Persistence
    private func iptvCacheFile(for sourceId: String) -> URL {
        iptvCacheDir.appendingPathComponent("\(sourceId).json")
    }

    func loadCachedIptv() {
        guard let activeId = activeIptvSourceId ?? iptvSources.first?.id else { iptvItems = []; return }
        activeIptvSourceId = activeId
        let url = iptvCacheFile(for: activeId)
        if let data = try? Data(contentsOf: url),
           let items = try? JSONDecoder().decode([PlaylistItem].self, from: data) {
            iptvItems = items
        } else {
            iptvItems = []
        }
    }

    func saveIptvCache(sourceId: String, items: [PlaylistItem]) {
        let url = iptvCacheFile(for: sourceId)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: url, options: .atomic)
        }
        if let idx = iptvSources.firstIndex(where: { $0.id == sourceId }) {
            iptvSources[idx].itemCount = items.count
            iptvSources[idx].lastUpdated = Date().timeIntervalSince1970
        }
        activeIptvSourceId = sourceId
        iptvItems = items
    }

    func updateStalkerEndpoint(sourceId: String, endpoint: String) {
        if let idx = iptvSources.firstIndex(where: { $0.id == sourceId }) {
            iptvSources[idx].stalkerEndpoint = endpoint
        }
    }

    func removeIptvSource(_ source: IptvSource) {
        try? FileManager.default.removeItem(at: iptvCacheFile(for: source.id))
        iptvSources.removeAll { $0.id == source.id }
        if activeIptvSourceId == source.id {
            activeIptvSourceId = iptvSources.first?.id
            loadCachedIptv()
        }
    }

    func toggleFavorite(_ itemId: String) {
        if iptvFavorites.contains(itemId) { iptvFavorites.remove(itemId) }
        else { iptvFavorites.insert(itemId) }
    }

    func epgNow(for tvgId: String) -> EpgEntry? {
        guard !tvgId.isEmpty else { return nil }
        let key = tvgId.lowercased()
        return epgEntries.first { $0.isNow && $0.channelId.lowercased() == key }
    }

    func addAndFetchEpgSource(name: String, urlString: String) async {
        let cleanUrl = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: cleanUrl) else { return }
        let src = EpgSource(name: name.isEmpty ? (url.host ?? "EPG Guide") : name, url: cleanUrl)
        epgSources.append(src)
        if let (data, _) = try? await makeNetworkSession().data(from: url) {
            let parsed = XmltvParser.parse(data: data)
            epgEntries = parsed
            showToast("Loaded \(parsed.count) EPG programmes")
        }
    }

    func addRecentStream(title: String, urlString: String, headers: [String: String] = [:], drmInfo: DrmInfo? = nil) {
        recentStreams.removeAll { $0.urlString == urlString }
        recentStreams.insert(RecentStream(title: title, urlString: urlString, headers: headers, drmInfo: drmInfo), at: 0)
        recentStreams = Array(recentStreams.prefix(30))
    }

    func addNetworkLocation(_ loc: NetworkLocation) {
        networkLocations.removeAll { $0.id == loc.id }
        networkLocations.insert(loc, at: 0)
    }
    func removeNetworkLocation(_ loc: NetworkLocation) {
        networkLocations.removeAll { $0.id == loc.id }
    }

    // MARK: - Proxy- & TLS-Aware URLSession
    func makeNetworkSession(requestTimeout: TimeInterval = 25, resourceTimeout: TimeInterval = 60) -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout
        if proxyType != .off, !proxyHost.trimmingCharacters(in: .whitespaces).isEmpty,
           let port = Int(proxyPort.trimmingCharacters(in: .whitespaces)) {
            let host = proxyHost.trimmingCharacters(in: .whitespaces)
            if proxyType == .http {
                cfg.connectionProxyDictionary = [
                    kCFNetworkProxiesHTTPEnable: 1,
                    kCFNetworkProxiesHTTPProxy: host,
                    kCFNetworkProxiesHTTPPort: port,
                    "HTTPSEnable": 1,
                    "HTTPSProxy": host,
                    "HTTPSPort": port
                ]
            } else if proxyType == .socks5 {
                cfg.connectionProxyDictionary = [
                    "SOCKSEnable": 1,
                    "SOCKSProxy": host,
                    "SOCKSPort": port
                ]
            }
        }
        return URLSession(configuration: cfg, delegate: tlsDelegate, delegateQueue: nil)
    }

    func makeXtreamSession() -> URLSession {
        makeNetworkSession(requestTimeout: 90, resourceTimeout: 180)
    }

    var proxyArgument: String? {
        guard proxyType != .off else { return nil }
        let host = proxyHost.trimmingCharacters(in: .whitespaces)
        let port = proxyPort.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !port.isEmpty else { return nil }
        let scheme = proxyType == .socks5 ? "socks5" : "http"
        if !proxyUsername.isEmpty { return "\(scheme)://\(proxyUsername):\(proxyPassword)@\(host):\(port)" }
        return "\(scheme)://\(host):\(port)"
    }

    // MARK: - Vault PIN
    func hashPin(_ pin: String) -> String {
        SHA256.hash(data: Data("gp_vault_\(pin)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func setVaultPin(_ pin: String) { vaultPinHash = hashPin(pin); vaultUnlocked = true }
    func verifyVaultPin(_ pin: String) -> Bool {
        guard let stored = vaultPinHash else { return false }
        let ok = hashPin(pin) == stored
        if ok { vaultUnlocked = true }
        return ok
    }

    // MARK: - Filtered & Sorted Videos
    var sortedVideos: [MediaItemModel] {
        let arr = videos.sorted { a, b in
            switch videoSortField {
            case .title: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .dateAdded: return a.dateAdded < b.dateAdded
            case .duration: return a.durationMs < b.durationMs
            case .size: return a.sizeBytes < b.sizeBytes
            }
        }
        return videoSortAscending ? arr : arr.reversed()
    }

    var continueWatchingVideos: [MediaItemModel] {
        videos
            .filter { watchPositions[$0.id] != nil }
            .sorted { (watchPositions[$0.id]?.updatedAt ?? 0) > (watchPositions[$1.id]?.updatedAt ?? 0) }
    }
}
