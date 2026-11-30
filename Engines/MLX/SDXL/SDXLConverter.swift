import Foundation
import MLX
import MLXNN
import os

/// Converts a single-file SDXL checkpoint (Pony, Illustrious, NoobAI, …) once, on the
/// iPhone, into our MLX format:
///   unet-NN.safetensors           UNet, Linear layers quantized to 4 or 8 bit
///   text_encoder-NN.safetensors   CLIP ViT-L, 8-bit
///   text_encoder_2-NN.safetensors OpenCLIP bigG, 8-bit (+ text_projection)
///   vae-NN.safetensors            VAE, fp16 (run in fp32)
/// The source is read one tensor at a time and the output is written in ~400 MB
/// pieces, so memory stays low. The person's original file is never changed.
enum SDXLConverter {

    typealias Progress = (_ fraction: Double, _ message: String) -> Void

    /// Default quality for new conversions: 4-bit when the app may use less than ~6 GB.
    static func defaultBits() -> Int {
        let available = Double(os_proc_available_memory())
        return (available > 0 && available < 6.0e9) ? 4 : 8
    }

    /// The person's choice ("auto", "8", "4") from the Models screen.
    static let choiceKey = "sdxlQuantization"
    static func chosenBits() -> Int {
        switch UserDefaults.standard.string(forKey: choiceKey) ?? "auto" {
        case "8": return 8
        case "4": return 4
        default: return defaultBits()
        }
    }

    /// Rough size after conversion (for the free-space check and the import note).
    static func estimatedBytes(bits: Int) -> Int64 {
        return bits == 4 ? 3_200_000_000 : 4_400_000_000
    }

    static func filePrefix(_ part: SDXLKeyMap.Part) -> String {
        switch part {
        case .unet: return "unet-"
        case .text1: return "text_encoder-"
        case .text2: return "text_encoder_2-"
        case .vae: return "vae-"
        }
    }

