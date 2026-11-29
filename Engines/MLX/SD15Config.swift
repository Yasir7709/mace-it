import Foundation

/// Fixed architecture of Stable Diffusion 1.5 (what the MLX engine builds).
/// Adapted from mlx-swift-examples' StableDiffusion (which targets SD 2.1 / SDXL Turbo).
enum SD15 {
    // Text encoder: OpenAI CLIP ViT-L/14
    static let vocabSize = 49408
    static let textHidden = 768
    static let textLayers = 12
    static let textHeads = 12
    static let textMLP = 3072
    static let maxTokens = 77
    static let bosToken = 49406
    static let eosToken = 49407

    // UNet
    static let blockChannels = [320, 640, 1280, 1280]
    static let layersPerBlock = 2
    static let attentionHeads = 8            // SD 1.5: 8 heads in every block
    static let crossAttentionDim = 768
    static let timeEmbedDim = 1280
    static let unetGroups = 32
    static let latentChannels = 4

    // VAE
    static let vaeBlockChannels = [128, 256, 512, 512]
    static let vaeLayersPerBlock = 2
    static let vaeScale: Float = 0.18215

    // Noise schedule (scaled_linear)
    static let betaStart = 0.00085
    static let betaEnd = 0.012
    static let trainSteps = 1000

    /// File names of our converted format, inside "<name>-mlx/".
    static let unetFile = "unet.safetensors"
    static let textFile = "text_encoder.safetensors"
    static let vaeFile = "vae.safetensors"
    static let infoFile = "lumina-mlx.json"
}
