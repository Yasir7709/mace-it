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
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 12)
                Text(detail)
                    .font(.system(size: 13).monospacedDigit())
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
            .padding(.horizontal, 12)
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

/// Container for chip popups: small header, content, short note at the bottom. Sized and
/// placed by ThemedPopover (CLAUDE.md › Menus).
struct ChipPopoverPanel<Content: View>: View {
    let title: String
    var note: String? = nil
    var trailing: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ThemedMenuHeader(text: title, trailing: trailing)
            content()
            if let note = note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The aspect-ratio chip. Locked to the photo's own shape while a photo is attached
/// (Edit Picture / Extend), and to the model's size for Core ML models.
struct AspectChipView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var photoSize: (Int, Int)? {
        guard app.mode == .edit, let photo = app.attachedImage else { return nil }
        let px = CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
        return EditSizing.size(forPhoto: px, model: models.selectedModel, lowMemory: EditSizing.lowMemory)
    }

    private var isXL: Bool { models.selectedModel?.isSDXL == true && models.activeLockedSize == nil }

    private var rowCount: Int {
        if photoSize != nil || models.activeLockedSize != nil { return 1 }
        return isXL ? SDXL.sizeOptions.count : AspectRatio.allCases.count
    }

    var body: some View {
        let estimate: CGFloat = photoSize != nil || models.activeLockedSize != nil ? 48 + CGFloat(rowCount) * 46 + 50 : 170
        ThemedPopover(width: 280, estimate: estimate, label: { AspectChipLabel(photoSize: photoSize) }) { (close: @escaping () -> Void) in
            AspectChipContent(photoSize: photoSize, isXL: isXL, close: close)
        }
        .accessibilityLabel("Image shape")
    }
}

struct AspectChipLabel: View {
    let photoSize: (Int, Int)?
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        let s = settingsStore.settings
        let isXL: Bool = models.selectedModel?.isSDXL == true && models.activeLockedSize == nil
        let current: AspectRatio? = AspectRatio.matching(width: s.width, height: s.height)
        let xlCurrent: SDXLSizeOption? = SDXL.option(width: s.width, height: s.height)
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
                Text(AspectChipLabel.chipText(width: s.width, height: s.height, xl: isXL, xlLabel: xlCurrent?.label, ratio: current?.rawValue))
                    .font(.system(size: 14, weight: .medium))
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
}

struct AspectChipContent: View {
    let photoSize: (Int, Int)?
    let isXL: Bool
    let close: () -> Void
    @EnvironmentObject private var app: AppState

    /// "Original 640×1228 → made at 832×1216"
    private func sizeNote(_ p: (Int, Int)) -> String {
        guard let photo = app.attachedImage else { return "Made at \(p.0)×\(p.1)" }
        let px = CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
        return EditSizing.label(original: px, working: p)
    }
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        if let p = photoSize {
            ChipPopoverPanel(title: "Image shape",
                             note: "\(sizeNote(p)). While a photo is attached its own shape is used at the model's best size, so nothing is stretched or cropped. Remove the photo to use your chosen ratio again.") {
                PopoverRow(title: "Photo", detail: "\(p.0)×\(p.1)", selected: true, disabled: true,
                           icon: { AspectShapeIcon(width: CGFloat(p.0), height: CGFloat(p.1), maxSide: 16) }) {}
            }
        } else if let locked = models.activeLockedSize {
            ChipPopoverPanel(title: "Image shape",
                             note: "This Core ML model only makes \(locked.width)×\(locked.height). Use an MLX model for other shapes.") {
                PopoverRow(title: "Fixed", detail: "\(locked.width)×\(locked.height)", selected: true, disabled: true,
                           icon: { AspectShapeIcon(width: CGFloat(locked.width), height: CGFloat(locked.height), maxSide: 16) }) {}
            }
        } else if true {
            // The compact menu: ratios, Full quality | Fast, the result line.
            CompactSizeMenu(close: close)
        } else {
            let s = settingsStore.settings
            ChipPopoverPanel(title: isXL ? "SDXL size" : "Image shape",
                             note: isXL ? "SDXL is made for about 1024×1024. The Fast sizes are quicker, but quality is lower." : nil) {
                SizeMenuList(sdxl: isXL, selectedID: SizeTable.matching(width: s.width, height: s.height)?.id) { (c: SizeChoice) in
                    var updated = settingsStore.settings
                    updated.width = c.width
                    updated.height = c.height
                    settingsStore.settings = updated
                    close()
                }
            }
        }
    }
}

/// THE size menu (Imagine's size chip and the character sheet): grouped "Full quality"
/// and "Fast" (Fast only for SDXL), each row with its resolution.
struct SizeMenuList: View {
    let sdxl: Bool
    let selectedID: String?
    let onPick: (SizeChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if sdxl { ThemedMenuHeader(text: "Full quality") }
            ForEach(SizeTable.full(sdxl: sdxl)) { (c: SizeChoice) in
                SizeMenuRow(choice: c, selected: c.id == selectedID, onPick: onPick)
            }
            if sdxl {
                ThemedMenuHeader(text: "Fast")
                ForEach(SizeTable.fast) { (c: SizeChoice) in
                    SizeMenuRow(choice: c, selected: c.id == selectedID, onPick: onPick)
                }
            }
        }
    }
}

struct SizeMenuRow: View {
    let choice: SizeChoice
    let selected: Bool
    let onPick: (SizeChoice) -> Void

