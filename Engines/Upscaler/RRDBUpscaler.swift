import Foundation
import CoreGraphics
import MLX
import os

/// What an ESRGAN / Real-ESRGAN (RRDBNet) file is: read from tensor names and shapes.
struct UpscalerInfo: Codable, Hashable {
    /// Output size ÷ input size (2 or 4; 1 is allowed but rare).
    var scale: Int
    /// RRDB blocks: 23 = normal, 6 = anime 6B.
    var blocks: Int
    var features: Int
    var growth: Int
    var inChannels: Int
    /// Number of 2× nearest-neighbour upsampling convolutions (usually 2).
    var ups: Int

    /// 3 → none, 12 → 2× pixel-unshuffle, 48 → 4×.
    var unshuffle: Int {
        switch inChannels {
        case 12: return 2
        case 48: return 4
        default: return 1
        }
    }

    var variantLabel: String {
        switch blocks {
        case 23: return "Standard"
        case 6: return "Anime 6B"
        default: return "\(blocks) blocks"
        }
    }
}

enum UpscalerDetect {
    enum Result {
        case upscaler(UpscalerInfo)
        case unsupportedUpscaler(String)
        case notUpscaler
    }

    /// Quick check on raw names (before mapping): does this look like any upscaler?
    static func looksLikeUpscaler(_ keys: [String]) -> Bool {
        for k in keys {
            let s = stripWrapper(k)
            if s.hasPrefix("conv_first.") || s.hasPrefix("RRDB_trunk.") || s.hasPrefix("model.1.sub.") { return true }
            if s.hasPrefix("body.0.rdb1.") { return true }
        }
        // SRVGGNetCompact (realesr-general / animevideo): body.N.weight, no RDB blocks.
        let set = Set(keys.map { stripWrapper($0) })
        return set.contains("body.0.weight") && set.contains("body.1.weight") && !set.contains(where: { $0.contains("rdb") })
    }

    static func stripWrapper(_ key: String) -> String {
        var k = key
        for prefix in ["params_ema.", "params.", "module.", "net_g."] where k.hasPrefix(prefix) {
            k = String(k.dropFirst(prefix.count))
        }
        return k
    }

    /// Maps every original name to the canonical BasicSR name (conv_first, body.N.rdbK.convJ,
    /// conv_body, conv_up1/2, conv_hr, conv_last). Unknown names are dropped.
    static func canonicalNames(_ keys: [String]) -> [String: String] {
        var map: [String: String] = [:]
        let stripped: [(String, String)] = keys.map { ($0, stripWrapper($0)) }
        let isOld = stripped.contains { $0.1.hasPrefix("model.1.sub.") }
        if !isOld {
            for (orig, s) in stripped {
                var k = s
                k = k.replacingOccurrences(of: "RRDB_trunk.", with: "body.")
                k = k.replacingOccurrences(of: ".RDB1.", with: ".rdb1.")
                k = k.replacingOccurrences(of: ".RDB2.", with: ".rdb2.")
                k = k.replacingOccurrences(of: ".RDB3.", with: ".rdb3.")
                if k.hasPrefix("trunk_conv.") { k = "conv_body." + k.dropFirst("trunk_conv.".count) }
                if k.hasPrefix("upconv1.") { k = "conv_up1." + k.dropFirst("upconv1.".count) }
                if k.hasPrefix("upconv2.") { k = "conv_up2." + k.dropFirst("upconv2.".count) }
                if k.hasPrefix("HRconv.") { k = "conv_hr." + k.dropFirst("HRconv.".count) }
                if k.hasSuffix(".weight") || k.hasSuffix(".bias") { map[orig] = k }
            }
            return map
        }
        // Old ESRGAN layout: model.0 = first conv, model.1.sub.N.RDBk.convj.0 = blocks,
        // model.1.sub.<last> = body conv, then upsampling convs, HR conv and last conv.
        var topIndices: Set<Int> = []
        for (_, s) in stripped {
            let parts = s.split(separator: ".")
            if parts.count == 3, parts[0] == "model", let i = Int(parts[1]), i >= 2 { topIndices.insert(i) }
        }
        let sorted = topIndices.sorted()
        var topNames: [Int: String] = [:]
        if sorted.count >= 2 {
            topNames[sorted[sorted.count - 1]] = "conv_last"
            topNames[sorted[sorted.count - 2]] = "conv_hr"
            for (n, i) in sorted.dropLast(2).enumerated() { topNames[i] = "conv_up\(n + 1)" }
        }
        for (orig, s) in stripped {
            let parts = s.split(separator: ".").map(String.init)
            guard let last = parts.last, last == "weight" || last == "bias" else { continue }
            if parts.count == 3, parts[0] == "model", let i = Int(parts[1]) {
                if i == 0 { map[orig] = "conv_first." + last }
                else if let name = topNames[i] { map[orig] = name + "." + last }
            } else if parts.count == 5, parts[0] == "model", parts[1] == "1", parts[2] == "sub" {
                map[orig] = "conv_body." + last           // model.1.sub.23.weight
            } else if parts.count == 8, parts[1] == "1", parts[2] == "sub", let n = Int(parts[3]) {
                // model.1.sub.N.RDB1.conv1.0.weight
                map[orig] = "body.\(n).\(parts[4].lowercased()).\(parts[5]).\(last)"
            }
        }
        return map
    }

