import SwiftUI
import UIKit

@main
struct GlobalPlayerApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var engine = PlayerEngine()
    @Environment(\.colorScheme) private var systemScheme

    var body: some Scene {
        WindowGroup {
            RootContainerView(engine: engine)
                .environmentObject(store)
                .environment(\.gpPalette, GpPalette.resolve(mode: store.settings.themeMode, seed: store.settings.accentSeed, systemScheme: systemScheme))
                .preferredColorScheme(preferredScheme)
                .onAppear {
                    engine.attach(store: store)
                }
        }
    }

    private var preferredScheme: ColorScheme? {
        switch store.settings.themeMode {
        case .system: return nil
        case .light: return .light
        case .dark, .amoled: return .dark
        }
    }
}

private enum AppTab: String, CaseIterable, Identifiable {
    case videos, music, iptv, streams, more
    var id: String { rawValue }
    var title: String {
        switch self {
        case .videos: return "Videos"
        case .music: return "Music"
        case .iptv: return "Live TV"
        case .streams: return "Streams"
        case .more: return "More"
        }
    }
    var icon: String {
        switch self {
        case .videos: return "play.rectangle.fill"
        case .music: return "music.note"
        case .iptv: return "tv.fill"
        case .streams: return "link"
        case .more: return "ellipsis.circle.fill"
        }
    }
}

struct RootContainerView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.horizontalSizeClass) private var sizeClass
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: PlayerEngine

    @State private var selectedTab: AppTab = .videos
    @State private var clipboardStreamURL: String? = nil

    var body: some View {
        Group {
            if sizeClass == .regular {
                // iPadOS split sidebar layout
                NavigationSplitView {
                    List(AppTab.allCases, selection: Binding(
                        get: { selectedTab },
                        set: { if let t = $0 { selectedTab = t } }
                    )) { tab in
                        Label(tab.title, systemImage: tab.icon)
                            .font(GpFont.semibold(15))
                            .tag(tab)
                    }
                    .navigationTitle("Global Player")
                    .tint(p.accent)
                } detail: {
                    tabContent(selectedTab)
                        .overlay(alignment: .bottom) {
                            if engine.currentItem != nil {
                                MiniPlayerBar(engine: engine) {
                                    if engine.currentItem?.isMusic == true { store.presentNowPlaying = true }
                                    else { store.presentVideoPlayer = true }
                                }
                                .padding(.horizontal, 16)
                                .padding(.bottom, 14)
                            }
                        }
                }
                .tint(p.accent)
            } else {
                // iPhone tabbed layout with floating MiniPlayerBar
                ZStack(alignment: .bottom) {
                    tabContent(selectedTab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    VStack(spacing: 8) {
                        MiniPlayerBar(engine: engine) {
                            if engine.currentItem?.isMusic == true { store.presentNowPlaying = true }
                            else { store.presentVideoPlayer = true }
                        }
                        floatingTabBar
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
        .fullScreenCover(isPresented: $store.presentVideoPlayer) {
            VideoPlayerView(engine: engine)
                .environmentObject(store)
                .environment(\.gpPalette, p)
        }
        .sheet(isPresented: $store.presentNowPlaying) {
            NowPlayingView(engine: engine)
                .environmentObject(store)
                .environment(\.gpPalette, p)
        }
        .sheet(isPresented: $store.showEqualizerSheet) {
            EqualizerSheet()
                .environmentObject(store)
                .environment(\.gpPalette, p)
        }
        .alert("Play copied link?", isPresented: Binding(
            get: { clipboardStreamURL != nil },
            set: { if !$0 { clipboardStreamURL = nil } }
        )) {
            Button("Play") {
                if let u = clipboardStreamURL {
                    let media = MediaItemModel(
                        id: u, urlString: u, title: "Clipboard Stream", subtitle: "Stream",
                        folderName: "Streams", fileExtension: "m3u8", durationSec: 0, sizeBytes: 0,
                        width: 0, height: 0, dateAdded: Date(), isMusic: false, artworkURL: nil
                    )
                    engine.playQueue([media], startIndex: 0)
                    store.presentVideoPlayer = true
                }
                clipboardStreamURL = nil
            }
            Button("Ignore", role: .cancel) { clipboardStreamURL = nil }
        } message: {
            Text(clipboardStreamURL ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            guard store.settings.clipboardLinkDetection else { return }
            if let str = UIPasteboard.general.string, FormatUtils.isSupportedStreamURL(str) {
                clipboardStreamURL = str.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        .onOpenURL { url in
            if url.isFileURL {
                let targetDir = url.pathExtension.lowercased() == "mp3" || url.pathExtension.lowercased() == "m4a"
                    ? store.musicDir : store.videosDir
                if let copied = try? store.importFile(from: url, into: targetDir),
                   let item = store.localVideos.first(where: { $0.url == copied }) ?? store.localMusic.first(where: { $0.url == copied }) {
                    engine.playQueue([item], startIndex: 0)
                    if item.isMusic { store.presentNowPlaying = true } else { store.presentVideoPlayer = true }
                }
            } else if FormatUtils.isSupportedStreamURL(url.absoluteString) {
                let media = MediaItemModel(
                    id: url.absoluteString, urlString: url.absoluteString, title: url.lastPathComponent.isEmpty ? "Stream" : url.lastPathComponent,
                    subtitle: "Opened URL", folderName: "Streams", fileExtension: url.pathExtension,
                    durationSec: 0, sizeBytes: 0, width: 0, height: 0, dateAdded: Date(), isMusic: false, artworkURL: nil
                )
                engine.playQueue([media], startIndex: 0)
                store.presentVideoPlayer = true
            }
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: AppTab) -> some View {
        switch tab {
        case .videos: VideosView(engine: engine)
        case .music: MusicView(engine: engine)
        case .iptv: IptvView(engine: engine)
        case .streams: StreamsView(engine: engine)
        case .more: MoreHubView(engine: engine)
        }
    }

    private var floatingTabBar: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases) { tab in
                let active = selectedTab == tab
                Button { selectedTab = tab } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 18, weight: active ? .bold : .regular))
                        Text(tab.title)
                            .font(active ? GpFont.bold(10) : GpFont.medium(10))
                    }
                    .foregroundColor(active ? p.accent : p.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(active ? p.accent.opacity(0.14) : Color.clear)
                    .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .background(p.surface.opacity(0.84))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(p.hairline, lineWidth: 1))
    }
}
