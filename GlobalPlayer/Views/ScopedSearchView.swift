import SwiftUI

struct ScopedSearchView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    let initialScope: SearchScope
    @State private var activeScope: SearchScope
    @State private var query = ""

    init(initialScope: SearchScope, engine: PlayerEngine) {
        self.initialScope = initialScope
        self._activeScope = State(initialValue: initialScope)
        self.engine = engine
    }

    private var includeVideos: Bool { activeScope == .all || activeScope == .videos }
    private var includeMusic: Bool { activeScope == .all || activeScope == .music }
    private var includeIptv: Bool { activeScope == .all || activeScope == .iptv }
    private var includeStreams: Bool { activeScope == .all || activeScope == .streams }

    private var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var videoMatches: [MediaItemModel] {
        guard includeVideos, !q.isEmpty else { return [] }
        return store.localVideos.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
                $0.folderName.localizedCaseInsensitiveContains(q) ||
                $0.fileExtension.localizedCaseInsensitiveContains(q)
        }
    }

    private var musicMatches: [MediaItemModel] {
        guard includeMusic, !q.isEmpty else { return [] }
        return store.localMusic.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
                $0.subtitle.localizedCaseInsensitiveContains(q) ||
                $0.folderName.localizedCaseInsensitiveContains(q)
        }
    }

    private var channelMatches: [IptvChannel] {
        guard includeIptv, !q.isEmpty else { return [] }
        return Array(store.cachedChannels.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.groupTitle.localizedCaseInsensitiveContains(q)
        }.prefix(120))
    }

    private var streamMatches: [SavedStream] {
        guard includeStreams, !q.isEmpty else { return [] }
        return store.savedStreams.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.url.localizedCaseInsensitiveContains(q)
        }
    }

    private var placeholder: String {
        switch activeScope {
        case .videos: return "Search local videos & folders…"
        case .music: return "Search local music…"
        case .iptv: return "Search playlist channels, movies & series…"
        case .streams: return "Search saved streams…"
        case .all: return "Search videos, music, playlists & streams…"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundColor(p.textSecondary)
                    TextField(placeholder, text: $query)
                        .font(GpFont.regular(14.5))
                        .submitLabel(.search)
                        .onSubmit { store.recordSearchQuery(query) }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(p.textSecondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(p.surfaceHigh)
                .clipShape(Capsule())
                .padding()

                if initialScope == .all {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SearchScope.allCases) { sc in
                                Button { activeScope = sc } label: {
                                    Text(sc.label)
                                        .font(GpFont.semibold(12.5))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 6)
                                        .background(activeScope == sc ? p.accent : p.surfaceHigh)
                                        .foregroundColor(activeScope == sc ? p.onAccent : p.textPrimary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                    }
                }

                List {
                    if q.isEmpty && !store.searchHistory.isEmpty {
                        Section("Recent Searches") {
                            ForEach(store.searchHistory, id: \.self) { hist in
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath").foregroundColor(p.textSecondary)
                                    Text(hist).font(GpFont.regular(14))
                                    Spacer()
                                    Button { store.deleteSearchQuery(hist) } label: {
                                        Image(systemName: "xmark").font(.caption).foregroundColor(p.textSecondary)
                                    }.buttonStyle(.plain)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { query = hist }
                            }
                        }
                    }

                    if !videoMatches.isEmpty {
                        Section("Local Videos (\(videoMatches.count))") {
                            ForEach(Array(videoMatches.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    store.recordSearchQuery(query)
                                    engine.playQueue(videoMatches, startIndex: idx)
                                    dismiss()
                                    store.presentVideoPlayer = true
                                } label: {
                                    HStack {
                                        Image(systemName: "film").foregroundColor(p.accent)
                                        VStack(alignment: .leading) {
                                            Text(item.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text("\(item.folderName) • \(item.fileExtension.uppercased()) • \(FormatUtils.fileSize(item.sizeBytes))")
                                                .font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !musicMatches.isEmpty {
                        Section("Music (\(musicMatches.count))") {
                            ForEach(Array(musicMatches.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    store.recordSearchQuery(query)
                                    engine.playQueue(musicMatches, startIndex: idx)
                                    dismiss()
                                    store.presentNowPlaying = true
                                } label: {
                                    HStack {
                                        Image(systemName: "music.note").foregroundColor(p.accent)
                                        VStack(alignment: .leading) {
                                            Text(item.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text(item.subtitle).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !channelMatches.isEmpty {
                        Section("Playlist Streams (\(channelMatches.count))") {
                            ForEach(channelMatches) { ch in
                                Button {
                                    store.recordSearchQuery(query)
                                    let media = MediaItemModel(
                                        id: ch.id, urlString: ch.streamUrl, title: ch.name,
                                        subtitle: ch.groupTitle, folderName: ch.groupTitle,
                                        fileExtension: "m3u8", durationSec: 0, sizeBytes: 0,
                                        width: 0, height: 0, dateAdded: Date(), isMusic: false,
                                        artworkURL: ch.logoUrl, isLive: ch.kind == .live
                                    )
                                    engine.playQueue([media], startIndex: 0)
                                    dismiss()
                                    store.presentVideoPlayer = true
                                } label: {
                                    HStack {
                                        Image(systemName: "tv").foregroundColor(p.accent)
                                        VStack(alignment: .leading) {
                                            Text(ch.name).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text("\(ch.kind.rawValue.uppercased()) • \(ch.groupTitle)").font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !streamMatches.isEmpty {
                        Section("Saved Streams (\(streamMatches.count))") {
                            ForEach(streamMatches) { st in
                                Button {
                                    store.recordSearchQuery(query)
                                    let media = MediaItemModel(
                                        id: st.id.uuidString, urlString: st.url, title: st.title,
                                        subtitle: "Stream", folderName: "Streams", fileExtension: "url",
                                        durationSec: 0, sizeBytes: 0, width: 0, height: 0,
                                        dateAdded: st.createdAt, isMusic: false, artworkURL: nil,
                                        customHeaders: st.headers, isLive: st.isLive
                                    )
                                    engine.playQueue([media], startIndex: 0)
                                    dismiss()
                                    store.presentVideoPlayer = true
                                } label: {
                                    HStack {
                                        Image(systemName: "link").foregroundColor(p.accent)
                                        VStack(alignment: .leading) {
                                            Text(st.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text(st.url).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !q.isEmpty && videoMatches.isEmpty && musicMatches.isEmpty && channelMatches.isEmpty && streamMatches.isEmpty {
                        ContentUnavailableFallback(title: "No Matches", message: "No \(activeScope.label.lowercased()) matched \"\(q)\".")
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle(activeScope == .all ? "Global Search" : "Search \(activeScope.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

private struct ContentUnavailableFallback: View {
    @Environment(\.gpPalette) private var p
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.title2).foregroundColor(p.textSecondary)
            Text(title).font(GpFont.bold(15)).foregroundColor(p.textPrimary)
            Text(message).font(GpFont.regular(13)).foregroundColor(p.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}
