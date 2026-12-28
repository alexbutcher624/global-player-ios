import Foundation
import AVFoundation
import AVKit
import MediaPlayer
import Photos
import UIKit
import VLCKit

enum ActivePipeline {
    case universal // libVLC + FFmpeg core
    case native    // hardware pipeline (Photos / Music / FairPlay / ClearKey HLS proxy)
}

struct MediaTrackOption: Identifiable, Hashable {
    let id: Int32
    let name: String
}

struct StreamQualityOption: Identifiable, Hashable {
    let id: String
    let label: String
    let width: Int
    let height: Int
    let bandwidth: Double // bits/sec; 0 = uncapped (Auto / Highest)
    let isAuto: Bool
    var badgeLabel: String {
        if isAuto { return "Auto" }
        if height >= 2160 { return "4K" }
        if height > 0 { return "\(height)p" }
        if bandwidth > 0 { return String(format: "%.1fM", bandwidth / 1_000_000) }
        return "HD"
    }
    static let autoHighest = StreamQualityOption(
        id: "auto",
        label: "Auto (Highest)",
        width: 0,
        height: 0,
        bandwidth: 0,
        isAuto: true
    )
    static let fallbackTiers: [StreamQualityOption] = [
        .autoHighest,
        StreamQualityOption(id: "cap_1080", label: "Full HD · 1080p", width: 1920, height: 1080, bandwidth: 6_000_000, isAuto: false),
        StreamQualityOption(id: "cap_720", label: "HD · 720p", width: 1280, height: 720, bandwidth: 3_000_000, isAuto: false),
        StreamQualityOption(id: "cap_480", label: "SD · 480p", width: 854, height: 480, bandwidth: 1_200_000, isAuto: false),
        StreamQualityOption(id: "cap_360", label: "Data Saver · 360p", width: 640, height: 360, bandwidth: 650_000, isAuto: false)
    ]
}

