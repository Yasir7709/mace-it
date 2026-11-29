import Foundation
import MLX
import MLXNN

/// Applies SD 1.5 LoRA files to the MLX UNet and text encoder by merging
/// W' = W + weight × (alpha / rank) × (up · down) into the layers.
///
/// Supported key styles:
///   Kohya:  lora_unet_<module>.lora_down.weight / .lora_up.weight / .alpha
///           lora_te_<module>…  (module names in diffusers OR original LDM style)
///   PEFT / diffusers: unet.<module>.lora_A.weight / .lora_B.weight,
///           <module>.lora.down.weight / .lora.up.weight,
///           …attn1.processor.to_q_lora.down.weight
/// Linear layers, 1×1 convs and 3×3 convs (LoCon) are merged. LyCORIS LoHa/LoKr
/// and anything that doesn't match a layer is skipped and counted.
///
/// The engine always merges into freshly loaded (clean) weights, so changing or
/// turning off LoRAs can never damage the model.
enum SD15LoRA {

    struct Report {
        var name: String
        var applied: Int
        var skipped: Int
    }

    struct Group {
        var down: MLXArray?
        var up: MLXArray?
        var alpha: MLXArray?
        var unsupported = false
    }

    // MARK: Name lookup

    private static func norm(_ s: String) -> String {
        return s.lowercased().replacingOccurrences(of: ".", with: "_")
    }

    /// Our UNet names → diffusers UNet2DConditionModel names.
    private static func diffusersName(_ ours: String) -> String {
        var d = ours
        d = d.replacingOccurrences(of: ".downsample.conv", with: ".downsamplers.0.conv")
        d = d.replacingOccurrences(of: ".upsample.conv", with: ".upsamplers.0.conv")
        if d.hasSuffix(".to_out") { d += ".0" }
        d = d.replacingOccurrences(of: ".ff.geglu", with: ".ff.net.0.proj")
        d = d.replacingOccurrences(of: ".ff.out", with: ".ff.net.2")
        return d
    }

    private static var cachedTable: [String: (SD15KeyMap.Part, String)]?

    /// normalised module key → (part, our module path)
    static func table() -> [String: (SD15KeyMap.Part, String)] {
        if let t = cachedTable { return t }
        var t: [String: (SD15KeyMap.Part, String)] = [:]

        // UNet: every weight with 2 or 4 dims.
        let unetShapes = SD15Converter.expectedShapes()[.unet] ?? [:]
        for (name, shape) in unetShapes where name.hasSuffix(".weight") && (shape.count == 2 || shape.count == 4) {
            let module = String(name.dropLast(".weight".count))
            let diff = norm(diffusersName(module))
            t["lora_unet_" + diff] = (.unet, module)
            t["unet_" + diff] = (.unet, module)
            t[diff] = (.unet, module)
        }
        // UNet modules in original LDM naming (some Kohya LoRAs use these).
        for ldm in LDMNames.unetWeightKeys() {
            if let (part, ours) = SD15KeyMap.map("model.diffusion_model." + ldm), part == .unet {
                let module = String(ldm.dropLast(".weight".count))
                t["lora_unet_" + norm(module)] = (.unet, String(ours.dropLast(".weight".count)))
            }
        }
        // Text encoder.
        let textShapes = SD15Converter.expectedShapes()[.text] ?? [:]
        for (name, shape) in textShapes where name.hasSuffix(".weight") && shape.count == 2 {
            let module = String(name.dropLast(".weight".count))
            let n = norm(module)
            t["lora_te_text_model_" + n] = (.text, module)
            t["lora_te_" + n] = (.text, module)
            t["text_encoder_text_model_" + n] = (.text, module)
            t["text_encoder_" + n] = (.text, module)
            t["text_model_" + n] = (.text, module)
        }
        cachedTable = t
        return t
    }

    // MARK: Reading a LoRA file

