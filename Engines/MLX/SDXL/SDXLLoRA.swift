import Foundation
import MLX
import MLXNN

/// SDXL LoRAs (Kohya: lora_unet_*, lora_te1_*, lora_te2_*; also diffusers / PEFT names).
/// They are applied "on the fly": each matching layer gets an extra low-rank path
/// y += weight × (alpha / rank) × up(down(x)), so the quantized weights stay untouched
/// and switching LoRAs is instant. Linear layers only (conv LoRA parts are skipped).
enum SDXLLoRA {

    enum Part { case unet, text1, text2 }

    struct Target {
        var part: Part
        var path: String      // our module path, e.g. "down_blocks.1.attentions.0.proj_in"
        var inDims: Int
        var outDims: Int
    }

    private static var cachedTable: [String: Target]?
    private static let tableLock = NSLock()

    /// normalised LoRA module name → target layer.
    static func table() -> [String: Target] {
        tableLock.lock(); defer { tableLock.unlock() }
        if let t = cachedTable { return t }
        var t: [String: Target] = [:]
        func dims(_ l: LoRAQuantizedLinear) -> (Int, Int) {
            (l.scales.dim(1) * l.groupSize, l.scales.dim(0))
        }
        // Shapes only: building the modules allocates nothing (arrays are lazy).
        for (path, layer) in SDXLUNet(inChannels: 4, bits: 4).loraLayers() {
            let (i, o) = dims(layer)
            let target = Target(part: .unet, path: path, inDims: i, outDims: o)
            let diffusers = SD15LoRA.norm(diffusersName(path))
            t["lora_unet_" + diffusers] = target
            t["unet_" + diffusers] = target
            t[diffusers] = target
            if let ldm = ldmName(path) { t["lora_unet_" + SD15LoRA.norm(ldm)] = target }
        }
        for (second, prefixes) in [(false, ["lora_te1_", "text_encoder_"]), (true, ["lora_te2_", "text_encoder_2_"])] {
            for (path, layer) in XLCLIPTextModel(second: second, bits: 8).loraLayers() {
                let (i, o) = dims(layer)
                let target = Target(part: second ? .text2 : .text1, path: path, inDims: i, outDims: o)
                let n = SD15LoRA.norm(path)
                for p in prefixes {
                    t[p + "text_model_" + n] = target
                    t[p + n] = target
                }
            }
        }
        cachedTable = t
        return t
    }

    /// Our UNet path → diffusers name.
    static func diffusersName(_ ours: String) -> String {
        var d = ours
        if d.hasSuffix(".to_out") { d += ".0" }
        d = d.replacingOccurrences(of: ".ff.geglu", with: ".ff.net.0.proj")
        d = d.replacingOccurrences(of: ".ff.out", with: ".ff.net.2")
        return d
    }

    /// Our UNet path → original (LDM) name, which most Kohya SDXL LoRAs use.
    static func ldmName(_ ours: String) -> String? {
        let p = ours.split(separator: ".").map(String.init)
        guard p.count >= 2 else { return nil }
        func transformerRest(_ rest: [String]) -> String {
            var r = rest.joined(separator: ".")
            if r.hasSuffix(".to_out") { r += ".0" }
            r = r.replacingOccurrences(of: "ff.geglu", with: "ff.net.0.proj")
            r = r.replacingOccurrences(of: "ff.out", with: "ff.net.2")
            return r
        }
        switch p[0] {
        case "time_embedding": return p[1] == "linear_1" ? "time_embed.0" : "time_embed.2"
        case "add_embedding": return p[1] == "linear_1" ? "label_emb.0.0" : "label_emb.0.2"
        case "down_blocks", "up_blocks":
            guard p.count >= 5, let b = Int(p[1]), let l = Int(p[3]) else { return nil }
            let index = p[0] == "down_blocks" ? 3 * b + l + 1 : 3 * b + l
            let blocks = p[0] == "down_blocks" ? "input_blocks" : "output_blocks"
            if p[2] == "resnets" && p[4] == "time_emb_proj" { return "\(blocks).\(index).0.emb_layers.1" }
            if p[2] == "attentions" { return "\(blocks).\(index).1." + transformerRest(Array(p[4...])) }
            return nil
        case "mid_block":
            guard p.count >= 4, let l = Int(p[2]) else { return nil }
            if p[1] == "resnets" && p[3] == "time_emb_proj" { return "middle_block.\(l == 0 ? 0 : 2).emb_layers.1" }
            if p[1] == "attentions" { return "middle_block.1." + transformerRest(Array(p[3...])) }
            return nil
        default:
            return nil
        }
    }

