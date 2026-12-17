import Foundation

/// Which Qwen edit speed-up the server really has: a turbo / distilled diffusion model, a
/// Lightning speed LoRA, or none (then the full values: about 40 steps, CFG 4).
enum QwenSpeed: Equatable {
    case turboModel
    case lightningLoRA(String)
    case none

    static func detect(_ l: ComfyLists) -> QwenSpeed {
        let unet: String = (l.qwenUnet ?? "").lowercased()
        if unet.contains("turbo") || unet.contains("lightning") || unet.contains("distill") { return .turboModel }
        let lora: String? = l.loras.first { (f: String) -> Bool in
            let n = (f as NSString).lastPathComponent.lowercased()
            return n.contains("qwen") && (n.contains("lightning") || n.contains("lightx2v"))
        }
        if let f = lora { return .lightningLoRA(f) }
        return .none
    }

    /// "Lightning LoRA: name" / "turbo model" / "none".
    var label: String {
        switch self {
        case .turboModel: return "turbo model (no LoRA needed)"
        case .lightningLoRA(let f): return "Lightning LoRA " + ((f as NSString).lastPathComponent as NSString).deletingPathExtension
        case .none: return "none — no speed LoRA found"
        }
    }

    var fast: Bool { self != .none }
}

extension QwenPictureConfig {
    /// The full (non-turbo) values.
    static let full: QwenPictureConfig = {
        var q = QwenPictureConfig()
        q.steps = 40
        q.cfg = 4
        q.manualSigmas = false
        q.scheduler = "simple"
        return q
    }()

    /// The values that really work with what's loaded: the 8-step turbo values only with a
    /// turbo model or a Lightning LoRA; otherwise the full ones (the person's other choices stay).
    func effective(_ speed: QwenSpeed) -> QwenPictureConfig {
        guard !speed.fast else { return self }
        var q = self
        if q.manualSigmas || q.steps < 20 { q.steps = QwenPictureConfig.full.steps }
        if q.cfg < 2 { q.cfg = QwenPictureConfig.full.cfg }
        q.manualSigmas = false
        return q
    }
}
