import SwiftUI

/// Chat history (Grok-style side drawer): slides in from the left and dims the chat.
struct ChatHistoryDrawer: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var chat: ChatController
    @State private var shown = false
    @State private var search = ""
    @State private var renaming: ChatConversation?
    @State private var renameText = ""
    @State private var deleting: ChatConversation?
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmBulk = false

    var body: some View {
        GeometryReader { (geo: GeometryProxy) in
            let width: CGFloat = min(geo.size.width * 0.86, 360)
            ZStack(alignment: .leading) {
                Theme.dim
                    .ignoresSafeArea()
                    .opacity(shown ? 1 : 0)
                    .onTapGesture { close() }
                ChatHistoryPanel(search: $search,
                                 onClose: { close() },
                                 onNewChat: { newChat() },
                                 onOpen: { (c: ChatConversation) in open(c) },
                                 onRename: { (c: ChatConversation) in startRename(c) },
                                 onPin: { (c: ChatConversation) in characters.togglePin(c.id) },
                                 onDelete: { (c: ChatConversation) in deleting = c },
                                 onModels: { openModels() },
                                 selecting: $selecting, selection: $selection,
                                 onDeleteSelected: { confirmBulk = true })
                    .frame(width: width)
                    .offset(x: shown ? 0 : -width - 20)
            }
        }
        .themedPrompt(isPresented: renameBinding, title: "Rename chat", text: $renameText, placeholder: "Title",
                      confirmTitle: "Save") {
            if let c = renaming { characters.rename(c.id, to: renameText) }
            renaming = nil
        }
        .themedConfirm(isPresented: deleteBinding, title: "Delete this chat?",
                       message: "The messages and the chat's pictures you didn't save are removed.",
                       confirmTitle: "Delete") {
            if let c = deleting {
                withAnimation(appSpring) { chat.deleteConversations([c.id]) }
            }
            deleting = nil
        }
        .themedConfirm(isPresented: $confirmBulk, title: "Delete \(selection.count) chat\(selection.count == 1 ? "" : "s")?",
                       message: "This can't be undone.", confirmTitle: "Delete") {
            let ids: [UUID] = Array(selection)
            Haptics.light()
            withAnimation(appSpring) {
                chat.deleteConversations(ids)
                selection = []
                selecting = false
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { shown = true }
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { (on: Bool) in if !on { renaming = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { (on: Bool) in if !on { deleting = nil } })
    }

    private func close(then action: (() -> Void)? = nil) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            app.showChatDrawer = false
            action?()
        }
    }

    private func open(_ c: ChatConversation) {
        Haptics.light()
        chat.openConversation(c.id)
        close()
    }

    private func newChat() {
        Haptics.light()
        chat.newChat()
        close()
    }

    private func startRename(_ c: ChatConversation) {
        renameText = c.customTitle ? c.title : ""
        renaming = c
    }

    private func openModels() {
        close {
            app.modelsShowChat = false
            app.showModelsSheet = true
        }
    }
}

/// The drawer itself: search, New chat, grouped chats, Models row.
struct ChatHistoryPanel: View {
    @Binding var search: String
    let onClose: () -> Void
    let onNewChat: () -> Void
    let onOpen: (ChatConversation) -> Void
    let onRename: (ChatConversation) -> Void
    let onPin: (ChatConversation) -> Void
    let onDelete: (ChatConversation) -> Void
    let onModels: () -> Void
    @Binding var selecting: Bool
    @Binding var selection: Set<UUID>
    let onDeleteSelected: () -> Void
    @EnvironmentObject private var characters: CharacterStore

    private var groups: [ChatHistoryGroup] {
        ChatHistoryGroup.make(from: characters.sortedConversations, search: search)
    }

    private var allIDs: [UUID] {
        groups.flatMap { (g: ChatHistoryGroup) -> [UUID] in g.items.map { $0.id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ChatHistoryHeader(selecting: $selecting, selection: $selection, allIDs: allIDs, onClose: onClose)
            ChatSearchField(text: $search)
            if selecting {
                ChatDeleteSelectedButton(count: selection.count, action: onDeleteSelected)
            } else {
                ThemedPillButton(title: "New chat", systemImage: "square.and.pencil", style: .gradient, height: 42,
                                 action: onNewChat)
            }
            ChatHistoryList(groups: groups, currentID: characters.currentConversationID,
                            onOpen: onOpen, onRename: onRename, onPin: onPin, onDelete: onDelete,
                            selecting: selecting, selection: $selection)
            ChatDrawerModelsRow(action: onModels)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            Rectangle()
                .fill(Color(white: 0.06))
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
                .ignoresSafeArea()
        )
    }
}

struct ChatSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textTertiary)
            TextField("Search chats", text: $text)
                .font(.system(size: 15))
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .autocorrectionDisabled(true)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

/// Pinned, Today, Yesterday, Previous 7 days, Older.
struct ChatHistoryGroup: Identifiable {
    let id: String
    let title: String
    let items: [ChatConversation]

