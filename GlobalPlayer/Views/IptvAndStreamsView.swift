import SwiftUI
import UniformTypeIdentifiers

// MARK: - IPTV Playlists View (VLC Engine + .ts/.m3u8 Fallback + DRM Badges)
struct IptvView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var selectedKind: IptvKind = .live
    @State private var selectedGroup: String = "All"
    @State private var favoritesOnly = false
    @State private var pageLimit = 120
    @State private var isLoading = false
    @State private var errorMsg: String? = nil
    @State private var showAddSheet = false
    @State private var showSearch = false
    @State private var showEpg = false
    @State private var selectedSeries: PlaylistItem? = nil
    @State private var showM3uFilePicker = false

    private var activeSource: IptvSource? {
        store.iptvSources.first { $0.id == store.activeIptvSourceId } ?? store.iptvSources.first
    }

    private var kindItems: [PlaylistItem] {
        var base = store.iptvItems.filter { $0.kind == selectedKind }
        if favoritesOnly { base = base.filter { store.iptvFavorites.contains($0.id) } }
        return base
    }

    private var groups: [String] {
        let unique = Set(kindItems.map { $0.group })
        return ["All"] + unique.sorted()
    }

    private var displayedItems: [PlaylistItem] {
        let filtered = selectedGroup == "All" ? kindItems : kindItems.filter { $0.group == selectedGroup }
        return Array(filtered.prefix(pageLimit))
    }

    private var totalFilteredCount: Int {
        selectedGroup == "All" ? kindItems.count : kindItems.filter { $0.group == selectedGroup }.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                p.background.ignoresSafeArea()
                VStack(spacing: 10) {
                    // Source Switcher Strip
                    if !store.iptvSources.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(store.iptvSources) { src in
                                    GpPillChip(
                                        title: src.name,
                                        icon: src.type == .xtream ? "server.rack" : "list.bullet.rectangle",
                                        selected: activeSource?.id == src.id
                                    ) {
                                        store.activeIptvSourceId = src.id
                                        store.loadCachedIptv()
                                        selectedGroup = "All"
                                        pageLimit = 120
                                    }
                                    .contextMenu {
                                        Button { Task { await refreshSource(src) } } label: {
                                            Label("Refresh Playlist", systemImage: "arrow.clockwise")
                                        }
                                        Button(role: .destructive) { store.removeIptvSource(src) } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    // Kind Switcher (Live / Movies / Series / Favorites)
                    if !store.iptvItems.isEmpty {
                        HStack(spacing: 8) {
                            GpPillChip(title: "Live", selected: selectedKind == .live) { selectedKind = .live; selectedGroup = "All"; pageLimit = 120 }
                            GpPillChip(title: "Movies", selected: selectedKind == .movie) { selectedKind = .movie; selectedGroup = "All"; pageLimit = 120 }
                            GpPillChip(title: "Series", selected: selectedKind == .series) { selectedKind = .series; selectedGroup = "All"; pageLimit = 120 }
                            Spacer()
                            GpIconCircleButton(
                                icon: favoritesOnly ? "heart.fill" : "heart",
                                size: 34,
                                tint: favoritesOnly ? p.liveRed : p.textSecondary
                            ) {
                                favoritesOnly.toggle()
                            }
                        }
                        .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(groups.prefix(40), id: \.self) { grp in
                                    GpPillChip(title: grp, selected: selectedGroup == grp) {
                                        selectedGroup = grp
                                        pageLimit = 120
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if isLoading {
                        VStack(spacing: 12) {
                            ProgressView().tint(p.accent).scaleEffect(1.2)
                            Text("Loading playlist…").font(GpFont.medium(13.5)).foregroundColor(p.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let err = errorMsg {
                        EmptyStateView(
                            icon: "wifi.exclamationmark",
                            title: "Playlist Error",
                            subtitle: err,
                            actionTitle: "Add Source",
                            action: { showAddSheet = true }
                        )
                    } else if store.iptvSources.isEmpty {
                        EmptyStateView(
                            icon: "tv.and.mediabox",
                            title: "IPTV Playlists",
                            subtitle: "Add an M3U/M3U8 link, local playlist file, or Xtream Codes server. Powered by built-in libVLC/FFmpeg with automatic .ts ↔ .m3u8 fallback & header support.",
                            actionTitle: "Add Playlist",
                            action: { showAddSheet = true },
                            secondaryTitle: "Import M3U",
                            secondaryAction: { showM3uFilePicker = true }
                        )
                    } else if displayedItems.isEmpty {
                        EmptyStateView(
                            icon: "rectangle.stack",
                            title: "No Items Here",
                            subtitle: "Try switching category, turning off Favorites filter, or refreshing this playlist."
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 9) {
                                ForEach(displayedItems) { item in
                                    iptvRow(item)
                                }
                                if displayedItems.count < totalFilteredCount {
                                    Button {
                                        pageLimit += 120
                                    } label: {
                                        Text("Load More (\(totalFilteredCount - displayedItems.count) remaining)")
                                            .font(GpFont.semibold(13.5))
                                            .foregroundColor(p.accent)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 12)
                                            .gpCard()
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer(minLength: 96)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                        }
                        .refreshable {
                            if let src = activeSource { await refreshSource(src) }
                        }
                    }
                }
                .padding(.top, 4)
            }
            .navigationTitle("IPTV")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 15.5, weight: .semibold)).foregroundColor(p.textPrimary)
                    }
                    if !store.epgEntries.isEmpty {
                        Button { showEpg = true } label: {
                            Image(systemName: "calendar").font(.system(size: 15.5, weight: .semibold)).foregroundColor(p.textPrimary)
                        }
                    }
                    Menu {
                        Button { showAddSheet = true } label: { Label("Add M3U URL / Xtream Codes", systemImage: "plus.circle") }
                        Button { showM3uFilePicker = true } label: { Label("Import Local M3U File", systemImage: "doc.badge.plus") }
                        if let src = activeSource {
                            Button { Task { await refreshSource(src) } } label: { Label("Refresh Active Playlist", systemImage: "arrow.clockwise") }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundColor(p.textPrimary)
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddIptvSourceSheet { newSrc in
                    store.iptvSources.append(newSrc)
                    store.activeIptvSourceId = newSrc.id
                    Task { await refreshSource(newSrc) }
                }
            }
            .sheet(isPresented: $showM3uFilePicker) {
                DocumentPicker(types: [.plainText, .data], allowsMultipleSelection: false) { urls in
                    guard let u = urls.first else { return }
                    let scoped = u.startAccessingSecurityScopedResource()
                    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                    if let content = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, encoding: .isoLatin1)) {
                        let src = IptvSource(name: u.deletingPathExtension().lastPathComponent, type: .m3uFile, urlOrPath: u.lastPathComponent)
                        store.iptvSources.append(src)
                        let res = M3uParser.parse(content: content, sourceId: src.id)
                        store.saveIptvCache(sourceId: src.id, items: res.items)
                        store.showToast("Loaded \(res.items.count) items")
                    }
                }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .iptv) }
            .sheet(isPresented: $showEpg) { EpgView() }
            .sheet(item: $selectedSeries) { series in
                if let src = activeSource {
                    SeriesEpisodesSheet(source: src, series: series)
                }
            }
        }
    }

    private func iptvRow(_ item: PlaylistItem) -> some View {
        Button {
            if item.kind == .series {
                selectedSeries = item
            } else {
                let queue = displayedItems.filter { $0.kind != .series }.map { $0.toMediaItem() }
                store.openVideo(item.toMediaItem(), queue: queue)
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(p.surfaceHigh)
                        .frame(width: 56, height: 42)
                    if let logo = item.logoUrl, let url = URL(string: logo) {
                        AsyncImage(url: url) { phase in
                            if let img = phase.image {
                                img.resizable().scaledToFit().padding(4)
                            } else {
                                Image(systemName: item.kind == .live ? "tv" : "film").foregroundColor(p.textTertiary)
                            }
                        }
                    } else {
                        Image(systemName: item.kind == .live ? "tv" : (item.kind == .movie ? "film" : "tv.fill"))
                            .foregroundColor(p.textTertiary)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(GpFont.semibold(14))
                        .foregroundColor(p.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(item.group)
                            .font(GpFont.regular(11.5))
                            .foregroundColor(p.textSecondary)
                            .lineLimit(1)
                        if let badge = item.drmBadge {
                            BadgePill(text: badge, color: item.drmInfo?.isSupportedNativelyOnIOS == true ? p.success : p.warning, textColor: .black)
                        }
                        if item.kind == .live {
                            BadgePill(text: "LIVE", color: p.liveRed)
                        }
                        if let r = item.rating, !r.isEmpty, r != "0" {
                            Text("★ \(r)").font(GpFont.semibold(10.5)).foregroundColor(p.warning)
                        }
                    }
                }
                Spacer()
                Button {
                    store.toggleFavorite(item.id)
                } label: {
                    Image(systemName: store.iptvFavorites.contains(item.id) ? "heart.fill" : "heart")
                        .font(.system(size: 15))
                        .foregroundColor(store.iptvFavorites.contains(item.id) ? p.liveRed : p.textTertiary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .gpCard()
        }
        .buttonStyle(.plain)
    }

    private func refreshSource(_ source: IptvSource) async {
        isLoading = true
        errorMsg = nil
        do {
            let session = store.makeNetworkSession()
            if source.type == .xtream {
                let items = try await XtreamClient.fetchAll(
                    source: source,
                    session: session,
                    preferredExt: source.preferredLiveExt == .auto ? store.xtreamLiveExt : source.preferredLiveExt
                )
                store.saveIptvCache(sourceId: source.id, items: items)
                store.showToast("Loaded \(items.count) Xtream items")
            } else if source.type == .m3uUrl {
                guard let url = URL(string: source.urlOrPath.trimmingCharacters(in: .whitespaces)) else {
                    throw NSError(domain: "IPTV", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid M3U URL."])
                }
                var req = URLRequest(url: url)
                req.setValue("IPTVSmartersPro/1.0 (iOS; GlobalPlayer/2.0)", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await session.data(for: req)
                guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    throw NSError(domain: "IPTV", code: -2, userInfo: [NSLocalizedDescriptionKey: "Could not decode playlist text."])
                }
                let parsed = M3uParser.parse(content: text, sourceId: source.id)
                store.saveIptvCache(sourceId: source.id, items: parsed.items)
                store.showToast("Loaded \(parsed.items.count) channels")
                if let epgUrlStr = parsed.epgUrl, let epgUrl = URL(string: epgUrlStr),
                   let (epgData, _) = try? await session.data(from: epgUrl) {
                    store.epgEntries = XmltvParser.parse(data: epgData)
                }
            }
        } catch {
            errorMsg = error.localizedDescription
        }
        isLoading = false
    }
}

struct AddIptvSourceSheet: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    var onAdd: (IptvSource) -> Void

    @State private var mode = 0 // 0 = M3U URL, 1 = Xtream
    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var preferredExt: XtreamLiveExt = .auto

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $mode) {
                    Text("M3U / M3U8 URL").tag(0)
                    Text("Xtream Codes").tag(1)
                }
                .pickerStyle(.segmented)

                Section("Playlist Info") {
                    TextField("Name (e.g. Home IPTV)", text: $name)
                    TextField(mode == 0 ? "https://example.com/playlist.m3u8" : "http://server.example.com:8080", text: $url)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                if mode == 1 {
                    Section("Xtream Credentials") {
                        TextField("Username", text: $username)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        SecureField("Password", text: $password)
                        Picker("Live Container", selection: $preferredExt) {
                            ForEach(XtreamLiveExt.allCases) { e in Text(e.label).tag(e) }
                        }
                    }
                }
                Section {
                    Text(AppConstants.legalDisclaimer)
                        .font(GpFont.regular(12))
                        .foregroundColor(p.textSecondary)
                }
            }
            .navigationTitle("Add IPTV Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let cleanName = name.trimmingCharacters(in: .whitespaces)
                        let src = IptvSource(
                            name: cleanName.isEmpty ? (mode == 0 ? "M3U Playlist" : "Xtream Server") : cleanName,
                            type: mode == 0 ? .m3uUrl : .xtream,
                            urlOrPath: url.trimmingCharacters(in: .whitespaces),
                            username: username.trimmingCharacters(in: .whitespaces),
                            password: password.trimmingCharacters(in: .whitespaces),
                            preferredLiveExt: preferredExt
                        )
                        onAdd(src)
                        dismiss()
                    }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct SeriesEpisodesSheet: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore

    let source: IptvSource
    let series: PlaylistItem

    @State private var episodes: [SeriesEpisode] = []
    @State private var isLoading = true
    @State private var errorMsg: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading episodes…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = errorMsg {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "Could Not Load", subtitle: err)
                } else if episodes.isEmpty {
                    EmptyStateView(icon: "tv", title: "No Episodes Found", subtitle: "This series returned no episode entries.")
                } else {
                    List(episodes) { ep in
                        Button {
                            let item = MediaItemModel(
                                id: "ep_\(ep.id)",
                                title: "\(series.title) · S\(ep.season)E\(ep.episodeNum)",
                                uriString: ep.streamUrl,
                                isVideo: true,
                                isRemote: true,
                                folderName: series.title,
                                codecLabel: ep.containerExt.uppercased(),
                                sourceType: .iptv
                            )
                            dismiss()
                            store.openVideo(item, queue: [item])
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("S\(ep.season)E\(ep.episodeNum) · \(ep.title)")
                                    .font(GpFont.semibold(14))
                                    .foregroundColor(p.textPrimary)
                                if !ep.durationLabel.isEmpty {
                                    Text(ep.durationLabel).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(series.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                guard let sid = series.seriesId else { isLoading = false; return }
                do {
                    episodes = try await XtreamClient.fetchSeriesEpisodes(source: source, seriesId: sid, session: store.makeNetworkSession())
                } catch {
                    errorMsg = error.localizedDescription
                }
                isLoading = false
            }
        }
    }
}

// MARK: - Direct Network Streams & SMB/FTP/SFTP Launcher
struct StreamsView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var streamUrl = ""
    @State private var streamTitle = ""
    @State private var userAgent = ""
    @State private var referer = ""
    @State private var clearKeyInput = ""
    @State private var showHeaders = false
    @State private var showAddLocation = false
    @State private var showSearch = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Direct URL Input Card
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Play Network Stream")
                            .font(GpFont.bold(16))
                            .foregroundColor(p.textPrimary)
                        Text("Supports HLS, DASH, MPEG-TS, MKV, RTSP, RTMP, MMS, UDP, SMB, FTP, SFTP & pipe headers (url|User-Agent=...&Referer=...).")
                            .font(GpFont.regular(12))
                            .foregroundColor(p.textSecondary)

                        TextField("https://… or rtsp://… or smb://…", text: $streamUrl)
                            .font(GpFont.regular(14))
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(12)
                            .background(p.surfaceHigh)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        TextField("Title (optional)", text: $streamTitle)
                            .font(GpFont.regular(14))
                            .padding(12)
                            .background(p.surfaceHigh)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        DisclosureGroup("HTTP Headers & ClearKey Metadata", isExpanded: $showHeaders) {
                            VStack(spacing: 10) {
                                TextField("User-Agent (optional)", text: $userAgent)
                                    .font(GpFont.regular(13))
                                    .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                                TextField("Referer (optional)", text: $referer)
                                    .font(GpFont.regular(13))
                                    .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                                TextField("ClearKey KID:KEY hex (optional)", text: $clearKeyInput)
                                    .font(GpFont.regular(13))
                                    .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .padding(.top, 8)
                        }
                        .font(GpFont.semibold(13))
                        .foregroundColor(p.textSecondary)

                        Button(action: playStream) {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                Text("Play with VLC / Auto Engine")
                            }
                            .font(GpFont.bold(14.5))
                            .foregroundColor(p.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(p.accent)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(streamUrl.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(16)
                    .gpCard()

                    // Network Locations (SMB/FTP/SFTP/WebDAV)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Network Locations")
                                .font(GpFont.bold(15.5))
                                .foregroundColor(p.textPrimary)
                            Spacer()
                            Button { showAddLocation = true } label: {
                                Label("Add", systemImage: "plus")
                                    .font(GpFont.semibold(13))
                                    .foregroundColor(p.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        if store.networkLocations.isEmpty {
                            Text("Save SMB, FTP, SFTP, or WebDAV stream addresses for quick playback.")
                                .font(GpFont.regular(12.5))
                                .foregroundColor(p.textSecondary)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .gpCard()
                        } else {
                            ForEach(store.networkLocations) { loc in
                                Button {
                                    let item = MediaItemModel(
                                        id: "net_\(loc.id)",
                                        title: loc.name,
                                        uriString: loc.builtURLString,
                                        isVideo: true,
                                        isRemote: true,
                                        folderName: loc.proto.label,
                                        codecLabel: loc.proto.label,
                                        sourceType: .stream
                                    )
                                    store.openVideo(item, queue: [item])
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: loc.proto.icon)
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundColor(p.accent)
                                            .frame(width: 38, height: 38)
                                            .background(p.accent.opacity(0.14))
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(loc.name).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                            Text("\(loc.proto.label) · \(loc.host)").font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill").font(.system(size: 13)).foregroundColor(p.accent)
                                    }
                                    .padding(12)
                                    .gpCard()
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { store.removeNetworkLocation(loc) } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    // Recent Streams
                    if !store.recentStreams.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recent Streams")
                                .font(GpFont.bold(15.5))
                                .foregroundColor(p.textPrimary)
                            ForEach(store.recentStreams) { s in
                                Button {
                                    store.openVideo(s.toMediaItem(), queue: [s.toMediaItem()])
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "play.circle.fill")
                                            .font(.system(size: 24))
                                            .foregroundColor(p.accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(s.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text(s.urlString).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(12)
                                    .gpCard()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Spacer(minLength: 90)
                }
                .padding(16)
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Streams")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: {
                        Image(systemName: "magnifyingglass").foregroundColor(p.textPrimary)
                    }
                }
            }
            .sheet(isPresented: $showAddLocation) {
                AddNetworkLocationSheet { loc in store.addNetworkLocation(loc) }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .streams) }
        }
    }

    private func playStream() {
        let parsed = PipeURLParser.parse(streamUrl)
        guard !parsed.urlString.isEmpty else { return }
        var hdrs = parsed.headers
        if !userAgent.trimmingCharacters(in: .whitespaces).isEmpty { hdrs["User-Agent"] = userAgent.trimmingCharacters(in: .whitespaces) }
        if !referer.trimmingCharacters(in: .whitespaces).isEmpty { hdrs["Referer"] = referer.trimmingCharacters(in: .whitespaces) }
        var drm: DrmInfo? = nil
        let ck = clearKeyInput.trimmingCharacters(in: .whitespaces)
        if !ck.isEmpty {
            let parts = ck.components(separatedBy: ":")
            drm = DrmInfo(scheme: .clearkey, licenseUrlOrKey: ck, keyIdHex: parts.first ?? "", keyHex: parts.count > 1 ? parts[1] : "")
        }
        let title = streamTitle.trimmingCharacters(in: .whitespaces).isEmpty
            ? (URL(string: parsed.urlString)?.lastPathComponent ?? "Stream")
            : streamTitle.trimmingCharacters(in: .whitespaces)
        store.addRecentStream(title: title, urlString: parsed.urlString, headers: hdrs, drmInfo: drm)
        let item = MediaItemModel(
            id: "direct_\(abs(parsed.urlString.hashValue))",
            title: title,
            uriString: parsed.urlString,
            isVideo: true,
            isLive: parsed.urlString.lowercased().contains(".m3u8") || parsed.urlString.lowercased().hasPrefix("rtsp") || parsed.urlString.lowercased().hasPrefix("rtmp"),
            isRemote: true,
            folderName: "Streams",
            codecLabel: drm?.scheme.badge ?? "",
            httpHeaders: hdrs,
            drmInfo: drm,
            sourceType: .stream
        )
        store.openVideo(item, queue: [item])
    }
}

struct AddNetworkLocationSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onSave: (NetworkLocation) -> Void

    @State private var name = ""
    @State private var proto: NetworkProtocol = .smb
    @State private var host = ""
    @State private var port = ""
    @State private var path = "/"
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Protocol", selection: $proto) {
                    ForEach(NetworkProtocol.allCases) { pr in Text(pr.label).tag(pr) }
                }
                TextField("Display Name (e.g. Home NAS)", text: $name)
                TextField("Host / IP (e.g. 192.168.1.20)", text: $host)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Port (default \(proto.defaultPort))", text: $port)
                    .keyboardType(.numberPad)
                TextField("Path (e.g. /Movies/film.mkv)", text: $path)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Username (optional)", text: $username)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("Password (optional)", text: $password)
            }
            .navigationTitle("Add Network Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(NetworkLocation(
                            name: name.isEmpty ? host : name,
                            proto: proto,
                            host: host.trimmingCharacters(in: .whitespaces),
                            port: Int(port),
                            path: path.trimmingCharacters(in: .whitespaces),
                            username: username,
                            password: password
                        ))
                        dismiss()
                    }
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