    var body: some View {
        PopoverRow(title: choice.label, detail: "\(choice.width)×\(choice.height)", selected: selected,
                   icon: { AspectShapeIcon(width: CGFloat(choice.width), height: CGFloat(choice.height), maxSide: 16) }) {
            Haptics.light()
            onPick(choice)
        }
        .id(choice.id)
    }
}

/// "Images · N" chip: 1–4 as one compact row of pills.
struct ImagesChipView: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        let s = settingsStore.settings
        ThemedPopover(width: 280, estimate: 120, label: {
            PillLabel(text: "Images · \(s.batchSize)", systemImage: "square.grid.2x2", highlighted: s.batchSize > 1)
                .fixedSize()
        }) { (close: @escaping () -> Void) in
            ImagesChipContent(close: close)
        }
        .accessibilityLabel("Number of images: \(s.batchSize)")
    }
}

struct ImagesChipContent: View {
    let close: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        let s = settingsStore.settings
        let together: Int = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
        let note: String = s.parallelBatch
            ? (together < 4 ? "Made at the same time (memory allows \(together) at once)" : "Made at the same time")
            : "Made one by one"
        ChipPopoverPanel(title: "Images per send", note: note) {
            HStack(spacing: 8) {
                ForEach(1...4, id: \.self) { (n: Int) in
                    ImageCountPill(number: n, selected: s.batchSize == n, disabled: s.parallelBatch && n > together) {
                        Haptics.light()
                        settingsStore.settings.batchSize = n
                        close()
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }
}

/// One of the 1–4 pills (selected = gradient).
struct ImageCountPill: View {
    let number: Int
    let selected: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(number)")
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background {
                    if selected {
                        Capsule().fill(Theme.accentGradient)
                    } else {
                        Capsule().fill(Color.white.opacity(0.08))
                    }
                }
                .overlay(Capsule().stroke(Theme.border, lineWidth: selected ? 0 : 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(number == 1 ? "1 image" : "\(number) images")
    }
}

/// The size menu for the selected server model: SDXL "Full quality" (base → hires ×1.5) and
/// "Fast"; Qwen 2.1, Z-Image and Krea their own native sizes. Custom sizes stay in Advanced.
struct ServerSizeMenu: View {
    let title: String
    let note: String
    let groups: [(title: String, sizes: [ServerSizeChoice])]
    let close: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore

    static func groups(_ pc: PCLink) -> (title: String, note: String, groups: [(title: String, sizes: [ServerSizeChoice])])? {
        if pc.usesQwenModel {
            return ("Qwen 2.1 size", "Qwen Image 2.1's native sizes.", [(title: "Native", sizes: ServerSizes.qwen)])
        }
        if let t = pc.turboModel {
            return ("\(t.title) size", "\(t.title)'s native sizes.", [(title: "Native", sizes: ServerSizes.turbo(t))])
        }
        guard let m = pc.effectiveModel, PCLink.isSDXLName(m) else { return nil }
        return ("SDXL size", "Full quality = SDXL's base size, then hires fix ×1.5 (SDXL is never made directly above its base size). Fast = no hires fix.",
                [(title: "Full quality", sizes: ServerSizes.sdxlFull), (title: "Fast", sizes: ServerSizes.sdxlFast)])
    }

    private func isSelected(_ c: ServerSizeChoice) -> Bool {
        let s = settingsStore.settings
        return s.width == c.width && s.height == c.height && (!c.hires || s.hiresFix)
    }

    var body: some View {
        ChipPopoverPanel(title: title, note: note) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(groups.indices, id: \.self) { (i: Int) in
                    ServerSizeGroup(title: groups.count > 1 ? groups[i].title : nil, sizes: groups[i].sizes,
                                    isSelected: isSelected, onPick: pick)
                }
            }
        }
    }

    private func pick(_ c: ServerSizeChoice) {
        Haptics.light()
        settingsStore.silently { (s: inout GenerationSettings) in
            s.width = c.width
            s.height = c.height
            s.hiresFix = c.hires
            if c.hires {
                s.hiresSteps = 12
                s.hiresStrength = 0.35
            }
        }
        close()
    }
}

struct ServerSizeGroup: View {
    let title: String?
    let sizes: [ServerSizeChoice]
    let isSelected: (ServerSizeChoice) -> Bool
    let onPick: (ServerSizeChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let t = title { ThemedMenuHeader(text: t) }
            ForEach(sizes) { (c: ServerSizeChoice) in
                PopoverRow(title: c.label, detail: c.detail, selected: isSelected(c),
                           icon: { AspectShapeIcon(width: CGFloat(c.width), height: CGFloat(c.height), maxSide: 16) }) {
                    onPick(c)
                }
            }
        }
    }
}

extension AspectChipLabel {
    /// The chip: the ratio, plus ⚡ when it's a Fast size.
    static func chipText(width: Int, height: Int, xl: Bool, xlLabel: String?, ratio: String?) -> String {
        if let fast = SizeTable.fast.first(where: { $0.width == width && $0.height == height }) { return fast.ratio.rawValue + " ⚡" }
        if let s = ServerSizes.sdxlFull.first(where: { $0.width == width && $0.height == height }) { return s.label }
        if let s = (ServerSizes.qwen + ServerSizes.zImage + ServerSizes.krea).first(where: { $0.width == width && $0.height == height }) {
            return s.label
        }
        return (xl ? xlLabel?.replacingOccurrences(of: " Fast", with: " ⚡") : ratio) ?? "\(width)×\(height)"
    }
}
