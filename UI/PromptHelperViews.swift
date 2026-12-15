import SwiftUI
import UIKit

/// A Prompt helper result shown in the sheet.
struct HelperSheetItem: Identifiable {
    let id = UUID()
    var result: HelperResult
    var choice: HelperStyle
}

/// Magic-wand button next to Imagine's text field. Tap: turn the text (and/or the attached
/// photo) into a proper prompt. Long-press: Improve prompt / Realistic / Anime. While it
/// works it becomes a Stop button.
struct PromptHelperButton: View {
    let onRun: (HelperStyle) -> Void
    @ObservedObject private var chat: ChatController = ChatController.shared

    var body: some View {
        Group {
            if chat.helperBusy {
                Button {
                    chat.stopPromptHelper()
                } label: {
                    ZStack {
                        ProgressView().controlSize(.small).tint(Theme.accent)
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.white)
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop the prompt helper")
            } else {
                Button {
                    Haptics.light()
                    onRun(PromptHelper.rememberedStyle)
                } label: {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accentGradient)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Prompt helper")
            }
        }
    }
}

/// "Writing prompt…" line shown in the composer while the helper works.
struct PromptHelperBusyLine: View {
    @ObservedObject private var chat: ChatController = ChatController.shared

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .semibold))
            Text(chat.helperStage.isEmpty ? "Writing prompt…" : chat.helperStage).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 6)
    }
}

/// The result: original (folded), editable Positive / Negative, a Size chip, then Use /
/// Try again / Cancel.
struct PromptHelperSheet: View {
    let item: HelperSheetItem
    let onUse: (HelperResult) -> Void
    let onRetry: (HelperStyle) -> Void
    /// Re-writes the prompt in another style (the result comes back here; nil = failed).
    let onRestyle: (HelperStyle, @escaping (HelperResult?) -> Void) -> Void
    @State private var style: HelperStyle = PromptHelper.rememberedStyle
    @State private var working = false
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @State private var positive: String = ""
    @State private var negative: String = ""
    @State private var sizeID: String = ""
    @State private var showOriginal = false

    private var sdxl: Bool { models.selectedModel?.isSDXL == true }

    var body: some View {
        ThemedSheet(title: "Prompt helper", onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ThemedSegmented(options: [(title: "Auto", value: HelperStyle.auto), (title: "Realistic", value: HelperStyle.realistic),
                                              (title: "Anime", value: HelperStyle.anime)],
                                    selection: styleBinding)
                    if !item.result.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        HelperOriginalRow(text: item.result.original, open: $showOriginal)
                    }
                    SettingsSectionTitle(text: working ? "Positive · writing…" : "Positive")
                    ThemedTextField(placeholder: "Positive prompt", text: $positive, multiline: true)
                        .modifier(FieldShimmer(active: working))
                    SettingsSectionTitle(text: "Negative")
                    ThemedTextField(placeholder: "Negative prompt", text: $negative, multiline: true)
                        .modifier(FieldShimmer(active: working))
                    if settingsStore.settings.cfgScale <= 1.01 {
                        SettingsNote(text: "Negative prompt has little effect at CFG 1 (speed LoRA on).")
                    }
                    HStack(spacing: 8) {
                        Text("Size").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                        HelperSizeMenu(sizeID: $sizeID, sdxl: sdxl)
                        Spacer(minLength: 0)
                    }
                    HelperButtonsRow(onUse: { use() }, onRetry: { restyle(style) }, onCancel: { dismiss() })
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .onAppear {
            positive = item.result.positive
            negative = item.result.negative
            sizeID = item.result.sizeID
        }
    }

    /// The switch: remembered, and the prompt is re-written in the new style right away.
    private var styleBinding: Binding<HelperStyle> {
        Binding(get: { style }, set: { (s: HelperStyle) in
            guard s != style else { return }
            style = s
            PromptHelper.rememberedStyle = s
            restyle(s)
        })
    }

