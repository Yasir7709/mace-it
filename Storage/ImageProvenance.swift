import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Finds the prompt an image was made with, so Edit / Extend with an empty prompt can
/// reuse it: from the text saved inside our PNG files (it survives saving to Photos),
/// or by matching the picture against the gallery.
enum ImageProvenance {
    static let marker = "Mace it AI"

    /// A1111-style text stored in the PNG ("Description"):
    /// "<prompt>\nNegative prompt: …\nSteps: 25, Sampler: …, CFG scale: 7, Seed: 123, Size: 832x1216, Model: …"
    static func parametersText(_ m: ImageMetadata) -> String {
        var lines = [m.prompt]
        if !m.negativePrompt.isEmpty { lines.append("Negative prompt: " + m.negativePrompt) }
        lines.append("Steps: \(m.steps), Sampler: \(m.sampler.displayName), CFG scale: \(m.cfgScale), Seed: \(m.seed), Size: \(m.width)x\(m.height), Model: \(m.modelName), Made with: \(marker)")
        return lines.joined(separator: "\n")
    }

    /// PNG data with the parameters text embedded (falls back to plain PNG data).
    static func pngData(_ image: CGImage, metadata: ImageMetadata) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return UIImage(cgImage: image).pngData()
        }
        let text = parametersText(metadata)
        let props: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGDescription: text,
                kCGImagePropertyPNGSoftware: marker
            ]
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return UIImage(cgImage: image).pngData() }
        return data as Data
    }

    /// The prompt saved inside an image file's data (ours or A1111-style), if any.
    static func embeddedPrompt(in data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        var texts: [String] = []
        if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            for key in [kCGImagePropertyPNGDescription, kCGImagePropertyPNGComment] {
                if let t = png[key] as? String { texts.append(t) }
            }
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let t = exif[kCGImagePropertyExifUserComment] as? String {
            texts.append(t)
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let t = tiff[kCGImagePropertyTIFFImageDescription] as? String {
            texts.append(t)
        }
        for t in texts {
            // The prompt is everything before "Negative prompt:" / the "Steps:" line.
            guard t.contains("Steps:") || t.contains(marker) else { continue }
            var prompt = t
            for stop in ["\nNegative prompt:", "\nSteps:"] {
                if let r = prompt.range(of: stop) { prompt = String(prompt[..<r.lowerBound]) }
            }
            let cleaned = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    // MARK: Matching against the gallery

    /// 64-bit "average hash" of a picture (8×8 grey): near-identical pictures give
    /// near-identical hashes, even after resizing or re-encoding.
    static func averageHash(_ image: CGImage) -> UInt64? {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side)
        // Draw while the buffer's address is valid (not through a temporary pointer).
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let mean = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        var hash: UInt64 = 0
        for (i, p) in pixels.enumerated() where Int(p) > mean { hash |= (1 << UInt64(i)) }
        return hash
    }

    static func hash(of url: URL) -> UInt64? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 64]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return averageHash(thumb)
    }

    private static var hashCache: [URL: UInt64] = [:]
    private static let cacheLock = NSLock()

    /// The gallery image that looks the same (same shape, hash within 4 bits), if any.
    static func matchingPrompt(for image: CGImage, candidates: [(url: URL, ratio: Double, prompt: String)]) -> String? {
        guard let target = averageHash(image) else { return nil }
        let ratio = Double(image.width) / Double(max(1, image.height))
        var best: (Int, String)? = nil
        for c in candidates where abs(c.ratio - ratio) < 0.03 {
            cacheLock.lock()
            var h = hashCache[c.url]
            cacheLock.unlock()
            if h == nil {
                h = hash(of: c.url)
                if let value = h {
                    cacheLock.lock(); hashCache[c.url] = value; cacheLock.unlock()
                }
            }
            guard let value = h else { continue }
            let distance = (value ^ target).nonzeroBitCount
            if distance <= 4 && (best == nil || distance < best!.0) { best = (distance, c.prompt) }
            if distance == 0 { break }
        }
        return best?.1
    }
}
