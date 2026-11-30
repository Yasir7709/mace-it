import Foundation

/// Where the app keeps its files.
enum AppPaths {
    /// Application Support (hidden from the Files app). Holds models, LoRAs, settings.
    static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        // Folder name kept from the first version so existing models and settings stay.
        let url = base.appendingPathComponent("Lumina", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var modelsFolder: URL {
        let url = applicationSupport.appendingPathComponent("Models", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var lorasFolder: URL {
        let url = applicationSupport.appendingPathComponent("LoRAs", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    /// ESRGAN / Real-ESRGAN upscalers (converted to the app's format at import).
    static var upscalersFolder: URL {
        let url = applicationSupport.appendingPathComponent("Upscalers", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    /// Chat: characters, conversations, avatars and attached photos.
    static var chatFolder: URL {
        let url = applicationSupport.appendingPathComponent("Chat", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    /// Downloaded MLX chat models (Hugging Face layout: models/<org>/<name>).
    static var chatModelsFolder: URL {
        let url = applicationSupport.appendingPathComponent("ChatModels", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    /// Documents (visible in the Files app). Generated images + JSON sidecars live here.
    static var documents: URL {
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    static var generatedFolder: URL {
        let url = documents.appendingPathComponent("Generated", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var caches: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        // Folder name kept from the first version so existing models and settings stay.
        let url = base.appendingPathComponent("Lumina", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    /// Scratch folder for unzipping imports.
    static var importScratch: URL {
        let url = caches.appendingPathComponent("Import", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static func ensureDirectory(_ url: URL) {
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    /// Total size of a file or a folder (recursive), in bytes.
    static func sizeOfItem(at url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) {
            for case let fileURL as URL in enumerator {
                if let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                   values.isRegularFile == true {
                    total += Int64(values.fileSize ?? 0)
                }
            }
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
