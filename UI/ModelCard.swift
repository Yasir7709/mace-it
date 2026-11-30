import SwiftUI

/// One model in the Models list, in three rows:
///   1. bold one-line title + selection radio
///   2. badge pills that wrap cleanly (engine, architecture, style, bits, size)
///   3. one-line summary + compact "Recommended" pill
/// Split into small helper views with explicit types so Xcode 16.4 type-checks it quickly.
struct ModelCard: View {
    let model: ImportedModel
    let selected: Bool
    var onRecommended: (() -> Void)? = nil
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ModelCardTitleRow(title: model.displayName, selected: selected)
            ModelBadgeRow(badges: ModelCard.badges(for: model))
            ModelCardSummaryRow(summary: summaryText,
                                recommendedSaved: model.recommended != nil,
                                onRecommended: recommendedAction)
            if model.needsConversion {
                ModelConvertRow(model: model)
            }
        }
        .modifier(CardChrome(selected: selected))
    }

    private var recommendedAction: (() -> Void)? {
        if model.engine == .preview { return nil }
        return onRecommended
    }

    /// e.g. "3/7 LoRAs · ~1024×1024 · 1–3 min"
    private var summaryText: String {
        var parts: [String] = []
        let total: Int = models.loras.count
        if total > 0 {
            var works: Int = 0
            for lora in models.loras where models.compatibility(lora, with: model).isUsable {
                works += 1
            }
            parts.append("\(works)/\(total) LoRAs")
        }
        if let locked = model.lockedSize {
            parts.append("\(locked.width)×\(locked.height) only")
            if !model.canEditPictures { parts.append("no Edit") }
        } else if model.isSDXL {
            parts.append("~1024×1024")
            parts.append("1–3 min")
        } else {
            parts.append("any size")
        }
        return parts.joined(separator: " · ")
    }

    /// Engine, architecture, style, quantization and file size pills.
    static func badges(for model: ImportedModel) -> [BadgeItem] {
        var items: [BadgeItem] = []
        let engineColor: Color = EngineBadge(engine: model.engine).color
        items.append(BadgeItem(text: model.engine.displayName, color: engineColor))
        let arch: String = model.isSDXL ? model.familyValue.displayName : model.architecture
        items.append(BadgeItem(text: arch, color: nil))
        if model.isSDXL {
            if model.architecture.contains("Inpainting") {
                items.append(BadgeItem(text: "Inpainting", color: nil))
            }
            if let style = model.sdxlStyle.label {
                items.append(BadgeItem(text: style, color: nil))
            }
            if model.engine == .mlx, let bits = model.quantBits {
                items.append(BadgeItem(text: "\(bits)-bit", color: nil))
            }
        }
        items.append(BadgeItem(text: AppPaths.formatBytes(model.sizeBytes), color: nil))
        return items
    }
}

/// Rounded card with a subtle 1pt border; slightly brighter when selected.
struct CardChrome: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let fill: Color = Color.white.opacity(selected ? 0.07 : 0.035)
        let border: Color = Color.white.opacity(selected ? 0.35 : 0.12)
        return content
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
    }
}

/// Data for one badge pill. `color == nil` means a neutral grey pill.
struct BadgeItem: Identifiable {
    let text: String
    let color: Color?
    var id: String { text }
}

/// Bold one-line title on the left, selection radio on the right.
struct ModelCardTitleRow: View {
    let title: String
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            SelectionRadio(selected: selected)
        }
    }
}

struct SelectionRadio: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 21))
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.25))
    }
}

/// A single badge pill that never wraps vertically or truncates.
struct BadgePill: View {
    let item: BadgeItem

    private var tint: Color { item.color ?? Theme.textSecondary }
    private var fill: Color {
        if let c = item.color { return c.opacity(0.16) }
        return Theme.fillStrong
    }

    var body: some View {
        Text(item.text)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(fill))
    }
}

/// Badge pills that wrap cleanly onto a second line instead of squishing.
struct ModelBadgeRow: View {
    let badges: [BadgeItem]

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 5) {
            ForEach(badges) { (item: BadgeItem) in
                BadgePill(item: item)
            }
        }
    }
}

/// One-line summary on the left, compact "Recommended" pill on the right.
struct ModelCardSummaryRow: View {
    let summary: String
    let recommendedSaved: Bool
    let onRecommended: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(summary)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            if let open = onRecommended {
                RecommendedPill(saved: recommendedSaved, action: open)
            }
        }
    }
}

struct RecommendedPill: View {
    let saved: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: saved ? "checkmark" : "slider.horizontal.3")
                    .font(.system(size: 10, weight: .semibold))
                Text("Recommended")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(Theme.fillStrong))
            .foregroundStyle(Theme.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(saved ? "Recommended settings, saved" : "Recommended settings")
    }
}

/// Shown only for MLX models imported before conversion existed.
struct ModelConvertRow: View {
    let model: ImportedModel
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await models.convert(model) }
            } label: {
                Label("Convert for MLX", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .disabled(models.isImporting)
            Text("Needed once to use it.")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
        }
    }
}

/// Simple left-to-right wrapping layout (SwiftUI Layout protocol, iOS 16+).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth: CGFloat = proposal.width ?? CGFloat.infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size: CGSize = view.sizeThatFits(ProposedViewSize.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            widest = max(widest, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = bounds.minX
        var y: CGFloat = bounds.minY
        var lineHeight: CGFloat = 0
        for view in subviews {
            let size: CGSize = view.sizeThatFits(ProposedViewSize.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
