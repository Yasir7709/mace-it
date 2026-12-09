import Foundation
import CoreGraphics

/// Which engine a model runs on.
enum EngineKind: String, Codable, CaseIterable, Identifiable {
    case coreML = "coreml"
    case mlx = "mlx"
    /// Phase 1 placeholder engine (no model needed).
    case preview = "preview"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .coreML: return "Core ML"
        case .mlx: return "MLX Swift"
        case .preview: return "Preview"
        }
    }

    /// Samplers each engine supports. The settings sheet only shows these.
    var supportedSamplers: [Sampler] {
        switch self {
        case .coreML: return [.dpmpp2m, .pndm]
        case .mlx: return [.eulerA, .euler, .ddim, .dpmpp2m, .dpmpp2mKarras, .lcm, .eulerTrailing, .eulerATrailing]
        case .preview: return [.eulerA, .euler, .ddim, .dpmpp2m, .dpmpp2mKarras, .pndm, .lcm, .eulerTrailing, .eulerATrailing]
        }
    }
}

enum Sampler: String, Codable, CaseIterable, Identifiable {
    case eulerA = "euler_a"
    case euler = "euler"
    case ddim = "ddim"
    case dpmpp2m = "dpmpp_2m"
    case dpmpp2mKarras = "dpmpp_2m_karras"
    case pndm = "pndm"
    /// For speed LoRAs (LCM, DMD2): few steps, CFG 1–2.
    case lcm = "lcm"
    /// Euler with "trailing" / sgm_uniform timesteps (SDXL-Lightning, Hyper-SD).
    case eulerTrailing = "euler_trailing"
    /// Euler A with trailing timesteps (Turbo-style LoRAs).
    case eulerATrailing = "euler_a_trailing"

    var id: String { rawValue }

    /// Samplers made for speed LoRAs (trailing timesteps).
    var isFastSampler: Bool { self == .lcm || self == .eulerTrailing || self == .eulerATrailing }

    var displayName: String {
        switch self {
        case .eulerA: return "Euler A"
        case .euler: return "Euler"
        case .ddim: return "DDIM"
        case .dpmpp2m: return "DPM++ 2M"
        case .dpmpp2mKarras: return "DPM++ 2M Karras"
        case .pndm: return "PNDM"
        case .lcm: return "LCM"
        case .eulerTrailing: return "Euler · Trailing"
        case .eulerATrailing: return "Euler A · Trailing"
        }
    }
}

/// A LoRA to apply for one generation (MLX only, Phase 4).
struct LoRASelection: Codable, Hashable {
    var name: String
    var fileURL: URL
    var weight: Double
}

/// Everything an engine needs to make one image.
struct GenerationRequest {
    var prompt: String
    var negativePrompt: String
    var width: Int
    var height: Int
    var steps: Int
    var cfgScale: Double
    var sampler: Sampler
    /// Always a real seed here (never -1); the controller resolves random seeds.
    var seed: UInt32
    /// 0...1. 1.0 = ignore the input image, lower = keep more of it.
    var strength: Double
    var inputImage: CGImage?
    var loras: [LoRASelection]
    var clipSkip: Int
    var tiledVAE: Bool
    /// Send a live preview every N steps (0 = never).
    var previewEvery: Int = 3
    /// Edit Picture mask (white = change), same framing as inputImage. MLX only.
    var mask: CGImage? = nil
    /// Hi-res fix (MLX only): upscale 1.5× and run a second img2img pass.
    var hiresFix: Bool = false
    var hiresSteps: Int = 15
    var hiresStrength: Double = 0.5
    /// Images to make in ONE batch ("Generate at the same time"). 1 = one image.
    var batchCount: Int = 1
    /// Core ML: fit the photo with padding (true) or crop it (false).
    var photoPad: Bool = true
    /// Safe mode on: Core ML models use their safety checker when they have one.
    var safeMode: Bool = false
    /// Extend Picture: match colours at the seam and run a light second pass along it (MLX).
    var isExtend: Bool = false
    /// MLX: decode the final image with the tiny decoder (TAESD), much faster, a bit softer.
    var fastDecode: Bool = false
    /// "Keep model in memory": keep the UNet loaded between images (MLX SDXL reads it per image).
    var keepModelLoaded: Bool = true
    /// Shown in crash notes / "Finish last image".
    var modelName: String = ""
    /// Inpaint Pro (experimental): folder with the Fooocus head + patch, for Repaint / Extend.
    var inpaintPro: URL? = nil
}

/// Progress events streamed by an engine while it works.
enum GenerationEvent {
    case progress(step: Int, total: Int, preview: CGImage?)
    case finished(CGImage)
    case failed(String)
    /// A short message for the person (e.g. "prompt was cut at 77 tokens").
    case notice(String)
    /// How many layers of a LoRA were applied (MLX).
    case loraReport(name: String, applied: Int, total: Int)
    /// Live preview of ONE image of a batch (index 0…n-1).
    case imagePreview(index: Int, image: CGImage)
    /// Edit engine used and how it went (Inpaint Pro / Standard), for Info.
    case editReport(String)
    /// How long one preparation step took (Info › time per stage).
    case timing(name: String, seconds: Double)
    /// Replaces the "Preparing…" line (e.g. "Preparing Inpaint Pro for WAI… 40%").
    case status(String)
    /// The model's own safety checker hid an image (Safe mode).
    case blocked
    /// Peak memory MLX used for this image (bytes).
    case memory(peakBytes: Int64)
    /// Whether the VAE really used tiles (Info: "Off (enough memory)" / "On (low memory)").
    case tiledVAE(on: Bool)
}

/// Description of the model an engine should load.
struct EngineModelDescriptor {
    var name: String
    var url: URL
    var engine: EngineKind
    /// Keep every part loaded between images (fast) instead of loading each part
    /// only while it's needed (saves memory, but reloads every time).
    var keepResident: Bool = true
    var compute: CoreMLCompute = .neuralEngine
    /// Load the Core ML safety checker (Safe mode on and SafetyChecker.mlmodelc present).
    var safetyChecker: Bool = false
}

/// Every engine (Fake, Core ML, MLX) implements this.
protocol ImageGenerationEngine: AnyObject {
    var kind: EngineKind { get }
    /// True while a model is loaded in memory.
    var isLoaded: Bool { get }

    /// Load the model (can be slow). Pass nil for engines that need no model.
    func load(model: EngineModelDescriptor?) async throws
    func unload()

    /// Starts generating. The work runs off the main thread.
    /// The stream ends after `.finished` / `.failed`, or when cancelled.
    func generate(_ request: GenerationRequest) -> AsyncStream<GenerationEvent>

    func cancel()
}

enum EngineError: LocalizedError {
    case notAvailableYet(String)
    case modelMissing

    var errorDescription: String? {
        switch self {
        case .notAvailableYet(let what): return what
        case .modelMissing: return "The model file could not be found. Try importing it again."
        }
    }
}