    static func make(from list: [ChatConversation], search: String) -> [ChatHistoryGroup] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [ChatConversation] = q.isEmpty ? list : list.filter { (c: ChatConversation) -> Bool in
            if c.title.lowercased().contains(q) { return true }
            return c.messages.contains { $0.text.lowercased().contains(q) }
        }
        let cal = Calendar.current
        let weekAgo = cal.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        var pinned: [ChatConversation] = [], today: [ChatConversation] = [], yesterday: [ChatConversation] = []
        var week: [ChatConversation] = [], older: [ChatConversation] = []
        for c in filtered {
            if c.pinned { pinned.append(c) }
            else if cal.isDateInToday(c.updatedAt) { today.append(c) }
            else if cal.isDateInYesterday(c.updatedAt) { yesterday.append(c) }
            else if c.updatedAt > weekAgo { week.append(c) }
            else { older.append(c) }
        }
        let all: [ChatHistoryGroup] = [
            ChatHistoryGroup(id: "pinned", title: "Pinned", items: pinned),
            ChatHistoryGroup(id: "today", title: "Today", items: today),
            ChatHistoryGroup(id: "yesterday", title: "Yesterday", items: yesterday),
            ChatHistoryGroup(id: "week", title: "Previous 7 days", items: week),
            ChatHistoryGroup(id: "older", title: "Older", items: older)
        ]
        return all.filter { !$0.items.isEmpty }
    }
}

struct ChatHistoryList: View {
    let groups: [ChatHistoryGroup]
    let currentID: UUID?
    let onOpen: (ChatConversation) -> Void
    let onRename: (ChatConversation) -> Void
    let onPin: (ChatConversation) -> Void
    let onDelete: (ChatConversation) -> Void
    var selecting: Bool = false
    @Binding var selection: Set<UUID>

    var body: some View {
        if groups.isEmpty {
            Text("No chats yet.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 20)
        } else {
            List {
                ForEach(groups) { (group: ChatHistoryGroup) in
                    Section {
                        ForEach(group.items) { (c: ChatConversation) in
                            row(c)
                        }
                    } header: {
                        Text(group.title.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 10)
        }
    }

    private func row(_ c: ChatConversation) -> some View {
        ChatHistoryRow(conversation: c, selected: !selecting && c.id == currentID,
                       checked: selecting ? selection.contains(c.id) : nil)
            .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .contentShape(Rectangle())
            .onTapGesture { tap(c) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button { onDelete(c) } label: { Label("Delete", systemImage: "trash") }
                    .tint(Theme.danger)
                Button { onPin(c) } label: { Label(c.pinned ? "Unpin" : "Pin", systemImage: c.pinned ? "pin.slash" : "pin") }
                    .tint(Color(white: 0.3))
                Button { onRename(c) } label: { Label("Rename", systemImage: "pencil") }
                    .tint(Color(white: 0.22))
            }
            .contextMenu {
                Button { onRename(c) } label: { Label("Rename", systemImage: "pencil") }
                Button { onPin(c) } label: { Label(c.pinned ? "Unpin" : "Pin", systemImage: c.pinned ? "pin.slash" : "pin") }
                Button(role: .destructive) { onDelete(c) } label: { Label("Delete", systemImage: "trash") }
            }
            .tint(Color.primary)
    }

    /// Select mode: a tap toggles the checkmark; otherwise it opens the chat.
    private func tap(_ c: ChatConversation) {
        guard selecting else { onOpen(c); return }
        Haptics.light()
        if selection.contains(c.id) { selection.remove(c.id) } else { selection.insert(c.id) }
    }
}

/// Avatar, title, last message, time.
struct ChatHistoryRow: View {
    let conversation: ChatConversation
    let selected: Bool
    /// Select mode: checked or not (nil = not selecting).
    var checked: Bool? = nil
    @EnvironmentObject private var characters: CharacterStore

    private var timeText: String {
        let d = conversation.updatedAt
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }

    var body: some View {
        HStack(spacing: 10) {
            if let on = checked {
                ChatSelectCheck(on: on)
            }
            ChatAvatar(character: characters.effectiveCharacter(conversation: conversation.id) ?? characters.character(conversation.characterID), size: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if conversation.pinned {
                        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.textTertiary)
                    }
                    Text(conversation.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(timeText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
                Text(conversation.preview)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
            }
        }
    }
}

/// "Models" at the bottom of the drawer (Models stays reachable from Chat).
struct ChatDrawerModelsRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 24)
                Text("Models")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/// "Chats" + Select + close; in select mode "Select all" and "Cancel".
struct ChatHistoryHeader: View {
    @Binding var selecting: Bool
    @Binding var selection: Set<UUID>
    let allIDs: [UUID]
    let onClose: () -> Void

    private var allSelected: Bool { !allIDs.isEmpty && Set(allIDs).isSubset(of: selection) }

    var body: some View {
        HStack(spacing: 8) {
            Text(selecting ? "\(selection.count) selected" : "Chats")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if selecting {
                ChatHeaderPill(title: allSelected ? "Select none" : "Select all") {
                    Haptics.light()
                    selection = allSelected ? [] : Set(allIDs)
                }
                ChatHeaderPill(title: "Cancel") {
                    withAnimation(appSpring) {
                        selecting = false
                        selection = []
                    }
                }
            } else {
                ChatHeaderPill(title: "Select") {
                    Haptics.light()
                    withAnimation(appSpring) { selecting = true }
                }
                .disabled(allIDs.isEmpty)
                ThemedCloseButton(action: onClose)
            }
        }
    }
}

/// A small glass pill in the drawer header.
struct ChatHeaderPill: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }
}

/// "Delete (N)" (red, off until something is selected).
struct ChatDeleteSelectedButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        ThemedPillButton(title: "Delete (\(count))", systemImage: "trash", style: .destructive, height: 42, action: action)
            .disabled(count == 0)
            .opacity(count == 0 ? 0.45 : 1)
    }
}

/// The round checkmark in select mode (gradient when checked).
struct ChatSelectCheck: View {
    let on: Bool

    var body: some View {
        ZStack {
            if on {
                Circle().fill(Theme.accentGradient)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white)
            } else {
                Circle().stroke(Theme.textTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 22, height: 22)
    }
}
