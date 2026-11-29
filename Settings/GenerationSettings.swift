import Foundation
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

/// Aspect ratios offered by the composer's aspect chip.
/// Sizes stay multiples of 64, which SD 1.5 needs.
enum AspectRatio: String, CaseIterable, Identifiable {
    case portrait2x3 = "2:3"
    case landscape3x2 = "3:2"
    case square = "1:1"
    case tall9x16 = "9:16"
    case wide16x9 = "16:9"

    var id: String { rawValue }

    var size: (width: Int, height: Int) {
        switch self {
        case .portrait2x3: return (512, 768)
        case .landscape3x2: return (768, 512)
        case .square: return (512, 512)
        case .tall9x16: return (448, 768)
        case .wide16x9: return (768, 448)
        }
    }

    static func matching(width: Int, height: Int) -> AspectRatio? {
        return AspectRatio.allCases.first { $0.size.width == width && $0.size.height == height }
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
    /// Safe mode: tries to prevent nude or explicit images (off by default).
    var safeMode: Bool = false
    /// Make several images in ONE batch instead of one by one (more memory).
    var parallelBatch: Bool = false
    /// Settings screen: Simple (quality levels) or Advanced (everything).
    var simpleMode: Bool = true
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
        simpleMode = (try? c.decode(Bool.self, forKey: .simpleMode)) ?? defaults.simpleMode
        qualityLevel = (try? c.decode(QualityLevel?.self, forKey: .qualityLevel)) ?? nil
        settingsVersion = (try? c.decode(Int.self, forKey: .settingsVersion)) ?? 1
    }

    /// True when a value that a quality level controls is different.
    static func qualityFieldsDiffer(_ a: GenerationSettings, _ b: GenerationSettings) -> Bool {
        return a.steps != b.steps || a.cfgScale != b.cfgScale || a.sampler != b.sampler
            || a.hiresFix != b.hiresFix || a.hiresSteps != b.hiresSteps
            || a.hiresStrength != b.hiresStrength || a.clipSkip != b.clipSkip
    }

    /// Edit Picture runs Steps × Strength denoising steps (rounded, at least 1).
    static func stepsRun(steps: Int, strength: Double) -> Int {
        return max(1, Int((Double(steps) * min(1, max(0, strength))).rounded()))
    }

    /// Default strength for Edit Picture, and when a painted mask is used.
    static let editStrengthDefault = 0.65
    static let maskStrengthDefault = 0.75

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
