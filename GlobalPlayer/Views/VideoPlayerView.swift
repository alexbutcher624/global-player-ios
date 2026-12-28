import SwiftUI
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers
import UIKit

struct VLCVideoDrawableView: UIViewRepresentable {
    let engine: MediaPlayerEngine

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        engine.attachVLCDrawable(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        engine.attachVLCDrawable(uiView)
    }
}

final class AVPlayerContainerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct AVVideoSurfaceView: UIViewRepresentable {
    let engine: MediaPlayerEngine
    let zoomMode: ZoomMode

    func makeUIView(context: Context) -> AVPlayerContainerView {
        let v = AVPlayerContainerView()
        v.backgroundColor = .black
        engine.attachAVPlayerLayer(v.playerLayer)
        applyGravity(v.playerLayer)
        return v
    }

    func updateUIView(_ uiView: AVPlayerContainerView, context: Context) {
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
    @State private var isFastForwarding2x = false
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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Video Rendering Layer (scaled & panned; subtitles stay OUTSIDE!)
            Group {
                if engine.activeBackend == .vlc {
                    VLCVideoDrawableView(engine: engine)
                } else {
                    AVVideoSurfaceView(engine: engine, zoomMode: zoomMode)
                }
            }
            .scaleEffect(pinchScale)
            .offset(panOffset)
            .ignoresSafeArea()

            // Pinned External Subtitles (NEVER move offscreen during zoom/pan!)
            if !engine.activeSubtitleText.isEmpty {
                VStack {
                    Spacer()
                    Text(engine.activeSubtitleText)
                        .font(GpFont.semibold(store.subtitleFontSize))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(store.subtitleBgOpacity))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.horizontal, 24)
                        .padding(.bottom, showControls ? 116 : 36)
                }
                .allowsHitTesting(false)
                .ignoresSafeArea(edges: .bottom)
            }

            // Unified Gesture Capture Surface
            if !isLocked {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture(count: 2) {
                        engine.togglePlayPause()
                        flashOverlay(icon: engine.isPlaying ? "play.fill" : "pause.fill", text: engine.isPlaying ? "Play" : "Pause")
                        scheduleAutoHide()
                    }
                    .onTapGesture(count: 1) {
                        withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                        if showControls { scheduleAutoHide() }
                    }
                    .onLongPressGesture(minimumDuration: 0.45, pressing: { pressing in
                        guard store.longPress2xEnabled else { return }
                        if pressing {
                            isFastForwarding2x = true
                            engine.setRate(2.0)
                            flashOverlay(icon: "forward.fill", text: "2.0× Speed")
                        } else if isFastForwarding2x {
                            isFastForwarding2x = false
                            engine.setRate(store.defaultSpeed)
                        }
                    }, perform: {})
                    .simultaneousGesture(unifiedDragGesture)
                    .simultaneousGesture(pinchGesture)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation { showControls.toggle() }
                    }
            }

            // Buffering Spinner
            if engine.isBuffering && engine.errorMessage == nil {
                VStack(spacing: 10) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.25)
                    Text(engine.statusNote ?? "Buffering…")
                        .font(GpFont.medium(12.5))
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding(18)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .allowsHitTesting(false)
            }

            // Live Gesture HUD
            if let text = gestureOverlay {
                VStack(spacing: 8) {
                    if let icon = gestureIcon {
                        Image(systemName: icon)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    Text(text)
                        .font(GpFont.bold(15))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.68))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .allowsHitTesting(false)
            }

            // Error Card with Honest DRM / Retry
            if let err = engine.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(p.warning)
                    Text("Stream Unavailable")
                        .font(GpFont.bold(17))
                        .foregroundColor(.white)
                    Text(err)
                        .font(GpFont.regular(13))
                        .foregroundColor(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button {
                            let nextBackend: ActiveBackend = engine.activeBackend == .vlc ? .avplayer : .vlc
                            engine.switchBackend(to: nextBackend, store: store)
                        } label: {
                            Text("Try \(engine.activeBackend == .vlc ? "AVPlayer" : "VLC")")
                                .font(GpFont.semibold(13))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.white.opacity(0.18))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            startPlayback(ignoreResume: true)
                        } label: {
                            Text("Retry")
                                .font(GpFont.semibold(13))
                                .foregroundColor(.black)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(.white)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(22)
                .background(Color(hex: 0x121215).opacity(0.95))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(24)
            }

            // Controls Overlay
            if showControls {
                if isLocked {
                    VStack {
                        HStack {
                            Button {
                                isLocked = false
                                scheduleAutoHide()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.fill")
                                    Text("Unlock")
                                        .font(GpFont.semibold(13))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        .padding(18)
                        Spacer()
                    }
                } else {
                    controlsOverlay
                        .transition(.opacity)
                }
            }
        }
        .statusBarHidden(!showControls)
        .onAppear {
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
            hideTask?.cancel()
            if !engine.isPipActive {
                engine.pause()
            }
        }
        .alert("Resume Playback?", isPresented: $showResumePrompt) {
            Button("Resume at \(Formatters.duration(resumeCandidateMs))") {
                startPlayback(ignoreResume: false, confirmedResumeMs: resumeCandidateMs)
            }
            Button("Start Over") {
                startPlayback(ignoreResume: true)
            }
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

    // MARK: - Controls Overlay
    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            // Top Gradient Bar
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Button {
                        engine.pause()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.currentItem?.title ?? store.activeVideoItem?.title ?? "Player")
                            .font(GpFont.bold(15.5))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(engine.activeBackend == .vlc ? "VLC · FFmpeg" : "AVPlayer · HW")
                                .font(GpFont.semibold(10.5))
                                .foregroundColor(.white.opacity(0.85))
                            if let drm = engine.drmDiagnostic, let badge = drm.scheme.badge {
                                BadgePill(text: badge, color: drm.isSupportedNativelyOnIOS ? p.success : p.warning, textColor: .black)
                            }
                            if engine.volumeBoostPercent > 100 {
                                BadgePill(text: "\(engine.volumeBoostPercent)%", color: p.warning, textColor: .black)
                            }
                        }
                    }

                    Spacer()

                    // Live Engine Switcher Pill (zero heavy border)
                    Menu {
                        Button {
                            engine.switchBackend(to: .vlc, store: store)
                        } label: {
                            Label("VLC / FFmpeg", systemImage: engine.activeBackend == .vlc ? "checkmark" : "cpu")
                        }
                        Button {
                            engine.switchBackend(to: .avplayer, store: store)
                        } label: {
                            Label("AVPlayer (PiP)", systemImage: engine.activeBackend == .avplayer ? "checkmark" : "pip")
                        }
                    } label: {
                        Text(engine.activeBackend == .vlc ? "VLC" : "AV")
                            .font(GpFont.bold(11.5))
                            .foregroundColor(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.18))
                            .clipShape(Capsule())
                    }

                    Button {
                        showTracksSheet = true
                    } label: {
                        Image(systemName: "captions.bubble")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.16))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showInfoSheet = true
                    } label: {
                        Image(systemName: "info")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.16))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }

                // Customizable Shortcut Pills under title (borderless translucent!)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.shortcutOrder) { shortcut in
                            shortcutPill(shortcut)
                        }
                        Button {
                            showCustomiseSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "slider.horizontal.3")
                                Text("Customise")
                            }
                            .font(GpFont.semibold(11.5))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(
                LinearGradient(colors: [Color.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )

            Spacer()

            // Center Playback Cluster
            HStack(spacing: 34) {
                Button {
                    engine.seekBy(seconds: -store.seekStepSeconds)
                    flashOverlay(icon: "gobackward.\(store.seekStepSeconds)", text: "-\(store.seekStepSeconds)s")
                    scheduleAutoHide()
                } label: {
                    Image(systemName: "gobackward.\(store.seekStepSeconds)")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)

                Button {
                    engine.togglePlayPause()
                    scheduleAutoHide()
                } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 68, height: 68)
                        .background(p.accent.opacity(0.9))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button {
                    engine.seekBy(seconds: store.seekStepSeconds)
                    flashOverlay(icon: "goforward.\(store.seekStepSeconds)", text: "+\(store.seekStepSeconds)s")
                    scheduleAutoHide()
                } label: {
                    Image(systemName: "goforward.\(store.seekStepSeconds)")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            // Bottom Seek + Controls Bar
            VStack(spacing: 8) {
                if engine.currentItem?.isLive == true {
                    HStack {
                        HStack(spacing: 5) {
                            Circle().fill(p.liveRed).frame(width: 7, height: 7)
                            Text("LIVE")
                                .font(GpFont.bold(11.5))
                                .foregroundColor(.white)
                        }
                        Spacer()
                        Text(engine.currentItem?.folderName ?? "Live TV")
                            .font(GpFont.medium(11.5))
                            .foregroundColor(.white.opacity(0.75))
                    }
                } else {
                    HStack(spacing: 10) {
                        Text(Formatters.duration(engine.currentTimeMs))
                            .font(GpFont.semibold(12))
                            .foregroundColor(.white)
                            .monospacedDigit()
                        CinemaSeekBar(
                            currentMs: engine.currentTimeMs,
                            durationMs: engine.durationMs,
                            abStartMs: engine.abStartMs,
                            abEndMs: engine.abEndMs,
                            onSeek: { ms in
                                engine.seek(toMs: ms)
                                scheduleAutoHide()
                            }
                        )
                        Text(Formatters.duration(engine.durationMs))
                            .font(GpFont.semibold(12))
                            .foregroundColor(.white.opacity(0.8))
                            .monospacedDigit()
                    }
                }

                HStack(spacing: 16) {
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
                            withAnimation(.spring()) {
                                pinchScale = 1.0
                                lastPinchScale = 1.0
                                panOffset = .zero
                                lastPanOffset = .zero
                            }
                        } label: {
                            Text(String(format: "%.1f× Reset", pinchScale))
                                .font(GpFont.bold(11.5))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.18))
                                .clipShape(Capsule())
                        }.buttonStyle(.plain)
                    }

                    Button {
                        engine.startPip()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.system(size: 18))
                            .foregroundColor(engine.activeBackend == .avplayer ? .white : .white.opacity(0.45))
                    }.buttonStyle(.plain)

                    Button { showQueueSheet = true } label: {
                        Image(systemName: "list.bullet").font(.system(size: 18)).foregroundColor(.white)
                    }.buttonStyle(.plain)

                    Button { showMoreSheet = true } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 20)).foregroundColor(.white)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 16)
            .background(
                LinearGradient(colors: [.clear, Color.black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    @ViewBuilder
    private func shortcutPill(_ shortcut: PlayerShortcut) -> some View {
        let active: Bool = {
            switch shortcut {
            case .loop: return engine.loopMode != .off
            case .speed: return abs(engine.playbackRate - 1.0) > 0.05
            case .abRepeat: return engine.abStartMs != nil
            case .boost: return engine.volumeBoostPercent > 100
            case .sleep: return engine.sleepRemainingSec > 0
            default: return false
            }
        }()
        let title: String = {
            switch shortcut {
            case .loop: return engine.loopMode == .off ? "Loop" : engine.loopMode.label
            case .speed: return String(format: "%.2g×", engine.playbackRate)
            case .aspect: return engine.aspectPreset.label
            case .engine: return engine.activeBackend == .vlc ? "VLC" : "AV"
            case .boost: return "\(engine.volumeBoostPercent)%"
            case .sleep: return engine.sleepRemainingSec > 0 ? "\(engine.sleepRemainingSec / 60)m" : "Sleep"
            case .abRepeat:
                if engine.abStartMs != nil && engine.abEndMs != nil { return "A–B On" }
                if engine.abStartMs != nil { return "Set B" }
                return "A–B"
            default: return shortcut.label
            }
        }()
        Button {
            handleShortcut(shortcut)
            scheduleAutoHide()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: shortcut.icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(GpFont.semibold(11.5))
            }
            .foregroundColor(active ? p.onAccent : .white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(active ? p.accent : Color.white.opacity(0.16))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func handleShortcut(_ s: PlayerShortcut) {
        switch s {
        case .loop: engine.cycleLoop()
        case .speed: showMoreSheet = true
        case .eq: showEqSheet = true
        case .audioDelay: showMoreSheet = true
        case .subDelay: showMoreSheet = true
        case .aspect:
            let all = AspectPreset.allCases
            let nextIdx = ((all.firstIndex(of: engine.aspectPreset) ?? 0) + 1) % all.count
            engine.setAspect(all[nextIdx])
            flashOverlay(icon: "aspectratio", text: "Aspect: \(all[nextIdx].label)")
        case .engine:
            let next: ActiveBackend = engine.activeBackend == .vlc ? .avplayer : .vlc
            engine.switchBackend(to: next, store: store)
        case .snapshot:
            engine.takeSnapshot()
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
                engine.abStartMs = nil
                engine.abEndMs = nil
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
        }
    }

    // MARK: - Gestures
    private var unifiedDragGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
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
                case .none:
                    break
                }
            }
            .onEnded { _ in
                if pinchScale > 1.05 {
                    lastPanOffset = panOffset
                    return
                }
                if gestureMode == .seek, let target = pendingSeekMs {
                    engine.seek(toMs: target)
                }
                brightnessValue = Double(UIScreen.main.brightness)
                gestureMode = .none
                dragStartMs = nil
                pendingSeekMs = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if gestureMode == .none { gestureOverlay = nil; gestureIcon = nil }
                }
            }
    }

    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                pinchScale = max(1.0, min(4.0, lastPinchScale * value))
                gestureIcon = "plus.magnifyingglass"
                gestureOverlay = String(format: "Zoom %.1f×", pinchScale)
            }
            .onEnded { _ in
                lastPinchScale = pinchScale
                if pinchScale <= 1.05 {
                    withAnimation { pinchScale = 1.0; lastPinchScale = 1.0; panOffset = .zero; lastPanOffset = .zero }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    gestureOverlay = nil; gestureIcon = nil
                }
            }
    }

    // MARK: - Playback Start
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
        let resume = confirmedResumeMs ?? 0
        Task {
            guard let url = await store.resolvePlayableURL(for: item) else {
                engine.errorMessage = "Could not open this media file. Ensure Photos/Folder permissions are granted."
                return
            }
            engine.load(item: item, queue: store.activeVideoQueue, resolvedURL: url, preferredMode: store.engineMode, resumeMs: resume)
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && engine.isPlaying {
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.25)) { showControls = false }
                }
            }
        }
    }

    private func flashOverlay(icon: String, text: String) {
        gestureIcon = icon
        gestureOverlay = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            if gestureOverlay == text { gestureOverlay = nil; gestureIcon = nil }
        }
    }

    // MARK: - Sheets
    private var moreControlsSheet: some View {
        NavigationStack {
            List {
                Section("Playback") {
                    HStack {
                        Text("Speed").font(GpFont.medium(14))
                        Spacer()
                        Picker("", selection: Binding(get: { engine.playbackRate }, set: { engine.setRate($0) })) {
                            ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0], id: \.self) { r in
                                Text(String(format: "%.2g×", r)).tag(r)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    HStack {
                        Text("Loop Mode").font(GpFont.medium(14))
                        Spacer()
                        Picker("", selection: $engine.loopMode) {
                            ForEach(LoopMode.allCases) { m in Text(m.label).tag(m) }
                        }
                        .pickerStyle(.menu)
                    }
                    HStack {
                        Text("Aspect Ratio").font(GpFont.medium(14))
                        Spacer()
                        Picker("", selection: Binding(get: { engine.aspectPreset }, set: { engine.setAspect($0) })) {
                            ForEach(AspectPreset.allCases) { a in Text(a.label).tag(a) }
                        }
                        .pickerStyle(.menu)
                    }
                    Button {
                        showMoreSheet = false
                        showEqSheet = true
                    } label: {
                        Label("10-Band Equalizer", systemImage: "slider.vertical.3")
                            .font(GpFont.medium(14))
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
                            .onChange(of: brightnessValue) { UIScreen.main.brightness = $0 }
                            .tint(p.accent)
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

                Section("Sync Adjustments (VLC Engine)") {
                    Stepper("Audio Delay: \(engine.audioDelayMs) ms", value: Binding(
                        get: { engine.audioDelayMs },
                        set: { engine.setAudioDelay($0) }
                    ), in: -5000...5000, step: 50)
                    .font(GpFont.medium(13.5))
                    Stepper("Subtitle Delay: \(engine.subtitleDelayMs) ms", value: Binding(
                        get: { engine.subtitleDelayMs },
                        set: { engine.setSubtitleDelay($0) }
                    ), in: -5000...5000, step: 100)
                    .font(GpFont.medium(13.5))
                }

                Section("Picture-in-Picture & Tools") {
                    Button {
                        showMoreSheet = false
                        engine.startPip()
                    } label: {
                        Label("Enter Picture-in-Picture (AVPlayer)", systemImage: "pip.enter")
                    }
                    Button {
                        showMoreSheet = false
                        engine.takeSnapshot()
                    } label: {
                        Label("Save Frame Snapshot to Photos", systemImage: "camera")
                    }
                    HStack {
                        Label("Sleep Timer", systemImage: "moon.zzz")
                        Spacer()
                        Menu(engine.sleepRemainingSec > 0 ? "\(engine.sleepRemainingSec / 60)m left" : "Off") {
                            Button("Off") { engine.setSleepTimer(minutes: 0) }
                            Button("15 min") { engine.setSleepTimer(minutes: 15) }
                            Button("30 min") { engine.setSleepTimer(minutes: 30) }
                            Button("60 min") { engine.setSleepTimer(minutes: 60) }
                        }
                    }
                }
            }
            .navigationTitle("Player Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showMoreSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var tracksSheet: some View {
        NavigationStack {
            List {
                Section("Audio Tracks") {
                    if engine.audioTracks.isEmpty {
                        Text("No selectable audio tracks detected yet.").font(GpFont.regular(13)).foregroundColor(p.textSecondary)
                    } else {
                        ForEach(engine.audioTracks) { t in
                            Button {
                                engine.selectAudioTrack(t.id)
                            } label: {
                                HStack {
                                    Text(t.name).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if engine.selectedAudioTrackId == t.id {
                                        Image(systemName: "checkmark").foregroundColor(p.accent)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("Subtitles") {
                    Button {
                        engine.selectSubtitleTrack(-1)
                    } label: {
                        HStack {
                            Text("Off").font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                            Spacer()
                            if engine.selectedSubtitleTrackId < 0 { Image(systemName: "checkmark").foregroundColor(p.accent) }
                        }
                    }
                    ForEach(engine.subtitleTracks) { t in
                        Button {
                            engine.selectSubtitleTrack(t.id)
                        } label: {
                            HStack {
                                Text(t.name).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                Spacer()
                                if engine.selectedSubtitleTrackId == t.id { Image(systemName: "checkmark").foregroundColor(p.accent) }
                            }
                        }
                    }
                    Button {
                        showTracksSheet = false
                        showSubPicker = true
                    } label: {
                        Label("Load External Subtitle (.srt / .vtt)", systemImage: "doc.badge.plus")
                            .font(GpFont.semibold(13.5))
                    }
                }
                if !engine.videoTracks.isEmpty {
                    Section("Video Quality / Tracks") {
                        ForEach(engine.videoTracks) { t in
                            Button {
                                engine.selectVideoTrack(t.id)
                            } label: {
                                HStack {
                                    Text(t.name).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if engine.selectedVideoTrackId == t.id { Image(systemName: "checkmark").foregroundColor(p.accent) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Audio & Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showTracksSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(engine.queue.enumerated()), id: \.element.id) { idx, item in
                    Button {
                        engine.playQueueIndex(idx, store: store)
                        showQueueSheet = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(GpFont.semibold(13.5))
                                    .foregroundColor(idx == engine.currentIndex ? p.accent : p.textPrimary)
                                    .lineLimit(1)
                                Text(item.folderName)
                                    .font(GpFont.regular(11.5))
                                    .foregroundColor(p.textSecondary)
                            }
                            Spacer()
                            if idx == engine.currentIndex {
                                Image(systemName: "waveform").foregroundColor(p.accent)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Up Next (\(engine.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showQueueSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var infoSheet: some View {
        NavigationStack {
            List {
                if let item = engine.currentItem {
                    Section("Media") {
                        LabeledContent("Title", value: item.title)
                        LabeledContent("Source", value: item.sourceType.label)
                        LabeledContent("Engine", value: engine.activeBackend.rawValue)
                        if engine.videoSize != .zero {
                            LabeledContent("Resolution", value: "\(Int(engine.videoSize.width))×\(Int(engine.videoSize.height))")
                        }
                        if item.sizeBytes > 0 {
                            LabeledContent("Size", value: Formatters.fileSize(item.sizeBytes))
                        }
                        LabeledContent("HW Decoding", value: store.hwDecoding ? "Enabled" : "Software")
                    }
                    if let drm = item.drmInfo {
                        Section("DRM & Protection Diagnostics") {
                            LabeledContent("Scheme", value: drm.scheme.displayName)
                            LabeledContent("Native iOS Decrypt", value: drm.isSupportedNativelyOnIOS ? "Yes" : "Limited / Unsupported")
                            Text(drm.iosNote)
                                .font(GpFont.regular(12.5))
                                .foregroundColor(p.textSecondary)
                            if !drm.keyIdHex.isEmpty {
                                LabeledContent("Key ID", value: String(drm.keyIdHex.prefix(16)) + "…")
                            }
                        }
                    }
                    Section("PiP Compatibility") {
                        Text(engine.activeBackend == .avplayer
                             ? "Native Apple Picture-in-Picture is active for this AVPlayer stream."
                             : "Playing in built-in libVLC/FFmpeg engine. Background audio works continuously; switch Engine → AVPlayer for native iOS PiP on MP4/MOV/HLS streams.")
                            .font(GpFont.regular(12.5))
                            .foregroundColor(p.textSecondary)
                    }
                }
            }
            .navigationTitle("Stream & Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showInfoSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var customiseShortcutsSheet: some View {
        NavigationStack {
            List {
                ForEach(PlayerShortcut.allCases) { s in
                    let isOn = store.shortcutOrder.contains(s)
                    Button {
                        if isOn {
                            if store.shortcutOrder.count > 2 {
                                store.shortcutOrder.removeAll { $0 == s }
                            }
                        } else {
                            store.shortcutOrder.append(s)
                        }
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showCustomiseSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
