import Foundation
import AVFoundation
import AVKit
import MediaPlayer
import UIKit
import Combine

struct TrackChoice: Identifiable, Hashable {
    let id: String
    let label: String
    let language: String
    let isSelected: Bool
    let option: AVMediaSelectionOption
}

final class PlayerEngine: NSObject, ObservableObject {
    let player = AVPlayer()

    @Published var currentItem: MediaItemModel? = nil
    @Published var queue: [MediaItemModel] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var positionSec: Double = 0
    @Published var durationSec: Double = 0
    @Published var bufferedSec: Double = 0
    @Published var playbackSpeed: Float = 1.0
    @Published var loopMode: LoopMode = .off
    @Published var isMuted: Bool = false
    @Published var volumeLevel: Float = 1.0
    @Published var videoSize: CGSize = .zero
    @Published var errorMessage: String? = nil
    @Published var abRepeatA: Double? = nil
    @Published var abRepeatB: Double? = nil
    @Published var sleepRemainingSec: Int? = nil
    @Published var subtitleCues: [SubtitleCue] = []
    @Published var activeSubtitleText: String = ""
    @Published var subtitleDelaySec: Double = 0
    @Published var audioTracks: [TrackChoice] = []
    @Published var subtitleTracks: [TrackChoice] = []
    @Published var pipController: AVPictureInPictureController? = nil
    @Published var isInPipMode: Bool = false
    @Published var hlsQualityCapBps: Double = 0 // 0 = highest available

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var sleepTimer: Timer?
    private var savedVolumeBeforeMute: Float = 1.0
    private weak var store: AppStore?

    override init() {
        super.init()
        configureAudioSession()
        setupRemoteCommands()
        observePlayer()
    }

