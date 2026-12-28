import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct VideosView: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var selectedChip = "All"
    @State private var selectedFolder: String? = nil
    @State private var showSortSheet = false
    @State private var showFileImporter = false
    @State private var showSearch = false
    @State private var pickedPhoto: PhotosPickerItem? = nil
    @State private var shareURL: URL? = nil

    private let chips = ["All", "Recently added", "Recently played", "Favorites", "4K/HDR"]

    private var continueWatching: [MediaItemModel] {
        store.localVideos.filter { item in
            guard let pr = store.progressMap[item.id] else { return false }
            return pr.positionSec > 5 && (pr.durationSec <= 0 || pr.positionSec < pr.durationSec * 0.92)
        }.sorted {
            (store.progressMap[$0.id]?.lastPlayedAt ?? .distantPast) > (store.progressMap[$1.id]?.lastPlayedAt ?? .distantPast)
        }
    }

    private var filteredVideos: [MediaItemModel] {
        var list = store.localVideos
        if let folder = selectedFolder {
            list = list.filter { $0.folderName == folder }
        }
        switch selectedChip {
        case "Recently added":
            list.sort { $0.dateAdded > $1.dateAdded }
        case "Recently played":
            list = list.filter { (store.progressMap[$0.id]?.positionSec ?? 0) > 0 }
                .sorted { (store.progressMap[$0.id]?.lastPlayedAt ?? .distantPast) > (store.progressMap[$1.id]?.lastPlayedAt ?? .distantPast) }
        case "Favorites":
            list = list.filter { store.progressMap[$0.id]?.isFavorite == true }
        case "4K/HDR":
            list = list.filter { $0.width >= 3840 || $0.height >= 2160 }
        default:
            break
        }
        switch store.settings.videoSortField {
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .dateAdded: list.sort { $0.dateAdded < $1.dateAdded }
        case .duration: list.sort { $0.durationSec < $1.durationSec }
        case .size: list.sort { $0.sizeBytes < $1.sizeBytes }
        }
        if !store.settings.videoSortAscending { list.reverse() }
        return list
    }

    private var folders: [(name: String, count: Int, size: Int64)] {
        let grouped = Dictionary(grouping: store.localVideos, by: { $0.folderName })
        return grouped.map { ($0.key, $0.value.count, $0.value.reduce(0) { $0 + $1.sizeBytes }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var lastPlayedVideo: MediaItemModel? {
        if let id = store.settings.lastPlayedId, let hit = store.localVideos.first(where: { $0.id == id }) {
            return hit
        }
        return continueWatching.first
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if selectedFolder != nil {
                                Button { selectedFolder = nil } label: {
                                    Text("← All Folders")
                                        .font(GpFont.semibold(12.5))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(p.accent).foregroundColor(p.onAccent)
                                        .clipShape(Capsule())
                                }
                            }
                            ForEach(chips, id: \.self) { chip in
                                Button { selectedChip = chip } label: {
                                    Text(chip)
                                        .font(GpFont.semibold(12.5))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(selectedChip == chip ? p.accent : p.surfaceHigh)
                                        .foregroundColor(selectedChip == chip ? p.onAccent : p.textPrimary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }

                    if store.localVideos.isEmpty {
                        EmptyStateView(
                            icon: "play.rectangle.on.rectangle",
                            title: "No local videos yet",
                            subtitle: "Import videos from Files or Photos, or drop files into Global Player in the iOS Files app.",
                            actionTitle: "Import Videos",
                            action: { showFileImporter = true }
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                if !continueWatching.isEmpty && selectedFolder == nil && selectedChip == "All" {
                                    Text("Continue Watching")
                                        .font(GpFont.bold(16))
                                        .foregroundColor(p.textPrimary)
                                        .padding(.horizontal)
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 12) {
                                            ForEach(continueWatching.prefix(10)) { item in
                                                continueCard(item)
                                            }
                                        }
                                        .padding(.horizontal)
                                    }
                                }

                                if store.settings.videoViewMode == .folders && selectedFolder == nil && selectedChip == "All" {
                                    ForEach(folders, id: \.name) { folder in
                                        folderRow(name: folder.name, count: folder.count, size: folder.size)
                                    }
                                } else if store.settings.videoLayoutMode == .grid {
                                    let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: max(2, min(4, store.settings.gridColumns)))
                                    LazyVGrid(columns: cols, spacing: 12) {
                                        ForEach(Array(filteredVideos.enumerated()), id: \.element.id) { idx, item in
                                            videoGridCard(item: item, idx: idx)
                                        }
                                    }
                                    .padding(.horizontal)
                                } else {
                                    ForEach(Array(filteredVideos.enumerated()), id: \.element.id) { idx, item in
                                        videoListRow(item: item, idx: idx)
                                    }
                                }
                            }
                            .padding(.top, 4)
                            .padding(.bottom, 140)
                        }
                        .refreshable { store.rescanSandboxMedia() }
                    }
                }
                .background(p.background.ignoresSafeArea())

                if store.settings.showFloatingLastPlayedFab, let last = lastPlayedVideo {
                    Button {
                        let idx = store.localVideos.firstIndex(where: { $0.id == last.id }) ?? 0
                        let start = store.progressMap[last.id]?.positionSec ?? 0
                        engine.playQueue(store.localVideos, startIndex: idx, startSec: start)
                        store.presentVideoPlayer = true
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(p.onAccent)
                            .frame(width: 56, height: 56)
                            .background(p.accent)
                            .clipShape(Circle())
                            .shadow(color: p.accent.opacity(0.4), radius: 10, y: 4)
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, 128)
                }
            }
            .navigationTitle(selectedFolder ?? "Videos")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                    Button { showSortSheet = true } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    Menu {
                        Button("Import from Files", systemImage: "folder.badge.plus") { showFileImporter = true }
                        PhotosPicker(selection: $pickedPhoto, matching: .videos) {
                            Label("Import from Photos", systemImage: "photo.on.rectangle")
                        }
                        Button("Rescan Library", systemImage: "arrow.clockwise") { store.rescanSandboxMedia() }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                }
            }
            .sheet(isPresented: $showSearch) { ScopedSearchView(initialScope: .videos, engine: engine) }
            .sheet(isPresented: $showSortSheet) { sortOptionsSheet }
            .sheet(isPresented: $showFileImporter) {
                DocumentPicker(types: [.movie, .video, .mpeg4Movie, .quickTimeMovie, .avi], allowsMultiple: true) { urls in
                    for u in urls { _ = try? store.importFile(from: u, into: store.videosDir) }
                }
            }
            .onChange(of: pickedPhoto) { newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let out = store.videosDir.appendingPathComponent("Photo_\(Int(Date().timeIntervalSince1970)).mp4")
                        try? data.write(to: out)
                        await MainActor.run { store.rescanSandboxMedia() }
                    }
                }
            }
            .sheet(item: Binding(
                get: { shareURL.map { ShareableURL(url: $0) } },
                set: { shareURL = $0?.url }
            )) { item in
                ShareSheet(items: [item.url])
            }
        }
    }

    private func continueCard(_ item: MediaItemModel) -> some View {
        let pr = store.progressMap[item.id]
        let frac = (pr?.durationSec ?? 0) > 0 ? min(1, max(0, (pr?.positionSec ?? 0) / (pr?.durationSec ?? 1))) : 0
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(p.surfaceHigh)
                    .frame(width: 200, height: 112)
                    .overlay(Image(systemName: "play.fill").font(.title2).foregroundColor(p.accent))
                Rectangle()
                    .fill(p.accent)
                    .frame(width: 200 * frac, height: 3.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(item.title).font(GpFont.semibold(13)).foregroundColor(p.textPrimary).lineLimit(1).frame(width: 200, alignment: .leading)
        }
        .onTapGesture {
            let idx = store.localVideos.firstIndex(where: { $0.id == item.id }) ?? 0
            engine.playQueue(store.localVideos, startIndex: idx, startSec: pr?.positionSec ?? 0)
            store.presentVideoPlayer = true
        }
    }

    private func folderRow(name: String, count: Int, size: Int64) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(p.accent.opacity(0.14))
                    .frame(width: 52, height: 44)
                Image(systemName: "folder.fill").font(.title3).foregroundColor(p.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(GpFont.semibold(15)).foregroundColor(p.textPrimary)
                Text("\(count) video\(count == 1 ? "" : "s") • \(FormatUtils.fileSize(size))")
                    .font(GpFont.regular(12)).foregroundColor(p.textSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundColor(p.textSecondary)
        }
        .padding(12)
        .background(p.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(p.hairline, lineWidth: 1))
        .padding(.horizontal)
        .contentShape(Rectangle())
        .onTapGesture { selectedFolder = name }
    }

    private func videoListRow(item: MediaItemModel, idx: Int) -> some View {
        let isFav = store.progressMap[item.id]?.isFavorite == true
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(p.surfaceHigh)
                    .frame(width: 96, height: 60)
                Image(systemName: "film").foregroundColor(p.accent)
                if store.settings.showFieldExtension {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            BadgePill(text: item.fileExtension.uppercased(), color: .black.opacity(0.75))
                                .padding(4)
                        }
                    }
                }
            }
            .frame(width: 96, height: 60)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(GpFont.semibold(14)).foregroundColor(p.textPrimary).lineLimit(2)
                HStack(spacing: 6) {
                    if store.settings.showFieldSize {
                        Text(FormatUtils.fileSize(item.sizeBytes)).font(GpFont.regular(11.5)).foregroundColor(p.textSecondary)
                    }
                    if store.settings.showFieldPath {
                        Text("• \(item.folderName)").font(GpFont.regular(11.5)).foregroundColor(p.textSecondary).lineLimit(1)
                    }
                }
            }
            Spacer()
            if isFav { Image(systemName: "heart.fill").foregroundColor(p.accent).font(.caption) }
            Menu {
                Button("Play") {
                    engine.playQueue(filteredVideos, startIndex: idx, startSec: store.progressMap[item.id]?.positionSec ?? 0)
                    store.presentVideoPlayer = true
                }
                Button(isFav ? "Unfavorite" : "Favorite") { store.toggleFavorite(id: item.id) }
                if let u = item.url { Button("Share") { shareURL = u } }
                Button("Delete", role: .destructive) { store.deleteItem(item) }
            } label: {
                Image(systemName: "ellipsis").foregroundColor(p.textSecondary).padding(8)
            }
        }
        .padding(10)
        .background(p.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(p.hairline, lineWidth: 1))
        .padding(.horizontal)
        .contentShape(Rectangle())
        .onTapGesture {
            engine.playQueue(filteredVideos, startIndex: idx, startSec: store.progressMap[item.id]?.positionSec ?? 0)
            store.presentVideoPlayer = true
        }
    }

    private func videoGridCard(item: MediaItemModel, idx: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(p.surfaceHigh)
                    .aspectRatio(16/10, contentMode: .fit)
                Image(systemName: "play.fill").foregroundColor(p.accent)
            }
            Text(item.title).font(GpFont.semibold(13)).foregroundColor(p.textPrimary).lineLimit(1)
            Text(FormatUtils.fileSize(item.sizeBytes)).font(GpFont.regular(11)).foregroundColor(p.textSecondary)
        }
        .onTapGesture {
            engine.playQueue(filteredVideos, startIndex: idx, startSec: store.progressMap[item.id]?.positionSec ?? 0)
            store.presentVideoPlayer = true
        }
    }

    private var sortOptionsSheet: some View {
        NavigationStack {
            Form {
                Section("View & Layout") {
                    Picker("View Mode", selection: $store.settings.videoViewMode) {
                        ForEach(VideoViewMode.allCases) { m in Text(m.label).tag(m) }
                    }.pickerStyle(.segmented)
                    Picker("Layout", selection: $store.settings.videoLayoutMode) {
                        ForEach(LayoutMode.allCases) { m in Text(m.label).tag(m) }
                    }.pickerStyle(.segmented)
                }
                Section("Sort") {
                    Picker("Sort By", selection: $store.settings.videoSortField) {
                        ForEach(SortField.allCases) { f in Text(f.label).tag(f) }
                    }
                    Toggle("Ascending / Oldest First", isOn: $store.settings.videoSortAscending).tint(p.accent)
                }
                Section("Display Fields") {
                    Toggle("Show file extension", isOn: $store.settings.showFieldExtension).tint(p.accent)
                    Toggle("Show file size", isOn: $store.settings.showFieldSize).tint(p.accent)
                    Toggle("Show folder path", isOn: $store.settings.showFieldPath).tint(p.accent)
                    Toggle("Floating play-last button", isOn: $store.settings.showFloatingLastPlayedFab).tint(p.accent)
                }
            }
            .navigationTitle("View & Sort Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSortSheet = false } } }
        }
    }
}

private struct ShareableURL: Identifiable {
    let id = UUID()
    let url: URL
}
