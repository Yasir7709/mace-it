import Foundation

/// "Speed" LoRAs that let a model make a good image in a few steps:
/// SDXL-Lightning, Hyper-SD, DMD2, LCM-LoRA and Turbo LoRAs.
enum SpeedLoRAKind: String, Codable {
    case lightning, hyper, dmd2, lcm, turbo

    var label: String {
        switch self {
        case .lightning: return "Lightning"
        case .hyper: return "Hyper-SD"
        case .dmd2: return "DMD2"
        case .lcm: return "LCM"
        case .turbo: return "Turbo"
        }
    }
}

/// What a speed LoRA needs: steps, CFG, sampler and LoRA weight.
struct SpeedLoRAInfo: Equatable {
    let kind: SpeedLoRAKind
    let steps: Int
    let cfg: Double
    let sampler: Sampler
    let weight: Double

    /// ComfyUI-style scheduler of the preset ("sgm_uniform" for every speed LoRA).
    var scheduler: String { "sgm_uniform" }

    /// "Speed · 4 steps" (LoRA list badge).
    var badge: String { "Speed · \(steps) steps" }

    /// The settings already are this preset.
    func matches(_ s: GenerationSettings) -> Bool {
        s.steps == steps && abs(s.cfgScale - cfg) < 0.01 && s.sampler == sampler
    }

    /// e.g. "4 steps · CFG 1 · Euler · Trailing"
    var summary: String {
        "\(steps) steps · CFG \(cfg == cfg.rounded() ? String(Int(cfg)) : String(format: "%.1f", cfg)) · \(sampler.displayName)"
    }

    /// Reads the kind and step count from a file name / title / metadata text.
    /// Careful with ordinary words: "lightning" or "hyper" alone (an effect or
    /// "hyperrealistic" style) don't count without a step count or an SD/SDXL tag.
    static func detect(_ text: String, metadataWeight: Double? = nil) -> SpeedLoRAInfo? {
        let lower = text.lowercased()
        let tokens = Set(lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let steps = stepCount(in: lower)
        let sdTag = tokens.contains { ["sdxl", "sd15", "sd1", "xl", "sdv1", "sd"].contains($0) }

        var kind: SpeedLoRAKind?
        if lower.contains("dmd2") {
            kind = .dmd2
        } else if lower.contains("hyper-sd") || lower.contains("hyper_sd") || lower.contains("hypersd")
                    || lower.contains("hyper sd") || (tokens.contains("hyper") && steps != nil) {
            kind = .hyper
        } else if lower.contains("sdxl_lightning") || lower.contains("sdxl-lightning") || lower.contains("lightning_lora")
                    || lower.contains("lightning-lora") || (tokens.contains("lightning") && (steps != nil || sdTag)) {
            kind = .lightning
        } else if tokens.contains("lcm") || lower.contains("lcm-lora") || lower.contains("lcm_lora") || lower.hasPrefix("lcm") {
            kind = .lcm
        } else if tokens.contains(where: { $0.hasPrefix("turbo") }) {
            kind = .turbo
        }
        guard let k = kind else { return nil }

        let weight = min(2, max(0.1, metadataWeight ?? 1.0))
        switch k {
        case .lightning:
            return SpeedLoRAInfo(kind: k, steps: clamp(steps ?? 4), cfg: 1, sampler: .eulerTrailing, weight: weight)
        case .hyper:
            // "CFG" Hyper-SD versions keep the negative prompt working (CFG ~5).
            let keepsCFG = tokens.contains("cfg")
            return SpeedLoRAInfo(kind: k, steps: clamp(steps ?? 8), cfg: keepsCFG ? 5 : 1, sampler: .eulerTrailing, weight: weight)
        case .dmd2:
            return SpeedLoRAInfo(kind: k, steps: clamp(steps ?? 4), cfg: 1, sampler: .lcm, weight: weight)
        case .lcm:
            return SpeedLoRAInfo(kind: k, steps: clamp(steps ?? 6), cfg: 1, sampler: .lcm, weight: weight)
        case .turbo:
            // Other speed LoRAs: the Hyper 8-step preset (8 steps · CFG 1 · euler · sgm_uniform).
            return SpeedLoRAInfo(kind: k, steps: clamp(steps ?? 8), cfg: 1, sampler: .eulerTrailing, weight: weight)
        }
    }

    private static func clamp(_ n: Int) -> Int { min(12, max(2, n)) }

    /// "4step", "8-steps", "2_step", "4 steps" → 4 / 8 / 2 / 4
    static func stepCount(in text: String) -> Int? {
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i].isNumber {
                var j = i
                var digits = ""
                while j < chars.count, chars[j].isNumber { digits.append(chars[j]); j += 1 }
                var k = j
                while k < chars.count, chars[k] == "-" || chars[k] == "_" || chars[k] == " " { k += 1 }
                if k + 4 <= chars.count, String(chars[k..<(k + 4)]) == "step", let n = Int(digits), n >= 1, n <= 16 {
                    return n
                }
                i = j
            } else {
                i += 1
            }
        }
        return nil
    }

    /// A recommended weight stored in the LoRA's metadata, if any.
    static func metadataWeight(_ meta: [String: String]) -> Double? {
        for key in ["modelspec.recommended_weight", "recommended_weight", "preferred_weight", "lora_weight", "ss_recommended_weight"] {
            if let v = meta[key].flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), v > 0, v <= 2 { return v }
        }
        return nil
    }

    /// Text from the metadata that may name a speed LoRA (title, output name, description).
    static func metadataText(_ meta: [String: String]) -> String {
        let keys = ["modelspec.title", "ss_output_name", "modelspec.description", "name", "title"]
        var parts = keys.compactMap { meta[$0] }.map { String($0.prefix(200)) }
        if let w = metadataWeight(meta) { parts.append("weight=\(w)") }
        return parts.joined(separator: " ")
    }
}

extension ImportedLoRA {
    /// Set when the file looks like a speed LoRA (from its name or metadata).
    var speed: SpeedLoRAInfo? {
        let hint = speedHint ?? ""
        var weight: Double? = nil
        if let r = hint.range(of: "weight=") {
            weight = hint[r.upperBound...].split(separator: " ").first.flatMap { Double($0) }
        }
        return SpeedLoRAInfo.detect(name + " " + (customName ?? "") + " " + hint, metadataWeight: weight)
    }
}
