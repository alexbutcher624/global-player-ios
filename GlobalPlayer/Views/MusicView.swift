import SwiftUI
import UniformTypeIdentifiers

struct MusicView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var selectedTab = 0
    @State private var inlineQuery = ""
    @State private var showImporter = false
    @State private var showSearch = false

    private let tabs = ["Songs", "Artists", "Folders"]

    private var displayedSongs: [MediaItemModel] {
        let q = inlineQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return store.localMusic }
        return store.localMusic.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
                $0.subtitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Tab", selection: $selectedTab) {
                    ForEach(tabs.indices, id: \.self) { i in Text(tabs[i]).tag(i) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if store.localMusic.isEmpty {
                    EmptyStateView(
                        icon: "music.note.list",
                        title: "Your music library is empty",
                        subtitle: "Import MP3, M4A, AAC, FLAC, ALAC or WAV audio files from the Files app.",
                        actionTitle: "Import Audio",
                        action: { showImporter = true }
                    )
                } else {
                    if selectedTab == 0 {
                        HStack(spacing: 10) {
                            HStack {
                                Image(systemName: "magnifyingglass").foregroundColor(p.textSecondary)
                                TextField("Search songs…", text: $inlineQuery).font(GpFont.regular(14))
                                if !inlineQuery.isEmpty {
                                    Button { inlineQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(p.textSecondary) }
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(p.surfaceHigh)
                            .clipShape(Capsule())

                            Button {
                                guard !displayedSongs.isEmpty else { return }
                                engine.playQueue(displayedSongs.shuffled(), startIndex: 0)
                                store.presentNowPlaying = true
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(GpFont.semibold(13))
                                    .foregroundColor(p.onAccent)
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(p.accent)
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 6)

                        List {
                            ForEach(Array(displayedSongs.enumerated()), id: \.element.id) { idx, song in
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8).fill(p.accent.opacity(0.15)).frame(width: 44, height: 44)
                                        Image(systemName: "music.note").foregroundColor(p.accent)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                        Text("\(song.fileExtension.uppercased()) • \(FormatUtils.fileSize(song.sizeBytes))")
                                            .font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    engine.playQueue(displayedSongs, startIndex: idx)
                                    store.presentNowPlaying = true
                                }
                            }
                            .onDelete { offsets in
                                for idx in offsets { store.deleteItem(displayedSongs[idx]) }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .padding(.bottom, 90)
                    } else {
                        let grouped = Dictionary(grouping: store.localMusic, by: { selectedTab == 1 ? $0.subtitle : $0.folderName })
                        List(grouped.keys.sorted(), id: \.self) { key in
                            let groupItems = grouped[key] ?? []
                            Button {
                                engine.playQueue(groupItems, startIndex: 0)
                                store.presentNowPlaying = true
                            } label: {
                                HStack {
                                    Image(systemName: selectedTab == 1 ? "person.wave.2" : "folder").foregroundColor(p.accent)
                                    VStack(alignment: .leading) {
                                        Text(key).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                        Text("\(groupItems.count) tracks").font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Music")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                    Button { store.showEqualizerSheet = true } label: { Text("EQ").font(GpFont.bold(12.5)) }
                    Button { showImporter = true } label: { Image(systemName: "plus.circle") }
                }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .music, engine: engine) }
            .sheet(isPresented: $showImporter) {
                DocumentPicker(types: [.audio, .mp3, .mpeg4Audio, .wav], allowsMultiple: true) { urls in
                    for u in urls { _ = try? store.importFile(from: u, into: store.musicDir) }
                }
            }
        }
    }
}

struct NowPlayingView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var discRotation: Double = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: 0x27272A), Color(hex: 0x09090B)], center: .center, startRadius: 12, endRadius: 130))
                        .frame(width: 240, height: 240)
                        .overlay(Circle().stroke(p.accent.opacity(0.45), lineWidth: 2))
                    Circle()
                        .fill(p.accent.opacity(0.18))
                        .frame(width: 96, height: 96)
                    Image(systemName: "music.note")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundColor(p.accent)
                }
                .rotationEffect(.degrees(discRotation))
                .onAppear {
                    if engine.isPlaying {
                        withAnimation(.linear(duration: 10).repeatForever(autoreverses: false)) { discRotation = 360 }
                    }
                }

                VStack(spacing: 6) {
                    Text(engine.currentItem?.title ?? "Nothing Playing")
                        .font(GpFont.bold(21))
                        .foregroundColor(p.textPrimary)
                        .multilineTextAlignment(.center)
                    Text(engine.currentItem?.subtitle ?? "")
                        .font(GpFont.medium(14))
                        .foregroundColor(p.textSecondary)
                }
                .padding(.horizontal)

                VStack(spacing: 4) {
                    CinemaSeekBar(
                        progress: engine.durationSec > 0 ? engine.positionSec / engine.durationSec : 0,
                        buffered: engine.durationSec > 0 ? engine.bufferedSec / engine.durationSec : 0,
                        durationSec: engine.durationSec,
                        onSeek: { frac in engine.seek(to: frac * engine.durationSec) }
                    )
                    HStack {
                        Text(FormatUtils.duration(engine.positionSec)).font(GpFont.medium(12)).foregroundColor(p.textSecondary)
                        Spacer()
                        Text(FormatUtils.duration(engine.durationSec)).font(GpFont.medium(12)).foregroundColor(p.textSecondary)
                    }
                }
                .padding(.horizontal, 24)

                HStack(spacing: 32) {
                    Button { engine.cycleLoopMode() } label: {
                        Image(systemName: engine.loopMode == .one ? "repeat.1" : "repeat")
                            .font(.title3)
                            .foregroundColor(engine.loopMode == .off ? p.textSecondary : p.accent)
                    }
                    Button { engine.previous() } label: {
                        Image(systemName: "backward.fill").font(.title).foregroundColor(p.textPrimary)
                    }
                    Button { engine.togglePlayPause() } label: {
                        ZStack {
                            Circle().fill(p.accent).frame(width: 68, height: 68)
                            Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title).foregroundColor(p.onAccent)
                        }
                    }
                    Button { engine.next() } label: {
                        Image(systemName: "forward.fill").font(.title).foregroundColor(p.textPrimary)
                    }
                    Button { store.showEqualizerSheet = true } label: {
                        Image(systemName: "slider.vertical.3").font(.title3).foregroundColor(p.textSecondary)
                    }
                }

                Spacer()
            }
            .background(p.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").foregroundColor(p.textPrimary) }
                }
            }
        }
    }
}