    /// Classifies canonical shapes (PyTorch layout: [out, in, kh, kw]).
    static func classify(canonical shapes: [String: [Int]]) -> Result {
        if shapes["body.0.weight"] != nil && shapes["body.0.rdb1.conv1.weight"] == nil {
            return .unsupportedUpscaler("This is a “compact” upscaler (like realesr-general or animevideo), which isn't supported. Use RealESRGAN_x4plus, RealESRGAN_x2plus or RealESRGAN_x4plus_anime_6B.")
        }
        guard let first = shapes["conv_first.weight"], first.count == 4,
              let rdb = shapes["body.0.rdb1.conv1.weight"], rdb.count == 4 else {
            return .notUpscaler
        }
        for name in ["conv_body.weight", "conv_hr.weight", "conv_last.weight"] where shapes[name] == nil {
            return .unsupportedUpscaler("This upscaler is missing “\(name)”, so it isn't an ESRGAN / Real-ESRGAN (RRDBNet) model this app can run.")
        }
        var blocks = 0
        while shapes["body.\(blocks).rdb1.conv1.weight"] != nil { blocks += 1 }
        var ups = 0
        while shapes["conv_up\(ups + 1).weight"] != nil { ups += 1 }
        let inCh = first[1]
        guard [3, 12, 48].contains(inCh), (shapes["conv_last.weight"]?[0] ?? 0) == 3 else {
            return .unsupportedUpscaler("This upscaler has an unusual input/output layout that isn't supported.")
        }
        var info = UpscalerInfo(scale: 1, blocks: blocks, features: first[0], growth: rdb[0], inChannels: inCh, ups: ups)
        let total = (1 << ups)
        guard total % info.unshuffle == 0 else {
            return .unsupportedUpscaler("This upscaler's scale couldn't be worked out.")
        }
        info.scale = total / info.unshuffle
        guard info.scale == 2 || info.scale == 4 else {
            return .unsupportedUpscaler("Only 2x and 4x upscalers are supported (this one is \(info.scale)x).")
        }
        return .upscaler(info)
    }

    static func detect(shapes raw: [String: [Int]]) -> Result {
        guard looksLikeUpscaler(Array(raw.keys)) else { return .notUpscaler }
        let map = canonicalNames(Array(raw.keys))
        var canonical: [String: [Int]] = [:]
        for (orig, name) in map { if let s = raw[orig] { canonical[name] = s } }
        return classify(canonical: canonical)
    }
}

/// Converts an upscaler file once at import into the app's format: canonical names, MLX
/// layout ([out, kh, kw, in]) and fp16, saved as .safetensors.
enum UpscalerConverter {
    static func convert(arrays: [String: MLXArray], to dest: URL) throws {
        let map = UpscalerDetect.canonicalNames(Array(arrays.keys))
        var out: [String: MLXArray] = [:]
        for (orig, name) in map {
            guard let a = arrays[orig] else { continue }
            let mlxLayout: MLXArray = a.ndim == 4 ? a.transposed(0, 2, 3, 1) : a
            out[name] = mlxLayout.asType(.float16)
        }
        for (_, v) in out { eval(v) }
        try save(arrays: out, url: dest)
    }

    static func convert(raw: [String: RawTensor], to dest: URL) throws {
        var arrays: [String: MLXArray] = [:]
        for (k, t) in raw {
            arrays[k] = MLXArray(t.values, t.shape)
        }
        try convert(arrays: arrays, to: dest)
    }
}

