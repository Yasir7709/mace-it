import SwiftUI

/// Same row look for every card in the Models list: tight insets, no separators,
/// clear background (the card draws its own rounded background + 1pt border).
struct CardListRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

// MARK: - Top of the Models list

/// The built-in Preview engine (fake test images), kept as a fallback.
struct PreviewModelRow: View {
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ModelCardTitleRow(title: "Preview", selected: selected)
            Text("Test images, no model needed")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
        }
        .modifier(CardChrome(selected: selected))
    }
}

/// How big new SDXL conversions are: Automatic, Balanced (8-bit) or Small (4-bit).
/// One compact row; the explanation lives behind the (i) button.
struct SDXLImportSizeRow: View {
    @AppStorage(SDXLConverter.choiceKey) private var choice: String = "auto"
    @State private var showInfo = false

    private var autoBits: Int { SDXLConverter.defaultBits() }

    private var label: String {
        switch choice {
        case "8": return "Balanced (8-bit)"
        case "4": return "Small (4-bit)"
        default: return autoBits == 4 ? "Auto (4-bit)" : "Auto (8-bit)"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.down.right")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
            Text("SDXL import size")
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            InfoButton(isPresented: $showInfo,
                       text: "Used when an SDXL file is converted. Small (4-bit) ≈ 3 GB and needs less memory; Balanced (8-bit) ≈ 4.4 GB, a little better quality. Automatic picks what fits this phone.")
            Spacer(minLength: 6)
            sizeMenu
        }
        .modifier(CardChrome(selected: false))
    }

    private var sizeMenu: some View {
        Menu {
            Picker("SDXL import size", selection: $choice) {
                Text("Automatic (\(autoBits == 4 ? "4-bit" : "8-bit") on this phone)").tag("auto")
                Text("Balanced (8-bit)").tag("8")
                Text("Small (4-bit)").tag("4")
            }
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Theme.fillStrong))
                .foregroundStyle(Theme.textPrimary)
        }
    }
}

/// Small (i) button that shows a short explanation in a popover.
struct InfoButton: View {
    @Binding var isPresented: Bool
    let text: String

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More info")
        .popover(isPresented: $isPresented) {
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 280)
                .padding(14)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Tap to show / hide the LoRAs the selected model can't use.
struct IncompatibleHeaderRow: View {
    let count: Int
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text("Not compatible with this model (\(count))")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - LoRA card

/// Collapsed (off): name + toggle, then pills. Expanded (on): adds the weight slider
/// and a compact "Fast settings" pill. Test / Rename / layer info live in the "..." menu.
struct LoRACard: View {
    let lora: ImportedLoRA
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var weight: Double = 0.8
    @State private var renaming = false
    @State private var newName = ""

    private var compat: LoRACompatibility { models.compatibility(lora) }
    private var expanded: Bool { lora.enabled && compat.isUsable }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            LoRATitleRow(title: lora.displayName, enabled: enabledBinding, usable: compat.isUsable,
                         menu: menuButton, onDisabledTap: explainDisabled)
            LoRAPillRow(compat: compat, speed: lora.speed?.kind,
                        familyText: "\(lora.familyValue.displayName) LoRA",
                        sizeText: AppPaths.formatBytes(lora.sizeBytes))
            if expanded {
                LoRAWeightRow(weight: $weight) { (w: Double) in models.setLoRAWeight(lora.id, w) }
                fastSettingsRow
            }
            testResultRow
        }
        .modifier(CardChrome(selected: expanded))
        .opacity(compat.isUsable ? 1 : 0.55)
        .contextMenu { menuItems }
        .onAppear { weight = lora.weight }
        .onChange(of: lora.weight) { (_: Double, w: Double) in weight = w }
        .alert("Rename LoRA", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { models.renameLoRA(lora.id, to: newName) }
            Button("Use file name") { models.renameLoRA(lora.id, to: "") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("File: \(lora.name)")
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { lora.enabled && compat.isUsable },
                set: { (on: Bool) in models.setLoRAEnabled(lora.id, on) })
    }

    private func explainDisabled() {
        app.showToast("\(lora.displayName): \(compat.detail)")
    }

    // MARK: "..." menu (also the long-press menu)

    private var menuButton: AnyView {
        AnyView(
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        )
    }

