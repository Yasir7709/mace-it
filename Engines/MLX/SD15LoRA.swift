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

    // MARK: Name lookup

    static func norm(_ s: String) -> String {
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

    /// Which file keys belong to which target module (by name only).
    struct KeyGroup {
        var down: String?
        var up: String?
        var alpha: String?
        var unsupported = false
    }

    static func keyGroups(_ keys: [String]) -> [String: KeyGroup] {
        var result: [String: KeyGroup] = [:]
        for key in keys {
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
            else if key.contains(".hada_") || key.contains(".lokr_") {
                let base = key.components(separatedBy: ".").first ?? key
                var g = result[base] ?? KeyGroup()
                g.unsupported = true
                result[base] = g
                continue
            } else {
                continue
            }
            var g = result[module] ?? KeyGroup()
            switch role {
            case "down": g.down = key
            case "up": g.up = key
            default: g.alpha = key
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

    /// Part (UNet / text encoder) a LoRA module name belongs to, from its prefix.
    static func lookupPart(_ key: String) -> SD15KeyMap.Part? {
        let k = key.lowercased()
        if k.hasPrefix("lora_unet") || k.hasPrefix("unet") { return .unet }
        if k.hasPrefix("lora_te") || k.hasPrefix("text_encoder") || k.hasPrefix("text_model") { return .text }
        return nil
    }

    // MARK: Header-only analysis (import time, no weights loaded)

    struct Analysis {
        var total: Int      // LoRA layers in the file
        var matched: Int    // layers that apply to an SD 1.5 model
    }

    /// Counts how many of the LoRA's layers match SD 1.5 layers with compatible shapes.
    static func analyze(shapes: [String: [Int]]) -> Analysis {
        let lookup = table()
        let expected = SD15Converter.expectedShapes()
        var total = 0, matched = 0
        for (module, g) in keyGroups(Array(shapes.keys)) {
            total += 1
            if g.unsupported { continue }
            guard let dk = g.down, let uk = g.up, let ds = shapes[dk], let us = shapes[uk],
                  let target = lookup[norm(module)],
                  let tshape = expected[target.0]?[target.1 + ".weight"] else { continue }
            if deltaShape(down: ds, up: us, target: tshape) { matched += 1 }
        }
        return Analysis(total: total, matched: matched)
    }

    /// True when up·down can be reshaped onto a weight of shape `target` (MLX layout).
    static func deltaShape(down ds: [Int], up us: [Int], target: [Int]) -> Bool {
        guard ds.count == 2 || ds.count == 4, us.count == 2 || us.count == 4 else { return false }
        let rank = ds[0]
        guard rank > 0, us[1] == rank else { return false }
        if us.count == 4 && (us[2] != 1 || us[3] != 1) { return false }
        let outDim = us[0], inDim = ds[1]
        let kh = ds.count == 4 ? ds[2] : 1, kw = ds.count == 4 ? ds[3] : 1
        if target.count == 2 { return kh == 1 && kw == 1 && target[0] == outDim && target[1] == inDim }
        if target.count == 4 { return target[0] == outDim && target[1] == kh && target[2] == kw && target[3] == inDim }
        return false
    }

    // MARK: Merging (generation time)

    struct Report {
        var name: String
        var applied: Int
        var total: Int
    }

    /// Adds the LoRAs to a COMPLETE weight dictionary of one part (UNet or text encoder).
    /// The caller then loads that dictionary into the model with a full, verified update,
    /// so the merged weights are exactly what the model uses.
    static func merge(_ loras: [(name: String, arrays: [String: MLXArray], weight: Double)],
                      into weights: inout [String: MLXArray], part: SD15KeyMap.Part) -> [Report] {
        let lookup = table()
        var reports: [Report] = []
        for lora in loras {
            var applied = 0, total = 0
            for (moduleKey, g) in keyGroups(Array(lora.arrays.keys)) {
                let target = lookup[norm(moduleKey)]
                let belongs = target.map { $0.0 == part } ?? (lookupPart(moduleKey) == part)
                guard belongs else { continue }
                total += 1
                guard !g.unsupported, let t = target, let dk = g.down, let uk = g.up,
                      let down = lora.arrays[dk], let up = lora.arrays[uk] else { continue }
                let weightName = t.1 + ".weight"
                guard let current = weights[weightName] else { continue }
                let alpha = g.alpha.flatMap { lora.arrays[$0] }
                guard let delta = makeDelta(down: down, up: up, alpha: alpha, scale: lora.weight,
                                            target: current.shape) else { continue }
                weights[weightName] = (current.asType(.float32) + delta).asType(.float16)
                applied += 1
            }
            reports.append(Report(name: lora.name, applied: applied, total: total))
        }
        return reports
    }

    /// weight × (alpha / rank) × (up · down), reshaped to the target's MLX layout.
    static func makeDelta(down: MLXArray, up: MLXArray, alpha: MLXArray?, scale: Double, target: [Int]) -> MLXArray? {
        let ds = down.shape, us = up.shape
        guard deltaShape(down: ds, up: us, target: target) else { return nil }
        let rank = ds[0]
        let outDim = us[0], inDim = ds[1]
        let kh = ds.count == 4 ? ds[2] : 1, kw = ds.count == 4 ? ds[3] : 1

        var alphaValue = Float(rank)
        if let a = alpha {
            let values = a.asType(.float32).asArray(Float.self)
            if let first = values.first, first > 0 { alphaValue = first }
        }
        let factor = Float(scale) * alphaValue / Float(rank)

        let up2 = up.asType(.float32).reshaped([outDim, rank])
        let down2 = down.asType(.float32).reshaped([rank, inDim * kh * kw])
        let delta = matmul(up2, down2) * factor               // [out, in*kh*kw]
        if target.count == 2 { return delta }
        if kh == 1 && kw == 1 { return delta.reshaped([outDim, 1, 1, inDim]) }
        // PyTorch conv order [out, in, kh, kw] → MLX [out, kh, kw, in]
        return transposed(delta.reshaped([outDim, inDim, kh, kw]), axes: [0, 2, 3, 1])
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
