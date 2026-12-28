import Foundation
import AVFoundation
import AVKit
import MediaPlayer
import Photos
import UIKit
import VLCKit

enum ActiveBackend: String {
    case vlc = "VLC / FFmpeg"
    case avplayer = "AVPlayer"
}

struct MediaTrackOption: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// Dual-engine media controller:
/// - Embedded **VLCKit 3.6.6 / libVLC + FFmpeg** for IPTV, MPEG-TS, MKV, AVI, FLV, WMV, WebM, Opus, FLAC, DTS, AC3, RTSP, RTMP, MMS, UDP, SMB, FTP, SFTP, custom headers, 10-band EQ & 200% boost.
/// - Native **AVPlayer + AVPictureInPictureController** for Photo Library, Music Library, MP4/MOV/M4V, and FairPlay HLS with hardware Picture-in-Picture.
@MainActor
final class MediaPlayerEngine: NSObject, ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var currentTimeMs: Int64 = 0
    @Published var durationMs: Int64 = 0
    @Published var playbackRate: Float = 1.0
    @Published var loopMode: LoopMode = .off
    @Published var activeBackend: ActiveBackend = .vlc
    @Published var volumeBoostPercent: Int = 100 // 0..200% (VLC supports up to 200%)
    @Published var isMuted: Bool = false
    @Published var errorMessage: String? = nil
    @Published var statusNote: String? = nil
    @Published var drmDiagnostic: DrmInfo? = nil

    // Tracks
    @Published var audioTracks: [MediaTrackOption] = []
    @Published var subtitleTracks: [MediaTrackOption] = []
    @Published var videoTracks: [MediaTrackOption] = []
    @Published var selectedAudioTrackId: Int32 = -1
    @Published var selectedSubtitleTrackId: Int32 = -1
    @Published var selectedVideoTrackId: Int32 = -1

    // External SRT/VTT overlay cues
    @Published var externalCues: [SubtitleCue] = []
    @Published var activeSubtitleText: String = ""

    // Sync & Aspect & A-B Repeat
    @Published var audioDelayMs: Int = 0
    @Published var subtitleDelayMs: Int = 0
    @Published var aspectPreset: AspectPreset = .auto
    @Published var abStartMs: Int64? = nil
    @Published var abEndMs: Int64? = nil
    @Published var sleepRemainingSec: Int = 0

    // PiP (available in AVPlayer mode)
    @Published var isPipActive: Bool = false
    @Published var canStartPip: Bool = false

    // Video metadata
    @Published var videoSize: CGSize = .zero
    @Published var currentItem: MediaItemModel? = nil
    @Published var queue: [MediaItemModel] = []
    @Published var currentIndex: Int = 0

    // Underlying engines
    let vlcPlayer: VLCMediaPlayer
    let avPlayer = AVPlayer()
    private var pipController: AVPictureInPictureController?
    private weak var vlcDrawableView: UIView?
    private var avTimeObserver: Any?
    private var avStatusObserver: NSKeyValueObservation?
    private var sleepTimer: Timer?
    private var eqBands: [Float] = Array(repeating: 0, count: 10)
    private var preampDb: Float = 0
    private var hwDecoding: Bool = true
    private var deinterlaceMode: DeinterlaceMode = .auto
    private var networkCachingMs: Int = 1500
    private var proxyUrl: String? = nil
    private var autoFallbackAttempted = false
    private var endReachedCallback: (() -> Void)?
    private var lastAspectPtr: UnsafeMutablePointer<CChar>? = nil
    private var lastCropPtr: UnsafeMutablePointer<CChar>? = nil
    private var lastKnownTitle = ""
    private var lastProgressSaveAt: TimeInterval = 0

    var onSavePosition: ((String, Int64, Int64) -> Void)?
    var onToast: ((String) -> Void)?

    private static let vlcForceExtensions: Set<String> = [
        "mkv", "avi", "flv", "wmv", "webm", "ts", "mts", "m2ts", "mpg", "mpeg",
        "ogv", "vob", "asf", "rm", "rmvb", "divx", "f4v", "mxf", "3gp", "3g2",
        "flac", "opus", "ogg", "wma", "ape", "ac3", "eac3", "dts", "mka", "amr", "wv", "tak", "mpc"
    ]
    private static let vlcForceSchemes: Set<String> = ["rtsp", "rtmp", "rtmps", "mms", "mmsh", "udp", "rtp", "smb", "ftp", "sftp"]

    override init() {
        self.vlcPlayer = VLCMediaPlayer()
        super.init()
        configureAudioSession()
        vlcPlayer.delegate = self
        setupRemoteCommands()
        observeAVPlayer()
    }

    deinit {
        if let p = lastAspectPtr { free(p) }
        if let c = lastCropPtr { free(c) }
        if let obs = avTimeObserver { avPlayer.removeTimeObserver(obs) }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            // Audio session activation may fail transiently on interrupt
        }
    }

    // MARK: - View Binding
    func attachVLCDrawable(_ view: UIView) {
        vlcDrawableView = view
        vlcPlayer.drawable = view
    }

    func attachAVPlayerLayer(_ layer: AVPlayerLayer) {
        layer.player = avPlayer
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let controller = AVPictureInPictureController(playerLayer: layer)
            controller?.delegate = self
            pipController = controller
            canStartPip = true
        } else {
            canStartPip = false
        }
    }

    func startPip() {
        guard activeBackend == .avplayer else {
            onToast?("PiP requires AVPlayer engine (switch Engine → AVPlayer for MP4/HLS).")
            return
        }
        guard let pip = pipController, pip.isPictureInPicturePossible else {
            onToast?("PiP is not ready yet for this stream.")
            return
        }
        pip.startPictureInPicture()
    }

    func setPipAutoEnter(_ enabled: Bool) {
        if #available(iOS 14.2, *) {
            pipController?.canStartPictureInPictureAutomaticallyFromInline = enabled
        }
    }

    // MARK: - Settings Sync
    func applySettings(store: AppStore) {
        hwDecoding = store.hwDecoding
        deinterlaceMode = store.deinterlaceMode
        networkCachingMs = store.networkCachingMs
        proxyUrl = store.vlcProxyArgument
        eqBands = store.vlcEqBands
        preampDb = store.vlcPreampDb
        loopMode = store.defaultLoopMode
        setPipAutoEnter(store.autoPipEnabled)
        applyEqualizer()
        applyDeinterlace()
    }

    // MARK: - Engine Selection
    func chooseBackend(for item: MediaItemModel, mode: PlaybackEngineMode, url: URL) -> ActiveBackend {
        switch mode {
        case .vlc: return .vlc
        case .avplayer: return .avplayer
        case .auto:
            // FairPlay strictly requires Apple AVPlayer
            if item.drmInfo?.scheme == .fairplay { return .avplayer }
            // Device Photo Library & Music Library play natively with full hardware PiP
            if item.sourceType == .photos || item.sourceType == .musicLibrary { return .avplayer }
            // Non-HTTP protocols or custom HTTP headers always use VLC/FFmpeg
            let scheme = (url.scheme ?? "").lowercased()
            if Self.vlcForceSchemes.contains(scheme) { return .vlc }
            if !item.httpHeaders.isEmpty { return .vlc }
            // Live IPTV streams route to VLC/FFmpeg for bulletproof MPEG-TS/HLS handling
            if item.sourceType == .iptv { return .vlc }
            // Exotic video/audio containers & codecs route to VLC/FFmpeg
            let ext = url.pathExtension.lowercased()
            if Self.vlcForceExtensions.contains(ext) { return .vlc }
            if item.sourceType == .stream && ext != "mp4" && ext != "m4v" && ext != "mov" {
                return .vlc
            }
            // Local MP4/MOV/M4V/MP3/M4A use AVPlayer for crisp hardware PiP
            return .avplayer
        }
    }

    // MARK: - Load & Play
    func load(
        item: MediaItemModel,
        queue: [MediaItemModel]? = nil,
        resolvedURL: URL,
        preferredMode: PlaybackEngineMode,
        resumeMs: Int64 = 0,
        forceBackend: ActiveBackend? = nil
    ) {
        stopPlaybackOnly()
        errorMessage = nil
        statusNote = nil
        autoFallbackAttempted = false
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
        videoSize = .zero
        lastKnownTitle = item.title
        durationMs = item.durationMs
        currentTimeMs = 0

        if let drm = item.drmInfo, !drm.isSupportedNativelyOnIOS {
            statusNote = drm.iosNote
        }

        let backend = forceBackend ?? chooseBackend(for: item, mode: preferredMode, url: resolvedURL)
        activeBackend = backend

        if backend == .vlc {
            startVLC(item: item, url: resolvedURL, resumeMs: resumeMs)
        } else {
            startAVPlayer(item: item, url: resolvedURL, resumeMs: resumeMs)
        }
        updateNowPlayingInfo()
    }

    private func startVLC(item: MediaItemModel, url: URL, resumeMs: Int64) {
        let media = url.isFileURL ? VLCMedia(path: url.path) : VLCMedia(url: url)

        // Core caching & reconnection options for rock-solid IPTV & local playback
        let cache = item.isLive ? max(800, networkCachingMs) : max(600, min(networkCachingMs, 4000))
        media.addOption(":network-caching=\(cache)")
        media.addOption(":live-caching=\(cache)")
        media.addOption(":file-caching=600")
        media.addOption(":clock-jitter=0")
        media.addOption(":clock-synchro=0")
        media.addOption(":http-reconnect=1")
        media.addOption(":subsdec-encoding=UTF-8")
        media.addOption(hwDecoding ? ":avcodec-hw=any" : ":avcodec-hw=none")

        // User-Agent & HTTP headers (critical for IPTV servers!)
        let ua = item.httpHeaders["User-Agent"] ?? "IPTVSmartersPro/1.0 (iOS; GlobalPlayer/2.0)"
        media.addOption(":http-user-agent=\(ua)")
        if let ref = item.httpHeaders["Referer"] {
            media.addOption(":http-referrer=\(ref)")
        }
        if let cookie = item.httpHeaders["Cookie"], let host = url.host {
            _ = media.storeCookie(cookie, forHost: host, path: "/")
        }
        if let proxy = proxyUrl {
            media.addOption(":http-proxy=\(proxy)")
        }

        vlcPlayer.drawable = vlcDrawableView
        vlcPlayer.media = media
        vlcPlayer.rate = playbackRate
        applyEqualizer()
        applyDeinterlace()
        applyAspect()
        if let vlcAudio = vlcAudioObj() {
            vlcAudio.isMuted = isMuted
            vlcAudio.volume = Int32(max(0, min(200, volumeBoostPercent)))
        }

        isBuffering = true
        vlcPlayer.play()

        if resumeMs > 2000 && !item.isLive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, self.activeBackend == .vlc else { return }
                self.seek(toMs: resumeMs)
            }
        }
    }

    private func startAVPlayer(item: MediaItemModel, url: URL, resumeMs: Int64) {
        let avItem: AVPlayerItem
        if !item.httpHeaders.isEmpty && !url.isFileURL {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": item.httpHeaders])
            avItem = AVPlayerItem(asset: asset)
        } else {
            avItem = AVPlayerItem(url: url)
        }
        avItem.preferredForwardBufferDuration = 5

        avStatusObserver = avItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeBackend == .avplayer else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isBuffering = false
                    let dur = observed.duration.seconds
                    if dur.isFinite && dur > 0 { self.durationMs = Int64(dur * 1000) }
                    if let track = observed.asset.tracks(withMediaType: .video).first {
                        let natural = track.naturalSize.applying(track.preferredTransform)
                        self.videoSize = CGSize(width: abs(natural.width), height: abs(natural.height))
                    }
                    self.refreshAVTracks()
                    if resumeMs > 2000 && !item.isLive { self.seek(toMs: resumeMs) }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isBuffering = false
                    self.isPlaying = false
                    // Auto-fallback to VLC if AVPlayer cannot decode the format!
                    if !self.autoFallbackAttempted, item.drmInfo?.scheme != .fairplay {
                        self.autoFallbackAttempted = true
                        self.statusNote = "Switching to built-in VLC/FFmpeg engine…"
                        self.activeBackend = .vlc
                        self.avPlayer.pause()
                        self.avPlayer.replaceCurrentItem(with: nil)
                        self.startVLC(item: item, url: url, resumeMs: resumeMs)
                    } else {
                        self.errorMessage = observed.error?.localizedDescription ?? "Unable to play this stream."
                    }
                default:
                    break
                }
            }
        }

        NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAVEnded), name: .AVPlayerItemDidPlayToEndTime, object: avItem)

        avPlayer.replaceCurrentItem(with: avItem)
        avPlayer.isMuted = isMuted
        avPlayer.volume = Float(min(100, volumeBoostPercent)) / 100.0
        avPlayer.play()
        avPlayer.rate = playbackRate
        isPlaying = true
        isBuffering = true
    }

    // MARK: - Controls
    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        errorMessage = nil
        if activeBackend == .vlc {
            vlcPlayer.play()
            vlcPlayer.rate = playbackRate
        } else {
            avPlayer.play()
            avPlayer.rate = playbackRate
        }
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        if activeBackend == .vlc {
            vlcPlayer.pause()
        } else {
            avPlayer.pause()
        }
        isPlaying = false
        saveProgressIfNeeded(force: true)
        updateNowPlayingInfo()
    }

    func stop() {
        saveProgressIfNeeded(force: true)
        stopPlaybackOnly()
        currentItem = nil
    }

    private func stopPlaybackOnly() {
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        avStatusObserver = nil
        if vlcPlayer.isPlaying || vlcPlayer.state != .stopped {
            vlcPlayer.stop()
        }
        isPlaying = false
        isBuffering = false
    }

    func seek(toMs targetMs: Int64) {
        let clamped = max(0, durationMs > 0 ? min(targetMs, durationMs) : targetMs)
        currentTimeMs = clamped
        if activeBackend == .vlc {
            vlcPlayer.time = VLCTime(int: Int32(clamped))
        } else {
            let cm = CMTime(value: clamped, timescale: 1000)
            avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        updateSubtitleCue(at: clamped)
        updateNowPlayingInfo()
    }

    func seekBy(seconds: Int) {
        seek(toMs: currentTimeMs + Int64(seconds) * 1000)
    }

    func setRate(_ rate: Float) {
        playbackRate = max(0.25, min(4.0, rate))
        if activeBackend == .vlc {
            vlcPlayer.rate = playbackRate
        } else if isPlaying {
            avPlayer.rate = playbackRate
        }
        updateNowPlayingInfo()
    }

    private func vlcAudioObj() -> VLCAudio? {
        vlcPlayer.audio
    }

    func setVolumeBoost(_ percent: Int) {
        volumeBoostPercent = max(0, min(200, percent))
        if activeBackend == .vlc {
            if let vlcAudio = vlcAudioObj() {
                vlcAudio.volume = Int32(volumeBoostPercent)
                vlcAudio.isMuted = isMuted
            }
        } else {
            avPlayer.volume = Float(min(100, volumeBoostPercent)) / 100.0
            avPlayer.isMuted = isMuted
        }
    }

    func toggleMute() {
        isMuted.toggle()
        setVolumeBoost(volumeBoostPercent)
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
        vlcPlayer.equalizer = eq
    }

    func setAudioDelay(_ ms: Int) {
        audioDelayMs = ms
        vlcPlayer.currentAudioPlaybackDelay = ms * 1000 // microseconds
    }

    func setSubtitleDelay(_ ms: Int) {
        subtitleDelayMs = ms
        vlcPlayer.currentVideoSubTitleDelay = ms * 1000
    }

    func setAspect(_ preset: AspectPreset) {
        aspectPreset = preset
        applyAspect()
    }

    private func applyAspect() {
        guard activeBackend == .vlc else { return }
        if let old = lastAspectPtr { free(old); lastAspectPtr = nil }
        if let str = presetVlcAspect() {
            let dup = strdup(str)
            lastAspectPtr = dup
            vlcPlayer.videoAspectRatio = dup
        } else {
            vlcPlayer.videoAspectRatio = nil
        }
    }

    private func presetVlcAspect() -> String? { aspectPreset.vlcString }

    func setDeinterlace(_ mode: DeinterlaceMode) {
        deinterlaceMode = mode
        applyDeinterlace()
    }

    private func applyDeinterlace() {
        switch deinterlaceMode {
        case .auto: vlcPlayer.setDeinterlace(.auto, withFilter: "blend")
        case .on: vlcPlayer.setDeinterlace(.on, withFilter: "blend")
        case .off: vlcPlayer.setDeinterlace(.off, withFilter: "")
        }
    }

    func switchBackend(to backend: ActiveBackend, store: AppStore) {
        guard let item = currentItem else { return }
        let resume = currentTimeMs
        Task {
            guard let url = await store.resolvePlayableURL(for: item) else { return }
            self.load(item: item, queue: self.queue, resolvedURL: url, preferredMode: store.engineMode, resumeMs: resume, forceBackend: backend)
            self.onToast?("Switched to \(backend.rawValue)")
        }
    }

    // MARK: - Tracks & External Subtitles
    func selectAudioTrack(_ id: Int32) {
        selectedAudioTrackId = id
        if activeBackend == .vlc {
            vlcPlayer.currentAudioTrackIndex = id
        } else if let group = avPlayer.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            let idx = Int(id)
            if idx >= 0 && idx < group.options.count {
                avPlayer.currentItem?.select(group.options[idx], in: group)
            }
        }
    }

    func selectSubtitleTrack(_ id: Int32) {
        selectedSubtitleTrackId = id
        if activeBackend == .vlc {
            vlcPlayer.currentVideoSubTitleIndex = id
        } else if let group = avPlayer.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            if id < 0 {
                avPlayer.currentItem?.select(nil, in: group)
            } else {
                let idx = Int(id)
                if idx >= 0 && idx < group.options.count {
                    avPlayer.currentItem?.select(group.options[idx], in: group)
                }
            }
        }
    }

    func selectVideoTrack(_ id: Int32) {
        selectedVideoTrackId = id
        if activeBackend == .vlc {
            vlcPlayer.currentVideoTrackIndex = id
        }
    }

    func loadExternalSubtitle(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if activeBackend == .vlc {
            _ = vlcPlayer.addPlaybackSlave(url, type: .subtitle, enforce: true)
            onToast?("Subtitle loaded in VLC engine")
        }
        if let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
            externalCues = SubtitleParser.parse(text)
            onToast?("Loaded \(externalCues.count) subtitle lines")
        }
    }

    private func refreshVLCTracks() {
        var aList: [MediaTrackOption] = []
        let aIds = vlcPlayer.audioTrackIndexes
        let aNames = vlcPlayer.audioTrackNames
        for i in 0..<min(aIds.count, aNames.count) {
            if let num = aIds[i] as? NSNumber, let name = aNames[i] as? String {
                aList.append(MediaTrackOption(id: num.int32Value, name: name))
            }
        }
        audioTracks = aList
        selectedAudioTrackId = vlcPlayer.currentAudioTrackIndex

        var sList: [MediaTrackOption] = []
        let sIds = vlcPlayer.videoSubTitlesIndexes
        let sNames = vlcPlayer.videoSubTitlesNames
        for i in 0..<min(sIds.count, sNames.count) {
            if let num = sIds[i] as? NSNumber, let name = sNames[i] as? String {
                sList.append(MediaTrackOption(id: num.int32Value, name: name))
            }
        }
        subtitleTracks = sList
        selectedSubtitleTrackId = vlcPlayer.currentVideoSubTitleIndex

        var vList: [MediaTrackOption] = []
        let vIds = vlcPlayer.videoTrackIndexes
        let vNames = vlcPlayer.videoTrackNames
        for i in 0..<min(vIds.count, vNames.count) {
            if let num = vIds[i] as? NSNumber, let name = vNames[i] as? String {
                vList.append(MediaTrackOption(id: num.int32Value, name: name))
            }
        }
        videoTracks = vList
        selectedVideoTrackId = vlcPlayer.currentVideoTrackIndex
    }

    private func refreshAVTracks() {
        guard let asset = avPlayer.currentItem?.asset else { return }
        if let audible = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            audioTracks = audible.options.enumerated().map { MediaTrackOption(id: Int32($0.offset), name: $0.element.displayName) }
        }
        if let legible = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            subtitleTracks = legible.options.enumerated().map { MediaTrackOption(id: Int32($0.offset), name: $0.element.displayName) }
        }
    }

    // MARK: - Snapshot
    func takeSnapshot() {
        if activeBackend == .vlc {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gp_snap_\(Int(Date().timeIntervalSince1970)).png")
            vlcPlayer.saveVideoSnapshot(at: tmp.path, withWidth: 0, andHeight: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let img = UIImage(contentsOfFile: tmp.path) {
                    UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                    self?.onToast?("Snapshot saved to Photos")
                } else {
                    self?.onToast?("Snapshot not available for this stream")
                }
            }
        } else if let asset = avPlayer.currentItem?.asset {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            let t = avPlayer.currentTime()
            if let cg = try? gen.copyCGImage(at: t, actualTime: nil) {
                UIImageWriteToSavedPhotosAlbum(UIImage(cgImage: cg), nil, nil, nil)
                onToast?("Snapshot saved to Photos")
            } else {
                onToast?("Snapshot not available for this stream")
            }
        }
    }

    // MARK: - Sleep Timer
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

    // MARK: - Queue Navigation
    func cycleLoop() {
        switch loopMode {
        case .off: loopMode = .one
        case .one: loopMode = .all
        case .all: loopMode = .off
        }
    }

    func playNext(store: AppStore) {
        guard !queue.isEmpty else { return }
        let next = (currentIndex + 1) % queue.count
        playQueueIndex(next, store: store)
    }

    func playPrevious(store: AppStore) {
        if currentTimeMs > 4000 {
            seek(toMs: 0)
            return
        }
        guard !queue.isEmpty else { return }
        let prev = (currentIndex - 1 + queue.count) % queue.count
        playQueueIndex(prev, store: store)
    }

    func playQueueIndex(_ idx: Int, store: AppStore) {
        guard queue.indices.contains(idx) else { return }
        currentIndex = idx
        let item = queue[idx]
        Task {
            guard let url = await store.resolvePlayableURL(for: item) else {
                self.errorMessage = "Could not locate media file."
                return
            }
            self.load(item: item, queue: self.queue, resolvedURL: url, preferredMode: store.engineMode)
        }
    }

    func setEndReachedHandler(_ handler: @escaping () -> Void) {
        endReachedCallback = handler
    }

    // MARK: - Observers & Helpers
    private func observeAVPlayer() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        avTimeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cm in
            guard let self, self.activeBackend == .avplayer else { return }
            let sec = cm.seconds
            if sec.isFinite && sec >= 0 {
                let ms = Int64(sec * 1000)
                self.currentTimeMs = ms
                self.checkABRepeat(ms: ms)
                self.updateSubtitleCue(at: ms)
                self.saveProgressIfNeeded(force: false)
            }
            self.isPlaying = self.avPlayer.rate > 0
        }
    }

    @objc private func handleAVEnded() {
        if loopMode == .one {
            seek(toMs: 0)
            play()
        } else {
            endReachedCallback?()
        }
    }

    private func checkABRepeat(ms: Int64) {
        if let a = abStartMs, let b = abEndMs, b > a, ms >= b {
            seek(toMs: a)
        }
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
        if let artist = currentItem?.artist, !artist.isEmpty {
            info[MPMediaItemPropertyArtist] = artist
        }
        if durationMs > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000.0
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

extension MediaPlayerEngine: VLCMediaPlayerDelegate {
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.activeBackend == .vlc else { return }
            switch self.vlcPlayer.state {
            case .opening, .buffering:
                self.isBuffering = true
            case .playing:
                self.isBuffering = false
                self.isPlaying = true
                self.errorMessage = nil
                self.videoSize = self.vlcPlayer.videoSize
                if let len = self.vlcPlayer.media?.length.intValue, len > 0 {
                    self.durationMs = Int64(len)
                }
                self.refreshVLCTracks()
                self.updateNowPlayingInfo()
            case .paused:
                self.isBuffering = false
                self.isPlaying = false
                self.updateNowPlayingInfo()
            case .ended:
                self.isBuffering = false
                self.isPlaying = false
                if self.loopMode == .one {
                    self.vlcPlayer.stop()
                    self.vlcPlayer.play()
                } else {
                    self.endReachedCallback?()
                }
            case .error:
                self.isBuffering = false
                self.isPlaying = false
                // Automatic Xtream .ts <-> .m3u8 fallback!
                if !self.autoFallbackAttempted,
                   let alt = self.currentItem?.alternateUriString,
                   let altUrl = URL(string: alt),
                   let item = self.currentItem {
                    self.autoFallbackAttempted = true
                    self.statusNote = "Retrying stream with alternate container (.\(altUrl.pathExtension.lowercased()))…"
                    self.startVLC(item: item, url: altUrl, resumeMs: 0)
                } else {
                    let hint = self.drmDiagnostic?.isSupportedNativelyOnIOS == false
                        ? "\n\(self.drmDiagnostic!.iosNote)"
                        : "\nCheck your network, proxy, or stream headers."
                    self.errorMessage = "Playback failed in VLC engine.\(hint)"
                }
            case .stopped:
                self.isBuffering = false
                self.isPlaying = false
            default:
                break
            }
        }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.activeBackend == .vlc else { return }
            let ms = Int64(self.vlcPlayer.time.intValue)
            if ms >= 0 {
                self.currentTimeMs = ms
                self.checkABRepeat(ms: ms)
                self.updateSubtitleCue(at: ms)
                self.saveProgressIfNeeded(force: false)
            }
            if let len = self.vlcPlayer.media?.length.intValue, len > 0, self.durationMs != Int64(len) {
                self.durationMs = Int64(len)
            }
            if self.videoSize == .zero && self.vlcPlayer.videoSize != .zero {
                self.videoSize = self.vlcPlayer.videoSize
            }
        }
    }
}

extension MediaPlayerEngine: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isPipActive = true }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isPipActive = false }
    }
}
