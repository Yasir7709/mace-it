import SwiftUI

/// The character list: small rows (avatar, name, age), the active one checked with a pencil
/// to edit it; "New character" and "Manage" at the top.
struct CharacterPickerSheet: View {
    let onCreate: () -> Void
    let onManage: () -> Void
    let onEdit: (ChatCharacter) -> Void
    let onClose: () -> Void
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var chat: ChatController

    /// Assistant first, then Mia (random), then saved characters.
    private var ordered: [ChatCharacter] {
        characters.characters.sorted { (a: ChatCharacter, b: ChatCharacter) -> Bool in
            func rank(_ c: ChatCharacter) -> Int { c.isAssistantChat ? 0 : (c.makesRandomPersonas ? 1 : 2) }
            return rank(a) < rank(b)
        }
    }

    var body: some View {
        ThemedSheet(title: "Characters", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        SmallActionPill(title: "New character", systemImage: "plus") { close(then: onCreate) }
                        SmallActionPill(title: "Manage", systemImage: "person.2") { close(then: onManage) }
                        if let p = characters.currentPersona, let id = characters.currentConversationID {
                            SmallActionPill(title: "Save \(p.vibe)", systemImage: "person.crop.circle.badge.plus") {
                                chat.savePersonaAsCharacter(conversationID: id)
                                onClose()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    VStack(spacing: 0) {
                        ForEach(ordered) { (c: ChatCharacter) in
                            CharacterPickRow(character: c, active: c.id == characters.selectedID,
                                             onPick: {
                                                 Haptics.light()
                                                 chat.selectCharacter(c.id)
                                                 onClose()
                                             },
                                             onEdit: { close(then: { onEdit(c) }) })
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }

    /// Closes this sheet first, then opens the next one.
    private func close(then action: @escaping () -> Void) {
        Haptics.light()
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { action() }
    }
}

/// Avatar 36 pt · name · age (small grey) · pencil + checkmark on the active one.
struct CharacterPickRow: View {
    let character: ChatCharacter
    let active: Bool
    let onPick: () -> Void
    let onEdit: () -> Void

    private var subtitle: String {
        if character.isAssistantChat { return "AI assistant" }
        if character.makesRandomPersonas { return "a new girl every chat" }
        return "\(character.age)"
    }

    var body: some View {
        HStack(spacing: 10) {
            ChatAvatar(character: character, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(character.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if active && !character.isAssistantChat {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Edit \(character.name)")
            }
            if active {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.accentGradient)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
    }
}

struct SmallActionPill: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Inside the chat's settings sheet: "Pictures in this chat" and "Pictures in chat".
struct ChatPictureModeRows: View {
    let conversationID: UUID
    @ObservedObject private var picSettings: ChatPictureSettings = ChatPictureSettings.shared

    private var mode: Binding<ChatPictureMode> {
        Binding(get: { _ = picSettings.version; return picSettings.mode(conversationID) },
                set: { (m: ChatPictureMode) in picSettings.setMode(m, conversationID) })
    }

    private var engine: Binding<ChatPictureEngine> {
        Binding(get: { _ = picSettings.version; return picSettings.engine(conversationID) },
                set: { (e: ChatPictureEngine) in
                    picSettings.setEngine(e, conversationID)
                    ChatController.shared.warmUpPictures()
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pictures in this chat").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            ThemedSegmented(options: ChatPictureMode.allCases.map { (m: ChatPictureMode) -> (title: String, value: ChatPictureMode) in
                (title: m.title, value: m)
            }, selection: mode)
            Text("Pictures in chat").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                .padding(.top, 4)
            ThemedSegmented(options: [(title: "SDXL only", value: ChatPictureEngine.sdxl),
                                      (title: "SDXL + Qwen edits", value: ChatPictureEngine.sdxlQwen)],
                            selection: engine)
            Text(ChatPictureEngine.note).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}
