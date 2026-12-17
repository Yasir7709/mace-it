import Foundation
import CoreGraphics
import os
import SwiftUI

/// Image sizes offered in the settings sheet.
struct SizePreset: Hashable, Identifiable {
    var width: Int
    var height: Int
    var id: String { "\(width)x\(height)" }
    var label: String { "\(width)×\(height)" }

    static let all: [SizePreset] = [
        SizePreset(width: 512, height: 512),
        SizePreset(width: 512, height: 640),
        SizePreset(width: 640, height: 512),
        SizePreset(width: 512, height: 768),
        SizePreset(width: 768, height: 512)
    ]
}

/// Aspect ratios offered by the composer's aspect chip. THE size table for every place
/// (Imagine size menu, character aspect ratio, chat pictures). All multiples of 64.
enum AspectRatio: String, CaseIterable, Identifiable {
    case square = "1:1"
    case portrait2x3 = "2:3"
    case landscape3x2 = "3:2"
    case tall9x16 = "9:16"
    case wide16x9 = "16:9"

    var id: String { rawValue }

    /// SD 1.5 size.
    var size: (width: Int, height: Int) { size(sdxl: false) }

    /// SD 1.5: 512×512, 512×768, 768×512, 512×896, 896×512.
    /// SDXL: 1024×1024, 832×1216, 1216×832, 768×1344, 1344×768.
    func size(sdxl: Bool) -> (width: Int, height: Int) {
        switch self {
        case .square: return sdxl ? (1024, 1024) : (512, 512)
        case .portrait2x3: return sdxl ? (832, 1216) : (512, 768)
        case .landscape3x2: return sdxl ? (1216, 832) : (768, 512)
        case .tall9x16: return sdxl ? (768, 1344) : (512, 896)
        case .wide16x9: return sdxl ? (1344, 768) : (896, 512)
        }
    }

    /// The ratio whose SD 1.5 or SDXL size is exactly this.
    static func matching(width: Int, height: Int) -> AspectRatio? {
        AspectRatio.allCases.first { (r: AspectRatio) -> Bool in
            let a = r.size(sdxl: false)
            let b = r.size(sdxl: true)
            return (a.width == width && a.height == height) || (b.width == width && b.height == height)
        }
    }

    /// The ratio closest in shape to this size.
    static func nearest(width: Int, height: Int) -> AspectRatio {
        let ratio: Double = log(Double(max(1, width)) / Double(max(1, height)))
        let best: AspectRatio? = AspectRatio.allCases.min { (a: AspectRatio, b: AspectRatio) -> Bool in
            let sa = a.size(sdxl: false)
            let sb = b.size(sdxl: false)
            return abs(log(Double(sa.width) / Double(sa.height)) - ratio) < abs(log(Double(sb.width) / Double(sb.height)) - ratio)
        }
        return best ?? .portrait2x3
    }
}

enum GenerationMode: String, Codable, CaseIterable, Identifiable {
    case generate
    case edit

    var id: String { rawValue }
    var displayName: String { self == .generate ? "Generate" : "Edit Picture" }
    var symbol: String { self == .generate ? "sparkles" : "wand.and.rays" }
}

/// All user settings. Saved as a JSON file (see SettingsStore).
struct GenerationSettings: Codable, Equatable {
    // Basic
    var steps: Int = 20
    var cfgScale: Double = 7.0
    /// 0...1 (shown as 0–100 %). 1.0 = ignore the photo.
    var strength: Double = 0.65
    var width: Int = 512
    var height: Int = 768
    var sampler: Sampler = .eulerA
    var batchSize: Int = 1

    // Advanced
    var negativePrompt: String = ""
    /// Always added to every image prompt (Imagine and Chat pictures).
    var positivePrompt: String = ""
    /// -1 = random
    var seed: Int = -1
    var clipSkip: Int = 1
    var tiledVAE: Bool = false
    var hiresFix: Bool = false
    /// Hi-res fix second pass (MLX): its own step count and strength.
    var hiresSteps: Int = 15
    var hiresStrength: Double = 0.5

