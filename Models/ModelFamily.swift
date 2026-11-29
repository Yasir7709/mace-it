import SwiftUI

/// Base model family. Stored as its raw string, so new families can be added later
/// without changing saved files.
enum ModelFamily: String, Codable, CaseIterable {
    case sd15, sd2, sdxl, sd3, flux, unknown

    var displayName: String {
        switch self {
        case .sd15: return "SD 1.5"
        case .sd2: return "SD 2.x"
        case .sdxl: return "SDXL"
        case .sd3: return "SD3"
        case .flux: return "Flux"
        case .unknown: return "an unknown model type"
        }
    }

    /// Guess from the message the inspector produced for a rejected/foreign file.
    static func fromRejection(_ reason: String) -> ModelFamily {
        let r = reason.lowercased()
        if r.contains("sdxl") { return .sdxl }
        if r.contains("sd 2") { return .sd2 }
        if r.contains("sd3") { return .sd3 }
        if r.contains("flux") { return .flux }
        return .unknown
    }
}

/// Whether a LoRA works with a model, shown as a coloured badge.
enum LoRACompatibility: Equatable {
    case works(applied: Int, total: Int)
    case partial(applied: Int, total: Int)
    case incompatible(reason: String)

    var isUsable: Bool {
        if case .incompatible = self { return false }
        return true
    }

    var title: String {
        switch self {
        case .works: return "Works"
        case .partial: return "Partial"
        case .incompatible: return "Not compatible"
        }
    }

    var detail: String {
        switch self {
        case .works(let a, let t): return t > 0 ? "Applies \(a) of \(t) layers" : "Ready"
        case .partial(let a, let t): return "Applies \(a) of \(t) layers"
        case .incompatible(let reason): return reason
        }
    }

    var color: Color {
        switch self {
        case .works: return Color(red: 0.3, green: 0.85, blue: 0.45)
        case .partial: return Color(red: 1.0, green: 0.8, blue: 0.25)
        case .incompatible: return Color(red: 1.0, green: 0.4, blue: 0.4)
        }
    }

    /// Rules: the model must be MLX and of the same family; ≥ 90 % of layers = Works.
    static func evaluate(lora: ImportedLoRA, model: ImportedModel?) -> LoRACompatibility {
        guard let model = model, model.engine != .preview else {
            return .incompatible(reason: "Needs an MLX model")
        }
        if model.engine == .coreML {
            return .incompatible(reason: "Needs an MLX model")
        }
        let loraFamily = lora.familyValue
        if loraFamily != model.familyValue {
            return .incompatible(reason: "Made for \(loraFamily.displayName)")
        }
        let total = lora.layersTotal ?? 0
        let matched = lora.layersMatched ?? 0
        if total == 0 { return .works(applied: 0, total: 0) }   // not analysed yet
        if matched == 0 { return .incompatible(reason: "No layers match this model") }
        if Double(matched) / Double(total) >= 0.9 { return .works(applied: matched, total: total) }
        return .partial(applied: matched, total: total)
    }
}
