import Foundation
import MLX
import os

/// THE place that decides which big model may be in memory: the chat model (text or
/// vision), an image model (SD 1.5 / SDXL, MLX or Core ML) or an upscaler. Only one at a
/// time. Before one loads, every other one is unloaded, MLX's cache is emptied and the free
/// memory is checked; when there isn't enough, a themed message is shown instead of
/// letting iOS close the app.
@MainActor
final class ModelMemoryManager {
    static let shared = ModelMemoryManager()

    enum Kind: String {
        case chat, image, upscaler
    }

    /// Extra room kept free on top of what a model needs.
    nonisolated static let margin: Double = 0.5e9
    static let lowMemoryMessage: String = "Not enough memory. Close other apps and try again."

    weak var generator: GenerationController?
    /// Unloads the chat model (set by ChatController).
    var unloadChat: (() -> Void)?

    private init() {}

    nonisolated static func freeBytes() -> Double { Double(os_proc_available_memory()) }

    nonisolated static func gb(_ bytes: Double) -> String { String(format: "%.1f GB", bytes / 1e9) }

    /// Unloads every model that isn't `kind`, empties MLX's cache and checks that `needed`
    /// bytes (+0.5 GB) are free. Returns false (after showing a message) when they aren't.
    func prepare(for kind: Kind, needed: Double, showMessage: Bool = true) async -> Bool {
        if kind != .chat { unloadChat?() }
        if kind == .chat { _ = await generator?.freeImageModelForChat() }
        Memory.clearCache()
        // Give freed buffers a moment to go back to iOS.
        try? await Task.sleep(nanoseconds: 120_000_000)
        let free = ModelMemoryManager.freeBytes()
        JobBreadcrumb.update(stage: "Loading \(kind.rawValue) model", freeBytes: free)
        if free > 0 && free < needed + ModelMemoryManager.margin {
            if showMessage {
                PopupCenter.shared.notice("Not enough memory",
                                          message: ModelMemoryManager.lowMemoryMessage + " (\(ModelMemoryManager.gb(free)) free, about \(ModelMemoryManager.gb(needed + ModelMemoryManager.margin)) needed.)")
            }
            return false
        }
        return true
    }

    /// Retry after a crash: everything out of memory first.
    func unloadEverything() async {
        unloadChat?()
        _ = await generator?.freeImageModelForChat()
        Memory.clearCache()
    }

    /// Rough working memory of an image model (weights in use + sampling), never more than
    /// what really fits: SDXL ≈ 3 GB, SD 1.5 ≈ 1.5 GB.
    nonisolated static func imageNeeds(sdxl: Bool) -> Double { sdxl ? 3.0e9 : 1.5e9 }
}

/// "Current job" breadcrumb, saved before each step of a chat picture (stage + free
/// memory). If the app is killed in the middle, the next launch marks that card
/// "Stopped — the app ran out of memory" instead of trying it again.
enum JobBreadcrumb {
    private static let key = "jobBreadcrumb"

    struct Value: Codable {
        var tag: String
        var stage: String
        var freeMB: Int
        var at: Date
    }

    static func start(tag: String, stage: String) {
        save(Value(tag: tag, stage: stage, freeMB: Int(ModelMemoryManager.freeBytes() / 1e6), at: Date()))
    }

    /// Updates the stage of the running job (ignored when none is running).
    static func update(stage: String, freeBytes: Double? = nil) {
        guard var v = current else { return }
        v.stage = stage
        v.freeMB = Int((freeBytes ?? ModelMemoryManager.freeBytes()) / 1e6)
        v.at = Date()
        save(v)
    }

    static func finish(tag: String) {
        guard let v = current, v.tag == tag else { return }
        UserDefaults.standard.removeObject(forKey: key)
    }

    static var current: Value? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    /// Read once at launch, then cleared.
    static func takeLeftover() -> Value? {
        let v = current
        UserDefaults.standard.removeObject(forKey: key)
        return v
    }

    private static func save(_ v: Value) {
        if let data = try? JSONEncoder().encode(v) { UserDefaults.standard.set(data, forKey: key) }
    }
}
