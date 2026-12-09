import CoreGraphics
import Foundation

/// "Only what's needed" (like A1111's masked area only): Repaint / Extend work on the part
/// that changes plus some context, instead of the whole canvas. The result is scaled back
/// and pasted onto the full canvas with the soft mask, so everything outside the painted /
/// new area stays exactly the original.
struct EditRegion {
    /// In canvas (image) pixels, top-left origin.
    let rect: CGRect
    let canvas: CGImage
    let canvasMask: CGImage

    /// "Processed region 768×768 of 768×1152"
    var label: String {
        "Processed region \(Int(rect.width))×\(Int(rect.height)) of \(canvas.width)×\(canvas.height)"
    }

    /// The mask's bounding box, read at a small size (0…1, top-left origin).
    struct Box {
        var minX: Double
        var minY: Double
        var maxX: Double
        var maxY: Double
        var touchesTop: Bool
        var touchesBottom: Bool
        var touchesLeft: Bool
        var touchesRight: Bool
    }

    static func box(_ mask: CGImage) -> Box? {
        let longest = max(mask.width, mask.height)
        guard longest > 0 else { return nil }
        let k = min(1.0, 512.0 / Double(longest))
        let w = max(1, Int(Double(mask.width) * k)), h = max(1, Int(Double(mask.height) * k))
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = bytes.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(mask, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h {
            for x in 0..<w where bytes[y * w + x] > 25 {
                if x < x0 { x0 = x }
                if x > x1 { x1 = x }
                if y < y0 { y0 = y }
                if y > y1 { y1 = y }
            }
        }
        guard x1 >= x0, y1 >= y0 else { return nil }
        return Box(minX: Double(x0) / Double(w), minY: Double(y0) / Double(h),
                   maxX: Double(x1 + 1) / Double(w), maxY: Double(y1 + 1) / Double(h),
                   touchesTop: y0 <= 1, touchesBottom: y1 >= h - 2, touchesLeft: x0 <= 1, touchesRight: x1 >= w - 2)
    }

    /// The region to work on, or nil when the whole canvas is needed (all-around extends,
    /// big painted areas, or nothing painted).
    static func find(image: CGImage, mask: CGImage, isExtend: Bool) -> EditRegion? {
        guard let b = box(mask) else { return nil }
        let cw = Double(image.width), ch = Double(image.height)
        guard cw >= 64, ch >= 64 else { return nil }
        var x0 = b.minX * cw, x1 = b.maxX * cw, y0 = b.minY * ch, y1 = b.maxY * ch
        if isExtend {
            let fullWidth = b.touchesLeft && b.touchesRight
            let fullHeight = b.touchesTop && b.touchesBottom
            if fullWidth && !fullHeight && b.touchesTop != b.touchesBottom {
                // Up / Down: the new rows + a band of the picture as context.
                let context = max(256, y1 - y0)
                if b.touchesTop { y1 = min(ch, y1 + context) } else { y0 = max(0, y0 - context) }
                x0 = 0
                x1 = cw
            } else if fullHeight && !fullWidth && b.touchesLeft != b.touchesRight {
                // Left / Right.
                let context = max(256, x1 - x0)
                if b.touchesLeft { x1 = min(cw, x1 + context) } else { x0 = max(0, x0 - context) }
                y0 = 0
                y1 = ch
            } else {
                return nil          // all around / corners: the whole canvas
            }
        } else {
            let padX = max(128, 0.25 * (x1 - x0)), padY = max(128, 0.25 * (y1 - y0))
            x0 = max(0, x0 - padX)
            x1 = min(cw, x1 + padX)
            y0 = max(0, y0 - padY)
            y1 = min(ch, y1 + padY)
        }
        let rect = CGRect(x: floor(x0), y: floor(y0), width: ceil(x1) - floor(x0), height: ceil(y1) - floor(y0)).integral
        // Nearly everything anyway: the whole canvas is simpler and just as fast.
        guard rect.width >= 64, rect.height >= 64, Double(rect.width * rect.height) < 0.85 * cw * ch else { return nil }
        return EditRegion(rect: rect, canvas: image, canvasMask: mask)
    }

    /// The canvas cut to the region.
    func cropImage() -> CGImage? { canvas.cropping(to: rect) }

    /// The mask cut to the same region (the mask may have another pixel size).
    func cropMask() -> CGImage? {
        let sx = CGFloat(canvasMask.width) / CGFloat(canvas.width)
        let sy = CGFloat(canvasMask.height) / CGFloat(canvas.height)
        let r = CGRect(x: rect.minX * sx, y: rect.minY * sy, width: rect.width * sx, height: rect.height * sy).integral
        return canvasMask.cropping(to: r)
    }

    /// The edited region back on the full canvas: scaled to the region's size, blended
    /// through the soft mask onto the original region, then drawn in place.
    func paste(_ result: CGImage) -> CGImage? {
        let w = Int(rect.width), h = Int(rect.height)
        guard let scaled = EditPadding.resample(result, width: w, height: h),
              let original = cropImage(), let mask = cropMask(),
              let blended = MLXImage.composite(generated: scaled, original: original, mask: mask,
                                               feather: max(4, 0.012 * Double(min(w, h)))) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: canvas.width, height: canvas.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        ctx.draw(canvas, in: full)
        // Core Graphics draws from the bottom-left corner.
        let target = CGRect(x: rect.minX, y: CGFloat(canvas.height) - rect.maxY, width: rect.width, height: rect.height)
        ctx.draw(blended, in: target)
        return ctx.makeImage()
    }

    /// Extend: the region at its own resolution (no upscaling to 1 MP; only what's needed),
    /// at least the model's minimum, at most what `plan` allows. Multiples of 64.
    static func extendPlan(region: CGSize, plan: EditSizing.Plan, sdxl: Bool) -> EditSizing.Plan {
        let w = Double(max(1, region.width)), h = Double(max(1, region.height))
        let minShort: Double = sdxl ? 768 : 512
        let maxLong: Double = sdxl ? 1536 : 1024
        var k = 1.0
        if min(w, h) * k < minShort { k = minShort / min(w, h) }
        if max(w, h) * k > maxLong { k = maxLong / max(w, h) }
        let nw = max(Int(minShort) / 64 * 64 / 2, Int((w * k / 64).rounded()) * 64)
        let nh = max(Int(minShort) / 64 * 64 / 2, Int((h * k / 64).rounded()) * 64)
        let planArea = plan.work.0 * plan.work.1
        guard nw * nh < planArea, nw >= 256, nh >= 256 else { return plan }
        return EditSizing.Plan(work: (nw, nh), target: nil, reason: plan.reason)
    }
}

/// Repaint / Extend prompts that match the model's style (same rule as the Prompt helper,
/// Auto → the model's style).
enum EditPrompt {
    /// Words that fight an anime model: never in its negative.
    static let antiAnime: [String] = ["anime", "drawing", "cartoon", "illustration", "manga", "comic", "2d", "sketch",
                                      "painting", "lineart", "cel shading", "drawn"]

