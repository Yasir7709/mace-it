import SwiftUI
import UIKit

// MARK: - Shared pieces

/// Toast that can carry a button ("Upscaled 4x · Saved   View").
struct AppToastView: View {
    let text: String
    @EnvironmentObject private var app: AppState

    var body: some View {
        if let title = app.toastActionTitle {
            HStack(spacing: 12) {
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                Button(title) { app.runToastAction() }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(Color.white))
                    .buttonStyle(.plain)
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        } else {
            ToastView(text: text)
        }
    }
}

/// Glossy dark glass: material, soft top highlight, 1pt light border and a soft shadow.
/// (Xcode 16.4 has no Liquid Glass API, so this is built from standard pieces.)
struct GlassPanel: ViewModifier {
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return content
            .background(.ultraThinMaterial, in: shape)
            .background(shape.fill(Color.black.opacity(0.25)))
            .overlay(
                shape.fill(LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.0)],
                                          startPoint: .top, endPoint: .center))
                    .allowsHitTesting(false)
            )
            .overlay(shape.stroke(Color.white.opacity(0.15), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 8)
    }
}

/// Circular progress ring with the percentage in the middle.
struct UpscaleRing: View {
    let fraction: Double
    var size: CGFloat = 54
    var lineWidth: CGFloat = 4

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.02, min(1, fraction))))
                .stroke(UpscalerCard.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: fraction)
            Text("\(Int((fraction * 100).rounded()))%")
                .font(.system(size: size * 0.24, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.white)
        }
        .frame(width: size, height: size)
        .background(Circle().fill(Color.black.opacity(0.35)))
    }
}

/// Small "4x" badge.
struct UpscaleFactorBadge: View {
    let factor: Int

    var body: some View {
        Text("\(factor)x")
            .font(.system(size: 11, weight: .heavy))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Color.black)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(UpscalerCard.tint))
    }
}

/// Round stop button, same as generation.
struct UpscaleStopButton: View {
    var size: CGFloat = 30
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "stop.fill")
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(Color.black)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop upscaling")
    }
}

/// The live picture: blurred original filling in sharp tile by tile.
struct UpscalePreviewImage: View {
    let preview: UIImage?

    var body: some View {
        if let p = preview {
            Image(uiImage: p)
                .resizable()
                .interpolation(.medium)
                .scaledToFill()
        } else {
            LinearGradient(colors: [Color(white: 0.12), Color(white: 0.06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// MARK: - Feed & Gallery placeholders

/// Feed card for the NEW image being upscaled (looks like a generating image).
struct UpscaleProgressCard: View {
    let status: UpscaleStatus
    let onStop: () -> Void

    var body: some View {
        let ratio = CGFloat(max(1, status.width)) / CGFloat(max(1, status.height))
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay(UpscalePreviewImage(preview: status.preview))
            .overlay { UpscaleRing(fraction: status.fraction) }
            .overlay(alignment: .topLeading) { UpscaleFactorBadge(factor: status.factor).padding(10) }
            .overlay(alignment: .topTrailing) { UpscaleStopButton(action: onStop).padding(8) }
            .overlay(alignment: .bottomLeading) { UpscaleCardCaption(status: status) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

struct UpscaleCardCaption: View {
    let status: UpscaleStatus

    private var stepText: String {
        status.total == 0 ? "Preparing upscaler…" : "Upscaling… \(min(status.done, status.total))/\(status.total) tiles"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(stepText)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            TimelineView(.periodic(from: Date(), by: 0.5)) { (context: TimelineViewDefaultContext) in
                Text(formatElapsed(context.date.timeIntervalSince(status.startedAt)))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .opacity(0.8)
            }
            Text("\(status.modelName) · \(status.width)×\(status.height)")
                .font(.system(size: 10))
                .opacity(0.7)
                .lineLimit(1)
        }
        .foregroundStyle(Color.white)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.75)],
                                   startPoint: .top, endPoint: .bottom))
    }
}

/// Imagine feed: a small "Upscale 4x" bubble and the card (two columns like generation).
struct UpscaleFeedSection: View {
    let status: UpscaleStatus
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            UpscaleBubble(text: "Upscale \(status.factor)x · \(status.modelName)")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .top),
                                GridItem(.flexible(), spacing: 8, alignment: .top)], spacing: 8) {
                UpscaleProgressCard(status: status, onStop: onStop)
            }
        }
    }
}

struct UpscaleBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 40)
            Label(text, systemImage: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 14))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

/// A waiting upscale in the feed ("Queued · #2"), same look as a queued generation.
struct QueuedUpscaleSection: View {
    let request: UpscaleRequest
    let position: Int
    let paused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            UpscaleBubble(text: "Upscale \(request.factor)x · \(request.upscaler.displayName)")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .top),
                                GridItem(.flexible(), spacing: 8, alignment: .top)], spacing: 8) {
                QueuedUpscaleCard(request: request, position: position, paused: paused)
            }
        }
    }
}

struct QueuedUpscaleCard: View {
    let request: UpscaleRequest
    let position: Int
    let paused: Bool
    var compact: Bool = false

