import SwiftUI

/// Ultra-fast, zero-lag scoped search.
/// Uses pre-lowercased background index + 180ms debounce + early-exit capping
/// so the iOS keyboard stays silky-smooth even on 50,000+ Xtream Codes channels!
struct ScopedSearchView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    @State private var scope: SearchScope
    @State private var query = ""
    @FocusState private var focused: Bool

    // Off-main-thread cached results (NEVER computed inside body!)
    @State private var videoResults: [MediaItemModel] = []
    @State private var musicResults: [MediaItemModel] = []
    @State private var iptvResults: [PlaylistItem] = []
    @State private var streamResults: [RecentStream] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>? = nil

    init(initialScope: SearchScope) {
        _scope = State(initialValue: initialScope)
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasResults: Bool {
        !videoResults.isEmpty || !musicResults.isEmpty || !iptvResults.isEmpty || !streamResults.isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(p.textTertiary)
                        TextField("Search \(scope.label.lowercased())…", text: $query)
                            .font(GpFont.regular(15))
                            .foregroundColor(p.textPrimary)
                            .focused($focused)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { store.recordSearchQuery(query, scope: scope) }
                        if isSearching {
                            ProgressView().scaleEffect(0.75).tint(p.accent)
                        } else if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(p.textTertiary)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(p.surface)
                    .clipShape(Capsule())
                }
                .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SearchScope.allCases) { s in
                            GpPillChip(title: s.label, selected: scope == s) {
                                scope = s
                                scheduleSearch()
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if trimmed.isEmpty {
                            let history = store.searchHistory[scope] ?? []
                            if !history.isEmpty {
                                HStack {
                                    Text("Recent \(scope.label) Searches")
                                        .font(GpFont.bold(13.5))
                                        .foregroundColor(p.textSecondary)
                                    Spacer()
                                    Button("Clear") { store.clearSearchHistory(scope: scope) }
                                        .font(GpFont.semibold(12.5))
                                        .foregroundColor(p.accent)
                                }
                                ForEach(history, id: \.self) { term in
                                    Button { query = term } label: {
                                        HStack {
                                            Image(systemName: "clock.arrow.circlepath").foregroundColor(p.textTertiary)
                                            Text(term).font(GpFont.medium(14)).foregroundColor(p.textPrimary)
                                            Spacer()
                                        }
                                        .padding(12)
                                        .gpCard()
                                    }
                                    .buttonStyle(.plain)
                                }
                            } else {
                                EmptyStateView(
                                    icon: "magnifyingglass",
                                    title: "Search \(scope.label)",
                                    subtitle: "Instant, strictly scoped search — optimized for huge playlists without keyboard lag."
                                )
                            }
                        } else if !isSearching && !hasResults {
                            EmptyStateView(
                                icon: "magnifyingglass",
                                title: "No Results",
                                subtitle: "Nothing matched \"\(trimmed)\" in \(scope.label)."
                            )
                        } else {
                            if !videoResults.isEmpty {
                                sectionTitle("Videos (\(videoResults.count))")
                                ForEach(videoResults) { v in
                                    Button {
                                        store.recordSearchQuery(query, scope: scope)
                                        dismiss()
                                        store.openVideo(v, queue: videoResults)
                                    } label: {
                                        HStack(spacing: 12) {
                                            VideoThumbnailView(item: v, width: 84, height: 48, cornerRadius: 9)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(v.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                                Text(v.folderName).font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                                            }
                                            Spacer()
                                        }
                                        .padding(9)
                                        .gpCard()
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if !musicResults.isEmpty {
                                sectionTitle("Music (\(musicResults.count))")
                                ForEach(musicResults) { m in
                                    Button {
                                        store.recordSearchQuery(query, scope: scope)
                                        let queueSnap = musicResults
                                        let st = store
                                        let en = engine
                                        dismiss()
                                        en.applySettings(store: st)
                                        en.loadItem(item: m, queue: queueSnap, store: st)
                                        st.isShowingNowPlaying = true
                                    } label: {
                                        HStack(spacing: 12) {
                                            MusicArtworkView(item: m, size: 44, cornerRadius: 9)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(m.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                                Text(m.artist.isEmpty ? m.folderName : m.artist).font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                                            }
                                            Spacer()
                                        }
                                        .padding(9)
                                        .gpCard()
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if !iptvResults.isEmpty {
                                sectionTitle("Playlists (\(iptvResults.count)\(iptvResults.count == 80 ? "+" : ""))")
                                ForEach(iptvResults) { ch in
                                    Button {
                                        store.recordSearchQuery(query, scope: scope)
                                        store.recordRecentChannel(ch)
                                        dismiss()
                                        store.openVideo(ch.toMediaItem(), queue: iptvResults.map { $0.toMediaItem() })
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: ch.kind == .live ? "tv" : "film")
                                                .foregroundColor(p.accent)
                                                .frame(width: 36, height: 36)
                                                .background(p.accent.opacity(0.14))
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(ch.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                                Text(ch.group).font(GpFont.regular(12)).foregroundColor(p.textSecondary).lineLimit(1)
                                            }
                                            Spacer()
                                            if let b = ch.drmBadge {
                                                BadgePill(text: b, color: ch.drmInfo?.isSupportedNativelyOnIOS == true ? p.success : p.warning, textColor: .black)
                                            }
                                        }
                                        .padding(9)
                                        .gpCard()
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if !streamResults.isEmpty {
                                sectionTitle("Streams (\(streamResults.count))")
                                ForEach(streamResults) { s in
                                    Button {
                                        store.recordSearchQuery(query, scope: scope)
                                        dismiss()
                                        store.openVideo(s.toMediaItem(), queue: [s.toMediaItem()])
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "link")
                                                .foregroundColor(p.accent)
                                                .frame(width: 36, height: 36)
                                                .background(p.accent.opacity(0.14))
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(s.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(1)
                                                Text(s.urlString).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                                            }
                                            Spacer()
                                        }
                                        .padding(9)
                                        .gpCard()
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .padding(.top, 8)
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .onChange(of: query) { _ in scheduleSearch() }
            .onAppear { focused = true }
            .onDisappear { searchTask?.cancel() }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let q = trimmed.lowercased()
        if q.isEmpty {
            isSearching = false
            videoResults = []; musicResults = []; iptvResults = []; streamResults = []
            return
        }
        let activeScope = scope
        let videosSnap = store.videos
        let musicSnap = store.musicTracks
        let indexedSnap = store.indexedIptvItems
        let rawIptvSnap = indexedSnap.isEmpty ? store.iptvItems : []
        let streamsSnap = store.recentStreams

        isSearching = true
        searchTask = Task {
            // 180ms debounce so keyboard taps NEVER block or stutter!
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }

            let results = await Task.detached(priority: .userInitiated) { () -> ([MediaItemModel], [MediaItemModel], [PlaylistItem], [RecentStream]) in
                var vOut: [MediaItemModel] = []
                var mOut: [MediaItemModel] = []
                var iOut: [PlaylistItem] = []
                var sOut: [RecentStream] = []

                if activeScope == .all || activeScope == .videos {
                    for v in videosSnap {
                        if Task.isCancelled { return ([], [], [], []) }
                        if v.title.lowercased().contains(q) || v.folderName.lowercased().contains(q) {
                            vOut.append(v)
                            if vOut.count >= 50 { break }
                        }
                    }
                }
                if activeScope == .all || activeScope == .music {
                    for m in musicSnap {
                        if Task.isCancelled { return ([], [], [], []) }
                        if m.title.lowercased().contains(q) || m.artist.lowercased().contains(q) || m.album.lowercased().contains(q) {
                            mOut.append(m)
                            if mOut.count >= 50 { break }
                        }
                    }
                }
                if activeScope == .all || activeScope == .iptv {
                    if !indexedSnap.isEmpty {
                        // ZERO string allocations per keystroke!
                        for idx in indexedSnap {
                            if Task.isCancelled { return ([], [], [], []) }
                            if idx.titleLower.contains(q) || idx.groupLower.contains(q) {
                                iOut.append(idx.item)
                                if iOut.count >= 80 { break }
                            }
                        }
                    } else {
                        for ch in rawIptvSnap {
                            if Task.isCancelled { return ([], [], [], []) }
                            if ch.title.lowercased().contains(q) || ch.group.lowercased().contains(q) {
                                iOut.append(ch)
                                if iOut.count >= 80 { break }
                            }
                        }
                    }
                }
                if activeScope == .all || activeScope == .streams {
                    for s in streamsSnap {
                        if s.title.lowercased().contains(q) || s.urlString.lowercased().contains(q) {
                            sOut.append(s)
                            if sOut.count >= 30 { break }
                        }
                    }
                }
                return (vOut, mOut, iOut, sOut)
            }.value

            guard !Task.isCancelled else { return }
            videoResults = results.0
            musicResults = results.1
            iptvResults = results.2
            streamResults = results.3
            isSearching = false
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(GpFont.bold(13.5))
            .foregroundColor(p.textSecondary)
            .padding(.top, 4)
    }
}
