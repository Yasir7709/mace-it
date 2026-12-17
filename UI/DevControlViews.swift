import SwiftUI

// MARK: - app fix: sections

/// One section of app fix: a header (count, edited count, open / close) and its items.
struct RulesSectionView: View {
    let section: RuleItem.Section
    let items: [RuleItem]
    let expanded: Bool
    let version: Int
    let onToggle: () -> Void
    let onChange: () -> Void

    private var editedCount: Int {
        items.filter { (r: RuleItem) -> Bool in RulesStore.shared.isEdited(r.id) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RulesSectionHeader(title: section.rawValue, count: items.count, edited: editedCount, expanded: expanded,
                               onTap: onToggle)
            if expanded {
                ForEach(items) { (r: RuleItem) in
                    RuleCardSwitch(item: r, version: version, onChange: onChange)
                }
            }
        }
    }
}

struct RulesSectionHeader: View {
    let title: String
    let count: Int
    let edited: Int
    let expanded: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: { Haptics.light(); withAnimation(appSpring) { onTap() } }) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text("\(count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textTertiary)
                if edited > 0 {
                    Circle().fill(Theme.accentGradient).frame(width: 8, height: 8)
                    Text("\(edited) edited").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 6)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/// Text / list / number items use the text card; JSON items the workflow card.
struct RuleCardSwitch: View {
    let item: RuleItem
    let version: Int
    let onChange: () -> Void

    var body: some View {
        if item.kind == .json {
            WorkflowRuleCard(item: item, onChange: onChange)
        } else {
            RuleItemCard(item: item, version: version, onChange: onChange)
        }
    }
}

// MARK: - Workflow (JSON) items

/// Raw ComfyUI JSON for one job kind: start from the app's graph, Validate, Reset.
struct WorkflowRuleCard: View {
    let item: RuleItem
    let onChange: () -> Void
    @State private var text: String = ""
    @State private var loaded = false
    @State private var problems: [String]? = nil
    @State private var showOriginal = false

    private var kind: DevJobKind? { DevJobKind(rawValue: String(item.id.dropFirst("workflow.".count))) }
    private var edited: Bool { RulesStore.shared.isEdited(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkflowCardHeader(title: item.title, edited: edited, onReset: reset)
            Text(item.explanation).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            WorkflowCardButtons(onStart: startFromOriginal, onValidate: validate,
                                onToggleOriginal: { withAnimation(appSpring) { showOriginal.toggle() } }, showingOriginal: showOriginal)
            if showOriginal {
                MonoTextBlock(text: originalText, height: 220)
            }
            MonoEditor(text: $text, placeholder: "Empty = the app's own graph")
                .onChange(of: text) { (_: String, v: String) in
                    guard loaded else { return }
                    RulesStore.shared.set(item.id, v)
                    problems = nil
                }
            if let p = problems { ValidateResult(problems: p) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .onAppear {
            text = RulesStore.shared.editedText(item.id)
            DispatchQueue.main.async { loaded = true }
        }
    }

    private var originalText: String {
        kind.flatMap { DevOriginals.template($0) } ?? "The app hasn't sent a job of this kind yet. Send one (or use Preview above), then the app's graph shows here."
    }

    private func startFromOriginal() {
        Haptics.light()
        guard let k = kind, let t = DevOriginals.template(k) else {
            PopupCenter.shared.notice("No graph yet", message: "Send one job of this kind first (or type in Preview above), then try again.")
            return
        }
        text = t
    }

    private func validate() {
        Haptics.light()
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        problems = t.isEmpty ? [] : DevJobs.validate(t, kind: kind)
    }

    private func reset() {
        Haptics.light()
        loaded = false
        RulesStore.shared.set(item.id, nil)
        text = ""
        problems = nil
        DispatchQueue.main.async { loaded = true }
        onChange()
    }
}

struct WorkflowCardHeader: View {
    let title: String
    let edited: Bool
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            if edited {
                Circle().fill(Theme.accentGradient).frame(width: 8, height: 8)
                Text("edited").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 4)
            if edited {
                SmallGlassPill(title: "Reset to original", action: onReset)
            }
        }
    }
}

struct WorkflowCardButtons: View {
    let onStart: () -> Void
    let onValidate: () -> Void
    let onToggleOriginal: () -> Void
    let showingOriginal: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                SmallGlassPill(title: "Start from app's graph", action: onStart)
                SmallGlassPill(title: showingOriginal ? "Hide app's graph" : "View app's graph", action: onToggleOriginal)
                SmallGlassPill(title: "Validate", action: onValidate)
            }
        }
    }
}

struct SmallGlassPill: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 10).frame(height: 28)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }
}

/// "Looks good" or the list of problems.
struct ValidateResult: View {
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if problems.isEmpty {
                Label("Looks good: valid JSON, known placeholders, every model is on the server.", systemImage: "checkmark.circle")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            ForEach(problems, id: \.self) { (p: String) in
                Label(p, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Theme.danger)
            }
        }
    }
}

/// Monospaced editor for JSON (glass box).
struct MonoEditor: View {
    @Binding var text: String
    let placeholder: String
    var height: CGFloat = 260

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .padding(8)
            if text.isEmpty {
                Text(placeholder).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 13).padding(.vertical, 16)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .keyboardDoneBar()
    }
}

