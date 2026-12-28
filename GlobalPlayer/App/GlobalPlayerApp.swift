import SwiftUI
import UIKit

@main
struct GlobalPlayerApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var engine = MediaPlayerEngine()
    @Environment(\.colorScheme) private var systemScheme

    var body: some Scene {
        WindowGroup {
            let palette = GpPalette.resolve(mode: store.themeMode, seed: store.accentSeed, systemScheme: systemScheme)
            RootShellView()
                .environmentObject(store)
                .environmentObject(engine)
                .environment(\.gpPalette, palette)
                .tint(palette.accent)
                .preferredColorScheme(
                    store.themeMode == .light ? .light : (store.themeMode == .system ? nil : .dark)
                )
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onAppear {
                    configureNativeBarAppearance(palette: palette)
                }
                .onChange(of: store.themeMode) { _ in
                    configureNativeBarAppearance(palette: GpPalette.resolve(mode: store.themeMode, seed: store.accentSeed, systemScheme: systemScheme))
                }
                .onChange(of: store.accentSeed) { _ in
                    configureNativeBarAppearance(palette: GpPalette.resolve(mode: store.themeMode, seed: store.accentSeed, systemScheme: systemScheme))
                }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u" || ext == "m3u8" {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
                let src = IptvSource(name: url.deletingPathExtension().lastPathComponent, type: .m3uFile, urlOrPath: url.lastPathComponent)
                store.iptvSources.append(src)
                let res = M3uParser.parse(content: text, sourceId: src.id)
                store.saveIptvCache(sourceId: src.id, items: res.items)
                store.showToast("Imported \(res.items.count) IPTV items")
            }
        } else if url.isFileURL {
            store.importMediaFiles(urls: [url])
        } else {
            let parsed = PipeURLParser.parse(url.absoluteString)
            let item = MediaItemModel(
                id: "open_\(abs(parsed.urlString.hashValue))",
                title: url.lastPathComponent.isEmpty ? "Stream" : url.lastPathComponent,
                uriString: parsed.urlString,
                isVideo: true,
                isRemote: true,
                httpHeaders: parsed.headers,
                sourceType: .stream
            )
            store.openVideo(item, queue: [item])
        }
    }

    private func configureNativeBarAppearance(palette: GpPalette) {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(palette.background)
        nav.shadowColor = .clear
        nav.titleTextAttributes = [
            .font: UIFont(name: "PlusJakartaSans-Bold", size: 17) ?? UIFont.boldSystemFont(ofSize: 17),
            .foregroundColor: UIColor(palette.textPrimary)
        ]
        nav.largeTitleTextAttributes = [
            .font: UIFont(name: "PlusJakartaSans-ExtraBold", size: 30) ?? UIFont.boldSystemFont(ofSize: 30),
            .foregroundColor: UIColor(palette.textPrimary)
        ]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav

        let tab = UITabBarAppearance()
        tab.configureWithDefaultBackground()
        tab.shadowColor = UIColor.clear
        UITabBar.appearance().standardAppearance = tab
        if #available(iOS 15.0, *) {
            UITabBar.appearance().scrollEdgeAppearance = tab
        }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case videos, music, iptv, streams, more
    var id: String { rawValue }
    var title: String {
        switch self {
        case .videos: return "Videos"
        case .music: return "Music"
        case .iptv: return "IPTV"
        case .streams: return "Streams"
        case .more: return "More"
        }
    }
    var icon: String {
        switch self {
        case .videos: return "film.stack"
        case .music: return "music.note"
        case .iptv: return "tv"
        case .streams: return "dot.radiowaves.left.and.right"
        case .more: return "square.grid.2x2"
        }
    }
}

