import Foundation

/// Reads ONLY the header of a .safetensors file (never the whole file) and
/// guesses what kind of model it is from tensor names and shapes.
///
/// Format: 8 bytes little-endian header length N, then N bytes of JSON:
/// { "tensor.name": { "dtype": "F16", "shape": [..], "data_offsets": [a, b] }, "__metadata__": {...} }
enum SafetensorsInspector {

    enum Kind: Equatable {
        case sd15Checkpoint(inpainting: Bool)
        case sd15LoRA
        /// SDXL and its fine-tunes (Pony, Illustrious, NoobAI…).
        case sdxlCheckpoint(inpainting: Bool)
        case sdxlLoRA
        case rejected(String)
    }

    struct Result {
        var kind: Kind
        var tensorCount: Int
        var dtype: String?
    }

    /// Biggest header we accept (real ones are a few MB at most).
    static let maxHeaderBytes: UInt64 = 100 * 1024 * 1024

    static func inspect(url: URL) -> Result {
        guard let header = readHeader(url: url) else {
            return Result(kind: .rejected("This file couldn't be read as a .safetensors model. It may be damaged or not a model file."),
                          tensorCount: 0, dtype: nil)
        }
        var shapes: [String: [Int]] = [:]
        var firstDtype: String?
        for (key, value) in header where key != "__metadata__" {
            guard let entry = value as? [String: Any] else { continue }
            if let shape = entry["shape"] as? [Any] {
                shapes[key] = shape.compactMap { ($0 as? NSNumber)?.intValue }
            } else {
                shapes[key] = []
            }
            if firstDtype == nil, let d = entry["dtype"] as? String { firstDtype = d }
        }
        let kind = classify(shapes: shapes)
        return Result(kind: kind, tensorCount: shapes.count, dtype: firstDtype)
    }

