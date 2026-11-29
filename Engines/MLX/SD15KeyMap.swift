import Foundation

/// Maps the original single-file SD 1.5 (LDM) parameter names to the MLX model's names.
///   model.diffusion_model.*            → unet file
///   cond_stage_model.transformer.*     → text encoder file (with or without "text_model.")
///   first_stage_model.*                → vae file
/// Returns nil for keys we don't need (model_ema.*, position_ids, alphas_cumprod, …).
enum SD15KeyMap {

    enum Part: String, CaseIterable {
        case unet, text, vae
        var fileName: String {
            switch self {
            case .unet: return SD15.unetFile
            case .text: return SD15.textFile
            case .vae: return SD15.vaeFile
            }
        }
    }

    static func map(_ key: String) -> (part: Part, name: String)? {
        if key.hasPrefix("model_ema.") || key.hasSuffix("position_ids") { return nil }

        if key.hasPrefix("model.diffusion_model.") {
            let rest = String(key.dropFirst("model.diffusion_model.".count))
            return mapUNet(rest).map { (.unet, $0) }
        }
        if key.hasPrefix("cond_stage_model.transformer.") {
            var rest = String(key.dropFirst("cond_stage_model.transformer.".count))
            if rest.hasPrefix("text_model.") { rest = String(rest.dropFirst("text_model.".count)) }
            guard rest.hasPrefix("embeddings.") || rest.hasPrefix("encoder.") || rest.hasPrefix("final_layer_norm.") else {
                return nil
            }
            return (.text, rest)
        }
        if key.hasPrefix("first_stage_model.") {
            let rest = String(key.dropFirst("first_stage_model.".count))
            return mapVAE(rest).map { (.vae, $0) }
        }
        return nil
    }

    // MARK: UNet

    private static func mapUNet(_ k: String) -> String? {
        var parts = k.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }

        func tail(_ from: Int) -> [String] { Array(parts[from...]) }