struct RootShellView: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.horizontalSizeClass) private var sizeClass
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    @State private var selectedTab: AppTab = .videos

    var body: some View {
        ZStack(alignment: .top) {
            if sizeClass == .regular {
                // Native iPadOS NavigationSplitView sidebar
                NavigationSplitView {
                    List(AppTab.allCases, selection: Binding(
                        get: { Optional(selectedTab) },
                        set: { if let t = $0 { selectedTab = t } }
                    )) { tab in
                        Label(tab.title, systemImage: tab.icon)
                            .font(GpFont.semibold(15))
                            .tag(tab)
                    }
                    .listStyle(.sidebar)
                    .navigationTitle("Global Player")
                } detail: {
                    tabContent(selectedTab)
                        .safeAreaInset(edge: .bottom) {
                            miniBar
                        }
                }
            } else {
                // Native iPhone TabView (clean system translucent tab bar — zero chunky borders!)
                TabView(selection: $selectedTab) {
                    VideosView()
                        .safeAreaInset(edge: .bottom) { miniBar }
                        .tabItem { Label(AppTab.videos.title, systemImage: AppTab.videos.icon) }
                        .tag(AppTab.videos)

                    MusicView()
                        .safeAreaInset(edge: .bottom) { miniBar }
                        .tabItem { Label(AppTab.music.title, systemImage: AppTab.music.icon) }
                        .tag(AppTab.music)

                    IptvView()
                        .safeAreaInset(edge: .bottom) { miniBar }
                        .tabItem { Label(AppTab.iptv.title, systemImage: AppTab.iptv.icon) }
                        .tag(AppTab.iptv)

                    StreamsView()
                        .safeAreaInset(edge: .bottom) { miniBar }
                        .tabItem { Label(AppTab.streams.title, systemImage: AppTab.streams.icon) }
                        .tag(AppTab.streams)

                    ToolsHubView()
                        .safeAreaInset(edge: .bottom) { miniBar }
                        .tabItem { Label(AppTab.more.title, systemImage: AppTab.more.icon) }
                        .tag(AppTab.more)
                }
            }

            // Draggable Universal Floating Mini-Video PiP Window
            if engine.isFloatingPip && !store.isShowingVideoPlayer && engine.currentItem != nil {
                FloatingMiniPipOverlay()
                    .environmentObject(store)
                    .environmentObject(engine)
                    .zIndex(90)
            }

            // Toast Overlay
            if let msg = store.toastMessage {
                Text(msg)
                    .font(GpFont.semibold(13))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.84))
                    .clipShape(Capsule())
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(99)
            }
        }
        .animation(.spring(response: 0.28), value: store.toastMessage)
        .fullScreenCover(isPresented: $store.isShowingVideoPlayer) {
            VideoPlayerView()
                .environmentObject(store)
                .environmentObject(engine)
                .environment(\.gpPalette, p)
        }
        .sheet(isPresented: $store.isShowingNowPlaying) {
            NowPlayingView()
                .environmentObject(store)
                .environmentObject(engine)
                .environment(\.gpPalette, p)
        }
    }

    @ViewBuilder
    private var miniBar: some View {
        MiniPlayerBar {
            if let item = engine.currentItem {
                if item.isVideo {
                    engine.isFloatingPip = false
                    store.activeVideoItem = item
                    store.isShowingVideoPlayer = true
                } else {
                    store.isShowingNowPlaying = true
                }
            }
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: AppTab) -> some View {
        switch tab {
        case .videos: VideosView()
        case .music: MusicView()
        case .iptv: IptvView()
        case .streams: StreamsView()
        case .more: ToolsHubView()
        }
    }
}

struct FloatingMiniPipOverlay: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                ZStack(alignment: .topTrailing) {
                    Group {
                        if engine.activePipeline == .universal {
                            UniversalVideoSurface(engine: engine)
                        } else {
                            NativeVideoSurface(engine: engine, zoomMode: .fit)
                        }
                    }
                    .frame(width: 210, height: 120)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                    .onTapGesture {
                        engine.isFloatingPip = false
                        store.activeVideoItem = engine.currentItem
                        store.isShowingVideoPlayer = true
                    }

                    HStack(spacing: 6) {
                        Button { engine.togglePlayPause() } label: {
                            Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                                .frame(width: 26, height: 26).background(Color.black.opacity(0.65)).clipShape(Circle())
                        }.buttonStyle(.plain)
                        Button { engine.isFloatingPip = false; engine.stop() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                                .frame(width: 26, height: 26).background(Color.black.opacity(0.65)).clipShape(Circle())
                        }.buttonStyle(.plain)
                    }
                    .padding(6)
                }
                .offset(offset)
                .gesture(
                    DragGesture()
                        .onChanged { v in
                            offset = CGSize(width: dragStart.width + v.translation.width, height: dragStart.height + v.translation.height)
                        }
                        .onEnded { _ in dragStart = offset }
                )
                .padding(.trailing, 14)
                .padding(.bottom, 108)
            }
        }
    }
}