    /// Groups the file's tensors by target module.
    static func groups(_ arrays: [String: MLXArray]) -> [String: Group] {
        var result: [String: Group] = [:]
        for (key, value) in arrays {
            var module = ""
            var role = ""
            if let r = key.range(of: ".lora_down.weight") { module = String(key[..<r.lowerBound]); role = "down" }
            else if let r = key.range(of: ".lora_up.weight") { module = String(key[..<r.lowerBound]); role = "up" }
            else if let r = key.range(of: ".lora_A.") { module = String(key[..<r.lowerBound]); role = "down" }
            else if let r = key.range(of: ".lora_B.") { module = String(key[..<r.lowerBound]); role = "up" }
            else if let r = key.range(of: ".lora.down.weight") { module = String(key[..<r.lowerBound]); role = "down" }
            else if let r = key.range(of: ".lora.up.weight") { module = String(key[..<r.lowerBound]); role = "up" }
            else if let r = key.range(of: "_lora.down.weight") { module = processorModule(String(key[..<r.lowerBound])); role = "down" }
            else if let r = key.range(of: "_lora.up.weight") { module = processorModule(String(key[..<r.lowerBound])); role = "up" }
            else if key.hasSuffix(".alpha") { module = String(key.dropLast(".alpha".count)); role = "alpha" }
            else if key.contains(".hada_") || key.contains(".lokr_") || key.contains(".dora_scale") {
                let base = key.components(separatedBy: ".").first ?? key
                var g = result[base] ?? Group()
                g.unsupported = true
                result[base] = g
                continue
            } else {
                continue
            }
            var g = result[module] ?? Group()
            switch role {
            case "down": g.down = value
            case "up": g.up = value
            default: g.alpha = value
            }
            result[module] = g
        }
        return result
    }

    /// "…attn1.processor.to_q" → "…attn1.to_q"; "to_out" → "to_out.0"
    private static func processorModule(_ s: String) -> String {
        var m = s.replacingOccurrences(of: ".processor.", with: ".")
        if m.hasSuffix(".to_out") { m += ".0" }
        return m
    }

    // MARK: Merging

    /// Merges the given LoRAs into `module` (one part: UNet or text encoder).
    /// Returns a report per LoRA (layers applied / skipped).
    static func apply(_ loras: [(name: String, arrays: [String: MLXArray], weight: Double)],
                      to module: Module, part: SD15KeyMap.Part) throws -> [Report] {
        let lookup = table()
        var params: [String: MLXArray] = [:]
        for (k, v) in module.parameters().flattened() { params[k] = v }
        var updates: [String: MLXArray] = [:]
        var reports: [Report] = []

        for lora in loras {
            var applied = 0, skipped = 0
            for (moduleKey, group) in groups(lora.arrays) {
                if group.unsupported { skipped += 1; continue }
                guard let down = group.down, let up = group.up else { skipped += 1; continue }
                guard let target = lookup[norm(moduleKey)] else {
                    // Belongs to the other part (UNet vs text encoder) or unknown.
                    if lookupPart(moduleKey) == part { skipped += 1 }
                    continue
                }
                guard target.0 == part else { continue }
                let weightName = target.1 + ".weight"
                guard let current = updates[weightName] ?? params[weightName] else { skipped += 1; continue }
                guard let delta = makeDelta(down: down, up: up, alpha: group.alpha,
                                            scale: lora.weight, target: current.shape) else {
                    skipped += 1
                    continue
                }
                updates[weightName] = (current.asType(.float32) + delta).asType(.float16)
                applied += 1
            }
            reports.append(Report(name: lora.name, applied: applied, skipped: skipped))
        }

        if !updates.isEmpty {
            try module.update(parameters: ModuleParameters.unflattened(updates), verify: [])
            for (_, array) in updates { eval(array) }
        }
        return reports
    }

    private static func lookupPart(_ key: String) -> SD15KeyMap.Part? {
        let k = key.lowercased()
        if k.hasPrefix("lora_unet") || k.hasPrefix("unet") { return .unet }
        if k.hasPrefix("lora_te") || k.hasPrefix("text_encoder") { return .text }
        return nil
    }