    // Machine
    var keepModelInMemory: Bool = true
    var preferCoreML: Bool = true
    /// Which chips Core ML may use. Neural Engine is right for split_einsum models.
    var coreMLCompute: CoreMLCompute = .neuralEngine
    /// Live preview every N steps; 0 = off.
    var previewEvery: Int = 3
    /// Core ML (fixed size) edits: true = fit the whole photo with padding, false = centre crop.
    var coreMLPhotoPad: Bool = true
    /// MLX: decode the final image with the tiny decoder (much faster, slightly lower quality).
    var fastDecode: Bool = false
    /// Safe mode: tries to prevent nude or explicit images (off by default).
    var safeMode: Bool = false
    /// Make several images in ONE batch instead of one by one (more memory).
    var parallelBatch: Bool = false
    /// Settings screen: Simple (quality levels) or Advanced (everything).
    var simpleMode: Bool = true
    /// Name of the preset that was applied last (shown instead of "Custom").
    var presetName: String? = nil
    /// Switching to a model applies the preset linked to it.
    var autoApplyLinkedPresets: Bool = true
    /// Chosen quality level; nil = "Custom" (changed by hand).
    var qualityLevel: QualityLevel? = .medium

    /// Bumped when defaults change, so old saved files can be updated once.
    static let currentVersion = 3
    var settingsVersion: Int = GenerationSettings.currentVersion

    init() {}

    // Tolerant decoding: missing keys (from older versions) fall back to defaults.
    init(from decoder: Decoder) throws {
        let defaults = GenerationSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        steps = (try? c.decode(Int.self, forKey: .steps)) ?? defaults.steps
        cfgScale = (try? c.decode(Double.self, forKey: .cfgScale)) ?? defaults.cfgScale
        strength = (try? c.decode(Double.self, forKey: .strength)) ?? defaults.strength
        width = (try? c.decode(Int.self, forKey: .width)) ?? defaults.width
        height = (try? c.decode(Int.self, forKey: .height)) ?? defaults.height
        sampler = (try? c.decode(Sampler.self, forKey: .sampler)) ?? defaults.sampler
        batchSize = (try? c.decode(Int.self, forKey: .batchSize)) ?? defaults.batchSize
        negativePrompt = (try? c.decode(String.self, forKey: .negativePrompt)) ?? defaults.negativePrompt
        positivePrompt = (try? c.decode(String.self, forKey: .positivePrompt)) ?? defaults.positivePrompt
        seed = (try? c.decode(Int.self, forKey: .seed)) ?? defaults.seed
        clipSkip = (try? c.decode(Int.self, forKey: .clipSkip)) ?? defaults.clipSkip
        tiledVAE = (try? c.decode(Bool.self, forKey: .tiledVAE)) ?? defaults.tiledVAE
        hiresFix = (try? c.decode(Bool.self, forKey: .hiresFix)) ?? defaults.hiresFix
        hiresSteps = (try? c.decode(Int.self, forKey: .hiresSteps)) ?? defaults.hiresSteps
        hiresStrength = (try? c.decode(Double.self, forKey: .hiresStrength)) ?? defaults.hiresStrength
        keepModelInMemory = (try? c.decode(Bool.self, forKey: .keepModelInMemory)) ?? defaults.keepModelInMemory
        preferCoreML = (try? c.decode(Bool.self, forKey: .preferCoreML)) ?? defaults.preferCoreML
        coreMLCompute = (try? c.decode(CoreMLCompute.self, forKey: .coreMLCompute)) ?? defaults.coreMLCompute
        previewEvery = (try? c.decode(Int.self, forKey: .previewEvery)) ?? defaults.previewEvery
        parallelBatch = (try? c.decode(Bool.self, forKey: .parallelBatch)) ?? defaults.parallelBatch
        safeMode = (try? c.decode(Bool.self, forKey: .safeMode)) ?? defaults.safeMode
        coreMLPhotoPad = (try? c.decode(Bool.self, forKey: .coreMLPhotoPad)) ?? defaults.coreMLPhotoPad
        fastDecode = (try? c.decode(Bool.self, forKey: .fastDecode)) ?? defaults.fastDecode
        simpleMode = (try? c.decode(Bool.self, forKey: .simpleMode)) ?? defaults.simpleMode
        qualityLevel = (try? c.decode(QualityLevel?.self, forKey: .qualityLevel)) ?? nil
        presetName = (try? c.decode(String?.self, forKey: .presetName)) ?? nil
        autoApplyLinkedPresets = (try? c.decode(Bool.self, forKey: .autoApplyLinkedPresets)) ?? defaults.autoApplyLinkedPresets
        settingsVersion = (try? c.decode(Int.self, forKey: .settingsVersion)) ?? 1
    }

