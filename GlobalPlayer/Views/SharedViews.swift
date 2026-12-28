import SwiftUI
import UniformTypeIdentifiers
import Photos
import MediaPlayer
import AVFoundation

// MARK: - Thumbnail Cache
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()
    private let imageManager = PHCachingImageManager()

    func get(_ key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func set(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }

    func loadPhotoThumbnail(localId: String, size: CGSize, completion: @escaping (UIImage?) -> Void) {
        let key = "ph_\(localId)_\(Int(size.width))x\(Int(size.height))"
        if let hit = get(key) { completion(hit); return }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil)
        guard let asset = fetch.firstObject else { completion(nil); return }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.isNetworkAccessAllowed = true
        opts.resizeMode = .fast
        imageManager.requestImage(
            for: asset,
            targetSize: CGSize(width: size.width * 2, height: size.height * 2),
            contentMode: .aspectFill,
            options: opts
        ) { img, _ in
            if let img { self.set(img, for: key) }
            DispatchQueue.main.async { completion(img) }
        }
    }

    func loadFileThumbnail(url: URL, completion: @escaping (UIImage?) -> Void) {
        let key = "file_\(url.path)"
        if let hit = get(key) { completion(hit); return }
        DispatchQueue.global(qos: .utility).async {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 270)
            let time = CMTime(seconds: 1.5, preferredTimescale: 600)
            let img = (try? gen.copyCGImage(at: time, actualTime: nil)).map { UIImage(cgImage: $0) }
            if let img { self.set(img, for: key) }
            DispatchQueue.main.async { completion(img) }
        }
    }
}

struct VideoThumbnailView: View {
    @Environment(\.gpPalette) private var p
    let item: MediaItemModel
    var width: CGFloat = 124
    var height: CGFloat = 72
    var cornerRadius: CGFloat = 12

    @State private var image: UIImage? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(p.surfaceHigh)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: item.isLive ? "dot.radiowaves.left.and.right" : "film")
                    .font(.system(size: min(width, height) * 0.3, weight: .medium))
                    .foregroundColor(p.textTertiary)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear(perform: load)
    }

    private func load() {
        guard image == nil else { return }
        if let localId = item.phAssetLocalId {
            ThumbnailCache.shared.loadPhotoThumbnail(localId: localId, size: CGSize(width: width, height: height)) { img in
                self.image = img
            }
        } else if !item.isRemote, let url = URL(string: item.uriString), url.isFileURL {
            ThumbnailCache.shared.loadFileThumbnail(url: url) { img in
                self.image = img
            }
        }
    }
}

struct MusicArtworkView: View {
    @Environment(\.gpPalette) private var p
    let item: MediaItemModel
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 10

    @State private var artwork: UIImage? = nil

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [p.accent.opacity(0.32), p.surfaceHigh],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundColor(p.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear(perform: load)
    }

    private func load() {
        guard artwork == nil, let pid = item.mediaLibraryPersistentId else { return }
        let pred = MPMediaPropertyPredicate(value: pid, forProperty: MPMediaItemPropertyPersistentID)
        let query = MPMediaQuery(filterPredicates: [pred])
        if let img = query.items?.first?.artwork?.image(at: CGSize(width: size * 2.5, height: size * 2.5)) {
            artwork = img
        }
    }
}

// MARK: - Cinema Seek Bar (thin, modern, draggable)
struct CinemaSeekBar: View {
    @Environment(\.gpPalette) private var p
    let currentMs: Int64
    let durationMs: Int64
    var abStartMs: Int64? = nil
    var abEndMs: Int64? = nil
    var accent: Color? = nil
    var onSeek: (Int64) -> Void

    @State private var isDragging = false
    @State private var dragFraction: Double = 0

    private var activeFraction: Double {
        if isDragging { return dragFraction }
        guard durationMs > 0 else { return 0 }
        return min(1, max(0, Double(currentMs) / Double(durationMs)))
    }

