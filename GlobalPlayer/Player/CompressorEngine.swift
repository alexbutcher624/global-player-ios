import Foundation
import AVFoundation
import Photos

enum CompressionPreset: String, CaseIterable, Identifiable {
    case small480 = "Compact · 480p"
    case balanced720 = "Balanced · 720p"
    case high1080 = "High · 1080p"
    case hevc1080 = "HEVC · 1080p"
    case audioM4a = "Audio Only · M4A"

    var id: String { rawValue }
    var isAudioOnly: Bool { self == .audioM4a }

    var exportPreset: String {
        switch self {
        case .small480: return AVAssetExportPreset640x480
        case .balanced720: return AVAssetExportPreset1280x720
        case .high1080: return AVAssetExportPreset1920x1080
        case .hevc1080: return AVAssetExportPresetHEVC1920x1080
        case .audioM4a: return AVAssetExportPresetAppleM4A
        }
    }

    var outputFileType: AVFileType {
        isAudioOnly ? .m4a : .mp4
    }

    var fileExtension: String {
        isAudioOnly ? "m4a" : "mp4"
    }
}

final class MediaCompressor: ObservableObject {
    @Published var isCompressing = false
    @Published var progress: Float = 0
    @Published var outputURL: URL? = nil
    @Published var outputSizeBytes: Int64 = 0
    @Published var errorMessage: String? = nil

    private var exportSession: AVAssetExportSession?
    private var timer: Timer?

    func compress(inputURL: URL, preset: CompressionPreset) {
        cancel()
        errorMessage = nil
        outputURL = nil
        outputSizeBytes = 0

        let asset = AVURLAsset(url: inputURL)
        let compatible = AVAssetExportSession.exportPresets(compatibleWith: asset)
        let chosenPreset = compatible.contains(preset.exportPreset)
            ? preset.exportPreset
            : (preset.isAudioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetMediumQuality)

        guard let session = AVAssetExportSession(asset: asset, presetName: chosenPreset) else {
            errorMessage = "This file format cannot be compressed on this device."
            return
        }

        let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("GlobalPlayerCompressed", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = outDir.appendingPathComponent("GP_\(stamp).\(preset.fileExtension)")
        try? FileManager.default.removeItem(at: outURL)

        session.outputURL = outURL
        session.outputFileType = session.supportedFileTypes.contains(preset.outputFileType)
            ? preset.outputFileType
            : session.supportedFileTypes.first
        session.shouldOptimizeForNetworkUse = true

        self.exportSession = session
        self.isCompressing = true
        self.progress = 0

        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, let s = self.exportSession else { return }
            self.progress = s.progress
        }

        session.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.timer?.invalidate()
                self.timer = nil
                self.isCompressing = false
                switch session.status {
                case .completed:
                    self.progress = 1.0
                    self.outputURL = outURL
                    let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path)
                    self.outputSizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                case .cancelled:
                    self.errorMessage = "Compression cancelled."
                default:
                    self.errorMessage = session.error?.localizedDescription ?? "Compression failed."
                }
            }
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        exportSession?.cancelExport()
        exportSession = nil
        isCompressing = false
    }

    func saveToPhotos(url: URL, completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { ok, _ in
                DispatchQueue.main.async { completion(ok) }
            }
        }
    }

    static func savingsPercent(original: Int64, compressed: Int64) -> Int {
        guard original > 0, compressed > 0 else { return 0 }
        let pct = Int(((Double(original - compressed) / Double(original)) * 100.0))
        return max(-99, min(99, pct))
    }
}
