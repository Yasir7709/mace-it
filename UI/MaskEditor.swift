import SwiftUI
import UIKit

/// Full-screen editor to paint the area of the attached photo that should change.
/// Strokes are stored in image coordinates (0…1), drawn as a semi-transparent red
/// overlay, and rendered to a white-on-black mask at the photo's pixel size.
struct MaskEditor: View {
    struct Stroke: Equatable {
        var points: [CGPoint]      // normalised 0…1 in image space
        var width: CGFloat         // relative to the image's shorter side
        var erase: Bool
    }

    let image: UIImage
    let initialStrokes: [Stroke]
    let onDone: (_ mask: UIImage?, _ strokes: [Stroke]) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var strokes: [Stroke] = []
    @State private var current: Stroke?
    @State private var brush: CGFloat = 0.06
    @State private var erasing = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { geo in
                let frame = fittedRect(in: geo.size)
                ZStack(alignment: .topLeading) {
                    Color.black
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                    Canvas { context, _ in
                        // One see-through layer: overlapping strokes keep the same red.
                        context.opacity = 0.5
                        context.drawLayer { layer in
                            for stroke in strokes + (current.map { [$0] } ?? []) {
                                draw(stroke, in: &layer, frame: frame)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let p = normalised(value.location, frame: frame)
                            if current == nil {
                                current = Stroke(points: [p], width: brush, erase: erasing)
                            } else {
                                current?.points.append(p)
                            }
                        }
                        .onEnded { _ in
                            if let stroke = current { strokes.append(stroke) }
                            current = nil
                        }
                )
            }
            controls
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear { strokes = initialStrokes }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .foregroundStyle(.white)
            Spacer()
            Text("Paint the area to change")
                .font(.headline)
                .foregroundStyle(.white)
            Spacer()
            Button("Done") {
                onDone(strokes.contains { !$0.erase } ? renderMask() : nil, strokes)
                dismiss()
            }
            .fontWeight(.semibold)
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.white.opacity(0.7))
                Slider(value: $brush, in: 0.015...0.2)
                    .tint(Theme.accent)
                Image(systemName: "circle.fill").font(.system(size: 20)).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 10) {
                toolButton("Brush", "paintbrush.pointed", selected: !erasing) { erasing = false }
                toolButton("Eraser", "eraser", selected: erasing) { erasing = true }
                toolButton("Undo", "arrow.uturn.backward", selected: false) {
                    if !strokes.isEmpty { strokes.removeLast() }
                }
                .disabled(strokes.isEmpty)
                toolButton("Clear", "trash", selected: false) { strokes.removeAll() }
                    .disabled(strokes.isEmpty)
            }
            Text("Only the red area changes. Strength applies to the painted area.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(16)
        .background(.ultraThinMaterial)
    }

    private func toolButton(_ title: String, _ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .light))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(selected ? Color.black : Color.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.white : Color.white.opacity(0.1)))
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: Geometry

    private func fittedRect(in size: CGSize) -> CGRect {
        let iw = max(1, image.size.width), ih = max(1, image.size.height)
        let scale = min(size.width / iw, size.height / ih)
        let w = iw * scale, h = ih * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func normalised(_ p: CGPoint, frame: CGRect) -> CGPoint {
        return CGPoint(x: min(1, max(0, (p.x - frame.minX) / frame.width)),
                       y: min(1, max(0, (p.y - frame.minY) / frame.height)))
    }

    private func path(_ stroke: Stroke, size: CGSize, origin: CGPoint) -> Path {
        var path = Path()
        guard let first = stroke.points.first else { return path }
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * size.width, y: origin.y + p.y * size.height) }
        path.move(to: pt(first))
        if stroke.points.count == 1 {
            path.addLine(to: CGPoint(x: pt(first).x + 0.1, y: pt(first).y))
        } else {
            for p in stroke.points.dropFirst() { path.addLine(to: pt(p)) }
        }
        return path
    }

    private func draw(_ stroke: Stroke, in layer: inout GraphicsContext, frame: CGRect) {
        let width = stroke.width * min(frame.width, frame.height)
        let p = path(stroke, size: frame.size, origin: frame.origin)
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        if stroke.erase {
            layer.blendMode = .clear
            layer.stroke(p, with: .color(.black), style: style)
            layer.blendMode = .normal
        } else {
            layer.stroke(p, with: .color(Color.red), style: style)
        }
    }

    /// White = change, black = keep; same pixel size as the photo.
    private func renderMask() -> UIImage {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                cg.setStrokeColor(stroke.erase ? UIColor.black.cgColor : UIColor.white.cgColor)
                cg.setLineWidth(stroke.width * min(size.width, size.height))
                cg.beginPath()
                cg.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                if stroke.points.count == 1 {
                    cg.addLine(to: CGPoint(x: first.x * size.width + 0.1, y: first.y * size.height))
                } else {
                    for p in stroke.points.dropFirst() {
                        cg.addLine(to: CGPoint(x: p.x * size.width, y: p.y * size.height))
                    }
                }
                cg.strokePath()
            }
        }
    }
}
