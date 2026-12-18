import SwiftUI
import UIKit

/// Chat tab: character picker, the open conversation with pictures, composer.
/// The ☰ button (top bar) opens the chat history drawer.
struct ChatView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var photos: RecentPhotosStore
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var chatModels: ChatModelStore
    @EnvironmentObject private var chat: ChatController
    @State private var editing: ChatCharacter?

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(onCreate: { editing = ChatCharacter.blank() },
                       onEdit: { (c: ChatCharacter) in editing = c },
                       onNewChat: { withAnimation(appSpring) { chat.newChat() } })
            if chatModels.installed.isEmpty
                && !PCChat.shared.usesPC(characters.currentCharacter?.isAssistantChat == true ? .assistant : .character) {
                ChatModelBanner {
                    app.modelsShowChat = true
                    app.showModelsSheet = true
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
            }
            ChatMessagesList(entries: characters.currentEntries,
                             character: characters.currentCharacter,
                             conversationID: characters.currentConversationID)
            PCStuckCard()
                .padding(.horizontal, 12)
            ChatComposer(characterName: characters.currentCharacter?.name ?? "")
        }
        .background(Color.black)
        .sheet(item: $editing) { (c: ChatCharacter) in
            CharacterEditor(original: c)
                .withAppStores(app: app, settings: settingsStore, models: models,
                               gallery: gallery, photos: photos, generator: generator)
                .themedSheetStyle(detents: [.large])
        }
        .onAppear { chat.appeared() }
        .onChange(of: chat.notice) { (_: ChatNotice?, n: ChatNotice?) in showNotice(n) }
    }

    /// "Filled in Jawahir's details — tap to edit", "Saved Layla as a character".
    private func showNotice(_ n: ChatNotice?) {
        guard let n = n else { return }
        chat.notice = nil
        if let id = n.editCharacterID, let c = characters.character(id) {
            app.showToast(n.text, actionTitle: "Edit") { editing = c }
        } else {
            app.showToast(n.text)
        }
    }
}

// MARK: - Header

struct ChatHeader: View {
    let onCreate: () -> Void
    let onEdit: (ChatCharacter) -> Void
    let onNewChat: () -> Void
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var chat: ChatController
    @ObservedObject private var picSettings: ChatPictureSettings = ChatPictureSettings.shared
    @State private var showPictureSettings = false
    @State private var showCharacters = false
    @State private var showPicker = false

    /// Every character the same way (avatar + name, the selected one checked), then actions.
    private var items: [ThemedMenuItem] {
        // Assistant first, then Mia (random), then saved characters.
        let ordered: [ChatCharacter] = characters.characters.sorted { (a: ChatCharacter, b: ChatCharacter) -> Bool in
            func rank(_ c: ChatCharacter) -> Int { c.isAssistantChat ? 0 : (c.makesRandomPersonas ? 1 : 2) }
            return rank(a) < rank(b)
        }
        var list: [ThemedMenuItem] = ordered.map { (c: ChatCharacter) -> ThemedMenuItem in
            let subtitle: String = c.isAssistantChat ? "Smart AI assistant" : (c.makesRandomPersonas ? "A random girl every chat" : "\(c.age)")
            return ThemedMenuItem(title: c.name, subtitle: subtitle, selected: c.id == characters.selectedID,
                                  leading: AnyView(ChatAvatar(character: c, size: 26)),
                                  action: { chat.selectCharacter(c.id) })
        }
        list.append(ThemedMenuItem.divider())
        list.append(ThemedMenuItem(title: "Create character", systemImage: "person.badge.plus", action: onCreate))
        list.append(ThemedMenuItem(title: "Characters…", subtitle: "Edit, select and delete", systemImage: "person.2",
                                   action: { showCharacters = true }))
        if let p = characters.currentPersona, let id = characters.currentConversationID {
            list.append(ThemedMenuItem(title: "Save as character", subtitle: "Keep this \(p.vibe) (\(p.background)) as a character",
                                       systemImage: "person.crop.circle.badge.plus",
                                       action: { chat.savePersonaAsCharacter(conversationID: id) }))
        }
        if let c = characters.selected, !c.isAssistantChat {
            list.append(ThemedMenuItem(title: "Edit \(c.name)", systemImage: "pencil", action: { onEdit(c) }))
            list.append(contentsOf: pictureItems)
        }
        return list
    }