    /// True when a value that a quality level controls is different.
    static func qualityFieldsDiffer(_ a: GenerationSettings, _ b: GenerationSettings) -> Bool {
        return a.steps != b.steps || a.cfgScale != b.cfgScale || a.sampler != b.sampler
            || a.hiresFix != b.hiresFix || a.hiresSteps != b.hiresSteps
            || a.hiresStrength != b.hiresStrength || a.clipSkip != b.clipSkip
            || a.negativePrompt != b.negativePrompt
    }

    /// Edit Picture runs Steps × Strength denoising steps (rounded, at least 1).
    static func stepsRun(steps: Int, strength: Double) -> Int {
        return max(1, Int((Double(steps) * min(1, max(0, strength))).rounded()))
    }

    /// Hi-res fix size: factor × size, longest side at most 1024, multiples of 64.
    static func hiresSize(width: Int, height: Int, factor: Double = 1.5) -> (Int, Int) {
        let s = min(factor, 1024.0 / Double(max(width, height)))
        let w = max(64, Int((Double(width) * s / 64).rounded(.down)) * 64)
        let h = max(64, Int((Double(height) * s / 64).rounded(.down)) * 64)
        return (w, h)
    }

    /// Default strength for Edit Picture, and when a painted mask is used.
    static var editStrengthDefault: Double { RulesStore.shared.double("num.edit.strengthDefault") }
    static var maskStrengthDefault: Double { RulesStore.shared.double("num.edit.maskStrengthDefault") }

    /// Keeps every value inside its allowed range.
    mutating func clamp() {
        steps = min(50, max(1, steps))
        cfgScale = min(20.0, max(1.0, cfgScale))
        strength = min(1.0, max(0.0, strength))
        batchSize = min(4, max(1, batchSize))
        clipSkip = min(2, max(1, clipSkip))
        previewEvery = min(10, max(0, previewEvery))
        hiresSteps = min(40, max(5, hiresSteps))
        hiresStrength = min(0.8, max(0.2, hiresStrength))
        if seed < -1 { seed = -1 }
        if seed > Int(UInt32.max) { seed = Int(UInt32.max) }
    }
}

/// Compute units offered for Core ML models.
enum CoreMLCompute: String, Codable, CaseIterable, Identifiable {
    /// .cpuAndNeuralEngine — fastest for "split_einsum" models (the iPhone ones).
    case neuralEngine
    /// .cpuAndGPU — for "original" models, or to compare speed.
    case gpu
    /// .all — let Core ML decide.
    case all

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .neuralEngine: return "CPU + Neural Engine"
        case .gpu: return "CPU + GPU"
        case .all: return "All (Core ML decides)"
        }
    }
}

/// Preview frequency choices shown in Settings.
enum PreviewFrequency {
    static let choices: [Int] = [0, 1, 2, 3, 5, 10]

    static func label(_ every: Int) -> String {
        switch every {
        case 0: return "Off"
        case 1: return "Every step"
        default: return "Every \(every) steps"
        }
    }
}

/// Size used for Edit Picture / Repaint / Extend: the photo's own shape, scaled to the
/// model's best working size (never a shrunk copy, never below what the model needs).
enum EditSizing {
    /// Core ML: the model's fixed size. MLX / Preview: `working(for:sdxl:lowMemory:)`.
    static func size(forPhoto photo: CGSize, model: ImportedModel?, lowMemory: Bool) -> (Int, Int) {
        plan(forPhoto: photo, model: model, lowMemory: lowMemory, extraBytes: 0).work
    }

    /// What an edit really does: the size it's made at, and the size it's upscaled to
    /// afterwards when the canvas was bigger than the safe cap (or memory was short).
    struct Plan {
        var work: (Int, Int)
        var target: (Int, Int)?
        var reason: String?
    }

    /// The most an edit is made at: SDXL ≈ 1.05 MP (e.g. 832×1216), SD 1.5 ≈ 0.6 MP.
    static let capXL: Double = 1_050_000
    static let capSD: Double = 600_000