    // MARK: Import-time analysis (header only)

    /// How many of the LoRA's layers match SDXL layers with the right shapes.
    static func analyze(shapes: [String: [Int]]) -> SD15LoRA.Analysis {
        let lookup = table()
        var total = 0, matched = 0
        for (module, g) in SD15LoRA.keyGroups(Array(shapes.keys)) {
            total += 1
            guard !g.unsupported, let dk = g.down, let uk = g.up,
                  let ds = shapes[dk], let us = shapes[uk],
                  let target = lookup[SD15LoRA.norm(module)] else { continue }
            if fits(down: ds, up: us, target: target) { matched += 1 }
        }
        return SD15LoRA.Analysis(total: total, matched: matched)
    }

    static func fits(down ds: [Int], up us: [Int], target: Target) -> Bool {
        guard ds.count >= 2, us.count >= 2 else { return false }
        if ds.count == 4 && (ds[2] != 1 || ds[3] != 1) { return false }
        if us.count == 4 && (us[2] != 1 || us[3] != 1) { return false }
        return ds[0] == us[1] && ds[1] == target.inDims && us[0] == target.outDims
    }

    /// True when a LoRA file's names look like SDXL (two text encoders or SDXL blocks).
    static func looksSDXL(shapes: [String: [Int]]) -> Bool {
        let keys = shapes.keys
        if keys.contains(where: { $0.hasPrefix("lora_te1_") || $0.hasPrefix("lora_te2_") || $0.contains("text_encoder_2") }) {
            return true
        }
        if keys.contains(where: { $0.contains("input_blocks_7_1_transformer_blocks_1") || $0.contains("input_blocks_4_1_transformer_blocks_1")
            || $0.contains("label_emb") || $0.contains("add_embedding") }) {
            return true
        }
        for (key, shape) in shapes {
            let k = key.lowercased()
            if (k.contains("attn2_to_k") || k.contains("attn2.to_k")) && (k.contains("lora_down") || k.contains("lora_a")),
               shape.count >= 2, shape[1] == SDXL.contextDim {
                return true
            }
        }
        return false
    }

    // MARK: Applying

    /// Attaches LoRAs to the layers of one part. Returns (applied, total) per LoRA name.
    @discardableResult
    static func attach(_ loras: [(name: String, arrays: [String: MLXArray], weight: Double)],
                       part: Part, layers: [String: LoRAQuantizedLinear]) -> [SD15LoRA.Report] {
        for (_, l) in layers { l.lora.paths = [] }
        let lookup = table()
        var reports: [SD15LoRA.Report] = []
        for lora in loras {
            var applied = 0, total = 0
            for (moduleKey, g) in SD15LoRA.keyGroups(Array(lora.arrays.keys)) {
                let k = moduleKey.lowercased()
                let target = lookup[SD15LoRA.norm(moduleKey)]
                let belongs: Bool
                if let t = target {
                    belongs = t.part == part
                } else {
                    switch part {
                    case .unet: belongs = k.hasPrefix("lora_unet") || k.hasPrefix("unet")
                    case .text1: belongs = k.hasPrefix("lora_te1") || (k.hasPrefix("text_encoder") && !k.hasPrefix("text_encoder_2"))
                    case .text2: belongs = k.hasPrefix("lora_te2") || k.hasPrefix("text_encoder_2")
                    }
                }
                guard belongs else { continue }
                total += 1
                guard !g.unsupported, let t = target, let layer = layers[t.path],
                      let dk = g.down, let uk = g.up,
                      let down = lora.arrays[dk], let up = lora.arrays[uk],
                      fits(down: down.shape, up: up.shape, target: t) else { continue }
                let rank = down.dim(0)
                var alpha = Float(rank)
                if let ak = g.alpha, let a = lora.arrays[ak]?.asType(.float32).asArray(Float.self).first, a > 0 {
                    alpha = a
                }
                let factor = Float(lora.weight) * alpha / Float(rank)
                let a = transposed(down.reshaped([rank, t.inDims])).asType(.float16)
                let b = (transposed(up.reshaped([t.outDims, rank])).asType(.float32) * factor).asType(.float16)
                eval(a, b)
                layer.lora.paths.append(LoRAHolder.Path(a: a, b: b))
                applied += 1
            }
            reports.append(SD15LoRA.Report(name: lora.name, applied: applied, total: total))
        }
        return reports
    }
}
