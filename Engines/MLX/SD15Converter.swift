import Foundation
import MLX
import MLXNN

/// Converts a single-file SD 1.5 checkpoint (.safetensors, fp32/fp16/bf16) once, at
/// import, into three fp16 safetensors files in MLX layout:
///   unet.safetensors, text_encoder.safetensors, vae.safetensors
/// - Reads the source tensor by tensor (never the whole file), so a 4 GB fp32 file
///   only needs a few hundred MB of memory.
/// - Conv weights [out, in, kH, kW] → [out, kH, kW, in]; 1×1 convs used as Linear
///   (UNet proj_in/proj_out, VAE attention) → [out, in].
/// - Checks every weight the model needs is present with the right shape before writing.
/// The person's original file is only read, never changed or deleted.
enum SD15Converter {

    typealias Progress = (_ fraction: Double, _ message: String) -> Void

    struct SourceTensor {
        var key: String
        var dtype: String
        var shape: [Int]
        var start: UInt64      // absolute offset in the file
        var length: Int
    }

    struct PlannedTensor {
        var source: SourceTensor
        var name: String
        var shape: [Int]       // target shape
        var transposeConv: Bool
    }

    // MARK: Expected parameters

    /// Every parameter name → shape the MLX model needs, per file.
    static func expectedShapes(unetInChannels: Int = SD15.latentChannels) -> [SD15KeyMap.Part: [String: [Int]]] {
        func shapes(_ module: Module) -> [String: [Int]] {
            var result: [String: [Int]] = [:]
            for (name, array) in module.parameters().flattened() {
                result[name] = array.shape
            }
            return result
        }
        return [
            .unet: shapes(SD15UNet(inChannels: unetInChannels)),
            .text: shapes(CLIPTextModel()),
            .vae: shapes(SD15VAE())
        ]
    }

    // MARK: Convert

