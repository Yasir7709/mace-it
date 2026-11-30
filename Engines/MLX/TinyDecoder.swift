import Foundation
import CoreGraphics
import MLX
import MLXNN

/// TAESD / TAESDXL: a tiny (≈1.2 M parameter) decoder from latents to pixels, by
/// madebyollin (MIT licence, bundled in App/Resources/TAESD). About 50× cheaper than
/// the full VAE, a little softer. Used for live previews and "Fast decode".
///
/// Layout (PyTorch nn.Sequential indices, weights stored [out, in, kh, kw]):
///   Clamp(tanh(x/3)·3), 1 conv 4→64, ReLU, 3–5 blocks, ×2, 7 conv, 8–10 blocks, ×2,
///   12 conv, 13–15 blocks, ×2, 17 conv, 18 block, 19 conv 64→3. Output 0…1.
final class TinyDecoder {
    private let weights: [String: MLXArray]

    static let requiredKeys: [String] = {
        var keys = ["1.weight", "1.bias", "7.weight", "12.weight", "17.weight", "19.weight", "19.bias"]
        for b in [3, 4, 5, 8, 9, 10, 13, 14, 15, 18] {
            for c in [0, 2, 4] { keys += ["\(b).conv.\(c).weight", "\(b).conv.\(c).bias"] }
        }
        return keys
    }()

    private init(weights: [String: MLXArray]) {
        self.weights = weights
    }

    /// Bundled file for SD 1.5 (taesd) or SDXL (taesdxl). nil if it's missing or broken.
    static func load(sdxl: Bool) -> TinyDecoder? {
        let name = sdxl ? "taesdxl_decoder" : "taesd_decoder"
        guard let url = Bundle.main.url(forResource: name, withExtension: "safetensors", subdirectory: "TAESD")
                ?? Bundle.main.url(forResource: name, withExtension: "safetensors"),
              let raw = try? loadArrays(url: url) else { return nil }
        var w: [String: MLXArray] = [:]
        for (k, v) in raw {
            var a = v.asType(.float16)
            if a.ndim == 4 { a = transposed(a, axes: [0, 2, 3, 1]) }   // → [out, kh, kw, in]
            w[k] = a
        }
        guard requiredKeys.allSatisfy({ w[$0] != nil }) else { return nil }
        for (_, a) in w { eval(a) }
        return TinyDecoder(weights: w)
    }

    private func conv(_ x: MLXArray, _ name: String) -> MLXArray {
        guard let w = weights[name + ".weight"] else { return x }
        var y = MLX.conv2d(x, w, stride: 1, padding: w.dim(1) == 3 ? 1 : 0)
        if let b = weights[name + ".bias"] { y = y + b }
        return y
    }

    private func block(_ x: MLXArray, _ i: Int) -> MLXArray {
        var h = MLXNN.relu(conv(x, "\(i).conv.0"))
        h = MLXNN.relu(conv(h, "\(i).conv.2"))
        h = conv(h, "\(i).conv.4")
        return MLXNN.relu(h + x)
    }

    /// Scaled latents (exactly what the UNet works on) [1, h, w, 4] → image [1, 8h, 8w, 3] in 0…1.
    func decode(_ latents: MLXArray) -> MLXArray {
        var x = MLX.tanh(latents.asType(.float16) / 3) * 3
        x = MLXNN.relu(conv(x, "1"))
        for i in [3, 4, 5] { x = block(x, i) }
        x = conv(SDOps.upsample2x(x), "7")
        for i in [8, 9, 10] { x = block(x, i) }
        x = conv(SDOps.upsample2x(x), "12")
        for i in [13, 14, 15] { x = block(x, i) }
        x = conv(SDOps.upsample2x(x), "17")
        x = block(x, 18)
        x = conv(x, "19")
        return clip(x, min: Float(0), max: Float(1))
    }

    /// Final image: [-1, 1] range like the VAE, as a CGImage.
    func image(_ latents: MLXArray) -> CGImage? {
        let out = decode(latents) * 2 - 1
        eval(out)
        return MLXImage.toCGImage(out)
    }

    /// Live preview: half size for big latents so it never slows sampling down.
    func preview(_ latents: MLXArray) -> CGImage? {
        var z = latents.dim(0) > 1 ? split(latents, parts: latents.dim(0), axis: 0)[0] : latents
        if max(z.dim(1), z.dim(2)) > 72 && z.dim(1) % 2 == 0 && z.dim(2) % 2 == 0 {
            let h = z.dim(1), w = z.dim(2)
            z = z.reshaped([1, h / 2, 2, w / 2, 2, 4]).mean(axes: [2, 4])
        }
        return image(z)
    }
}

extension SD15VAE {
    /// SDXL decode in fp16 wherever it's safe. After each stage (mid block, each up
    /// block, output) the values are checked; a stage that overflows fp16 (the cause of
    /// SDXL's black/NaN images) is redone in fp32, and later stages stay fp32.
    /// Weights stay fp16 (MLX promotes to fp32 when the input is fp32).
    /// Returns the image [1, H, W, 3] in [-1, 1] and how many stages needed fp32.
    func decodeMixed(_ latents: MLXArray) -> (MLXArray, Int) {
        VAEMixedDecode.run(latents, decoder: decoder, postQuantConv: postQuantConv, scale: scale)
    }
}

/// Only the VAE's decoder (no encoder): about 70 MB less to load when nothing is edited.
final class VAEDecoderPart: Module {
    @ModuleInfo(key: "decoder") var decoder: VAEDecoder
    @ModuleInfo(key: "post_quant_conv") var postQuantConv: Conv2d
    var scale: Float = SDXL.vaeScale

    override init() {
        self._decoder.wrappedValue = VAEDecoder()
        self._postQuantConv.wrappedValue = Conv2d(inputChannels: 4, outputChannels: 4, kernelSize: 1, stride: 1, padding: 0)
        super.init()
    }

    func decodeMixed(_ latents: MLXArray) -> (MLXArray, Int) {
        VAEMixedDecode.run(latents, decoder: decoder, postQuantConv: postQuantConv, scale: scale)
    }
}

enum VAEMixedDecode {
    static func run(_ latents: MLXArray, decoder: VAEDecoder, postQuantConv: Conv2d, scale: Float) -> (MLXArray, Int) {
        var dtype: DType = .float16
        var fp32Stages = 0
        func safe(_ a: MLXArray) -> Bool {
            let m = MLX.abs(a).max().asType(.float32).item(Float.self)
            return m.isFinite && m < 30000
        }
        func run(_ input: MLXArray, _ stage: (MLXArray) -> MLXArray) -> MLXArray {
            if dtype == .float16 {
                let out = stage(input.asType(.float16))
                eval(out)
                if safe(out) { return out }
                dtype = .float32
                Memory.clearCache()
            }
            fp32Stages += 1
            let out = stage(input.asType(.float32))
            eval(out)
            return out
        }
        let z = latents.asType(.float32) * (1 / scale)
        var h = run(z) { decoder.convIn(postQuantConv($0)) }
        h = run(h) { decoder.midBlock($0) }
        for block in decoder.upBlocks {
            h = run(h) { x in
                var y = x
                for resnet in block.resnets { y = resnet(y) }
                if let up = block.upsample { y = up(y) }
                return y
            }
        }
        h = run(h) { decoder.convOut(SDOps.silu(decoder.convNormOut($0))) }
        return (clip(h.asType(.float32), min: Float(-1), max: Float(1)), fp32Stages)
    }
}