    /// This chat's picture mode (Off / When I ask / Every reply) and picture engine.
    private var pictureItems: [ThemedMenuItem] {
        let conv: UUID? = characters.currentConversationID
        let mode: ChatPictureMode = picSettings.mode(conv)
        let engine: ChatPictureEngine = picSettings.engine(conv)
        _ = picSettings.version
        var list: [ThemedMenuItem] = [ThemedMenuItem.divider(),
                                      ThemedMenuItem(title: "Pictures in this chat", systemImage: "camera", disabled: true)]
        for m in ChatPictureMode.allCases {
            list.append(ThemedMenuItem(title: m.title, selected: m == mode, action: { picSettings.setMode(m, conv) }))
        }
        list.append(ThemedMenuItem(title: "Pictures in chat", systemImage: "cpu", disabled: true))
        list.append(ThemedMenuItem(title: "SDXL only", subtitle: "Fast · same model every picture",
                                   selected: engine == .sdxl, action: { picSettings.setEngine(.sdxl, conv); chat.warmUpPictures() }))
        list.append(ThemedMenuItem(title: "SDXL + Qwen edits", subtitle: "Slower when switching",
                                   selected: engine == .sdxlQwen, action: { picSettings.setEngine(.sdxlQwen, conv); chat.warmUpPictures() }))
        list.append(ThemedMenuItem.note(ChatPictureEngine.note))
        list.append(ThemedMenuItem(title: "Chat picture settings…", subtitle: picSettings.config(conv) == nil ? "Character's settings" : "This chat's own settings",
                                   systemImage: "slider.horizontal.3", action: { showPictureSettings = true }))
        return list
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: { Haptics.light(); KeyboardHider.hide(); showPicker = true }) {
                ChatCharacterLabel(character: characters.currentCharacter, vibe: characters.currentPersona?.vibe)
            }
            .buttonStyle(PressableStyle())
            Spacer(minLength: 6)
            ChatModelChip(assistant: characters.currentCharacter?.isAssistantChat == true)
            if let c = characters.currentCharacter, !c.isAssistantChat, characters.currentConversationID != nil {
                Button(action: { Haptics.light(); showPictureSettings = true }) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(.ultraThinMaterial))
                        .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Chat settings")
            }
            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(.ultraThinMaterial))
                    .overlay(Circle().stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("New chat")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .sheet(isPresented: $showPicker) {
            CharacterPickerSheet(onCreate: onCreate, onManage: { showCharacters = true }, onEdit: onEdit,
                                 onClose: { showPicker = false })
                .environmentObject(characters)
                .environmentObject(chat)
                .themedSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $showCharacters) {
            CharactersManageSheet(onClose: { showCharacters = false }, onEdit: onEdit)
                .themedSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $showPictureSettings) {
            if let id = characters.currentConversationID {
                ChatPictureSettingsSheet(conversationID: id, character: characters.currentCharacter,
                                         onClose: { showPictureSettings = false })
                    .themedSheetStyle(detents: [.large])
            }
        }
    }
}

struct ChatCharacterLabel: View {
    let character: ChatCharacter?
    @ObservedObject private var pcLink: PCLink = PCLink.shared
    @ObservedObject private var videos: VideoController = VideoController.shared
    /// Mia: this chat's vibe ("gamer girl"), shown as "Mia · gamer girl".
    var vibe: String? = nil
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var engine: ChatEngine
    @EnvironmentObject private var chatModels: ChatModelStore

    private var statusText: String {
        if !chat.status.isEmpty { return chat.status }
        if videos.isBusy, character?.isAssistantChat != true { return "\(character?.name ?? "She") is recording a video…" }
        if chat.isReplying { return "typing…" }
        if pcLink.warming { return "Warming up \(pcLink.serverName)…" }
        let role: PCChatRole = character?.isAssistantChat == true ? .assistant : .character
        if let pc = PCChat.shared.pcModel(for: role) { return PCChat.shared.serverName + " · " + pc }
        guard let m = chat.currentChatModel else { return "No chat model" }
        return engine.loadedRepo == m.repo ? "Online · \(m.name)" : m.name
    }