/// Read-only monospaced text (selectable), scrolls inside a fixed height.
struct MonoTextBlock: View {
    let text: String
    var height: CGFloat = 200

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

// MARK: - Preview

/// Pick a character and a model, type a message or prompt: the exact final prompts, settings
/// and workflow that would be sent (updates while you edit; nothing is sent).
struct DevPreviewCard: View {
    @ObservedObject private var characters: CharacterStore = CharacterStore.shared
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var text: String = ""
    @State private var characterID: UUID? = nil
    @State private var model: String = ""
    @State private var result: DevPreviewResult? = nil
    @State private var showJSON = false
    @State private var pending = false

    private var character: ChatCharacter? {
        characterID.flatMap { (id: UUID) -> ChatCharacter? in characters.characters.first { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "eye").foregroundStyle(Theme.accentGradient)
                Text("Preview").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            }
            HStack(spacing: 8) {
                DevCharacterMenu(characters: characters.characters, selected: characterID) { (id: UUID?) in characterID = id }
                DevModelMenu(models: modelChoices, selected: model) { (m: String) in model = m }
            }
            ThemedTextField(placeholder: character == nil ? "Imagine prompt" : "Sample chat message", text: $text, multiline: true)
            DevPreviewOutput(result: result, showJSON: $showJSON, hasText: !text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .onAppear {
            if model.isEmpty { model = pc.effectiveModel ?? "" }
            refresh()
        }
        .onChange(of: text) { (_: String, _: String) in refreshSoon() }
        .onChange(of: characterID) { (_: UUID?, _: UUID?) in refresh() }
        .onChange(of: model) { (_: String, _: String) in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: RulesStore.changed)) { (_: Notification) in refreshSoon() }
    }

    /// The Imagine model and every SDXL checkpoint on the server.
    private var modelChoices: [String] {
        var out: [String] = []
        if let m = pc.effectiveModel { out.append(m) }
        for c in pc.lists.checkpoints where !out.contains(c) { out.append(c) }
        return out
    }

    private func refreshSoon() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            pending = false
            refresh()
        }
    }

    private func refresh() {
        guard !model.isEmpty else { result = nil; return }
        result = DevPreviewBuilder.build(text: text, model: model, character: character)
    }
}

struct DevCharacterMenu: View {
    let characters: [ChatCharacter]
    let selected: UUID?
    let onPick: (UUID?) -> Void

    private var items: [ThemedMenuItem] {
        var list: [ThemedMenuItem] = [ThemedMenuItem(title: "No character (Imagine)", systemImage: "sparkles",
                                                     selected: selected == nil, action: { onPick(nil) })]
        for c in characters {
            let id: UUID = c.id
            list.append(ThemedMenuItem(title: c.name, systemImage: "person", selected: selected == id, action: { onPick(id) }))
        }
        return list
    }

    private var title: String {
        selected.flatMap { (id: UUID) -> String? in characters.first { $0.id == id }?.name } ?? "Imagine"
    }

    var body: some View {
        ThemedMenu(items: items, title: "Character") {
            DevMenuPill(title: title, systemImage: "person")
        }
    }
}

struct DevModelMenu: View {
    let models: [String]
    let selected: String
    let onPick: (String) -> Void

    private var items: [ThemedMenuItem] {
        var list: [ThemedMenuItem] = models.map { (m: String) -> ThemedMenuItem in
            ThemedMenuItem(title: PCLink.displayName(m), selected: m == selected, action: { onPick(m) })
        }
        list.append(ThemedMenuItem(title: "Z-Image, Krea and Qwen: pick them as the Imagine model to preview them.", isNote: true))
        return list
    }

    var body: some View {
        ThemedMenu(items: items, title: "Model") {
            DevMenuPill(title: selected.isEmpty ? "No server model" : PCLink.displayName(selected), systemImage: "cpu")
        }
    }
}

struct DevMenuPill: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 12))
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

/// Final positive, negative, settings and the workflow JSON (with copy buttons).
struct DevPreviewOutput: View {
    let result: DevPreviewResult?
    @Binding var showJSON: Bool
    let hasText: Bool

    var body: some View {
        if let r = result {
            VStack(alignment: .leading, spacing: 8) {
                DevPreviewBlock(title: "Final positive", text: r.positive)
                DevPreviewBlock(title: "Final negative", text: r.negative.isEmpty ? "(empty)" : r.negative)
                DevPreviewBlock(title: "Settings", text: r.settings)
                if !r.notes.isEmpty {
                    Text(r.notes.joined(separator: "\n")).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    SmallGlassPill(title: showJSON ? "Hide workflow JSON" : "Show workflow JSON") {
                        withAnimation(appSpring) { showJSON.toggle() }
                    }
                    CopyIconButton(text: r.workflow, label: "Copy workflow JSON")
                }
                if showJSON { MonoTextBlock(text: r.workflow, height: 260) }
            }
        } else {
            Text(hasText ? "Needs a server model: connect a Cloud GPU or My PC (Settings › Servers)." : "Type something to see exactly what would be sent.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)
        }
    }
}

struct DevPreviewBlock: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                CopyIconButton(text: text, label: "Copy " + title)
            }
            Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.3)))
        }
    }
}

/// A section, hidden when the search leaves nothing in it.
struct RulesSectionSlot: View {
    let section: RuleItem.Section
    let items: [RuleItem]
    let expanded: Bool
    let version: Int
    let onToggle: () -> Void
    let onChange: () -> Void

    var body: some View {
        if !items.isEmpty {
            RulesSectionView(section: section, items: items, expanded: expanded, version: version,
                             onToggle: onToggle, onChange: onChange)
        }
    }
}
