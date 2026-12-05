import Foundation
import CoreGraphics
import CoreImage
import MLX

/// Tiled VAE decoding/encoding: runs the VAE on overlapping tiles and blends them with
/// soft edges, so big images (e.g. hi-res fix) don't need the whole picture in GPU memory.
/// Slicing is done on plain Swift arrays, so only basic MLX calls are needed.
enum VAETiler {

    /// Tile start positions covering `size` with tiles of `tile` and at least `overlap`.
    static func starts(size: Int, tile: Int, overlap: Int, align: Int) -> [Int] {
        if size <= tile { return [0] }
        var result: [Int] = []
        let step = max(align, ((tile - overlap) / align) * align)
        var s = 0
        while s + tile < size {
            result.append(s)
            s += step
        }
        result.append(((size - tile) / align) * align)
        return Array(Set(result)).sorted()
    }

    /// Runs `run` over tiles of an NHWC image held as Swift floats.
    /// input: [h, w, c]; output size = input × num / den; returns [oh, ow, outC].
    static func tiled(input: [Float], h: Int, w: Int, c: Int, tile: Int, overlap: Int,
                      num: Int, den: Int, outC: Int, align: Int,
                      run: (MLXArray) -> MLXArray) -> [Float] {
        let oh = h * num / den, ow = w * num / den
        var acc = [Float](repeating: 0, count: oh * ow * outC)
        var weight = [Float](repeating: 0, count: oh * ow)
        let th = min(tile, h), tw = min(tile, w)
        let ovOut = max(1, overlap * num / den)

        for y0 in starts(size: h, tile: th, overlap: overlap, align: align) {
            for x0 in starts(size: w, tile: tw, overlap: overlap, align: align) {
                // Cut the tile.
                var patch = [Float](repeating: 0, count: th * tw * c)
                for y in 0..<th {
                    let src = ((y0 + y) * w + x0) * c
                    let dst = y * tw * c
                    for i in 0..<(tw * c) { patch[dst + i] = input[src + i] }
                }
                let out = run(MLXArray(patch, [1, th, tw, c]))
                eval(out)
                let values = out.asType(.float32).asArray(Float.self)
                let pth = th * num / den, ptw = tw * num / den
                guard values.count == pth * ptw * outC else { continue }
                let oy0 = y0 * num / den, ox0 = x0 * num / den
                let top = y0 > 0, left = x0 > 0
                let bottom = y0 + th < h, right = x0 + tw < w
                for y in 0..<pth {
                    var wy: Float = 1
                    if top { wy = min(wy, (Float(y) + 0.5) / Float(ovOut)) }
                    if bottom { wy = min(wy, (Float(pth - y) - 0.5) / Float(ovOut)) }
                    for x in 0..<ptw {
                        var wx: Float = 1
                        if left { wx = min(wx, (Float(x) + 0.5) / Float(ovOut)) }
                        if right { wx = min(wx, (Float(ptw - x) - 0.5) / Float(ovOut)) }
                        let wgt = max(0.001, min(wx, wy))
                        let o = (oy0 + y) * ow + (ox0 + x)
                        weight[o] += wgt
                        let vi = (y * ptw + x) * outC
                        for k in 0..<outC { acc[o * outC + k] += values[vi + k] * wgt }
                    }
                }
            }
        }
        for i in 0..<(oh * ow) where weight[i] > 0 {
            for k in 0..<outC { acc[i * outC + k] /= weight[i] }
        }
        return acc
    }

    /// Latents [1,h,w,4] → image floats [-1,1] [H,W,3], decoding 64×64-latent tiles.
    static func decode(_ latents: MLXArray, vae: SD15VAE, dtype: DType = .float16, tile: Int = 64,
                       mixed: Bool = false) -> (pixels: [Float], width: Int, height: Int) {
        let h = latents.dim(1), w = latents.dim(2)
        let values = latents.asType(.float32).asArray(Float.self)
        let out = tiled(input: values, h: h, w: w, c: 4, tile: tile, overlap: 16, num: 8, den: 1,
                        outC: 3, align: 8) { part in
            mixed ? vae.decodeMixed(part).0 : vae.decode(part.asType(dtype))
        }
        return (out, w * 8, h * 8)
    }

