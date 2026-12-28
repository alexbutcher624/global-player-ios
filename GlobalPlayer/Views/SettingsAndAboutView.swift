import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @State private var query = ""
    @State private var showResetAlert = false
    @State private var proxyStatus: String? = nil

    private var q: String { query.trimmingCharacters(in: .whitespaces).lowercased() }
    private func matches(_ text: String) -> Bool { q.isEmpty || text.lowercased().contains(q) }

    var body: some View {
        List {
            if matches("appearance theme dark amoled light color swatch crimson gold emerald velvet") {
                Section("Appearance & Themes") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(ThemeMode.allCases) { mode in
                            let sel = store.settings.themeMode == mode
                            Button { store.settings.themeMode = mode } label: {
                                HStack {
                                    Text(mode.displayName).font(GpFont.semibold(13))
                                    Spacer()
                                    if sel { Image(systemName: "checkmark").foregroundColor(p.accent) }
                                }
                                .padding(12)
                                .background(mode == .amoled ? Color.black : (mode == .light ? Color(hex: 0xF3F4F6) : p.surfaceHigh))
                                .foregroundColor(mode == .light ? .black : .white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(sel ? p.accent : p.hairline, lineWidth: sel ? 2 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 10) {
                        ForEach(AccentSeed.allCases) { seed in
                            let sel = store.settings.accentSeed == seed
                            VStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(hex: seed.hex))
                                    .frame(height: 36)
                                    .overlay {
                                        if sel {
                                            Image(systemName: "checkmark")
                                                .font(.caption.bold())
                                                .foregroundColor((seed == .mono || seed == .gold || seed == .mint) ? .black : .white)
                                        }
                                    }
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(sel ? p.textPrimary : .clear, lineWidth: 2))
                                Text(seed.displayName).font(GpFont.regular(9.5)).foregroundColor(p.textPrimary).lineLimit(1)
                            }
                            .onTapGesture { store.settings.accentSeed = seed }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 10, trailing: 12))

                    Stepper("Grid Columns: \(store.settings.gridColumns)", value: $store.settings.gridColumns, in: 2...4)
                }
            }

            if matches("pip picture in picture minimize home stream background") {
                Section("Picture-in-Picture (PiP)") {
                    Toggle("Auto-PiP when minimizing", isOn: $store.settings.autoPipOnHome).tint(p.accent)
                    Toggle("Auto-PiP for live & network streams", isOn: $store.settings.autoPipForStreams).tint(p.accent)
                    Picker("PiP Aspect Ratio", selection: $store.settings.pipAspectRatio) {
                        ForEach(PipAspectRatio.allCases) { ar in Text(ar.label).tag(ar) }
                    }
                    Toggle("Show subtitles in PiP", isOn: $store.settings.pipShowSubtitles).tint(p.accent)
                    Toggle("Background audio fallback", isOn: $store.settings.autoBackgroundPlay).tint(p.accent)
                }
            }

            if matches("proxy socks socks5 http vpn network stream playlist") {
                Section("Proxy (HTTP / SOCKS5)") {
                    Picker("Proxy Type", selection: $store.settings.proxyType) {
                        ForEach(ProxyType.allCases) { pt in Text(pt.label).tag(pt) }
                    }.pickerStyle(.segmented)
                    if store.settings.proxyType != .off {
                        TextField("Proxy Host / IP", text: $store.settings.proxyHost).textInputAutocapitalization(.never)
                        HStack {
                            Text("Port")
                            Spacer()
                            TextField("8080", value: $store.settings.proxyPort, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        TextField("Username (optional)", text: $store.settings.proxyUsername).textInputAutocapitalization(.never)
                        SecureField("Password (optional)", text: $store.settings.proxyPassword)
                        Toggle("Bypass LAN / localhost", isOn: $store.settings.proxyBypassLan).tint(p.accent)
                        Button("Test Proxy Connection") { testProxy() }
                        if let st = proxyStatus { Text(st).font(GpFont.medium(12)).foregroundColor(p.textSecondary) }
                    }
                }
            }

            if matches("player orientation rotate quality loop resume zoom speed mirror hud") {
                Section("Player, Quality & Controls") {
                    Toggle("Auto-rotate by video aspect", isOn: $store.settings.autoRotateByAspect).tint(p.accent)
                    Toggle("Highest quality by default", isOn: $store.settings.defaultHighestQuality).tint(p.accent)
                    Picker("Resume Mode", selection: $store.settings.resumeMode) {
                        ForEach(ResumeMode.allCases) { rm in Text(rm.label).tag(rm) }
                    }
                    Picker("Default Aspect Ratio", selection: $store.settings.defaultZoomMode) {
                        ForEach(ZoomMode.allCases) { zm in Text(zm.label).tag(zm) }
                    }
                    Picker("Default Loop Mode", selection: $store.settings.defaultLoopMode) {
                        ForEach(LoopMode.allCases) { lm in Text(lm.label).tag(lm) }
                    }
                    Toggle("Show Prev / Next buttons", isOn: $store.settings.showPrevNextButtons).tint(p.accent)
                    Toggle("Show FF / RW buttons", isOn: $store.settings.showFfRwButtons).tint(p.accent)
                    Toggle("Show interface on startup", isOn: $store.settings.showInterfaceOnStartup).tint(p.accent)
                    Toggle("Show remaining time", isOn: $store.settings.showRemainingTime).tint(p.accent)
                    Toggle("Show clock in HUD", isOn: $store.settings.showClockAndBatteryInHud).tint(p.accent)
                    Toggle("Keep screen on", isOn: $store.settings.keepScreenOn).tint(p.accent)
                    Toggle("Mirror video horizontally", isOn: $store.settings.mirrorVideoHorizontal).tint(p.accent)
                    Toggle("Stats overlay", isOn: $store.settings.developerStatsOverlay).tint(p.accent)
                    Stepper("HUD auto-hide: \(store.settings.hudAutoHideSec) s", value: $store.settings.hudAutoHideSec, in: 2...10)
                    Stepper("Double-tap seek: \(store.settings.seekIncrementSec) s", value: $store.settings.seekIncrementSec, in: 5...60, step: 5)
                }
            }

            if matches("gestures swipe brightness volume seek pinch zoom long press swap") {
                Section("Gestures & Touch") {
                    Toggle("Horizontal swipe-to-seek", isOn: $store.settings.gestureSeekSwipe).tint(p.accent)
                    Toggle("Vertical brightness swipe", isOn: $store.settings.gestureBrightnessSwipe).tint(p.accent)
                    Toggle("Vertical volume swipe", isOn: $store.settings.gestureVolumeSwipe).tint(p.accent)
                    Toggle("Swap left & right gestures", isOn: $store.settings.swapLeftRightGestures).tint(p.accent)
                    Toggle("Pinch to zoom", isOn: $store.settings.gesturePinchZoom).tint(p.accent)
                    Toggle("Long-press speed boost", isOn: $store.settings.gestureLongPressSpeedEnabled).tint(p.accent)
                }
            }

            if matches("audio language subtitles font border bold opacity") {
                Section("Audio & Subtitles") {
                    TextField("Preferred Audio Language (e.g. en, hi)", text: $store.settings.preferredAudioLanguage).textInputAutocapitalization(.never)
                    TextField("Preferred Subtitle Language (e.g. en, hi)", text: $store.settings.preferredSubtitleLanguage).textInputAutocapitalization(.never)
                    Toggle("Bold subtitles", isOn: $store.settings.subtitleBold).tint(p.accent)
                    Toggle("Subtitle outline border", isOn: $store.settings.subtitleBorderEnabled).tint(p.accent)
                    HStack {
                        Text("Size: \(Int(store.settings.subtitleSizeSp)) pt")
                        Slider(value: Binding(get: { Double(store.settings.subtitleSizeSp) }, set: { store.settings.subtitleSizeSp = Float($0) }), in: 12...40).tint(p.accent)
                    }
                    HStack {
                        Text("Background: \(Int(store.settings.subtitleBgOpacity * 100))%")
                        Slider(value: Binding(get: { Double(store.settings.subtitleBgOpacity) }, set: { store.settings.subtitleBgOpacity = Float($0) }), in: 0...0.9).tint(p.accent)
                    }
                }
            }

            if matches("library list fab floating extension size path") {
                Section("Media Library & List") {
                    Toggle("Floating play-last button", isOn: $store.settings.showFloatingLastPlayedFab).tint(p.accent)
                    Toggle("Show file extension", isOn: $store.settings.showFieldExtension).tint(p.accent)
                    Toggle("Show file size", isOn: $store.settings.showFieldSize).tint(p.accent)
                    Toggle("Show folder path", isOn: $store.settings.showFieldPath).tint(p.accent)
                    Toggle("Clipboard link detection", isOn: $store.settings.clipboardLinkDetection).tint(p.accent)
                }
            }

            if matches("privacy incognito history vault reset about") {
                Section("Privacy & Maintenance") {
                    Toggle("Incognito mode", isOn: $store.settings.incognitoMode).tint(p.accent)
                    Toggle("Pause watch history", isOn: $store.settings.pauseWatchHistory).tint(p.accent)
                    Toggle("Face ID / Touch ID for Vault", isOn: $store.settings.vaultUseBiometrics).tint(p.accent)
                    Button("Clear Search History", role: .destructive) { store.searchHistory.removeAll() }
                    Button("Reset All Settings", role: .destructive) { showResetAlert = true }
                }
                Section {
                    NavigationLink(destination: AboutView()) {
                        Label("About Global Player v1.0.0", systemImage: "info.circle")
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search settings, PiP, proxy, themes…")
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .alert("Reset All Settings?", isPresented: $showResetAlert) {
            Button("Reset", role: .destructive) { store.resetSettings() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func testProxy() {
        proxyStatus = "Testing proxy…"
        Task {
            do {
                let session = store.makeURLSession()
                guard let url = URL(string: "https://api.ipify.org?format=text") else { return }
                let start = Date()
                let (data, _) = try await session.data(from: url)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let ip = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
                await MainActor.run { proxyStatus = "Connected · IP \(ip) · \(ms) ms" }
            } catch {
                await MainActor.run { proxyStatus = "Failed: \(error.localizedDescription)" }
            }
        }
    }
}

struct AboutView: View {
    @Environment(\.gpPalette) private var p
    private let telegramHandle = "Gautamkumar718"

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 12) {
                    GlobalPlayerLogoView(size: 82)
                    Text("Global Player")
                        .font(GpFont.extraBold(26)).foregroundColor(p.textPrimary)
                    Text("v1.0.0 · iOS & iPadOS Edition")
                        .font(GpFont.medium(13)).foregroundColor(p.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(p.surface)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(p.hairline, lineWidth: 1))

                // Developer credit & Contact
                VStack(alignment: .leading, spacing: 12) {
                    Text("Creator").font(GpFont.bold(12.5)).foregroundColor(p.accent)
                    Text("Developed by Gautam Jangid .")
                        .font(GpFont.bold(18)).foregroundColor(p.textPrimary)
                    Button { openTelegram() } label: {
                        Label("Contact Developer (@\(telegramHandle))", systemImage: "paperplane.fill")
                            .font(GpFont.semibold(14))
                            .foregroundColor(p.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(p.accent)
                            .clipShape(Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(p.surface)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(p.hairline, lineWidth: 1))

                // Open-source donation & support card
                VStack(alignment: .leading, spacing: 10) {
                    Text("Support Open-Source Development").font(GpFont.bold(16)).foregroundColor(p.textPrimary)
                    Text("Help keep Global Player open source and support future projects by donating to the developer via Telegram.")
                        .font(GpFont.regular(13.5)).foregroundColor(p.textSecondary)
                    Button { openTelegram() } label: {
                        Label("Donate via Telegram (@\(telegramHandle))", systemImage: "heart.fill")
                            .font(GpFont.semibold(14))
                            .foregroundColor(p.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(p.accent.opacity(0.14))
                            .clipShape(Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(p.surface)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(p.hairline, lineWidth: 1))

                // Compatibility & Legal notes
                VStack(alignment: .leading, spacing: 8) {
                    Text("Format Support & Legal").font(GpFont.bold(14)).foregroundColor(p.textPrimary)
                    Text("Native AVFoundation playback supports MP4, MOV, M4V, HLS (.m3u8), FairPlay DRM, AAC, ALAC, FLAC, MP3, WAV, and external SRT/WebVTT subtitles. Proprietary containers such as legacy WMV/AVI/MKV may require remuxing to MP4/MOV on iOS.")
                        .font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                    Divider().background(p.hairline)
                    Text("Global Player is a media player only and does not provide any content.")
                        .font(GpFont.medium(12.5)).foregroundColor(p.textPrimary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(p.surface)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(p.hairline, lineWidth: 1))
            }
            .padding()
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("About")
    }

    private func openTelegram() {
        if let tg = URL(string: "tg://resolve?domain=\(telegramHandle)"), UIApplication.shared.canOpenURL(tg) {
            UIApplication.shared.open(tg)
        } else if let web = URL(string: "https://t.me/\(telegramHandle)") {
            UIApplication.shared.open(web)
        }
    }
}
