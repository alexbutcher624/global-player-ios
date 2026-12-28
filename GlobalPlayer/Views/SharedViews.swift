import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    var allowsMultiple: Bool = false
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        vc.allowsMultipleSelection = allowsMultiple
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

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

struct CinemaSeekBar: View {
    @Environment(\.gpPalette) private var p
    let progress: Double
    let buffered: Double
    var abStart: Double? = nil
    var abEnd: Double? = nil
    let durationSec: Double
    let onSeek: (Double) -> Void

    @State private var isDragging = false
    @State private var dragFrac: Double = 0

    var body: some View {
        let displayFrac = isDragging ? dragFrac : min(1, max(0, progress))
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h: CGFloat = isDragging ? 7 : 3.5
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: h)
                Capsule()
                    .fill(Color.white.opacity(0.42))
                    .frame(width: w * min(1, max(0, buffered)), height: h)
                if let a = abStart, let b = abEnd, b > a {
                    Capsule()
                        .fill(p.warning.opacity(0.85))
                        .frame(width: w * (b - a), height: h)
                        .offset(x: w * a)
                }
                Capsule()
                    .fill(p.accent)
                    .frame(width: w * displayFrac, height: h)
                Circle()
                    .fill(Color.white)
                    .frame(width: isDragging ? 18 : 13, height: isDragging ? 18 : 13)
                    .shadow(color: p.accent.opacity(0.75), radius: isDragging ? 6 : 2)
                    .offset(x: max(0, min(w - (isDragging ? 18 : 13), w * displayFrac - (isDragging ? 9 : 6.5))))

                if isDragging && durationSec > 0 {
                    Text(FormatUtils.duration(dragFrac * durationSec))
                        .font(GpFont.bold(11))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.82))
                        .clipShape(Capsule())
                        .offset(x: max(0, min(w - 58, w * dragFrac - 29)), y: -28)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        dragFrac = min(1, max(0, Double(value.location.x / w)))
                    }
                    .onEnded { value in
                        let finalFrac = min(1, max(0, Double(value.location.x / w)))
                        isDragging = false
                        onSeek(finalFrac)
                    }
            )
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.12), value: isDragging)
    }
}

struct MiniPlayerBar: View {
    @Environment(\.gpPalette) private var p
    @ObservedObject var engine: PlayerEngine
    let onExpand: () -> Void

    var body: some View {
        if let item = engine.currentItem {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(p.accent.opacity(0.18))
                            .frame(width: 40, height: 40)
                        Image(systemName: item.isMusic ? "music.note" : "play.rectangle.fill")
                            .foregroundColor(p.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(GpFont.semibold(13.5))
                            .foregroundColor(p.textPrimary)
                            .lineLimit(1)
                        Text(item.isLive ? "LIVE" : item.subtitle)
                            .font(GpFont.regular(11.5))
                            .foregroundColor(item.isLive ? p.liveRed : p.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button { engine.togglePlayPause() } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(p.textPrimary)
                            .frame(width: 34, height: 34)
                    }
                    Button {
                        if item.isMusic { engine.next() } else { engine.stop() }
                    } label: {
                        Image(systemName: item.isMusic ? "forward.fill" : "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(p.textSecondary)
                            .frame(width: 32, height: 32)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                GeometryReader { geo in
                    let frac = engine.durationSec > 0 ? min(1, max(0, engine.positionSec / engine.durationSec)) : 0
                    Rectangle()
                        .fill(p.accent)
                        .frame(width: geo.size.width * frac, height: 2)
                }
                .frame(height: 2)
            }
            .background(.ultraThinMaterial)
            .background(p.surface.opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(p.hairline, lineWidth: 1))
            .onTapGesture(perform: onExpand)
        }
    }
}

struct EqualizerSheet: View {
    @Environment(\.gpPalette) private var p
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore

    private let presets: [String: [Float]] = [
        "Flat": [0, 0, 0, 0, 0],
        "Bass": [6, 4, 0, 1, 2],
        "Rock": [4, 2, -1, 3, 5],
        "Pop": [-1, 2, 4, 2, -1],
        "Jazz": [3, 1, 2, 2, 3],
        "Classical": [4, 2, 0, 2, 4],
        "Vocal": [-2, 1, 5, 3, -1]
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Toggle("Enable Equalizer", isOn: $store.settings.eqEnabled)
                        .font(GpFont.semibold(15))
                        .tint(p.accent)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(presets.keys.sorted()), id: \.self) { name in
                                Button {
                                    store.settings.eqPreset = name
                                    if let gains = presets[name] {
                                        for i in store.settings.eqBands.indices where i < gains.count {
                                            store.settings.eqBands[i].gainDb = gains[i]
                                        }
                                    }
                                } label: {
                                    Text(name)
                                        .font(GpFont.semibold(12.5))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(store.settings.eqPreset == name ? p.accent : p.surfaceHigh)
                                        .foregroundColor(store.settings.eqPreset == name ? p.onAccent : p.textPrimary)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                    }

                    VStack(spacing: 14) {
                        ForEach(store.settings.eqBands.indices, id: \.self) { idx in
                            HStack {
                                Text("\(store.settings.eqBands[idx].label) Hz")
                                    .font(GpFont.medium(12.5))
                                    .frame(width: 58, alignment: .leading)
                                Slider(value: $store.settings.eqBands[idx].gainDb, in: -12...12, step: 0.5)
                                    .tint(p.accent)
                                Text(String(format: "%+.1f dB", store.settings.eqBands[idx].gainDb))
                                    .font(GpFont.medium(11.5))
                                    .foregroundColor(p.textSecondary)
                                    .frame(width: 56, alignment: .trailing)
                            }
                        }
                    }
                    .padding()
                    .background(p.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Text("Note: AVPlayer hardware EQ presets apply directly to the audio engine preference profile.")
                        .font(GpFont.regular(11.5))
                        .foregroundColor(p.textSecondary)
                }
                .padding()
            }
            .background(p.background.ignoresSafeArea())
            .navigationTitle("Equalizer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