    var body: some View {
        HStack(spacing: 10) {
            ChatAvatar(character: character, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(vibe.map { "\(character?.name ?? "Mia") · \($0)" } ?? (character?.name ?? "Character"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.textTertiary)
                }
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Round avatar (picture, or the first letter on a gradient).
struct ChatAvatar: View {
    let character: ChatCharacter?
    let size: CGFloat

    var body: some View {
        ZStack {
            if character?.isAssistantChat == true {
                Circle().fill(Theme.accentGradient)
                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(Color.white)
            } else if let url = character?.avatarURL, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(Theme.accentGradient).opacity(0.8)
                Text(String((character?.name ?? "?").prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(Color.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
    }
}

/// Shown until a chat model is downloaded.
struct ChatModelBanner: View {
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 18))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Download a chat model to start")
                    .font(.system(size: 14, weight: .semibold))
                Text("Qwen2.5 3B (~1.8 GB) runs fully on this iPhone.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 4)
            SmallPillButton(title: "Get", systemImage: "arrow.down.circle", filled: true, action: action)
        }
        .padding(12)
        .modifier(CardChrome(selected: false))
    }
}

// MARK: - Messages

/// The messages. Scrolling is free while a reply streams: the list only follows new text
/// when you're at the bottom; scroll up and it stops (a "jump to bottom" button appears).
/// A message you send is pinned near the top while the reply grows below it.
struct ChatMessagesList: View {
    let entries: [ChatEntry]
    let character: ChatCharacter?
    /// Opening another chat scrolls to its bottom.
    let conversationID: UUID?
    @EnvironmentObject private var chat: ChatController
    /// Auto-follow new text (only while at the bottom).
    @State private var following = true
    @State private var atBottom = true
    @State private var interacting = false
    /// New text arrived while not following (dot on the jump button).
    @State private var newContent = false
    /// The sent message is held near the top; extra space below lets it stay there.
    @State private var pinnedID: UUID?
    @State private var viewHeight: CGFloat = 600

    var body: some View {
        ScrollViewReader { (proxy: ScrollViewProxy) in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if entries.isEmpty {
                        ChatEmptyState(character: character)
                    }
                    ForEach(entries) { (entry: ChatEntry) in
                        ChatEntryView(entry: entry, character: character,
                                      writing: chat.writingID == entry.id)
                            .id(entry.id)
                    }
                    Color.clear.frame(height: 4).id("chat-bottom")
                    if pinnedID != nil {
                        Color.clear.frame(height: max(0, viewHeight * 0.6))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            // Tapping outside a text field hides the keyboard.
            .simultaneousGesture(TapGesture().onEnded { KeyboardHider.hide() })
            .onScrollGeometryChange(for: Bool.self, of: { (g: ScrollGeometry) -> Bool in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 60
            }, action: { (_: Bool, bottom: Bool) in
                atBottom = bottom
                // Scrolled up by hand: stop following. Back at the bottom by yourself: follow again.
                if !bottom && interacting { following = false }
                if bottom && interacting {
                    pinnedID = nil
                    resumeFollowing()
                }
            })
            .onScrollGeometryChange(for: CGFloat.self, of: { (g: ScrollGeometry) -> CGFloat in g.containerSize.height },
                                    action: { (_: CGFloat, h: CGFloat) in viewHeight = h })
            .onScrollPhaseChange { (_: ScrollPhase, phase: ScrollPhase) in
                let touching: Bool = phase == .interacting || phase == .decelerating || phase == .tracking
                if touching && !interacting && !atBottom { following = false }
                if phase == .interacting { following = atBottom && following }
                interacting = touching
                if !touching && atBottom && pinnedID == nil { resumeFollowing() }
            }
            .onChange(of: entries.count) { (old: Int, new: Int) in
                entriesChanged(old: old, new: new, proxy: proxy)
            }
            .onChange(of: entries.last?.text ?? "") { (_: String, _: String) in contentGrew(proxy) }
            .onChange(of: entries.last?.imageStatus) { (_: ChatImageStatus?, _: ChatImageStatus?) in contentGrew(proxy) }
            .onAppear { scrollDown(proxy, animated: false) }
            .onChange(of: conversationID) { (_: UUID?, _: UUID?) in
                pinnedID = nil
                resumeFollowing()
                DispatchQueue.main.async { scrollDown(proxy, animated: false) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !following && !atBottom {
                    JumpToBottomButton(hasNew: newContent) {
                        pinnedID = nil
                        resumeFollowing()
                        scrollDown(proxy)
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(appSpring, value: following || atBottom)
        }
    }

    private func resumeFollowing() {
        following = true
        newContent = false
    }

    /// You sent a message: pin it near the top (the reply grows below it); otherwise follow
    /// only when already following.
    private func entriesChanged(old: Int, new: Int, proxy: ScrollViewProxy) {
        guard new > old else { return }
        let lastUser: ChatEntry? = entries.last(where: { $0.role == .user })
        let justSent: Bool = lastUser.map { (u: ChatEntry) -> Bool in
            Date().timeIntervalSince(u.createdAt) < 3 && entries.suffix(3).contains { $0.id == u.id }
        } ?? false
        if justSent, let u = lastUser {
            pinnedID = u.id
            following = false
            newContent = false
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(u.id, anchor: .top) }
            }
            return
        }
        contentGrew(proxy)
    }

    /// Streaming text or a picture card: follow only when following (never jump otherwise).
    private func contentGrew(_ proxy: ScrollViewProxy) {
        if following && pinnedID == nil && !interacting {
            scrollDown(proxy, animated: false)
        } else if !atBottom {
            newContent = true
        }
    }

    private func scrollDown(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("chat-bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
    }
}

/// Round "jump to bottom" button with a dot while new text arrives.
struct JumpToBottomButton: View {
    let hasNew: Bool
    let action: () -> Void
    @State private var pulse = false

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.4), radius: 8, y: 3)
                .overlay(alignment: .topTrailing) {
                    if hasNew {
                        Circle()
                            .fill(Theme.accentGradient)
                            .frame(width: 10, height: 10)
                            .scaleEffect(pulse ? 1.25 : 0.85)
                            .onAppear {
                                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
                            }
                    }
                }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Jump to the newest message")
    }
}

struct ChatEmptyState: View {
    let character: ChatCharacter?
    @ObservedObject private var pcChat: PCChat = PCChat.shared

    private var onPC: Bool { pcChat.usesPC(character?.isAssistantChat == true ? .assistant : .character) }

    var body: some View {
        VStack(spacing: 10) {
            ChatAvatar(character: character, size: 72)
            Text("Say hi to \(character?.name ?? "your character")")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(onPC ? "Runs on your PC. Ask for a selfie or a photo and a picture appears in the chat."
                      : "Everything runs on this iPhone. Ask for a selfie or a photo and a picture appears in the chat.")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 30)
            if let greeting = character?.greeting?.trimmingCharacters(in: .whitespacesAndNewlines), !greeting.isEmpty {
                // The greeting becomes the first message when you send yours.
                AssistantBubble(text: greeting, writing: false, character: character)
                    .padding(.top, 24)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }
}

/// Three dots that pulse while the reply starts.
struct TypingIndicator: View {
    @State private var phase = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { (i: Int) in
                Circle()
                    .fill(Color.white.opacity(0.7))
                    .frame(width: 7, height: 7)
                    .scaleEffect(phase ? 1 : 0.55)
                    .opacity(phase ? 1 : 0.4)
                    .animation(.easeInOut(duration: 0.55).repeatForever().delay(Double(i) * 0.18), value: phase)
            }
        }
        .frame(height: 18)
        .onAppear { phase = true }
        .accessibilityLabel("Typing")
    }
}

// MARK: - Imagine card

struct ChatImagineBadge: View {
    var body: some View {
        Label("Imagine", systemImage: "sparkles")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.black.opacity(0.45)))
            .padding(8)
    }
}

/// Live preview + "Sampling… 4/20" while the picture is being made.
struct ChatImageProgress: View {
    let active: Bool
    let queued: Bool
    /// Shown before the picture starts (e.g. "taking the pic…").
    var note: String? = nil
    @EnvironmentObject private var generator: GenerationController
    @State private var pulse = false

    private var job: GenerationJob? { active ? generator.jobs.first : nil }

    /// One line through the stages: Writing prompt… → Getting ready… → Sampling 2/8 → Finishing.
    private var text: String {
        if queued { return "Queued" }
        guard let j = job else {
            if active && !generator.statusText.isEmpty { return generator.statusText }
            return note ?? "Writing prompt…"
        }
        if j.step == 0 { return generator.statusText.isEmpty ? "Getting ready…" : generator.statusText }
        if j.step >= j.total { return "Finishing…" }
        return "Sampling \(j.step)/\(j.total)"
    }

    /// 0 writing the prompt, 1 getting ready, 2 sampling, 3 finishing.
    private var stage: Int {
        guard let j = job else { return 0 }
        if j.step == 0 { return 1 }
        return j.step >= j.total ? 3 : 2
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let preview = job?.preview {
                Image(uiImage: preview).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(white: 0.12), Color(white: pulse ? 0.2 : 0.08)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(text)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    ChatStageDots(stage: stage)
                }
                if let j = job {
                    ProgressView(value: Double(j.step), total: Double(max(1, j.total)))
                        .tint(Theme.accent)
                } else {
                    // Not started yet: a gently moving bar, so it never looks stuck.
                    ProgressView(value: pulse ? 0.35 : 0.08)
                        .tint(Theme.accent)
                }
            }
            .foregroundStyle(Color.white)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.7)],
                                       startPoint: .top, endPoint: .bottom))
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

/// Four small dots: which stage of the picture is running.
struct ChatStageDots: View {
    let stage: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<4, id: \.self) { (i: Int) in
                Circle()
                    .fill(i <= stage ? Color.white : Color.white.opacity(0.25))
                    .frame(width: 5, height: 5)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ChatImageNote: View {
    let icon: String
    let text: String
    let retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Theme.textTertiary)
            Text(text)
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.textSecondary)
            if let retry = retry {
                SmallPillButton(title: "Retry", systemImage: "arrow.clockwise", filled: true, action: retry)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.08))
    }
}
