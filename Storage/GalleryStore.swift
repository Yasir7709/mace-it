import Foundation
import UIKit
import ImageIO

/// Everything used to make an image. Saved next to the PNG as a .json sidecar.
struct ImageMetadata: Codable, Hashable {
    var prompt: String
    var negativePrompt: String
    var width: Int
    var height: Int
    var steps: Int
    var cfgScale: Double
    var sampler: Sampler
    var seed: UInt32
    var strength: Double?
    var mode: GenerationMode
    var modelName: String
    var engine: EngineKind
    var clipSkip: Int
    var tiledVAE: Bool
    var loras: [LoRAUse]
    var createdAt: Date
    var durationSeconds: Double
    var appVersion: String
    /// Denoising steps that actually ran (Edit Picture runs about Steps × Strength).
    var stepsRun: Int? = nil
    /// Average sampling speed, measured between the first and last step.
    var secondsPerStep: Double? = nil
    /// Time this image waited for the model to load (≈0 when it was kept in memory).
    var loadSeconds: Double? = nil
    /// From start to the first denoising step (text encoder, setup).
    var firstStepSeconds: Double? = nil
    /// From the last step to the finished image (VAE decoder).
    var decodeSeconds: Double? = nil
    /// Compute units requested, e.g. "CPU + Neural Engine".
    var computeUnits: String? = nil
    /// Hi-res fix second pass was used (MLX).
    var hiresFix: Bool? = nil
    /// Only a painted area was changed (MLX).
    var paintedArea: Bool? = nil
    /// Made with Safe mode on.
    var safeMode: Bool? = nil
    /// Saved blurred by Safe mode (original kept privately; viewable only with Safe mode off).
    var safeHidden: Bool? = nil
    /// Steps of the hi-res second pass (part of stepsRun).
    var hiresStepsRun: Int? = nil
    /// SDXL (MLX): "Small · 4-bit" / "Balanced · 8-bit".
    var quantization: String? = nil
    /// Peak memory MLX used while making this image (bytes).
    var peakMemoryBytes: Int64? = nil
    /// Final image decoded with the tiny decoder ("Fast decode").
    var fastDecode: Bool? = nil
    /// Made in the Chat tab by this character.
    var characterName: String? = nil
    /// Upscaled copy: the upscaler's name, the factor asked for, and the original size.
    var upscaledWith: String? = nil
    var upscaleFactor: Int? = nil
    var upscaledFrom: String? = nil
    /// e.g. "Capped at 4096 px".
    var upscaleNote: String? = nil
    /// Exactly what the image model got (from PromptBuilder): the full positive and
    /// negative prompt, including hidden words, Safe mode and nudity handling.
    var finalPrompt: String? = nil
    var finalNegativePrompt: String? = nil
    /// Chat pictures: the outfit, pose and camera view the app worked out.
    var promptNotes: String? = nil
    /// Time and free memory of each stage (reply, prompt, model load, sampling, decode).
    var stageTimes: String? = nil
    /// Edit / Repaint / Extend: the engine used ("Standard") and "Original W×H → made at X×Y".
    var editEngine: String? = nil
    var workingSize: String? = nil
    /// Inpaint Pro: layers patched / unmatched, time, or why it fell back to Standard.
    var editReport: String? = nil
    /// "Off (enough memory)" / "On (low memory)": what the VAE really did.
    var tiledVAENote: String? = nil
    /// "1 (speed LoRA)" when Repaint / Extend used CFG 1 for a speed LoRA.
    var cfgNote: String? = nil
    /// Made on the person's PC: "My PC · AMD Radeon RX 5700 XT".
    var remoteEngine: String? = nil
    /// ComfyUI sampler / scheduler used on the PC ("euler · sgm_uniform").
    var remoteSampler: String? = nil
    /// Time on the PC from queued to done.
    var remoteSeconds: Double? = nil
    /// Made with Qwen Image 2.1 (Info hides SDXL-only fields).
    var qwen: Bool? = nil
    /// Prompt helper ("Auto-improve my prompts"): what was typed and what the helper wrote.
    var originalPrompt: String? = nil
    var helperPrompt: String? = nil

    struct LoRAUse: Codable, Hashable {
        var name: String
        var weight: Double
        /// Layers of the LoRA that were applied / found (MLX).
        var appliedLayers: Int? = nil
        var totalLayers: Int? = nil
    }
}

struct GalleryItem: Identifiable, Hashable {
    var id: String { imageURL.lastPathComponent }
    var imageURL: URL
    var metadataURL: URL
    var metadata: ImageMetadata
}

/// Generated images in Documents/Generated, newest first.
@MainActor
final class GalleryStore: ObservableObject {
    @Published private(set) var items: [GalleryItem] = []

    init() {
        reload()
    }

    func reload() {
        let folder = AppPaths.generatedFolder
        Task.detached(priority: .userInitiated) {
            let loaded = GalleryStore.scan(folder: folder)
            await MainActor.run {
                self.items = loaded
            }
        }
    }

