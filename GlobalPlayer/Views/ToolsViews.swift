import SwiftUI
import LocalAuthentication
import UniformTypeIdentifiers

// MARK: - More Tools Hub (Clean Borderless 3-Column iOS Grid)
struct ToolsHubView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var showEq = false

    private let cols = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    LazyVGrid(columns: cols, spacing: 12) {
                        NavigationLink { CompressorView() } label: {
                            toolTile(icon: "arrow.down.right.and.arrow.up.left", title: "Compressor", color: p.accent)
                        }.buttonStyle(.plain)

                        NavigationLink { VaultView() } label: {
                            toolTile(icon: "lock.shield.fill", title: "Vault", color: Color(hex: 0x818CF8))
                        }.buttonStyle(.plain)

                        Button { showEq = true } label: {
                            toolTile(icon: "slider.vertical.3", title: "Equalizer", color: Color(hex: 0x10B981))
                        }.buttonStyle(.plain)

                        NavigationLink { LinkedFoldersView() } label: {
                            toolTile(icon: "folder.badge.gearshape", title: "Folders", color: Color(hex: 0xF5B942))
                        }.buttonStyle(.plain)

                        NavigationLink { EpgView() } label: {
                            toolTile(icon: "calendar", title: "EPG Guide", color: Color(hex: 0x38BDF8))
                        }.buttonStyle(.plain)

                        NavigationLink { SettingsView() } label: {
                            toolTile(icon: "gearshape.fill", title: "Settings", color: Color(hex: 0xFB923C))
                        }.buttonStyle(.plain)
                    }

                    // Engine Summary Card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "sparkles.tv.fill").foregroundColor(p.accent)
                            Text("Global Engine")
                                .font(GpFont.bold(15))
                                .foregroundColor(p.textPrimary)
                        }
                        Text("Built-in unified playback engine decodes MKV, AVI, MPEG-TS, FLV, WMV, WebM, FLAC, Opus, DTS, AC3, RTSP, RTMP, SMB, FTP, SFTP, Xtream Codes, Stalker Portal (MAC), and ClearKey DASH (.mpd) streams automatically with multi-step recovery & Picture-in-Picture.")
                            .font(GpFont.regular(12.5))
                            .foregroundColor(p.textSecondary)
                    }
                    .padding(16)
                    .gpCard()

                    // About / Credit Card
                    NavigationLink { AboutView() } label: {
                        HStack(spacing: 14) {
                            GlobalPlayerLogoView(size: 46)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Global Player v\(AppConstants.appVersion)")
                                    .font(GpFont.bold(15))
                                    .foregroundColor(p.textPrimary)
                                Text(AppConstants.developerCredit)
                                    .font(GpFont.medium(12.5))
                                    .foregroundColor(p.textSecondary)
                            }
                            Spacer()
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
            .navigationTitle("More")
            .sheet(isPresented: $showEq) { EqualizerSheet() }
        }
    }

    private func toolTile(icon: String, title: String, color: Color) -> some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(color.opacity(0.16))
                    .frame(width: 48, height: 48)
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(color)
            }
            Text(title)
                .font(GpFont.semibold(12.5))
                .foregroundColor(p.textPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .gpCard(cornerRadius: 18)
    }
}