    /// Returns the parsed JSON header or nil when unreadable.
    static func readHeader(url: URL) -> [String: Any]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let lengthData = try? handle.read(upToCount: 8), lengthData.count == 8 else { return nil }
        var length: UInt64 = 0
        for (i, byte) in lengthData.enumerated() {
            length |= UInt64(byte) << (8 * UInt64(i))
        }
        guard length > 1, length < maxHeaderBytes else { return nil }
        guard let json = try? handle.read(upToCount: Int(length)), json.count == Int(length) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: json, options: []),
              let dict = object as? [String: Any] else { return nil }
        return dict
    }

    // MARK: - Classification

    static func classify(shapes: [String: [Int]]) -> Kind {
        let keys = Array(shapes.keys)
        if keys.isEmpty {
            return .rejected("This file has no tensors in it, so it isn't a usable model.")
        }
        func any(_ test: (String) -> Bool) -> Bool { keys.contains(where: test) }

        let isLoRA = any { k in
            k.contains("lora_up") || k.contains("lora_down") || k.contains("lora_A") ||
            k.contains("lora_B") || k.hasPrefix("lora_unet_") || k.hasPrefix("lora_te") ||
            k.contains(".hada_") || k.contains("lokr_")
        }

        // --- Families we can recognise in both checkpoints and LoRAs ---
        if let other = unsupportedFamily(keys: keys) {
            return .rejected("This looks like a \(other) \(isLoRA ? "LoRA" : "model"). It isn't supported: only SD 1.5 and SDXL (including Pony, Illustrious and NoobAI) work in this app.")
        }
        let fluxLike = any { k in
            k.contains("double_blocks") || k.contains("single_blocks") ||
            k.contains("single_transformer_blocks") || k.contains("lora_transformer_single")
        }
        if fluxLike {
            return .rejected("This looks like a Flux \(isLoRA ? "LoRA" : "model"). Only SD 1.5 and SDXL are supported right now.")
        }
        let sd3Like = any { k in
            k.contains("joint_blocks") || k.contains("context_block") ||
            k.hasPrefix("transformer.transformer_blocks") || k.hasPrefix("lora_transformer_")
        }
        if sd3Like {
            return .rejected("This looks like an SD3 \(isLoRA ? "LoRA" : "model"). Only SD 1.5 and SDXL are supported right now.")
        }

        if isLoRA {
            return classifyLoRA(shapes: shapes)
        }
        return classifyCheckpoint(shapes: shapes)
    }

    private static func classifyCheckpoint(shapes: [String: [Int]]) -> Kind {
        let keys = Array(shapes.keys)
        func any(_ test: (String) -> Bool) -> Bool { keys.contains(where: test) }

        // SDXL: two text encoders under conditioner.embedders, label_emb in the UNet.
        if any({ $0.hasPrefix("conditioner.embedders") || $0.hasPrefix("model.diffusion_model.label_emb") }) {
            return classifySDXL(shapes: shapes)
        }

        let hasUNet = any { $0.hasPrefix("model.diffusion_model.") }
        let hasVAE = any { $0.hasPrefix("first_stage_model.") }
        let hasCLIP = any { $0.hasPrefix("cond_stage_model.") }

        if !hasUNet {
            // Diffusers per-folder files, VAE-only files, embeddings...
            if any({ $0.hasPrefix("down_blocks.") || $0.hasPrefix("mid_block.") || $0.hasPrefix("up_blocks.") }) {
                return .rejected("This looks like one part of a diffusers model folder. Please import a single-file SD 1.5 or SDXL checkpoint (.safetensors) instead.")
            }
            if any({ $0.hasPrefix("encoder.down") || $0.hasPrefix("decoder.up") }) {
                return .rejected("This looks like a VAE on its own, not a full model. Please import a full SD 1.5 or SDXL checkpoint.")
            }
            if keys.contains("emb_params") || any({ $0.hasPrefix("string_to_param") }) || keys.count <= 4 {
                return .rejected("This looks like a textual-inversion embedding, not a model. Embeddings aren't supported yet.")
            }
            return .rejected("We couldn't recognise this file as an SD 1.5 or SDXL model.")
        }

        // SD 2.x uses OpenCLIP (cond_stage_model.model.*) and 1024-wide cross-attention.
        if any({ $0.hasPrefix("cond_stage_model.model.") }) {
            return .rejected("This looks like an SD 2.x model. Only SD 1.5 and SDXL are supported right now.")
        }

        // Cross-attention width tells SD 1.5 (768) from SD 2.x (1024) and SDXL (2048).
        if let contextDim = crossAttentionWidth(shapes: shapes, prefix: "model.diffusion_model.") {
            if contextDim == 1024 {
                return .rejected("This looks like an SD 2.x model. Only SD 1.5 and SDXL are supported right now.")
            }
            if contextDim == 2048 {
                return classifySDXL(shapes: shapes)
            }
            if contextDim == 1280 {
                return .rejected("This looks like an SDXL refiner. Refiners aren't supported; please import a full SDXL model (base or a fine-tune like Pony or Illustrious).")
            }
            if contextDim != 768 {
                return .rejected("This model's layout isn't SD 1.5 (text width \(contextDim)). Only SD 1.5 and SDXL are supported right now.")
            }
        }

        if !hasVAE || !hasCLIP {
            return .rejected("This SD 1.5 file is missing its \(hasVAE ? "text encoder" : "VAE"). Please import a full checkpoint that includes everything.")
        }

        // First conv: 4 input channels = normal, 9 = inpainting.
        var inpainting = false
        if let firstConv = shapes["model.diffusion_model.input_blocks.0.0.weight"], firstConv.count == 4 {
            if firstConv[0] != 320 {
                return .rejected("This model's layout isn't SD 1.5. Only SD 1.5 and SDXL are supported right now.")
            }
            inpainting = firstConv[1] == 9
        }
        return .sd15Checkpoint(inpainting: inpainting)
    }

    private static func classifyLoRA(shapes: [String: [Int]]) -> Kind {
        let keys = Array(shapes.keys)
        func any(_ test: (String) -> Bool) -> Bool { keys.contains(where: test) }

        // SDXL LoRAs train two text encoders (te1/te2) or use SDXL block names.
        if SDXLLoRA.looksSDXL(shapes: shapes) {
            return .sdxlLoRA
        }

        // Look at a cross-attention key/value "down" matrix: its input width is the text width.
        for (key, shape) in shapes {
            let lower = key.lowercased()
            let isCrossKV = (lower.contains("attn2_to_k") || lower.contains("attn2.to_k") ||
                             lower.contains("attn2_to_v") || lower.contains("attn2.to_v"))
            let isDown = lower.contains("lora_down") || lower.contains("lora_a")
            if isCrossKV && isDown && shape.count >= 2 {
                let width = shape[1]
                if width == 768 { return .sd15LoRA }
                if width == 1024 {
                    return .rejected("This looks like an SD 2.x LoRA. Only SD 1.5 and SDXL LoRAs are supported right now.")
                }
                if width == 2048 { return .sdxlLoRA }
            }
        }
        // Text-encoder-only or conv-only LoRAs: SD 1.5 CLIP hidden size is 768.
        for (key, shape) in shapes where key.hasPrefix("lora_te_") {
            let lower = key.lowercased()
            if lower.contains("q_proj") && lower.contains("lora_down") && shape.count >= 2 {
                if shape[1] == 768 { return .sd15LoRA }
                return .rejected("This LoRA wasn't made for SD 1.5. Only SD 1.5 and SDXL LoRAs are supported right now.")
            }
        }
        if any({ $0.hasPrefix("lora_unet_") || $0.hasPrefix("unet.") }) {
            // Recognisable SD-style LoRA, but no width hint; accept and let Phase 4 verify.
            return .sd15LoRA
        }
        return .rejected("We couldn't recognise this LoRA. Only SD 1.5 and SDXL LoRAs are supported right now.")
    }

    /// Single-file SDXL: both text encoders, the VAE and a UNet with 2048-wide text.
    private static func classifySDXL(shapes: [String: [Int]]) -> Kind {
        let keys = Array(shapes.keys)
        func any(_ test: (String) -> Bool) -> Bool { keys.contains(where: test) }
        let hasCLIPL = any { $0.hasPrefix("conditioner.embedders.0.transformer.") }
        let hasBigG = any { $0.hasPrefix("conditioner.embedders.1.") }
        if !hasBigG && any({ $0.hasPrefix("conditioner.embedders.0.model.") }) {
            return .rejected("This looks like an SDXL refiner. Refiners aren't supported; please import a full SDXL model (base or a fine-tune like Pony or Illustrious).")
        }
        guard any({ $0.hasPrefix("model.diffusion_model.") }) else {
            return .rejected("This SDXL file has no UNet, so it isn't a full model.")
        }
        if !hasCLIPL || !hasBigG {
            return .rejected("This SDXL file is missing a text encoder. Please import a full checkpoint that includes both text encoders and the VAE.")
        }
        if !any({ $0.hasPrefix("first_stage_model.") }) {
            return .rejected("This SDXL file is missing its VAE. Please import a full checkpoint that includes the VAE (most “baked VAE” files do).")
        }
        if let width = crossAttentionWidth(shapes: shapes, prefix: "model.diffusion_model."), width != 2048 {
            return .rejected("This model's layout isn't standard SDXL (text width \(width)).")
        }
        var inpainting = false
        if let first = shapes["model.diffusion_model.input_blocks.0.0.weight"], first.count == 4 {
            if first[0] != 320 { return .rejected("This model's layout isn't standard SDXL.") }
            inpainting = first[1] == 9
        }
        return .sdxlCheckpoint(inpainting: inpainting)
    }

    /// Families that can't run here, recognised by their layer names.
    static func unsupportedFamily(keys: [String]) -> String? {
        func any(_ test: (String) -> Bool) -> Bool { keys.contains(where: test) }
        if any({ $0.contains("individual_token_refiner") }) { return "HunyuanVideo (video)" }
        if any({ $0.contains("patch_embedding") }) && any({ $0.contains(".cross_attn.k") || $0.contains("cross_attn_k") }) {
            return "Wan (video)"
        }
        if any({ $0.contains("scale_shift_table") }) && any({ $0.contains("patchify_proj") }) { return "LTX Video (video)" }
        if any({ $0.contains("patch_embed.text_proj") }) { return "CogVideoX (video)" }
        if any({ $0.contains("t5_y_embedder") }) { return "Mochi (video)" }
        if any({ $0.contains("img_mod") || $0.contains("txt_mod") || $0.contains("img_mlp") || $0.contains("txt_mlp") }) {
            return "Qwen-Image"
        }
        if any({ $0.contains("llm_adapter") }) || (any({ $0.contains("x_embedder") }) && any({ $0.hasPrefix("net.blocks") || $0.contains("t_embedder") }) && any({ $0.contains("adaln_modulation") })) {
            return "Anima / Cosmos"
        }
        if any({ $0.contains("double_stream_blocks") }) { return "HiDream" }
        if any({ $0.contains("distilled_guidance_layer") }) { return "Chroma (Flux-based)" }
        if any({ $0.contains("double_blocks") || $0.contains("single_blocks") || $0.contains("single_transformer_blocks") || $0.contains("lora_transformer_single") }) {
            return "Flux"
        }
        if any({ $0.contains("joint_blocks") || $0.contains("context_block") || $0.hasPrefix("transformer.transformer_blocks") || $0.hasPrefix("lora_transformer_") }) {
            return "SD3"
        }
        if any({ $0.contains("cap_embedder") || $0.contains("noise_refiner") || $0.contains("context_refiner") }) { return "Lumina / Z-Image" }
        if any({ $0.contains("register_tokens") || $0.contains("joint_transformer_blocks") }) { return "AuraFlow" }
        if any({ $0.contains("adaln_single") }) && any({ $0.contains("caption_projection") }) { return "PixArt / Sana" }
        return nil
    }

    /// Width of the text conditioning seen by the UNet's cross-attention (to_k input size).
    private static func crossAttentionWidth(shapes: [String: [Int]], prefix: String) -> Int? {
        let preferred = prefix + "input_blocks.1.1.transformer_blocks.0.attn2.to_k.weight"
        if let shape = shapes[preferred], shape.count >= 2 { return shape[1] }
        for (key, shape) in shapes where key.hasPrefix(prefix) && key.hasSuffix("attn2.to_k.weight") && shape.count >= 2 {
            return shape[1]
        }
        return nil
    }
}