    var body: some View {
        let color = accent ?? p.accent
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let trackH: CGFloat = isDragging ? 5.5 : 3.5
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: trackH)
                if let a = abStartMs, let b = abEndMs, durationMs > 0, b > a {
                    let startX = w * CGFloat(Double(a) / Double(durationMs))
                    let segW = max(2, w * CGFloat(Double(b - a) / Double(durationMs)))
                    Capsule()
                        .fill(p.warning.opacity(0.8))
                        .frame(width: segW, height: trackH)
                        .offset(x: startX)
                }
                Capsule()
                    .fill(color)
                    .frame(width: max(0, w * CGFloat(activeFraction)), height: trackH)
                Circle()
                    .fill(.white)
                    .frame(width: isDragging ? 18 : 12, height: isDragging ? 18 : 12)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .offset(x: max(0, min(w - (isDragging ? 18 : 12), w * CGFloat(activeFraction) - (isDragging ? 9 : 6))))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        dragFraction = min(1, max(0, Double(value.location.x / w)))
                    }
                    .onEnded { value in
                        let frac = min(1, max(0, Double(value.location.x / w)))
                        isDragging = false
                        if durationMs > 0 {
                            onSeek(Int64(Double(durationMs) * frac))
                        }
                    }
            )
            .overlay(alignment: .top) {
                if isDragging && durationMs > 0 {
                    Text(Formatters.duration(Int64(Double(durationMs) * dragFraction)))
                        .font(GpFont.bold(11.5))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .offset(y: -30)
                }
            }
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.12), value: isDragging)
    }
}

// MARK: - Clean Native Mini Player Bar (no chunky border!)
struct MiniPlayerBar: View {
    @Environment(\.gpPalette) private var p
    @EnvironmentObject private var engine: MediaPlayerEngine
    @EnvironmentObject private var store: AppStore
    var onExpand: () -> Void