    static func isAnime(model: ImportedModel?, prompt: String) -> Bool {
        !PromptHelper.style(model: model, choice: .auto, text: prompt).realistic
    }

    private static func plain(_ tag: String) -> String {
        tag.lowercased()
            .replacingOccurrences(of: "[()\\[\\]{}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: ":[0-9.]+$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The style's negative (anime or realistic) + the person's own words, without
    /// anything that fights an anime model, and without "asian".
    static func negative(user: String, model: ImportedModel?, prompt: String) -> String {
        let style = PromptHelper.style(model: model, choice: .auto, text: prompt)
        let own: [String] = PromptHelper.tags(user).filter { (t: String) -> Bool in
            let p = plain(t)
            if p == "asian" { return false }
            if !style.realistic && (antiAnime.contains(p) || p.contains("anime") || p.contains("drawing")) { return false }
            return true
        }
        let base: String = PromptHelper.tags(style.negative).filter { (t: String) -> Bool in plain(t) != "asian" }
            .joined(separator: ", ")
        return PromptHelper.mergeTags(base, extra: own)
    }

    /// Anime models: the automatic prompt describes an illustration, not a photo.
    static func animeVisible(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "photo of ", with: "", options: .caseInsensitive)
        if t.lowercased() == "a photo" { t = "an illustration" }
        return t
    }

    /// Hidden wording for automatic prompts on anime models (instead of photo words).
    static let animeContinuation = "seamless continuation of the same picture, same style, same lighting, masterpiece, best quality, very aesthetic, absurdres"
}