extension SafetensorsInspector {
    /// Trigger words from a LoRA's metadata (header only): "modelspec.trigger_phrase",
    /// "trigger_words", or the most frequent training tags in "ss_tag_frequency".
    static func triggerWords(url: URL, limit: Int = 8) -> [String] {
        guard let header = readHeader(url: url),
              let meta = header["__metadata__"] as? [String: Any] else { return [] }
        var words: [String] = []
        func addList(_ text: String) {
            for part in text.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
                let w = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !w.isEmpty && !words.contains(w) { words.append(w) }
            }
        }
        for key in ["modelspec.trigger_phrase", "trigger_words", "ss_trigger_words", "activation_text"] {
            if let text = meta[key] as? String { addList(text) }
        }
        if words.count < limit, let freqText = meta["ss_tag_frequency"] as? String,
           let data = freqText.data(using: .utf8),
           let freq = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var counts: [String: Int] = [:]
            for (_, value) in freq {
                guard let tags = value as? [String: Any] else { continue }
                for (tag, n) in tags {
                    let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { counts[t, default: 0] += (n as? NSNumber)?.intValue ?? 0 }
                }
            }
            for (tag, _) in counts.sorted(by: { $0.value > $1.value }) where words.count < limit {
                if !words.contains(tag) { words.append(tag) }
            }
        }
        return Array(words.prefix(limit))
    }
}