    @ViewBuilder
    private var menuItems: some View {
        Button {
            generator.testLoRA(lora, model: models.selectedModel, settings: settingsStore.settings, prompt: app.prompt)
        } label: {
            Label("Test LoRA", systemImage: "checkmark.seal")
        }
        .disabled(!compat.isUsable || generator.isGenerating)
        Button {
            newName = lora.displayName
            renaming = true
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        triggerWordsMenu
        Section {
            Text(layersText)
            if case .incompatible(let reason) = compat {
                Text(reason)
            }
        }
        Button(role: .destructive) {
            withAnimation { models.deleteLoRA(lora) }
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ViewBuilder
    private var triggerWordsMenu: some View {
        if let words = lora.triggerWords, !words.isEmpty {
            Menu {
                ForEach(words, id: \.self) { (word: String) in
                    Button(word) { addToPrompt(word) }
                }
            } label: {
                Label("Add trigger word", systemImage: "text.badge.plus")
            }
        }
    }

    private var layersText: String {
        guard let t = lora.layersTotal, t > 0 else { return compat.detail }
        let m: Int = lora.layersMatched ?? 0
        return "Applies \(m) of \(t) layers"
    }

    // MARK: Expanded extras

    @ViewBuilder
    private var fastSettingsRow: some View {
        if let sp = lora.speed {
            if FastSettings.isUsing(lora) {
                Text("Fast settings on · turn this LoRA off to restore yours")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } else {
                FastSettingsPill(text: LoRACard.fastText(sp)) { useFastSettings(sp) }
            }
        }
    }

    /// "Fast settings · 8 steps · CFG 1"
    static func fastText(_ sp: SpeedLoRAInfo) -> String {
        let cfg: String = sp.cfg == sp.cfg.rounded() ? String(Int(sp.cfg)) : String(format: "%.1f", sp.cfg)
        return "Fast settings · \(sp.steps) steps · CFG \(cfg)"
    }

    @ViewBuilder
    private var testResultRow: some View {
        if let result = generator.loraTestResults[lora.id] {
            Text(result)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(2)
        }
    }

    private func useFastSettings(_ sp: SpeedLoRAInfo) {
        Haptics.light()
        FastSettings.use(lora, settings: settingsStore, models: models)
        weight = sp.weight
        app.showToast("Fast settings: \(sp.summary)")
    }

    private func addToPrompt(_ word: String) {
        let current = app.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.lowercased().contains(word.lowercased()) {
            app.showToast("“\(word)” is already in the prompt")
            return
        }
        app.prompt = current.isEmpty ? word : current + ", " + word
        app.showToast("Added “\(word)” to the prompt")
        if !lora.enabled && compat.isUsable { models.setLoRAEnabled(lora.id, true) }
    }
}

/// Bold one-line name, "..." menu and the on/off switch.
struct LoRATitleRow: View {
    let title: String
    let enabled: Binding<Bool>
    let usable: Bool
    let menu: AnyView
    let onDisabledTap: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            menu
            toggle
        }
    }

    private var toggle: some View {
        Toggle("Enabled", isOn: enabled)
            .labelsHidden()
            .tint(Theme.accent)
            .disabled(!usable)
            .overlay {
                if !usable {
                    // Tapping a disabled switch explains why.
                    Color.clear.contentShape(Rectangle()).onTapGesture { onDisabledTap() }
                }
            }
    }
}

/// Works / Speed / "SDXL LoRA" / size pills; they wrap instead of squishing.
struct LoRAPillRow: View {
    let compat: LoRACompatibility
    let speed: SpeedLoRAKind?
    let familyText: String
    let sizeText: String

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 5) {
            CompatibilityBadge(compat: compat)
            if let kind = speed {
                SpeedBadge(kind: kind)
            }
            BadgePill(item: BadgeItem(text: familyText, color: nil))
            BadgePill(item: BadgeItem(text: sizeText, color: nil))
        }
    }
}

/// Weight slider -1…2; saves when the finger lifts.
struct LoRAWeightRow: View {
    @Binding var weight: Double
    let onCommit: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("Weight")
                .font(.system(size: 12, weight: .semibold))
                .fixedSize()
            Slider(value: $weight, in: -1.0...2.0, step: 0.05) { (editing: Bool) in
                if !editing { onCommit(weight) }
            }
            .tint(Theme.accent)
            Text(String(format: "%.2f", weight))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
    }
}

/// Compact "⚡ Fast settings · 8 steps · CFG 1" pill button.
struct FastSettingsPill: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(text)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(Color(red: 1.0, green: 0.78, blue: 0.2).opacity(0.2)))
            .foregroundStyle(Color(red: 1.0, green: 0.85, blue: 0.35))
        }
        .buttonStyle(.plain)
    }
}