/// RRDBNet (ESRGAN / Real-ESRGAN) written with plain MLX ops; weights in MLX layout.
final class RRDBNet {
    let info: UpscalerInfo
    private let weights: [String: MLXArray]

    init(url: URL, info: UpscalerInfo) throws {
        let loaded = try loadArrays(url: url)
        var w: [String: MLXArray] = [:]
        for (k, v) in loaded { w[k] = v.asType(.float16) }
        var needed: [String] = ["conv_first", "conv_body", "conv_hr", "conv_last"]
        for u in 0..<info.ups { needed.append("conv_up\(u + 1)") }
        for b in 0..<info.blocks {
            for r in 1...3 { for c in 1...5 { needed.append("body.\(b).rdb\(r).conv\(c)") } }
        }
        for n in needed where w[n + ".weight"] == nil || w[n + ".bias"] == nil {
            throw PyTorchReaderError.message("The upscaler file is incomplete (missing \(n)). Delete it and import it again.")
        }
        for (_, v) in w { eval(v) }
        self.info = info
        self.weights = w
    }

    private func p(_ name: String) -> MLXArray {
        // Every name was checked in init, so this fallback is never used.
        return weights[name] ?? MLXArray(Float(0))
    }

    private func conv(_ x: MLXArray, _ name: String) -> MLXArray {
        return conv2d(x, p(name + ".weight"), stride: 1, padding: 1) + p(name + ".bias")
    }

    private func lrelu(_ x: MLXArray) -> MLXArray {
        return maximum(x, x * Float(0.2))
    }

    private func rdb(_ x: MLXArray, _ prefix: String) -> MLXArray {
        let x1: MLXArray = lrelu(conv(x, prefix + ".conv1"))
        let x2: MLXArray = lrelu(conv(concatenated([x, x1], axis: -1), prefix + ".conv2"))
        let x3: MLXArray = lrelu(conv(concatenated([x, x1, x2], axis: -1), prefix + ".conv3"))
        let x4: MLXArray = lrelu(conv(concatenated([x, x1, x2, x3], axis: -1), prefix + ".conv4"))
        let x5: MLXArray = conv(concatenated([x, x1, x2, x3, x4], axis: -1), prefix + ".conv5")
        return x5 * Float(0.2) + x
    }

    private func rrdb(_ x: MLXArray, _ index: Int) -> MLXArray {
        var out: MLXArray = rdb(x, "body.\(index).rdb1")
        out = rdb(out, "body.\(index).rdb2")
        out = rdb(out, "body.\(index).rdb3")
        return out * Float(0.2) + x
    }

    /// [1, H, W, C] → [1, H/r, W/r, C·r·r] in PyTorch's channel order.
    private static func pixelUnshuffle(_ x: MLXArray, _ r: Int) -> MLXArray {
        let h = x.dim(1), w = x.dim(2), c = x.dim(3)
        let a = x.reshaped([1, h / r, r, w / r, r, c])
        let b = a.transposed(0, 1, 3, 5, 2, 4)
        return b.reshaped([1, h / r, w / r, c * r * r])
    }

    private static func upsample2x(_ x: MLXArray) -> MLXArray {
        return repeated(repeated(x, count: 2, axis: 1), count: 2, axis: 2)
    }

    /// x: [1, H, W, 3] in 0…1 (H, W multiples of the unshuffle factor). Returns [1, H·s, W·s, 3].
    func callAsFunction(_ input: MLXArray) -> MLXArray {
        var x: MLXArray = input.asType(.float16)
        if info.unshuffle > 1 { x = RRDBNet.pixelUnshuffle(x, info.unshuffle) }
        let feat: MLXArray = conv(x, "conv_first")
        var body: MLXArray = feat
        for b in 0..<info.blocks {
            body = rrdb(body, b)
            if b % 4 == 3 { eval(body) }   // keeps the graph (and memory) small
        }
        var h: MLXArray = feat + conv(body, "conv_body")
        eval(h)
        for u in 0..<info.ups {
            h = lrelu(conv(RRDBNet.upsample2x(h), "conv_up\(u + 1)"))
            eval(h)
        }
        let out: MLXArray = conv(lrelu(conv(h, "conv_hr")), "conv_last")
        return clip(out, min: Float(0), max: Float(1))
    }
}