    private func restyle(_ s: HelperStyle) {
        guard !working else { return }
        withAnimation(appSpring) { working = true }
        onRestyle(s) { (r: HelperResult?) in
            withAnimation(appSpring) { working = false }
            guard let r = r else { return }
            positive = r.positive
            negative = r.negative
            sizeID = r.sizeID
        }
    }

    private func use() {
        var r = item.result
        r.positive = positive
        r.negative = negative
        r.sizeID = sizeID
        onUse(r)
        dismiss()
    }
}

struct HelperOriginalRow: View {
    let text: String
    @Binding var open: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(appSpring) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Original").font(.system(size: 13, weight: .semibold))
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold))
                    Spacer()
                }
                .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
            if open {
                Text(text).font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct HelperSizeMenu: View {
    @Binding var sizeID: String
    let sdxl: Bool

    var body: some View {
        let current: SizeChoice = SizeTable.choice(id: sizeID, sdxl: sdxl)
        ThemedPopover(width: 280, estimate: CGFloat(SizeTable.choices(sdxl: sdxl).count) * 46 + 80, label: {
            ThemedMenuLabel(text: current.detail)
        }) { (close: @escaping () -> Void) in
            SizeMenuList(sdxl: sdxl, selectedID: current.id) { (c: SizeChoice) in
                sizeID = c.id
                close()
            }
            .padding(6)
        }
    }
}

struct HelperButtonsRow: View {
    let onUse: () -> Void
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            ThemedPillButton(title: "Use", systemImage: "checkmark", style: .gradient, action: onUse)
            HStack(spacing: 8) {
                ThemedPillButton(title: "Try again", systemImage: "arrow.clockwise", style: .glass, height: 40, action: onRetry)
                ThemedPillButton(title: "Cancel", style: .glass, height: 40, action: onCancel)
            }
        }
        .padding(.top, 6)
    }
}

/// "Use in Imagine" under an Assistant photo → prompt reply.
struct UseInImagineButton: View {
    let entry: ChatEntry
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        Button {
            Haptics.light()
            PromptHelperApply.use(positive: entry.helperPositive ?? "", negative: entry.helperNegative ?? "",
                                  sizeID: entry.helperSize, app: app, settings: settingsStore, models: models)
            withAnimation(appSpring) { app.tab = .imagine }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars").font(.system(size: 12, weight: .semibold))
                Text("Use in Imagine").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Capsule().fill(Theme.accentGradient))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Puts a helper prompt into Imagine: the prompt, a negative for the next picture only,
/// and the size (not for edits: they use the photo's own shape).
@MainActor
enum PromptHelperApply {
    static func use(positive: String, negative: String, sizeID: String?, app: AppState,
                    settings: SettingsStore, models: ModelStore) {
        app.prompt = positive
        app.oneShotNegative = negative.isEmpty ? nil : negative
        guard let id = sizeID, models.activeLockedSize == nil, app.mode != .edit else { return }
        let size: SizeChoice = SizeTable.choice(id: id, sdxl: models.selectedModel?.isSDXL == true)
        settings.silently { (s: inout GenerationSettings) in
            s.width = size.width
            s.height = size.height
        }
    }
}

/// Settings › Generation › "Auto-improve my prompts".
struct AutoImproveRow: View {
    @AppStorage("helper.autoImprove") private var on = false

    var body: some View {
        ThemedToggleRow(title: "Auto-improve my prompts",
                        subtitle: "The Prompt helper (wand) rewrites every prompt for the selected model before it's made (Info shows your words and the prompt sent)",
                        isOn: $on)
    }
}

/// Settings › Generation › "Auto quality tags" (default on).
struct AutoQualityTagsRow: View {
    @AppStorage(QualityTags.key) private var on = true

    var body: some View {
        ThemedToggleRow(title: "Auto quality tags",
                        subtitle: "Pony: score_9…; Illustrious / NoobAI: masterpiece, best quality… (Info › Final prompt shows what was sent)",
                        isOn: $on)
    }
}
