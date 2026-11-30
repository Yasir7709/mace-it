import Foundation

/// Maps single-file SDXL (LDM) names to our MLX names.
///   model.diffusion_model.*                      → UNet (label_emb = size/pooled embedding)
///   conditioner.embedders.0.transformer.*        → text encoder 1 (CLIP ViT-L, HF names)
///   conditioner.embedders.1.model.*              → text encoder 2 (OpenCLIP bigG names)
///   first_stage_model.*                          → VAE (same layout as SD 1.5)
enum SDXLKeyMap {

    enum Part: String, CaseIterable {
        case unet, text1, text2, vae
        var label: String {
            switch self {
            case .unet: return "UNet"
            case .text1: return "text encoder 1"
            case .text2: return "text encoder 2"
            case .vae: return "VAE"
            }
        }
    }

    /// Special handling the converter needs for some source tensors.
    enum Special {
        case none
        /// OpenCLIP's fused q/k/v ("in_proj") → split into three layers.
        case splitQKV(prefix: String, isBias: Bool)
        /// The bigG text projection, kept as a plain matrix used as x · P.
        case projection(transposeFromLinear: Bool)
    }

    static let textProjectionName = "text_projection"

    static func map(_ key: String) -> (part: Part, name: String, special: Special)? {
        if key.hasPrefix("model_ema.") || key.hasSuffix("position_ids") { return nil }

        if key.hasPrefix("model.diffusion_model.") {
            let rest = String(key.dropFirst("model.diffusion_model.".count))
            return mapUNet(rest).map { (.unet, $0, .none) }
        }
        if key.hasPrefix("conditioner.embedders.0.transformer.") {
            var rest = String(key.dropFirst("conditioner.embedders.0.transformer.".count))
            if rest.hasPrefix("text_model.") { rest = String(rest.dropFirst("text_model.".count)) }
            guard rest.hasPrefix("embeddings.") || rest.hasPrefix("encoder.") || rest.hasPrefix("final_layer_norm.") else { return nil }
            return (.text1, rest, .none)
        }
        if key.hasPrefix("conditioner.embedders.1.model.") {
            let rest = String(key.dropFirst("conditioner.embedders.1.model.".count))
            return mapOpenCLIP(rest)
        }
        // Rare: second encoder already in Hugging Face naming.
        if key.hasPrefix("conditioner.embedders.1.transformer.") {
            var rest = String(key.dropFirst("conditioner.embedders.1.transformer.".count))
            if rest == "text_projection.weight" { return (.text2, textProjectionName, .projection(transposeFromLinear: true)) }
            if rest.hasPrefix("text_model.") { rest = String(rest.dropFirst("text_model.".count)) }
            guard rest.hasPrefix("embeddings.") || rest.hasPrefix("encoder.") || rest.hasPrefix("final_layer_norm.") else { return nil }
            return (.text2, rest, .none)
        }
        if key.hasPrefix("first_stage_model.") {
            let rest = String(key.dropFirst("first_stage_model.".count))
            return SD15KeyMap.mapVAE(rest).map { (.vae, $0, .none) }
        }
        return nil
    }

    // MARK: UNet

    static func mapUNet(_ k: String) -> String? {
        let parts = k.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return nil }
        func tail(_ from: Int) -> [String] { Array(parts[from...]) }