/// Lets the UI stop an upscale between tiles.
final class UpscaleCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func cancel() { lock.lock(); flag = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

struct UpscaleOutcome {
    let image: CGImage
    /// The 4096 px limit made the result smaller than asked.
    let capped: Bool
}

/// Runs an upscale: picks a tile size from free memory, runs the model tile by tile with
/// overlapping, blended edges, and resizes to the exact target with high quality.
enum UpscaleRunner {
    static let maxSide: Int = 4096
    private static let queue = DispatchQueue(label: "upscaler", qos: .userInitiated)

    /// Tile edge (input pixels) and overlap, from the memory the app can use right now.
    static func tileSize(available: Double) -> (tile: Int, overlap: Int) {
        if available <= 0 { return (192, 16) }        // unknown (simulator)
        if available >= 2.5e9 { return (256, 24) }
        if available >= 1.2e9 { return (192, 16) }
        if available >= 0.6e9 { return (128, 16) }
        return (96, 16)
    }

    /// Final size for factor `factor`, limited to 4096 px on the longest side.
    static func targetSize(width: Int, height: Int, factor: Int) -> (width: Int, height: Int, capped: Bool) {
        let w = width * factor, h = height * factor
        let longest = max(w, h)
        if longest <= maxSide { return (w, h, false) }
        let k = Double(maxSide) / Double(longest)
        return (max(1, Int((Double(w) * k).rounded())), max(1, Int((Double(h) * k).rounded())), true)
    }

    /// Input sizes for each model pass (one for 4x→4x or 4x→2x, two for 2x model → 4x).
    static func plan(width: Int, height: Int, targetLongest: Int, scale: Int) -> [(Int, Int)] {
        var w = width, h = height
        var passes: [(Int, Int)] = []
        while max(w, h) < targetLongest && passes.count < 3 {
            if max(w, h) * scale > maxSide {
                let k = Double(maxSide / scale) / Double(max(w, h))
                w = max(8, Int(Double(w) * k))
                h = max(8, Int(Double(h) * k))
            }
            passes.append((w, h))
            w *= scale
            h *= scale
        }
        return passes
    }

    static func positions(length: Int, tile: Int, overlap: Int) -> [Int] {
        if length <= tile { return [0] }
        var out: [Int] = []
        var p = 0
        let step = max(8, tile - overlap)
        while p + tile < length {
            out.append(p)
            p += step
        }
        out.append(length - tile)
        return out
    }

    static func tileCount(width: Int, height: Int, tile: Int, overlap: Int) -> Int {
        return positions(length: width, tile: tile, overlap: overlap).count
            * positions(length: height, tile: tile, overlap: overlap).count
    }

