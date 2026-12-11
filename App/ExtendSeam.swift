import CoreGraphics
import Foundation
import UIKit

/// Extend without ghosting: the model works on the new area plus a NARROW band of the
/// original (at a lower strength) as context, and the original pixels are pasted back
/// exactly afterwards (pixel-perfect), so it continues the picture instead of drawing a
/// second version over it.
enum ExtendSeam {
    /// Width of the context band on the original side (px at the working size).
    static let bandPx: Int = 40
    /// The band changes this much compared with the new area (≈ denoise 0.4 there).
    static let bandStrength: Float = 0.4

    /// true = new area (mask > 0.5), at width × height.
    static func newArea(_ mask: CGImage, width: Int, height: Int) -> [Bool]? {
        guard let values = MLXImage.maskValues(mask, width: width, height: height) else { return nil }
        return values.map { $0 > 0.5 }
    }

    /// Distance (px, chamfer 3-4) from every pixel to the nearest `true` pixel.
    static func distance(to inside: [Bool], width w: Int, height h: Int) -> [Float] {
        let big: Int32 = Int32.max / 4
        var d = [Int32](repeating: big, count: w * h)
        for i in 0..<(w * h) where inside[i] { d[i] = 0 }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                var v = d[i]
                if x > 0 { v = min(v, d[i - 1] + 3) }
                if y > 0 {
                    v = min(v, d[i - w] + 3)
                    if x > 0 { v = min(v, d[i - w - 1] + 4) }
                    if x < w - 1 { v = min(v, d[i - w + 1] + 4) }
                }
                d[i] = v
            }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) {
                let i = y * w + x
                var v = d[i]
                if x < w - 1 { v = min(v, d[i + 1] + 3) }
                if y < h - 1 {
                    v = min(v, d[i + w] + 3)
                    if x < w - 1 { v = min(v, d[i + w + 1] + 4) }
                    if x > 0 { v = min(v, d[i + w - 1] + 4) }
                }
                d[i] = v
            }
        }
        return d.map { Float($0) / 3 }
    }

    /// Per-pixel sampler mask: 1 in the new area, `bandStrength` in the narrow band of the
    /// original next to it, 0 elsewhere.
    static func pixelMask(_ mask: CGImage, width: Int, height: Int, band: Int = bandPx) -> [Float]? {
        guard let inside = newArea(mask, width: width, height: height) else { return nil }
        let dist = distance(to: inside, width: width, height: height)
        var out = [Float](repeating: 0, count: width * height)
        let b = Float(max(8, band))
        for i in 0..<(width * height) {
            if inside[i] { out[i] = 1 } else if dist[i] <= b { out[i] = bandStrength }
        }
        return out
    }

    /// The same mask averaged down to the latent size (iPhone engine).
    static func latentMask(_ mask: CGImage, pixelWidth pw: Int, pixelHeight ph: Int,
                           latentWidth lw: Int, latentHeight lh: Int, band: Int = bandPx) -> [Float]? {
        guard lw > 0, lh > 0, let px = pixelMask(mask, width: pw, height: ph, band: band) else { return nil }
        var out = [Float](repeating: 0, count: lw * lh)
        let sx = Double(pw) / Double(lw), sy = Double(ph) / Double(lh)
        for ly in 0..<lh {
            let y0 = Int(Double(ly) * sy), y1 = max(y0 + 1, min(ph, Int(Double(ly + 1) * sy)))
            for lx in 0..<lw {
                let x0 = Int(Double(lx) * sx), x1 = max(x0 + 1, min(pw, Int(Double(lx + 1) * sx)))
                var sum: Float = 0
                var n: Float = 0
                for y in y0..<y1 {
                    for x in x0..<x1 { sum += px[y * pw + x]; n += 1 }
                }
                out[ly * lw + lx] = n > 0 ? sum / n : 0
            }
        }
        return out
    }

    /// The mask as an 8-bit grey picture (PC: LoadImageMask → SetLatentNoiseMask).
    static func maskImage(_ mask: CGImage, width: Int, height: Int, band: Int = bandPx) -> CGImage? {
        guard let px = pixelMask(mask, width: width, height: height, band: band) else { return nil }
        return MLXImage.grayImage(values: px, width: width, height: height)
    }

    /// Pixel-perfect paste-back: every original pixel (mask ≤ 0.5) stays exactly as it was;
    /// only the new area comes from the result (scaled to the canvas size).
    static func pasteBack(_ result: CGImage, canvas: CGImage, mask: CGImage) -> CGImage? {
        let w = canvas.width, h = canvas.height
        guard w > 0, h > 0, let scaled = EditPadding.resample(result, width: w, height: h),
              let inside = newArea(mask, width: w, height: h),
              var original = rgba(canvas, width: w, height: h),
              let generated = rgba(scaled, width: w, height: h) else { return nil }
        for i in 0..<(w * h) where inside[i] {
            let p = i * 4
            original[p] = generated[p]
            original[p + 1] = generated[p + 1]
            original[p + 2] = generated[p + 2]
            original[p + 3] = 255
        }
        return makeImage(original, width: w, height: h)
    }

    private static func rgba(_ image: CGImage, width w: Int, height h: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ok: Bool = bytes.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? bytes : nil
    }

    private static func makeImage(_ bytes: [UInt8], width w: Int, height h: Int) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The original picture inside an Extend canvas (the part the mask keeps).
    static func originalCrop(_ canvas: CGImage, mask: CGImage) -> CGImage? {
        let w = min(512, canvas.width), h = max(1, Int(Double(w) * Double(canvas.height) / Double(max(1, canvas.width))))
        guard let values = MLXImage.maskValues(mask, width: w, height: h) else { return nil }
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h {
            for x in 0..<w where values[y * w + x] < 0.1 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard x1 > x0, y1 > y0 else { return nil }
        let sx = Double(canvas.width) / Double(w), sy = Double(canvas.height) / Double(h)
        let r = CGRect(x: Double(x0) * sx, y: Double(y0) * sy, width: Double(x1 - x0 + 1) * sx, height: Double(y1 - y0 + 1) * sy).integral
        return canvas.cropping(to: r)
    }
}

