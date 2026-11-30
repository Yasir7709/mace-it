import SwiftUI

/// One look for every Settings card (and the sheets that reuse these pieces).
enum SettingsStyle {
    static let cardRadius: CGFloat = 20
    static let cardPadding: CGFloat = 16
    static let cardSpacing: CGFloat = 12
    static let surface: Color = Color(white: 0.085)
    static let border: Color = Color.white.opacity(0.08)
    static let hairline: Color = Color.white.opacity(0.08)
    /// Label column for sliders, so every slider starts and ends at the same place.
    static let labelWidth: CGFloat = 104
    static let valueWidth: CGFloat = 48
    static let rowHeight: CGFloat = 44
}

/// Near-black background with a very subtle vertical gradient (no coloured blobs).
struct SettingsBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(white: 0.07), Color(white: 0.02)], startPoint: .top, endPoint: .bottom)
    }
}

extension View {
    /// Sheet style for Settings: clean dark background instead of the blurred material.
    func settingsSheetStyle() -> some View {
        self
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground { SettingsBackground() }
            .presentationCornerRadius(Theme.radiusLarge + 4)
            .tint(Theme.accent)
            .preferredColorScheme(.dark)
    }
}

/// Dark surface, 20pt corners, 1pt white border at 8 %.
struct SettingsCardChrome: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SettingsStyle.cardRadius, style: .continuous)
        return content
            .background(shape.fill(SettingsStyle.surface))
            .overlay(shape.stroke(SettingsStyle.border, lineWidth: 1))
    }
}

/// Small uppercase grey title above a card ("QUALITY").
struct SettingsSectionTitle: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .kerning(0.6)
            .foregroundStyle(Theme.textTertiary)
            .padding(.leading, 6)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Thin line between rows inside a card.
struct SettingsHairline: View {
    var body: some View {
        Rectangle()
            .fill(SettingsStyle.hairline)
            .frame(height: 0.5)
    }
}

/// Small, light ⓘ that shows its explanation in a popover.
struct InfoPopoverButton: View {
    let topic: SettingTopic
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.3))
                .frame(width: 22, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(topic.title)")
        .popover(isPresented: $showing, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(topic.title).font(.system(size: 15, weight: .semibold))
                Text(topic.text).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 290, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Label (+ ⓘ) on the left, value / control right-aligned.
struct CompactRow<Trailing: View>: View {
    let title: String
    let topic: SettingTopic?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(Theme.body)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if let topic = topic { InfoPopoverButton(topic: topic) }
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: SettingsStyle.rowHeight)
    }
}

/// Fixed label column, slider, right-aligned monospaced value. Tap the value to type it.
struct CompactSlider: View {
    let title: String
    let topic: SettingTopic
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String

    @State private var editing = false
    @State private var typed = ""

    var body: some View {
        HStack(spacing: 0) {
            SliderLabelColumn(title: title, topic: topic)
            Slider(value: $value, in: range, step: step)
                .tint(Theme.accent)
                .padding(.horizontal, 8)
            Button {
                typed = valueText.replacingOccurrences(of: "%", with: "")
                editing = true
            } label: {
                Text(valueText)
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .frame(width: SettingsStyle.valueWidth, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) \(valueText). Tap to type a value")
        }
        .frame(minHeight: SettingsStyle.rowHeight)
        .alert(title, isPresented: $editing) {
            TextField("Value", text: $typed)
                .keyboardType(.decimalPad)
            Button("Set") { commitTyped() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(rangeHint)
        }
    }

    private var isPercent: Bool { valueText.hasSuffix("%") }

    private var rangeHint: String {
        if isPercent {
            return "\(Int((range.lowerBound * 100).rounded()))–\(Int((range.upperBound * 100).rounded())) %"
        }
        return "\(GenerationController.format(range.lowerBound))–\(GenerationController.format(range.upperBound))"
    }

    private func commitTyped() {
        let cleaned = typed.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard var v = Double(cleaned) else { return }
        if isPercent { v = v / 100 }
        let snapped = step > 0 ? (v / step).rounded() * step : v
        value = min(range.upperBound, max(range.lowerBound, snapped))
    }
}

struct SliderLabelColumn: View {
    let title: String
    let topic: SettingTopic

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(Theme.body)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            InfoPopoverButton(topic: topic)
            Spacer(minLength: 0)
        }
        .frame(width: SettingsStyle.labelWidth, alignment: .leading)
    }
}

/// Small menu value: current value + up/down chevron.
struct MenuValueLabel: View {
    let text: String
    var shape: (Int, Int)? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let s = shape {
                AspectShapeIcon(width: CGFloat(s.0), height: CGFloat(s.1), maxSide: 12)
            }
            Text(text).font(.system(size: 14, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).opacity(0.6)
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Theme.fillStrong))
    }
}

/// A card of rows (same style everywhere).
struct CompactGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(.horizontal, SettingsStyle.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsCardChrome())
    }
}

/// Accordion card: the header (icon, title, rotating chevron) is inside the card and
/// the content opens inside the same card.
struct CollapsibleSection<Content: View>: View {
    let title: String
    let systemImage: String
    @Binding var open: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccordionHeader(title: title, systemImage: systemImage, open: open) {
                Haptics.light()
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { open.toggle() }
            }
            if open {
                SettingsHairline()
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .padding(.horizontal, SettingsStyle.cardPadding)
                .padding(.vertical, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsCardChrome())
        .clipShape(RoundedRectangle(cornerRadius: SettingsStyle.cardRadius, style: .continuous))
    }
}

struct AccordionHeader: View {
    let title: String
    let systemImage: String
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accentGradient).opacity(0.75))
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, SettingsStyle.cardPadding)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Small grey explanation under a row.
struct SettingsNote: View {
    let text: String
    var color: Color = Theme.textTertiary

    var body: some View {
        Text(text)
            .font(Theme.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 8)
    }
}

/// "Reset to defaults" in small red text (asks first).
struct SettingsResetButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Reset to defaults")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.danger.opacity(0.9))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }
}