/// Unified **Global Engine**:
/// Silently picks the optimal pipeline, decrypts MPEG-DASH ClearKey streams on-device
/// via `DashClearKeyProxy`, resolves Stalker Portal `create_link` tokens on-demand,
/// and executes automatic multi-stage fallback (.ts ↔ .m3u8, alternate User-Agents,
/// secondary decoder pipeline) so users never see manual VLC/AVPlayer switches.
@MainActor
final class MediaPlayerEngine: NSObject, ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var currentTimeMs: Int64 = 0
    @Published var durationMs: Int64 = 0
    @Published var playbackRate: Float = 1.0
    @Published var loopMode: LoopMode = .off
    @Published var activePipeline: ActivePipeline = .universal
    @Published var volumeBoostPercent: Int = 100 // 0..200%
    @Published var isMuted: Bool = false
    @Published var errorMessage: String? = nil
    @Published var statusNote: String? = nil
    @Published var drmDiagnostic: DrmInfo? = nil
    @Published var streamSummary: String = "Ready"

    // Tracks & Quality Selection
    @Published var audioTracks: [MediaTrackOption] = []
    @Published var subtitleTracks: [MediaTrackOption] = []
    @Published var videoTracks: [MediaTrackOption] = []
    @Published var selectedAudioTrackId: Int32 = -1
    @Published var selectedSubtitleTrackId: Int32 = -1
    @Published var selectedVideoTrackId: Int32 = -1
    @Published var qualityOptions: [StreamQualityOption] = []
    @Published var selectedQualityId: String = "auto"
    @Published var activeQualityLabel: String = "Auto"
    private var qualityFetchTask: Task<Void, Never>? = nil

    // External SRT/VTT overlay cues
    @Published var externalCues: [SubtitleCue] = []
    @Published var activeSubtitleText: String = ""

    // Sync, Aspect, A-B Repeat, Sleep
    @Published var audioDelayMs: Int = 0
    @Published var subtitleDelayMs: Int = 0
    @Published var aspectPreset: AspectPreset = .auto
    @Published var abStartMs: Int64? = nil
    @Published var abEndMs: Int64? = nil
    @Published var sleepRemainingSec: Int = 0

    // Picture-in-Picture (100% REAL Apple System PiP!)
    @Published var isPipActive: Bool = false
    @Published var isFloatingPip: Bool = false
    @Published var canStartPip: Bool = false
    @Published var sleepAtEndOfMedia: Bool = false
    private var desiredAutoPip: Bool = true
    private var pendingSystemPip: Bool = false
    private var pipPossibleObserver: NSKeyValueObservation?
    private weak var lastStoreRef: AppStore?
    var onRestoreFromPip: (() -> Void)?

    // Live Video Adjustments (Contrast, Brightness, Saturation, Gamma, Hue)
    @Published var videoContrast: Float = 1.0
    @Published var videoBrightness: Float = 1.0
    @Published var videoSaturation: Float = 1.0
    @Published var videoGamma: Float = 1.0
    @Published var videoHue: Float = 0.0

    // Metadata
    @Published var videoSize: CGSize = .zero
    @Published var currentItem: MediaItemModel? = nil
    @Published var queue: [MediaItemModel] = []
    @Published var currentIndex: Int = 0

    // Internal Engines
    let universalCore: VLCMediaPlayer
    let nativeCore = AVPlayer()
    private var pipController: AVPictureInPictureController?
    private weak var universalDrawableView: UIView?
    private var avTimeObserver: Any?
    private var avStatusObserver: NSKeyValueObservation?
    private var avTimeControlObserver: NSKeyValueObservation?
    private var sleepTimer: Timer?
    private var eqBands: [Float] = Array(repeating: 0, count: 10)
    private var preampDb: Float = 0
    private var hwDecoding: Bool = true
    private var deinterlaceMode: DeinterlaceMode = .auto
    private var networkCachingMs: Int = 1500
    private var proxyUrl: String? = nil
    private var lastAspectPtr: UnsafeMutablePointer<CChar>? = nil
    private var lastKnownTitle = ""
    private var lastProgressSaveAt: TimeInterval = 0
    private var lastTickTimeMs: Int64 = -1
    private var lastTickWallTime: TimeInterval = 0
    private var bufferingDebounceTask: Task<Void, Never>? = nil
    private var autoPlayWatchdogTask: Task<Void, Never>? = nil
    private var stallNudgeTask: Task<Void, Never>? = nil
    private var userRequestedPause: Bool = false
    private var endReachedCallback: (() -> Void)?

    // Multi-stage silent auto-recovery queue
    private struct RetryAttempt {
        let url: URL
        let pipeline: ActivePipeline
        let userAgent: String
        let label: String
    }
    private var retryQueue: [RetryAttempt] = []
    private var currentResolvedURL: URL? = nil
    private var currentAttemptResumeMs: Int64 = 0

    var onSavePosition: ((String, Int64, Int64) -> Void)?
    var onToast: ((String) -> Void)?

    private static let universalExtensions: Set<String> = [
        "mkv", "avi", "flv", "wmv", "webm", "ts", "mts", "m2ts", "mpg", "mpeg",
        "ogv", "vob", "asf", "rm", "rmvb", "divx", "f4v", "mxf", "3gp", "3g2",
        "flac", "opus", "ogg", "wma", "ape", "ac3", "eac3", "dts", "mka", "amr", "wv", "tak", "mpc"
    ]
    private static let universalSchemes: Set<String> = ["rtsp", "rtmp", "rtmps", "mms", "mmsh", "udp", "rtp", "smb", "ftp", "sftp"]

    override init() {
        self.universalCore = VLCMediaPlayer()
        super.init()
        configureAudioSession()
        universalCore.delegate = self
        setupRemoteCommands()
        observeNativeCore()
    }

    deinit {
        if let p = lastAspectPtr { free(p) }
        if let obs = avTimeObserver { nativeCore.removeTimeObserver(obs) }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            // Transient interruption safe to ignore
        }
    }

    // MARK: - Surface Binding
    func attachUniversalSurface(_ view: UIView) {
        universalDrawableView = view
        universalCore.drawable = view
    }

    func attachNativeSurface(_ layer: AVPlayerLayer) {
        layer.player = nativeCore
        if AVPictureInPictureController.isPictureInPictureSupported() {
            // Only recreate if playerLayer changed so active PiP isn't torn down!
            if pipController?.playerLayer !== layer {
                pipPossibleObserver = nil
                let controller = AVPictureInPictureController(playerLayer: layer)
                controller?.delegate = self
                if #available(iOS 14.2, *) {
                    controller?.canStartPictureInPictureAutomaticallyFromInline = desiredAutoPip
                }
                pipController = controller
                pipPossibleObserver = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pip, _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.canStartPip = pip.isPictureInPicturePossible
                        if pip.isPictureInPicturePossible && self.pendingSystemPip {
                            self.pendingSystemPip = false
                            pip.startPictureInPicture()
                        }
                    }
                }
            } else if #available(iOS 14.2, *) {
                pipController?.canStartPictureInPictureAutomaticallyFromInline = desiredAutoPip
            }
        } else {
            canStartPip = false
        }
    }

    func startPip(store: AppStore? = nil) {
        if let store { lastStoreRef = store }
        configureAudioSession()

        // Case 1: Native pipeline ready -> start REAL Apple System PiP immediately!
        if activePipeline == .native {
            if let pip = pipController, pip.isPictureInPicturePossible {
                pendingSystemPip = false
                pip.startPictureInPicture()
                return
            }
            // Stream still warming up -> start real Apple System PiP automatically the instant frames render!
            pendingSystemPip = true
            onToast?("Starting Picture-in-Picture…")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
                if self?.pendingSystemPip == true {
                    self?.pendingSystemPip = false
                    self?.onToast?("PiP unavailable for this stream yet — try again once video plays.")
                }
            }
            return
        }

        // Case 2: Currently on universal core -> seamlessly promote .m3u8, Apple-native VOD (.mp4/.m4v/.mov),
        // OR live .ts (via LocalLiveTsProxy) to native for REAL Apple System PiP!
        guard let item = currentItem else { return }
        if let alt = item.alternateUriString, alt.lowercased().contains(".m3u8"), let altUrl = URL(string: alt) {
            pendingSystemPip = true
            onToast?("Preparing Picture-in-Picture…")
            userRequestedPause = false
            activePipeline = .native
            universalCore.stop()
            startNative(item: item, url: altUrl, resumeMs: item.isLive ? 0 : currentTimeMs, userAgent: nil)
            return
        }
        if !item.isLive, let rawUrl = currentResolvedURL {
            let ext = rawUrl.pathExtension.lowercased()
            let nativeVodExts: Set<String> = ["mp4", "m4v", "mov", "m3u8"]
            if nativeVodExts.contains(ext) {
                pendingSystemPip = true
                onToast?("Preparing Picture-in-Picture…")
                userRequestedPause = false
                let resumeAt = max(0, currentTimeMs)
                activePipeline = .native
                universalCore.stop()
                let ua = item.httpHeaders["User-Agent"] ?? "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/6.0)"
                startNative(item: item, url: rawUrl, resumeMs: resumeAt, userAgent: ua)
                return
            }
        }
        if item.isLive, let rawUrl = currentResolvedURL, rawUrl.scheme?.lowercased().hasPrefix("http") == true,
           let st = store ?? lastStoreRef {
            pendingSystemPip = true
            onToast?("Preparing Picture-in-Picture…")
            Task {
                do {
                    let localHLS = try await LocalLiveTsProxy.shared.start(sourceURL: rawUrl, headers: item.httpHeaders, urlSession: st.makeNetworkSession())
                    self.userRequestedPause = false
                    self.activePipeline = .native
                    self.universalCore.stop()
                    self.startNative(item: item, url: localHLS, resumeMs: 0, userAgent: nil)
                } catch {
                    self.pendingSystemPip = false
                    self.onToast?("System PiP is not supported for this codec/protocol on iOS.")
                }
            }
            return
        }
        onToast?("System PiP requires an Apple-compatible format (MP4/MOV/M4V/HLS/TS/DASH).")
    }

    func applyVideoAdjustments() {
        let isDefault = abs(videoContrast - 1.0) < 0.02 &&
            abs(videoBrightness - 1.0) < 0.02 &&
            abs(videoSaturation - 1.0) < 0.02 &&
            abs(videoGamma - 1.0) < 0.02 &&
            abs(videoHue) < 1.0
        universalCore.adjustFilter.isEnabled = !isDefault
        if !isDefault {
            universalCore.adjustFilter.contrast.value = NSNumber(value: videoContrast)
            universalCore.adjustFilter.brightness.value = NSNumber(value: videoBrightness)
            universalCore.adjustFilter.saturation.value = NSNumber(value: videoSaturation)
            universalCore.adjustFilter.gamma.value = NSNumber(value: videoGamma)
            universalCore.adjustFilter.hue.value = NSNumber(value: videoHue)
        }
    }

    func resetVideoAdjustments() {
        videoContrast = 1.0
        videoBrightness = 1.0
        videoSaturation = 1.0
        videoGamma = 1.0
        videoHue = 0.0
        universalCore.adjustFilter.isEnabled = false
    }

    func setPipAutoEnter(_ enabled: Bool) {
        desiredAutoPip = enabled
        if #available(iOS 14.2, *) {
            pipController?.canStartPictureInPictureAutomaticallyFromInline = enabled
        }
    }

    // MARK: - Settings Sync
    func applySettings(store: AppStore) {
        hwDecoding = (store.playbackProfile != .compatibility) && store.hwDecoding
        deinterlaceMode = store.deinterlaceMode
        switch store.playbackProfile {
        case .lowLatency: networkCachingMs = 800
        case .stable: networkCachingMs = 3500
        case .compatibility: networkCachingMs = 2500
        case .adaptive: networkCachingMs = store.networkCachingMs
        }
        proxyUrl = store.proxyArgument
        eqBands = store.eqBands
        preampDb = store.eqPreampDb
        loopMode = store.defaultLoopMode
        setPipAutoEnter(store.autoPipEnabled)
        applyEqualizer()
        applyDeinterlace()
    }

    // MARK: - Smart Unified Routing + ClearKey DASH + Stalker + Auto-Recovery
    func loadItem(
        item: MediaItemModel,
        queue: [MediaItemModel]? = nil,
        store: AppStore,
        resumeMs: Int64 = 0
    ) {
        stopPlaybackOnly()
        bufferingDebounceTask?.cancel()
        pendingSystemPip = false
        userRequestedPause = false
        lastStoreRef = store
        errorMessage = nil
        statusNote = "Connecting…"
        isBuffering = true
        currentItem = item
        drmDiagnostic = item.drmInfo
        if let q = queue, !q.isEmpty {
            self.queue = q
            self.currentIndex = q.firstIndex(where: { $0.id == item.id }) ?? 0
        } else if self.queue.isEmpty {
            self.queue = [item]
            self.currentIndex = 0
        }
        externalCues = []
        activeSubtitleText = ""
        abStartMs = nil
        abEndMs = nil
        audioTracks = []
        subtitleTracks = []
        videoTracks = []
        qualityFetchTask?.cancel()
        qualityFetchTask = nil
        qualityOptions = item.isRemote ? StreamQualityOption.fallbackTiers : []
        selectedQualityId = "auto"
        activeQualityLabel = "Auto"
        videoSize = .zero
        lastKnownTitle = item.title
        durationMs = item.durationMs
        currentTimeMs = 0
        lastTickTimeMs = -1
        currentAttemptResumeMs = resumeMs
        retryQueue = []
        DashClearKeyProxy.shared.stop()
        LocalLiveTsProxy.shared.stop()

        Task {
            guard var resolvedURL = await store.resolvePlayableURL(for: item) else {
                self.isBuffering = false
                self.errorMessage = "Could not open this media source."
                return
            }

            let lowerStr = resolvedURL.absoluteString.lowercased()
            let isDashOrClearKey = lowerStr.contains(".mpd") || lowerStr.contains("/mpd") || lowerStr.contains("format=mpd") || item.drmInfo?.scheme == .clearkey
            if isDashOrClearKey && !resolvedURL.isFileURL {
                self.statusNote = item.drmInfo?.scheme == .clearkey ? "Preparing ClearKey stream…" : "Preparing DASH stream…"
                do {
                    let localHLS = try await DashClearKeyProxy.shared.prepareStream(
                        mpdURL: resolvedURL,
                        headers: item.httpHeaders,
                        drmInfo: item.drmInfo,
                        urlSession: store.makeNetworkSession()
                    )
                    resolvedURL = localHLS
                    self.streamSummary = item.drmInfo?.scheme == .clearkey ? "Global Engine · ClearKey" : "Global Engine · DASH"
                    self.currentResolvedURL = resolvedURL
                    self.retryQueue = [
                        RetryAttempt(url: resolvedURL, pipeline: .universal, userAgent: "GlobalPlayer/6.0", label: "Fallback pipeline")
                    ]
                    self.activePipeline = .native
                    self.startNative(item: item, url: resolvedURL, resumeMs: resumeMs, userAgent: nil)
                    self.updateNowPlayingInfo()
                    return
                } catch {
                    self.statusNote = "Trying alternate stream path…"
                }
            }

            self.currentResolvedURL = resolvedURL
            self.buildRetryChain(for: item, primaryURL: resolvedURL, profile: store.playbackProfile)
            self.startNextAttempt(item: item, resumeMs: resumeMs)
        }
    }

    private func buildRetryChain(for item: MediaItemModel, primaryURL: URL, profile: PlaybackProfile) {
        let primaryUA = item.httpHeaders["User-Agent"] ?? "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/4.0)"
        var attempts: [RetryAttempt] = []

        // KEY PiP WIN: If this is an Xtream live channel whose primary URL is .ts and alternate is .m3u8,
        // try .m3u8 on the native hardware pipeline FIRST so real Apple System PiP + Auto-PiP works!
        if item.isLive,
           item.httpHeaders.isEmpty,
           profile != .compatibility,
           primaryURL.pathExtension.lowercased() == "ts",
           let altStr = item.alternateUriString,
           altStr.lowercased().contains(".m3u8"),
           let altM3u8 = URL(string: altStr) {
            attempts.append(RetryAttempt(url: altM3u8, pipeline: .native, userAgent: primaryUA, label: "Native HLS (PiP)"))
            attempts.append(RetryAttempt(url: primaryURL, pipeline: .universal, userAgent: primaryUA, label: "MPEG-TS"))
            attempts.append(RetryAttempt(url: altM3u8, pipeline: .universal, userAgent: primaryUA, label: "HLS fallback"))
        } else {
            let initial = chooseInitialPipeline(for: item, url: primaryURL, profile: profile)
            let secondary: ActivePipeline = (initial == .universal) ? .native : .universal
            attempts.append(RetryAttempt(url: primaryURL, pipeline: initial, userAgent: primaryUA, label: "Primary"))
            if let altStr = item.alternateUriString, let altURL = URL(string: altStr) {
                attempts.append(RetryAttempt(url: altURL, pipeline: .native, userAgent: primaryUA, label: "Alternate HLS"))
                attempts.append(RetryAttempt(url: altURL, pipeline: .universal, userAgent: primaryUA, label: "Alternate format"))
            }
            if item.drmInfo?.scheme != .fairplay {
                attempts.append(RetryAttempt(url: primaryURL, pipeline: secondary, userAgent: primaryUA, label: "Secondary pipeline"))
            }
        }

        if item.isRemote && (primaryURL.scheme?.lowercased().hasPrefix("http") == true) {
            attempts.append(RetryAttempt(url: primaryURL, pipeline: .universal, userAgent: "VLC/3.0.20 LibVLC/3.0.20", label: "Compat UA"))
        }
        retryQueue = attempts
    }

    private func chooseInitialPipeline(for item: MediaItemModel, url: URL, profile: PlaybackProfile) -> ActivePipeline {
        if item.drmInfo?.scheme == .fairplay { return .native }
        if item.sourceType == .photos || item.sourceType == .musicLibrary { return .native }
        if profile == .compatibility { return .universal }
        let scheme = (url.scheme ?? "").lowercased()
        if Self.universalSchemes.contains(scheme) { return .universal }
        if !item.httpHeaders.isEmpty { return .universal }
        let ext = url.pathExtension.lowercased()
        if Self.universalExtensions.contains(ext) { return .universal }
        // Native Apple hardware pipeline handles MP4, M4V, MOV & HLS (.m3u8) — including
        // Xtream Movies & Series — with silky decoding and 100% genuine Apple System PiP!
        if ext == "m3u8" || ext == "mp4" || ext == "m4v" || ext == "mov" { return .native }
        if !item.isLive { return .native }
        return .native
    }

    private func startNextAttempt(item: MediaItemModel, resumeMs: Int64) {
        guard !retryQueue.isEmpty else {
            isBuffering = false
            isPlaying = false
            let hint: String
            if let drm = item.drmInfo, !drm.isSupportedNativelyOnIOS {
                hint = "\n\(drm.iosNote)"
            } else {
                hint = "\nThe server may be offline, geo-blocked, or expired. Try refreshing your playlist or enabling a proxy."
            }
            errorMessage = "Unable to play this stream.\(hint)"
            return
        }
        let attempt = retryQueue.removeFirst()
        activePipeline = attempt.pipeline
        streamSummary = item.drmInfo?.scheme == .clearkey ? "Global Engine · ClearKey" : "Global Engine · \(item.isLive ? "Live" : "HD")"
        if attempt.label != "Primary" {
            statusNote = "Optimizing playback…"
        }
        if attempt.pipeline == .universal {
            startUniversal(item: item, url: attempt.url, resumeMs: resumeMs, userAgent: attempt.userAgent)
        } else {
            startNative(item: item, url: attempt.url, resumeMs: resumeMs, userAgent: attempt.userAgent)
        }
        updateNowPlayingInfo()
    }

    private func startUniversal(item: MediaItemModel, url: URL, resumeMs: Int64, userAgent: String) {
        let media = url.isFileURL ? VLCMedia(path: url.path) : VLCMedia(url: url)
        let cache = item.isLive ? max(800, networkCachingMs) : max(600, min(networkCachingMs, 4000))
        media.addOption(":network-caching=\(cache)")
        media.addOption(":live-caching=\(cache)")
        media.addOption(":file-caching=600")
        media.addOption(":clock-jitter=0")
        media.addOption(":clock-synchro=0")
        media.addOption(":http-reconnect=1")
        media.addOption(":subsdec-encoding=UTF-8")
        media.addOption(":http-user-agent=\(userAgent)")
        media.addOption(hwDecoding ? ":avcodec-hw=any" : ":avcodec-hw=none")

        if let ref = item.httpHeaders["Referer"] { media.addOption(":http-referrer=\(ref)") }
        if let cookie = item.httpHeaders["Cookie"], let host = url.host {
            _ = media.storeCookie(cookie, forHost: host, path: "/")
        }
        if let proxy = proxyUrl { media.addOption(":http-proxy=\(proxy)") }

        universalCore.drawable = universalDrawableView
        universalCore.media = media
        if abs(playbackRate - 1.0) > 0.02 {
            universalCore.rate = playbackRate
        }
        applyEqualizer()
        applyDeinterlace()
        applyAspect()
        if let a = vlcAudioObj() {
            a.isMuted = isMuted
            a.volume = Int32(max(0, min(200, volumeBoostPercent)))
        }

        isBuffering = true
        isPlaying = true
        universalCore.play()
        scheduleAutoPlayWatchdog()

        if resumeMs > 2000 && !item.isLive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, self.activePipeline == .universal else { return }
                self.seek(toMs: resumeMs)
            }
        }
    }

    private func startNative(item: MediaItemModel, url: URL, resumeMs: Int64, userAgent: String?) {
        var hdrs = item.httpHeaders
        if let ua = userAgent, hdrs["User-Agent"] == nil { hdrs["User-Agent"] = ua }
        let avItem: AVPlayerItem
        if !hdrs.isEmpty && !url.isFileURL && url.host != "127.0.0.1" {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": hdrs])
            avItem = AVPlayerItem(asset: asset)
        } else {
            avItem = AVPlayerItem(url: url)
        }
        avItem.preferredForwardBufferDuration = item.isLive ? 3.0 : 5.0
        // Highest quality by default (uncapped resolution & bitrate)
        avItem.preferredPeakBitRate = 0
        if #available(iOS 15.0, *) {
            avItem.preferredMaximumResolution = .zero
        }
        nativeCore.automaticallyWaitsToMinimizeStalling = true

        if url.scheme?.lowercased().hasPrefix("http") == true {
            discoverQualityOptions(from: url, headers: hdrs, isRemote: item.isRemote)
        }

        avStatusObserver = avItem.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.activePipeline == .native else { return }
                switch observed.status {
                case .readyToPlay:
                    self.errorMessage = nil
                    let dur = observed.duration.seconds
                    if dur.isFinite && dur > 0 { self.durationMs = Int64(dur * 1000) }
                    if let track = observed.asset.tracks(withMediaType: .video).first {
                        let natural = track.naturalSize.applying(track.preferredTransform)
                        self.videoSize = CGSize(width: abs(natural.width), height: abs(natural.height))
                    }
                    self.refreshNativeTracks()
                    if resumeMs > 2000 && !item.isLive {
                        let cm = CMTime(value: resumeMs, timescale: 1000)
                        self.nativeCore.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                            Task { @MainActor [weak self] in
                                guard let self, !self.userRequestedPause, self.activePipeline == .native else { return }
                                self.nativeCore.playImmediately(atRate: self.playbackRate)
                                self.isPlaying = true
                                self.isBuffering = false
                                self.statusNote = nil
                            }
                        }
                    } else if !self.userRequestedPause {
                        self.nativeCore.playImmediately(atRate: self.playbackRate)
                        self.isPlaying = true
                        self.isBuffering = false
                        self.statusNote = nil
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isBuffering = false
                    self.isPlaying = false
                    if let cur = self.currentItem {
                        self.startNextAttempt(item: cur, resumeMs: resumeMs)
                    }
                default:
                    break
                }
            }
        }

        NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleNativeEnded), name: .AVPlayerItemDidPlayToEndTime, object: avItem)

        nativeCore.replaceCurrentItem(with: avItem)
        nativeCore.isMuted = isMuted
        nativeCore.volume = Float(min(100, volumeBoostPercent)) / 100.0
        // Do NOT override nativeCore.rate before readyToPlay — wait for .readyToPlay -> playImmediately(atRate:)!
        nativeCore.play()
        isPlaying = true
        isBuffering = true
        scheduleAutoPlayWatchdog()
    }

    private func scheduleAutoPlayWatchdog() {
        autoPlayWatchdogTask?.cancel()
        autoPlayWatchdogTask = Task { [weak self] in
            let delays: [UInt64] = [1_200_000_000, 1_800_000_000, 2_200_000_000]
            for ns in delays {
                try? await Task.sleep(nanoseconds: ns)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          !self.userRequestedPause,
                          self.errorMessage == nil,
                          self.currentItem != nil,
                          self.lastTickTimeMs <= 0 else { return }
                    if self.activePipeline == .native {
                        if self.nativeCore.currentItem?.status == .readyToPlay {
                            self.nativeCore.playImmediately(atRate: self.playbackRate)
                            self.isPlaying = true
                        } else {
                            self.nativeCore.play()
                        }
                    } else {
                        if self.universalCore.state != .error && self.universalCore.state != .stopped {
                            self.universalCore.play()
                            if abs(self.playbackRate - 1.0) > 0.02 {
                                self.universalCore.rate = self.playbackRate
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Playback Controls
    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        userRequestedPause = false
        errorMessage = nil
        if activePipeline == .universal {
            universalCore.play()
            if abs(playbackRate - 1.0) > 0.02 {
                universalCore.rate = playbackRate
            }
        } else {
            if nativeCore.currentItem?.status == .readyToPlay {
                nativeCore.playImmediately(atRate: playbackRate)
            } else {
                nativeCore.play()
            }
        }
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        userRequestedPause = true
        bufferingDebounceTask?.cancel()
        autoPlayWatchdogTask?.cancel()
        stallNudgeTask?.cancel()
        isBuffering = false
        if activePipeline == .universal {
            universalCore.pause()
        } else {
            nativeCore.pause()
        }
        isPlaying = false
        saveProgressIfNeeded(force: true)
        updateNowPlayingInfo()
    }

    func stop() {
        userRequestedPause = true
        saveProgressIfNeeded(force: true)
        pendingSystemPip = false
        DashClearKeyProxy.shared.stop()
        LocalLiveTsProxy.shared.stop()
        stopPlaybackOnly()
        currentItem = nil
    }

    private func stopPlaybackOnly() {
        bufferingDebounceTask?.cancel()
        autoPlayWatchdogTask?.cancel()
        stallNudgeTask?.cancel()
        nativeCore.pause()
        nativeCore.replaceCurrentItem(with: nil)
        avStatusObserver = nil
        if universalCore.isPlaying || universalCore.state != .stopped {
            universalCore.stop()
        }
        isPlaying = false
        isBuffering = false
    }

    func seek(toMs targetMs: Int64) {
        let clamped = max(0, durationMs > 0 ? min(targetMs, durationMs) : targetMs)
        currentTimeMs = clamped
        if activePipeline == .universal {
            universalCore.time = VLCTime(int: Int32(clamped))
        } else {
            nativeCore.seek(to: CMTime(value: clamped, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        updateSubtitleCue(at: clamped)
        updateNowPlayingInfo()
    }

    func seekBy(seconds: Int) {
        seek(toMs: currentTimeMs + Int64(seconds) * 1000)
    }

    func jumpToLiveEdge() {
        guard currentItem?.isLive == true else { return }
        if activePipeline == .native, let range = nativeCore.currentItem?.seekableTimeRanges.last?.timeRangeValue {
            let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
            if end.isFinite && end > 0 {
                nativeCore.seek(to: CMTime(seconds: max(0, end - 1.5), preferredTimescale: 600))
            }
        } else if let item = currentItem, let url = currentResolvedURL {
            startUniversal(item: item, url: url, resumeMs: 0, userAgent: "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/3.0)")
        }
    }

    func setRate(_ rate: Float) {
        playbackRate = max(0.25, min(4.0, rate))
        if activePipeline == .universal {
            universalCore.rate = playbackRate
        } else if isPlaying {
            nativeCore.rate = playbackRate
        }
        updateNowPlayingInfo()
    }

    private func vlcAudioObj() -> VLCAudio? { universalCore.audio }

    func setVolumeBoost(_ percent: Int) {
        volumeBoostPercent = max(0, min(200, percent))
        if activePipeline == .universal {
            if let a = vlcAudioObj() {
                a.volume = Int32(volumeBoostPercent)
                a.isMuted = isMuted
            }
        } else {
            nativeCore.volume = Float(min(100, volumeBoostPercent)) / 100.0
            nativeCore.isMuted = isMuted
        }
    }

    func setEqualizer(bands: [Float], preamp: Float) {
        self.eqBands = bands.count == 10 ? bands : Array(repeating: 0, count: 10)
        self.preampDb = preamp
        applyEqualizer()
    }

    private func applyEqualizer() {
        let eq = VLCAudioEqualizer()
        eq.preAmplification = max(-20, min(20, preampDb))
        for band in eq.bands {
            let idx = Int(band.index)
            if idx >= 0 && idx < eqBands.count {
                band.amplification = max(-20, min(20, eqBands[idx]))
            }
        }
        universalCore.equalizer = eq
    }

    func setAudioDelay(_ ms: Int) {
        audioDelayMs = ms
        universalCore.currentAudioPlaybackDelay = ms * 1000
    }

    func setSubtitleDelay(_ ms: Int) {
        subtitleDelayMs = ms
        universalCore.currentVideoSubTitleDelay = ms * 1000
    }

    func setAspect(_ preset: AspectPreset) {
        aspectPreset = preset
        applyAspect()
    }

    private func applyAspect() {
        guard activePipeline == .universal else { return }
        if let old = lastAspectPtr { free(old); lastAspectPtr = nil }
        if let str = aspectPreset.ratioString {
            let dup = strdup(str)
            lastAspectPtr = dup
            universalCore.videoAspectRatio = dup
        } else {
            universalCore.videoAspectRatio = nil
        }
    }

    func setDeinterlace(_ mode: DeinterlaceMode) {
        deinterlaceMode = mode
        applyDeinterlace()
    }

    private func applyDeinterlace() {
        switch deinterlaceMode {
        case .auto: universalCore.setDeinterlace(.auto, withFilter: "blend")
        case .on: universalCore.setDeinterlace(.on, withFilter: "blend")
        case .off: universalCore.setDeinterlace(.off, withFilter: "")
        }
    }

    // MARK: - Tracks & External Subtitles
    func selectAudioTrack(_ id: Int32) {
        selectedAudioTrackId = id
        if activePipeline == .universal {
            universalCore.currentAudioTrackIndex = id
        } else if let group = nativeCore.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            let idx = Int(id)
            if idx >= 0 && idx < group.options.count { nativeCore.currentItem?.select(group.options[idx], in: group) }
        }
    }

    func selectSubtitleTrack(_ id: Int32) {
        selectedSubtitleTrackId = id
        if activePipeline == .universal {
            universalCore.currentVideoSubTitleIndex = id
        } else if let group = nativeCore.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            if id < 0 { nativeCore.currentItem?.select(nil, in: group) }
            else if Int(id) < group.options.count { nativeCore.currentItem?.select(group.options[Int(id)], in: group) }
        }
    }

    func selectVideoTrack(_ id: Int32) {
        selectedVideoTrackId = id
        if activePipeline == .universal { universalCore.currentVideoTrackIndex = id }
    }

    func selectQuality(_ option: StreamQualityOption) {
        selectedQualityId = option.id
        activeQualityLabel = option.badgeLabel
        if activePipeline == .native {
            if let avItem = nativeCore.currentItem {
                avItem.preferredPeakBitRate = option.bandwidth
                if #available(iOS 15.0, *) {
                    avItem.preferredMaximumResolution = (option.width > 0 && option.height > 0)
                        ? CGSize(width: option.width, height: option.height)
                        : .zero
                }
            }
            onToast?("Quality: \(option.label)")
            return
        }
        // Universal pipeline: if an HLS .m3u8 alternate URL exists, promote to native for adaptive quality selection!
        if let item = currentItem,
           let alt = item.alternateUriString,
           alt.lowercased().contains(".m3u8"),
           let altUrl = URL(string: alt) {
            let resumeAt = item.isLive ? 0 : currentTimeMs
            userRequestedPause = false
            activePipeline = .native
            universalCore.stop()
            startNative(item: item, url: altUrl, resumeMs: resumeAt, userAgent: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                self.selectedQualityId = option.id
                self.activeQualityLabel = option.badgeLabel
                if let avItem = self.nativeCore.currentItem {
                    avItem.preferredPeakBitRate = option.bandwidth
                    if #available(iOS 15.0, *) {
                        avItem.preferredMaximumResolution = (option.width > 0 && option.height > 0)
                            ? CGSize(width: option.width, height: option.height)
                            : .zero
                    }
                }
            }
            onToast?("Switching to \(option.label)…")
            return
        }
        onToast?("Quality locked by source stream (single bitrate).")
    }

    private func discoverQualityOptions(from url: URL, headers: [String: String], isRemote: Bool) {
        qualityFetchTask?.cancel()
        let isLocal = (url.host == "127.0.0.1" || url.host == "localhost")
        let lowerPath = url.path.lowercased()
        let mightBeHLS = lowerPath.hasSuffix(".m3u8") || url.absoluteString.lowercased().contains(".m3u8")
        guard mightBeHLS else {
            if isRemote {
                qualityOptions = StreamQualityOption.fallbackTiers
            }
            return
        }
        let session: URLSession = isLocal ? .shared : (lastStoreRef?.makeNetworkSession(requestTimeout: 10, resourceTimeout: 15) ?? .shared)
        qualityFetchTask = Task { [weak self] in
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            if !isLocal {
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            }
            guard let (data, resp) = try? await session.data(for: req),
                  !Task.isCancelled else { return }
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return }
            let parsed = Self.parseHLSQualities(from: text)
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                if parsed.count > 1 {
                    self.qualityOptions = [.autoHighest] + parsed
                } else if isRemote {
                    self.qualityOptions = StreamQualityOption.fallbackTiers
                }
            }
        }
    }

    nonisolated private static func parseHLSQualities(from manifest: String) -> [StreamQualityOption] {
        var found: [StreamQualityOption] = []
        var seenKey = Set<String>()
        for rawLine in manifest.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-STREAM-INF:") else { continue }
            let attrsStr = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
            var bw: Double = 0
            var width = 0
            var height = 0

            // Split attributes respecting double-quoted strings
            var parts: [String] = []
            var buf = ""
            var inQuotes = false
            for ch in attrsStr {
                if ch == "\"" { inQuotes.toggle(); buf.append(ch) }
                else if ch == "," && !inQuotes { parts.append(buf); buf = "" }
                else { buf.append(ch) }
            }
            if !buf.isEmpty { parts.append(buf) }

            for part in parts {
                let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard kv.count == 2 else { continue }
                let k = kv[0].uppercased()
                let v = kv[1]
                if k == "BANDWIDTH" || k == "AVERAGE-BANDWIDTH" {
                    if let n = Double(v), (k == "BANDWIDTH" || bw == 0) { bw = n }
                } else if k == "RESOLUTION" {
                    let wh = v.lowercased().split(separator: "x")
                    if wh.count == 2, let w = Int(wh[0]), let h = Int(wh[1]) {
                        width = w; height = h
                    }
                }
            }

            let dedupKey = height > 0 ? "h_\(height)" : "b_\(Int(bw / 200_000))"
            guard seenKey.insert(dedupKey).inserted else { continue }
            let label: String
            if height >= 2160 {
                label = bw > 0 ? String(format: "4K · %dp (%.1f Mbps)", height, bw / 1_000_000) : "4K · \(height)p"
            } else if height > 0 {
                let mbps = bw >= 1_000_000 ? String(format: " (%.1f Mbps)", bw / 1_000_000) : (bw > 0 ? String(format: " (%.0f Kbps)", bw / 1000) : "")
                label = "\(height)p\(mbps)"
            } else if bw > 0 {
                label = bw >= 1_000_000 ? String(format: "%.1f Mbps", bw / 1_000_000) : String(format: "%.0f Kbps", bw / 1000)
            } else {
                continue
            }
            found.append(StreamQualityOption(id: dedupKey, label: label, width: width, height: height, bandwidth: bw, isAuto: false))
        }
        // Sort highest resolution & bitrate FIRST
        return found.sorted { a, b in
            if a.height != b.height { return a.height > b.height }
            return a.bandwidth > b.bandwidth
        }
    }

    func loadExternalSubtitle(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if activePipeline == .universal {
            _ = universalCore.addPlaybackSlave(url, type: .subtitle, enforce: true)
        }
        if let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
            externalCues = SubtitleParser.parse(text)
            onToast?("Loaded \(externalCues.count) subtitle lines")
        }
    }

    private func refreshUniversalTracks() {
        var aList: [MediaTrackOption] = []
        let aIds = universalCore.audioTrackIndexes
        let aNames = universalCore.audioTrackNames
        for i in 0..<min(aIds.count, aNames.count) {
            if let num = aIds[i] as? NSNumber, let name = aNames[i] as? String {
                aList.append(MediaTrackOption(id: num.int32Value, name: name))
            }
        }
        audioTracks = aList
        selectedAudioTrackId = universalCore.currentAudioTrackIndex

        var sList: [MediaTrackOption] = []
        let sIds = universalCore.videoSubTitlesIndexes
        let sNames = universalCore.videoSubTitlesNames
        for i in 0..<min(sIds.count, sNames.count) {
            if let num = sIds[i] as? NSNumber, let name = sNames[i] as? String {
                sList.append(MediaTrackOption(id: num.int32Value, name: name))
            }
        }
        subtitleTracks = sList
        selectedSubtitleTrackId = universalCore.currentVideoSubTitleIndex

        var vList: [MediaTrackOption] = []
        let vIds = universalCore.videoTrackIndexes
        let vNames = universalCore.videoTrackNames
        for i in 0..<min(vIds.count, vNames.count) {
            if let num = vIds[i] as? NSNumber, let name = vNames[i] as? String {
                vList.append(MediaTrackOption(id: num.int32Value, name: name))
            }
        }
        videoTracks = vList
        selectedVideoTrackId = universalCore.currentVideoTrackIndex
    }

    private func refreshNativeTracks() {
        guard let asset = nativeCore.currentItem?.asset else { return }
        if let audible = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            audioTracks = audible.options.enumerated().map { MediaTrackOption(id: Int32($0.offset), name: $0.element.displayName) }
        }
        if let legible = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            subtitleTracks = legible.options.enumerated().map { MediaTrackOption(id: Int32($0.offset), name: $0.element.displayName) }
        }
    }

    // MARK: - Snapshot & Sleep Timer
    func takeSnapshot() {
        if activePipeline == .universal {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gp_snap_\(Int(Date().timeIntervalSince1970)).png")
            universalCore.saveVideoSnapshot(at: tmp.path, withWidth: 0, andHeight: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let img = UIImage(contentsOfFile: tmp.path) {
                    UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                    self?.onToast?("Snapshot saved to Photos")
                } else {
                    self?.onToast?("Snapshot unavailable for this stream")
                }
            }
        } else if let asset = nativeCore.currentItem?.asset {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            if let cg = try? gen.copyCGImage(at: nativeCore.currentTime(), actualTime: nil) {
                UIImageWriteToSavedPhotosAlbum(UIImage(cgImage: cg), nil, nil, nil)
                onToast?("Snapshot saved to Photos")
            } else {
                onToast?("Snapshot unavailable for this stream")
            }
        }
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepRemainingSec = minutes * 60
        guard minutes > 0 else { return }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.sleepRemainingSec <= 1 {
                    self.sleepTimer?.invalidate()
                    self.sleepTimer = nil
                    self.sleepRemainingSec = 0
                    self.pause()
                    self.onToast?("Sleep timer paused playback")
                } else {
                    self.sleepRemainingSec -= 1
                }
            }
        }
    }

    // MARK: - Queue
    func cycleLoop() {
        switch loopMode {
        case .off: loopMode = .one
        case .one: loopMode = .all
        case .all: loopMode = .off
        }
    }

    func playNext(store: AppStore) {
        guard !queue.isEmpty else { return }
        playQueueIndex((currentIndex + 1) % queue.count, store: store)
    }

    func playPrevious(store: AppStore) {
        if currentTimeMs > 4000 { seek(toMs: 0); return }
        guard !queue.isEmpty else { return }
        playQueueIndex((currentIndex - 1 + queue.count) % queue.count, store: store)
    }

    func playQueueIndex(_ idx: Int, store: AppStore) {
        guard queue.indices.contains(idx) else { return }
        currentIndex = idx
        loadItem(item: queue[idx], queue: queue, store: store)
    }

    func setEndReachedHandler(_ handler: @escaping () -> Void) {
        endReachedCallback = handler
    }

    // MARK: - Observers (FIXED stuck buffering spinner!)
    private func observeNativeCore() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        avTimeObserver = nativeCore.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cm in
            guard let self, self.activePipeline == .native else { return }
            let sec = cm.seconds
            if sec.isFinite && sec >= 0 {
                let ms = Int64(sec * 1000)
                if ms != self.lastTickTimeMs {
                    self.lastTickTimeMs = ms
                    self.lastTickWallTime = Date().timeIntervalSince1970
                    self.autoPlayWatchdogTask?.cancel()
                    self.stallNudgeTask?.cancel()
                    if self.isBuffering && self.nativeCore.timeControlStatus == .playing {
                        self.isBuffering = false
                        self.statusNote = nil
                    }
                    if !self.isPlaying && !self.userRequestedPause {
                        self.isPlaying = true
                    }
                }
                self.currentTimeMs = ms
                self.checkABRepeat(ms: ms)
                self.updateSubtitleCue(at: ms)
                self.saveProgressIfNeeded(force: false)
            }
            if let dur = self.nativeCore.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
                self.durationMs = Int64(dur * 1000)
            }
        }

        avTimeControlObserver = nativeCore.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.activePipeline == .native else { return }
                switch player.timeControlStatus {
                case .playing:
                    self.bufferingDebounceTask?.cancel()
                    self.stallNudgeTask?.cancel()
                    self.isBuffering = false
                    self.isPlaying = true
                    self.errorMessage = nil
                    self.statusNote = nil
                case .waitingToPlayAtSpecifiedRate:
                    self.scheduleBufferingIndicator()
                    self.scheduleStallNudge()
                case .paused:
                    self.bufferingDebounceTask?.cancel()
                    self.isBuffering = false
                    if !self.userRequestedPause,
                       let item = player.currentItem,
                       item.status == .readyToPlay,
                       self.lastTickTimeMs <= 0 {
                        player.playImmediately(atRate: self.playbackRate)
                        self.isPlaying = true
                    } else {
                        self.isPlaying = false
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    private func scheduleStallNudge() {
        stallNudgeTask?.cancel()
        stallNudgeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      !self.userRequestedPause,
                      self.activePipeline == .native,
                      self.nativeCore.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                      let item = self.nativeCore.currentItem,
                      item.isPlaybackLikelyToKeepUp else { return }
                self.nativeCore.playImmediately(atRate: self.playbackRate)
                self.isPlaying = true
            }
        }
    }

    /// Shows the buffering spinner ONLY if playback is genuinely stalled for >0.7s.
    private func scheduleBufferingIndicator() {
        bufferingDebounceTask?.cancel()
        bufferingDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            let elapsed = Date().timeIntervalSince1970 - self.lastTickWallTime
            if elapsed > 0.7 || self.lastTickTimeMs < 0 {
                self.isBuffering = true
            }
        }
    }

    @objc private func handleNativeEnded() {
        if sleepAtEndOfMedia {
            sleepAtEndOfMedia = false
            pause()
            onToast?("Sleep timer paused at end of video")
            return
        }
        if loopMode == .one {
            seek(toMs: 0)
            play()
        } else {
            endReachedCallback?()
        }
    }

    private func checkABRepeat(ms: Int64) {
        if let a = abStartMs, let b = abEndMs, b > a, ms >= b { seek(toMs: a) }
    }

    private func updateSubtitleCue(at ms: Int64) {
        guard !externalCues.isEmpty else { return }
        let shifted = ms - Int64(subtitleDelayMs)
        let match = externalCues.first { shifted >= $0.startMs && shifted <= $0.endMs }?.text ?? ""
        if match != activeSubtitleText { activeSubtitleText = match }
    }

    private func saveProgressIfNeeded(force: Bool) {
        guard let item = currentItem, !item.isLive, durationMs > 5000 else { return }
        let now = Date().timeIntervalSince1970
        if force || now - lastProgressSaveAt > 3.0 {
            lastProgressSaveAt = now
            onSavePosition?(item.id, currentTimeMs, durationMs)
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let ev = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(toMs: Int64(ev.positionTime * 1000)) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: lastKnownTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(currentTimeMs) / 1000.0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0
        ]
        if let artist = currentItem?.artist, !artist.isEmpty { info[MPMediaItemPropertyArtist] = artist }
        if durationMs > 0 { info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000.0 }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

extension MediaPlayerEngine: VLCMediaPlayerDelegate {
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.activePipeline == .universal else { return }
            switch self.universalCore.state {
            case .opening:
                self.scheduleBufferingIndicator()
            case .buffering:
                // VLC emits repeated .buffering cache ticks even while actively playing;
                // only show the spinner if frames have actually stopped advancing.
                let stalledFor = Date().timeIntervalSince1970 - self.lastTickWallTime
                if !self.universalCore.isPlaying || stalledFor > 1.2 {
                    self.scheduleBufferingIndicator()
                }
            case .playing:
                self.bufferingDebounceTask?.cancel()
                self.isBuffering = false
                self.isPlaying = true
                self.errorMessage = nil
                self.statusNote = nil
                self.videoSize = self.universalCore.videoSize
                if let len = self.universalCore.media?.length.intValue, len > 0 {
                    self.durationMs = Int64(len)
                }
                self.refreshUniversalTracks()
                self.updateNowPlayingInfo()
            case .paused:
                self.bufferingDebounceTask?.cancel()
                self.isBuffering = false
                if !self.userRequestedPause && self.lastTickTimeMs <= 0 && self.errorMessage == nil {
                    self.universalCore.play()
                    self.isPlaying = true
                } else {
                    self.isPlaying = false
                }
                self.updateNowPlayingInfo()
            case .ended:
                self.bufferingDebounceTask?.cancel()
                self.isBuffering = false
                self.isPlaying = false
                if self.sleepAtEndOfMedia {
                    self.sleepAtEndOfMedia = false
                    self.onToast?("Sleep timer paused at end of video")
                } else if self.loopMode == .one {
                    self.universalCore.stop()
                    self.universalCore.play()
                } else {
                    self.endReachedCallback?()
                }
            case .error:
                self.bufferingDebounceTask?.cancel()
                self.autoPlayWatchdogTask?.cancel()
                self.isBuffering = false
                self.isPlaying = false
                if let cur = self.currentItem {
                    self.startNextAttempt(item: cur, resumeMs: self.currentAttemptResumeMs)
                }
            case .stopped:
                self.bufferingDebounceTask?.cancel()
                self.autoPlayWatchdogTask?.cancel()
                self.isBuffering = false
                self.isPlaying = false
            default:
                break
            }
        }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.activePipeline == .universal else { return }
            let ms = Int64(self.universalCore.time.intValue)
            if ms >= 0 {
                if ms != self.lastTickTimeMs {
                    self.lastTickTimeMs = ms
                    self.lastTickWallTime = Date().timeIntervalSince1970
                    self.bufferingDebounceTask?.cancel()
                    self.autoPlayWatchdogTask?.cancel()
                    if self.isBuffering { self.isBuffering = false }
                    if !self.isPlaying && !self.userRequestedPause { self.isPlaying = true }
                    if self.statusNote != nil { self.statusNote = nil }
                    if self.errorMessage != nil { self.errorMessage = nil }
                }
                self.currentTimeMs = ms
                self.checkABRepeat(ms: ms)
                self.updateSubtitleCue(at: ms)
                self.saveProgressIfNeeded(force: false)
            }
            if let len = self.universalCore.media?.length.intValue, len > 0, self.durationMs != Int64(len) {
                self.durationMs = Int64(len)
            }
            if self.videoSize == .zero && self.universalCore.videoSize != .zero {
                self.videoSize = self.universalCore.videoSize
            }
            if self.audioTracks.isEmpty && self.universalCore.numberOfAudioTracks > 0 {
                self.refreshUniversalTracks()
            }
        }
    }
}

extension MediaPlayerEngine: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPipActive = true
            self.pendingSystemPip = false
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isPipActive = false }
    }
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.isPipActive = false
            self.pendingSystemPip = false
            self.onToast?("PiP failed to start for this stream.")
        }
    }
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.onRestoreFromPip?()
            completionHandler(true)
        }
    }
}
