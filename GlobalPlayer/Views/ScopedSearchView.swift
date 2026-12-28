import SwiftUI

struct ScopedSearchView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    @State private var scope: SearchScope
    @State private var query = ""
    @FocusState private var focused: Bool

    init(initialScope: SearchScope) {
        _scope = State(initialValue: initialScope)
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var videoResults: [MediaItemModel] {
        guard (scope == .all || scope == .videos), !trimmed.isEmpty else { return [] }
        return store.videos.filter {
            $0.title.lowercased().contains(trimmed) || $0.folderName.lowercased().contains(trimmed)
        }
    }

    private var musicResults: [MediaItemModel] {
        guard (scope == .all || scope == .music), !trimmed.isEmpty else { return [] }
        return store.musicTracks.filter {
            $0.title.lowercased().contains(trimmed) ||
            $0.artist.lowercased().contains(trimmed) ||
            $0.album.lowercased().contains(trimmed)
        }
    }

    private var iptvResults: [PlaylistItem] {
        guard (scope == .all || scope == .iptv), !trimmed.isEmpty else { return [] }
        return Array(store.iptvItems.filter {
            $0.title.lowercased().contains(trimmed) || $0.group.lowercased().contains(trimmed)
        }.prefix(80))
    }

    private var streamResults: [RecentStream] {
        guard (scope == .all || scope == .streams), !trimmed.isEmpty else { return [] }
        return store.recentStreams.filter {
            $0.title.lowercased().contains(trimmed) || $0.urlString.lowercased().contains(trimmed)
        }
    }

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
                            .submitLabel(.search)
                            .onSubmit {
                                store.recordSearchQuery(query, scope: scope)
                            }
                        if !query.isEmpty {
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
                            GpPillChip(title: s.label, selected: scope == s) { scope = s }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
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
                                    subtitle: "Results are strictly scoped to \(scope.label) so nothing gets mixed up."
                                )
                            }
                        } else if !hasResults {
                            EmptyStateView(
                                icon: "magnifyingglass",
                                title: "No Results",
                                subtitle: "Nothing matched \"\(query)\" in \(scope.label)."
                            )
                        } else {
                            if !videoResults.isEmpty {
                                sectionTitle("Videos (\(videoResults.count))")
                                ForEach(videoResults.prefix(50)) { v in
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
                                ForEach(musicResults.prefix(50)) { m in
                                    Button {
                                        store.recordSearchQuery(query, scope: scope)
                                        let queueSnap = musicResults
                                        let st = store
                                        let en = engine
                                        dismiss()
                                        Task {
                                            if let url = await st.resolvePlayableURL(for: m) {
                                                en.applySettings(store: st)
                                                en.load(item: m, queue: queueSnap, resolvedURL: url, preferredMode: st.engineMode)
                                                st.isShowingNowPlaying = true
                                            }
                                        }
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
                                sectionTitle("Playlists (\(iptvResults.count))")
                                ForEach(iptvResults) { ch in
                                    Button {
                                        store.recordSearchQuery(query, scope: scope)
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
                                                Text(ch.group).font(GpFont.regular(12)).foregroundColor(p.textSecondary)
                                            }
                                            Spacer()
                                            if let b = ch.drmBadge { BadgePill(text: b, color: p.warning, textColor: .black) }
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
            }
            .padding(.top, 8)
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(GpFont.bold(13.5))
            .foregroundColor(p.textSecondary)
            .padding(.top, 4)
    }
}
