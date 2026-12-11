import SwiftUI
import UIKit
import CoreImage

/// Extend Picture (outpainting): make the canvas bigger and let an MLX model paint only
/// the new area. The original stays unchanged except a soft ~56 px blend at its edge.
struct ExtendEditor: View {
    enum Mode: String, CaseIterable, Identifiable {
        case directions = "Directions"
        case ratio = "Aspect ratio"
        var id: String { rawValue }
    }
    enum Place: String, CaseIterable, Identifiable {
        case start, middle, end
        var id: String { rawValue }
    }

    let image: UIImage
    /// canvas, mask (white = new area), generation width, height
    let onApply: (UIImage, UIImage, Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var editing: EditingModels = EditingModels.shared

    @State private var mode: Mode = .directions
    @State private var up = false
    @State private var down = true
    @State private var left = false
    @State private var right = false
    @State private var amount: Double = 0.5
    @State private var ratio: AspectRatio = .portrait2x3
    @State private var place: Place = .start

    /// Extra space as fractions of the original size: (top, bottom, left, right).
    private var extra: (CGFloat, CGFloat, CGFloat, CGFloat) {
        let w = image.size.width, h = image.size.height
        switch mode {
        case .directions:
            let a = CGFloat(amount)
            return (up ? a : 0, down ? a : 0, left ? a : 0, right ? a : 0)
        case .ratio:
            let target = CGFloat(ratio.size.width) / CGFloat(ratio.size.height)
            let current = w / h
            if target < current {
                // Taller: add height.
                let newH = w / target
                let add = max(0, (newH - h) / h)
                switch place {
                case .start: return (0, add, 0, 0)
                case .middle: return (add / 2, add / 2, 0, 0)
                case .end: return (add, 0, 0, 0)
                }
            } else {
                // Wider: add width.
                let newW = h * target
                let add = max(0, (newW - w) / w)
                switch place {
                case .start: return (0, 0, 0, add)
                case .middle: return (0, 0, add / 2, add / 2)
                case .end: return (0, 0, add, 0)
                }
            }
        }
    }

    private var canvasSize: CGSize {
        let e = extra
        return CGSize(width: image.size.width * (1 + e.2 + e.3), height: image.size.height * (1 + e.0 + e.1))
    }

    private var hasExtension: Bool {
        let e = extra
        return e.0 + e.1 + e.2 + e.3 > 0.01
    }

    /// Generation size: the whole canvas at the model's working size (EditSizing).
    private var generationSize: (Int, Int) {
        EditSizing.size(forPhoto: canvasPixels, model: models.selectedModel, lowMemory: EditSizing.lowMemory)
    }

    /// The canvas in pixels (the original's real pixels + the new area).
    private var canvasPixels: CGSize {
        let c = canvasSize
        return CGSize(width: c.width * image.scale, height: c.height * image.scale)
    }

    /// "Original 768×1344 → made at 704×1408 → upscaled to 768×1536"
    private var sizePlanText: String {
        EditSizing.label(original: originalPixels,
                         plan: EditSizing.plan(forPhoto: canvasPixels, model: models.selectedModel,
                                               lowMemory: EditSizing.lowMemory, extraBytes: 0))
    }

    private var originalPixels: CGSize {
        CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Extend picture") { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    preview
                        .frame(height: 280)
                        .frame(maxWidth: .infinity)

                    ThemedSegmented(options: Mode.allCases.map { (m: Mode) -> (title: String, value: Mode) in (title: m.rawValue, value: m) },
                                    selection: $mode)

                    if mode == .directions {
                        HStack(spacing: 8) {
                            directionToggle("Up", "arrow.up", $up)
                            directionToggle("Down", "arrow.down", $down)
                            directionToggle("Left", "arrow.left", $left)
                            directionToggle("Right", "arrow.right", $right)
                        }
                        AppTextButton(title: "All around", systemImage: "arrow.up.left.and.arrow.down.right") {
                            up = true; down = true; left = true; right = true
                        }
                        ThemedSegmented(options: [(title: "25%", value: 0.25), (title: "50%", value: 0.5), (title: "100%", value: 1.0)],
                                        selection: $amount)
                    } else {
                        ThemedSegmented(options: AspectRatio.allCases.map { (r: AspectRatio) -> (title: String, value: AspectRatio) in (title: r.rawValue, value: r) },
                                        selection: $ratio)
                        ThemedSegmented(options: [(title: placeLabel(.start), value: Place.start), (title: "Middle", value: Place.middle),
                                                  (title: placeLabel(.end), value: Place.end)],
                                        selection: $place)
                    }

                    ExtendQualityRow()
                    if editing.installed {
                        HStack(spacing: 8) {
                            Text("Engine")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.textSecondary)
                            EditEngineChip()
                            Spacer(minLength: 0)
                        }
                    }
                    Text(sizePlanText + ". Leave the prompt empty for an automatic one, or describe the full scene.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)

                    Button {
                        apply()
                    } label: {
                        Text(hasExtension ? "Use this canvas" : "Choose where to extend")
                            .font(Theme.bodyMedium)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Capsule().fill(Theme.accentGradient).opacity(hasExtension ? 0.9 : 0.3))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!hasExtension)
                }
                .padding(16)
            }
        }
        .background(Theme.background.opacity(0.4).ignoresSafeArea())
    }

    private func placeLabel(_ p: Place) -> String {
        let taller = CGFloat(ratio.size.width) / CGFloat(ratio.size.height) < image.size.width / image.size.height
        switch p {
        case .start: return taller ? "Top" : "Left"
        case .end: return taller ? "Bottom" : "Right"
        case .middle: return "Middle"
        }
    }

    private func directionToggle(_ title: String, _ symbol: String, _ value: Binding<Bool>) -> some View {
        Button {
            Haptics.light()
            value.wrappedValue.toggle()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                if value.wrappedValue {
                    RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.accentGradient).opacity(0.85)
                } else {
                    RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.fillStrong)
                }
            }
        }
        .buttonStyle(PressableStyle())
    }

    /// The bigger canvas with the original placed inside.
    private var preview: some View {
        GeometryReader { geo in
            let c = canvasSize
            let scale = min(geo.size.width / c.width, geo.size.height / c.height)
            let cw = c.width * scale, ch = c.height * scale
            let e = extra
            let ox = image.size.width * e.2 * scale
            let oy = image.size.height * e.0 * scale
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.fillStrong)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .foregroundStyle(Theme.accent))
                    .frame(width: cw, height: ch)
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * scale, height: image.size.height * scale)
                    .offset(x: ox, y: oy)
            }
            .frame(width: cw, height: ch)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .animation(appSpring, value: cw)
            .animation(appSpring, value: ch)
        }
    }

    private func apply() {
        guard hasExtension, let result = ExtendCanvas.make(image: image, extra: extra) else { return }
        let g = generationSize
        Haptics.light()
        onApply(result.canvas, result.mask, g.0, g.1)
        dismiss()
    }
}