        switch parts[0] {
        case "time_embed":
            guard parts.count >= 3 else { return nil }
            let layer = parts[1] == "0" ? "linear_1" : (parts[1] == "2" ? "linear_2" : nil)
            guard let l = layer else { return nil }
            return (["time_embedding", l] + tail(2)).joined(separator: ".")

        case "label_emb":
            // label_emb.0.0 → linear_1, label_emb.0.2 → linear_2
            guard parts.count >= 4, parts[1] == "0" else { return nil }
            let layer = parts[2] == "0" ? "linear_1" : (parts[2] == "2" ? "linear_2" : nil)
            guard let l = layer else { return nil }
            return (["add_embedding", l] + tail(3)).joined(separator: ".")

        case "input_blocks":
            guard parts.count >= 4, let i = Int(parts[1]), let j = Int(parts[2]) else { return nil }
            if i == 0 { return (["conv_in"] + tail(3)).joined(separator: ".") }
            let block = (i - 1) / 3, layer = (i - 1) % 3
            if layer == 2 {
                guard parts.count >= 5, parts[3] == "op" else { return nil }
                return (["down_blocks", "\(block)", "downsample", "conv"] + tail(4)).joined(separator: ".")
            }
            if j == 0 { return SD15KeyMap.mapResnet(["down_blocks", "\(block)", "resnets", "\(layer)"], tail(3)) }
            if j == 1 { return SD15KeyMap.mapTransformer(["down_blocks", "\(block)", "attentions", "\(layer)"], tail(3)) }
            return nil

        case "middle_block":
            guard parts.count >= 3, let j = Int(parts[1]) else { return nil }
            switch j {
            case 0: return SD15KeyMap.mapResnet(["mid_block", "resnets", "0"], tail(2))
            case 1: return SD15KeyMap.mapTransformer(["mid_block", "attentions", "0"], tail(2))
            case 2: return SD15KeyMap.mapResnet(["mid_block", "resnets", "1"], tail(2))
            default: return nil
            }

        case "output_blocks":
            guard parts.count >= 4, let i = Int(parts[1]), let j = Int(parts[2]) else { return nil }
            let block = i / 3, layer = i % 3
            if j == 0 { return SD15KeyMap.mapResnet(["up_blocks", "\(block)", "resnets", "\(layer)"], tail(3)) }
            if parts[3] == "conv" {
                return (["up_blocks", "\(block)", "upsample", "conv"] + tail(4)).joined(separator: ".")
            }
            if j == 1 && SDXL.transformerDepth.reversed()[block] > 0 {
                return SD15KeyMap.mapTransformer(["up_blocks", "\(block)", "attentions", "\(layer)"], tail(3))
            }
            return nil

        case "out":
            guard parts.count >= 3 else { return nil }
            if parts[1] == "0" { return (["conv_norm_out"] + tail(2)).joined(separator: ".") }
            if parts[1] == "2" { return (["conv_out"] + tail(2)).joined(separator: ".") }
            return nil

        default:
            return nil
        }
    }

    // MARK: OpenCLIP bigG

    private static func mapOpenCLIP(_ k: String) -> (part: Part, name: String, special: Special)? {
        switch k {
        case "token_embedding.weight": return (.text2, "embeddings.token_embedding.weight", .none)
        case "positional_embedding": return (.text2, "embeddings.position_embedding.weight", .none)
        case "ln_final.weight": return (.text2, "final_layer_norm.weight", .none)
        case "ln_final.bias": return (.text2, "final_layer_norm.bias", .none)
        case "text_projection": return (.text2, textProjectionName, .projection(transposeFromLinear: false))
        default: break
        }
        let p = k.split(separator: ".").map(String.init)
        // transformer.resblocks.N.<rest>
        guard p.count >= 5, p[0] == "transformer", p[1] == "resblocks", let n = Int(p[2]) else { return nil }
        let base = "encoder.layers.\(n)."
        let rest = Array(p[3...]).joined(separator: ".")
        switch rest {
        case "attn.in_proj_weight": return (.text2, base + "self_attn", .splitQKV(prefix: base + "self_attn", isBias: false))
        case "attn.in_proj_bias": return (.text2, base + "self_attn", .splitQKV(prefix: base + "self_attn", isBias: true))
        case "attn.out_proj.weight": return (.text2, base + "self_attn.out_proj.weight", .none)
        case "attn.out_proj.bias": return (.text2, base + "self_attn.out_proj.bias", .none)
        case "ln_1.weight": return (.text2, base + "layer_norm1.weight", .none)
        case "ln_1.bias": return (.text2, base + "layer_norm1.bias", .none)
        case "ln_2.weight": return (.text2, base + "layer_norm2.weight", .none)
        case "ln_2.bias": return (.text2, base + "layer_norm2.bias", .none)
        case "mlp.c_fc.weight": return (.text2, base + "mlp.fc1.weight", .none)
        case "mlp.c_fc.bias": return (.text2, base + "mlp.fc1.bias", .none)
        case "mlp.c_proj.weight": return (.text2, base + "mlp.fc2.weight", .none)
        case "mlp.c_proj.bias": return (.text2, base + "mlp.fc2.bias", .none)
        default: return nil
        }
    }
}