    /// Runs on a background queue; `progress(done, total)` is called after each tile.
    static func run(image: CGImage, modelURL: URL, info: UpscalerInfo, factor: Int,
                    cancel: UpscaleCancel, progress: @escaping (Int, Int, CGImage?) -> Void) async throws -> UpscaleOutcome {
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UpscaleOutcome, Error>) in
            queue.async {
                do {
                    let result = try runSync(image: image, modelURL: modelURL, info: info, factor: factor,
                                             cancel: cancel, progress: progress)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private static func runSync(image: CGImage, modelURL: URL, info: UpscalerInfo, factor: Int,
                                cancel: UpscaleCancel, progress: @escaping (Int, Int, CGImage?) -> Void) throws -> UpscaleOutcome {
        let target = targetSize(width: image.width, height: image.height, factor: factor)
        guard max(target.width, target.height) > max(image.width, image.height) else {
            throw PyTorchReaderError.message("This image is already \(max(image.width, image.height)) px, the largest size the upscaler makes (4096 px).")
        }
        // Small cache while upscaling so freed memory goes straight back to iOS.
        Memory.clearCache()
        Memory.cacheLimit = 32 * 1024 * 1024
        defer {
            Memory.clearCache()
            Memory.cacheLimit = 256 * 1024 * 1024
        }
        let net = try RRDBNet(url: modelURL, info: info)
        let passes = plan(width: image.width, height: image.height,
                          targetLongest: max(target.width, target.height), scale: info.scale)
        let sizing = tileSize(available: Double(os_proc_available_memory()))
        var total = 0
        for (w, h) in passes { total += tileCount(width: w, height: h, tile: sizing.tile, overlap: sizing.overlap) }
        var done = 0
        // Live preview: a blurred, dimmed copy that fills in sharp tile by tile.
        let preview = UpscalePreview(original: image, targetWidth: target.width, targetHeight: target.height)
        progress(0, total, preview?.image())

        var current: CGImage = image
        for (w, h) in passes {
            if current.width != w || current.height != h {
                guard let resized = ImageResize.highQuality(current, width: w, height: h) else {
                    throw PyTorchReaderError.message("Couldn't resize the image.")
                }
                current = resized
            }
            current = try runPass(current, net: net, tile: sizing.tile, overlap: sizing.overlap, cancel: cancel) { (piece: UpscaleTilePiece) in
                done += 1
                preview?.paste(piece)
                progress(done, total, preview?.image())
            }
            Memory.clearCache()
        }
        if current.width != target.width || current.height != target.height {
            guard let resized = ImageResize.highQuality(current, width: target.width, height: target.height) else {
                throw PyTorchReaderError.message("Couldn't resize the result.")
            }
            current = resized
        }
        return UpscaleOutcome(image: current, capped: target.capped)
    }

    /// One model pass over the whole image, tile by tile, blending the overlaps.
    private static func runPass(_ image: CGImage, net: RRDBNet, tile: Int, overlap: Int,
                                cancel: UpscaleCancel, tileDone: (UpscaleTilePiece) -> Void) throws -> CGImage {
        let w = image.width, h = image.height
        let s = net.info.scale
        let r = net.info.unshuffle
        guard let rgb = ImageResize.rgbFloats(image) else {
            throw PyTorchReaderError.message("Couldn't read the image's pixels.")
        }
        let ow = w * s, oh = h * s
        var acc = [Float](repeating: 0, count: ow * oh * 3)
        var wsum = [Float](repeating: 0, count: ow * oh)
        let xs = positions(length: w, tile: tile, overlap: overlap)
        let ys = positions(length: h, tile: tile, overlap: overlap)
        let ramp = Float(overlap * s)

        for y0 in ys {
            for x0 in xs {
                if cancel.isCancelled { throw CancellationError() }
                let tw = min(tile, w - x0), th = min(tile, h - y0)
                // Pad to a multiple of the unshuffle factor by repeating the edge pixels.
                let pw = ((tw + r - 1) / r) * r, ph = ((th + r - 1) / r) * r
                var tilePixels = [Float](repeating: 0, count: pw * ph * 3)
                for ty in 0..<ph {
                    let sy = y0 + min(ty, th - 1)
                    for tx in 0..<pw {
                        let sx = x0 + min(tx, tw - 1)
                        let src = (sy * w + sx) * 3
                        let dst = (ty * pw + tx) * 3
                        tilePixels[dst] = rgb[src]
                        tilePixels[dst + 1] = rgb[src + 1]
                        tilePixels[dst + 2] = rgb[src + 2]
                    }
                }
                let input = MLXArray(tilePixels, [1, ph, pw, 3])
                let output: MLXArray = net(input).asType(.float32)
                eval(output)
                let values: [Float] = output.asArray(Float.self)
                let outW = pw * s
                let left = x0 > 0, right = x0 + tw < w, top = y0 > 0, bottom = y0 + th < h
                let tws = tw * s, ths = th * s
                for oy in 0..<ths {
                    var wy: Float = 1
                    if top && Float(oy) < ramp { wy = (Float(oy) + 0.5) / ramp }
                    if bottom && Float(ths - oy) <= ramp { wy = min(wy, (Float(ths - oy) - 0.5) / ramp) }
                    let gy = y0 * s + oy
                    for ox in 0..<tws {
                        var wx: Float = 1
                        if left && Float(ox) < ramp { wx = (Float(ox) + 0.5) / ramp }
                        if right && Float(tws - ox) <= ramp { wx = min(wx, (Float(tws - ox) - 0.5) / ramp) }
                        let weight = max(0.001, wx * wy)
                        let gi = gy * ow + x0 * s + ox
                        let si = (oy * outW + ox) * 3
                        acc[gi * 3] += values[si] * weight
                        acc[gi * 3 + 1] += values[si + 1] * weight
                        acc[gi * 3 + 2] += values[si + 2] * weight
                        wsum[gi] += weight
                    }
                }
                Memory.clearCache()
                tileDone(UpscaleTilePiece(values: values, stride: outW, x: x0 * s, y: y0 * s,
                                          width: tws, height: ths, totalWidth: ow, totalHeight: oh))
            }
        }
        for i in 0..<(ow * oh) {
            let k = wsum[i] > 0 ? 1 / wsum[i] : 0
            acc[i * 3] *= k
            acc[i * 3 + 1] *= k
            acc[i * 3 + 2] *= k
        }
        guard let out = ImageResize.image(rgb: acc, width: ow, height: oh) else {
            throw PyTorchReaderError.message("Couldn't build the upscaled image.")
        }
        return out
    }
}

/// Pixel helpers for the upscaler (sRGB, 8-bit).
enum ImageResize {
    /// High-quality resize (Core Graphics, .high interpolation).
    static func highQuality(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// RGB values 0…1, row-major from the top-left.
    static func rgbFloats(_ image: CGImage) -> [Float]? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var out = [Float](repeating: 0, count: w * h * 3)
        let scale: Float = 1.0 / 255.0
        for i in 0..<(w * h) {
            out[i * 3] = Float(bytes[i * 4]) * scale
            out[i * 3 + 1] = Float(bytes[i * 4 + 1]) * scale
            out[i * 3 + 2] = Float(bytes[i * 4 + 2]) * scale
        }
        return out
    }

    static func image(rgb: [Float], width: Int, height: Int) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            for c in 0..<3 {
                let v = rgb[i * 3 + c] * 255 + 0.5
                bytes[i * 4 + c] = UInt8(max(0, min(255, v)))
            }
        }
        let space = CGColorSpaceCreateDeviceRGB()
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// One finished tile in the coordinates of the pass's output image.
struct UpscaleTilePiece {
    /// RGB 0…1 of the whole model output for the tile (row length `stride`).
    let values: [Float]
    let stride: Int
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let totalWidth: Int
    let totalHeight: Int
}

/// Small live preview (≤ 480 px) of the image being upscaled: starts as a blurred,
/// dimmed copy of the original; each finished tile is pasted in sharp.
final class UpscalePreview {
    let width: Int
    let height: Int
    private var bytes: [UInt8]

    init?(original: CGImage, targetWidth: Int, targetHeight: Int) {
        let longest = max(1, max(targetWidth, targetHeight))
        let k = min(1.0, 480.0 / Double(longest))
        let w = max(8, Int(Double(targetWidth) * k)), h = max(8, Int(Double(targetHeight) * k))
        // Blur: draw tiny (1/12), then scale back up with smooth interpolation.
        let tw = max(2, w / 12), th = max(2, h / 12)
        guard let tiny = ImageResize.highQuality(original, width: tw, height: th) else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(tiny, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        // Dim it so the sharp tiles stand out.
        for i in 0..<(w * h) {
            buffer[i * 4] = UInt8(Double(buffer[i * 4]) * 0.5)
            buffer[i * 4 + 1] = UInt8(Double(buffer[i * 4 + 1]) * 0.5)
            buffer[i * 4 + 2] = UInt8(Double(buffer[i * 4 + 2]) * 0.5)
            buffer[i * 4 + 3] = 255
        }
        self.width = w
        self.height = h
        self.bytes = buffer
    }

    /// Copies the tile (nearest pixel) into its place in the preview.
    func paste(_ p: UpscaleTilePiece) {
        guard p.totalWidth > 0, p.totalHeight > 0 else { return }
        let sx = Double(p.totalWidth) / Double(width)
        let sy = Double(p.totalHeight) / Double(height)
        let px0 = max(0, Int(Double(p.x) / sx)), px1 = min(width, Int(ceil(Double(p.x + p.width) / sx)))
        let py0 = max(0, Int(Double(p.y) / sy)), py1 = min(height, Int(ceil(Double(p.y + p.height) / sy)))
        guard px0 < px1, py0 < py1 else { return }
        for py in py0..<py1 {
            let ty = Int((Double(py) + 0.5) * sy) - p.y
            guard ty >= 0, ty < p.height else { continue }
            for px in px0..<px1 {
                let tx = Int((Double(px) + 0.5) * sx) - p.x
                guard tx >= 0, tx < p.width else { continue }
                let si = (ty * p.stride + tx) * 3
                guard si + 2 < p.values.count else { continue }
                let di = (py * width + px) * 4
                bytes[di] = UInt8(max(0, min(255, p.values[si] * 255 + 0.5)))
                bytes[di + 1] = UInt8(max(0, min(255, p.values[si + 1] * 255 + 0.5)))
                bytes[di + 2] = UInt8(max(0, min(255, p.values[si + 2] * 255 + 0.5)))
            }
        }
    }

    func image() -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