    var body: some View {
        if let item = engine.currentItem, !store.isShowingVideoPlayer {
            VStack(spacing: 0) {
                GeometryReader { geo in
                    let frac = engine.durationMs > 0 ? min(1, max(0, Double(engine.currentTimeMs) / Double(engine.durationMs))) : 0
                    Rectangle()
                        .fill(p.accent)
                        .frame(width: geo.size.width * CGFloat(frac), height: 2)
                }
                .frame(height: 2)

                HStack(spacing: 12) {
                    if item.isVideo {
                        VideoThumbnailView(item: item, width: 48, height: 34, cornerRadius: 7)
                    } else {
                        MusicArtworkView(item: item, size: 40, cornerRadius: 8)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(GpFont.semibold(13.5))
                            .foregroundColor(p.textPrimary)
                            .lineLimit(1)
                        Text(item.isLive ? "LIVE · \(engine.activeBackend.rawValue)" : (item.artist.isEmpty ? engine.activeBackend.rawValue : item.artist))
                            .font(GpFont.regular(11.5))
                            .foregroundColor(p.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        engine.togglePlayPause()
                    } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(p.textPrimary)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    Button {
                        engine.stop()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(p.textSecondary)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.black.opacity(p.isDark ? 0.35 : 0.08), radius: 10, y: 3)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .onTapGesture(perform: onExpand)
        }
    }
}

// MARK: - Real 10-Band VLC Equalizer Sheet
struct EqualizerSheet: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var engine: MediaPlayerEngine

    private let presets: [(String, Float, [Float])] = [
        ("Flat", 0, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Bass", 2, [7, 6, 4.5, 2, 0, -1, 0, 1, 2, 2.5]),
        ("Vocal", 1, [-2, -2, -1, 1.5, 4, 4.5, 3, 1, 0, -1]),
        ("Cinema", 2, [4.5, 3, 1, 0, 1, 2.5, 3.5, 3, 2, 1.5]),
        ("Rock", 1.5, [5, 4, 2.5, -1, -2, 0.5, 3, 4.5, 5, 5]),
        ("Pop", 1, [-1, 1.5, 3.5, 4, 2.5, 0, -1, 1, 2.5, 3]),
        ("Treble", 0, [-2, -1.5, -1, 0, 1, 2.5, 4.5, 6, 7, 7.5]),
        ("Night", 3, [2, 1.5, 1, 2, 3.5, 3, 1, -1, -2, -2])
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Live 10-band equalizer powered by libVLC. Adjusts audio immediately during VLC playback.")
                        .font(GpFont.regular(12.5))
                        .foregroundColor(p.textSecondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(presets, id: \.0) { preset in
                                GpPillChip(
                                    title: preset.0,
                                    selected: store.eqPresetName == preset.0
                                ) {
                                    store.eqPresetName = preset.0
                                    store.vlcPreampDb = preset.1
                                    store.vlcEqBands = preset.2
                                    engine.setEqualizer(bands: preset.2, preamp: preset.1)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Preamp")
                                .font(GpFont.semibold(13.5))
                                .foregroundColor(p.textPrimary)
                            Spacer()
                            Text(String(format: "%+.1f dB", store.vlcPreampDb))
                                .font(GpFont.medium(12.5))
                                .foregroundColor(p.accent)
                        }
                        Slider(value: Binding(
                            get: { Double(store.vlcPreampDb) },
                            set: { v in
                                store.eqPresetName = "Custom"
                                store.vlcPreampDb = Float(v)
                                engine.setEqualizer(bands: store.vlcEqBands, preamp: store.vlcPreampDb)
                            }
                        ), in: -12...12, step: 0.5)
                        .tint(p.accent)
                    }
                    .padding(14)
                    .gpCard()

                    VStack(spacing: 12) {
                        ForEach(0..<10, id: \.self) { idx in
                            HStack(spacing: 12) {
                                Text("\(AppConstants.eqFrequencies[idx]) Hz")
                                    .font(GpFont.semibold(11.5))
                                    .foregroundColor(p.textSecondary)
                                    .frame(width: 52, alignment: .leading)
                                Slider(value: Binding(
                                    get: { Double(store.vlcEqBands.indices.contains(idx) ? store.vlcEqBands[idx] : 0) },
                                    set: { v in
                                        var copy = store.vlcEqBands
                                        if copy.count != 10 { copy = Array(repeating: 0, count: 10) }
                                        copy[idx] = Float(v)
                                        store.eqPresetName = "Custom"
                                        store.vlcEqBands = copy
                                        engine.setEqualizer(bands: copy, preamp: store.vlcPreampDb)
                                    }
                                ), in: -15...15, step: 0.5)
                                .tint(p.accent)
                                Text(String(format: "%+.0f", store.vlcEqBands.indices.contains(idx) ? store.vlcEqBands[idx] : 0))
                                    .font(GpFont.medium(11.5))
                                    .foregroundColor(p.textPrimary)
                                    .frame(width: 30, alignment: .trailing)
                            }
                        }
                    }
                    .padding(14)
                    .gpCard()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Volume Boost (VLC)")
                                .font(GpFont.semibold(13.5))
                                .foregroundColor(p.textPrimary)
                            Spacer()
                            Text("\(engine.volumeBoostPercent)%")
                                .font(GpFont.bold(13))
                                .foregroundColor(engine.volumeBoostPercent > 100 ? p.warning : p.accent)
                        }
                        Slider(value: Binding(
                            get: { Double(engine.volumeBoostPercent) },
                            set: { engine.setVolumeBoost(Int($0)) }
                        ), in: 0...200, step: 5)
                        .tint(engine.volumeBoostPercent > 100 ? p.warning : p.accent)
                    }
                    .padding(14)
                    .gpCard()
                }
                .padding(16)
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(GpFont.semibold(15))
                }
            }
        }
    }
}

// MARK: - Document Picker (Files OR Folder Bookmark!)
struct DocumentPicker: UIViewControllerRepresentable {
    var types: [UTType]
    var allowsMultipleSelection: Bool = true
    var onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
