import SwiftUI
import MediaPlayer
import UniformTypeIdentifiers

struct MusicView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    enum MusicTab: String, CaseIterable, Identifiable {
        case songs = "Songs"
        case albums = "Albums"
        case artists = "Artists"
        case folders = "Folders"
        var id: String { rawValue }
    }

    @State private var tab: MusicTab = .songs
    @State private var searchText = ""
    @State private var showImport = false
    @State private var showFolderPicker = false
    @State private var showEq = false

    private var filteredTracks: [MediaItemModel] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.musicTracks }
        return store.musicTracks.filter {
            $0.title.lowercased().contains(q) ||
            $0.artist.lowercased().contains(q) ||
            $0.album.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                p.background.ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        // Permission Banner if Apple Music / Local Media Library not requested
                        if store.musicAuthStatus == .notDetermined {
                            musicPermissionBanner
                        }

                        // Inline Search + Shuffle Pill
                        HStack(spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundColor(p.textTertiary)
                                TextField("Search songs…", text: $searchText)
                                    .font(GpFont.regular(14))
                                    .foregroundColor(p.textPrimary)
                                if !searchText.isEmpty {
                                    Button { searchText = "" } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundColor(p.textTertiary)
                                    }.buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(p.surface)
                            .clipShape(Capsule())

                            Button {
                                guard !filteredTracks.isEmpty else { return }
                                let shuffled = filteredTracks.shuffled()
                                playAudio(shuffled[0], queue: shuffled)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "shuffle")
                                    Text("Shuffle")
                                }
                                .font(GpFont.bold(12.5))
                                .foregroundColor(p.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9.5)
                                .background(p.accent)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)

                        // Clean Pill Tabs
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(MusicTab.allCases) { t in
                                    GpPillChip(title: t.rawValue, selected: tab == t) { tab = t }
                                }
                            }
                            .padding(.horizontal, 16)
                        }

                        if store.musicTracks.isEmpty {
                            EmptyStateView(
                                icon: "music.note.list",
                                title: "No Audio Tracks Yet",
                                subtitle: "Allow Music Library access to auto-detect local songs on your device, link a folder from Files, or import MP3/FLAC/WAV/OPUS files.",
                                actionTitle: store.musicAuthStatus == .denied ? "Link Folder" : "Scan Music",
                                action: {
                                    if store.musicAuthStatus == .denied { showFolderPicker = true }
                                    else { store.requestMusicLibraryAndScan() }
                                },
                                secondaryTitle: "Import Audio",
                                secondaryAction: { showImport = true }
                            )
                        } else {
                            switch tab {
                            case .songs: songsList
                            case .albums: groupedList(by: { $0.album.isEmpty ? "Unknown Album" : $0.album }, icon: "opticaldisc")
                            case .artists: groupedList(by: { $0.artist.isEmpty ? "Unknown Artist" : $0.artist }, icon: "music.mic")
                            case .folders: groupedList(by: { $0.folderName }, icon: "folder.fill")
                            }
                        }

                        Spacer(minLength: 96)
                    }
                    .padding(.top, 8)
                }
                .refreshable { await store.scanAllMediaSources() }
            }
            .navigationTitle("Music")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showEq = true } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(p.textPrimary)
                    }
                    Menu {
                        Button { showImport = true } label: { Label("Import Audio Files", systemImage: "plus.circle") }
                        Button { showFolderPicker = true } label: { Label("Link Folder", systemImage: "folder.badge.plus") }
                        Button { store.requestMusicLibraryAndScan() } label: { Label("Refresh Music Library", systemImage: "music.note") }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(p.textPrimary)
                    }
                }
            }
            .sheet(isPresented: $showImport) {
                DocumentPicker(types: [.audio, .data], allowsMultipleSelection: true) { urls in
                    store.importMediaFiles(urls: urls)
                }
            }
            .sheet(isPresented: $showFolderPicker) {
                DocumentPicker(types: [.folder], allowsMultipleSelection: false) { urls in
                    if let url = urls.first { store.addLinkedFolder(url: url) }
                }
            }
            .sheet(isPresented: $showEq) { EqualizerSheet() }
        }
    }

    private var musicPermissionBanner: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(p.accent.opacity(0.16)).frame(width: 42, height: 42)
                Image(systemName: "music.note")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(p.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-Detect Device Music")
                    .font(GpFont.bold(14))
                    .foregroundColor(p.textPrimary)
                Text("Automatically list local songs from your iPhone/iPad Music Library.")
                    .font(GpFont.regular(12))
                    .foregroundColor(p.textSecondary)
            }
            Spacer()
            Button {
                store.requestMusicLibraryAndScan()
            } label: {
                Text("Allow")
                    .font(GpFont.bold(12.5))
                    .foregroundColor(p.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(p.accent)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .gpCard()
        .padding(.horizontal, 16)
    }

    private var songsList: some View {
        VStack(spacing: 8) {
            ForEach(filteredTracks) { track in
                Button {
                    playAudio(track, queue: filteredTracks)
                } label: {
                    HStack(spacing: 12) {
                        MusicArtworkView(item: track, size: 48, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(GpFont.semibold(14))
                                .foregroundColor(engine.currentItem?.id == track.id ? p.accent : p.textPrimary)
                                .lineLimit(1)
                            HStack(spacing: 5) {
                                Text(track.artist.isEmpty ? track.folderName : track.artist)
                                    .font(GpFont.regular(12))
                                    .foregroundColor(p.textSecondary)
                                    .lineLimit(1)
                                if !track.codecLabel.isEmpty {
                                    Text("· \(track.codecLabel)")
                                        .font(GpFont.semibold(10.5))
                                        .foregroundColor(p.textTertiary)
                                }
                            }
                        }
                        Spacer()
                        if engine.currentItem?.id == track.id && engine.isPlaying {
                            Image(systemName: "waveform")
                                .foregroundColor(p.accent)
                        } else if track.durationMs > 0 {
                            Text(Formatters.duration(track.durationMs))
                                .font(GpFont.medium(11.5))
                                .foregroundColor(p.textTertiary)
                        }
                    }
                    .padding(10)
                    .gpCard()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private func groupedList(by key: (MediaItemModel) -> String, icon: String) -> some View {
        let grouped = Dictionary(grouping: filteredTracks, by: key).sorted { $0.key < $1.key }
        return VStack(spacing: 10) {
            ForEach(grouped, id: \.key) { name, tracks in
                Button {
                    if let first = tracks.first { playAudio(first, queue: tracks) }
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(p.accent.opacity(0.14))
                                .frame(width: 46, height: 46)
                            Image(systemName: icon)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(p.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(GpFont.semibold(14.5)).foregroundColor(p.textPrimary).lineLimit(1)
                            Text("\(tracks.count) track\(tracks.count == 1 ? "" : "s")").font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "play.fill").font(.system(size: 13)).foregroundColor(p.accent)
                    }
                    .padding(10)
                    .gpCard()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private func playAudio(_ item: MediaItemModel, queue: [MediaItemModel]) {
        store.lastPlayedMedia = item
        Task {
            guard let url = await store.resolvePlayableURL(for: item) else {
                store.showToast("Unable to open audio file.")
                return
            }
            engine.applySettings(store: store)
            engine.load(item: item, queue: queue, resolvedURL: url, preferredMode: store.engineMode)
            store.isShowingNowPlaying = true
        }
    }
}

// MARK: - Full Now Playing Sheet (Vinyl + Synced LRC Lyrics + Real EQ)
struct NowPlayingView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    @State private var spinAngle: Double = 0
    @State private var showEq = false
    @State private var showLyricsPicker = false
    @State private var lyricLines: [LyricLine] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer(minLength: 8)

                if let item = engine.currentItem {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(colors: [p.surfaceHigh, Color.black], center: .center, startRadius: 30, endRadius: 135)
                            )
                            .frame(width: 240, height: 240)
                            .shadow(color: p.accent.opacity(0.25), radius: 22, y: 10)
                        MusicArtworkView(item: item, size: 152, cornerRadius: 76)
                            .rotationEffect(.degrees(spinAngle))
                        Circle()
                            .fill(p.background)
                            .frame(width: 18, height: 18)
                    }
                    .onChange(of: engine.isPlaying) { playing in
                        if playing {
                            withAnimation(.linear(duration: 14).repeatForever(autoreverses: false)) {
                                spinAngle += 360
                            }
                        }
                    }
                    .onAppear {
                        if engine.isPlaying {
                            withAnimation(.linear(duration: 14).repeatForever(autoreverses: false)) {
                                spinAngle += 360
                            }
                        }
                    }

                    VStack(spacing: 4) {
                        Text(item.title)
                            .font(GpFont.bold(20))
                            .foregroundColor(p.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        Text(item.artist.isEmpty ? engine.activeBackend.rawValue : "\(item.artist) · \(item.album)")
                            .font(GpFont.medium(13.5))
                            .foregroundColor(p.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 24)
                }

                if !lyricLines.isEmpty {
                    let active = lyricLines.last(where: { $0.timeMs <= engine.currentTimeMs })?.text ?? lyricLines.first?.text ?? ""
                    Text(active)
                        .font(GpFont.semibold(14))
                        .foregroundColor(p.accent)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .lineLimit(2)
                }

                VStack(spacing: 6) {
                    CinemaSeekBar(currentMs: engine.currentTimeMs, durationMs: engine.durationMs) { ms in
                        engine.seek(toMs: ms)
                    }
                    HStack {
                        Text(Formatters.duration(engine.currentTimeMs)).font(GpFont.medium(11.5)).foregroundColor(p.textSecondary).monospacedDigit()
                        Spacer()
                        Text(Formatters.duration(engine.durationMs)).font(GpFont.medium(11.5)).foregroundColor(p.textSecondary).monospacedDigit()
                    }
                }
                .padding(.horizontal, 24)

                HStack(spacing: 28) {
                    Button { engine.cycleLoop() } label: {
                        Image(systemName: engine.loopMode.icon)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(engine.loopMode == .off ? p.textSecondary : p.accent)
                    }.buttonStyle(.plain)

                    Button { engine.playPrevious(store: store) } label: {
                        Image(systemName: "backward.fill").font(.system(size: 24)).foregroundColor(p.textPrimary)
                    }.buttonStyle(.plain)

                    Button { engine.togglePlayPause() } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundColor(p.onAccent)
                            .frame(width: 68, height: 68)
                            .background(p.accent)
                            .clipShape(Circle())
                    }.buttonStyle(.plain)

                    Button { engine.playNext(store: store) } label: {
                        Image(systemName: "forward.fill").font(.system(size: 24)).foregroundColor(p.textPrimary)
                    }.buttonStyle(.plain)

                    Button { showEq = true } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(p.textSecondary)
                    }.buttonStyle(.plain)
                }

                HStack(spacing: 12) {
                    GpPillChip(title: engine.activeBackend == .vlc ? "VLC · EQ" : "AVPlayer", icon: "cpu") {
                        engine.switchBackend(to: engine.activeBackend == .vlc ? .avplayer : .vlc, store: store)
                    }
                    GpPillChip(title: "Lyrics .lrc", icon: "quote.bubble") {
                        showLyricsPicker = true
                    }
                }
                Spacer(minLength: 16)
            }
            .background(p.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").font(.system(size: 16, weight: .bold)).foregroundColor(p.textPrimary)
                    }
                }
            }
            .sheet(isPresented: $showEq) { EqualizerSheet() }
            .sheet(isPresented: $showLyricsPicker) {
                DocumentPicker(types: [.plainText, .data], allowsMultipleSelection: false) { urls in
                    guard let u = urls.first else { return }
                    let scoped = u.startAccessingSecurityScopedResource()
                    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                    if let txt = try? String(contentsOf: u, encoding: .utf8) {
                        lyricLines = LyricsParser.parseLrc(txt)
                    }
                }
            }
        }
    }
}
