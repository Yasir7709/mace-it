import SwiftUI

/// Chat header › "Characters…": the characters list. Swipe to delete one; "Select" to tick
/// several, "Select all", "Cancel" and "Delete (N)" with one confirmation.
struct CharactersManageSheet: View {
    let onClose: () -> Void
    let onEdit: (ChatCharacter) -> Void
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var chat: ChatController
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmBulk = false
    @State private var deleting: ChatCharacter?

    /// The built-in Assistant can't be deleted.
    private var deletable: [ChatCharacter] { characters.characters.filter { !$0.isAssistantChat } }

    var body: some View {
        ThemedSheet(title: "Characters", onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) {
                CharactersSelectBar(selecting: $selecting, selection: $selection, allIDs: deletable.map { $0.id })
                if selecting {
                    ChatDeleteSelectedButton(count: selection.count) { confirmBulk = true }
                }
                CharactersList(characters: deletable, selecting: selecting, selection: $selection,
                               onOpen: { (c: ChatCharacter) in
                                   onClose()
                                   // The editor opens once this sheet has closed.
                                   DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onEdit(c) }
                               },
                               onDelete: { (c: ChatCharacter) in deleting = c })
            }
            .padding(.horizontal, 16)
        }
        .themedConfirm(isPresented: $confirmBulk,
                       title: "Delete \(selection.count) character\(selection.count == 1 ? "" : "s") and their chats?",
                       message: "This can't be undone.", confirmTitle: "Delete") {
            deleteSelected()
        }
        .themedConfirm(isPresented: deleteBinding, title: "Delete \(deleting?.name ?? "")?",
                       message: "Their chats are removed too. This can't be undone.", confirmTitle: "Delete") {
            if let c = deleting { delete([c]) }
            deleting = nil
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { (on: Bool) in if !on { deleting = nil } })
    }

    private func deleteSelected() {
        let picked: [ChatCharacter] = deletable.filter { selection.contains($0.id) }
        Haptics.light()
        withAnimation(appSpring) {
            delete(picked)
            selection = []
            selecting = false
        }
    }

    private func delete(_ list: [ChatCharacter]) {
        for c in list {
            let convs: [UUID] = characters.conversations.filter { $0.characterID == c.id }.map { $0.id }
            chat.deleteConversations(convs)
            characters.delete(c)
        }
    }
}

/// "N selected · Select all · Cancel" or "Select".
struct CharactersSelectBar: View {
    @Binding var selecting: Bool
    @Binding var selection: Set<UUID>
    let allIDs: [UUID]

    private var allSelected: Bool { !allIDs.isEmpty && Set(allIDs).isSubset(of: selection) }

    var body: some View {
        HStack(spacing: 8) {
            Text(selecting ? "\(selection.count) selected" : "\(allIDs.count) characters")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 6)
            if selecting {
                ChatHeaderPill(title: allSelected ? "Select none" : "Select all") {
                    Haptics.light()
                    selection = allSelected ? [] : Set(allIDs)
                }
                ChatHeaderPill(title: "Cancel") {
                    withAnimation(appSpring) { selecting = false; selection = [] }
                }
            } else {
                ChatHeaderPill(title: "Select") {
                    Haptics.light()
                    withAnimation(appSpring) { selecting = true }
                }
                .disabled(allIDs.isEmpty)
            }
        }
    }
}

struct CharactersList: View {
    let characters: [ChatCharacter]
    let selecting: Bool
    @Binding var selection: Set<UUID>
    let onOpen: (ChatCharacter) -> Void
    let onDelete: (ChatCharacter) -> Void

    var body: some View {
        List {
            ForEach(characters) { (c: ChatCharacter) in
                row(c)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ c: ChatCharacter) -> some View {
        CharacterManageRow(character: c, checked: selecting ? selection.contains(c.id) : nil)
            .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .contentShape(Rectangle())
            .onTapGesture { tap(c) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button { onDelete(c) } label: { Label("Delete", systemImage: "trash") }
                    .tint(Theme.danger)
            }
    }

    private func tap(_ c: ChatCharacter) {
        guard selecting else { onOpen(c); return }
        Haptics.light()
        if selection.contains(c.id) { selection.remove(c.id) } else { selection.insert(c.id) }
    }
}

struct CharacterManageRow: View {
    let character: ChatCharacter
    let checked: Bool?

    var body: some View {
        HStack(spacing: 10) {
            if let on = checked { ChatSelectCheck(on: on) }
            ChatAvatar(character: character, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(character.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(character.makesRandomPersonas ? "A random girl every chat" : "\(character.age)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
            if checked == nil {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}