    func attach(store: AppStore) {
        self.store = store
        self.loopMode = store.settings.defaultLoopMode
        self.playbackSpeed = store.settings.defaultSpeed
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay, .allowBluetooth])
        try? session.setActive(true)
    }

    private func observePlayer() {
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let sec = time.seconds.isFinite ? max(0, time.seconds) : 0
            self.positionSec = sec
            if let item = self.player.currentItem {
                let d = item.duration.seconds
                if d.isFinite && d > 0 { self.durationSec = d }
                if let range = item.loadedTimeRanges.last?.timeRangeValue {
                    self.bufferedSec = CMTimeGetSeconds(CMTimeAdd(range.start, range.duration))
                }
            }
            if let a = self.abRepeatA, let b = self.abRepeatB, b > a, sec >= b {
                self.seek(to: a)
            }
            self.updateActiveSubtitle(at: sec)
            if let cur = self.currentItem, sec > 2 {
                self.store?.updateProgress(id: cur.id, positionSec: sec, durationSec: self.durationSec)
            }
            self.updateNowPlaying()
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isPlaying = p.timeControlStatus == .playing
                self.isBuffering = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        }
    }

    func playQueue(_ items: [MediaItemModel], startIndex: Int, startSec: Double = 0) {
        guard !items.isEmpty else { return }
        let idx = max(0, min(startIndex, items.count - 1))
        queue = items
        currentIndex = idx
        loadItem(items[idx], startSec: startSec)
    }

    func loadItem(_ item: MediaItemModel, startSec: Double = 0) {
        guard let url = item.url else {
            errorMessage = "Invalid media URL."
            return
        }
        configureAudioSession()
        errorMessage = nil
        currentItem = item
        subtitleCues = []
        activeSubtitleText = ""
        abRepeatA = nil
        abRepeatB = nil

        let asset: AVURLAsset
        var options: [String: Any] = [:]
        var headers = item.customHeaders
        if let ua = store?.settings.customUserAgent, !ua.isEmpty, headers["User-Agent"] == nil {
            headers["User-Agent"] = ua
        }
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)

        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredPeakBitRate = hlsQualityCapBps // 0 = highest available quality

        if let endObs = endObserver { NotificationCenter.default.removeObserver(endObs) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            self?.handleItemEnded()
        }

        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] pi, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                switch pi.status {
                case .readyToPlay:
                    self.loadTracks(from: pi)
                    if startSec > 0.5 && !item.isLive {
                        self.seek(to: startSec)
                    }
                    self.player.playImmediately(atRate: self.playbackSpeed)
                case .failed:
                    let msg = pi.error?.localizedDescription ?? "Playback failed."
                    let ext = item.fileExtension.lowercased()
                    if ext == "mkv" || ext == "avi" || ext == "flv" || ext == "wmv" {
                        self.errorMessage = "\(msg)\nNote: iOS native AVPlayer supports MP4/MOV/M4V/HLS/AAC/ALAC/FLAC/MP3/WAV. MKV/AVI/WMV containers may require remuxing to MP4/MOV."
                    } else {
                        self.errorMessage = msg
                    }
                default:
                    break
                }
            }
        }

        sizeObservation = playerItem.observe(\.presentationSize, options: [.new]) { [weak self] pi, _ in
            DispatchQueue.main.async {
                self?.videoSize = pi.presentationSize
            }
        }

        player.replaceCurrentItem(with: playerItem)
        player.volume = isMuted ? 0 : volumeLevel
        updatePipConfiguration()
        updateNowPlaying()
    }

    func updatePipConfiguration() {
        guard let settings = store?.settings, let cur = currentItem else { return }
        let isStream = cur.isLive || cur.urlString.lowercased().hasPrefix("http")
        let allowAuto = settings.autoPipOnHome && (!isStream || settings.autoPipForStreams)
        pipController?.canStartPictureInPictureAutomaticallyFromInline = allowAuto
    }

    func attachPipController(_ pip: AVPictureInPictureController) {
        self.pipController = pip
        pip.delegate = self
        updatePipConfiguration()
    }

    func togglePip() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        }
    }

    private func handleItemEnded() {
        switch loopMode {
        case .one:
            seek(to: 0)
            player.playImmediately(atRate: playbackSpeed)
        case .all:
            if !queue.isEmpty {
                currentIndex = (currentIndex + 1) % queue.count
                loadItem(queue[currentIndex])
            }
        case .off:
            if currentIndex + 1 < queue.count {
                currentIndex += 1
                loadItem(queue[currentIndex])
            } else {
                isPlaying = false
            }
        }
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
        } else {
            player.playImmediately(atRate: playbackSpeed)
        }
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        isPlaying = false
        positionSec = 0
        durationSec = 0
    }

    func seek(to seconds: Double) {
        let clamped = max(0, durationSec > 0 ? min(seconds, durationSec) : seconds)
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        positionSec = clamped
        updateActiveSubtitle(at: clamped)
    }

    func seekBy(_ deltaSec: Double) {
        seek(to: positionSec + deltaSec)
    }

    func next() {
        guard !queue.isEmpty else { return }
        currentIndex = (currentIndex + 1) % queue.count
        loadItem(queue[currentIndex])
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if positionSec > 4 {
            seek(to: 0)
        } else {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
            loadItem(queue[currentIndex])
        }
    }

    func setSpeed(_ rate: Float) {
        let clamped = max(0.25, min(rate, 4.0))
        playbackSpeed = clamped
        if isPlaying { player.rate = clamped }
    }

    func setVolume(_ vol: Float) {
        let clamped = max(0, min(vol, 1.0))
        volumeLevel = clamped
        if clamped > 0.05 { savedVolumeBeforeMute = clamped }
        isMuted = clamped <= 0.001
        player.volume = clamped
    }

    func toggleMute() {
        if isMuted {
            isMuted = false
            setVolume(max(0.2, savedVolumeBeforeMute))
        } else {
            savedVolumeBeforeMute = volumeLevel > 0.05 ? volumeLevel : 0.6
            isMuted = true
            player.volume = 0
        }
    }

    func cycleLoopMode() {
        switch loopMode {
        case .off: loopMode = .all
        case .all: loopMode = .one
        case .one: loopMode = .off
        }
    }

    func setQualityCap(bps: Double) {
        hlsQualityCapBps = bps
        player.currentItem?.preferredPeakBitRate = bps
    }

    func loadExternalSubtitles(from url: URL) -> Int {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let text = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return 0 }
        let parsed = SubtitleParser.parse(text)
        subtitleCues = parsed
        updateActiveSubtitle(at: positionSec)
        return parsed.count
    }

    private func updateActiveSubtitle(at sec: Double) {
        guard !subtitleCues.isEmpty else { return }
        let adjusted = sec - subtitleDelaySec
        if let hit = subtitleCues.first(where: { adjusted >= $0.startSec && adjusted <= $0.endSec }) {
            if activeSubtitleText != hit.text { activeSubtitleText = hit.text }
        } else if !activeSubtitleText.isEmpty {
            activeSubtitleText = ""
        }
    }

    private func loadTracks(from item: AVPlayerItem) {
        let asset = item.asset
        if let audioGroup = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            let selected = item.currentMediaSelection.selectedMediaOption(in: audioGroup)
            audioTracks = audioGroup.options.enumerated().map { idx, opt in
                TrackChoice(
                    id: "aud_\(idx)",
                    label: opt.displayName,
                    language: opt.extendedLanguageTag ?? "",
                    isSelected: opt == selected,
                    option: opt
                )
            }
        } else {
            audioTracks = []
        }

        if let subGroup = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            let selected = item.currentMediaSelection.selectedMediaOption(in: subGroup)
            subtitleTracks = subGroup.options.enumerated().map { idx, opt in
                TrackChoice(
                    id: "sub_\(idx)",
                    label: opt.displayName,
                    language: opt.extendedLanguageTag ?? "",
                    isSelected: opt == selected,
                    option: opt
                )
            }
        } else {
            subtitleTracks = []
        }
    }

    func selectAudioTrack(_ choice: TrackChoice) {
        guard let item = player.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible) else { return }
        item.select(choice.option, in: group)
        loadTracks(from: item)
    }

    func selectSubtitleTrack(_ choice: TrackChoice?) {
        guard let item = player.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
        item.select(choice?.option, in: group)
        loadTracks(from: item)
    }

    func startSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        guard minutes > 0 else {
            sleepRemainingSec = nil
            return
        }
        sleepRemainingSec = minutes * 60
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if let rem = self.sleepRemainingSec, rem > 1 {
                self.sleepRemainingSec = rem - 1
            } else {
                t.invalidate()
                self.sleepRemainingSec = nil
                self.player.pause()
            }
        }
    }

    func captureScreenshot(completion: @escaping (UIImage?) -> Void) {
        guard let asset = player.currentItem?.asset else { completion(nil); return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let time = player.currentTime()
        DispatchQueue.global(qos: .userInitiated).async {
            let cg = try? gen.copyCGImage(at: time, actualTime: nil)
            let img = cg.map { UIImage(cgImage: $0) }
            DispatchQueue.main.async { completion(img) }
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            self?.player.play()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.player.pause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.next()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.previous()
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] ev in
            guard let pos = (ev as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            self?.seek(to: pos)
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let cur = currentItem else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: cur.title,
            MPMediaItemPropertyArtist: cur.subtitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: positionSec,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackSpeed : 0.0
        ]
        if durationSec > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = durationSec
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    deinit {
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        if let end = endObserver { NotificationCenter.default.removeObserver(end) }
        sleepTimer?.invalidate()
    }
}

extension PlayerEngine: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isInPipMode = true }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isInPipMode = false }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        DispatchQueue.main.async {
            self.store?.presentVideoPlayer = true
            completionHandler(true)
        }
    }
}