    /// Tiled decode with any decoder: tiles of `tile` latents (8× in pixels) with
    /// `overlap` latents blended softly, so no seams show.
    static func decodeTiles(_ latents: MLXArray, tile: Int, overlap: Int,
                            run: (MLXArray) -> MLXArray) -> (pixels: [Float], width: Int, height: Int) {
        let h = latents.dim(1), w = latents.dim(2)
        let values = latents.asType(.float32).asArray(Float.self)
        let out = tiled(input: values, h: h, w: w, c: 4, tile: tile, overlap: overlap, num: 8, den: 1,
                        outC: 3, align: max(4, overlap / 2), run: run)
        return (out, w * 8, h * 8)
    }

    /// Image floats [-1,1] [H,W,3] → scaled latents [1,H/8,W/8,4], encoding 512 px tiles.
    static func encode(_ pixels: [Float], width: Int, height: Int, vae: SD15VAE, dtype: DType = .float16) -> MLXArray {
        let out = tiled(input: pixels, h: height, w: width, c: 3, tile: 512, overlap: 128, num: 1, den: 8,
                        outC: 4, align: 64) { tile in
            vae.encode(tile.asType(dtype))
        }
        return MLXArray(out, [1, height / 8, width / 8, 4]).asType(.float16)
    }
}

