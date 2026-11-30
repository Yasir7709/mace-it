import Foundation

/// Fixed architecture of Stable Diffusion XL (also Pony, Illustrious, NoobAI and other
/// SDXL fine-tunes). Layout follows mlx-swift-examples' StableDiffusion (SDXL) and
/// diffusers' UNet2DConditionModel; weights come from single-file (LDM) checkpoints.
enum SDXL {
    // UNet
    static let blockChannels = [320, 640, 1280]
    /// Transformer blocks inside each attention layer, per level (first level: none).
    static let transformerDepth = [0, 2, 10]
    static let layersPerBlock = 2
    static let headDim = 64
    static let contextDim = 2048            // 768 (CLIP-L) + 1280 (OpenCLIP bigG)
    static let pooledDim = 1280
    static let timeIdDim = 256
    static let addEmbedInput = 2816         // 1280 pooled + 6 × 256 size features
    static let timeEmbedDim = 1280
    static let latentChannels = 4

    // VAE (same layout as SD 1.5, different scale; decoded in fp32 to avoid black images)
    static let vaeScale: Float = 0.13025

    // Text encoder 1: CLIP ViT-L/14 (same as SD 1.5)
    static let te1Hidden = 768, te1Layers = 12, te1Heads = 12, te1MLP = 3072
    // Text encoder 2: OpenCLIP ViT-bigG/14
    static let te2Hidden = 1280, te2Layers = 32, te2Heads = 20, te2MLP = 5120

    /// Quantization: groups of 64 values share one scale.
    static let groupSize = 64
    /// Text encoders are always 8-bit (prompt accuracy matters more than their size).
    static let textBits = 8

    // Converted files inside "<name>-mlx/"
    static let unetShardPrefix = "unet-"
    static let text1File = "text_encoder.safetensors"
    static let text2File = "text_encoder_2.safetensors"
    static let vaeFile = "vae.safetensors"
    static let format = "lumina-mlx-sdxl"

    /// Sizes SDXL was trained for (about one megapixel).
    static let sizes: [(Int, Int)] = [(1024, 1024), (832, 1216), (1216, 832), (896, 1152), (1152, 896)]
    /// Faster, smaller sizes (quality is lower below 1024).
    static let fastSizes: [(Int, Int)] = [(768, 768), (640, 960), (960, 640)]

    static func isStandardSize(width: Int, height: Int) -> Bool {
        (sizes + fastSizes).contains { $0.0 == width && $0.1 == height }
    }
}

/// What a converted MLX model folder holds (read from lumina-mlx.json).
struct MLXModelInfo {
    var family: ModelFamily
    var unetBits: Int          // 0 = fp16 (SD 1.5), 4 or 8 (SDXL)
    var inChannels: Int

    static func read(folder: URL) -> MLXModelInfo {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(SD15.infoFile)),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return MLXModelInfo(family: .sd15, unetBits: 0, inChannels: SD15.latentChannels)
        }
        let format = dict["format"] as? String ?? ""
        let family: ModelFamily = format == SDXL.format ? .sdxl : .sd15
        let bits = (dict["unet_bits"] as? NSNumber)?.intValue ?? 0
        let ch = (dict["unet_in_channels"] as? NSNumber)?.intValue ?? SD15.latentChannels
        return MLXModelInfo(family: family, unetBits: bits, inChannels: ch)
    }

    /// The UNet shard files of an SDXL folder, in order.
    static func unetShards(folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(SDXL.unetShardPrefix) && $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

/// Style of an SDXL fine-tune, guessed from its file name / metadata.
enum SDXLStyle: String {
    case standard, pony, illustrious, noobai

    var label: String? {
        switch self {
        case .standard: return nil
        case .pony: return "Pony"
        case .illustrious: return "Illustrious"
        case .noobai: return "NoobAI"
        }
    }

    /// Pony / Illustrious / NoobAI are anime-style models that want CLIP skip 2.
    var wantsClipSkip2: Bool { self != .standard }

    static func guess(_ text: String) -> SDXLStyle {
        let t = text.lowercased()
        if t.contains("noob") { return .noobai }
        if t.contains("illustrious") { return .illustrious }
        if t.contains("pony") || t.contains("score_9") || t.contains("autismmix") { return .pony }
        return .standard
    }
}

/// One size offered by the aspect chip for SDXL models.
struct SDXLSizeOption: Identifiable, Equatable {
    let title: String
    let width: Int
    let height: Int
    /// Smaller, faster sizes (quality is lower below 1024).
    let fast: Bool
    var id: String { "\(width)x\(height)" }
    var label: String { fast ? "\(title) Fast" : title }
}

extension SDXL {
    static let sizeOptions: [SDXLSizeOption] = [
        SDXLSizeOption(title: "1:1", width: 1024, height: 1024, fast: false),
        SDXLSizeOption(title: "2:3", width: 832, height: 1216, fast: false),
        SDXLSizeOption(title: "3:2", width: 1216, height: 832, fast: false),
        SDXLSizeOption(title: "3:4", width: 896, height: 1152, fast: false),
        SDXLSizeOption(title: "4:3", width: 1152, height: 896, fast: false),
        SDXLSizeOption(title: "1:1", width: 768, height: 768, fast: true),
        SDXLSizeOption(title: "2:3", width: 640, height: 960, fast: true),
        SDXLSizeOption(title: "3:2", width: 960, height: 640, fast: true)
    ]

    static func option(width: Int, height: Int) -> SDXLSizeOption? {
        sizeOptions.first { $0.width == width && $0.height == height }
    }
}

/// Moves the chosen size between SD 1.5 sizes and SDXL sizes, keeping the shape.
enum SizePresets {
    static func adapt(width: Int, height: Int, sdxl: Bool) -> (Int, Int) {
        let ratio = log(Double(max(1, width)) / Double(max(1, height)))
        if sdxl {
            if SDXL.option(width: width, height: height) != nil { return (width, height) }
            let full = SDXL.sizeOptions.filter { !$0.fast }
            let best = full.min { abs(log(Double($0.width) / Double($0.height)) - ratio) < abs(log(Double($1.width) / Double($1.height)) - ratio) }
            return best.map { ($0.width, $0.height) } ?? (1024, 1024)
        }
        if AspectRatio.matching(width: width, height: height) != nil { return (width, height) }
        // Custom SD 1.5 sizes stay; only SDXL-sized ones are moved back.
        if SDXL.option(width: width, height: height) == nil && max(width, height) <= 768 { return (width, height) }
        let best = AspectRatio.allCases.min {
            abs(log(Double($0.size.width) / Double($0.size.height)) - ratio) < abs(log(Double($1.size.width) / Double($1.size.height)) - ratio)
        }
        return best.map { ($0.size.width, $0.size.height) } ?? (512, 768)
    }

    /// The SDXL size with the same shape as the current one, full or fast.
    static func sdxl(width: Int, height: Int, fast: Bool) -> (Int, Int) {
        let ratio = log(Double(max(1, width)) / Double(max(1, height)))
        let pool = SDXL.sizeOptions.filter { $0.fast == fast }
        let best = pool.min { abs(log(Double($0.width) / Double($0.height)) - ratio) < abs(log(Double($1.width) / Double($1.height)) - ratio) }
        return best.map { ($0.width, $0.height) } ?? (fast ? (768, 768) : (1024, 1024))
    }
}