    var body: some View {
        let t = request.target
        let ratio: CGFloat = compact ? 1 : CGFloat(max(1, t.width)) / CGFloat(max(1, t.height))
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(Color(white: 0.09))
            .overlay(alignment: .topLeading) { UpscaleFactorBadge(factor: request.factor).padding(compact ? 5 : 10) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(paused ? "Paused" : "Queued · #\(position)")
                        .font(.system(size: compact ? 11 : 13, weight: .semibold))
                    if !compact {
                        Text("\(t.width)×\(t.height)")
                            .font(.system(size: 10))
                            .opacity(0.7)
                    }
                }
                .foregroundStyle(Color.white)
                .padding(compact ? 6 : 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: compact ? 6 : 22, style: .continuous)
                .stroke(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

/// Gallery grid cell (square) for the NEW image being upscaled.
struct UpscaleGalleryCell: View {
    let status: UpscaleStatus
    let onStop: () -> Void

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay(UpscalePreviewImage(preview: status.preview))
            .overlay { UpscaleRing(fraction: status.fraction, size: 40, lineWidth: 3) }
            .overlay(alignment: .topLeading) { UpscaleFactorBadge(factor: status.factor).padding(5) }
            .overlay(alignment: .topTrailing) { UpscaleStopButton(size: 24, action: onStop).padding(5) }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Upscale popover (viewer)

/// Small glass popover above the Upscale button: 2x / 4x with the output size, and
/// a chip to pick the upscaler (only installed ones; the choice is remembered).
struct UpscalePopover: View {
    let sourceWidth: Int
    let sourceHeight: Int
    let upscalers: [ImportedUpscaler]
    let selectedID: UUID?
    let onSelectUpscaler: (ImportedUpscaler) -> Void
    let onPick: (Int) -> Void

    var body: some View {
        VStack(spacing: 10) {
            if PCLink.shared.canUpscale {
                ServerUpscaleOptions()
            }
            HStack(spacing: 8) {
                UpscaleFactorButton(factor: 2, size: sizeText(2), action: { onPick(2) })
                UpscaleFactorButton(factor: 4, size: sizeText(4), action: { onPick(4) })
            }
            if PCLink.shared.canUpscale {
                EmptyView()
            } else if upscalers.count > 1 {
                UpscalerChipRow(upscalers: upscalers, selectedID: selectedID, onSelect: onSelectUpscaler)
            } else if let only = upscalers.first {
                Text(UpscalePopover.label(for: only))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(10)
        .frame(width: 236)
        .modifier(GlassPanel(cornerRadius: 22))
    }

    private func sizeText(_ factor: Int) -> String {
        let t = UpscaleRunner.targetSize(width: sourceWidth, height: sourceHeight, factor: factor)
        return t.capped ? "\(t.width)×\(t.height) max" : "\(t.width)×\(t.height)"
    }

    /// "Realistic" / "Anime" for the built-in ones, otherwise the name.
    static func label(for upscaler: ImportedUpscaler) -> String {
        let n = (upscaler.name + " " + upscaler.displayName).lowercased()
        if n.contains("anime") { return "Anime" }
        if n.contains("x4plus") || n.contains("x2plus") || n.contains("realesrgan") || n.contains("real-esrgan") { return "Realistic" }
        return upscaler.displayName
    }
}

struct UpscaleFactorButton: View {
    let factor: Int
    let size: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(factor)x")
                    .font(.system(size: 18, weight: .bold))
                Text(size)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .opacity(0.7)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(Capsule().fill(Color.white.opacity(0.12)))
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Upscale \(factor)x, \(size)")
    }
}

struct UpscalerChipRow: View {
    let upscalers: [ImportedUpscaler]
    let selectedID: UUID?
    let onSelect: (ImportedUpscaler) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(upscalers) { (up: ImportedUpscaler) in
                UpscalerChip(title: UpscalePopover.label(for: up), selected: up.id == selectedID) {
                    onSelect(up)
                }
            }
        }
    }
}

struct UpscalerChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.08)))
                .foregroundStyle(selected ? Color.black : Theme.textPrimary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Floating preview (viewer)

/// Picture-in-picture card (about 25% wide) showing the upscale filling in. Drag it to
/// another corner, or fling it off the side to collapse it into a small pill.
struct UpscaleFloatingPreview: View {
    let status: UpscaleStatus?
    let done: UpscaleDone?
    let bottomInset: CGFloat
    let onOpen: (GalleryItem) -> Void
    let onStop: () -> Void
    let onTapWhileRunning: () -> Void

    enum Corner { case topLeading, topTrailing, bottomLeading, bottomTrailing }

    @State private var corner: Corner = .bottomTrailing
    @State private var drag: CGSize = .zero
    @State private var collapsed = false

    var body: some View {
        GeometryReader { (geo: GeometryProxy) in
            content(in: geo.size)
        }
    }

    private var aspect: CGFloat {
        if let s = status { return CGFloat(max(1, s.height)) / CGFloat(max(1, s.width)) }
        if let d = done { return CGFloat(max(1, d.item.metadata.height)) / CGFloat(max(1, d.item.metadata.width)) }
        return 1
    }

    @ViewBuilder
    private func content(in size: CGSize) -> some View {
        let w: CGFloat = max(90, size.width * 0.25)
        let h: CGFloat = min(w * 1.6, max(w * 0.6, w * aspect))
        if collapsed {
            UpscaleCollapsedPill(status: status, done: done) {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { collapsed = false }
            }
            .position(x: size.width - 90, y: size.height - bottomInset - 18)
            .transition(.scale.combined(with: .opacity))
        } else {
            UpscaleFloatingCard(status: status, done: done, onStop: onStop)
                .frame(width: w, height: h)
                .position(point(for: corner, card: CGSize(width: w, height: h), in: size))
                .offset(drag)
                .gesture(dragGesture(card: CGSize(width: w, height: h), in: size))
                .onTapGesture { tapped() }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
    }

    private func tapped() {
        if let d = done { onOpen(d.item) } else { onTapWhileRunning() }
    }

    private func point(for corner: Corner, card: CGSize, in size: CGSize) -> CGPoint {
        let margin: CGFloat = 14
        let left: CGFloat = margin + card.width / 2
        let right: CGFloat = size.width - margin - card.width / 2
        let top: CGFloat = 70 + card.height / 2
        let bottom: CGFloat = size.height - bottomInset - card.height / 2
        switch corner {
        case .topLeading: return CGPoint(x: left, y: top)
        case .topTrailing: return CGPoint(x: right, y: top)
        case .bottomLeading: return CGPoint(x: left, y: bottom)
        case .bottomTrailing: return CGPoint(x: right, y: bottom)
        }
    }

    private func dragGesture(card: CGSize, in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { (value: DragGesture.Value) in drag = value.translation }
            .onEnded { (value: DragGesture.Value) in
                let start = point(for: corner, card: card, in: size)
                let end = CGPoint(x: start.x + value.predictedEndTranslation.width,
                                  y: start.y + value.predictedEndTranslation.height)
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                    drag = .zero
                    if end.x < -card.width * 0.2 || end.x > size.width + card.width * 0.2 {
                        collapsed = true            // flung off the side: hide as a pill
                    } else {
                        let isLeft: Bool = end.x < size.width / 2
                        let isTop: Bool = end.y < size.height / 2
                        corner = isTop ? (isLeft ? .topLeading : .topTrailing) : (isLeft ? .bottomLeading : .bottomTrailing)
                    }
                }
            }
    }
}

struct UpscaleFloatingCard: View {
    let status: UpscaleStatus?
    let done: UpscaleDone?
    let onStop: () -> Void

    var body: some View {
        ZStack {
            picture
            if let s = status {
                UpscaleRing(fraction: s.fraction, size: 44, lineWidth: 3)
            } else if done != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.white, UpscalerCard.tint)
            }
        }
        .overlay(alignment: .topLeading) {
            UpscaleFactorBadge(factor: status?.factor ?? done?.factor ?? 2).padding(6)
        }
        .overlay(alignment: .topTrailing) {
            if status != nil { UpscaleStopButton(size: 22, action: onStop).padding(5) }
        }
        .overlay(alignment: .bottom) {
            if done != nil {
                Text("View")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.55))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .modifier(GlassPanel(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var picture: some View {
        if let s = status {
            UpscalePreviewImage(preview: s.preview)
        } else if let d = done {
            ThumbnailView(url: d.item.imageURL, maxPixel: 360)
        } else {
            Color(white: 0.1)
        }
    }
}

/// "Upscaling 4x · 33%" (tap to bring the preview back).
struct UpscaleCollapsedPill: View {
    let status: UpscaleStatus?
    let done: UpscaleDone?
    let onTap: () -> Void

    private var text: String {
        if let s = status { return "Upscaling \(s.factor)x · \(s.percent)%" }
        if let d = done { return "Upscaled \(d.factor)x · View" }
        return "Upscale"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
                Text(text)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .modifier(GlassPanel(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

/// Upscale on the server: which upscale model (default RealESRGAN_x4plus) and
/// "Upscale + refine" (SDXL img2img 0.3, default off).
struct ServerUpscaleOptions: View {
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var refine: Bool = PCLink.upscaleRefine

    private var items: [ThemedMenuItem] {
        let current: String? = pc.effectiveUpscaler
        return pc.lists.upscalers.map { (name: String) -> ThemedMenuItem in
            ThemedMenuItem(title: PCLink.displayName(name), subtitle: "×\(ComfyWorkflow.modelScale(name)) model",
                           selected: name == current, action: { pc.upscaler = name })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: pc.icon).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Text("On " + pc.serverName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                ThemedMenu(items: items, title: "Upscale model", width: 260) {
                    ThemedMenuLabel(text: pc.effectiveUpscaler.map { PCLink.displayName($0) } ?? "Model")
                }
            }
            HStack(spacing: 6) {
                Text("Upscale + refine")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                Toggle("", isOn: $refine)
                    .labelsHidden()
                    .tint(Theme.accent)
                    .scaleEffect(0.75)
                    .frame(width: 40)
            }
            .onChange(of: refine) { (_: Bool, on: Bool) in PCLink.upscaleRefine = on }
        }
    }
}
