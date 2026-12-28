import SwiftUI
import LocalAuthentication
import UniformTypeIdentifiers

struct CompressorView: View {
    @Environment(\.gpPalette) private var p
    @StateObject private var compressor = MediaCompressor()
    @State private var selectedURL: URL? = nil
    @State private var selectedSize: Int64 = 0
    @State private var preset: CompressionPreset = .balanced720
    @State private var showPicker = false
    @State private var showShare = false
    @State private var statusBanner: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button { showPicker = true } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12).fill(p.accent.opacity(0.16)).frame(width: 48, height: 48)
                            Image(systemName: "arrow.down.right.and.arrow.up.left").foregroundColor(p.accent)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(selectedURL?.lastPathComponent ?? "Choose Video or Audio File")
                                .font(GpFont.semibold(15)).foregroundColor(p.textPrimary).lineLimit(1)
                            Text(selectedSize > 0 ? FormatUtils.fileSize(selectedSize) : "Tap to select media from Files app")
                                .font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(p.textSecondary)
                    }
                    .padding()
                    .background(p.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(p.hairline, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Compression Preset").font(GpFont.bold(14)).foregroundColor(p.textPrimary)
                    ForEach(CompressionPreset.allCases) { pr in
                        Button { preset = pr } label: {
                            HStack {
                                Image(systemName: preset == pr ? "largecircle.fill.circle" : "circle")
                                    .foregroundColor(preset == pr ? p.accent : p.textSecondary)
                                Text(pr.rawValue).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                Spacer()
                                Text(pr.fileExtension.uppercased()).font(GpFont.bold(10.5)).foregroundColor(p.textSecondary)
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
                .padding()
                .background(p.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                if compressor.isCompressing {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Compressing…").font(GpFont.semibold(14))
                            Spacer()
                            Text("\(Int(compressor.progress * 100))%").font(GpFont.bold(14)).foregroundColor(p.accent)
                        }
                        ProgressView(value: compressor.progress).tint(p.accent)
                        Button("Cancel", role: .destructive) { compressor.cancel() }
                            .font(GpFont.semibold(13))
                    }
                    .padding()
                    .background(p.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    Button {
                        guard let url = selectedURL else { showPicker = true; return }
                        compressor.compress(inputURL: url, preset: preset)
                    } label: {
                        Text("Start Compression")
                            .font(GpFont.bold(15))
                            .foregroundColor(p.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(p.accent)
                            .clipShape(Capsule())
                    }
                }

                if let out = compressor.outputURL {
                    let saved = MediaCompressor.savingsPercent(original: selectedSize, compressed: compressor.outputSizeBytes)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Compression Complete").font(GpFont.bold(15)).foregroundColor(p.success)
                        Text("\(FormatUtils.fileSize(selectedSize)) → \(FormatUtils.fileSize(compressor.outputSizeBytes)) (\(saved >= 0 ? "-\(saved)%" : "+\(-saved)%"))")
                            .font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                        HStack(spacing: 12) {
                            if !preset.isAudioOnly {
                                Button("Save to Photos") {
                                    compressor.saveToPhotos(url: out) { ok in
                                        statusBanner = ok ? "Saved to Photos library." : "Could not save to Photos (check permission)."
                                    }
                                }.buttonStyle(.borderedProminent).tint(p.accent)
                            }
                            Button("Share") { showShare = true }.buttonStyle(.bordered)
                        }
                    }
                    .padding()
                    .background(p.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if let err = compressor.errorMessage {
                    Text(err).font(GpFont.medium(13)).foregroundColor(p.liveRed)
                }
                if let banner = statusBanner {
                    Text(banner).font(GpFont.medium(13)).foregroundColor(p.success)
                }
            }
            .padding()
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Video & Audio Compressor")
        .sheet(isPresented: $showPicker) {
            DocumentPicker(types: [.movie, .video, .audio, .mpeg4Movie, .quickTimeMovie]) { urls in
                guard let u = urls.first else { return }
                let secured = u.startAccessingSecurityScopedResource()
                defer { if secured { u.stopAccessingSecurityScopedResource() } }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: copy)
                if (try? FileManager.default.copyItem(at: u, to: copy)) != nil {
                    selectedURL = copy
                    let attrs = try? FileManager.default.attributesOfItem(atPath: copy.path)
                    selectedSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                }
            }
        }
        .sheet(isPresented: $showShare) {
            if let out = compressor.outputURL { ShareSheet(items: [out]) }
        }
    }
}

struct VaultView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var unlocked = false
    @State private var pinInput = ""
    @State private var authError: String? = nil
    @State private var showImporter = false

    var body: some View {
        Group {
            if unlocked {
                List {
                    if store.vaultItems.isEmpty {
                        Text("Private Vault is empty. Import sensitive videos or audio to store them inside the backup-excluded sandbox folder.")
                            .font(GpFont.regular(13.5)).foregroundColor(p.textSecondary)
                    } else {
                        ForEach(Array(store.vaultItems.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                engine.playQueue(store.vaultItems, startIndex: idx)
                                store.presentVideoPlayer = true
                            } label: {
                                HStack {
                                    Image(systemName: "lock.doc.fill").foregroundColor(p.accent)
                                    VStack(alignment: .leading) {
                                        Text(item.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                        Text(FormatUtils.fileSize(item.sizeBytes)).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            for i in offsets { store.deleteItem(store.vaultItems[i]) }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button { showImporter = true } label: { Image(systemName: "plus") }
                        Button("Lock") { unlocked = false }
                    }
                }
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 52))
                        .foregroundColor(p.accent)
                    Text(store.settings.vaultPinHash.isEmpty ? "Create Vault PIN" : "Unlock Private Vault")
                        .font(GpFont.bold(21)).foregroundColor(p.textPrimary)
                    SecureField("4–8 digit PIN", text: $pinInput)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    if let err = authError {
                        Text(err).font(GpFont.medium(12.5)).foregroundColor(p.liveRed)
                    }
                    Button(store.settings.vaultPinHash.isEmpty ? "Set PIN & Unlock" : "Unlock") {
                        let clean = pinInput.trimmingCharacters(in: .whitespaces)
                        if store.settings.vaultPinHash.isEmpty {
                            if clean.count >= 4 {
                                store.setVaultPin(clean)
                                unlocked = true
                                authError = nil
                            } else { authError = "Enter at least 4 digits." }
                        } else if store.verifyVaultPin(clean) {
                            unlocked = true
                            authError = nil
                        } else {
                            authError = "Incorrect PIN."
                        }
                        pinInput = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(p.accent)

                    if !store.settings.vaultPinHash.isEmpty && store.settings.vaultUseBiometrics {
                        Button { authenticateBiometrics() } label: {
                            Label("Unlock with Face ID / Touch ID", systemImage: "faceid")
                                .font(GpFont.semibold(13.5))
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(p.background.ignoresSafeArea())
        .navigationTitle("Private Vault")
        .sheet(isPresented: $showImporter) {
            DocumentPicker(types: [.movie, .video, .audio], allowsMultiple: true) { urls in
                for u in urls { _ = try? store.importFile(from: u, into: store.vaultDir) }
            }
        }
    }

    private func authenticateBiometrics() {
        let ctx = LAContext()
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Unlock Private Vault") { ok, _ in
                DispatchQueue.main.async {
                    if ok { unlocked = true } else { authError = "Authentication failed." }
                }
            }
        } else {
            authError = "Biometrics unavailable on this device."
        }
    }
}

struct MoreHubView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine
    @State private var showSearch = false

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    NavigationLink(destination: AboutView()) {
                        HStack(spacing: 14) {
                            GlobalPlayerLogoView(size: 52)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Global Player").font(GpFont.bold(19)).foregroundColor(p.textPrimary)
                                Text("v1.0.0 · iOS & iPadOS Studio Edition").font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundColor(p.textSecondary)
                        }
                        .padding()
                        .background(p.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(p.hairline, lineWidth: 1))
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Tools & Shortcuts").font(GpFont.bold(13.5)).foregroundColor(p.textSecondary)
                        LazyVGrid(columns: columns, spacing: 12) {
                            NavigationLink(destination: CompressorView()) { toolTile("Compressor", "arrow.down.right.and.arrow.up.left") }
                            NavigationLink(destination: VaultView(engine: engine)) { toolTile("Private Vault", "lock.shield") }
                            Button { store.showEqualizerSheet = true } label: { toolTile("Equalizer", "slider.vertical.3") }
                            Button { showSearch = true } label: { toolTile("Global Search", "magnifyingglass") }
                            NavigationLink(destination: SettingsView()) { toolTile("Settings", "gearshape") }
                            NavigationLink(destination: AboutView()) { toolTile("About", "info.circle") }
                        }
                    }
                    .padding()
                    .background(p.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(p.hairline, lineWidth: 1))

                    VStack(spacing: 0) {
                        NavigationLink(destination: SettingsView()) {
                            HStack(spacing: 12) {
                                Image(systemName: "gearshape.fill").foregroundColor(p.accent).frame(width: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Settings & Preferences").font(GpFont.semibold(14.5)).foregroundColor(p.textPrimary)
                                    Text("Themes, Auto-PiP, Proxy, Player, Audio & Subtitles").font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(p.textSecondary)
                            }.padding()
                        }
                        Divider().background(p.hairline)
                        NavigationLink(destination: AboutView()) {
                            HStack(spacing: 12) {
                                Image(systemName: "heart.fill").foregroundColor(p.accent).frame(width: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("About & Support Developer").font(GpFont.semibold(14.5)).foregroundColor(p.textPrimary)
                                    Text("Telegram @Gautamkumar718 & open-source support").font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(p.textSecondary)
                            }.padding()
                        }
                    }
                    .background(p.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(p.hairline, lineWidth: 1))
                }
                .padding()
                .padding(.bottom, 110)
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle("More")
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .all, engine: engine) }
        }
    }

    private func toolTile(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(p.accent.opacity(0.15))
                    .frame(width: 42, height: 42)
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(p.accent)
            }
            Text(title)
                .font(GpFont.medium(11.5))
                .foregroundColor(p.textPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(p.surfaceHigh)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(p.hairline, lineWidth: 0.8))
    }
}