    /// After an edit closed the app, the next ones use a smaller size (until one succeeds).
    static var safeSize: Bool {
        get { UserDefaults.standard.bool(forKey: "edit.safeSize") }
        set { UserDefaults.standard.set(newValue, forKey: "edit.safeSize") }
    }

    /// The full working size (`working`), capped at ~1.05 MP for SDXL (smaller after a crash
    /// or when free memory is short; `extraBytes` = LoRA files etc.). Keeps the shape;
    /// multiples of 64; SDXL never below 512 on a side.
    static func plan(forPhoto photo: CGSize, model: ImportedModel?, lowMemory: Bool, extraBytes: Double) -> Plan {
        if let locked = model?.lockedSize { return Plan(work: (locked.width, locked.height), target: nil, reason: nil) }
        let xl = model?.isSDXL == true && model?.engine == .mlx
        let full = working(for: photo, sdxl: xl, lowMemory: lowMemory)
        var cap: Double = xl ? capXL : capSD
        var reason: String? = nil
        if safeSize {
            cap *= 0.75
            reason = "smaller because the last edit closed the app"
        }
        let available = Double(os_proc_available_memory())
        if available > 0 {
            let base: Double = xl ? 3.4e9 : 1.6e9
            let perPixel: Double = xl ? 1.4e9 / 1e6 : 1.0e9 / 1e6
            let room = (available - 0.5e9 - base - extraBytes) / perPixel
            if room < cap {
                cap = max(450_000, room)
                reason = "smaller to fit the free memory"
            }
        }
        let area = Double(full.0 * full.1)
        guard area > cap else { return Plan(work: full, target: nil, reason: nil) }
        let k = (cap / area).squareRoot()
        let minSide = xl ? 512 : 256
        let w = max(minSide, Int(Double(full.0) * k) / 64 * 64)
        let h = max(minSide, Int(Double(full.1) * k) / 64 * 64)
        return Plan(work: (w, h), target: full, reason: reason)
    }

    /// "Original 768×2016 → made at 704×1408 → upscaled to 768×1536"
    static func label(original: CGSize, plan: Plan) -> String {
        var text = label(original: original, working: plan.work)
        if let t = plan.target { text += " → upscaled to \(t.0)×\(t.1)" }
        if let r = plan.reason { text += " (\(r))" }
        return text
    }

    /// The whole canvas scaled to the model's best area, keeping its shape:
    /// SDXL ≈ 1024×1024 (shortest side ≥ 768, longest ≤ 1536); SD 1.5 ≈ 640×640
    /// (shortest ≥ 512, longest ≤ 1024). Both sides are multiples of 64. A very long or
    /// wide canvas is limited on its longest side (the photo is padded to fit).
    static func working(for photo: CGSize, sdxl: Bool, lowMemory: Bool) -> (Int, Int) {
        let w = Double(max(1, photo.width)), h = Double(max(1, photo.height))
        let area: Double = sdxl ? (lowMemory ? 896.0 * 896.0 : 1024.0 * 1024.0) : (lowMemory ? 512.0 * 512.0 : 640.0 * 640.0)
        let minShort: Double = sdxl ? (lowMemory ? 640 : 768) : 512
        let maxLong: Double = sdxl ? 1536 : 1024
        var scale = (area / (w * h)).squareRoot()
        if min(w, h) * scale < minShort { scale = minShort / min(w, h) }
        var sw = w * scale, sh = h * scale
        if max(sw, sh) > maxLong {
            if sw >= sh { sw = maxLong } else { sh = maxLong }
        }
        let rw = max(Int(minShort) / 64 * 64, Int((sw / 64).rounded()) * 64)
        let rh = max(Int(minShort) / 64 * 64, Int((sh / 64).rounded()) * 64)
        return (min(Int(maxLong), rw), min(Int(maxLong), rh))
    }

    /// "Original 640×1228 → made at 832×1216"
    static func label(original: CGSize, working: (Int, Int)) -> String {
        "Original \(Int(original.width))×\(Int(original.height)) → made at \(working.0)×\(working.1)"
    }

    /// True when the app has little memory left (then edits use 512 instead of 768).
    static var lowMemory: Bool {
        let available = os_proc_available_memory()
        return available > 0 && available < 2_500_000_000
    }
}
