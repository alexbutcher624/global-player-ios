import SwiftUI

struct SettingsView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var showEq = false

    private let modeCols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
    private let swatchCols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 7)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                sectionHeader("Appearance")
                LazyVGrid(columns: modeCols, spacing: 10) {
                    ForEach(ThemeMode.allCases) { m in
                        let selected = store.themeMode == m
                        Button { store.themeMode = m } label: {
                            HStack(spacing: 10) {
                                Image(systemName: m.icon)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(selected ? p.onAccent : p.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(m.displayName)
                                        .font(GpFont.bold(13))
                                        .foregroundColor(selected ? p.onAccent : p.textPrimary)
                                    Text(m.subtitle)
                                        .font(GpFont.regular(11))
                                        .foregroundColor(selected ? p.onAccent.opacity(0.85) : p.textSecondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(selected ? p.accent : p.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Studio Palette").font(GpFont.semibold(13.5)).foregroundColor(p.textPrimary)
                        Spacer()
                        Text(store.accentSeed.displayName).font(GpFont.semibold(12.5)).foregroundColor(p.accent)
                    }
                    LazyVGrid(columns: swatchCols, spacing: 10) {
                        ForEach(AccentSeed.allCases) { seed in
                            Button { store.accentSeed = seed } label: {
                                ZStack {
                                    Circle().fill(Color(hex: seed.hex)).frame(width: 34, height: 34)
                                    if store.accentSeed == seed {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundColor(seed == .mono || seed == .gold || seed == .mint ? .black : .white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .gpCard()

                // Global Engine Tuning (no raw VLC/AVPlayer switches!)
                sectionHeader("Global Engine")
                VStack(spacing: 12) {
                    Picker("Streaming Profile", selection: $store.playbackProfile) {
                        ForEach(PlaybackProfile.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(store.playbackProfile.detail)
                        .font(GpFont.regular(12))
                        .foregroundColor(p.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Divider().overlay(p.hairline)
                    Toggle("Hardware Acceleration", isOn: $store.hwDecoding).font(GpFont.medium(14))
                    Picker("Deinterlace", selection: $store.deinterlaceMode) {
                        ForEach(DeinterlaceMode.allCases) { d in Text(d.label).tag(d) }
                    }.font(GpFont.medium(14))
                    Stepper("Stream Buffer: \(store.networkCachingMs) ms", value: $store.networkCachingMs, in: 500...8000, step: 250)
                        .font(GpFont.medium(14))
                    Picker("Xtream Live Format", selection: $store.xtreamLiveExt) {
                        ForEach(XtreamLiveExt.allCases) { e in Text(e.label).tag(e) }
                    }.font(GpFont.medium(14))
                }
                .padding(14)
                .gpCard()

                sectionHeader("Auto-Detect Device Media")
                VStack(spacing: 12) {
                    Toggle("Scan Photo Library Videos", isOn: $store.autoScanPhotos)
                        .font(GpFont.medium(14))
                        .onChange(of: store.autoScanPhotos) { on in
                            if on { store.requestPhotosAndScan() } else { Task { await store.scanAllMediaSources() } }
                        }
                    Toggle("Scan Device Music Library", isOn: $store.autoScanMusicLibrary)
                        .font(GpFont.medium(14))
                        .onChange(of: store.autoScanMusicLibrary) { on in
                            if on { store.requestMusicLibraryAndScan() } else { Task { await store.scanAllMediaSources() } }
                        }
                    NavigationLink { LinkedFoldersView() } label: {
                        HStack {
                            Text("Manage Linked Folders (\(store.linkedFolders.count))")
                                .font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundColor(p.textTertiary)
                        }
                    }
                }
                .padding(14)
                .gpCard()

                sectionHeader("Player, PiP & Gestures")
                VStack(spacing: 12) {
                    Toggle("Auto Picture-in-Picture", isOn: $store.autoPipEnabled).font(GpFont.medium(14))
                    Toggle("Pin Subtitles Outside Zoom/Pan", isOn: $store.pinSubtitlesOutsideZoom).font(GpFont.medium(14))
                    Toggle("Background Audio Playback", isOn: $store.backgroundAudioEnabled).font(GpFont.medium(14))
                    Divider().overlay(p.hairline)
                    Toggle("Night Mode (Warm Filter)", isOn: $store.nightModeEnabled).font(GpFont.medium(14))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Screen Dimmer: \(Int(store.screenDimLevel * 100))%").font(GpFont.medium(13.5))
                        Slider(value: $store.screenDimLevel, in: 0...0.75, step: 0.05).tint(p.accent)
                    }
                    if store.nightModeEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Night Warmth: \(Int(store.nightModeWarmth * 100))%").font(GpFont.medium(13.5))
                            Slider(value: $store.nightModeWarmth, in: 0.05...0.45, step: 0.02).tint(Color(hex: 0xFFB020))
                        }
                    }
                    Divider().overlay(p.hairline)
                    Toggle("Swipe Left for Brightness", isOn: $store.gestureBrightnessEnabled).font(GpFont.medium(14))
                    Toggle("Swipe Right for Volume / Boost", isOn: $store.gestureVolumeEnabled).font(GpFont.medium(14))
                    Toggle("Horizontal Swipe to Seek", isOn: $store.gestureSeekEnabled).font(GpFont.medium(14))
                    Toggle("Double-Tap Left/Right to Seek", isOn: $store.doubleTapSeekEnabled).font(GpFont.medium(14))
                    Toggle("Hold (0.45s) for 2× Speed", isOn: $store.longPress2xEnabled).font(GpFont.medium(14))
                    Stepper("Seek Step: \(store.seekStepSeconds)s", value: $store.seekStepSeconds, in: 5...60, step: 5).font(GpFont.medium(14))
                    Picker("Resume Playback", selection: $store.resumeMode) {
                        ForEach(ResumeMode.allCases) { r in Text(r.label).tag(r) }
                    }
                    Picker("Default Loop", selection: $store.defaultLoopMode) {
                        ForEach(LoopMode.allCases) { l in Text(l.label).tag(l) }
                    }
                }
                .padding(14)
                .gpCard()

                sectionHeader("Audio & Subtitles")
                VStack(spacing: 12) {
                    Button { showEq = true } label: {
                        HStack {
                            Label("Open 10-Band Equalizer", systemImage: "slider.vertical.3")
                                .font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                            Spacer()
                            Text(store.eqPresetName).font(GpFont.medium(12.5)).foregroundColor(p.accent)
                        }
                    }
                    Divider().overlay(p.hairline)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Subtitle Size: \(Int(store.subtitleFontSize)) pt").font(GpFont.medium(13.5))
                        Slider(value: $store.subtitleFontSize, in: 12...30, step: 1).tint(p.accent)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Subtitle Background Opacity: \(Int(store.subtitleBgOpacity * 100))%").font(GpFont.medium(13.5))
                        Slider(value: $store.subtitleBgOpacity, in: 0...0.95, step: 0.05).tint(p.accent)
                    }
                    Picker("Subtitle Text Color", selection: $store.subtitleColorPreset) {
                        ForEach(SubtitleColorPreset.allCases) { c in Text(c.label).tag(c) }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Subtitle Bottom Margin: \(Int(store.subtitleBottomPadding)) pt").font(GpFont.medium(13.5))
                        Slider(value: $store.subtitleBottomPadding, in: 16...120, step: 4).tint(p.accent)
                    }
                }
                .padding(14)
                .gpCard()

                sectionHeader("Network Proxy")
                VStack(spacing: 10) {
                    Picker("Proxy Type", selection: $store.proxyType) {
                        ForEach(ProxyType.allCases) { pr in Text(pr.label).tag(pr) }
                    }
                    .pickerStyle(.segmented)
                    if store.proxyType != .off {
                        TextField("Host / IP", text: $store.proxyHost)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                        TextField("Port (e.g. 8080)", text: $store.proxyPort)
                            .keyboardType(.numberPad)
                            .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                        TextField("Username (optional)", text: $store.proxyUsername)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                        SecureField("Password (optional)", text: $store.proxyPassword)
                            .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(14)
                .gpCard()

                sectionHeader("Privacy")
                VStack(spacing: 12) {
                    Toggle("Face ID for Private Vault", isOn: $store.vaultFaceIdEnabled).font(GpFont.medium(14))
                    Button {
                        for scope in SearchScope.allCases { store.clearSearchHistory(scope: scope) }
                        store.showToast("Search history cleared")
                    } label: {
                        HStack {
                            Text("Clear All Search History").font(GpFont.medium(14)).foregroundColor(p.liveRed)
                            Spacer()
                        }
                    }
                }
                .padding(14)
                .gpCard()

                NavigationLink { AboutView() } label: {
                    HStack {
                        Text("About Global Player").font(GpFont.semibold(14.5)).foregroundColor(p.textPrimary)
                        Spacer()
                        Text("v\(AppConstants.appVersion)").font(GpFont.medium(13)).foregroundColor(p.textSecondary)
                        Image(systemName: "chevron.right").foregroundColor(p.textTertiary)
                    }
                    .padding(14)
                    .gpCard()
                }
                .buttonStyle(.plain)

                Spacer(minLength: 90)
            }
            .padding(16)
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .sheet(isPresented: $showEq) { EqualizerSheet() }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(GpFont.bold(11.5))
            .foregroundColor(p.textTertiary)
            .padding(.leading, 4)
            .padding(.top, 4)
    }
}

struct AboutView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                GlobalPlayerLogoView(size: 88)
                    .shadow(color: p.accent.opacity(0.32), radius: 18, y: 8)
                    .padding(.top, 12)

                VStack(spacing: 5) {
                    Text("Global Player").font(GpFont.extraBold(24)).foregroundColor(p.textPrimary)
                    Text("iOS & iPadOS · Version \(AppConstants.appVersion)").font(GpFont.medium(13)).foregroundColor(p.textSecondary)
                    Text(AppConstants.developerCredit).font(GpFont.bold(15)).foregroundColor(p.accent).padding(.top, 4)
                }

                VStack(spacing: 12) {
                    Text("Support Open-Source Development").font(GpFont.bold(15.5)).foregroundColor(p.textPrimary)
                    Text("Help keep Global Player free, fast, and open source! Donations and feedback directly support future updates and projects.")
                        .font(GpFont.regular(13)).foregroundColor(p.textSecondary).multilineTextAlignment(.center)
                    Button(action: openTelegram) {
                        HStack(spacing: 8) {
                            Image(systemName: "paperplane.fill")
                            Text("Contact Developer · \(AppConstants.telegramHandle)")
                        }
                        .font(GpFont.bold(14)).foregroundColor(p.onAccent)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(p.accent).clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(18)
                .gpCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Global Engine & Compatibility").font(GpFont.bold(14.5)).foregroundColor(p.textPrimary)
                    Text("• Unified Global Engine plays MKV, AVI, MPEG-TS, FLV, WMV, WebM, MP4, MOV, FLAC, Opus, DTS, AC3, RTSP, RTMP, MMS, UDP, SMB, FTP, SFTP, Xtream Codes, Stalker Portal (MAC), PLS, XSPF & M3U snippets automatically.")
                        .font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                    Text("• Built-in ClearKey DASH (.mpd) Decryptor: supports hex KID:KEY, KID:KEY:IV, Base64, W3C JSON keys, and remote ClearKey license URLs directly on-device via CommonCrypto AES-128 (cenc CTR & cbcs CBC).")
                        .font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                    Text("• Apple FairPlay HLS is hardware-supported. Widevine L1 & PlayReady require proprietary hardware CDMs/TEEs that Apple does not ship on iOS/iPadOS, so no iOS app can decrypt those.")
                        .font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .gpCard()

                Text(AppConstants.legalDisclaimer)
                    .font(GpFont.medium(12)).foregroundColor(p.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 30)
            }
            .padding(16)
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func openTelegram() {
        if let tg = URL(string: AppConstants.telegramDeepLink), UIApplication.shared.canOpenURL(tg) {
            openURL(tg)
        } else if let web = URL(string: AppConstants.telegramWebLink) {
            openURL(web)
        }
    }
}