    /// All files of one part in a converted folder, in order.
    static func files(_ part: SDXLKeyMap.Part, in folder: URL) -> [URL] {
        let prefix = filePrefix(part)
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Expected parameters

    static func expectedShapes(unetBits: Int, inChannels: Int) -> [SDXLKeyMap.Part: [String: [Int]]] {
        func shapes(_ module: Module) -> [String: [Int]] {
            var result: [String: [Int]] = [:]
            for (name, array) in module.parameters().flattened() { result[name] = array.shape }
            return result
        }
        var text2 = shapes(XLCLIPTextModel(second: true, bits: SDXL.textBits))
        text2[SDXLKeyMap.textProjectionName] = [SDXL.te2Hidden, SDXL.te2Hidden]
        return [
            .unet: shapes(SDXLUNet(inChannels: inChannels, bits: unetBits)),
            .text1: shapes(XLCLIPTextModel(second: false, bits: SDXL.textBits)),
            .text2: text2,
            .vae: shapes(SD15VAE())
        ]
    }

    // MARK: Plan

    enum Action {
        case plain(target: [Int], transposeConv: Bool)
        case quantize(base: String, bits: Int)
        case splitQKV(prefix: String, isBias: Bool, bits: Int)
        case projection(transpose: Bool)
    }

    struct Item {
        var source: SD15Converter.SourceTensor
        var part: SDXLKeyMap.Part
        var name: String
        var action: Action
    }

    static func makePlan(tensors: [SD15Converter.SourceTensor], unetBits: Int, inChannels: Int) throws -> [Item] {
        let expected = expectedShapes(unetBits: unetBits, inChannels: inChannels)
        var covered: [SDXLKeyMap.Part: Set<String>] = [:]
        var items: [Item] = []

        func bitsFor(_ part: SDXLKeyMap.Part) -> Int { part == .unet ? unetBits : SDXL.textBits }

        for t in tensors {
            guard let (part, name, special) = SDXLKeyMap.map(t.key) else { continue }
            guard ["F32", "F16", "BF16"].contains(t.dtype) else {
                throw ConversionError.message("The weight \(t.key) uses the \(t.dtype) number format, which isn't supported.")
            }
            let want = expected[part] ?? [:]
            switch special {
            case .splitQKV(let prefix, let isBias):
                let d = SDXL.te2Hidden
                let ok = isBias ? t.shape == [3 * d] : t.shape == [3 * d, d]
                guard ok else {
                    throw ConversionError.message("The weight \(t.key) has shape \(t.shape), which doesn't match SDXL's second text encoder.")
                }
                for p in ["q_proj", "k_proj", "v_proj"] {
                    let base = prefix + "." + p
                    if isBias {
                        covered[part, default: []].insert(base + ".bias")
                    } else {
                        covered[part, default: []].formUnion([base + ".weight", base + ".scales", base + ".biases"])
                    }
                }
                items.append(Item(source: t, part: part, name: prefix, action: .splitQKV(prefix: prefix, isBias: isBias, bits: bitsFor(part))))
                continue
            case .projection(let transpose):
                guard t.shape == [SDXL.te2Hidden, SDXL.te2Hidden] else {
                    throw ConversionError.message("The text projection has shape \(t.shape), which doesn't match SDXL.")
                }
                covered[part, default: []].insert(name)
                items.append(Item(source: t, part: part, name: name, action: .projection(transpose: transpose)))
                continue
            case .none:
                break
            }

            // Quantized Linear layer? (its weight is stored packed, plus scales/biases)
            if name.hasSuffix(".weight") {
                let base = String(name.dropLast(".weight".count))
                if let scales = want[base + ".scales"] {
                    let src = t.shape
                    let is2D = src.count == 2 || (src.count == 4 && src[2] == 1 && src[3] == 1)
                    guard is2D, src[0] == scales[0], src[1] == scales[1] * SDXL.groupSize else {
                        throw ConversionError.message("The weight \(t.key) has shape \(src), which doesn't match SDXL. This file doesn't look like a standard SDXL checkpoint.")
                    }
                    covered[part, default: []].formUnion([name, base + ".scales", base + ".biases"])
                    items.append(Item(source: t, part: part, name: base, action: .quantize(base: base, bits: bitsFor(part))))
                    continue
                }
            }
            guard let target = want[name] else { continue }   // extra key: ignore
            let src = t.shape
            var shape = src
            var transpose = false
            if src.count == 4 && target.count == 4 {
                shape = [src[0], src[2], src[3], src[1]]
                transpose = true
            } else if src.count == 4 && target.count == 2 && src[2] == 1 && src[3] == 1 {
                shape = [src[0], src[1]]
            }
            guard shape == target else {
                throw ConversionError.message("The weight \(t.key) has shape \(src) but SDXL needs \(target). This file doesn't look like a standard SDXL checkpoint.")
            }
            covered[part, default: []].insert(name)
            items.append(Item(source: t, part: part, name: name, action: .plain(target: target, transposeConv: transpose)))
        }

        for part in SDXLKeyMap.Part.allCases {
            let want = Set((expected[part] ?? [:]).keys)
            let missing = want.subtracting(covered[part] ?? []).sorted()
            if let first = missing.first {
                let more = missing.count > 1 ? " (and \(missing.count - 1) more)" : ""
                throw ConversionError.message("This checkpoint is missing a required \(part.label) weight: \(first)\(more). It may be incomplete or not a full SDXL model.")
            }
        }
        return items
    }

    // MARK: Convert

    static func convert(source: URL, to folder: URL, bits: Int, progress: Progress) throws {
        progress(0, "Reading the model header…")
        let (tensors, _) = try SD15Converter.readHeader(source)
        var inChannels = SDXL.latentChannels
        if let t = tensors.first(where: { $0.key == "model.diffusion_model.input_blocks.0.0.weight" }), t.shape.count == 4 {
            inChannels = t.shape[1]
        }
        guard inChannels == 4 || inChannels == 9 else {
            throw ConversionError.message("This model's UNet takes \(inChannels) input channels; only normal (4) and inpainting (9) SDXL models are supported.")
        }
        let items = try makePlan(tensors: tensors, unetBits: bits, inChannels: inChannels)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let input = try? FileHandle(forReadingFrom: source) else {
            throw ConversionError.message("The model file couldn't be opened for reading.")
        }
        defer { try? input.close() }

        MLXEngine.configureMemory()
        let totalBytes = Double(items.reduce(0) { $0 + $1.source.length })
        var doneBytes = 0.0
        let shardLimit = 400 * 1024 * 1024

        for part in SDXLKeyMap.Part.allCases {
            let partItems = items.filter { $0.part == part }.sorted { $0.source.start < $1.source.start }
            var shard: [String: MLXArray] = [:]
            var shardBytes = 0
            var shardIndex = 0
            func flush() throws {
                guard !shard.isEmpty else { return }
                let url = folder.appendingPathComponent(filePrefix(part) + String(format: "%02d", shardIndex) + ".safetensors")
                try save(arrays: shard, url: url)
                shard = [:]
                shardBytes = 0
                shardIndex += 1
                Memory.clearCache()
            }
            for item in partItems {
                try autoreleasepool {
                    let produced = try convertItem(item, input: input)
                    for (k, v) in produced {
                        shard[k] = v
                        shardBytes += v.nbytes
                    }
                }
                doneBytes += Double(item.source.length)
                progress(min(0.99, doneBytes / max(1, totalBytes)), "Converting \(part.label) (\(bits == 4 && part == .unet ? "4-bit" : (part == .vae ? "fp16" : "8-bit")))…")
                if shardBytes >= shardLimit { try flush() }
            }
            try flush()
        }

        let info: [String: Any] = ["format": SDXL.format, "version": 1,
                                   "source": source.lastPathComponent,
                                   "unet_bits": bits, "text_bits": SDXL.textBits,
                                   "unet_in_channels": inChannels]
        let data = try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted])
        try data.write(to: folder.appendingPathComponent(SD15.infoFile), options: .atomic)
        progress(1, "Done")
    }

    /// Reads one source tensor and returns the output arrays (already computed).
    private static func convertItem(_ item: Item, input: FileHandle) throws -> [String: MLXArray] {
        try input.seek(toOffset: item.source.start)
        guard let raw = try input.read(upToCount: item.source.length), raw.count == item.source.length else {
            throw ConversionError.message("The model file ended early while reading \(item.source.key). It may be damaged or still downloading.")
        }
        var bits16 = SD15Converter.toFloat16Bits(raw, dtype: item.source.dtype)
        func array(_ shape: [Int]) -> MLXArray {
            let values: [Float16] = bits16.withUnsafeBufferPointer { buf in
                buf.withMemoryRebound(to: Float16.self) { Array($0) }
            }
            return MLXArray(values, shape)
        }
        var out: [String: MLXArray] = [:]
        switch item.action {
        case .plain(let target, let transposeConv):
            if transposeConv { bits16 = SD15Converter.transposeOIHWtoOHWI(bits16, shape: item.source.shape) }
            let a = array(target)
            eval(a)
            out[item.name] = a
        case .quantize(let base, let bits):
            let s = item.source.shape
            let w = array([s[0], s[1]])
            out.merge(quantize(w, base: base, bits: bits)) { $1 }
        case .splitQKV(let prefix, let isBias, let bits):
            let d = SDXL.te2Hidden
            let full = isBias ? array([3 * d]) : array([3 * d, d])
            let parts = split(full, parts: 3, axis: 0)
            for (p, name) in zip(parts, ["q_proj", "k_proj", "v_proj"]) {
                let base = prefix + "." + name
                if isBias {
                    let b = p.asType(.float16)
                    eval(b)
                    out[base + ".bias"] = b
                } else {
                    out.merge(quantize(p, base: base, bits: bits)) { $1 }
                }
            }
        case .projection(let transpose):
            var p = array([SDXL.te2Hidden, SDXL.te2Hidden])
            if transpose { p = transposed(p) }
            p = p.asType(.float16)
            eval(p)
            out[item.name] = p
        }
        return out
    }

    private static func quantize(_ w: MLXArray, base: String, bits: Int) -> [String: MLXArray] {
        let q = MLX.quantized(w, groupSize: SDXL.groupSize, bits: bits)
        var out: [String: MLXArray] = [base + ".weight": q.wq, base + ".scales": q.scales]
        if let b = q.biases { out[base + ".biases"] = b }
        for (_, v) in out { eval(v) }
        return out
    }
}