/// Extend prompts that fit the new canvas.
enum ExtendPrompt {
    enum Direction {
        case up, down, sides, around
    }

    static let framingTags: [String] = ["portrait", "head and shoulders", "close-up", "closeup", "close up", "upper body",
                                        "cropped", "face focus"]
    static let consistency: String = "same outfit, same clothes, consistent clothing, same background, same room"
    static let negative: String = "text, logo, letters, watermark, signature, extra objects, duplicate, ghosting, transparent clothing"

    /// Which way the picture grows (from the mask), and whether the new area is large.
    static func direction(_ mask: CGImage) -> (Direction, large: Bool) {
        guard let b = EditRegion.box(mask) else { return (.around, false) }
        let fullWidth = b.touchesLeft && b.touchesRight
        let fullHeight = b.touchesTop && b.touchesBottom
        if fullWidth && !fullHeight && b.touchesBottom && !b.touchesTop { return (.down, b.maxY - b.minY >= 0.45) }
        if fullWidth && !fullHeight && b.touchesTop && !b.touchesBottom { return (.up, false) }
        if fullHeight && !fullWidth && b.touchesLeft != b.touchesRight { return (.sides, false) }
        if fullHeight && !fullWidth { return (.sides, false) }
        return (.around, false)
    }

    /// Drops framing tags that contradict the canvas, adds the matching one, the
    /// consistency words and (when available) the description of the original.
    static func adjust(_ prompt: String, mask: CGImage, description: String?) -> String {
        let (dir, large) = direction(mask)
        var tags: [String] = prompt.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        tags = tags.filter { (t: String) -> Bool in
            let l = t.lowercased().replacingOccurrences(of: "[()]", with: "", options: .regularExpression)
                .replacingOccurrences(of: ":[0-9.]+$", with: "", options: .regularExpression)
            return !framingTags.contains(l)
        }
        var add: [String] = []
        switch dir {
        case .down: add.append(large ? "full body" : "cowboy shot")
        case .up: add.append("upper body")
        case .sides: add.append("wide shot")
        case .around: add.append("wide shot")
        }
        if let d = description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { add.append(d) }
        add.append(consistency)
        let have = Set(tags.map { $0.lowercased() })
        let extra: [String] = add.filter { !have.contains($0.lowercased()) }
        return (tags + extra).joined(separator: ", ")
    }
}

extension MLXImage {
    /// The sampler's soft mask: Extend = the new area + a narrow band of the original at a
    /// lower strength (no wide fade); Repaint = the feathered painted area as before.
    static func samplerMask(_ mask: CGImage, pixelWidth: Int, pixelHeight: Int, latentWidth: Int, latentHeight: Int,
                            extend: Bool) -> [Float]? {
        if extend {
            return ExtendSeam.latentMask(mask, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                         latentWidth: latentWidth, latentHeight: latentHeight)
        }
        return softLatentMask(mask, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                              latentWidth: latentWidth, latentHeight: latentHeight)
    }
}

extension ExtendSeam {
    /// Extend with a speed LoRA on its preset: a little more, so the negative prompt works.
    static let speedSteps: Int = 10
    static let speedCFG: Double = 1.5
}

/// The running Extend job: for the pixel-perfect paste-back and Info.
struct ExtendInfo {
    let canvas: CGImage?
    let mask: CGImage?
    let description: String?
    let strength: Double

    /// "Seam: 40 px band…", "Denoise: new area 93 % · seam band 37 %", "Auto description: …"
    var lines: [String] {
        let band: Double = strength * Double(ExtendSeam.bandStrength)
        var out: [String] = [
            "Seam: \(ExtendSeam.bandPx) px band of the original as context; original pixels pasted back exactly",
            String(format: "Denoise: new area %.0f%% · seam band %.0f%%", strength * 100, band * 100)
        ]
        if let d = description, !d.isEmpty {
            out.append("Auto description: " + d)
        } else {
            out.append("Auto description: none (no vision chat model available)")
        }
        return out
    }
}
