import SwiftUI
import AVKit
import AVFoundation
import UniformTypeIdentifiers
import UIKit

final class PlayerLayerContainerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct AVVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity
    let onPipReady: (AVPictureInPictureController) -> Void

    func makeUIView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        if AVPictureInPictureController.isPictureInPictureSupported(),
           let pip = AVPictureInPictureController(playerLayer: view.playerLayer) {
            DispatchQueue.main.async { onPipReady(pip) }
        }
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.playerLayer.videoGravity = videoGravity
    }
}

struct VideoPlayerView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var hudVisible = true
    @State private var topBarExpanded = false
    @State private var isLocked = false
    @State private var kidsLock = false
    @State private var showKidsUnlock = false
    @State private var kidsAnswer = ""
    @State private var zoomMode: ZoomMode = .fit
    @State private var pinchScale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var mirrorHorizontal = false
    @State private var nightDim = false
    @State private var showRemaining = false
    @State private var gesturePill: String? = nil
    @State private var brightnessLevel: Double = Double(UIScreen.main.brightness)
    @State private var isLongPressing = false
    @State private var savedSpeedBeforeBoost: Float = 1.0
    @State private var dragStartPos: Double = 0
    @State private var dragStartBright: Double = 0.5
    @State private var dragStartVol: Float = 1.0
    @State private var dragAxis: DragAxis = .none

    @State private var showMoreSheet = false
    @State private var showQualitySheet = false
    @State private var showAudioSheet = false
    @State private var showSubSheet = false
    @State private var showQueueSheet = false
    @State private var showInfoSheet = false
    @State private var showCustomizeSheet = false
    @State private var showSubPicker = false
    @State private var toastMsg: String? = nil
    @State private var autoHideTask: Task<Void, Never>? = nil

    private enum DragAxis { case none, seek, brightness, volume }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Video layer (transforms independently from subtitles)
            AVVideoSurface(
                player: engine.player,
                videoGravity: gravity(for: zoomMode),
                onPipReady: { pip in engine.attachPipController(pip) }
            )
            .scaleEffect(x: engine.isInPipMode ? 1 : pinchScale * (mirrorHorizontal ? -1 : 1),
                         y: engine.isInPipMode ? 1 : pinchScale)
            .offset(engine.isInPipMode ? .zero : panOffset)
            .ignoresSafeArea()

            // Pinned subtitle overlay — stays fixed even when video is zoomed, panned, or mirrored
            if (!engine.isInPipMode || store.settings.pipShowSubtitles) && !engine.activeSubtitleText.isEmpty {
                VStack {
                    Spacer()
                    Text(engine.activeSubtitleText)
                        .font(store.settings.subtitleBold
                              ? GpFont.bold(CGFloat(store.settings.subtitleSizeSp))
                              : GpFont.medium(CGFloat(store.settings.subtitleSizeSp)))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .shadow(color: .black, radius: store.settings.subtitleBorderEnabled ? 2 : 0, x: 1, y: 1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(Double(store.settings.subtitleBgOpacity)))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(.horizontal, 24)
                        .padding(.bottom, UIScreen.main.bounds.height * CGFloat(store.settings.subtitleVerticalOffset))
                }
                .allowsHitTesting(false)
            }

            if nightDim {
                Color.black.opacity(0.45).ignoresSafeArea().allowsHitTesting(false)
            }

            // Gesture surface (hidden during PiP)
            if !engine.isInPipMode {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(unifiedDragGesture)
                    .simultaneousGesture(magnificationGesture)
                    .onTapGesture(count: 2) { location in
                        guard !isLocked else { return }
                        let width = UIScreen.main.bounds.width
                        let step = Double(store.settings.seekIncrementSec)
                        if location.x < width * 0.4 {
                            engine.seekBy(-step)
                            flashPill("◀◀ \(Int(step))s")
                        } else if location.x > width * 0.6 {
                            engine.seekBy(step)
                            flashPill("\(Int(step))s ▶▶")
                        } else {
                            engine.togglePlayPause()
                            flashPill(engine.isPlaying ? "Playing" : "Paused")
                        }
                    }
                    .onTapGesture(count: 1) {
                        withAnimation(.easeInOut(duration: 0.18)) { hudVisible.toggle() }
                        if hudVisible { scheduleAutoHide() }
                    }
                    .onLongPressGesture(minimumDuration: 0.45, pressing: { pressing in
                        guard !isLocked, store.settings.gestureLongPressSpeedEnabled else { return }
                        if pressing {
                            if !isLongPressing {
                                savedSpeedBeforeBoost = engine.playbackSpeed
                                isLongPressing = true
                                engine.setSpeed(store.settings.gestureLongPressSpeed)
                                gesturePill = String(format: "%.1f× Speed Playing", store.settings.gestureLongPressSpeed)
                            }
                        } else if isLongPressing {
                            isLongPressing = false
                            engine.setSpeed(savedSpeedBeforeBoost)
                            gesturePill = nil
                        }
                    }, perform: {})
            }

            if engine.isBuffering && !engine.isInPipMode {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(p.accent)
                    .scaleEffect(1.3)
            }

            if let pill = gesturePill, !engine.isInPipMode {
                Text(pill)
                    .font(GpFont.bold(15))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.78))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(p.accent.opacity(0.6), lineWidth: 1))
                    .allowsHitTesting(false)
            }

            if let toast = toastMsg, !engine.isInPipMode {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(GpFont.semibold(13))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.84))
                        .clipShape(Capsule())
                        .padding(.bottom, 120)
                }
                .allowsHitTesting(false)
            }

            // Lock chip
            if !engine.isInPipMode && isLocked && hudVisible {
                HStack {
                    Button {
                        if kidsLock { showKidsUnlock = true } else { isLocked = false }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill")
                            Text(kidsLock ? "Kids Lock · Unlock" : "Tap to Unlock")
                                .font(GpFont.semibold(13))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(p.accent, lineWidth: 1))
                    }
                    .padding(.leading, 20)
                    Spacer()
                }
            }

            // Main HUD overlays
            if !engine.isInPipMode && hudVisible && !isLocked {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }

            if let err = engine.errorMessage, !engine.isInPipMode {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundColor(p.warning)
                    Text("Playback Error")
                        .font(GpFont.bold(17))
                        .foregroundColor(.white)
                    Text(err)
                        .font(GpFont.regular(13))
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("Retry") {
                            if let cur = engine.currentItem { engine.loadItem(cur, startSec: engine.positionSec) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(p.accent)
                        Button("Close") { dismiss() }
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                }
                .padding(22)
                .background(Color.black.opacity(0.9))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(24)
            }
        }
        .statusBar(hidden: !hudVisible)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenOn
            zoomMode = store.settings.defaultZoomMode
            mirrorHorizontal = store.settings.mirrorVideoHorizontal
            nightDim = store.settings.nightModeDrc
            showRemaining = store.settings.showRemainingTime
            hudVisible = store.settings.showInterfaceOnStartup
            engine.updatePipConfiguration()
            if hudVisible { scheduleAutoHide() }
        }
        .onDisappear {
            autoHideTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showMoreSheet) { moreControlsSheet }
        .sheet(isPresented: $showQualitySheet) { qualitySheet }
        .sheet(isPresented: $showAudioSheet) { audioSheet }
        .sheet(isPresented: $showSubSheet) { subtitleSheet }
        .sheet(isPresented: $showQueueSheet) { queueSheet }
        .sheet(isPresented: $showInfoSheet) { mediaInfoSheet }
        .sheet(isPresented: $showCustomizeSheet) { customizeShortcutsSheet }
        .sheet(isPresented: $showSubPicker) {
            DocumentPicker(types: [.plainText, .data]) { urls in
                if let first = urls.first {
                    let count = engine.loadExternalSubtitles(from: first)
                    flashToast(count > 0 ? "Loaded \(count) subtitle cues" : "No valid SRT/VTT cues found")
                }
            }
        }
        .alert("Unlock Kids Lock", isPresented: $showKidsUnlock) {
            TextField("7 + 5 = ?", text: $kidsAnswer)
                .keyboardType(.numberPad)
            Button("Unlock") {
                if kidsAnswer.trimmingCharacters(in: .whitespaces) == "12" {
                    kidsLock = false
                    isLocked = false
                } else {
                    flashToast("Try again")
                }
                kidsAnswer = ""
            }
            Button("Cancel", role: .cancel) { kidsAnswer = "" }
        } message: {
            Text("Solve the sum to unlock controls.")
        }
    }

    private var topBar: some View {
        let enabled = Set(store.settings.enabledShortcutIds)
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.currentItem?.title ?? "Global Player")
                        .font(GpFont.bold(15.5))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if engine.currentItem?.isLive == true { BadgePill(text: "LIVE", color: p.liveRed) }
                        if let res = engine.currentItem?.resolutionBadge { BadgePill(text: res, color: Color.white.opacity(0.22)) }
                        if store.settings.showClockAndBatteryInHud {
                            Text(currentTimeString)
                                .font(GpFont.medium(11))
                                .foregroundColor(.white.opacity(0.75))
                        }
                    }
                }
                Spacer()
                Button { showAudioSheet = true } label: {
                    Image(systemName: "waveform").foregroundColor(.white).frame(width: 34, height: 34)
                }
                Button { showSubSheet = true } label: {
                    Image(systemName: "captions.bubble").foregroundColor(.white).frame(width: 34, height: 34)
                }
                Text("AV")
                    .font(GpFont.bold(10.5))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.18))
                    .clipShape(Capsule())
                Button { showMoreSheet = true } label: {
                    Image(systemName: "ellipsis.circle").foregroundColor(.white).frame(width: 34, height: 34)
                }
            }

            // Collapsible customizable action bar directly under the title
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if enabled.contains("quality") {
                        playerPill("sparkles.tv", engine.hlsQualityCapBps == 0 ? "Best" : "\(Int(engine.hlsQualityCapBps / 1000))k") { showQualitySheet = true }
                    }
                    if enabled.contains("speed") {
                        playerPill("speedometer", String(format: "%.2g×", engine.playbackSpeed), active: engine.playbackSpeed != 1) { showMoreSheet = true }
                    }
                    if enabled.contains("loop") {
                        playerPill(engine.loopMode == .one ? "repeat.1" : "repeat", engine.loopMode.label, active: engine.loopMode != .off) { engine.cycleLoopMode() }
                    }
                    if enabled.contains("mute") {
                        playerPill(engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", engine.isMuted ? "Muted" : "Mute", active: engine.isMuted) { engine.toggleMute() }
                    }
                    if enabled.contains("rotate") {
                        playerPill("rotate.right", "Rotate") { toggleOrientation() }
                    }
                    if enabled.contains("eq") {
                        playerPill("slider.vertical.3", "EQ") { store.showEqualizerSheet = true }
                    }
                    if topBarExpanded {
                        if enabled.contains("screenshot") {
                            playerPill("camera", "Shot") {
                                engine.captureScreenshot { img in
                                    if let img {
                                        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                                        flashToast("Screenshot saved to Photos")
                                    } else {
                                        flashToast("Could not capture frame")
                                    }
                                }
                            }
                        }
                        if enabled.contains("ab") {
                            playerPill("arrow.triangle.2.circlepath", "A-B", active: engine.abRepeatA != nil) {
                                if engine.abRepeatA == nil { engine.abRepeatA = engine.positionSec; flashPill("A: \(FormatUtils.duration(engine.positionSec))") }
                                else if engine.abRepeatB == nil { engine.abRepeatB = engine.positionSec; flashPill("A–B Active") }
                                else { engine.abRepeatA = nil; engine.abRepeatB = nil; flashPill("A–B Off") }
                            }
                        }
                        if enabled.contains("mirror") {
                            playerPill("arrow.left.and.right.righttriangle.left.righttriangle.right", "Mirror", active: mirrorHorizontal) { mirrorHorizontal.toggle() }
                        }
                        if enabled.contains("night") {
                            playerPill("moon.fill", "Night", active: nightDim) { nightDim.toggle() }
                        }
                        if enabled.contains("pip") {
                            playerPill("pip.enter", "PiP") { engine.togglePip() }
                        }
                        if enabled.contains("queue") {
                            playerPill("list.bullet", "Queue") { showQueueSheet = true }
                        }
                        if enabled.contains("sleep") {
                            playerPill("bed.double", "Sleep", active: engine.sleepRemainingSec != nil) {
                                if engine.sleepRemainingSec == nil { engine.startSleepTimer(minutes: 30); flashToast("Sleep timer: 30m") }
                                else { engine.startSleepTimer(minutes: 0); flashToast("Sleep timer cancelled") }
                            }
                        }
                        if enabled.contains("lock") {
                            playerPill("lock.shield", "Kids") { kidsLock = true; isLocked = true }
                        }
                        if enabled.contains("info") {
                            playerPill("info.circle", "Info") { showInfoSheet = true }
                        }
                        playerPill("slider.horizontal.3", "Customise") { showCustomizeSheet = true }
                    }
                    playerPill(topBarExpanded ? "checkmark" : "ellipsis", topBarExpanded ? "Less" : "More", active: true) {
                        withAnimation(.easeInOut(duration: 0.18)) { topBarExpanded.toggle() }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(LinearGradient(colors: [.black.opacity(0.88), .black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom))
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(engine.currentItem?.isLive == true ? "LIVE" : FormatUtils.duration(engine.positionSec))
                    .font(GpFont.semibold(12))
                    .foregroundColor(.white)
                    .monospacedDigit()
                CinemaSeekBar(
                    progress: engine.durationSec > 0 ? engine.positionSec / engine.durationSec : 0,
                    buffered: engine.durationSec > 0 ? engine.bufferedSec / engine.durationSec : 0,
                    abStart: engine.durationSec > 0 ? engine.abRepeatA.map { $0 / engine.durationSec } : nil,
                    abEnd: engine.durationSec > 0 ? engine.abRepeatB.map { $0 / engine.durationSec } : nil,
                    durationSec: engine.durationSec,
                    onSeek: { frac in engine.seek(to: frac * engine.durationSec) }
                )
                Text(engine.currentItem?.isLive == true ? "—" :
                        (showRemaining ? "-\(FormatUtils.duration(max(0, engine.durationSec - engine.positionSec)))" : FormatUtils.duration(engine.durationSec)))
                    .font(GpFont.semibold(12))
                    .foregroundColor(.white.opacity(0.88))
                    .monospacedDigit()
                    .onTapGesture { showRemaining.toggle() }
            }

            HStack {
                Button { kidsLock = false; isLocked = true } label: {
                    Image(systemName: "lock.open").font(.system(size: 19)).foregroundColor(.white).frame(width: 40, height: 40)
                }
                Spacer()
                HStack(spacing: 16) {
                    if store.settings.showPrevNextButtons && engine.queue.count > 1 {
                        Button { engine.previous() } label: {
                            Image(systemName: "backward.end.fill").font(.system(size: 22)).foregroundColor(.white)
                        }
                    }
                    if store.settings.showFfRwButtons {
                        Button { engine.seekBy(-Double(store.settings.seekIncrementSec)) } label: {
                            Image(systemName: "gobackward.10").font(.system(size: 23)).foregroundColor(.white)
                        }
                    }
                    Button { engine.togglePlayPause() } label: {
                        ZStack {
                            Circle().fill(p.accent).frame(width: 56, height: 56)
                            Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundColor(p.onAccent)
                        }
                    }
                    if store.settings.showFfRwButtons {
                        Button { engine.seekBy(Double(store.settings.seekIncrementSec)) } label: {
                            Image(systemName: "goforward.10").font(.system(size: 23)).foregroundColor(.white)
                        }
                    }
                    if store.settings.showPrevNextButtons && engine.queue.count > 1 {
                        Button { engine.next() } label: {
                            Image(systemName: "forward.end.fill").font(.system(size: 22)).foregroundColor(.white)
                        }
                    }
                }
                Spacer()
                HStack(spacing: 4) {
                    Button {
                        let modes = ZoomMode.allCases
                        if let idx = modes.firstIndex(of: zoomMode) {
                            zoomMode = modes[(idx + 1) % modes.count]
                            flashPill(zoomMode.label)
                        }
                    } label: {
                        Image(systemName: "aspectratio").font(.system(size: 19)).foregroundColor(.white).frame(width: 36, height: 36)
                    }
                    Button { engine.togglePip() } label: {
                        Image(systemName: "pip.enter").font(.system(size: 19)).foregroundColor(.white).frame(width: 36, height: 36)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.62), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
    }

    private func playerPill(_ icon: String, _ label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(label).font(GpFont.semibold(11.5))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(active ? p.accent.opacity(0.26) : Color(hex: 0x141417, alpha: 0.72))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(active ? p.accent.opacity(0.75) : Color.white.opacity(0.18), lineWidth: 1))
        }
    }

    private var moreControlsSheet: some View {
        NavigationStack {
            List {
                Section("Brightness & Volume") {
                    HStack {
                        Image(systemName: "sun.max.fill").foregroundColor(p.accent).frame(width: 24)
                        Slider(value: $brightnessLevel, in: 0.05...1.0) { _ in
                            UIScreen.main.brightness = CGFloat(brightnessLevel)
                        }.tint(p.accent)
                        Text("\(Int(brightnessLevel * 100))%").font(GpFont.medium(12)).frame(width: 40)
                    }
                    HStack {
                        Image(systemName: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").foregroundColor(p.accent).frame(width: 24)
                        Slider(value: Binding(get: { Double(engine.volumeLevel) }, set: { engine.setVolume(Float($0)) }), in: 0...1.0).tint(p.accent)
                        Text("\(Int(engine.volumeLevel * 100))%").font(GpFont.medium(12)).frame(width: 40)
                    }
                }
                Section("Loop Mode") {
                    Picker("Loop", selection: $engine.loopMode) {
                        ForEach(LoopMode.allCases) { m in Text(m.label).tag(m) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Playback Speed") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0], id: \.self) { sp in
                                Button { engine.setSpeed(sp) } label: {
                                    Text(String(format: "%.2g×", sp))
                                        .font(GpFont.semibold(12.5))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(abs(engine.playbackSpeed - sp) < 0.01 ? p.accent : p.surfaceHigh)
                                        .foregroundColor(abs(engine.playbackSpeed - sp) < 0.01 ? p.onAccent : p.textPrimary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                    }
                }
                Section("Subtitles") {
                    HStack {
                        Text("Size: \(Int(store.settings.subtitleSizeSp)) pt")
                        Slider(value: Binding(get: { Double(store.settings.subtitleSizeSp) }, set: { store.settings.subtitleSizeSp = Float($0) }), in: 12...40).tint(p.accent)
                    }
                    HStack {
                        Text("Delay: \(String(format: "%.1fs", engine.subtitleDelaySec))")
                        Slider(value: $engine.subtitleDelaySec, in: -10...10, step: 0.5).tint(p.accent)
                    }
                    Button("Load External SRT / VTT") { showMoreSheet = false; showSubPicker = true }
                }
                Section("Quick Options") {
                    Toggle("Auto-PiP when minimizing", isOn: $store.settings.autoPipOnHome)
                        .onChange(of: store.settings.autoPipOnHome) { _ in engine.updatePipConfiguration() }
                    Toggle("Mirror video horizontally", isOn: $mirrorHorizontal)
                    Toggle("Night mode (dim screen)", isOn: $nightDim)
                    Toggle("Stats overlay", isOn: $store.settings.developerStatsOverlay)
                    Button("Customise Top Bar Shortcuts") { showMoreSheet = false; showCustomizeSheet = true }
                    Button("Open Equalizer") { showMoreSheet = false; store.showEqualizerSheet = true }
                    Button("Media Info") { showMoreSheet = false; showInfoSheet = true }
                }
            }
            .navigationTitle("Playback Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showMoreSheet = false } } }
        }
    }

    private var qualitySheet: some View {
        NavigationStack {
            List {
                Button { engine.setQualityCap(bps: 0); showQualitySheet = false } label: {
                    HStack { Text("Auto — Highest Available (Default)"); Spacer(); if engine.hlsQualityCapBps == 0 { Image(systemName: "checkmark").foregroundColor(p.accent) } }
                }
                ForEach([(8_000_000.0, "1080p High (8 Mbps)"), (4_500_000.0, "720p Balanced (4.5 Mbps)"), (2_000_000.0, "480p Saver (2 Mbps)"), (900_000.0, "360p Low (0.9 Mbps)")], id: \.0) { bps, label in
                    Button { engine.setQualityCap(bps: bps); showQualitySheet = false } label: {
                        HStack { Text(label); Spacer(); if engine.hlsQualityCapBps == bps { Image(systemName: "checkmark").foregroundColor(p.accent) } }
                    }
                }
            }
            .navigationTitle("Stream Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { showQualitySheet = false } } }
        }
    }

    private var audioSheet: some View {
        NavigationStack {
            List {
                if engine.audioTracks.isEmpty {
                    Text("No alternate embedded audio tracks found.").foregroundColor(p.textSecondary)
                } else {
                    ForEach(engine.audioTracks) { track in
                        Button { engine.selectAudioTrack(track); showAudioSheet = false } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(track.label)
                                    if !track.language.isEmpty { Text(track.language.uppercased()).font(.caption).foregroundColor(.secondary) }
                                }
                                Spacer()
                                if track.isSelected { Image(systemName: "checkmark").foregroundColor(p.accent) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Audio Tracks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { showAudioSheet = false } } }
        }
    }

    private var subtitleSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button("Disable Subtitles") {
                        engine.selectSubtitleTrack(nil)
                        engine.subtitleCues = []
                        engine.activeSubtitleText = ""
                        showSubSheet = false
                    }
                    Button("Import External .SRT / .VTT") {
                        showSubSheet = false
                        showSubPicker = true
                    }
                }
                Section("Embedded Tracks") {
                    if engine.subtitleTracks.isEmpty {
                        Text("No embedded subtitle tracks in this stream.").foregroundColor(p.textSecondary)
                    } else {
                        ForEach(engine.subtitleTracks) { track in
                            Button { engine.selectSubtitleTrack(track); showSubSheet = false } label: {
                                HStack {
                                    Text(track.label)
                                    Spacer()
                                    if track.isSelected { Image(systemName: "checkmark").foregroundColor(p.accent) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { showSubSheet = false } } }
        }
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(engine.queue.enumerated()), id: \.offset) { idx, item in
                    Button {
                        engine.playQueue(engine.queue, startIndex: idx)
                        showQueueSheet = false
                    } label: {
                        HStack {
                            Image(systemName: idx == engine.currentIndex ? "play.fill" : "film")
                                .foregroundColor(idx == engine.currentIndex ? p.accent : p.textSecondary)
                            VStack(alignment: .leading) {
                                Text(item.title).lineLimit(1).fontWeight(idx == engine.currentIndex ? .bold : .regular)
                                Text(item.subtitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Queue (\(engine.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { showQueueSheet = false } } }
        }
    }

    private var mediaInfoSheet: some View {
        NavigationStack {
            List {
                if let item = engine.currentItem {
                    LabeledContent("Title", value: item.title)
                    LabeledContent("Container", value: item.fileExtension.uppercased())
                    LabeledContent("Resolution", value: engine.videoSize.width > 0 ? "\(Int(engine.videoSize.width))×\(Int(engine.videoSize.height))" : "Unknown")
                    LabeledContent("Duration", value: item.isLive ? "LIVE" : FormatUtils.duration(engine.durationSec))
                    LabeledContent("Size", value: item.sizeBytes > 0 ? FormatUtils.fileSize(item.sizeBytes) : "Stream")
                    LabeledContent("Engine", value: "AVFoundation (Native)")
                    LabeledContent("Loop", value: engine.loopMode.label)
                    LabeledContent("Auto-PiP", value: store.settings.autoPipOnHome ? "Enabled" : "Off")
                }
            }
            .navigationTitle("Media Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { showInfoSheet = false } } }
        }
    }

    private var customizeShortcutsSheet: some View {
        let catalog: [(String, String)] = [
            ("quality", "Quality"), ("speed", "Speed"), ("loop", "Loop Mode"),
            ("mute", "Mute / Unmute"), ("rotate", "Orientation"), ("eq", "Equalizer"),
            ("screenshot", "Screenshot"), ("ab", "A–B Repeat"), ("mirror", "Mirror"),
            ("night", "Night Mode"), ("pip", "Picture-in-Picture"), ("queue", "Queue"),
            ("sleep", "Sleep Timer"), ("lock", "Kids Lock"), ("info", "Media Info")
        ]
        return NavigationStack {
            List {
                ForEach(catalog, id: \.0) { id, label in
                    let on = store.settings.enabledShortcutIds.contains(id)
                    Toggle(label, isOn: Binding(
                        get: { on },
                        set: { enabled in
                            if enabled {
                                if !store.settings.enabledShortcutIds.contains(id) { store.settings.enabledShortcutIds.append(id) }
                            } else {
                                store.settings.enabledShortcutIds.removeAll { $0 == id }
                            }
                        }
                    )).tint(p.accent)
                }
            }
            .navigationTitle("Customise Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showCustomizeSheet = false } } }
        }
    }

    private var unifiedDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { val in
                guard !isLocked else { return }
                let dx = val.translation.width
                let dy = val.translation.height
                if dragAxis == .none {
                    if abs(dx) > abs(dy) && store.settings.gestureSeekSwipe {
                        dragAxis = .seek
                        dragStartPos = engine.positionSec
                    } else if abs(dy) > abs(dx) {
                        let isLeft = val.startLocation.x < UIScreen.main.bounds.width * 0.5
                        let useBright = store.settings.swapLeftRightGestures ? !isLeft : isLeft
                        if useBright && store.settings.gestureBrightnessSwipe {
                            dragAxis = .brightness
                            dragStartBright = Double(UIScreen.main.brightness)
                        } else if !useBright && store.settings.gestureVolumeSwipe {
                            dragAxis = .volume
                            dragStartVol = engine.volumeLevel
                        }
                    }
                }
                switch dragAxis {
                case .seek:
                    let delta = Double(dx) * 0.18 * Double(store.settings.seekSensitivity)
                    let target = max(0, engine.durationSec > 0 ? min(engine.durationSec, dragStartPos + delta) : dragStartPos + delta)
                    let sign = delta >= 0 ? "+" : ""
                    gesturePill = "\(FormatUtils.duration(target)) (\(sign)\(Int(delta))s)"
                case .brightness:
                    let next = max(0.05, min(1.0, dragStartBright - Double(dy / 260)))
                    UIScreen.main.brightness = CGFloat(next)
                    brightnessLevel = next
                    gesturePill = "Brightness \(Int(next * 100))%"
                case .volume:
                    let next = max(0, min(1.0, dragStartVol - Float(dy / 260)))
                    engine.setVolume(next)
                    gesturePill = "Volume \(Int(next * 100))%"
                case .none:
                    break
                }
            }
            .onEnded { val in
                if dragAxis == .seek {
                    let delta = Double(val.translation.width) * 0.18 * Double(store.settings.seekSensitivity)
                    engine.seek(to: dragStartPos + delta)
                }
                dragAxis = .none
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if !isLongPressing { gesturePill = nil }
                }
            }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                guard !isLocked, store.settings.gesturePinchZoom else { return }
                let next = max(1.0, min(4.0, lastScale * value))
                pinchScale = next
                gesturePill = "\(Int(next * 100))%"
            }
            .onEnded { _ in
                lastScale = pinchScale
                if pinchScale <= 1.05 { pinchScale = 1.0; lastScale = 1.0; panOffset = .zero; lastOffset = .zero }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { gesturePill = nil }
            }
    }

    private func toggleOrientation() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let isLandscape = scene.interfaceOrientation.isLandscape
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: isLandscape ? .portrait : .landscapeRight))
        }
    }

    private func gravity(for mode: ZoomMode) -> AVLayerVideoGravity {
        switch mode {
        case .fit: return .resizeAspect
        case .crop: return .resizeAspectFill
        case .stretch: return .resize
        }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(2, store.settings.hudAutoHideSec)) * 1_000_000_000)
            if !Task.isCancelled && engine.isPlaying && !isLocked {
                await MainActor.run { withAnimation { hudVisible = false } }
            }
        }
    }

    private func flashPill(_ text: String) {
        gesturePill = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            if gesturePill == text { gesturePill = nil }
        }
    }

    private func flashToast(_ text: String) {
        toastMsg = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMsg == text { toastMsg = nil }
        }
    }

    private var currentTimeString: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date())
    }
}