    /// up · down × (alpha / rank) × weight, reshaped to the target's MLX layout.
    static func makeDelta(down: MLXArray, up: MLXArray, alpha: MLXArray?, scale: Double, target: [Int]) -> MLXArray? {
        let ds = down.shape, us = up.shape
        guard ds.count == 2 || ds.count == 4, us.count == 2 || us.count == 4 else { return nil }
        let rank = ds[0]
        guard rank > 0, us[1] == rank else { return nil }
        if us.count == 4 && (us[2] != 1 || us[3] != 1) { return nil }
        let outDim = us[0]
        let inDim = ds[1]
        let kh = ds.count == 4 ? ds[2] : 1
        let kw = ds.count == 4 ? ds[3] : 1

        var alphaValue = Float(rank)
        if let a = alpha {
            let values = a.asType(.float32).asArray(Float.self)
            if let first = values.first, first > 0 { alphaValue = first }
        }
        let factor = Float(scale) * alphaValue / Float(rank)

        let up2 = up.asType(.float32).reshaped([outDim, rank])
        let down2 = down.asType(.float32).reshaped([rank, inDim * kh * kw])
        let delta = matmul(up2, down2) * factor               // [out, in*kh*kw]

        if target.count == 2 {
            guard kh == 1, kw == 1, target[0] == outDim, target[1] == inDim else { return nil }
            return delta
        }
        if target.count == 4 {
            // MLX conv layout [out, kh, kw, in]
            guard target[0] == outDim, target[1] == kh, target[2] == kw, target[3] == inDim else { return nil }
            if kh == 1 && kw == 1 { return delta.reshaped([outDim, 1, 1, inDim]) }
            return transposed(delta.reshaped([outDim, inDim, kh, kw]), axes: [0, 2, 3, 1])
        }
        return nil
    }
}

/// Original (LDM) UNet weight names of SD 1.5, used to match Kohya LoRAs that were
/// trained with LDM-style module names.
enum LDMNames {
    static func unetWeightKeys() -> [String] {
        var keys: [String] = []
        func res(_ p: String, skip: Bool) {
            keys += [p + "in_layers.2.weight", p + "emb_layers.1.weight", p + "out_layers.3.weight"]
            if skip { keys.append(p + "skip_connection.weight") }
        }
        func st(_ p: String) {
            keys += [p + "proj_in.weight", p + "proj_out.weight"]
            let b = p + "transformer_blocks.0."
            for a in ["attn1", "attn2"] {
                keys += [b + a + ".to_q.weight", b + a + ".to_k.weight", b + a + ".to_v.weight", b + a + ".to_out.0.weight"]
            }
            keys += [b + "ff.net.0.proj.weight", b + "ff.net.2.weight"]
        }
        keys += ["time_embed.0.weight", "time_embed.2.weight", "input_blocks.0.0.weight", "out.2.weight"]
        let inputs: [(Int, Bool, Bool)] = [(1, false, true), (2, false, true), (4, true, true), (5, false, true),
                                           (7, true, true), (8, false, true), (10, false, false), (11, false, false)]
        for (n, skip, attn) in inputs {
            res("input_blocks.\(n).0.", skip: skip)
            if attn { st("input_blocks.\(n).1.") }
        }
        for n in [3, 6, 9] { keys.append("input_blocks.\(n).0.op.weight") }
        res("middle_block.0.", skip: false); st("middle_block.1."); res("middle_block.2.", skip: false)
        for n in 0..<12 {
            res("output_blocks.\(n).0.", skip: true)
            if n >= 3 { st("output_blocks.\(n).1.") }
        }
        keys += ["output_blocks.2.1.conv.weight", "output_blocks.5.2.conv.weight", "output_blocks.8.2.conv.weight"]
        return keys
    }
}
