import SwiftUI

/// Settings › Chat: "Assistant model" and "Character model".
struct ChatModelPickers: View {
    @ObservedObject private var chatModels: ChatModelStore = ChatModelStore.shared
    @ObservedObject private var pcChat: PCChat = PCChat.shared

    private var assistantItems: [ThemedMenuItem] {
        let onPC: Bool = pcChat.pcModel(for: .assistant) != nil
        var items: [ThemedMenuItem] = pcChat.pcMenuItems(for: .assistant)
        items.append(ThemedMenuItem(title: "Automatic", subtitle: "Qwen3.5 4B when installed",
                                    selected: !onPC && chatModels.assistantRepo == nil,
                                    action: { pcChat.choose(nil, for: .assistant); chatModels.assistantRepo = nil }))
        for m in chatModels.installed {
            items.append(ThemedMenuItem(title: m.name, subtitle: m.hasVision ? "Can see images" : nil,
                                        selected: !onPC && chatModels.assistantRepo == m.repo,
                                        action: { pcChat.choose(nil, for: .assistant); chatModels.clearUnsupported(m.repo); chatModels.assistantRepo = m.repo }))
        }
        return items
    }

    private var helperItems: [ThemedMenuItem] {
        let onPC: Bool = pcChat.pcModel(for: .helper) != nil
        var items: [ThemedMenuItem] = pcChat.pcMenuItems(for: .helper)
        items.append(ThemedMenuItem(title: "Automatic", subtitle: "Smallest uncensored model (fastest)",
                                    selected: !onPC && chatModels.helperRepo == nil,
                                    action: { pcChat.choose(nil, for: .helper); chatModels.helperRepo = nil }))
        for m in chatModels.installed {
            items.append(ThemedMenuItem(title: m.name, subtitle: AppPaths.formatBytes(m.sizeBytes) + (m.hasVision ? " · can see images" : ""),
                                        selected: !onPC && chatModels.helperRepo == m.repo,
                                        action: { pcChat.choose(nil, for: .helper); chatModels.clearUnsupported(m.repo); chatModels.helperRepo = m.repo }))
        }
        return items
    }

    private var characterItems: [ThemedMenuItem] {
        let onPC: Bool = pcChat.pcModel(for: .character) != nil
        var items: [ThemedMenuItem] = pcChat.pcMenuItems(for: .character)
        for m in chatModels.installed {
            items.append(ThemedMenuItem(title: m.name, subtitle: m.hasVision ? "Can see images" : nil,
                                        selected: !onPC && chatModels.activeModel?.repo == m.repo,
                                        action: { pcChat.choose(nil, for: .character); chatModels.clearUnsupported(m.repo); chatModels.selectedRepo = m.repo }))
        }
        return items
    }

    private func label(_ role: PCChatRole, _ local: InstalledChatModel?) -> String {
        pcChat.pcModel(for: role).map { pcChat.serverName + " · " + $0 } ?? (local?.name ?? "None")
    }

    var body: some View {
        CompactRow(title: "Assistant model", topic: nil) {
            ThemedMenu(items: assistantItems, title: "Assistant model") {
                ThemedMenuLabel(text: label(.assistant, chatModels.assistantModel))
            }
        }
        CompactRow(title: "Prompt helper model", topic: nil) {
            ThemedMenu(items: helperItems, title: "Prompt helper model") {
                ThemedMenuLabel(text: label(.helper, chatModels.helperModel))
            }
        }
        CompactRow(title: "Character model", topic: nil) {
            ThemedMenu(items: characterItems, title: "Character model") {
                ThemedMenuLabel(text: label(.character, chatModels.activeModel))
            }
        }
        SettingsNote(text: "Characters default to a 4B abliterated model. 3B models are fast but weaker at roleplay.")
    }
}

/// "Assistant instructions" / "Memory": 2-line preview + an editor sheet.
struct AssistantTextRow: View {
    enum Kind { case instructions, memory, helper }
    let kind: Kind
    @ObservedObject private var settings: AssistantSettings = AssistantSettings.shared
    @State private var editing = false

    private var title: String {
        switch kind {
        case .instructions: return "Assistant instructions"
        case .memory: return "Memory"
        case .helper: return "Prompt helper instructions"
        }
    }
    private var text: String {
        switch kind {
        case .instructions: return settings.instructions
        case .memory: return settings.memory
        case .helper: return settings.helperInstructions
        }
    }
    private var placeholder: String {
        kind == .memory ? "Nothing yet · facts you share in Assistant chats appear here" : "Default instructions"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CompactRow(title: title, topic: nil) {
                Button("Edit") { editing = true }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .buttonStyle(.plain)
            }
            NegativePreviewText(text: text, placeholder: placeholder)
                .onTapGesture { editing = true }
                .padding(.bottom, 10)
        }
        .sheet(isPresented: $editing) {
            AssistantTextEditor(kind: kind)
                .settingsSheetStyle()
                .presentationDetents([.large])
        }
    }
}

struct AssistantTextEditor: View {
    let kind: AssistantTextRow.Kind
    @ObservedObject private var settings: AssistantSettings = AssistantSettings.shared
    @Environment(\.dismiss) private var dismiss

    private var binding: Binding<String> {
        switch kind {
        case .instructions: return Binding(get: { settings.instructions }, set: { (v: String) in settings.instructions = v })
        case .memory: return Binding(get: { settings.memory }, set: { (v: String) in settings.memory = v })
        case .helper: return Binding(get: { settings.helperInstructions }, set: { (v: String) in settings.helperInstructions = v })
        }
    }

    private var sheetTitle: String {
        switch kind {
        case .instructions: return "Assistant instructions"
        case .memory: return "Memory"
        case .helper: return "Prompt helper instructions"
        }
    }

    private var hint: String {
        switch kind {
        case .instructions: return "The Assistant's system prompt. {date} becomes today's date. Characters don't use it."
        case .memory: return "Short facts the Assistant remembers about you (name, preferences). Added to its instructions; updated every few messages."
        case .helper: return "How the Prompt helper (the wand in Imagine) writes prompts. The app still keeps them in English, moves negations to the negative and adds the model's quality tags."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: sheetTitle) { dismiss() }
            Text(hint)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 16)
            TextEditor(text: binding)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(10)
                .modifier(SettingsCardChrome())
                .padding(.horizontal, 16)
            HStack(spacing: 8) {
                switch kind {
                case .instructions: NegativeChip(title: "Default") { settings.resetInstructions() }
                case .memory: NegativeChip(title: "Clear") { settings.memory = "" }
                case .helper: NegativeChip(title: "Default") { settings.helperInstructions = PromptHelper.defaultInstructions }
                }
            }
            .padding(.horizontal, 16)
            ThemedPillButton(title: "Done", style: .gradient) { dismiss() }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
    }
}
