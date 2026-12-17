import CoreGraphics
import Foundation
import UIKit
import CoreImage

/// Extend without ghosting: the model works on the new area plus a NARROW band of the
/// original (at a lower strength) as context, and the original pixels are pasted back
/// exactly afterwards (pixel-perfect), so it continues the picture instead of drawing a
/// second version over it.
enum ExtendSeam {
    /// Width of the context band on the original side (px at the working size).
    static var bandPx: Int { RulesStore.shared.int("num.extend.bandPx") }
    /// The band changes this much compared with the new area (≈ denoise 0.4 there).
    static var bandStrength: Float { Float(RulesStore.shared.double("num.extend.bandStrength")) }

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

    static func rgba(_ image: CGImage, width w: Int, height h: Int) -> [UInt8]? {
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

    static func makeImage(_ bytes: [UInt8], width w: Int, height h: Int) -> CGImage? {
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
    /// Extend with a speed LoRA on its preset: Fast (default) or Best ("Extend quality").
    static var speedSteps: Int { ExtendQuality.current == .best ? 10 : 8 }
    static var speedCFG: Double { ExtendQuality.current == .best ? 1.5 : 1.0 }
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

/// "Extend quality" (with a speed LoRA): Fast = CFG 1 · 8 steps (default), Best = CFG 1.5 ·
/// 10 steps (about 2× slower, the negative prompt works better).
enum ExtendQuality: String, CaseIterable {
    case fast, best

    static let key = "extend.quality"

    static var current: ExtendQuality {
        get { ExtendQuality(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .fast }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var title: String { self == .fast ? "Fast" : "Best" }
}

// MARK: Full-context Extend (My PC)

/// Extend on the PC: the WHOLE canvas as context, the new area + a 48 px overlap as the
/// mask, a blurred stretched-edge pre-fill, colour match on the overlap and a 48 px
/// feathered paste-back (the original stays exactly as it was outside the band).
enum ExtendBlend {
    /// Overlap into the original and feather width, in canvas pixels.
    static var overlapPx: Int { RulesStore.shared.int("num.extend.overlapPx") }
    static var featherPx: Int { RulesStore.shared.int("num.extend.featherPx") }

    /// Mask at width × height: the new area + `overlap` px of the original next to it.
    static func overlapMask(_ mask: CGImage, width: Int, height: Int, overlap: Int) -> CGImage? {
        guard let inside = ExtendSeam.newArea(mask, width: width, height: height) else { return nil }
        let dist = ExtendSeam.distance(to: inside, width: width, height: height)
        let o = Float(max(4, overlap))
        let values: [Float] = (0..<(width * height)).map { (i: Int) -> Float in (inside[i] || dist[i] <= o) ? 1 : 0 }
        return MLXImage.grayImage(values: values, width: width, height: height)
    }

    /// Pre-fill: the new area gets the canvas's stretched edge, strongly blurred (no flat
    /// grey / black / noise), so colours and light carry on. The original is untouched.
    static func prefill(_ canvas: CGImage, mask: CGImage) -> CGImage? {
        let w = canvas.width, h = canvas.height
        guard let inside = ExtendSeam.newArea(mask, width: w, height: h),
              var bytes = ExtendSeam.rgba(canvas, width: w, height: h) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let sigma = 0.04 * Double(min(w, h))
        let blurred = CIImage(cgImage: canvas).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: rect)
        guard let bcg = CIContext(options: nil).createCGImage(blurred, from: rect),
              let b = ExtendSeam.rgba(bcg, width: w, height: h) else { return nil }
        for i in 0..<(w * h) where inside[i] {
            let p = i * 4
            bytes[p] = b[p]; bytes[p + 1] = b[p + 1]; bytes[p + 2] = b[p + 2]; bytes[p + 3] = 255
        }
        return ExtendSeam.makeImage(bytes, width: w, height: h)
    }

    /// Colour match + feathered paste-back at the canvas size. Returns the picture and
    /// whether the colour match was applied.
    static func paste(_ result: CGImage, canvas: CGImage, mask: CGImage) -> (CGImage, Bool)? {
        let w = canvas.width, h = canvas.height
        guard w > 0, h > 0, let scaled = EditPadding.resample(result, width: w, height: h),
              let inside = ExtendSeam.newArea(mask, width: w, height: h),
              var original = ExtendSeam.rgba(canvas, width: w, height: h),
              var gen = ExtendSeam.rgba(scaled, width: w, height: h) else { return nil }
        let dist = ExtendSeam.distance(to: inside, width: w, height: h)
        let feather = Float(featherPx)
        // Colour match on the overlap band (original side, within the feather width).
        var so: [Double] = [0, 0, 0], sg: [Double] = [0, 0, 0]
        var qo: [Double] = [0, 0, 0], qg: [Double] = [0, 0, 0]
        var n: Double = 0
        for i in 0..<(w * h) where !inside[i] && dist[i] <= feather {
            let p = i * 4
            for c in 0..<3 {
                let a = Double(original[p + c]), g = Double(gen[p + c])
                so[c] += a; sg[c] += g; qo[c] += a * a; qg[c] += g * g
            }
            n += 1
        }
        var matched = false
        if n > 200 {
            var scale: [Double] = [1, 1, 1], shift: [Double] = [0, 0, 0]
            for c in 0..<3 {
                let mo = so[c] / n, mg = sg[c] / n
                let sdo = max(1, (qo[c] / n - mo * mo).squareRoot()), sdg = max(1, (qg[c] / n - mg * mg).squareRoot())
                scale[c] = min(1.4, max(0.7, sdo / sdg))
                shift[c] = mo - mg * scale[c]
            }
            for i in 0..<(w * h) where inside[i] || dist[i] <= feather {
                let p = i * 4
                for c in 0..<3 {
                    let v = Double(gen[p + c]) * scale[c] + shift[c]
                    gen[p + c] = UInt8(max(0, min(255, v.rounded())))
                }
            }
            matched = true
        }
        // Feathered join: new picture fully in the new area, fading to the original over
        // `feather` px of the original; beyond that the original is exactly unchanged.
        for i in 0..<(w * h) {
            let a: Float = inside[i] ? 1 : (dist[i] < feather ? 1 - dist[i] / feather : 0)
            guard a > 0 else { continue }
            let p = i * 4
            for c in 0..<3 {
                let v = Float(original[p + c]) * (1 - a) + Float(gen[p + c]) * a
                original[p + c] = UInt8(max(0, min(255, v.rounded())))
            }
            original[p + 3] = 255
        }
        guard let out = ExtendSeam.makeImage(original, width: w, height: h) else { return nil }
        return (out, matched)
    }
}
