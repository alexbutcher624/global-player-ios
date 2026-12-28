import SwiftUI
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers
import UIKit

struct UniversalVideoSurface: UIViewRepresentable {
    let engine: MediaPlayerEngine

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        engine.attachUniversalSurface(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        engine.attachUniversalSurface(uiView)
    }
}

final class NativePlayerHostView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct NativeVideoSurface: UIViewRepresentable {
    let engine: MediaPlayerEngine
    let zoomMode: ZoomMode

    func makeUIView(context: Context) -> NativePlayerHostView {
        let v = NativePlayerHostView()
        v.backgroundColor = .black
        engine.attachNativeSurface(v.playerLayer)
        applyGravity(v.playerLayer)
        return v
    }

    func updateUIView(_ uiView: NativePlayerHostView, context: Context) {
        engine.attachNativeSurface(uiView.playerLayer)
        applyGravity(uiView.playerLayer)
    }

    private func applyGravity(_ layer: AVPlayerLayer) {
        switch zoomMode {
        case .fit: layer.videoGravity = .resizeAspect
        case .crop: layer.videoGravity = .resizeAspectFill
        case .stretch: layer.videoGravity = .resize
        }
    }
}

struct VideoPlayerView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>? = nil
    @State private var isLocked = false
    @State private var zoomMode: ZoomMode = .fit
    @State private var pinchScale: CGFloat = 1.0
    @State private var lastPinchScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero

    // True 450ms hold-to-2x speed (never triggers on single/double tap!)
    @State private var longPressTask: Task<Void, Never>? = nil
    @State private var isFastForwarding2x = false
    @State private var preHoldRate: Float = 1.0

    // Cumulative double-tap seek ripple state
    @State private var doubleTapSide: Int = 0 // -1 left, +1 right, 0 none
    @State private var doubleTapAccumulatedSec: Int = 0
    @State private var doubleTapClearTask: Task<Void, Never>? = nil

    @State private var brightnessValue: Double = Double(UIScreen.main.brightness)
    @State private var gestureOverlay: String? = nil
    @State private var gestureIcon: String? = nil
    @State private var dragStartMs: Int64? = nil
    @State private var pendingSeekMs: Int64? = nil
    @State private var gestureMode: GestureMode = .none

    // Sheets
    @State private var showMoreSheet = false
    @State private var showTracksSheet = false
    @State private var showQueueSheet = false
    @State private var showEqSheet = false
    @State private var showInfoSheet = false
    @State private var showCustomiseSheet = false
    @State private var showSubPicker = false
    @State private var showResumePrompt = false
    @State private var resumeCandidateMs: Int64 = 0

    enum GestureMode { case none, brightness, volume, seek }

    private var isUserSwiping: Bool { gestureMode != .none }
    private var shouldShowCenterTransport: Bool {
        !engine.isBuffering && !isUserSwiping && !isFastForwarding2x && doubleTapSide == 0 && engine.errorMessage == nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Video Surface (zoom/pan applies here; subtitles stay pinned outside!)
            Group {
                if engine.activePipeline == .universal {
                    UniversalVideoSurface(engine: engine)
                } else {
                    NativeVideoSurface(engine: engine, zoomMode: zoomMode)
                }
            }
            .scaleEffect(pinchScale)
            .offset(panOffset)
            .ignoresSafeArea()

            // Night Mode (Warm Eye-Comfort Filter) & Software Screen Dimmer
            if store.nightModeEnabled {
                ZStack {
                    Color(hex: 0xFF8C1A).opacity(max(0.05, min(0.45, store.nightModeWarmth)) * 0.52)
                    Color.black.opacity(0.14)
                }
                .allowsHitTesting(false)
                .ignoresSafeArea()
            }
            if store.screenDimLevel > 0.01 {
                Color.black.opacity(max(0.0, min(0.75, store.screenDimLevel)))
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }

            // Pinned External Subtitles (custom color + vertical margin!)
            if !engine.activeSubtitleText.isEmpty {
                VStack {
                    Spacer()
                    Text(engine.activeSubtitleText)
                        .font(GpFont.semibold(store.subtitleFontSize))
                        .foregroundColor(Color(hex: store.subtitleColorPreset.hex))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(store.subtitleBgOpacity))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.horizontal, 24)
                        .padding(.bottom, (showControls && !isUserSwiping) ? max(116, store.subtitleBottomPadding + 68) : store.subtitleBottomPadding)
                }
                .allowsHitTesting(false)
                .ignoresSafeArea(edges: .bottom)
            }

            // Unified Gesture Layer with Spatial Double-Tap Seek (Left -10s / Center Play-Pause / Right +10s!)
            if !isLocked {
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            SpatialTapGesture(count: 2)
                                .onEnded { value in
                                    cancelHoldTo2x()
                                    handleDoubleTap(atX: value.location.x, width: max(1, geo.size.width))
                                }
                        )
                        .onTapGesture(count: 1) {
                            cancelHoldTo2x()
                            withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                            if showControls { scheduleAutoHide() }
                        }
                        .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 18, pressing: { isPressing in
                            guard store.longPress2xEnabled else { return }
                            if isPressing {
                                longPressTask?.cancel()
                                longPressTask = Task {
                                    try? await Task.sleep(nanoseconds: 450_000_000)
                                    guard !Task.isCancelled else { return }
                                    await MainActor.run {
                                        guard !isFastForwarding2x else { return }
                                        preHoldRate = engine.playbackRate
                                        isFastForwarding2x = true
                                        engine.setRate(2.0)
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    }
                                }
                            } else {
                                cancelHoldTo2x()
                            }
                        }, perform: {})
                        .simultaneousGesture(unifiedDragGesture)
                        .simultaneousGesture(pinchGesture)
                }
                .ignoresSafeArea()
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation { showControls.toggle() } }
            }

            // Double-Tap Seek Ripple Overlay (Left / Right)
            if doubleTapSide != 0 && !isUserSwiping {
                HStack {
                    if doubleTapSide > 0 { Spacer() }
                    VStack(spacing: 8) {
                        Image(systemName: doubleTapSide < 0 ? "gobackward.\(store.seekStepSeconds)" : "goforward.\(store.seekStepSeconds)")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundColor(.white)
                        Text("\(doubleTapSide < 0 ? "-" : "+")\(doubleTapAccumulatedSec)s")
                            .font(GpFont.bold(16))
                            .foregroundColor(.white)
                    }
                    .frame(width: 120, height: 120)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .padding(.horizontal, 28)
                    if doubleTapSide < 0 { Spacer() }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.88)))
                .allowsHitTesting(false)
            }

            // Active 2x Speed Pill
            if isFastForwarding2x {
                VStack {
                    HStack(spacing: 6) {
                        Image(systemName: "forward.fill")
                        Text("2× Speed").font(GpFont.bold(13))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 54)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Buffering Spinner (cleanly replaces center play/pause/forward/backward buttons!)
            if engine.isBuffering && engine.errorMessage == nil && !isUserSwiping {
                VStack(spacing: 10) {
                    ProgressView().progressViewStyle(.circular).tint(.white).scaleEffect(1.25)
                    Text(engine.statusNote ?? "Buffering…").font(GpFont.medium(12.5)).foregroundColor(.white.opacity(0.92))
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .allowsHitTesting(false)
            }

            // Clean Swipe / Gesture HUD (only thing shown while swiping!)
            if let text = gestureOverlay {
                VStack(spacing: 8) {
                    if let icon = gestureIcon {
                        Image(systemName: icon)
                            .font(.system(size: gestureMode == .seek ? 24 : 22, weight: .semibold))
                            .foregroundColor(gestureMode == .volume && engine.volumeBoostPercent > 100 ? p.warning : .white)
                    }
                    Text(text)
                        .font(GpFont.bold(gestureMode == .seek ? 17 : 14.5))
                        .foregroundColor(.white)
                        .monospacedDigit()
                    if gestureMode == .seek, let target = pendingSeekMs, engine.durationMs > 0 {
                        let ratio = min(1.0, max(0.0, Double(target) / Double(engine.durationMs)))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.26)).frame(height: 4)
                                Capsule().fill(p.accent).frame(width: geo.size.width * CGFloat(ratio), height: 4)
                            }
                        }
                        .frame(width: 170, height: 4)
                    } else if gestureMode == .brightness {
                        let ratio = min(1.0, max(0.0, Double(UIScreen.main.brightness)))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.26)).frame(height: 4)
                                Capsule().fill(Color.white).frame(width: geo.size.width * CGFloat(ratio), height: 4)
                            }
                        }
                        .frame(width: 120, height: 4)
                    } else if gestureMode == .volume {
                        let ratio = min(1.0, max(0.0, Double(engine.volumeBoostPercent) / 200.0))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.26)).frame(height: 4)
                                Capsule().fill(engine.volumeBoostPercent > 100 ? p.warning : p.accent)
                                    .frame(width: geo.size.width * CGFloat(ratio), height: 4)
                            }
                        }
                        .frame(width: 120, height: 4)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 15)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .allowsHitTesting(false)
            }

            // Error Card
            if let err = engine.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 32)).foregroundColor(p.warning)
                    Text("Playback Unavailable").font(GpFont.bold(17)).foregroundColor(.white)
                    Text(err).font(GpFont.regular(13)).foregroundColor(.white.opacity(0.84)).multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button { engine.pause(); dismiss() } label: {
                            Text("Close").font(GpFont.semibold(13.5)).foregroundColor(.white)
                                .padding(.horizontal, 18).padding(.vertical, 9.5)
                                .background(Color.white.opacity(0.18)).clipShape(Capsule())
                        }.buttonStyle(.plain)
                        Button { startPlayback(ignoreResume: true) } label: {
                            Text("Retry").font(GpFont.bold(13.5)).foregroundColor(p.onAccent)
                                .padding(.horizontal, 20).padding(.vertical, 9.5)
                                .background(p.accent).clipShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                .padding(22)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(24)
            }

            // Controls Overlay — completely hidden while user is swiping!
            if showControls && !isUserSwiping {
                if isLocked {
                    VStack {
                        HStack {
                            Button { isLocked = false; scheduleAutoHide() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.fill")
                                    Text("Unlock").font(GpFont.semibold(13))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 16).padding(.vertical, 9)
                                .background(.ultraThinMaterial, in: Capsule())
                            }.buttonStyle(.plain)
                            Spacer()
                        }
                        .padding(18)
                        Spacer()
                    }
                } else {
                    controlsOverlay.transition(.opacity)
                }
            }
        }
        .statusBarHidden(!showControls || isUserSwiping)
        .onAppear {
            engine.isFloatingPip = false
            engine.applySettings(store: store)
            engine.onSavePosition = { id, pos, dur in
                store.recordPosition(id: id, positionMs: pos, durationMs: dur)
            }
            engine.onToast = { msg in store.showToast(msg) }
            engine.setEndReachedHandler {
                if engine.loopMode == .all && engine.queue.count > 1 {
                    engine.playNext(store: store)
                }
            }
            startPlayback(ignoreResume: false)
            scheduleAutoHide()
        }
        .onDisappear {
            cancelHoldTo2x()
            doubleTapClearTask?.cancel()
            hideTask?.cancel()
            if !engine.isPipActive && !engine.isFloatingPip {
                engine.pause()
            }
        }
        .alert("Resume Playback?", isPresented: $showResumePrompt) {
            Button("Resume at \(Formatters.duration(resumeCandidateMs))") {
                startPlayback(ignoreResume: false, confirmedResumeMs: resumeCandidateMs)
            }
            Button("Start Over") { startPlayback(ignoreResume: true) }
        }
        .sheet(isPresented: $showMoreSheet) { moreControlsSheet }
        .sheet(isPresented: $showTracksSheet) { tracksSheet }
        .sheet(isPresented: $showQueueSheet) { queueSheet }
        .sheet(isPresented: $showEqSheet) { EqualizerSheet() }
        .sheet(isPresented: $showInfoSheet) { infoSheet }
        .sheet(isPresented: $showCustomiseSheet) { customiseShortcutsSheet }
        .sheet(isPresented: $showSubPicker) {
            DocumentPicker(types: [.plainText, .data], allowsMultipleSelection: false) { urls in
                if let url = urls.first { engine.loadExternalSubtitle(url: url) }
            }
        }
    }

    private func handleDoubleTap(atX x: CGFloat, width: CGFloat) {
        let ratio = x / width
        if store.doubleTapSeekEnabled && engine.currentItem?.isLive != true && (ratio < 0.36 || ratio > 0.64) {
            let side = ratio < 0.36 ? -1 : 1
            let step = store.seekStepSeconds
            engine.seekBy(seconds: side * step)
            withAnimation(.easeOut(duration: 0.14)) {
                if doubleTapSide == side {
                    doubleTapAccumulatedSec += step
                } else {
                    doubleTapSide = side
                    doubleTapAccumulatedSec = step
                }
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            doubleTapClearTask?.cancel()
            doubleTapClearTask = Task {
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    withAnimation(.easeOut(duration: 0.2)) {
                        doubleTapSide = 0
                        doubleTapAccumulatedSec = 0
                    }
                }
            }
        } else {
            engine.togglePlayPause()
            flashOverlay(icon: engine.isPlaying ? "play.fill" : "pause.fill", text: engine.isPlaying ? "Play" : "Pause")
        }
        scheduleAutoHide()
    }

    private func cancelHoldTo2x() {
        longPressTask?.cancel()
        longPressTask = nil
        if isFastForwarding2x {
            isFastForwarding2x = false
            engine.setRate(preHoldRate)
        }
    }

    // MARK: - Controls Overlay
    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Button { engine.pause(); dismiss() } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 16, weight: .bold)).foregroundColor(.white)
                            .frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
                    }.buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.currentItem?.title ?? store.activeVideoItem?.title ?? "Player")
                            .font(GpFont.bold(15.5)).foregroundColor(.white).lineLimit(1)
                        HStack(spacing: 6) {
                            if engine.currentItem?.isLive == true {
                                HStack(spacing: 4) {
                                    Circle().fill(p.liveRed).frame(width: 6, height: 6)
                                    Text("LIVE").font(GpFont.bold(10.5)).foregroundColor(.white)
                                }
                            }
                            if engine.videoSize != .zero {
                                Text("\(Int(engine.videoSize.height))p").font(GpFont.semibold(10.5)).foregroundColor(.white.opacity(0.85))
                            }
                            if let drm = engine.drmDiagnostic, let badge = drm.scheme.badge {
                                BadgePill(text: badge, color: drm.isSupportedNativelyOnIOS ? p.success : p.warning, textColor: .black)
                            }
                            if engine.volumeBoostPercent > 100 {
                                BadgePill(text: "\(engine.volumeBoostPercent)%", color: p.warning, textColor: .black)
                            }
                            if engine.sleepAtEndOfMedia {
                                BadgePill(text: "END", color: p.accent)
                            }
                        }
                    }

                    Spacer()

                    // Quick Quality Selector Pill (visible on playlists & streams!)
                    if !engine.qualityOptions.isEmpty || !engine.videoTracks.isEmpty {
                        Button { showTracksSheet = true } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles.tv").font(.system(size: 11.5, weight: .bold))
                                Text(engine.activeQualityLabel).font(GpFont.bold(11.5))
                            }
                            .foregroundColor(engine.selectedQualityId == "auto" ? .white : p.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(engine.selectedQualityId == "auto" ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(p.accent), in: Capsule())
                        }.buttonStyle(.plain)
                    }

                    // Quick Night Mode Toggle
                    Button {
                        store.nightModeEnabled.toggle()
                        flashOverlay(icon: store.nightModeEnabled ? "moon.fill" : "moon", text: store.nightModeEnabled ? "Night Mode On" : "Night Mode Off")
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: store.nightModeEnabled ? "moon.fill" : "moon")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(store.nightModeEnabled ? Color(hex: 0xFFB020) : .white)
                            .frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
                    }.buttonStyle(.plain)

                    Button { showTracksSheet = true } label: {
                        Image(systemName: "captions.bubble").font(.system(size: 15.5, weight: .semibold)).foregroundColor(.white)
                            .frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
                    }.buttonStyle(.plain)

                    Button { showInfoSheet = true } label: {
                        Image(systemName: "info").font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                            .frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
                    }.buttonStyle(.plain)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.shortcutOrder) { shortcut in shortcutPill(shortcut) }
                        Button { showCustomiseSheet = true } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "slider.horizontal.3")
                                Text("Customise")
                            }
                            .font(GpFont.semibold(11.5)).foregroundColor(.white.opacity(0.92))
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(Color.white.opacity(0.14)).clipShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 18)
            .background(LinearGradient(colors: [Color.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top))

            Spacer()

            // Center Play / Pause / Forward / Backward buttons hidden during buffering, swiping, 2x hold, or double-tap!
            if shouldShowCenterTransport {
                HStack(spacing: 38) {
                    Button {
                        engine.seekBy(seconds: -store.seekStepSeconds)
                        flashOverlay(icon: "gobackward.\(store.seekStepSeconds)", text: "-\(store.seekStepSeconds)s")
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "gobackward.\(store.seekStepSeconds)").font(.system(size: 28, weight: .medium)).foregroundColor(.white)
                    }.buttonStyle(.plain)

                    Button { engine.togglePlayPause(); scheduleAutoHide() } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 32, weight: .bold)).foregroundColor(p.onAccent)
                            .frame(width: 70, height: 70).background(p.accent).clipShape(Circle())
                            .shadow(color: p.accent.opacity(0.45), radius: 14, y: 4)
                    }.buttonStyle(.plain)

                    Button {
                        engine.seekBy(seconds: store.seekStepSeconds)
                        flashOverlay(icon: "goforward.\(store.seekStepSeconds)", text: "+\(store.seekStepSeconds)s")
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "goforward.\(store.seekStepSeconds)").font(.system(size: 28, weight: .medium)).foregroundColor(.white)
                    }.buttonStyle(.plain)
                }
            }

            Spacer()

            VStack(spacing: 10) {
                if engine.currentItem?.isLive == true {
                    HStack {
                        HStack(spacing: 6) {
                            Circle().fill(p.liveRed).frame(width: 7, height: 7)
                            Text("LIVE · \(engine.currentItem?.folderName ?? "Channel")")
                                .font(GpFont.semibold(12)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                        }
                        Spacer()
                        Button {
                            engine.jumpToLiveEdge()
                            flashOverlay(icon: "dot.radiowaves.left.and.right", text: "Live Edge")
                        } label: {
                            Text("Go Live").font(GpFont.bold(11.5)).foregroundColor(.white)
                                .padding(.horizontal, 11).padding(.vertical, 5)
                                .background(p.liveRed.opacity(0.9)).clipShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                } else {
                    HStack(spacing: 10) {
                        Text(Formatters.duration(engine.currentTimeMs)).font(GpFont.semibold(12)).foregroundColor(.white).monospacedDigit()
                        CinemaSeekBar(
                            currentMs: engine.currentTimeMs, durationMs: engine.durationMs,
                            abStartMs: engine.abStartMs, abEndMs: engine.abEndMs,
                            onSeek: { ms in engine.seek(toMs: ms); scheduleAutoHide() }
                        )
                        Text(Formatters.duration(engine.durationMs)).font(GpFont.semibold(12)).foregroundColor(.white.opacity(0.82)).monospacedDigit()
                    }
                }

                HStack(spacing: 18) {
                    Button { isLocked = true } label: {
                        Image(systemName: "lock.open").font(.system(size: 18)).foregroundColor(.white)
                    }.buttonStyle(.plain)

                    if engine.queue.count > 1 {
                        Button { engine.playPrevious(store: store) } label: {
                            Image(systemName: "backward.end.fill").font(.system(size: 18)).foregroundColor(.white)
                        }.buttonStyle(.plain)
                        Button { engine.playNext(store: store) } label: {
                            Image(systemName: "forward.end.fill").font(.system(size: 18)).foregroundColor(.white)
                        }.buttonStyle(.plain)
                    }

                    Spacer()

                    if pinchScale > 1.05 {
                        Button {
                            withAnimation(.spring()) { pinchScale = 1.0; lastPinchScale = 1.0; panOffset = .zero; lastPanOffset = .zero }
                        } label: {
                            Text(String(format: "%.1f× Reset", pinchScale)).font(GpFont.bold(11.5)).foregroundColor(.white)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color.white.opacity(0.2)).clipShape(Capsule())
                        }.buttonStyle(.plain)
                    }

                    // NEVER greyed out! Always starts real Apple PiP or draggable Floating Mini-PiP!
                    Button { engine.startPip(store: store) } label: {
                        Image(systemName: "pip.enter").font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                    }.buttonStyle(.plain)

                    Button { showQueueSheet = true } label: {
                        Image(systemName: "list.bullet").font(.system(size: 18)).foregroundColor(.white)
                    }.buttonStyle(.plain)

                    Button { showMoreSheet = true } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 20)).foregroundColor(.white)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 16)
            .background(LinearGradient(colors: [.clear, Color.black.opacity(0.84)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .bottom))
        }
    }

    @ViewBuilder
    private func shortcutPill(_ shortcut: PlayerShortcut) -> some View {
        let active: Bool = {
            switch shortcut {
            case .quality: return engine.selectedQualityId != "auto"
            case .nightMode: return store.nightModeEnabled || store.screenDimLevel > 0.05
            case .loop: return engine.loopMode != .off
            case .speed: return abs(engine.playbackRate - 1.0) > 0.05
            case .abRepeat: return engine.abStartMs != nil
            case .boost: return engine.volumeBoostPercent > 100
            case .sleep: return engine.sleepRemainingSec > 0 || engine.sleepAtEndOfMedia
            default: return false
            }
        }()
        let title: String = {
            switch shortcut {
            case .quality: return engine.activeQualityLabel
            case .nightMode: return store.nightModeEnabled ? "Night On" : (store.screenDimLevel > 0.05 ? "Dim \(Int(store.screenDimLevel * 100))%" : "Night")
            case .loop: return engine.loopMode == .off ? "Loop" : engine.loopMode.label
            case .speed: return String(format: "%.2g×", engine.playbackRate)
            case .aspect: return engine.aspectPreset.label
            case .boost: return "\(engine.volumeBoostPercent)%"
            case .sleep: return engine.sleepAtEndOfMedia ? "End" : (engine.sleepRemainingSec > 0 ? "\(engine.sleepRemainingSec / 60)m" : "Sleep")
            case .abRepeat:
                if engine.abStartMs != nil && engine.abEndMs != nil { return "A–B On" }
                if engine.abStartMs != nil { return "Set B" }
                return "A–B"
            default: return shortcut.label
            }
        }()
        Button { handleShortcut(shortcut); scheduleAutoHide() } label: {
            HStack(spacing: 5) {
                Image(systemName: shortcut.icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(GpFont.semibold(11.5))
            }
            .foregroundColor(active ? p.onAccent : .white)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(active ? p.accent : Color.white.opacity(0.16))
            .clipShape(Capsule())
        }.buttonStyle(.plain)
    }

    private func handleShortcut(_ s: PlayerShortcut) {
        switch s {
        case .quality: showTracksSheet = true
        case .nightMode:
            store.nightModeEnabled.toggle()
            flashOverlay(icon: store.nightModeEnabled ? "moon.fill" : "moon", text: store.nightModeEnabled ? "Night Mode On" : "Night Mode Off")
        case .loop: engine.cycleLoop()
        case .speed, .audioDelay, .subDelay: showMoreSheet = true
        case .eq: showEqSheet = true
        case .aspect:
            let all = AspectPreset.allCases
            let nextIdx = ((all.firstIndex(of: engine.aspectPreset) ?? 0) + 1) % all.count
            engine.setAspect(all[nextIdx])
            flashOverlay(icon: "aspectratio", text: "Aspect: \(all[nextIdx].label)")
        case .snapshot: engine.takeSnapshot()
        case .sleep:
            let mins = engine.sleepRemainingSec == 0 ? 15 : (engine.sleepRemainingSec < 1800 ? 30 : 0)
            engine.setSleepTimer(minutes: mins)
            flashOverlay(icon: "moon.zzz", text: mins == 0 ? "Sleep Off" : "Sleep: \(mins)m")
        case .abRepeat:
            if engine.abStartMs == nil {
                engine.abStartMs = engine.currentTimeMs
                flashOverlay(icon: "repeat.circle", text: "A set: \(Formatters.duration(engine.currentTimeMs))")
            } else if engine.abEndMs == nil {
                engine.abEndMs = max(engine.abStartMs! + 1000, engine.currentTimeMs)
                flashOverlay(icon: "repeat.circle.fill", text: "A–B Loop Active")
            } else {
                engine.abStartMs = nil; engine.abEndMs = nil
                flashOverlay(icon: "repeat.circle", text: "A–B Cleared")
            }
        case .deinterlace:
            let modes = DeinterlaceMode.allCases
            let next = modes[((modes.firstIndex(of: store.deinterlaceMode) ?? 0) + 1) % modes.count]
            store.deinterlaceMode = next
            engine.setDeinterlace(next)
            flashOverlay(icon: "line.3.horizontal.decrease", text: "Deinterlace: \(next.label)")
        case .boost:
            let next = engine.volumeBoostPercent >= 200 ? 100 : engine.volumeBoostPercent + 25
            engine.setVolumeBoost(next)
            flashOverlay(icon: "speaker.wave.3.fill", text: "Boost: \(next)%")
        case .skipIntro:
            engine.seekBy(seconds: 85)
            flashOverlay(icon: "goforward.plus", text: "+85s Skip Intro")
        case .bookmark:
            if let id = engine.currentItem?.id {
                store.addBookmark(mediaId: id, positionMs: engine.currentTimeMs)
            }
        case .floatingPip:
            engine.startPip(store: store)
        }
    }

    private var unifiedDragGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                cancelHoldTo2x()
                let dx = value.translation.width
                let dy = value.translation.height
                if pinchScale > 1.05 {
                    panOffset = CGSize(width: lastPanOffset.width + dx, height: lastPanOffset.height + dy)
                    return
                }
                if gestureMode == .none {
                    if abs(dx) > abs(dy) && store.gestureSeekEnabled && engine.currentItem?.isLive != true {
                        gestureMode = .seek
                        dragStartMs = engine.currentTimeMs
                    } else if value.startLocation.x < UIScreen.main.bounds.width * 0.45 && store.gestureBrightnessEnabled {
                        gestureMode = .brightness
                    } else if store.gestureVolumeEnabled {
                        gestureMode = .volume
                    }
                }
                switch gestureMode {
                case .seek:
                    let start = dragStartMs ?? engine.currentTimeMs
                    let deltaMs = Int64(dx * 220)
                    let target = max(0, engine.durationMs > 0 ? min(engine.durationMs, start + deltaMs) : start + deltaMs)
                    pendingSeekMs = target
                    let sign = deltaMs >= 0 ? "+" : ""
                    gestureIcon = deltaMs >= 0 ? "goforward" : "gobackward"
                    gestureOverlay = "\(Formatters.duration(target)) (\(sign)\(deltaMs / 1000)s)"
                case .brightness:
                    let next = max(0.05, min(1.0, brightnessValue - Double(dy / 300)))
                    UIScreen.main.brightness = next
                    gestureIcon = "sun.max.fill"
                    gestureOverlay = "Brightness \(Int(next * 100))%"
                case .volume:
                    let next = max(0, min(200, engine.volumeBoostPercent - Int(dy / 20)))
                    engine.setVolumeBoost(next)
                    gestureIcon = next > 100 ? "speaker.wave.3.fill" : "speaker.wave.2.fill"
                    gestureOverlay = "Volume \(next)%"
                case .none: break
                }
            }
            .onEnded { _ in
                if pinchScale > 1.05 { lastPanOffset = panOffset; return }
                if gestureMode == .seek, let target = pendingSeekMs { engine.seek(toMs: target) }
                brightnessValue = Double(UIScreen.main.brightness)
                gestureMode = .none; dragStartMs = nil; pendingSeekMs = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if gestureMode == .none { gestureOverlay = nil; gestureIcon = nil }
                }
            }
    }

    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                cancelHoldTo2x()
                pinchScale = max(1.0, min(4.0, lastPinchScale * value))
                gestureIcon = "plus.magnifyingglass"
                gestureOverlay = String(format: "Zoom %.1f×", pinchScale)
            }
            .onEnded { _ in
                lastPinchScale = pinchScale
                if pinchScale <= 1.05 {
                    withAnimation { pinchScale = 1.0; lastPinchScale = 1.0; panOffset = .zero; lastPanOffset = .zero }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { gestureOverlay = nil; gestureIcon = nil }
            }
    }

    private func startPlayback(ignoreResume: Bool, confirmedResumeMs: Int64? = nil) {
        guard let item = store.activeVideoItem else { return }
        if !ignoreResume, confirmedResumeMs == nil, !item.isLive,
           let saved = store.watchPositions[item.id], saved.positionMs > 10_000 {
            if store.resumeMode == .ask {
                resumeCandidateMs = saved.positionMs
                showResumePrompt = true
                return
            } else if store.resumeMode == .yes {
                startPlayback(ignoreResume: false, confirmedResumeMs: saved.positionMs)
                return
            }
        }
        engine.loadItem(item: item, queue: store.activeVideoQueue, store: store, resumeMs: confirmedResumeMs ?? 0)
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && engine.isPlaying {
                await MainActor.run { withAnimation(.easeInOut(duration: 0.25)) { showControls = false } }
            }
        }
    }

    private func flashOverlay(icon: String, text: String) {
        gestureIcon = icon; gestureOverlay = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            if gestureOverlay == text { gestureOverlay = nil; gestureIcon = nil }
        }
    }

    // MARK: - Rich Pro Player Sheets
    private var moreControlsSheet: some View {
        NavigationStack {
            List {
                Section("Speed") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0], id: \.self) { r in
                                GpPillChip(title: String(format: "%.2g×", r), selected: abs(engine.playbackRate - r) < 0.05) {
                                    engine.setRate(r)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section("Playback") {
                    Picker("Loop Mode", selection: $engine.loopMode) {
                        ForEach(LoopMode.allCases) { m in Text(m.label).tag(m) }
                    }
                    Picker("Aspect Ratio", selection: Binding(get: { engine.aspectPreset }, set: { engine.setAspect($0) })) {
                        ForEach(AspectPreset.allCases) { a in Text(a.label).tag(a) }
                    }
                    Button { showMoreSheet = false; showEqSheet = true } label: {
                        Label("10-Band Equalizer", systemImage: "slider.vertical.3")
                    }
                    Button {
                        if let id = engine.currentItem?.id {
                            store.addBookmark(mediaId: id, positionMs: engine.currentTimeMs)
                        }
                    } label: {
                        Label("Bookmark Current Timestamp", systemImage: "bookmark.fill")
                    }
                }
                Section("Audio & Brightness") {
                    VStack(alignment: .leading) {
                        HStack {
                            Label("Brightness", systemImage: "sun.max.fill").font(GpFont.medium(13.5))
                            Spacer()
                            Text("\(Int(brightnessValue * 100))%").font(GpFont.semibold(12.5))
                        }
                        Slider(value: $brightnessValue, in: 0.05...1.0)
                            .onChange(of: brightnessValue) { UIScreen.main.brightness = $0 }.tint(p.accent)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Label("Volume / Boost", systemImage: "speaker.wave.3.fill").font(GpFont.medium(13.5))
                            Spacer()
                            Text("\(engine.volumeBoostPercent)%").font(GpFont.semibold(12.5))
                                .foregroundColor(engine.volumeBoostPercent > 100 ? p.warning : p.textPrimary)
                        }
                        Slider(value: Binding(get: { Double(engine.volumeBoostPercent) }, set: { engine.setVolumeBoost(Int($0)) }), in: 0...200, step: 5)
                            .tint(engine.volumeBoostPercent > 100 ? p.warning : p.accent)
                    }
                }
                Section("Night Mode & Screen Dim") {
                    Toggle(isOn: $store.nightModeEnabled) {
                        Label("Night Mode (Warm Filter)", systemImage: "moon.fill")
                            .font(GpFont.medium(13.5))
                    }
                    .tint(Color(hex: 0xFFB020))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Label("Screen Dimmer", systemImage: "circle.lefthalf.filled").font(GpFont.medium(13.5))
                            Spacer()
                            Text("\(Int(store.screenDimLevel * 100))%").font(GpFont.semibold(12.5))
                                .foregroundColor(store.screenDimLevel > 0.01 ? p.accent : p.textSecondary)
                        }
                        Slider(value: $store.screenDimLevel, in: 0...0.75, step: 0.05)
                            .tint(p.accent)
                    }
                    if store.nightModeEnabled {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Label("Warmth", systemImage: "flame.fill").font(GpFont.medium(13.5))
                                Spacer()
                                Text("\(Int(store.nightModeWarmth * 100))%").font(GpFont.semibold(12.5))
                                    .foregroundColor(Color(hex: 0xFFB020))
                            }
                            Slider(value: $store.nightModeWarmth, in: 0.05...0.45, step: 0.02)
                                .tint(Color(hex: 0xFFB020))
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            GpPillChip(title: "Off", selected: !store.nightModeEnabled && store.screenDimLevel < 0.02) {
                                store.nightModeEnabled = false; store.screenDimLevel = 0.0
                            }
                            GpPillChip(title: "Dim 30%", selected: !store.nightModeEnabled && abs(store.screenDimLevel - 0.30) < 0.03) {
                                store.nightModeEnabled = false; store.screenDimLevel = 0.30
                            }
                            GpPillChip(title: "Dim 50%", selected: !store.nightModeEnabled && abs(store.screenDimLevel - 0.50) < 0.03) {
                                store.nightModeEnabled = false; store.screenDimLevel = 0.50
                            }
                            GpPillChip(title: "Night Warm", selected: store.nightModeEnabled && store.screenDimLevel < 0.25) {
                                store.nightModeEnabled = true; store.nightModeWarmth = 0.24; store.screenDimLevel = 0.15
                            }
                            GpPillChip(title: "Ultra Dark", selected: store.nightModeEnabled && store.screenDimLevel >= 0.45) {
                                store.nightModeEnabled = true; store.nightModeWarmth = 0.32; store.screenDimLevel = 0.55
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                if !engine.qualityOptions.isEmpty {
                    Section("Stream Quality") {
                        ForEach(engine.qualityOptions) { opt in
                            Button { engine.selectQuality(opt) } label: {
                                HStack {
                                    Text(opt.label).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if engine.selectedQualityId == opt.id {
                                        Image(systemName: "checkmark").foregroundColor(p.accent)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("Video Adjustments") {
                    videoFilterSlider("Contrast", value: $engine.videoContrast, range: 0.5...2.0)
                    videoFilterSlider("Image Brightness", value: $engine.videoBrightness, range: 0.5...2.0)
                    videoFilterSlider("Saturation", value: $engine.videoSaturation, range: 0.0...3.0)
                    videoFilterSlider("Gamma", value: $engine.videoGamma, range: 0.5...2.5)
                    videoFilterSlider("Hue", value: $engine.videoHue, range: -180...180)
                    Button("Reset Video Adjustments") { engine.resetVideoAdjustments() }
                        .foregroundColor(p.accent)
                }
                Section("Sync Adjustments") {
                    Stepper("Audio Delay: \(engine.audioDelayMs) ms", value: Binding(get: { engine.audioDelayMs }, set: { engine.setAudioDelay($0) }), in: -5000...5000, step: 50)
                    Stepper("Subtitle Delay: \(engine.subtitleDelayMs) ms", value: Binding(get: { engine.subtitleDelayMs }, set: { engine.setSubtitleDelay($0) }), in: -5000...5000, step: 100)
                }
                Section("Sleep Timer & PiP") {
                    Button { showMoreSheet = false; engine.startPip(store: store) } label: {
                        Label("Enter Picture-in-Picture", systemImage: "pip.enter")
                    }
                    Button { showMoreSheet = false; engine.takeSnapshot() } label: {
                        Label("Save Frame Snapshot to Photos", systemImage: "camera")
                    }
                    HStack {
                        Label("Sleep Timer", systemImage: "moon.zzz")
                        Spacer()
                        Menu(engine.sleepAtEndOfMedia ? "End of Video" : (engine.sleepRemainingSec > 0 ? "\(engine.sleepRemainingSec / 60)m left" : "Off")) {
                            Button("Off") { engine.sleepAtEndOfMedia = false; engine.setSleepTimer(minutes: 0) }
                            Button("End of Current Video") { engine.setSleepTimer(minutes: 0); engine.sleepAtEndOfMedia = true }
                            Button("15 min") { engine.sleepAtEndOfMedia = false; engine.setSleepTimer(minutes: 15) }
                            Button("30 min") { engine.sleepAtEndOfMedia = false; engine.setSleepTimer(minutes: 30) }
                            Button("45 min") { engine.sleepAtEndOfMedia = false; engine.setSleepTimer(minutes: 45) }
                            Button("60 min") { engine.sleepAtEndOfMedia = false; engine.setSleepTimer(minutes: 60) }
                            Button("90 min") { engine.sleepAtEndOfMedia = false; engine.setSleepTimer(minutes: 90) }
                        }
                    }
                }
            }
            .navigationTitle("Player Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showMoreSheet = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func videoFilterSlider(_ label: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(GpFont.medium(13))
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue)).font(GpFont.medium(11.5)).foregroundColor(p.textSecondary)
            }
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0); engine.applyVideoAdjustments() }),
                   in: Double(range.lowerBound)...Double(range.upperBound))
                .tint(p.accent)
        }
    }

    private var tracksSheet: some View {
        NavigationStack {
            List {
                if !engine.qualityOptions.isEmpty {
                    Section("Video Quality (Highest Default)") {
                        ForEach(engine.qualityOptions) { opt in
                            Button { engine.selectQuality(opt) } label: {
                                HStack {
                                    Text(opt.label).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if engine.selectedQualityId == opt.id {
                                        Image(systemName: "checkmark").foregroundColor(p.accent)
                                    }
                                }
                            }
                        }
                    }
                }
                if !engine.videoTracks.isEmpty {
                    Section("Video Tracks") {
                        ForEach(engine.videoTracks) { t in
                            Button { engine.selectVideoTrack(t.id) } label: {
                                HStack {
                                    Text(t.name).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if engine.selectedVideoTrackId == t.id { Image(systemName: "checkmark").foregroundColor(p.accent) }
                                }
                            }
                        }
                    }
                }
                Section("Audio Tracks") {
                    if engine.audioTracks.isEmpty {
                        Text("No alternate audio tracks detected.").font(GpFont.regular(13)).foregroundColor(p.textSecondary)
                    } else {
                        ForEach(engine.audioTracks) { t in
                            Button { engine.selectAudioTrack(t.id) } label: {
                                HStack {
                                    Text(t.name).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if engine.selectedAudioTrackId == t.id { Image(systemName: "checkmark").foregroundColor(p.accent) }
                                }
                            }
                        }
                    }
                }
                Section("Subtitles") {
                    Button { engine.selectSubtitleTrack(-1) } label: {
                        HStack {
                            Text("Off").font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                            Spacer()
                            if engine.selectedSubtitleTrackId < 0 { Image(systemName: "checkmark").foregroundColor(p.accent) }
                        }
                    }
                    ForEach(engine.subtitleTracks) { t in
                        Button { engine.selectSubtitleTrack(t.id) } label: {
                            HStack {
                                Text(t.name).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                Spacer()
                                if engine.selectedSubtitleTrackId == t.id { Image(systemName: "checkmark").foregroundColor(p.accent) }
                            }
                        }
                    }
                    Button { showTracksSheet = false; showSubPicker = true } label: {
                        Label("Load External Subtitle (.srt / .vtt)", systemImage: "doc.badge.plus").font(GpFont.semibold(13.5))
                    }
                }
            }
            .navigationTitle("Quality, Audio & Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showTracksSheet = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                if let curId = engine.currentItem?.id {
                    let marks = store.bookmarksFor(mediaId: curId)
                    if !marks.isEmpty {
                        Section("Bookmarks") {
                            ForEach(marks) { bm in
                                Button {
                                    engine.seek(toMs: bm.positionMs)
                                    showQueueSheet = false
                                } label: {
                                    HStack {
                                        Image(systemName: "bookmark.fill").foregroundColor(p.accent)
                                        Text(bm.label).font(GpFont.medium(13.5)).foregroundColor(p.textPrimary)
                                        Spacer()
                                        Text(Formatters.duration(bm.positionMs)).font(GpFont.semibold(12)).foregroundColor(p.accent)
                                    }
                                }
                                .swipeActions {
                                    Button(role: .destructive) { store.removeBookmark(bm.id) } label: { Label("Delete", systemImage: "trash") }
                                }
                            }
                        }
                    }
                }
                Section("Up Next / Channels (\(engine.queue.count))") {
                    ForEach(Array(engine.queue.prefix(120).enumerated()), id: \.element.id) { idx, item in
                        Button { engine.playQueueIndex(idx, store: store); showQueueSheet = false } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(GpFont.semibold(13.5))
                                        .foregroundColor(idx == engine.currentIndex ? p.accent : p.textPrimary).lineLimit(1)
                                    Text(item.folderName).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                }
                                Spacer()
                                if idx == engine.currentIndex { Image(systemName: "waveform").foregroundColor(p.accent) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Queue & Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showQueueSheet = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var infoSheet: some View {
        NavigationStack {
            List {
                if let item = engine.currentItem {
                    Section("Stream Diagnostics") {
                        LabeledContent("Title", value: item.title)
                        LabeledContent("Engine", value: engine.streamSummary)
                        LabeledContent("Source", value: item.sourceType.label)
                        if engine.videoSize != .zero {
                            LabeledContent("Resolution", value: "\(Int(engine.videoSize.width))×\(Int(engine.videoSize.height))")
                        }
                        if item.sizeBytes > 0 { LabeledContent("Size", value: Formatters.fileSize(item.sizeBytes)) }
                        LabeledContent("Profile", value: store.playbackProfile.label)
                        LabeledContent("HW Acceleration", value: store.hwDecoding ? "Enabled" : "Software")
                    }
                    if let drm = item.drmInfo {
                        Section("Protection & Encryption") {
                            LabeledContent("Scheme", value: drm.scheme.displayName)
                            LabeledContent("On-Device Support", value: drm.isSupportedNativelyOnIOS ? "Supported" : "Unsupported by iOS")
                            Text(drm.iosNote).font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                        }
                    }
                }
            }
            .navigationTitle("Stream Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showInfoSheet = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var customiseShortcutsSheet: some View {
        NavigationStack {
            List {
                ForEach(PlayerShortcut.allCases) { s in
                    let isOn = store.shortcutOrder.contains(s)
                    Button {
                        if isOn { if store.shortcutOrder.count > 2 { store.shortcutOrder.removeAll { $0 == s } } }
                        else { store.shortcutOrder.append(s) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: s.icon).foregroundColor(p.accent).frame(width: 22)
                            Text(s.label).font(GpFont.medium(14.5)).foregroundColor(p.textPrimary)
                            Spacer()
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(isOn ? p.accent : p.textTertiary)
                        }
                    }
                }
            }
            .navigationTitle("Player Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showCustomiseSheet = false } } }
        }
        .presentationDetents([.medium])
    }
}