extension MLXImage {
    /// The image aspect-filled to exactly width × height (same framing as toArray).
    static func fitted(_ image: CGImage, width: Int, height: Int, gray: Bool = false) -> CGImage? {
        let space = gray ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: gray ? width : width * 4, space: space, bitmapInfo: info) else { return nil }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let scale = max(CGFloat(width) / iw, CGFloat(height) / ih)
        let dw = iw * scale, dh = ih * scale
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (CGFloat(width) - dw) / 2, y: (CGFloat(height) - dh) / 2, width: dw, height: dh))
        return ctx.makeImage()
    }

    /// Mask (white = change) → 0…1 values at width × height, row-major.
    static func maskValues(_ mask: CGImage, width: Int, height: Int) -> [Float]? {
        guard let g = fitted(mask, width: width, height: height, gray: true),
              let data = g.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return nil }
        let row = g.bytesPerRow
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                out[y * width + x] = Float(ptr[y * row + x]) / 255
            }
        }
        return out
    }

    /// Differential-diffusion mask: the painted area feathered (blur radius ≈ 4.5 % of the
    /// shorter side, measured at the working size), then read at the latent size. Values
    /// 0…1: 1 = change from the first step, smaller = only in the later steps.
    static func softLatentMask(_ mask: CGImage, pixelWidth: Int, pixelHeight: Int,
                               latentWidth: Int, latentHeight: Int) -> [Float]? {
        guard let g = fitted(mask, width: pixelWidth, height: pixelHeight, gray: true) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let sigma = 0.045 * Double(min(pixelWidth, pixelHeight)) / 2
        let blurred = CIImage(cgImage: g).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: rect)
        guard let cg = CIContext(options: nil).createCGImage(blurred, from: rect) else { return nil }
        return maskValues(cg, width: latentWidth, height: latentHeight)
    }

    /// Image floats [-1,1] [H,W,3] → CGImage.
    static func toCGImage(pixels: [Float], width: Int, height: Int) -> CGImage? {
        guard pixels.count == width * height * 3 else { return nil }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            for k in 0..<3 {
                let v = (pixels[i * 3 + k] + 1) * 127.5
                bytes[i * 4 + k] = UInt8(max(0, min(255, v.rounded())))
            }
        }
        return makeImage(pixels: bytes, width: width, height: height)
    }

    /// CGImage → floats [-1,1] [H,W,3] (aspect-filled to width × height).
    static func toFloats(_ image: CGImage, width: Int, height: Int) -> [Float]? {
        guard let f = fitted(image, width: width, height: height),
              let data = f.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return nil }
        let row = f.bytesPerRow
        var out = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let s = y * row + x * 4
                let d = (y * width + x) * 3
                out[d] = Float(ptr[s]) / 127.5 - 1
                out[d + 1] = Float(ptr[s + 1]) / 127.5 - 1
                out[d + 2] = Float(ptr[s + 2]) / 127.5 - 1
            }
        }
        return out
    }

    /// Extend: shifts the generated image's colour and brightness so it matches the
    /// original in the soft band where both meet (mask between 0.15 and 0.85).
    static func matchSeamColours(_ generated: CGImage, original: [Float], mask: [Float],
                                 width: Int, height: Int) -> CGImage? {
        guard var gen = toFloats(generated, width: width, height: height),
              original.count == gen.count, mask.count == width * height else { return nil }
        var sum: [Double] = [0, 0, 0]
        var n = 0
        for i in 0..<(width * height) where mask[i] > 0.15 && mask[i] < 0.85 {
            for k in 0..<3 { sum[k] += Double(original[i * 3 + k] - gen[i * 3 + k]) }
            n += 1
        }
        guard n > 200 else { return nil }
        // At most a 12 % shift, so a wrong guess can't ruin the picture.
        let shift = sum.map { Float(max(-0.24, min(0.24, $0 / Double(n)))) }
        for i in 0..<(width * height) {
            for k in 0..<3 { gen[i * 3 + k] = max(-1, min(1, gen[i * 3 + k] + shift[k])) }
        }
        return toCGImage(pixels: gen, width: width, height: height)
    }

    /// Extend: 1 along the seam (where the soft mask changes from keep to new), widened
    /// by one cell, at width × height (latent size). nil when there is no seam.
    static func seamBand(mask: CGImage, width: Int, height: Int) -> [Float]? {
        guard let m = maskValues(mask, width: width, height: height) else { return nil }
        var band = m.map { ($0 > 0.08 && $0 < 0.92) ? Float(1) : Float(0) }
        var grown = band
        for y in 0..<height {
            for x in 0..<width where band[y * width + x] == 0 {
                var near = false
                for dy in -1...1 {
                    for dx in -1...1 {
                        let yy = y + dy, xx = x + dx
                        if yy >= 0, yy < height, xx >= 0, xx < width, band[yy * width + xx] > 0 { near = true }
                    }
                }
                if near { grown[y * width + x] = 1 }
            }
        }
        band = grown
        return band.contains(1) ? band : nil
    }

    /// 0…1 values → a grey CGImage (white = 1).
    static func grayImage(values: [Float], width: Int, height: Int) -> CGImage? {
        guard values.count == width * height else { return nil }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let v = UInt8(max(0, min(255, (values[i] * 255).rounded())))
            bytes[i * 4] = v; bytes[i * 4 + 1] = v; bytes[i * 4 + 2] = v
        }
        return makeImage(pixels: bytes, width: width, height: height)
    }

    /// Pastes `generated` onto the original through a feathered mask, so only the painted
    /// area changes and its edges blend in naturally.
    static func composite(generated: CGImage, original: CGImage, mask: CGImage, feather: Double) -> CGImage? {
        let w = generated.width, h = generated.height
        guard let orig = fitted(original, width: w, height: h),
              let m = fitted(mask, width: w, height: h, gray: true) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let maskImage = CIImage(cgImage: m).clampedToExtent().applyingGaussianBlur(sigma: feather).cropped(to: rect)
        guard let filter = CIFilter(name: "CIBlendWithMask") else { return nil }
        filter.setValue(CIImage(cgImage: generated), forKey: kCIInputImageKey)
        filter.setValue(CIImage(cgImage: orig), forKey: kCIInputBackgroundImageKey)
        filter.setValue(maskImage, forKey: kCIInputMaskImageKey)
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: nil)
        return context.createCGImage(output, from: rect)
    }
}