/// Builds the enlarged canvas (new area = blurred, stretched edges + light noise) and
/// the mask (white = new area, reaching ~56 px into the original with a soft edge).
enum ExtendCanvas {
    static func make(image: UIImage, extra: (CGFloat, CGFloat, CGFloat, CGFloat)) -> (canvas: UIImage, mask: UIImage)? {
        guard let cg = image.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // Keep the canvas a sensible size (it is scaled to the generation size later).
        var cw = w * (1 + extra.2 + extra.3), ch = h * (1 + extra.0 + extra.1)
        let limit: CGFloat = 1536
        let down = min(1, limit / max(cw, ch))
        cw = (cw * down).rounded(); ch = (ch * down).rounded()
        let originRect = CGRect(x: w * extra.2 * down, y: h * extra.0 * down, width: w * down, height: h * down)
        let full = CGRect(x: 0, y: 0, width: cw, height: ch)

        // Background: the nearest edge pixels of the photo continued outwards (clamped),
        // then blurred, so colours and lighting carry on naturally into the new area.
        // (Core Image's origin is bottom-left, so the photo's y is flipped.)
        let ci = CIImage(cgImage: cg)
        let placed = ci.transformed(by: CGAffineTransform(scaleX: down, y: down))
            .transformed(by: CGAffineTransform(translationX: originRect.minX, y: ch - originRect.maxY))
        let blurred = placed.clampedToExtent().applyingGaussianBlur(sigma: Double(max(cw, ch)) / 40).cropped(to: full)
        let context = CIContext(options: nil)
        guard let bg = context.createCGImage(blurred, from: full) else { return nil }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: cw, height: ch)
        var rng = SystemRandomNumberGenerator()
        let canvas = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIImage(cgImage: bg).draw(in: full)
            // Light noise in the new area helps the model invent detail.
            let g = ctx.cgContext
            for _ in 0..<Int(cw * ch / 900) {
                let x = CGFloat(Int.random(in: 0..<Int(cw), using: &rng))
                let y = CGFloat(Int.random(in: 0..<Int(ch), using: &rng))
                if originRect.contains(CGPoint(x: x, y: y)) { continue }
                let v = CGFloat.random(in: 0...1, using: &rng)
                g.setFillColor(UIColor(white: v, alpha: 0.16).cgColor)
                g.fill(CGRect(x: x, y: y, width: 3, height: 3))
            }
            image.draw(in: originRect)
        }

        // Mask: white = paint (new area + ~56 px of the generated image into the
        // original), soft edge. Measured at the generation size (longest side ~768).
        let overlap: CGFloat = 56 * max(cw, ch) / 768
        let keep = originRect.insetBy(dx: overlap, dy: overlap)
        let sharpMask = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fill(full)
            UIColor.black.setFill()
            // Edges of the original that touch the canvas border stay untouched (no new area there).
            var k = keep
            if originRect.minX <= 0.5 { k.origin.x = 0; k.size.width += overlap }
            if originRect.minY <= 0.5 { k.origin.y = 0; k.size.height += overlap }
            if originRect.maxX >= cw - 0.5 { k.size.width = cw - k.origin.x }
            if originRect.maxY >= ch - 0.5 { k.size.height = ch - k.origin.y }
            ctx.cgContext.fill(k)
        }
        guard let maskCG = sharpMask.cgImage else { return nil }
        let soft = CIImage(cgImage: maskCG).clampedToExtent().applyingGaussianBlur(sigma: Double(overlap) / 2).cropped(to: full)
        guard let softCG = context.createCGImage(soft, from: full) else { return nil }
        return (canvas, UIImage(cgImage: softCG))
    }
}

/// "Extend quality" with a speed LoRA: Fast (CFG 1 · 8 steps, default) or Best (CFG 1.5 ·
/// 10 steps, about 2× slower).
struct ExtendQualityRow: View {
    @State private var quality: ExtendQuality = ExtendQuality.current

    private var binding: Binding<ExtendQuality> {
        Binding(get: { quality }, set: { (q: ExtendQuality) in
            Haptics.light()
            quality = q
            ExtendQuality.current = q
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Extend quality")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                ThemedSegmented(options: [(title: "Fast", value: ExtendQuality.fast), (title: "Best", value: ExtendQuality.best)],
                                selection: binding, width: 160)
                Spacer(minLength: 0)
            }
            if quality == .best {
                Text("About 2× slower (CFG 1.5 · 10 steps with a speed LoRA)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}
