import CoreGraphics
import Foundation
import CoreImage

/// Fits a Repaint / Extend canvas to the model's working shape by padding (never by
/// stretching). The padding is filled with the picture stretched behind it and is marked
/// white in the mask, so it gets painted too.
enum EditPadding {
    static func pad(image: CGImage, mask: CGImage, width: Int, height: Int) -> (image: CGImage, mask: CGImage)? {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0, width > 0, height > 0 else { return nil }
        let target = CGFloat(width) / CGFloat(height)
        let current = iw / ih
        guard abs(target - current) / target > 0.02 else { return nil }
        var cw = iw, ch = ih
        if target > current { cw = (ih * target).rounded() } else { ch = (iw / target).rounded() }
        let rect = CGRect(x: ((cw - iw) / 2).rounded(), y: ((ch - ih) / 2).rounded(), width: iw, height: ih)
        let full = CGRect(x: 0, y: 0, width: cw, height: ch)
        let rgb = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: Int(cw), height: Int(ch), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: full)          // background: the picture stretched (gets repainted)
        ctx.draw(image, in: rect)          // the picture itself, unchanged
        let gray = CGColorSpaceCreateDeviceGray()
        guard let m = CGContext(data: nil, width: Int(cw), height: Int(ch), bitsPerComponent: 8, bytesPerRow: 0,
                                space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        m.setFillColor(gray: 1, alpha: 1)
        m.fill(full)
        m.setFillColor(gray: 0, alpha: 1)
        m.fill(rect)                       // keep the picture unless the mask says otherwise
        m.interpolationQuality = .high
        m.draw(mask, in: rect)
        guard let outImage = ctx.makeImage(), let outMask = m.makeImage() else { return nil }
        return (outImage, outMask)
    }
}

/// Extend settings shared by the app and the engines.
enum ExtendTuning {
    /// The new area keeps a little of its edge-continued fill (colours, light).
    static var strength: Double { RulesStore.shared.double("num.extend.strength") }
}

extension ExtendTuning {
    /// Without a speed LoRA, Extend needs at least this many steps.
    static var minimumSteps: Int { RulesStore.shared.int("num.extend.minimumSteps") }

    /// With a speed LoRA: its own step count; otherwise at least `minimumSteps`.
    static func steps(_ steps: Int, speedLoRA: Bool) -> Int {
        speedLoRA ? steps : max(minimumSteps, steps)
    }
}

extension EditPadding {
    /// High-quality (Lanczos) resample to exactly width × height.
    static func resample(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, image.width > 0, image.height > 0 else { return nil }
        if image.width == width && image.height == height { return image }
        let ci = CIImage(cgImage: image)
        let scale = CGFloat(height) / CGFloat(image.height)
        let aspect = (CGFloat(width) / CGFloat(image.width)) / scale
        guard let f = CIFilter(name: "CILanczosScaleTransform") else { return nil }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(scale, forKey: kCIInputScaleKey)
        f.setValue(aspect, forKey: kCIInputAspectRatioKey)
        guard let out = f.outputImage else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        return CIContext(options: nil).createCGImage(out.cropped(to: rect), from: rect)
    }
}
