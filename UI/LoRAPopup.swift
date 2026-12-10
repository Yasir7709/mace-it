import SwiftUI

/// The LoRA chip above the composer: a compact popup (same rules as every menu) with a
/// toggle per LoRA, an inline weight slider when it's on, incompatible LoRAs folded into
/// one row, and "Manage LoRAs…" for test / rename / delete.
struct LoRAChipView: View {
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        let active: Int = models.enabledLoRAs.count
        let usable: Bool = models.activeEngine == .mlx
        let rows: Int = max(1, models.loras.count)
        ThemedPopover(width: 300, estimate: 48 + CGFloat(rows) * 52 + 56, label: {
            LoRAChipLabel(active: active, usable: usable, warning: !models.enabledIncompatibleLoRAs.isEmpty)
        }) { (close: @escaping () -> Void) in
            LoRAPopupContent(close: close)
        }
        .accessibilityLabel(active > 0 ? "\(active) LoRAs active" : "LoRAs")
    }
}

struct LoRAChipLabel: View {
    let active: Int
    let usable: Bool
    let warning: Bool

    var body: some View {
        PillLabel(text: active > 0 ? "LoRA · \(active)" : "LoRA",
                  systemImage: "slider.horizontal.below.square.filled.and.square",
                  highlighted: active > 0 && usable)
            .opacity(usable || active > 0 ? 1 : 0.6)
            .overlay(alignment: .topTrailing) {
                // Warning dot: a LoRA is on but can't be used with this model.
                if warning {
                    Circle()
                        .fill(Color(red: 1, green: 0.75, blue: 0.2))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }
            .fixedSize()
    }
}

struct LoRAPopupContent: View {
    let close: () -> Void
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var models: ModelStore
    @State private var showIncompatible = false

    private var compatible: [ImportedLoRA] {
        models.sortedLoRAs.filter { (l: ImportedLoRA) -> Bool in models.compatibility(l).isUsable }
    }

    private var incompatible: [ImportedLoRA] {
        models.sortedLoRAs.filter { (l: ImportedLoRA) -> Bool in !models.compatibility(l).isUsable }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ThemedMenuHeader(text: "LoRAs", trailing: "\(models.enabledLoRAs.count) on")
            if models.activeEngine != .mlx {
                LoRAPopupNote(text: "LoRAs work with MLX models only. Select an MLX model to use them.")
            }
            if models.loras.isEmpty {
                LoRAPopupNote(text: "No LoRAs yet. Import SD 1.5 or SDXL LoRA files in Models & LoRAs.")
            }
            ForEach(compatible) { (lora: ImportedLoRA) in
                LoRAPopupRow(lora: lora)
            }
            if !incompatible.isEmpty {
                LoRAIncompatibleHeader(count: incompatible.count, open: showIncompatible) {
                    withAnimation(appSpring) { showIncompatible.toggle() }
                }
                if showIncompatible {
                    ForEach(incompatible) { (lora: ImportedLoRA) in
                        LoRAPopupRow(lora: lora)
                    }
                }
            }
            Rectangle().fill(Theme.border).frame(height: 0.5).padding(.vertical, 3)
            ThemedMenuRow(item: ThemedMenuItem(title: "Manage LoRAs…", systemImage: "square.stack.3d.up")) {
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    app.modelsShowChat = false
                    app.showModelsSheet = true
                }
            }
        }
        .padding(6)
        .animation(appSpring, value: models.enabledLoRAs.count)
    }
}

struct LoRAPopupNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }
}

/// One LoRA: name + small badges + toggle; when on, a slim weight slider (0–2).
struct LoRAPopupRow: View {
    let lora: ImportedLoRA
    @EnvironmentObject private var models: ModelStore
    @State private var weight: Double = 0.8

    private var usable: Bool { models.compatibility(lora).isUsable }
    private var on: Bool { lora.enabled && usable }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { lora.enabled && usable },
                set: { (v: Bool) in
                    Haptics.light()
                    withAnimation(appSpring) { models.setLoRAEnabled(lora.id, v) }
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(lora.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    LoRAPopupBadges(lora: lora)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: enabledBinding)
                    .labelsHidden()
                    .tint(Theme.accent)
                    .scaleEffect(0.8)
                    .frame(width: 44)
                    .disabled(!usable)
            }
            if on {
                LoRAPopupSlider(weight: $weight) { (w: Double) in models.setLoRAWeight(lora.id, w) }
                if lora.speed != nil && FastSettings.isUsing(lora) {
                    Text("Fast settings on")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: ThemedMenuLayout.rowHeight)
        .background {
            if on {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06))
            }
        }
        .opacity(usable ? 1 : 0.5)
        .onAppear { weight = min(2, max(0, lora.weight)) }
        .onChange(of: lora.weight) { (_: Double, w: Double) in weight = min(2, max(0, w)) }
    }
}

struct LoRAPopupBadges: View {
    let lora: ImportedLoRA

    var body: some View {
        HStack(spacing: 5) {
            if let sp = lora.speed {
                LoRATinyBadge(text: sp.badge, highlighted: true)
            }
            LoRATinyBadge(text: AppPaths.formatBytes(lora.sizeBytes), highlighted: false)
        }
    }
}

struct LoRATinyBadge: View {
    let text: String
    let highlighted: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(highlighted ? Color.white : Theme.textSecondary)
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background {
                if highlighted {
                    Capsule().fill(Theme.accentGradient)
                } else {
                    Capsule().fill(Color.white.opacity(0.08))
                }
            }
    }
}

/// Slim 0–2 slider with the value on the right; saves when the finger lifts.
struct LoRAPopupSlider: View {
    @Binding var weight: Double
    let onCommit: (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $weight, in: 0.0...2.0, step: 0.05) { (editing: Bool) in
                if !editing { onCommit(weight) }
            }
            .tint(Theme.accent)
            .controlSize(.mini)
            Text(String(format: "%.2f", weight))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 36, alignment: .trailing)
        }
    }
}

/// "Not compatible with this model (2)" — dimmed, expands on tap.
struct LoRAIncompatibleHeader: View {
    let count: Int
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("Not compatible with this model (\(count))")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
