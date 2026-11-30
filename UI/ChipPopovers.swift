import SwiftUI

/// One row of a frosted chip popover: icon, bold title, grey detail in its own column,
/// and a gradient checkmark on the selected row.
struct PopoverRow<Icon: View>: View {
    let title: String
    let detail: String
    let selected: Bool
    var disabled: Bool = false
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 12)
                Text(detail)
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .frame(width: 92, alignment: .trailing)
                ZStack {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.accentGradient)
                    }
                }
                .frame(width: 18)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.fillStrong)
                }
            }
            .contentShape(Rectangle())
            .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// Container for chip popovers (frosted look, fixed width, short note at the bottom).
struct ChipPopoverPanel<Content: View>: View {
    let title: String
    var note: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(Theme.sectionHeader)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 2)
            content()
            if let note = note {
                Text(note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 8)
        .frame(width: 300, alignment: .leading)
        .presentationCompactAdaptation(.popover)
        .presentationBackground(.ultraThinMaterial)
    }
}

/// The aspect-ratio chip. Locked to the photo's own shape while a photo is attached
/// (Edit Picture / Extend), and to the model's size for Core ML models.
struct AspectChipView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @State private var open = false

    private var photoSize: (Int, Int)? {
        guard app.mode == .edit, let photo = app.attachedImage else { return nil }
        let px = CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
        return EditSizing.size(forPhoto: px, model: models.selectedModel, lowMemory: EditSizing.lowMemory)
    }

    var body: some View {
        let s = settingsStore.settings
        let current = AspectRatio.matching(width: s.width, height: s.height)
        let isXL = models.selectedModel?.isSDXL == true && models.activeLockedSize == nil
        let xlCurrent = SDXL.option(width: s.width, height: s.height)
        Button {
            Haptics.light()
            open = true
        } label: {
            HStack(spacing: 5) {
                if let p = photoSize {
                    AspectShapeIcon(width: CGFloat(p.0), height: CGFloat(p.1), maxSide: 12)
                    Text("Photo · \(p.0)×\(p.1)").font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Image(systemName: "lock").font(.system(size: 10))
                } else if let locked = models.activeLockedSize {
                    AspectShapeIcon(width: CGFloat(locked.width), height: CGFloat(locked.height), maxSide: 12)
                    Text("\(locked.width)×\(locked.height)").font(.system(size: 14, weight: .medium))
                    Image(systemName: "lock").font(.system(size: 10))
                } else {
                    AspectShapeIcon(width: CGFloat(s.width), height: CGFloat(s.height), maxSide: 12)
                    Text((isXL ? xlCurrent?.label : current?.rawValue) ?? "\(s.width)×\(s.height)").font(.system(size: 14, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 9)).opacity(0.7)
                }
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            .fixedSize()
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Image shape")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            if let p = photoSize {
                ChipPopoverPanel(title: "Image shape",
                                 note: "While a photo is attached, its own shape is used (\(p.0)×\(p.1)), so nothing is stretched or cropped. Remove the photo to use your chosen ratio again.") {
                    PopoverRow(title: "Photo", detail: "\(p.0)×\(p.1)", selected: true, disabled: true,
                               icon: { AspectShapeIcon(width: CGFloat(p.0), height: CGFloat(p.1), maxSide: 16) }) {}
                }
            } else if let locked = models.activeLockedSize {
                ChipPopoverPanel(title: "Image shape",
                                 note: "This Core ML model only makes \(locked.width)×\(locked.height). Use an MLX model for other shapes.") {
                    PopoverRow(title: "Fixed", detail: "\(locked.width)×\(locked.height)", selected: true, disabled: true,
                               icon: { AspectShapeIcon(width: CGFloat(locked.width), height: CGFloat(locked.height), maxSide: 16) }) {}
                }
            } else if isXL {
                ChipPopoverPanel(title: "SDXL size",
                                 note: "SDXL is made for about 1024×1024. The Fast sizes are quicker, but quality is lower below 1024.") {
                    ForEach(SDXL.sizeOptions) { option in
                        PopoverRow(title: option.label, detail: "\(option.width)×\(option.height)",
                                   selected: xlCurrent == option,
                                   icon: { AspectShapeIcon(width: CGFloat(option.width), height: CGFloat(option.height), maxSide: 16) }) {
                            Haptics.light()
                            var updated = settingsStore.settings
                            updated.width = option.width
                            updated.height = option.height
                            settingsStore.settings = updated
                            open = false
                        }
                    }
                }
            } else {
                ChipPopoverPanel(title: "Image shape") {
                    ForEach(AspectRatio.allCases) { ratio in
                        PopoverRow(title: ratio.rawValue, detail: "\(ratio.size.width)×\(ratio.size.height)",
                                   selected: current == ratio,
                                   icon: { AspectShapeIcon(width: CGFloat(ratio.size.width), height: CGFloat(ratio.size.height), maxSide: 16) }) {
                            Haptics.light()
                            var updated = settingsStore.settings
                            updated.width = ratio.size.width
                            updated.height = ratio.size.height
                            settingsStore.settings = updated
                            open = false
                        }
                    }
                }
            }
        }
    }
}

/// "Images · N" chip with a frosted popover (1–4).
struct ImagesChipView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @State private var open = false

    var body: some View {
        let s = settingsStore.settings
        let together = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
        Button {
            Haptics.light()
            open = true
        } label: {
            PillLabel(text: "Images · \(s.batchSize)", systemImage: "square.grid.2x2", highlighted: s.batchSize > 1)
                .fixedSize()
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Number of images: \(s.batchSize)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ChipPopoverPanel(title: "Images per send",
                             note: s.parallelBatch
                                ? (together < 4 ? "Made at the same time. Not enough memory for \(together + 1) at once with this model and size." : "Made at the same time.")
                                : "Made one by one; each appears when it's done.") {
                ForEach(1...4, id: \.self) { n in
                    let locked = s.parallelBatch && n > together
                    PopoverRow(title: "\(n)", detail: n == 1 ? "1 image" : "\(n) images", selected: s.batchSize == n,
                               disabled: locked,
                               icon: { Image(systemName: n == 1 ? "square" : "square.grid.2x2").font(.system(size: 15, weight: .light)) }) {
                        Haptics.light()
                        settingsStore.settings.batchSize = n
                        open = false
                    }
                }
            }
        }
    }
}
