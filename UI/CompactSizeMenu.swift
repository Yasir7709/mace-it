import SwiftUI

/// One size in the compact menu.
struct CompactSize: Equatable {
    let ratio: String
    let width: Int
    let height: Int
    var hires: Bool = false
    var fast: Bool = false
}

/// The "2:3" chip's small popover: five aspect icons in one row, "Full quality | Fast", and
/// one grey line with the result ("832×1216 → 1248×1824 with hires" or "640×960").
struct CompactSizeMenu: View {
    let close: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var pc: PCLink = PCLink.shared

    /// Full and Fast sizes for the selected model (server SDXL / Qwen / Turbo, or the phone's).
    private var lists: (full: [CompactSize], fast: [CompactSize]) {
        if pc.isActive {
            if pc.usesQwenModel {
                return (ServerSizes.qwen.map { CompactSize(ratio: $0.label, width: $0.width, height: $0.height) }, [])
            }
            if let t = pc.turboModel {
                return (ServerSizes.turbo(t).map { CompactSize(ratio: $0.label, width: $0.width, height: $0.height) }, [])
            }
            return (ServerSizes.sdxlFull.map { CompactSize(ratio: $0.label, width: $0.width, height: $0.height, hires: true) },
                    ServerSizes.sdxlFast.map { CompactSize(ratio: $0.label, width: $0.width, height: $0.height, fast: true) })
        }
        let sdxl: Bool = models.selectedModel?.isSDXL == true
        let full = SizeTable.full(sdxl: sdxl).map { CompactSize(ratio: $0.ratio.rawValue, width: $0.width, height: $0.height) }
        let fast = sdxl ? SizeTable.fast.map { CompactSize(ratio: $0.ratio.rawValue, width: $0.width, height: $0.height, fast: true) } : []
        return (full, fast)
    }

    private var current: CompactSize? {
        let s = settingsStore.settings
        let l = lists
        return (l.full + l.fast).first { $0.width == s.width && $0.height == s.height }
    }

    private var fastBinding: Binding<Bool> {
        Binding(get: { current?.fast ?? false }, set: { (fast: Bool) in
            let ratio: String = current?.ratio ?? "2:3"
            let pool: [CompactSize] = fast ? lists.fast : lists.full
            if let c = pool.first(where: { $0.ratio == ratio }) ?? pool.first { pick(c) }
        })
    }

    var body: some View {
        let l = lists
        let pool: [CompactSize] = (current?.fast ?? false) ? l.fast : l.full
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(pool, id: \.ratio) { (c: CompactSize) in
                    CompactRatioButton(size: c, selected: current?.ratio == c.ratio) { pick(c) }
                }
            }
            if !l.fast.isEmpty {
                ThemedSegmented(options: [(title: "Full quality", value: false), (title: "Fast", value: true)], selection: fastBinding)
            }
            Text(resultLine)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(12)
    }

    private var resultLine: String {
        let s = settingsStore.settings
        guard let c = current else { return "\(s.width)×\(s.height) (custom size, set in Advanced)" }
        if c.hires && s.hiresFix {
            return "\(c.width)×\(c.height) → \(Int(Double(c.width) * 1.5) / 8 * 8)×\(Int(Double(c.height) * 1.5) / 8 * 8) with hires"
        }
        return "\(c.width)×\(c.height)"
    }

    private func pick(_ c: CompactSize) {
        Haptics.light()
        settingsStore.silently { (s: inout GenerationSettings) in
            s.width = c.width
            s.height = c.height
            if pc.isActive && (c.hires || c.fast) { s.hiresFix = c.hires }
        }
    }
}

/// One small aspect icon with its ratio (selected = gradient).
struct CompactRatioButton: View {
    let size: CompactSize
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                AspectShapeIcon(width: CGFloat(size.width), height: CGFloat(size.height), maxSide: 16)
                Text(size.ratio).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accentGradient)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08))
                }
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Size " + size.ratio)
    }
}