    static func convert(source: URL, to folder: URL, progress: Progress) throws {
        progress(0, "Reading the model header…")
        let (tensors, dataStart) = try readHeader(source)
        // 4 input channels = normal model, 9 = inpainting model.
        let inChannels = unetInputChannels(tensors)
        guard inChannels == 4 || inChannels == 9 else {
            throw ConversionError.message("This model's UNet takes \(inChannels) input channels; only normal (4) and inpainting (9) SD 1.5 models are supported.")
        }
        let plan = try makePlan(tensors: tensors, expected: expectedShapes(unetInChannels: inChannels))

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let totalBytes = Double(plan.values.flatMap { $0.values }.reduce(0) { $0 + $1.source.length })
        var doneBytes = 0.0

        guard let input = try? FileHandle(forReadingFrom: source) else {
            throw ConversionError.message("The model file couldn't be opened for reading.")
        }
        defer { try? input.close() }

        for part in SD15KeyMap.Part.allCases {
            let items = (plan[part] ?? [:]).values.sorted { $0.source.start < $1.source.start }
            let url = folder.appendingPathComponent(part.fileName)
            try writeSafetensors(items: items, to: url, input: input, dataStart: dataStart) { bytes in
                doneBytes += Double(bytes)
                progress(min(0.99, doneBytes / max(1, totalBytes)), "Converting \(partName(part))…")
            }
        }

        let info: [String: Any] = ["format": "lumina-mlx-sd15", "version": 1,
                                   "source": source.lastPathComponent, "dtype": "float16",
                                   "unet_in_channels": inChannels]
        let data = try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted])
        try data.write(to: folder.appendingPathComponent(SD15.infoFile), options: .atomic)
        progress(1, "Done")
    }

    /// Maps source tensors to the MLX names and checks every needed weight is present
    /// with the right shape. Throws a readable message naming the first problem.
    static func makePlan(tensors: [SourceTensor], expected: [SD15KeyMap.Part: [String: [Int]]]) throws
        -> [SD15KeyMap.Part: [String: PlannedTensor]] {
        var plan: [SD15KeyMap.Part: [String: PlannedTensor]] = [.unet: [:], .text: [:], .vae: [:]]
        for tensor in tensors {
            guard let (part, name) = SD15KeyMap.map(tensor.key) else { continue }
            guard let want = expected[part]?[name] else { continue }   // extra key: ignore
            var transpose = false
            let src = tensor.shape
            var target = src
            if src.count == 4 && want.count == 4 {
                target = [src[0], src[2], src[3], src[1]]
                transpose = true
            } else if src.count == 4 && want.count == 2 && src[2] == 1 && src[3] == 1 {
                target = [src[0], src[1]]
            }
            if target != want {
                if name == "conv_in.weight" && part == .unet && src.count == 4 && src[1] == 9 {
                    throw ConversionError.message("This is an SD 1.5 inpainting model (9 input channels). Inpainting models aren't supported by the MLX engine yet.")
                }
                throw ConversionError.message("The weight \(tensor.key) has shape \(src) but SD 1.5 needs \(want). This file doesn't look like a standard SD 1.5 checkpoint.")
            }
            guard ["F32", "F16", "BF16"].contains(tensor.dtype) else {
                throw ConversionError.message("The weight \(tensor.key) uses the \(tensor.dtype) number format, which isn't supported.")
            }
            plan[part]?[name] = PlannedTensor(source: tensor, name: name, shape: target, transposeConv: transpose)
        }

        // Every required weight must be there.
        for part in SD15KeyMap.Part.allCases {
            let want = expected[part] ?? [:]
            let have = plan[part] ?? [:]
            let missing = want.keys.filter { have[$0] == nil }.sorted()
            if let first = missing.first {
                let more = missing.count > 1 ? " (and \(missing.count - 1) more)" : ""
                throw ConversionError.message("This checkpoint is missing a required \(partName(part)) weight: \(first)\(more). It may be incomplete or not a full SD 1.5 model.")
            }
        }
        return plan
    }

    static func unetInputChannels(_ tensors: [SourceTensor]) -> Int {
        if let t = tensors.first(where: { $0.key == "model.diffusion_model.input_blocks.0.0.weight" }), t.shape.count == 4 {
            return t.shape[1]
        }
        return SD15.latentChannels
    }

    /// Reads "unet_in_channels" from a converted model folder (4 when missing).
    static func storedInChannels(folder: URL) -> Int {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(SD15.infoFile)),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let n = (dict["unet_in_channels"] as? NSNumber)?.intValue else { return SD15.latentChannels }
        return n
    }

    static func partName(_ part: SD15KeyMap.Part) -> String {
        switch part {
        case .unet: return "UNet"
        case .text: return "text encoder"
        case .vae: return "VAE"
        }
    }

    // MARK: Reading

    static func readHeader(_ url: URL) throws -> ([SourceTensor], UInt64) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw ConversionError.message("The model file couldn't be opened.")
        }
        defer { try? handle.close() }
        guard let lengthData = try handle.read(upToCount: 8), lengthData.count == 8 else {
            throw ConversionError.message("The model file is too short to be a .safetensors file.")
        }
        var length: UInt64 = 0
        for (i, byte) in lengthData.enumerated() { length |= UInt64(byte) << (8 * UInt64(i)) }
        guard length > 1, length < SafetensorsInspector.maxHeaderBytes,
              let json = try handle.read(upToCount: Int(length)), json.count == Int(length),
              let dict = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw ConversionError.message("The model file's header couldn't be read.")
        }
        let dataStart = 8 + length
        var tensors: [SourceTensor] = []
        for (key, value) in dict where key != "__metadata__" {
            guard let entry = value as? [String: Any],
                  let dtype = entry["dtype"] as? String,
                  let shapeAny = entry["shape"] as? [Any],
                  let offsets = entry["data_offsets"] as? [Any], offsets.count == 2,
                  let a = (offsets[0] as? NSNumber)?.uint64Value,
                  let b = (offsets[1] as? NSNumber)?.uint64Value, b >= a else { continue }
            let shape = shapeAny.compactMap { ($0 as? NSNumber)?.intValue }
            tensors.append(SourceTensor(key: key, dtype: dtype, shape: shape,
                                        start: dataStart + a, length: Int(b - a)))
        }
        return (tensors, dataStart)
    }

    // MARK: Writing

    /// Writes a standard safetensors file (fp16), one tensor at a time.
    private static func writeSafetensors(items: [PlannedTensor], to url: URL, input: FileHandle,
                                         dataStart: UInt64, advanced: (Int) -> Void) throws {
        // Header first: we know every output size in advance (2 bytes per value).
        var entries: [String] = []
        var offset = 0
        for item in items {
            let count = item.shape.reduce(1, *)
            let size = count * 2
            let shape = item.shape.map(String.init).joined(separator: ",")
            entries.append("\"\(item.name)\":{\"dtype\":\"F16\",\"shape\":[\(shape)],\"data_offsets\":[\(offset),\(offset + size)]}")
            offset += size
        }
        entries.append("\"__metadata__\":{\"format\":\"pt\"}")
        var header = "{" + entries.joined(separator: ",") + "}"
        while header.utf8.count % 8 != 0 { header += " " }
        let headerData = Data(header.utf8)

        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: url) else {
            throw ConversionError.message("Couldn't create the converted model file. Is there enough free space?")
        }
        defer { try? output.close() }

        var lengthBytes = Data(count: 8)
        var len = UInt64(headerData.count)
        for i in 0..<8 { lengthBytes[i] = UInt8(len & 0xff); len >>= 8 }
        try output.write(contentsOf: lengthBytes)
        try output.write(contentsOf: headerData)

        for item in items {
            try autoreleasepool {
                try input.seek(toOffset: item.source.start)
                guard let raw = try input.read(upToCount: item.source.length), raw.count == item.source.length else {
                    throw ConversionError.message("The model file ended early while reading \(item.source.key). It may be damaged or still downloading.")
                }
                var half = toFloat16Bits(raw, dtype: item.source.dtype)
                if item.transposeConv {
                    half = transposeOIHWtoOHWI(half, shape: item.source.shape)
                }
                let bytes = half.withUnsafeBufferPointer { Data(buffer: $0) }
                try output.write(contentsOf: bytes)
                advanced(item.source.length)
            }
        }
    }

    /// F32 / BF16 / F16 little-endian bytes → Float16 bit patterns.
    static func toFloat16Bits(_ data: Data, dtype: String) -> [UInt16] {
        switch dtype {
        case "F16":
            let count = data.count / 2
            var out = [UInt16](repeating: 0, count: count)
            out.withUnsafeMutableBytes { dst in
                _ = data.copyBytes(to: dst)
            }
            return out
        case "BF16":
            let count = data.count / 2
            var out = [UInt16](repeating: 0, count: count)
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                let p = src.bindMemory(to: UInt16.self)
                for i in 0..<count {
                    let f = Float(bitPattern: UInt32(UInt16(littleEndian: p[i])) << 16)
                    out[i] = Float16(f).bitPattern
                }
            }
            return out
        default: // F32
            let count = data.count / 4
            var out = [UInt16](repeating: 0, count: count)
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                let p = src.bindMemory(to: UInt32.self)
                for i in 0..<count {
                    let f = Float(bitPattern: UInt32(littleEndian: p[i]))
                    out[i] = Float16(f).bitPattern
                }
            }
            return out
        }
    }

    /// PyTorch conv layout [O, I, kH, kW] → MLX layout [O, kH, kW, I].
    static func transposeOIHWtoOHWI(_ src: [UInt16], shape: [Int]) -> [UInt16] {
        guard shape.count == 4 else { return src }
        let o = shape[0], i = shape[1], kh = shape[2], kw = shape[3]
        if kh == 1 && kw == 1 { return src } // same memory order
        var dst = [UInt16](repeating: 0, count: src.count)
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for oo in 0..<o {
                    let sBaseO = oo * i * kh * kw
                    let dBaseO = oo * kh * kw * i
                    for ii in 0..<i {
                        for y in 0..<kh {
                            for x in 0..<kw {
                                d[dBaseO + (y * kw + x) * i + ii] = s[sBaseO + (ii * kh + y) * kw + x]
                            }
                        }
                    }
                }
            }
        }
        return dst
    }
}

enum ConversionError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}
