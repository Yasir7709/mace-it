import Foundation

/// Beginner "Simple" mode: one quality choice that sets steps, sampler, CFG, hi-res fix…
enum QualityLevel: String, Codable, CaseIterable, Identifiable {
    case veryLow, low, medium, high, ultra
    /// SDXL only: a few steps with a speed LoRA (Lightning, Hyper-SD, DMD2, LCM, Turbo).
    case fast

    var id: String { rawValue }

    /// Levels shown in Simple mode: SDXL models also get "Fast".
    static func levels(for model: ImportedModel?) -> [QualityLevel] {
        let base: [QualityLevel] = [.veryLow, .low, .medium, .high, .ultra]
        if let m = model, m.isSDXL, m.engine == .mlx { return [.fast] + base }
        return base
    }

    var displayName: String {
        switch self {
        case .fast: return "Fast"
        case .veryLow: return "Very Low"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .ultra: return "Ultra"
        }
    }

    /// Fits the 5-step control.
    var shortName: String {
        switch self {
        case .fast: return "Fast"
        case .veryLow: return "V. Low"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .ultra: return "Ultra"
        }
    }

    var blurb: String {
        switch self {
        case .fast: return "A few steps with a speed LoRA"
        case .veryLow: return "Quick sketch to try ideas"
        case .low: return "Fast, a bit rough"
        case .medium: return "Good balance (recommended)"
        case .high: return "More detail, slower"
        case .ultra: return "Best detail; SD 1.5 MLX models also upscale 1.5×"
        }
    }

    /// Step multiplier relative to the model's recommended (or default) steps.
    var stepFactor: Double {
        switch self {
        case .fast: return 0.3
        case .veryLow: return 0.4
        case .low: return 0.6
        case .medium: return 1.0
        case .high: return 1.3
        case .ultra: return 1.3
        }
    }

    /// Settings for this level, adapted to the model type and its recommended values.
    func apply(to base: GenerationSettings, model: ImportedModel?, speed: SpeedLoRAInfo? = nil) -> GenerationSettings {
        // "Fast" only exists for SDXL (MLX); other models use Low instead.
        if self == .fast && !(model?.isSDXL == true && model?.engine == .mlx) {
            return QualityLevel.low.apply(to: base, model: model)
        }
        var s = base
        let kind = model?.engine ?? .preview
        let rec = model?.recommended
        let baseSteps = rec?.steps ?? 25
        s.steps = min(50, max(6, Int((Double(baseSteps) * stepFactor).rounded())))
        s.cfgScale = rec?.cfg ?? 7.0
        if let r = rec?.sampler, kind.supportedSamplers.contains(r) {
            s.sampler = r
        } else {
            s.sampler = kind == .coreML ? .dpmpp2m : .dpmpp2mKarras
        }
        if let clip = rec?.clipSkip {
            s.clipSkip = clip
        } else if model?.looksAnime == true {
            s.clipSkip = 2 // built-in default for anime-style models
        }
        // Hi-res fix only exists for SD 1.5 MLX models (SDXL is already high resolution).
        s.hiresFix = (kind == .mlx && self == .ultra && model?.isSDXL != true)
        if let m = model, m.isSDXL {
            // SDXL: fast sizes for the quick levels, full ~1 MP sizes from Medium up
            // (e.g. Medium = 25 steps at 832×1216), keeping the current shape.
            let fast = self == .veryLow || self == .low
            if m.lockedSize == nil {
                let size = SizePresets.sdxl(width: s.width, height: s.height, fast: fast)
                s.width = size.0
                s.height = size.1
            }
            let xlSteps: [QualityLevel: Int] = [.fast: 12, .veryLow: 10, .low: 16, .medium: 25, .high: 32, .ultra: 40]
            if let r = rec?.steps {
                s.steps = min(50, max(6, Int((Double(r) * stepFactor).rounded())))
            } else {
                s.steps = xlSteps[self] ?? 25
            }
            if rec?.cfg == nil { s.cfgScale = m.sdxlStyle == .standard ? 6.0 : 6.5 }
            if rec?.sampler == nil && kind == .mlx {
                s.sampler = m.sdxlStyle == .standard ? .dpmpp2mKarras : .eulerA
            }
        }
        if let sp = speed, kind == .mlx {
            // A speed LoRA is on: every level uses its steps, CFG and sampler (normal step
            // counts would spoil it), at the full size. The cards show a "Speed LoRA" tag.
            if let m = model, m.isSDXL, m.lockedSize == nil {
                let size = SizePresets.sdxl(width: s.width, height: s.height, fast: false)
                s.width = size.0
                s.height = size.1
            }
            s.steps = sp.steps
            s.cfgScale = sp.cfg
            if kind.supportedSamplers.contains(sp.sampler) { s.sampler = sp.sampler }
            s.hiresFix = false
        } else if self == .fast, let m = model, m.isSDXL {
            // No speed LoRA: the quickest normal settings (Fast size, 8 steps; quicker than Very Low).
            s.steps = 8
            s.hiresFix = false
        }
        s.hiresSteps = 15
        s.hiresStrength = 0.5
        s.qualityLevel = self
        s.presetName = nil
        s.clamp()
        return s
    }
}

