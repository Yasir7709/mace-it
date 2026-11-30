import SwiftUI
import UIKit

/// Chat tab: character picker, conversation with pictures, composer.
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
    @State private var confirmNewChat = false

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(onCreate: { editing = ChatCharacter.blank() },
                       onEdit: { (c: ChatCharacter) in editing = c },
                       onNewChat: { confirmNewChat = true })
            if chatModels.installed.isEmpty {
                ChatModelBanner {
                    app.modelsShowChat = true
                    app.showModelsSheet = true
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
            }
            ChatMessagesList(entries: characters.entries(for: characters.selectedID),
                             character: characters.selected)
            ChatComposer(characterName: characters.selected?.name ?? "")
        }
        .background(Color.black)
        .sheet(item: $editing) { (c: ChatCharacter) in
            CharacterEditor(original: c)
                .withAppStores(app: app, settings: settingsStore, models: models,
                               gallery: gallery, photos: photos, generator: generator)
                .appSheetStyle(detents: [.large])
        }
        .confirmationDialog("Start a new chat?", isPresented: $confirmNewChat, titleVisibility: .visible) {
            Button("New chat", role: .destructive) { chat.newChat() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current conversation with \(characters.selected?.name ?? "this character") is cleared. Pictures stay in the Gallery.")
        }
        .onAppear { chat.appeared() }
    }
}

// MARK: - Header

struct ChatHeader: View {
    let onCreate: () -> Void
    let onEdit: (ChatCharacter) -> Void
    let onNewChat: () -> Void
    @EnvironmentObject private var characters: CharacterStore

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(characters.characters) { (c: ChatCharacter) in
                    Button {
                        characters.selectedID = c.id
                    } label: {
                        if c.id == characters.selectedID { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                    }
                }
                Divider()
                Button(action: onCreate) { Label("Create character", systemImage: "person.badge.plus") }
                if let c = characters.selected {
                    Button { onEdit(c) } label: { Label("Edit \(c.name)", systemImage: "pencil") }
                }
            } label: {
                ChatCharacterLabel(character: characters.selected)
            }
            Spacer(minLength: 6)
            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(.ultraThinMaterial))
                    .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("New chat")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

struct ChatCharacterLabel: View {
    let character: ChatCharacter?
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var engine: ChatEngine
    @EnvironmentObject private var chatModels: ChatModelStore

    private var statusText: String {
        if !chat.status.isEmpty { return chat.status }
        if chat.isReplying { return "typing…" }
        guard let m = chatModels.activeModel else { return "No chat model" }
        return engine.loadedRepo == m.repo ? "Online · \(m.name)" : m.name
    }

    var body: some View {
        HStack(spacing: 10) {
            ChatAvatar(character: character, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(character?.name ?? "Character")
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
            if let url = character?.avatarURL, let image = UIImage(contentsOfFile: url.path) {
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

struct ChatMessagesList: View {
    let entries: [ChatEntry]
    let character: ChatCharacter?
    @EnvironmentObject private var chat: ChatController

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
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: entries.count) { (_: Int, _: Int) in scrollDown(proxy) }
            .onChange(of: entries.last?.text ?? "") { (_: String, _: String) in scrollDown(proxy, animated: false) }
            .onChange(of: entries.last?.imageStatus) { (_: ChatImageStatus?, _: ChatImageStatus?) in scrollDown(proxy) }
            .onAppear { scrollDown(proxy, animated: false) }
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

struct ChatEmptyState: View {
    let character: ChatCharacter?

    var body: some View {
        VStack(spacing: 10) {
            ChatAvatar(character: character, size: 72)
            Text("Say hi to \(character?.name ?? "your character")")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("Everything runs on this iPhone. Ask for a selfie or a photo and a picture appears in the chat.")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }
}

/// One message: user bubble (right) or reply bubble + optional Imagine card (left).
struct ChatEntryView: View {
    let entry: ChatEntry
    let character: ChatCharacter?
    let writing: Bool

    var body: some View {
        switch entry.role {
        case .user:
            UserBubble(entry: entry)
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                AssistantBubble(text: entry.text, writing: writing, character: character)
                if entry.imageStatus != nil {
                    ChatImagineCard(entry: entry)
                        .padding(.leading, 36)
                }
            }
        }
    }
}

struct UserBubble: View {
    let entry: ChatEntry

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let file = entry.photoFile,
               let image = UIImage(contentsOfFile: CharacterStore.attachmentsFolder.appendingPathComponent(file).path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 150, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if !entry.text.isEmpty {
                Text(entry.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.2)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 50)
    }
}

struct AssistantBubble: View {
    let text: String
    let writing: Bool
    let character: ChatCharacter?

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ChatAvatar(character: character, size: 28)
            Group {
                if text.isEmpty && writing {
                    TypingIndicator()
                } else {
                    Text(text)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.11)))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 1))
            Spacer(minLength: 40)
        }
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

/// The picture under a reply: progress while it's made, then the image (tap to open).
struct ChatImagineCard: View {
    let entry: ChatEntry
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var chat: ChatController

    private var galleryItem: GalleryItem? {
        guard let f = entry.imageFile else { return nil }
        return gallery.items.first { $0.id == f }
    }

    private var isActive: Bool { generator.isGenerating && generator.activeTag == entry.tag }

    private var ratio: CGFloat {
        if let item = galleryItem {
            return CGFloat(max(1, item.metadata.width)) / CGFloat(max(1, item.metadata.height))
        }
        if isActive { return CGFloat(max(1, generator.activeWidth)) / CGFloat(max(1, generator.activeHeight)) }
        return 2.0 / 3.0
    }

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(width: 230)
            .overlay(content)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .overlay(alignment: .topLeading) { ChatImagineBadge() }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture { open() }
    }

    @ViewBuilder
    private var content: some View {
        switch entry.imageStatus {
        case .done?:
            if let item = galleryItem {
                ThumbnailView(url: item.imageURL, maxPixel: 600)
            } else {
                ChatImageNote(icon: "photo", text: "The picture was deleted from the Gallery.", retry: nil)
            }
        case .failed?:
            ChatImageNote(icon: "exclamationmark.triangle", text: entry.imageNote ?? "The picture failed.",
                          retry: entry.scenePrompt == nil ? nil : { chat.retryPicture(entry) })
        case .refused?:
            ChatImageNote(icon: "hand.raised", text: entry.imageNote ?? "No picture.", retry: nil)
        case .queued?:
            ChatImageProgress(active: isActive, queued: generator.isQueued(tag: entry.tag))
        case nil:
            EmptyView()
        }
    }

    private func open() {
        if let item = galleryItem { app.viewerItem = item }
    }
}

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
    @EnvironmentObject private var generator: GenerationController
    @State private var pulse = false

    private var job: GenerationJob? { active ? generator.jobs.first : nil }

    private var text: String {
        if queued { return "Queued" }
        guard let j = job else { return "Starting…" }
        if j.step == 0 { return generator.statusText.isEmpty ? "Starting…" : generator.statusText }
        return "Sampling… \(j.step)/\(j.total)"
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
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let j = job {
                    ProgressView(value: Double(j.step), total: Double(max(1, j.total)))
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
