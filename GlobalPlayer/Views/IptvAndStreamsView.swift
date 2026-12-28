import SwiftUI

struct IptvView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var selectedKind: ContentKind = .live
    @State private var selectedGroup = "All"
    @State private var filterQuery = ""
    @State private var displayLimit = 120
    @State private var showAddPlaylist = false
    @State private var showSearch = false
    @State private var isSyncing = false
    @State private var syncStatus: String? = nil
    @State private var selectedSeries: IptvChannel? = nil
    @State private var episodes: [XtreamEpisode] = []
    @State private var loadingEpisodes = false

    private var playlistChannels: [IptvChannel] {
        guard let pl = store.activePlaylist else { return [] }
        return store.cachedChannels.filter { $0.playlistId == pl.id && $0.kind == selectedKind }
    }

    private var groups: [String] {
        let g = Set(playlistChannels.map { $0.groupTitle }).sorted()
        return ["All"] + g
    }

    private var filtered: [IptvChannel] {
        var list = playlistChannels
        if selectedGroup != "All" {
            list = list.filter { $0.groupTitle == selectedGroup }
        }
        let q = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.groupTitle.localizedCaseInsensitiveContains(q) }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if store.playlists.isEmpty {
                    EmptyStateView(
                        icon: "tv",
                        title: "No IPTV Playlists Added",
                        subtitle: "Add an M3U/M3U8 playlist URL or Xtream Codes account to browse Live TV, Movies, and Series.",
                        actionTitle: "Add Playlist",
                        action: { showAddPlaylist = true }
                    )
                } else {
                    // Playlist switcher bar
                    HStack {
                        Menu {
                            ForEach(store.playlists) { pl in
                                Button {
                                    store.settings.activePlaylistId = pl.id
                                    selectedGroup = "All"
                                    displayLimit = 120
                                } label: {
                                    Label(pl.name, systemImage: store.activePlaylist?.id == pl.id ? "checkmark" : "tv")
                                }
                            }
                            Divider()
                            if let cur = store.activePlaylist {
                                Button("Sync Now", systemImage: "arrow.clockwise") { syncPlaylist(cur, kind: selectedKind) }
                                Button("Delete Playlist", systemImage: "trash", role: .destructive) { store.removePlaylist(cur) }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(store.activePlaylist?.name ?? "Playlist").font(GpFont.bold(14)).foregroundColor(p.textPrimary)
                                Image(systemName: "chevron.down").font(.caption).foregroundColor(p.accent)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(p.surfaceHigh)
                            .clipShape(Capsule())
                        }
                        Spacer()
                        if isSyncing {
                            ProgressView().tint(p.accent)
                        } else {
                            Text("\(filtered.count) items").font(GpFont.medium(12)).foregroundColor(p.textSecondary)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 6)

                    Picker("Kind", selection: $selectedKind) {
                        Text("Live TV").tag(ContentKind.live)
                        Text("Movies").tag(ContentKind.movie)
                        Text("Series").tag(ContentKind.series)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .onChange(of: selectedKind) { newKind in
                        selectedGroup = "All"
                        displayLimit = 120
                        if let pl = store.activePlaylist, pl.type == .xtream, playlistChannels.isEmpty {
                            syncPlaylist(pl, kind: newKind)
                        }
                    }

                    // Instant local filter
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundColor(p.textSecondary)
                        TextField("Filter \(selectedKind.rawValue)…", text: $filterQuery).font(GpFont.regular(13.5))
                        if !filterQuery.isEmpty {
                            Button { filterQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(p.textSecondary) }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(p.surfaceHigh)
                    .clipShape(Capsule())
                    .padding(.horizontal)

                    // Group chips
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(groups.prefix(40), id: \.self) { g in
                                Button {
                                    selectedGroup = g
                                    displayLimit = 120
                                } label: {
                                    Text(g).font(GpFont.semibold(12))
                                        .padding(.horizontal, 12).padding(.vertical, 5)
                                        .background(selectedGroup == g ? p.accent : p.surfaceHigh)
                                        .foregroundColor(selectedGroup == g ? p.onAccent : p.textPrimary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }

                    if let status = syncStatus {
                        Text(status).font(GpFont.medium(11.5)).foregroundColor(p.textSecondary).padding(.bottom, 4)
                    }

                    if filtered.isEmpty && !isSyncing {
                        EmptyStateView(
                            icon: "tray",
                            title: "No \(selectedKind.rawValue) cached",
                            subtitle: "Tap Sync to load items from this playlist.",
                            actionTitle: "Sync Now",
                            action: { if let pl = store.activePlaylist { syncPlaylist(pl, kind: selectedKind) } }
                        )
                    } else {
                        List {
                            let visible = Array(filtered.prefix(displayLimit))
                            ForEach(visible) { ch in
                                Button {
                                    if ch.kind == .series, let pl = store.activePlaylist, let sid = ch.seriesId {
                                        selectedSeries = ch
                                        loadEpisodes(playlist: pl, seriesId: sid)
                                    } else {
                                        playChannel(ch)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 8).fill(p.surfaceHigh).frame(width: 44, height: 44)
                                            Image(systemName: ch.kind == .live ? "tv" : (ch.kind == .movie ? "film" : "square.stack"))
                                                .foregroundColor(p.accent)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ch.name).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text(ch.groupTitle).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                        }
                                        Spacer()
                                        if ch.kind == .live { BadgePill(text: "LIVE", color: p.liveRed) }
                                    }
                                }
                            }
                            if filtered.count > displayLimit {
                                Button("Load More (\(filtered.count - displayLimit) remaining)") {
                                    displayLimit += 120
                                }
                                .font(GpFont.semibold(13))
                                .foregroundColor(p.accent)
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .padding(.bottom, 90)
                    }
                }
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Live TV")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                    if let cur = store.activePlaylist {
                        Button { syncPlaylist(cur, kind: selectedKind) } label: { Image(systemName: "arrow.clockwise") }
                    }
                    Button { showAddPlaylist = true } label: { Image(systemName: "plus.circle") }
                }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .iptv, engine: engine) }
            .sheet(isPresented: $showAddPlaylist) { AddPlaylistSheet { pl in
                store.playlists.append(pl)
                store.settings.activePlaylistId = pl.id
                syncPlaylist(pl, kind: .live)
            } }
            .sheet(item: $selectedSeries) { series in
                NavigationStack {
                    List {
                        if loadingEpisodes {
                            HStack { ProgressView(); Text("Loading episodes…") }
                        } else if episodes.isEmpty {
                            Text("No episodes returned for this series.").foregroundColor(p.textSecondary)
                        } else {
                            ForEach(episodes) { ep in
                                Button {
                                    selectedSeries = nil
                                    let media = MediaItemModel(
                                        id: ep.id, urlString: ep.streamUrl,
                                        title: "\(series.name) · S\(ep.season)E\(ep.episodeNum) \(ep.title)",
                                        subtitle: series.groupTitle, folderName: series.name,
                                        fileExtension: ep.containerExtension, durationSec: 0, sizeBytes: 0,
                                        width: 0, height: 0, dateAdded: Date(), isMusic: false, artworkURL: series.logoUrl
                                    )
                                    engine.playQueue([media], startIndex: 0)
                                    store.presentVideoPlayer = true
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text("S\(ep.season) E\(ep.episodeNum) · \(ep.title)").font(GpFont.semibold(14))
                                        Text(ep.containerExtension.uppercased()).font(.caption).foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle(series.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { selectedSeries = nil } } }
                }
            }
        }
    }

    private func playChannel(_ ch: IptvChannel) {
        var headers: [String: String] = [:]
        if !ch.userAgent.isEmpty { headers["User-Agent"] = ch.userAgent }
        if !ch.referer.isEmpty { headers["Referer"] = ch.referer }
        let media = MediaItemModel(
            id: ch.id, urlString: ch.streamUrl, title: ch.name,
            subtitle: ch.groupTitle, folderName: ch.groupTitle,
            fileExtension: ch.containerExtension ?? "m3u8", durationSec: 0, sizeBytes: 0,
            width: 0, height: 0, dateAdded: Date(), isMusic: false,
            artworkURL: ch.logoUrl, customHeaders: headers, isLive: ch.kind == .live
        )
        engine.playQueue([media], startIndex: 0)
        store.presentVideoPlayer = true
    }

    private func syncPlaylist(_ pl: IptvPlaylist, kind: ContentKind) {
        isSyncing = true
        syncStatus = "Syncing \(pl.name)…"
        Task {
            let session = store.makeURLSession()
            do {
                switch pl.type {
                case .m3uUrl:
                    guard let url = URL(string: pl.url) else { throw URLError(.badURL) }
                    let (data, _) = try await session.data(from: url)
                    let text = String(data: data, encoding: .utf8) ?? ""
                    let parsed = M3uParser.parse(content: text, playlistId: pl.id)
                    await MainActor.run {
                        store.replaceChannels(for: pl.id, kind: nil, with: parsed)
                        syncStatus = "Synced \(parsed.count) items"
                        isSyncing = false
                    }
                case .xtream:
                    let client = XtreamClient(session: session)
                    let items = try await client.fetchChannels(playlist: pl, kind: kind)
                    await MainActor.run {
                        store.replaceChannels(for: pl.id, kind: kind, with: items)
                        syncStatus = "Synced \(items.count) \(kind.rawValue) items"
                        isSyncing = false
                    }
                }
            } catch {
                await MainActor.run {
                    syncStatus = "Sync failed: \(error.localizedDescription)"
                    isSyncing = false
                }
            }
        }
    }

    private func loadEpisodes(playlist: IptvPlaylist, seriesId: String) {
        loadingEpisodes = true
        episodes = []
        Task {
            let client = XtreamClient(session: store.makeURLSession())
            let list = (try? await client.fetchSeriesEpisodes(playlist: playlist, seriesId: seriesId)) ?? []
            await MainActor.run {
                episodes = list
                loadingEpisodes = false
            }
        }
    }
}

private struct AddPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type: PlaylistType = .m3uUrl
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    let onAdd: (IptvPlaylist) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $type) {
                    ForEach(PlaylistType.allCases) { t in Text(t.label).tag(t) }
                }.pickerStyle(.segmented)
                TextField("Playlist Name", text: $name)
                TextField(type == .m3uUrl ? "M3U / M3U8 URL" : "Server URL (http://host:port)", text: $url)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                if type == .xtream {
                    TextField("Username", text: $username).textInputAutocapitalization(.never)
                    SecureField("Password", text: $password)
                }
            }
            .navigationTitle("Add Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(IptvPlaylist(
                            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Playlist" : name.trimmingCharacters(in: .whitespaces),
                            type: type,
                            url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                            username: username.trimmingCharacters(in: .whitespaces),
                            password: password
                        ))
                        dismiss()
                    }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct StreamsView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var urlText = ""
    @State private var titleText = ""
    @State private var userAgent = ""
    @State private var referer = ""
    @State private var isLive = false
    @State private var showSearch = false

    var body: some View {
        NavigationStack {
            List {
                Section("Play Network Stream") {
                    TextField("https://example.com/stream.m3u8", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("Title (optional)", text: $titleText)
                    TextField("User-Agent (optional)", text: $userAgent).textInputAutocapitalization(.never)
                    TextField("Referer (optional)", text: $referer).textInputAutocapitalization(.never)
                    Toggle("Live stream", isOn: $isLive).tint(p.accent)
                    HStack(spacing: 12) {
                        Button("Play Now") { playInput(save: false) }
                            .buttonStyle(.borderedProminent)
                            .tint(p.accent)
                            .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Save & Play") { playInput(save: true) }
                            .buttonStyle(.bordered)
                            .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section("Saved Streams (\(store.savedStreams.count))") {
                    if store.savedStreams.isEmpty {
                        Text("Saved HTTP, HLS, MP4 & live stream URLs appear here.")
                            .font(GpFont.regular(13)).foregroundColor(p.textSecondary)
                    } else {
                        ForEach(store.savedStreams) { st in
                            Button {
                                let media = MediaItemModel(
                                    id: st.id.uuidString, urlString: st.url, title: st.title,
                                    subtitle: "Stream", folderName: "Streams", fileExtension: "m3u8",
                                    durationSec: 0, sizeBytes: 0, width: 0, height: 0,
                                    dateAdded: st.createdAt, isMusic: false, artworkURL: nil,
                                    customHeaders: st.headers, isLive: st.isLive
                                )
                                engine.playQueue([media], startIndex: 0)
                                store.presentVideoPlayer = true
                            } label: {
                                HStack {
                                    Image(systemName: "link").foregroundColor(p.accent)
                                    VStack(alignment: .leading) {
                                        Text(st.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                        Text(st.url).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                    }
                                    Spacer()
                                    if st.isLive { BadgePill(text: "LIVE", color: p.liveRed) }
                                }
                            }
                        }
                        .onDelete { offsets in store.savedStreams.remove(atOffsets: offsets) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Streams")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .streams, engine: engine) }
        }
    }

    private func playInput(save: Bool) {
        let u = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty else { return }
        let t = titleText.trimmingCharacters(in: .whitespaces).isEmpty ? "Network Stream" : titleText.trimmingCharacters(in: .whitespaces)
        var headers: [String: String] = [:]
        if !userAgent.trimmingCharacters(in: .whitespaces).isEmpty { headers["User-Agent"] = userAgent.trimmingCharacters(in: .whitespaces) }
        if !referer.trimmingCharacters(in: .whitespaces).isEmpty { headers["Referer"] = referer.trimmingCharacters(in: .whitespaces) }
        if save {
            store.savedStreams.insert(SavedStream(title: t, url: u, userAgent: userAgent, referer: referer, headers: headers, isLive: isLive), at: 0)
        }
        let media = MediaItemModel(
            id: u, urlString: u, title: t, subtitle: "Stream", folderName: "Streams",
            fileExtension: "m3u8", durationSec: 0, sizeBytes: 0, width: 0, height: 0,
            dateAdded: Date(), isMusic: false, artworkURL: nil, customHeaders: headers, isLive: isLive
        )
        engine.playQueue([media], startIndex: 0)
        store.presentVideoPlayer = true
    }
}