        switch parts[0] {
        case "time_embed":
            guard parts.count >= 3 else { return nil }
            let layer = parts[1] == "0" ? "linear_1" : (parts[1] == "2" ? "linear_2" : nil)
            guard let l = layer else { return nil }
            return (["time_embedding", l] + tail(2)).joined(separator: ".")

        case "input_blocks":
            guard parts.count >= 4, let i = Int(parts[1]), let j = Int(parts[2]) else { return nil }
            if i == 0 { return (["conv_in"] + tail(3)).joined(separator: ".") }
            let block = (i - 1) / 3, layer = (i - 1) % 3
            if layer == 2 {
                // input_blocks.3/6/9.0.op.* → downsample conv
                guard parts.count >= 5, parts[3] == "op" else { return nil }
                return (["down_blocks", "\(block)", "downsample", "conv"] + tail(4)).joined(separator: ".")
            }
            if j == 0 {
                return mapResnet(["down_blocks", "\(block)", "resnets", "\(layer)"], tail(3))
            }
            return mapTransformer(["down_blocks", "\(block)", "attentions", "\(layer)"], tail(3))

        case "middle_block":
            guard parts.count >= 3, let j = Int(parts[1]) else { return nil }
            switch j {
            case 0: return mapResnet(["mid_block", "resnets", "0"], tail(2))
            case 1: return mapTransformer(["mid_block", "attentions", "0"], tail(2))
            case 2: return mapResnet(["mid_block", "resnets", "1"], tail(2))
            default: return nil
            }

        case "output_blocks":
            guard parts.count >= 4, let i = Int(parts[1]), let j = Int(parts[2]) else { return nil }
            let block = i / 3, layer = i % 3
            if j == 0 {
                return mapResnet(["up_blocks", "\(block)", "resnets", "\(layer)"], tail(3))
            }
            // ".N.conv.*" is the upsampler; anything else at index 1 is the attention.
            if parts[3] == "conv" {
                return (["up_blocks", "\(block)", "upsample", "conv"] + tail(4)).joined(separator: ".")
            }
            if j == 1 && block > 0 {
                return mapTransformer(["up_blocks", "\(block)", "attentions", "\(layer)"], tail(3))
            }
            return nil

        case "out":
            guard parts.count >= 3 else { return nil }
            if parts[1] == "0" { return (["conv_norm_out"] + tail(2)).joined(separator: ".") }
            if parts[1] == "2" { return (["conv_out"] + tail(2)).joined(separator: ".") }
            return nil

        default:
            parts = []
            return nil
        }
    }

    /// ResBlock: in_layers.0 → norm1, in_layers.2 → conv1, emb_layers.1 → time_emb_proj,
    /// out_layers.0 → norm2, out_layers.3 → conv2, skip_connection → conv_shortcut.
    private static func mapResnet(_ prefix: [String], _ rest: [String]) -> String? {
        guard rest.count >= 2 else { return nil }
        var mapped: [String]
        switch (rest[0], rest.count >= 3 ? rest[1] : "") {
        case ("in_layers", "0"): mapped = ["norm1"] + Array(rest[2...])
        case ("in_layers", "2"): mapped = ["conv1"] + Array(rest[2...])
        case ("emb_layers", "1"): mapped = ["time_emb_proj"] + Array(rest[2...])
        case ("out_layers", "0"): mapped = ["norm2"] + Array(rest[2...])
        case ("out_layers", "3"): mapped = ["conv2"] + Array(rest[2...])
        default:
            if rest[0] == "skip_connection" {
                mapped = ["conv_shortcut"] + Array(rest[1...])
            } else {
                return nil
            }
        }
        return (prefix + mapped).joined(separator: ".")
    }

    /// SpatialTransformer: names match except to_out.0 → to_out, ff.net.0.proj → ff.geglu,
    /// ff.net.2 → ff.out.
    private static func mapTransformer(_ prefix: [String], _ rest: [String]) -> String? {
        var joined = rest.joined(separator: ".")
        joined = joined.replacingOccurrences(of: ".to_out.0.", with: ".to_out.")
        joined = joined.replacingOccurrences(of: ".ff.net.0.proj.", with: ".ff.geglu.")
        joined = joined.replacingOccurrences(of: ".ff.net.2.", with: ".ff.out.")
        return (prefix + [joined]).joined(separator: ".")
    }

    // MARK: VAE

    private static func mapVAE(_ k: String) -> String? {
        let p = k.split(separator: ".").map(String.init)
        guard p.count >= 2 else { return nil }
        if p[0] == "quant_conv" || p[0] == "post_quant_conv" { return k }
        guard p[0] == "encoder" || p[0] == "decoder" else { return nil }
        let side = p[0]
        let rest = Array(p[1...])
        guard rest.count >= 2 else { return nil }

        switch rest[0] {
        case "conv_in", "conv_out":
            return k
        case "norm_out":
            return ([side, "conv_norm_out"] + Array(rest[1...])).joined(separator: ".")
        case "mid":
            switch rest[1] {
            case "block_1": return vaeResnet([side, "mid_block", "resnets", "0"], Array(rest[2...]))
            case "block_2": return vaeResnet([side, "mid_block", "resnets", "1"], Array(rest[2...]))
            case "attn_1": return vaeAttention([side, "mid_block", "attention"], Array(rest[2...]))
            default: return nil
            }
        case "down", "up":
            guard rest.count >= 4, let level = Int(rest[1]) else { return nil }
            let blockName = side == "encoder" ? "down_blocks" : "up_blocks"
            // The decoder's "up" levels are stored in reverse order.
            let index = side == "encoder" ? level : (SD15.vaeBlockChannels.count - 1 - level)
            switch rest[2] {
            case "block":
                guard let j = Int(rest[3]) else { return nil }
                return vaeResnet([side, blockName, "\(index)", "resnets", "\(j)"], Array(rest[4...]))
            case "downsample":
                return ([side, blockName, "\(index)", "downsample"] + Array(rest[3...])).joined(separator: ".")
            case "upsample":
                return ([side, blockName, "\(index)", "upsample"] + Array(rest[3...])).joined(separator: ".")
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private static func vaeResnet(_ prefix: [String], _ rest: [String]) -> String? {
        guard !rest.isEmpty else { return nil }
        var r = rest
        if r[0] == "nin_shortcut" { r[0] = "conv_shortcut" }
        guard ["norm1", "conv1", "norm2", "conv2", "conv_shortcut"].contains(r[0]) else { return nil }
        return (prefix + r).joined(separator: ".")
    }

    private static func vaeAttention(_ prefix: [String], _ rest: [String]) -> String? {
        guard !rest.isEmpty else { return nil }
        let names = ["norm": "group_norm", "q": "query", "k": "key", "v": "value", "proj_out": "proj_attn",
                     // some files already use diffusers-style names
                     "group_norm": "group_norm", "query": "query", "key": "key", "value": "value",
                     "proj_attn": "proj_attn", "to_q": "query", "to_k": "key", "to_v": "value"]
        if rest[0] == "to_out", rest.count >= 3 {
            return (prefix + ["proj_attn"] + Array(rest[2...])).joined(separator: ".")
        }
        guard let mapped = names[rest[0]] else { return nil }
        return (prefix + [mapped] + Array(rest[1...])).joined(separator: ".")
    }
}
