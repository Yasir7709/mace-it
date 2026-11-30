import Foundation
import MLX

/// Safety net for the last step of an SDXL image (decoding the latents into pixels):
/// the latents are saved to disk first, with notes about free memory at each stage.
/// If iOS closes the app while decoding, the next launch offers "Finish last image"
/// and shows the notes (also kept in crash-notes.txt).
struct PendingDecodeInfo: Codable {
    var modelFolderName: String
    var modelName: String
    var sdxl: Bool
    var width: Int
    var height: Int
    var prompt: String
    var negativePrompt: String
    var steps: Int
    var cfgScale: Double
    var sampler: Sampler
    var seed: UInt32
    var clipSkip: Int
    var createdAt: Date
    var stages: [String]
}

enum PendingDecode {
    private static let lock = NSLock()
    static var folder: URL { AppPaths.applicationSupport.appendingPathComponent("PendingDecode", isDirectory: true) }
    static var latentsURL: URL { folder.appendingPathComponent("latents.safetensors") }
    static var infoURL: URL { folder.appendingPathComponent("info.json") }
    /// In Documents, so it shows in the Files app (On My iPhone › Mace it AI).
    static var crashNotesURL: URL { AppPaths.documents.appendingPathComponent("crash-notes.txt") }

    /// Stage notes of the image being made right now (written to disk as they happen).
    private static var current: PendingDecodeInfo?

    /// Starts a new record (memory notes are added with `note`).
    static func begin(_ info: PendingDecodeInfo) {
        lock.lock(); defer { lock.unlock() }
        current = info
        writeInfo()
    }

    /// Adds e.g. "after sampling: 2.1 GB free".
    static func note(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        guard current != nil else { return }
        current?.stages.append(text)
        writeInfo()
    }

    /// Saves the finished latents right before decoding.
    static func saveLatents(_ latents: MLXArray) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? save(arrays: ["latents": latents.asType(.float16)], url: latentsURL)
    }

    /// The image was finished (or given up): remove everything.
    static func clear() {
        lock.lock(); defer { lock.unlock() }
        current = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private static func writeInfo() {
        guard let info = current else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(info) { try? data.write(to: infoURL, options: .atomic) }
    }

    /// Left over from last time (the app was closed before the image was saved).
    static func leftover() -> PendingDecodeInfo? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: infoURL),
              let info = try? decoder.decode(PendingDecodeInfo.self, from: data) else { return nil }
        return info
    }

    static var hasLatents: Bool { FileManager.default.fileExists(atPath: latentsURL.path) }

    /// Short crash note for the person, and appends it to crash-notes.txt.
    static func crashNote(for info: PendingDecodeInfo) -> String {
        let stageText = info.stages.isEmpty ? "no memory notes" : info.stages.joined(separator: "\n")
        let note = "The app was closed while making “\(info.prompt.prefix(60))” (\(info.width)×\(info.height), \(info.modelName)).\nMemory at each stage:\n\(stageText)"
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] " + note.replacingOccurrences(of: "\n", with: " | ") + "\n"
        if let handle = try? FileHandle(forWritingTo: crashNotesURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: crashNotesURL)
        }
        return note
    }
}