/// Settings a model's author recommends (e.g. on Civitai). Saved per model.
struct RecommendedSettings: Codable, Hashable {
    var steps: Int?
    var cfg: Double?
    var sampler: Sampler?
    var clipSkip: Int?
    /// From Civitai: trigger words, a suggested negative prompt, the usual size, and where it came from.
    var trainedWords: [String]? = nil
    var negativePrompt: String? = nil
    var width: Int? = nil
    var height: Int? = nil
    var source: String? = nil

    var isEmpty: Bool { steps == nil && cfg == nil && sampler == nil && clipSkip == nil }
}

/// Measured speed per model, used to estimate how long a quality level takes.
struct ModelTiming: Codable {
    /// Seconds per denoising step at 512×512 (scaled linearly with pixel count).
    var secondsPerStep512: Double
    /// Fixed time per image: prompt encoding + decoding.
    var overheadSeconds: Double
    var samples: Int
}

@MainActor
final class TimingStore: ObservableObject {
    static let shared = TimingStore()
    @Published private(set) var timings: [String: ModelTiming] = [:]
    private let url = AppPaths.applicationSupport.appendingPathComponent("timings.json")

    init() {
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: ModelTiming].self, from: data) {
            timings = decoded
        }
    }

    /// Records one finished image (skipped for hi-res runs: they mix two sizes).
    func record(modelKey: String, secondsPerStep: Double, width: Int, height: Int, overhead: Double) {
        guard secondsPerStep > 0, secondsPerStep.isFinite else { return }
        let scale = Double(width * height) / Double(512 * 512)
        let sps512 = secondsPerStep / max(0.1, scale)
        var t = timings[modelKey] ?? ModelTiming(secondsPerStep512: sps512, overheadSeconds: overhead, samples: 0)
        let w = t.samples == 0 ? 1.0 : 0.3      // moving average, newer counts more
        t.secondsPerStep512 = t.secondsPerStep512 * (1 - w) + sps512 * w
        t.overheadSeconds = t.overheadSeconds * (1 - w) + max(0, overhead) * w
        t.samples += 1
        timings[modelKey] = t
        if let data = try? JSONEncoder().encode(timings) { try? data.write(to: url, options: .atomic) }
    }

    /// Estimated seconds for one image with these settings, or nil until measured.
    func estimate(modelKey: String, settings s: GenerationSettings) -> Double? {
        guard let t = timings[modelKey] else { return nil }
        let scale = Double(s.width * s.height) / Double(512 * 512)
        var seconds = t.overheadSeconds + Double(s.steps) * t.secondsPerStep512 * scale
        if s.hiresFix {
            let run2 = GenerationSettings.stepsRun(steps: s.hiresSteps, strength: s.hiresStrength)
            seconds += Double(run2) * t.secondsPerStep512 * scale * 2.25 * 1.15 + t.overheadSeconds * 2
        }
        return seconds
    }

    static func format(_ seconds: Double?) -> String {
        guard let s = seconds else { return "~?" }
        if s < 60 { return "~\(Int(s.rounded())) s" }
        return "~\(Int(s / 60)) min \(Int(s.truncatingRemainder(dividingBy: 60)))s"
    }
}
