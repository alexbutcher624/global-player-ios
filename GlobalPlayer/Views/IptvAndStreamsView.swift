import SwiftUI
import UniformTypeIdentifiers

// MARK: - IPTV Hub (M3U, Xtream, Stalker Portal, Snippet, PLS, XSPF + ClearKey + Live EPG)
struct IptvView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var selectedKind: IptvKind = .live
    @State private var selectedGroup: String = "All"
    @State private var favoritesOnly = false
    @State private var pageLimit = 120
    @State private var isLoading = false
    @State private var isLazyLoadingKind = false
    @State private var triedLazyFetch: Set<String> = []
    @State private var errorMsg: String? = nil
    @State private var showAddSheet = false
    @State private var showSearch = false
    @State private var showEpg = false
    @State private var selectedSeries: PlaylistItem? = nil
    @State private var showFilePicker = false

    private var activeSource: IptvSource? {
        store.iptvSources.first { $0.id == store.activeIptvSourceId } ?? store.iptvSources.first
    }

    private var kindItems: [PlaylistItem] {
        var base = store.iptvItems.filter { $0.kind == selectedKind }
        if favoritesOnly { base = base.filter { store.iptvFavorites.contains($0.id) } }
        return base
    }

    private var groups: [String] {
        ["All"] + Set(kindItems.map { $0.group }).filter { !store.hiddenIptvGroups.contains($0) }.sorted()
    }

    private var displayedItems: [PlaylistItem] {
        var filtered = selectedGroup == "All"
            ? kindItems.filter { !store.hiddenIptvGroups.contains($0.group) }
            : kindItems.filter { $0.group == selectedGroup }
        if store.iptvSortAZ {
            filtered.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        return Array(filtered.prefix(pageLimit))
    }

    private var totalFilteredCount: Int {
        selectedGroup == "All"
            ? kindItems.filter { !store.hiddenIptvGroups.contains($0.group) }.count
            : kindItems.filter { $0.group == selectedGroup }.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                p.background.ignoresSafeArea()
                VStack(spacing: 10) {
                    if !store.iptvSources.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(store.iptvSources) { src in
                                    GpPillChip(
                                        title: "\(src.name) · \(src.type.shortBadge)",
                                        icon: src.type.icon,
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

                    // Xtream Account Info Bar (real expiry & connections!)
                    if let src = activeSource, src.type == .xtream, let info = store.xtreamAccountInfo[src.id] {
                        HStack(spacing: 10) {
                            Circle().fill(info.status.lowercased() == "active" ? p.success : p.warning).frame(width: 7, height: 7)
                            Text(info.status.isEmpty ? "Connected" : info.status)
                                .font(GpFont.bold(11.5)).foregroundColor(p.textPrimary)
                            Text("· Exp: \(info.expDateText)").font(GpFont.medium(11.5)).foregroundColor(p.textSecondary)
                            Spacer()
                            Text("\(info.activeCons)/\(info.maxConnections) conn").font(GpFont.semibold(11)).foregroundColor(p.accent)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(p.surface).clipShape(Capsule())
                        .padding(.horizontal, 16)
                    }

                    // Recently Watched Channels Quick-Zap Strip
                    if !store.recentChannels.isEmpty && !store.iptvItems.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(store.recentChannels.prefix(10)) { ch in
                                    Button { openItem(ch) } label: {
                                        HStack(spacing: 6) {
                                            Circle().fill(p.liveRed).frame(width: 6, height: 6)
                                            Text(ch.title).font(GpFont.semibold(11.5)).foregroundColor(p.textPrimary).lineLimit(1)
                                        }
                                        .padding(.horizontal, 11).padding(.vertical, 6)
                                        .background(p.surface).clipShape(Capsule())
                                    }.buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if !store.iptvItems.isEmpty {
                        HStack(spacing: 8) {
                            GpPillChip(title: "Live", selected: selectedKind == .live) { selectedKind = .live; selectedGroup = "All"; pageLimit = 120 }
                            GpPillChip(title: "Movies", selected: selectedKind == .movie) {
                                selectedKind = .movie; selectedGroup = "All"; pageLimit = 120
                                Task { await lazyLoadIfNeeded(kind: .movie) }
                            }
                            GpPillChip(title: "Series", selected: selectedKind == .series) {
                                selectedKind = .series; selectedGroup = "All"; pageLimit = 120
                                Task { await lazyLoadIfNeeded(kind: .series) }
                            }
                            Spacer()
                            GpIconCircleButton(
                                icon: store.iptvSortAZ ? "textformat.abc" : "line.3.horizontal",
                                size: 34,
                                tint: store.iptvSortAZ ? p.accent : p.textSecondary
                            ) {
                                store.iptvSortAZ.toggle()
                                store.showToast(store.iptvSortAZ ? "Sorted A–Z" : "Playlist Order")
                            }
                            GpIconCircleButton(
                                icon: store.iptvLayoutMode == .list ? "square.grid.2x2" : "list.bullet",
                                size: 34
                            ) {
                                withAnimation(.spring(response: 0.25)) {
                                    store.iptvLayoutMode = store.iptvLayoutMode == .list ? .grid : .list
                                }
                            }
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
                                ForEach(groups.prefix(50), id: \.self) { grp in
                                    GpPillChip(title: grp, selected: selectedGroup == grp) {
                                        selectedGroup = grp
                                        pageLimit = 120
                                    }
                                    .contextMenu {
                                        if grp != "All" {
                                            Button(role: .destructive) {
                                                store.toggleHideGroup(grp)
                                                if selectedGroup == grp { selectedGroup = "All" }
                                            } label: {
                                                Label("Hide \"\(grp)\"", systemImage: "eye.slash")
                                            }
                                        }
                                        if !store.hiddenIptvGroups.isEmpty {
                                            Button {
                                                store.hiddenIptvGroups.removeAll()
                                            } label: {
                                                Label("Show All Hidden Groups", systemImage: "eye")
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if isLoading || isLazyLoadingKind {
                        VStack(spacing: 12) {
                            ProgressView().tint(p.accent).scaleEffect(1.2)
                            Text(isLazyLoadingKind ? "Loading \(selectedKind == .movie ? "movies" : "series")…" : "Syncing playlist…")
                                .font(GpFont.medium(13.5)).foregroundColor(p.textSecondary)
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
                            subtitle: "Add M3U/M3U8, Xtream Codes, Stalker Portal (MAC), PLS/XSPF, or paste raw ClearKey snippets directly — powered by Global Engine with on-device ClearKey DASH decryption.",
                            actionTitle: "Add Playlist",
                            action: { showAddSheet = true },
                            secondaryTitle: "Import File",
                            secondaryAction: { showFilePicker = true }
                        )
                    } else if displayedItems.isEmpty {
                        if let src = activeSource, src.type == .xtream, (selectedKind == .movie || selectedKind == .series), !favoritesOnly {
                            EmptyStateView(
                                icon: "film.stack",
                                title: "No \(selectedKind == .movie ? "Movies" : "Series") Loaded Yet",
                                subtitle: "Some Xtream servers take longer or limit parallel requests. Tap below to fetch \(selectedKind == .movie ? "Movies" : "Series") directly.",
                                actionTitle: "Reload \(selectedKind == .movie ? "Movies" : "Series")",
                                action: {
                                    Task { await lazyLoadIfNeeded(kind: selectedKind, force: true) }
                                }
                            )
                        } else {
                            EmptyStateView(
                                icon: "rectangle.stack",
                                title: "No Channels Here",
                                subtitle: "Try switching category, turning off Favorites filter, or refreshing this source."
                            )
                        }
                    } else {
                        ScrollView {
                            if store.iptvLayoutMode == .grid {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 11)], spacing: 11) {
                                    ForEach(displayedItems) { item in iptvGridTile(item) }
                                }
                                .padding(.horizontal, 16)
                            } else {
                                LazyVStack(spacing: 9) {
                                    ForEach(displayedItems) { item in iptvRow(item) }
                                }
                                .padding(.horizontal, 16)
                            }
                            if displayedItems.count < totalFilteredCount {
                                Button { pageLimit += 120 } label: {
                                    Text("Load More (\(totalFilteredCount - displayedItems.count) remaining)")
                                        .font(GpFont.semibold(13.5))
                                        .foregroundColor(p.accent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .gpCard()
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                            }
                            Spacer(minLength: 96)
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
                    Button { showEpg = true } label: {
                        Image(systemName: "calendar").font(.system(size: 15.5, weight: .semibold)).foregroundColor(p.textPrimary)
                    }
                    Menu {
                        Button { showAddSheet = true } label: { Label("Add M3U / Xtream / Stalker / Snippet", systemImage: "plus.circle") }
                        Button { showFilePicker = true } label: { Label("Import M3U / PLS / XSPF File", systemImage: "doc.badge.plus") }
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
            .sheet(isPresented: $showFilePicker) {
                DocumentPicker(types: [.plainText, .data], allowsMultipleSelection: false) { urls in
                    guard let u = urls.first else { return }
                    let scoped = u.startAccessingSecurityScopedResource()
                    defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                    if let content = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, encoding: .isoLatin1)) {
                        let ext = u.pathExtension.lowercased()
                        let type: IptvSourceType = ext == "pls" ? .pls : (ext == "xspf" ? .xspf : .m3uFile)
                        let src = IptvSource(name: u.deletingPathExtension().lastPathComponent, type: type, urlOrPath: u.lastPathComponent)
                        store.iptvSources.append(src)
                        let res = PlaylistAutoParser.parse(content: content, sourceId: src.id)
                        store.saveIptvCache(sourceId: src.id, items: res.items)
                        store.showToast("Loaded \(res.items.count) items")
                    }
                }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .iptv) }
            .sheet(isPresented: $showEpg) { EpgView() }
            .sheet(item: $selectedSeries) { series in
                if let src = activeSource { SeriesEpisodesSheet(source: src, series: series) }
            }
        }
    }

    private func iptvRow(_ item: PlaylistItem) -> some View {
        let nowEpg = item.kind == .live ? store.epgNow(for: item.tvgId) : nil
        return Button { openItem(item) } label: {
            HStack(spacing: 12) {
                channelArtwork(item, w: 58, h: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(GpFont.semibold(14))
                        .foregroundColor(p.textPrimary)
                        .lineLimit(1)
                    if let epg = nowEpg {
                        Text(epg.title)
                            .font(GpFont.medium(11.5))
                            .foregroundColor(p.accent)
                            .lineLimit(1)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(p.surfaceHigh).frame(height: 2.5)
                                Capsule().fill(p.accent).frame(width: geo.size.width * CGFloat(epg.progress), height: 2.5)
                            }
                        }
                        .frame(height: 3)
                    } else {
                        HStack(spacing: 6) {
                            Text(item.group).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                            if let badge = item.drmBadge {
                                BadgePill(text: badge, color: item.drmInfo?.isSupportedNativelyOnIOS == true ? p.success : p.warning, textColor: .black)
                            }
                            if item.streamUrl.lowercased().contains(".mpd") {
                                BadgePill(text: "DASH", color: Color(hex: 0x38BDF8), textColor: .black)
                            }
                            if let r = item.rating, !r.isEmpty, r != "0" {
                                Text("★ \(r)").font(GpFont.semibold(10.5)).foregroundColor(p.warning)
                            }
                        }
                    }
                }
                Spacer()
                Button { store.toggleFavorite(item.id) } label: {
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

    private func iptvGridTile(_ item: PlaylistItem) -> some View {
        Button { openItem(item) } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .topTrailing) {
                    channelArtwork(item, w: 160, h: 92)
                        .frame(maxWidth: .infinity)
                    if let badge = item.drmBadge {
                        BadgePill(text: badge, color: item.drmInfo?.isSupportedNativelyOnIOS == true ? p.success : p.warning, textColor: .black)
                            .padding(6)
                    }
                }
                Text(item.title).font(GpFont.semibold(13)).foregroundColor(p.textPrimary).lineLimit(1)
                Text(item.group).font(GpFont.regular(11)).foregroundColor(p.textSecondary).lineLimit(1)
            }
            .padding(9)
            .gpCard()
        }
        .buttonStyle(.plain)
    }

    private func channelArtwork(_ item: PlaylistItem, w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(p.surfaceHigh)
                .frame(width: w, height: h)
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
    }

    private func openItem(_ item: PlaylistItem) {
        if item.kind == .series {
            selectedSeries = item
        } else {
            store.recordRecentChannel(item)
            let queue = displayedItems.filter { $0.kind != .series }.map { $0.toMediaItem() }
            store.openVideo(item.toMediaItem(), queue: queue)
        }
    }

    private func lazyLoadIfNeeded(kind: IptvKind, force: Bool = false) async {
        guard kind == .movie || kind == .series,
              let src = activeSource,
              src.type == .xtream else { return }
        let existingCount = store.iptvItems.filter { $0.kind == kind }.count
        guard force || existingCount == 0 else { return }
        let fetchKey = "\(src.id)_\(kind.rawValue)"
        guard force || !triedLazyFetch.contains(fetchKey) else { return }
        triedLazyFetch.insert(fetchKey)
        isLazyLoadingKind = true
        let session = store.makeXtreamSession()
        let fetched: [PlaylistItem]
        if kind == .movie {
            fetched = await XtreamClient.fetchVodItems(source: src, session: session)
        } else {
            fetched = await XtreamClient.fetchSeriesItems(source: src, session: session)
        }
        isLazyLoadingKind = false
        guard !fetched.isEmpty else {
            store.showToast("No \(kind == .movie ? "movies" : "series") returned by server")
            return
        }
        var merged = store.iptvItems.filter { $0.kind != kind }
        merged.append(contentsOf: fetched)
        store.saveIptvCache(sourceId: src.id, items: merged)
        store.showToast("Loaded \(fetched.count) \(kind == .movie ? "movies" : "series")")
    }

    private func refreshSource(_ source: IptvSource) async {
        isLoading = true
        errorMsg = nil
        triedLazyFetch = triedLazyFetch.filter { !$0.hasPrefix("\(source.id)_") }
        do {
            switch source.type {
            case .xtream:
                let session = store.makeXtreamSession()
                let items = try await XtreamClient.fetchAll(
                    source: source,
                    session: session,
                    preferredExt: source.preferredLiveExt == .auto ? store.xtreamLiveExt : source.preferredLiveExt
                )
                store.saveIptvCache(sourceId: source.id, items: items)
                if let acct = await XtreamClient.fetchAccountInfo(source: source, session: session) {
                    store.xtreamAccountInfo[source.id] = acct
                }
                let liveCount = items.filter { $0.kind == .live }.count
                let movieCount = items.filter { $0.kind == .movie }.count
                let seriesCount = items.filter { $0.kind == .series }.count
                store.showToast("Loaded \(liveCount) live · \(movieCount) movies · \(seriesCount) series")
            case .stalker:
                let session = store.makeNetworkSession()
                let (items, endpoint) = try await StalkerClient.fetchAll(source: source, session: session)
                store.updateStalkerEndpoint(sourceId: source.id, endpoint: endpoint)
                store.saveIptvCache(sourceId: source.id, items: items)
                store.showToast("Synced \(items.count) Stalker items")
            case .m3uSnippet:
                let res = PlaylistAutoParser.parse(content: source.rawSnippet, sourceId: source.id)
                store.saveIptvCache(sourceId: source.id, items: res.items)
                store.showToast("Parsed \(res.items.count) items")
            case .m3uUrl, .pls, .xspf:
                let session = store.makeNetworkSession()
                guard let url = URL(string: source.urlOrPath.trimmingCharacters(in: .whitespaces)) else {
                    throw NSError(domain: "IPTV", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid playlist URL."])
                }
                var req = URLRequest(url: url)
                req.setValue("IPTVSmartersPro/1.0 (iOS; GlobalPlayer/6.0)", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await session.data(for: req)
                guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    throw NSError(domain: "IPTV", code: -2, userInfo: [NSLocalizedDescriptionKey: "Could not decode playlist."])
                }
                let parsed = PlaylistAutoParser.parse(content: text, sourceId: source.id)
                store.saveIptvCache(sourceId: source.id, items: parsed.items)
                store.showToast("Loaded \(parsed.items.count) channels")
                if let epgUrlStr = parsed.epgUrl, let epgUrl = URL(string: epgUrlStr),
                   let (epgData, _) = try? await session.data(from: epgUrl) {
                    store.epgEntries = XmltvParser.parse(data: epgData)
                }
            case .m3uFile:
                store.loadCachedIptv()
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

    @State private var mode = 0 // 0=M3U/PLS/XSPF, 1=Xtream, 2=Stalker MAC, 3=Paste Snippet
    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var macAddress = ""
    @State private var serialNumber = ""
    @State private var rawSnippet = ""
    @State private var preferredExt: XtreamLiveExt = .auto

    var body: some View {
        NavigationStack {
            Form {
                Picker("Playlist Type", selection: $mode) {
                    Text("M3U").tag(0)
                    Text("Xtream").tag(1)
                    Text("Stalker").tag(2)
                    Text("Snippet").tag(3)
                }
                .pickerStyle(.segmented)

                Section("Source Info") {
                    TextField("Name (e.g. Sports IPTV)", text: $name)
                    if mode != 3 {
                        TextField(
                            mode == 0 ? "https://example.com/list.m3u8 (.pls/.xspf)" :
                            (mode == 1 ? "http://server.example.com:8080" : "http://portal.example.com/c"),
                            text: $url
                        )
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    }
                }

                if mode == 1 {
                    Section("Xtream Codes Login") {
                        TextField("Username", text: $username).autocorrectionDisabled().textInputAutocapitalization(.never)
                        SecureField("Password", text: $password)
                        Picker("Live Format", selection: $preferredExt) {
                            ForEach(XtreamLiveExt.allCases) { e in Text(e.label).tag(e) }
                        }
                    }
                } else if mode == 2 {
                    Section("Stalker / Ministra (MAG)") {
                        TextField("MAC Address (e.g. 00:1A:79:XX:XX:XX)", text: $macAddress)
                            .autocorrectionDisabled().textInputAutocapitalization(.characters)
                        TextField("Serial Number (optional)", text: $serialNumber)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                } else if mode == 3 {
                    Section("Paste M3U / #KODIPROP ClearKey Snippet") {
                        TextEditor(text: $rawSnippet)
                            .frame(minHeight: 150)
                            .font(GpFont.regular(12.5))
                    }
                }

                Section {
                    Text(AppConstants.legalDisclaimer)
                        .font(GpFont.regular(12))
                        .foregroundColor(p.textSecondary)
                }
            }
            .navigationTitle("Add Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let cleanName = name.trimmingCharacters(in: .whitespaces)
                        let type: IptvSourceType = mode == 0 ? .m3uUrl : (mode == 1 ? .xtream : (mode == 2 ? .stalker : .m3uSnippet))
                        let fallbackName = mode == 0 ? "Playlist" : (mode == 1 ? "Xtream" : (mode == 2 ? "Stalker Portal" : "Quick Snippet"))
                        onAdd(IptvSource(
                            name: cleanName.isEmpty ? fallbackName : cleanName,
                            type: type,
                            urlOrPath: url.trimmingCharacters(in: .whitespaces),
                            username: username.trimmingCharacters(in: .whitespaces),
                            password: password.trimmingCharacters(in: .whitespaces),
                            macAddress: StalkerClient.normalizeMac(macAddress),
                            serialNumber: serialNumber.trimmingCharacters(in: .whitespaces),
                            rawSnippet: rawSnippet,
                            preferredLiveExt: preferredExt
                        ))
                        dismiss()
                    }
                    .disabled(mode == 3 ? rawSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : url.trimmingCharacters(in: .whitespaces).isEmpty)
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
                            let cleanExt = ep.containerExt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "mp4" : ep.containerExt
                            let item = MediaItemModel(
                                id: "ep_\(ep.id)",
                                title: "\(series.title) · S\(ep.season)E\(ep.episodeNum)",
                                uriString: ep.streamUrl,
                                isVideo: true,
                                isLive: false,
                                isRemote: true,
                                folderName: series.title,
                                artworkUrl: series.logoUrl,
                                codecLabel: cleanExt.uppercased(),
                                sourceType: .iptv,
                                iptvSourceId: source.id,
                                stalkerCmd: ep.stalkerCmd
                            )
                            dismiss()
                            store.openVideo(item, queue: [item])
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("S\(ep.season)E\(ep.episodeNum) · \(ep.title)")
                                    .font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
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
                    episodes = try await XtreamClient.fetchSeriesEpisodes(source: source, seriesId: sid, session: store.makeXtreamSession())
                } catch {
                    errorMsg = error.localizedDescription
                }
                isLoading = false
            }
        }
    }
}

// MARK: - Direct Network Streams & SMB/FTP/SFTP/ClearKey Launcher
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
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Play Any Stream")
                            .font(GpFont.bold(16.5))
                            .foregroundColor(p.textPrimary)
                        Text("Supports HLS (.m3u8), DASH (.mpd + ClearKey), MPEG-TS, MKV, RTSP, RTMP, MMS, UDP, SMB, FTP, SFTP & pipe headers.")
                            .font(GpFont.regular(12))
                            .foregroundColor(p.textSecondary)

                        TextField("https://… (.m3u8 / .mpd) or rtsp://… or smb://…", text: $streamUrl)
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

                        DisclosureGroup("ClearKey & HTTP Headers", isExpanded: $showHeaders) {
                            VStack(spacing: 10) {
                                TextField("ClearKey (KID:KEY, KID:KEY:IV, JSON, or License URL)", text: $clearKeyInput)
                                    .font(GpFont.regular(13))
                                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                                    .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                                TextField("User-Agent (optional)", text: $userAgent)
                                    .font(GpFont.regular(13))
                                    .padding(10).background(p.surfaceHigh).clipShape(RoundedRectangle(cornerRadius: 10))
                                TextField("Referer (optional)", text: $referer)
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
                                Text("Play Stream")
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

                    // Network Locations
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Network Locations").font(GpFont.bold(15.5)).foregroundColor(p.textPrimary)
                            Spacer()
                            Button { showAddLocation = true } label: {
                                Label("Add", systemImage: "plus").font(GpFont.semibold(13)).foregroundColor(p.accent)
                            }.buttonStyle(.plain)
                        }
                        if store.networkLocations.isEmpty {
                            Text("Save SMB, FTP, SFTP, or WebDAV servers for one-tap playback.")
                                .font(GpFont.regular(12.5)).foregroundColor(p.textSecondary)
                                .padding(14).frame(maxWidth: .infinity, alignment: .leading).gpCard()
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
                                            .font(.system(size: 18, weight: .semibold)).foregroundColor(p.accent)
                                            .frame(width: 38, height: 38).background(p.accent.opacity(0.14))
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(loc.name).font(GpFont.semibold(14)).foregroundColor(p.textPrimary)
                                            Text("\(loc.proto.label) · \(loc.host)").font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill").font(.system(size: 13)).foregroundColor(p.accent)
                                    }
                                    .padding(12).gpCard()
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

                    if !store.recentStreams.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Recent Streams").font(GpFont.bold(15.5)).foregroundColor(p.textPrimary)
                            ForEach(store.recentStreams) { s in
                                Button { store.openVideo(s.toMediaItem(), queue: [s.toMediaItem()]) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundColor(p.accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(s.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                            Text(s.urlString).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                        }
                                        Spacer()
                                        if let b = s.drmInfo?.scheme.badge {
                                            BadgePill(text: b, color: p.success, textColor: .black)
                                        }
                                    }
                                    .padding(12).gpCard()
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
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass").foregroundColor(p.textPrimary) }
                }
            }
            .sheet(isPresented: $showAddLocation) { AddNetworkLocationSheet { store.addNetworkLocation($0) } }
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
        let ck = clearKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ck.isEmpty {
            var info = DrmInfo(scheme: .clearkey, licenseUrlOrKey: ck)
            M3uParser.populateClearKeyFields(&info, raw: ck)
            drm = info
        }
        let title = streamTitle.trimmingCharacters(in: .whitespaces).isEmpty
            ? (URL(string: parsed.urlString)?.lastPathComponent ?? "Stream")
            : streamTitle.trimmingCharacters(in: .whitespaces)
        store.addRecentStream(title: title, urlString: parsed.urlString, headers: hdrs, drmInfo: drm)
        let lower = parsed.urlString.lowercased()
        let item = MediaItemModel(
            id: "direct_\(abs(parsed.urlString.hashValue))",
            title: title,
            uriString: parsed.urlString,
            isVideo: true,
            isLive: lower.contains(".m3u8") || lower.contains(".mpd") || lower.hasPrefix("rtsp") || lower.hasPrefix("rtmp"),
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
                TextField("Host / IP (e.g. 192.168.1.20)", text: $host).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Port (default \(proto.defaultPort))", text: $port).keyboardType(.numberPad)
                TextField("Path (e.g. /Movies/film.mkv)", text: $path).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Username (optional)", text: $username).autocorrectionDisabled().textInputAutocapitalization(.never)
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