extension SafetensorsInspector {
    /// Tensor name → shape, from the header only.
    static func shapes(url: URL) -> [String: [Int]] {
        guard let header = readHeader(url: url) else { return [:] }
        var result: [String: [Int]] = [:]
        for (key, value) in header where key != "__metadata__" {
            guard let entry = value as? [String: Any], let shape = entry["shape"] as? [Any] else { continue }
            result[key] = shape.compactMap { ($0 as? NSNumber)?.intValue }
        }
        return result
    }

    /// True when the file's tensor names look like a LoRA (any family).
    static func looksLikeLoRA(url: URL) -> Bool {
        guard let header = readHeader(url: url) else { return false }
        return header.keys.contains { k in
            k.contains("lora_down") || k.contains("lora_up") || k.contains("lora_A") || k.contains("lora_B")
                || k.hasPrefix("lora_unet_") || k.hasPrefix("lora_te")
        }
    }

    /// Metadata string values (e.g. ss_output_name, modelspec.title).
    static func metadata(url: URL) -> [String: String] {
        guard let header = readHeader(url: url), let meta = header["__metadata__"] as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (k, v) in meta { if let s = v as? String { result[k] = s } }
        return result
    }
}

/// Readable names for LoRAs whose file names are just numbers (common on Civitai).
enum LoRANaming {
    static func looksMeaningless(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        let digits = trimmed.filter { $0.isNumber }.count
        return Double(digits) / Double(trimmed.count) > 0.6
    }

    /// A name from the metadata when the file name is meaningless, otherwise nil.
    static func betterName(fileName: String, url: URL) -> String? {
        guard looksMeaningless(fileName) else { return nil }
        let meta = SafetensorsInspector.metadata(url: url)
        for key in ["modelspec.title", "ss_output_name", "name", "title"] {
            if let v = meta[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty, !looksMeaningless(v) {
                return String(v.prefix(40))
            }
        }
        return nil
    }
}