// MARK: - Video & Audio Compressor
struct CompressorView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @StateObject private var compressor = MediaCompressor()

    @State private var selectedPreset: CompressionPreset = .balanced720
    @State private var inputURL: URL? = nil
    @State private var inputName: String = ""
    @State private var inputSize: Int64 = 0
    @State private var showPicker = false
    @State private var showLibrarySheet = false
    @State private var shareURL: URL? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Source Media")
                        .font(GpFont.bold(15))
                        .foregroundColor(p.textPrimary)
                    if let url = inputURL {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(inputName.isEmpty ? url.lastPathComponent : inputName)
                                    .font(GpFont.semibold(14))
                                    .foregroundColor(p.textPrimary)
                                    .lineLimit(1)
                                Text(Formatters.fileSize(inputSize))
                                    .font(GpFont.regular(12))
                                    .foregroundColor(p.textSecondary)
                            }
                            Spacer()
                            Button("Change") { showLibrarySheet = true }
                                .font(GpFont.semibold(13))
                                .foregroundColor(p.accent)
                        }
                    } else {
                        HStack(spacing: 10) {
                            Button { showLibrarySheet = true } label: {
                                Text("From Library")
                                    .font(GpFont.semibold(13.5))
                                    .foregroundColor(p.onAccent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(p.accent)
                                    .clipShape(Capsule())
                            }.buttonStyle(.plain)
                            Button { showPicker = true } label: {
                                Text("Browse Files")
                                    .font(GpFont.semibold(13.5))
                                    .foregroundColor(p.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(p.surfaceHigh)
                                    .clipShape(Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
                .gpCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Compression Preset")
                        .font(GpFont.bold(15))
                        .foregroundColor(p.textPrimary)
                    ForEach(CompressionPreset.allCases) { preset in
                        Button {
                            selectedPreset = preset
                        } label: {
                            HStack {
                                Text(preset.rawValue)
                                    .font(GpFont.medium(14))
                                    .foregroundColor(p.textPrimary)
                                Spacer()
                                Image(systemName: selectedPreset == preset ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selectedPreset == preset ? p.accent : p.textTertiary)
                            }
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
                .gpCard()

                if compressor.isCompressing {
                    VStack(spacing: 10) {
                        ProgressView(value: Double(compressor.progress))
                            .tint(p.accent)
                        HStack {
                            Text("Compressing… \(Int(compressor.progress * 100))%")
                                .font(GpFont.semibold(13.5))
                                .foregroundColor(p.textPrimary)
                            Spacer()
                            Button("Cancel") { compressor.cancel() }
                                .font(GpFont.semibold(13))
                                .foregroundColor(p.liveRed)
                        }
                    }
                    .padding(16)
                    .gpCard()
                } else {
                    Button {
                        guard let u = inputURL else { return }
                        compressor.compress(inputURL: u, preset: selectedPreset)
                    } label: {
                        Text("Start Compression")
                            .font(GpFont.bold(15))
                            .foregroundColor(p.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(inputURL == nil ? p.textTertiary : p.accent)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(inputURL == nil)
                }

                if let err = compressor.errorMessage {
                    Text(err).font(GpFont.medium(13)).foregroundColor(p.liveRed).padding(12).gpCard()
                }

                if let out = compressor.outputURL {
                    let saved = MediaCompressor.savingsPercent(original: inputSize, compressed: compressor.outputSizeBytes)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Compressed Ready!")
                            .font(GpFont.bold(15.5))
                            .foregroundColor(p.success)
                        Text("\(Formatters.fileSize(compressor.outputSizeBytes)) (\(saved >= 0 ? "-\(saved)%" : "+\(-saved)%"))")
                            .font(GpFont.semibold(13.5))
                            .foregroundColor(p.textPrimary)
                        HStack(spacing: 10) {
                            if !selectedPreset.isAudioOnly {
                                Button {
                                    compressor.saveToPhotos(url: out) { ok in
                                        store.showToast(ok ? "Saved to Photos" : "Photo permission needed")
                                    }
                                } label: {
                                    Text("Save to Photos")
                                        .font(GpFont.semibold(13))
                                        .foregroundColor(p.onAccent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(p.accent)
                                        .clipShape(Capsule())
                                }.buttonStyle(.plain)
                            }
                            Button { shareURL = out } label: {
                                Text("Share")
                                    .font(GpFont.semibold(13))
                                    .foregroundColor(p.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(p.surfaceHigh)
                                    .clipShape(Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .gpCard()
                }
            }
            .padding(16)
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Compressor")
        .sheet(isPresented: $showPicker) {
            DocumentPicker(types: [.movie, .video, .audio], allowsMultipleSelection: false) { urls in
                guard let u = urls.first else { return }
                let scoped = u.startAccessingSecurityScopedResource()
                defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("comp_in_\(u.lastPathComponent)")
                try? FileManager.default.removeItem(at: copy)
                if (try? FileManager.default.copyItem(at: u, to: copy)) != nil {
                    inputURL = copy
                    inputName = u.lastPathComponent
                    inputSize = (try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)?.int64Value ?? 0
                }
            }
        }
        .sheet(isPresented: $showLibrarySheet) {
            NavigationStack {
                List(store.videos) { v in
                    Button {
                        showLibrarySheet = false
                        Task {
                            if let url = await store.resolvePlayableURL(for: v) {
                                inputURL = url
                                inputName = v.title
                                inputSize = v.sizeBytes > 0 ? v.sizeBytes : ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            VideoThumbnailView(item: v, width: 64, height: 38, cornerRadius: 7)
                            VStack(alignment: .leading) {
                                Text(v.title).font(GpFont.semibold(13.5)).foregroundColor(p.textPrimary).lineLimit(1)
                                Text(Formatters.fileSize(v.sizeBytes)).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                            }
                        }
                    }
                }
                .navigationTitle("Pick Video")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
    }
}

// MARK: - Private Vault (Face ID + SHA-256 PIN)
struct VaultView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var pinInput = ""
    @State private var errorText: String? = nil
    @State private var showImport = false

    var body: some View {
        ZStack {
            p.background.ignoresSafeArea()
            if store.vaultPinHash == nil {
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield.fill").font(.system(size: 46)).foregroundColor(p.accent)
                    Text("Set Private Vault PIN").font(GpFont.bold(20)).foregroundColor(p.textPrimary)
                    Text("Store private videos securely inside the app sandbox, locked with Face ID & SHA-256 PIN.")
                        .font(GpFont.regular(13)).foregroundColor(p.textSecondary).multilineTextAlignment(.center).padding(.horizontal, 28)
                    SecureField("4–6 digit PIN", text: $pinInput)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .font(GpFont.bold(20))
                        .padding(14)
                        .background(p.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .frame(width: 200)
                    Button {
                        guard pinInput.count >= 4 else { errorText = "Enter at least 4 digits."; return }
                        store.setVaultPin(pinInput)
                        pinInput = ""
                        errorText = nil
                    } label: {
                        Text("Create Vault")
                            .font(GpFont.bold(14.5))
                            .foregroundColor(p.onAccent)
                            .padding(.horizontal, 28).padding(.vertical, 12)
                            .background(p.accent).clipShape(Capsule())
                    }.buttonStyle(.plain)
                    if let errorText { Text(errorText).font(GpFont.medium(12.5)).foregroundColor(p.liveRed) }
                }
            } else if !store.vaultUnlocked {
                VStack(spacing: 16) {
                    Image(systemName: "lock.fill").font(.system(size: 42)).foregroundColor(p.accent)
                    Text("Vault Locked").font(GpFont.bold(20)).foregroundColor(p.textPrimary)
                    SecureField("Enter PIN", text: $pinInput)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .font(GpFont.bold(20))
                        .padding(14)
                        .background(p.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .frame(width: 200)
                    HStack(spacing: 12) {
                        Button {
                            if !store.verifyVaultPin(pinInput) { errorText = "Incorrect PIN." }
                            pinInput = ""
                        } label: {
                            Text("Unlock")
                                .font(GpFont.bold(14)).foregroundColor(p.onAccent)
                                .padding(.horizontal, 24).padding(.vertical, 11)
                                .background(p.accent).clipShape(Capsule())
                        }.buttonStyle(.plain)
                        if store.vaultFaceIdEnabled {
                            Button(action: unlockWithBiometrics) {
                                Image(systemName: "faceid").font(.system(size: 20))
                                    .foregroundColor(p.textPrimary)
                                    .frame(width: 44, height: 44)
                                    .background(p.surfaceHigh).clipShape(Circle())
                            }.buttonStyle(.plain)
                        }
                    }
                    if let errorText { Text(errorText).font(GpFont.medium(12.5)).foregroundColor(p.liveRed) }
                }
                .onAppear {
                    if store.vaultFaceIdEnabled { unlockWithBiometrics() }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if store.vaultItems.isEmpty {
                            EmptyStateView(
                                icon: "lock.open",
                                title: "Vault is Empty",
                                subtitle: "Import private videos or audio files into your encrypted sandbox folder.",
                                actionTitle: "Import Media",
                                action: { showImport = true }
                            )
                        } else {
                            ForEach(store.vaultItems) { item in
                                Button {
                                    store.openVideo(item, queue: store.vaultItems)
                                } label: {
                                    HStack(spacing: 12) {
                                        VideoThumbnailView(item: item, width: 88, height: 52, cornerRadius: 9)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text(Formatters.fileSize(item.sizeBytes)).font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(10)
                                    .gpCard()
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { store.deleteLocalMedia(item) } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button { showImport = true } label: { Image(systemName: "plus") }
                        Button { store.vaultUnlocked = false } label: { Image(systemName: "lock.fill") }
                    }
                }
            }
        }
        .navigationTitle("Private Vault")
        .sheet(isPresented: $showImport) {
            DocumentPicker(types: [.movie, .video, .audio], allowsMultipleSelection: true) { urls in
                store.importMediaFiles(urls: urls, intoVault: true)
            }
        }
    }

    private func unlockWithBiometrics() {
        let ctx = LAContext()
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Unlock your Private Vault") { ok, _ in
                DispatchQueue.main.async {
                    if ok { store.vaultUnlocked = true }
                }
            }
        }
    }
}

// MARK: - Linked Folders Manager (Persistent Security-Scoped Bookmarks)
struct LinkedFoldersView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @State private var showPicker = false

    var body: some View {
        List {
            Section {
                Text("Link folders from On My iPhone, iCloud Drive, or external drives. Linked folders are remembered securely and automatically rescanned every time you open Global Player.")
                    .font(GpFont.regular(12.5))
                    .foregroundColor(p.textSecondary)
            }
            Section("Linked Folders (\(store.linkedFolders.count))") {
                if store.linkedFolders.isEmpty {
                    Text("No linked folders yet.").font(GpFont.regular(13.5)).foregroundColor(p.textSecondary)
                } else {
                    ForEach(store.linkedFolders) { f in
                        HStack {
                            Image(systemName: "folder.fill").foregroundColor(p.accent)
                            Text(f.name).font(GpFont.semibold(14.5))
                            Spacer()
                            Button(role: .destructive) { store.removeLinkedFolder(f) } label: {
                                Image(systemName: "trash").foregroundColor(p.liveRed)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Button { showPicker = true } label: {
                    Label("Add Folder from Files App", systemImage: "folder.badge.plus")
                        .font(GpFont.semibold(14))
                }
            }
        }
        .navigationTitle("Linked Folders")
        .sheet(isPresented: $showPicker) {
            DocumentPicker(types: [.folder], allowsMultipleSelection: false) { urls in
                if let u = urls.first { store.addLinkedFolder(url: u) }
            }
        }
    }
}

// MARK: - XMLTV EPG Guide & Source Manager
struct EpgView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @State private var showAdd = false
    @State private var epgName = ""
    @State private var epgUrl = ""

    var body: some View {
        NavigationStack {
            List {
                if !store.epgSources.isEmpty {
                    Section("EPG Sources") {
                        ForEach(store.epgSources) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                Text(s.url).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                            }
                        }
                    }
                }
                Section("Programmes") {
                    if store.epgEntries.isEmpty {
                        Text("No EPG schedule loaded yet. Playlists with url-tvg load guides automatically, or tap + to add an XMLTV EPG URL.")
                            .font(GpFont.regular(13.5))
                            .foregroundColor(p.textSecondary)
                    } else {
                        ForEach(store.epgEntries.prefix(150)) { e in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(e.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                    Spacer()
                                    if e.isNow { BadgePill(text: "NOW", color: p.liveRed) }
                                }
                                Text("\(e.channelId) · \(Formatters.clock(e.start))–\(Formatters.clock(e.end))")
                                    .font(GpFont.medium(11.5)).foregroundColor(p.accent)
                                if e.isNow {
                                    ProgressView(value: e.progress).tint(p.accent)
                                }
                                if !e.description.isEmpty {
                                    Text(e.description).font(GpFont.regular(12)).foregroundColor(p.textSecondary).lineLimit(2)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .navigationTitle("EPG Guide")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .alert("Add XMLTV EPG URL", isPresented: $showAdd) {
                TextField("Name (optional)", text: $epgName)
                TextField("https://example.com/epg.xml", text: $epgUrl)
                Button("Cancel", role: .cancel) {}
                Button("Add") {
                    let n = epgName; let u = epgUrl
                    epgName = ""; epgUrl = ""
                    Task { await store.addAndFetchEpgSource(name: n, urlString: u) }
                }
            }
        }
    }
}
