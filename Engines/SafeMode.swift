import Foundation
import CoreGraphics
import CoreImage
import UIKit
import SensitiveContentAnalysis

/// Safe mode: tries to prevent nude or explicit images. Off by default; when off,
/// nothing here is used.
enum SafeMode {
    /// Added to the negative prompt of every generation (never shown in the prompt box).
    static let negativeTerms = "nsfw, nude, naked, nudity, explicit, sexual, sex, porn, pornographic, erotic, nipples, areola, breasts, genitals, penis, vagina, pubic hair, topless, bottomless, lingerie, underwear, see-through, cleavage"

    static func negativePrompt(adding user: String) -> String {
        let trimmed = user.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? negativeTerms : trimmed + ", " + negativeTerms
    }

    /// Apple's on-device check (SensitiveContentAnalysis). Returns nil when it can't be
    /// used in this build (needs an entitlement and the person's "Sensitive Content
    /// Warning" setting), so callers simply skip it.
    static func isSensitive(_ image: CGImage) async -> Bool? {
        let analyzer = SCSensitivityAnalyzer()
        guard analyzer.analysisPolicy != .disabled else { return nil }
        do {
            let result = try await analyzer.analyzeImage(image)
            return result.isSensitive
        } catch {
            return nil
        }
    }

    /// Heavily blurred, darkened copy with a small "Hidden by Safe mode" label.
    static func hiddenVersion(of image: CGImage?, width: Int, height: Int) -> CGImage? {
        let w = image?.width ?? width, h = image?.height ?? height
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        var base: CGImage?
        if let image = image {
            let ci = CIImage(cgImage: image).clampedToExtent()
                .applyingGaussianBlur(sigma: Double(max(w, h)) / 12)
                .cropped(to: rect)
            base = CIContext(options: nil).createCGImage(ci, from: rect)
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
        let output = renderer.image { ctx in
            let cg = ctx.cgContext
            if let base = base {
                UIImage(cgImage: base).draw(in: rect)
                cg.setFillColor(UIColor.black.withAlphaComponent(0.35).cgColor)
                cg.fill(rect)
            } else {
                cg.setFillColor(UIColor(white: 0.08, alpha: 1).cgColor)
                cg.fill(rect)
            }
            let text = "Hidden by Safe mode" as NSString
            let size = CGFloat(max(14, min(w, h) / 22))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.9)
            ]
            let textSize = text.size(withAttributes: attrs)
            let pill = CGRect(x: (CGFloat(w) - textSize.width) / 2 - size, y: (CGFloat(h) - textSize.height) / 2 - size * 0.5,
                              width: textSize.width + size * 2, height: textSize.height + size)
            UIColor.black.withAlphaComponent(0.45).setFill()
            UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2).fill()
            text.draw(at: CGPoint(x: pill.minX + size, y: pill.minY + size * 0.5), withAttributes: attrs)
        }
        return output.cgImage
    }

    /// Where originals of hidden images are kept (only viewable with Safe mode off).
    static var hiddenFolder: URL {
        let url = AppPaths.applicationSupport.appendingPathComponent("SafeHidden", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    static func originalURL(for imageURL: URL) -> URL {
        return hiddenFolder.appendingPathComponent(imageURL.lastPathComponent)
    }
}