    nonisolated static func scan(folder: URL) -> [GalleryItem] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var result: [GalleryItem] = []
        for file in files where file.pathExtension.lowercased() == "png" {
            let sidecar = file.deletingPathExtension().appendingPathExtension("json")
            guard let data = try? Data(contentsOf: sidecar),
                  var meta = try? decoder.decode(ImageMetadata.self, from: data) else { continue }
            // Trust the PNG's real pixel size over the saved numbers, so cards and the
            // viewer always show the true shape (e.g. a 512×512 Core ML image is square).
            if let size = GalleryStore.pixelSize(of: file) {
                meta.width = size.width
                meta.height = size.height
            }
            result.append(GalleryItem(imageURL: file, metadataURL: sidecar, metadata: meta))
        }
        result.sort { $0.metadata.createdAt > $1.metadata.createdAt }
        return result
    }

    /// Reads only the PNG header to get its width and height in pixels.
    nonisolated static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { return nil }
        return (w, h)
    }

    /// Writes the PNG + JSON off the main thread, then adds it to the top of the list.
    func add(image: CGImage, metadata: ImageMetadata, original: CGImage? = nil) async throws -> GalleryItem {
        let folder = AppPaths.generatedFolder
        let item = try await Task.detached(priority: .userInitiated) { () throws -> GalleryItem in
            let written = try GalleryStore.write(image: image, metadata: metadata, folder: folder)
            // Safe mode: the unblurred original is kept outside the gallery.
            if let original = original, let png = UIImage(cgImage: original).pngData() {
                try? png.write(to: SafeMode.originalURL(for: written.imageURL), options: .atomic)
            }
            return written
        }.value
        items.insert(item, at: 0)
        return item
    }

    nonisolated static func write(image: CGImage, metadata: ImageMetadata, folder: URL) throws -> GalleryItem {
        let stamp = Int(metadata.createdAt.timeIntervalSince1970 * 1000)
        let short = UUID().uuidString.prefix(6)
        let base = "img_\(stamp)_\(short)"
        let pngURL = folder.appendingPathComponent(base + ".png")
        let jsonURL = folder.appendingPathComponent(base + ".json")

        // The prompt is saved inside the PNG too, so it survives saving to Photos.
        guard let png = ImageProvenance.pngData(image, metadata: metadata) else {
            throw NSError(domain: "Lumina", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not encode PNG."])
        }
        try png.write(to: pngURL, options: .atomic)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let json = try encoder.encode(metadata)
        try json.write(to: jsonURL, options: .atomic)
        return GalleryItem(imageURL: pngURL, metadataURL: jsonURL, metadata: metadata)
    }

    func delete(_ item: GalleryItem) {
        try? FileManager.default.removeItem(at: item.imageURL)
        try? FileManager.default.removeItem(at: item.metadataURL)
        try? FileManager.default.removeItem(at: SafeMode.originalURL(for: item.imageURL))
        ThumbnailCache.shared.remove(item.imageURL)
        items.removeAll { $0.id == item.id }
    }
}

/// Small in-memory cache of downscaled thumbnails.
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()

    init() {
        cache.countLimit = 300
    }

    func cached(_ url: URL, maxPixel: Int) -> UIImage? {
        return cache.object(forKey: key(url, maxPixel))
    }

    func thumbnail(for url: URL, maxPixel: Int) async -> UIImage? {
        if let hit = cached(url, maxPixel: maxPixel) { return hit }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            return ThumbnailCache.makeThumbnail(url: url, maxPixel: maxPixel)
        }.value
        if let image = image {
            cache.setObject(image, forKey: key(url, maxPixel))
        }
        return image
    }

    func remove(_ url: URL) {
        // Thumbnails are keyed by size too; simplest is to clear them all.
        cache.removeAllObjects()
    }

    func clear() {
        cache.removeAllObjects()
    }

    private func key(_ url: URL, _ size: Int) -> NSString {
        return "\(url.path)#\(size)" as NSString
    }

    static func makeThumbnail(url: URL, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        // The original, upright (transform applied), then scaled down with high-quality
        // interpolation (no jagged edges); never a preview.
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w: Int = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h: Int = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let longest: Int = max(w, h)
        var full = options
        full[kCGImageSourceThumbnailMaxPixelSize] = max(longest, maxPixel)
        full[kCGImageSourceShouldCacheImmediately] = true
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, full as CFDictionary) else { return nil }
        guard longest > maxPixel, longest > 0 else { return UIImage(cgImage: cg) }
        let k = Double(maxPixel) / Double(max(cg.width, cg.height))
        let tw = max(1, Int((Double(cg.width) * k).rounded())), th = max(1, Int((Double(cg.height) * k).rounded()))
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return UIImage(cgImage: cg) }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let scaled = ctx.makeImage() else { return UIImage(cgImage: cg) }
        return UIImage(cgImage: scaled)
    }
}

// MARK: Preview first, full file after

extension GalleryStore {
    /// Swaps a quick-preview picture for the full PNG (same file name, so chat bubbles, the
    /// viewer and every action keep working — no flicker).
    func replace(_ item: GalleryItem, image: CGImage, metadata: ImageMetadata) async throws -> GalleryItem {
        let pngURL = item.imageURL
        let jsonURL = item.metadataURL
        try await Task.detached(priority: .userInitiated) { () throws -> Void in
            guard let png = ImageProvenance.pngData(image, metadata: metadata) else {
                throw NSError(domain: "Lumina", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not encode PNG."])
            }
            try png.write(to: pngURL, options: .atomic)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(metadata).write(to: jsonURL, options: .atomic)
        }.value
        ThumbnailCache.shared.remove(pngURL)
        let updated = GalleryItem(imageURL: pngURL, metadataURL: jsonURL, metadata: metadata)
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = updated }
        FullFiles.done(item.id)
        return updated
    }
}

/// Gallery pictures showing the quick preview while the full PNG is still downloading.
/// Save to Photos waits for the full file.
enum FullFiles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pending: Set<String> = []

    static func markPending(_ id: String) { lock.lock(); pending.insert(id); lock.unlock() }
    static func done(_ id: String) { lock.lock(); pending.remove(id); lock.unlock() }
    static func isPending(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return pending.contains(id) }
}
