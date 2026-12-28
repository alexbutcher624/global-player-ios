import SwiftUI
import Photos
import UniformTypeIdentifiers

struct VideosView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore

    @State private var selectedFolder: String? = nil
    @State private var showImportPicker = false
    @State private var showFolderPicker = false
    @State private var showSortSheet = false
    @State private var showSearch = false
    @State private var shareURL: URL? = nil

    private var groupedFolders: [(String, [MediaItemModel])] {
        var map: [String: [MediaItemModel]] = [:]
        for v in store.sortedVideos {
            map[v.folderName, default: []].append(v)
        }
        return map.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
    }

    private var visibleVideos: [MediaItemModel] {
        if let folder = selectedFolder {
            return store.sortedVideos.filter { $0.folderName == folder }
        }
        return store.sortedVideos
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                p.background.ignoresSafeArea()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        // Permission CTA Banner (shown only if Photos access not yet granted)
                        if store.photoAuthStatus == .notDetermined {
                            autoDetectBanner
                        }

                        // Continue Watching Horizontal Strip
                        if selectedFolder == nil && !store.continueWatchingVideos.isEmpty {
                            continueWatchingSection
                        }

                        // View Mode & Quick Actions Bar
                        HStack(spacing: 8) {
                            GpPillChip(
                                title: "Folders",
                                icon: "folder.fill",
                                selected: store.videoViewMode == .folders && selectedFolder == nil
                            ) {
                                selectedFolder = nil
                                store.videoViewMode = .folders
                            }
                            GpPillChip(
                                title: "All Videos",
                                icon: "film.fill",
                                selected: store.videoViewMode == .files && selectedFolder == nil
                            ) {
                                selectedFolder = nil
                                store.videoViewMode = .files
                            }
                            Spacer()
                            GpIconCircleButton(
                                icon: store.videoLayoutMode == .list ? "square.grid.2x2" : "list.bullet",
                                size: 34
                            ) {
                                withAnimation(.spring(response: 0.25)) {
                                    store.videoLayoutMode = store.videoLayoutMode == .list ? .grid : .list
                                }
                            }
                            GpIconCircleButton(icon: "arrow.up.arrow.down", size: 34) {
                                showSortSheet = true
                            }
                        }
                        .padding(.horizontal, 16)

                        if store.isScanningMedia && store.videos.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView().tint(p.accent)
                                Text("Scanning device videos…")
                                    .font(GpFont.medium(13.5))
                                    .foregroundColor(p.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        } else if store.videos.isEmpty {
                            EmptyStateView(
                                icon: "film.stack",
                                title: "No Videos Yet",
                                subtitle: "Grant Photo Library access to list your iPhone/iPad videos automatically, link a folder from Files/iCloud, or import MKV/MP4/AVI files.",
                                actionTitle: store.photoAuthStatus == .denied ? "Link Folder" : "Scan Photos",
                                action: {
                                    if store.photoAuthStatus == .denied { showFolderPicker = true }
                                    else { store.requestPhotosAndScan() }
                                },
                                secondaryTitle: "Import Files",
                                secondaryAction: { showImportPicker = true }
                            )
                        } else if store.videoViewMode == .folders && selectedFolder == nil {
                            foldersSection
                        } else {
                            if let folder = selectedFolder {
                                HStack {
                                    Button {
                                        selectedFolder = nil
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "chevron.left")
                                            Text("Folders")
                                        }
                                        .font(GpFont.semibold(13.5))
                                        .foregroundColor(p.accent)
                                    }
                                    .buttonStyle(.plain)
                                    Spacer()
                                    Text("\(folder) · \(visibleVideos.count)")
                                        .font(GpFont.medium(12.5))
                                        .foregroundColor(p.textSecondary)
                                }
                                .padding(.horizontal, 16)
                            }
                            if store.videoLayoutMode == .grid {
                                videosGrid(visibleVideos)
                            } else {
                                videosList(visibleVideos)
                            }
                        }

                        Spacer(minLength: 96)
                    }
                    .padding(.top, 8)
                }
                .refreshable {
                    await store.scanAllMediaSources()
                }

                // Floating Play-Last FAB
                if let last = store.lastPlayedMedia, last.isVideo {
                    Button {
                        store.openVideo(last, queue: store.sortedVideos.isEmpty ? [last] : store.sortedVideos)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(p.onAccent)
                            .frame(width: 54, height: 54)
                            .background(p.accent)
                            .clipShape(Circle())
                            .shadow(color: p.accent.opacity(0.4), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 18)
                    .padding(.bottom, 18)
                }
            }
            .navigationTitle("Videos")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(p.textPrimary)
                    }
                    Menu {
                        Button {
                            showImportPicker = true
                        } label: {
                            Label("Import Video Files", systemImage: "plus.circle")
                        }
                        Button {
                            showFolderPicker = true
                        } label: {
                            Label("Link Folder (Auto-Scan)", systemImage: "folder.badge.plus")
                        }
                        Button {
                            store.requestPhotosAndScan()
                        } label: {
                            Label("Refresh Photo Library", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            Task { await store.scanAllMediaSources() }
                        } label: {
                            Label("Rescan All Sources", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(p.textPrimary)
                    }
                }
            }
            .sheet(isPresented: $showImportPicker) {
                DocumentPicker(types: [.movie, .video, .data], allowsMultipleSelection: true) { urls in
                    store.importMediaFiles(urls: urls)
                }
            }
            .sheet(isPresented: $showFolderPicker) {
                DocumentPicker(types: [.folder], allowsMultipleSelection: false) { urls in
                    if let url = urls.first { store.addLinkedFolder(url: url) }
                }
            }
            .sheet(isPresented: $showSortSheet) { sortSheet }
            .sheet(isPresented: $showSearch) {
                ScopedSearchView(initialScope: .videos)
            }
            .sheet(item: $shareURL) { url in
                ShareSheet(items: [url])
            }
        }
    }

    private var autoDetectBanner: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(p.accent.opacity(0.16)).frame(width: 42, height: 42)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(p.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-Detect Device Videos")
                    .font(GpFont.bold(14))
                    .foregroundColor(p.textPrimary)
                Text("Allow Photos access to automatically show all videos stored on your iPhone/iPad.")
                    .font(GpFont.regular(12))
                    .foregroundColor(p.textSecondary)
            }
            Spacer()
            Button {
                store.requestPhotosAndScan()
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

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Watching")
                .font(GpFont.bold(15.5))
                .foregroundColor(p.textPrimary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(store.continueWatchingVideos.prefix(10)) { v in
                        Button {
                            store.openVideo(v, queue: store.sortedVideos)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottom) {
                                    VideoThumbnailView(item: v, width: 176, height: 100, cornerRadius: 12)
                                    if let pos = store.watchPositions[v.id], pos.durationMs > 0 {
                                        GeometryReader { geo in
                                            Rectangle()
                                                .fill(p.accent)
                                                .frame(width: geo.size.width * CGFloat(min(1, Double(pos.positionMs) / Double(pos.durationMs))), height: 3)
                                        }
                                        .frame(height: 3)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Text(v.title)
                                    .font(GpFont.semibold(12.5))
                                    .foregroundColor(p.textPrimary)
                                    .lineLimit(1)
                                    .frame(width: 176, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var foldersSection: some View {
        VStack(spacing: 10) {
            ForEach(groupedFolders, id: \.0) { folderName, items in
                Button {
                    selectedFolder = folderName
                } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(p.accent.opacity(0.14))
                                .frame(width: 54, height: 48)
                            Image(systemName: folderName == "Photo Library" ? "photo.on.rectangle" : "folder.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(p.accent)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(folderName)
                                .font(GpFont.semibold(15))
                                .foregroundColor(p.textPrimary)
                                .lineLimit(1)
                            Text("\(items.count) video\(items.count == 1 ? "" : "s")")
                                .font(GpFont.regular(12.5))
                                .foregroundColor(p.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(p.textTertiary)
                    }
                    .padding(12)
                    .gpCard()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private func videosList(_ items: [MediaItemModel]) -> some View {
        VStack(spacing: 10) {
            ForEach(items) { item in
                Button {
                    store.openVideo(item, queue: items)
                } label: {
                    HStack(spacing: 12) {
                        ZStack(alignment: .bottomTrailing) {
                            VideoThumbnailView(item: item, width: 118, height: 68, cornerRadius: 11)
                            if item.durationMs > 0 {
                                Text(Formatters.duration(item.durationMs))
                                    .font(GpFont.bold(10))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.75))
                                    .clipShape(Capsule())
                                    .padding(5)
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(GpFont.semibold(14))
                                .foregroundColor(p.textPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            HStack(spacing: 6) {
                                if !item.resolutionLabel.isEmpty {
                                    BadgePill(text: item.resolutionLabel, color: p.accent)
                                }
                                if !item.codecLabel.isEmpty {
                                    Text(item.codecLabel)
                                        .font(GpFont.semibold(10.5))
                                        .foregroundColor(p.textSecondary)
                                }
                                if item.sizeBytes > 0 {
                                    Text(Formatters.fileSize(item.sizeBytes))
                                        .font(GpFont.regular(11.5))
                                        .foregroundColor(p.textTertiary)
                                }
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(10)
                    .gpCard()
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button { store.openVideo(item, queue: items) } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    if item.sourceType == .sandbox, let u = URL(string: item.uriString) {
                        Button { shareURL = u } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        Button(role: .destructive) { store.deleteLocalMedia(item) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func videosGrid(_ items: [MediaItemModel]) -> some View {
        let cols = [GridItem(.adaptive(minimum: 160), spacing: 12)]
        return LazyVGrid(columns: cols, spacing: 14) {
            ForEach(items) { item in
                Button {
                    store.openVideo(item, queue: items)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        ZStack(alignment: .bottomTrailing) {
                            VideoThumbnailView(item: item, width: 170, height: 98, cornerRadius: 12)
                                .frame(maxWidth: .infinity)
                            if item.durationMs > 0 {
                                Text(Formatters.duration(item.durationMs))
                                    .font(GpFont.bold(10))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.75))
                                    .clipShape(Capsule())
                                    .padding(6)
                            }
                        }
                        Text(item.title)
                            .font(GpFont.semibold(13))
                            .foregroundColor(p.textPrimary)
                            .lineLimit(2)
                        HStack(spacing: 5) {
                            Text(item.codecLabel.isEmpty ? item.sourceType.label : item.codecLabel)
                                .font(GpFont.medium(11))
                                .foregroundColor(p.textSecondary)
                            if item.sizeBytes > 0 {
                                Text("· \(Formatters.fileSize(item.sizeBytes))")
                                    .font(GpFont.regular(11))
                                    .foregroundColor(p.textTertiary)
                            }
                        }
                    }
                    .padding(8)
                    .gpCard()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private var sortSheet: some View {
        NavigationStack {
            List {
                Section("View As") {
                    Picker("View", selection: $store.videoViewMode) {
                        ForEach(VideoViewMode.allCases) { m in Text(m.label).tag(m) }
                    }.pickerStyle(.segmented)
                    Picker("Layout", selection: $store.videoLayoutMode) {
                        ForEach(LayoutMode.allCases) { m in Text(m.label).tag(m) }
                    }.pickerStyle(.segmented)
                }
                Section("Sort By") {
                    ForEach(SortField.allCases) { f in
                        Button {
                            if store.videoSortField == f { store.videoSortAscending.toggle() }
                            else { store.videoSortField = f }
                        } label: {
                            HStack {
                                Text(f.label).font(GpFont.medium(14.5)).foregroundColor(p.textPrimary)
                                Spacer()
                                if store.videoSortField == f {
                                    Image(systemName: store.videoSortAscending ? "arrow.up" : "arrow.down")
                                        .foregroundColor(p.accent)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("View & Sort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showSortSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
