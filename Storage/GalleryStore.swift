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

    struct LoRAUse: Codable, Hashable {
        var name: String
        var weight: Double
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
                  let meta = try? decoder.decode(ImageMetadata.self, from: data) else { continue }
            result.append(GalleryItem(imageURL: file, metadataURL: sidecar, metadata: meta))
        }
        result.sort { $0.metadata.createdAt > $1.metadata.createdAt }
        return result
    }

    /// Writes the PNG + JSON off the main thread, then adds it to the top of the list.
    func add(image: CGImage, metadata: ImageMetadata) async throws -> GalleryItem {
        let folder = AppPaths.generatedFolder
        let item = try await Task.detached(priority: .userInitiated) { () throws -> GalleryItem in
            return try GalleryStore.write(image: image, metadata: metadata, folder: folder)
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

        guard let png = UIImage(cgImage: image).pngData() else {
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
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
