import SwiftUI
import UIKit

/// One message: user bubble (right) or reply bubble + optional Imagine card + actions (left).
struct ChatEntryView: View {
    let entry: ChatEntry
    let character: ChatCharacter?
    let writing: Bool

    var body: some View {
        switch entry.role {
        case .user:
            UserMessageView(entry: entry)
        case .assistant:
            AssistantMessageView(entry: entry, character: character, writing: writing)
        }
    }
}

// MARK: - User

struct UserMessageView: View {
    let entry: ChatEntry
    @EnvironmentObject private var chat: ChatController
    /// Tapping the message shows a small "…" button (Copy, Edit, Delete).
    @State private var showsMore = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                if showsMore {
                    UserMessageMoreButton(entry: entry)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                UserBubble(entry: entry)
                    .simultaneousGesture(TapGesture().onEnded {
                        withAnimation(appSpring) { showsMore.toggle() }
                    })
            }
            if let note = entry.note {
                Label(note, systemImage: "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 50)
    }
}

/// The small "…" next to a tapped message: Copy, Edit, Delete.
struct UserMessageMoreButton: View {
    let entry: ChatEntry
    @EnvironmentObject private var chat: ChatController

    private var items: [ThemedMenuItem] {
        [ThemedMenuItem(title: "Copy", systemImage: "doc.on.doc", action: { chat.copy(entry) }),
         ThemedMenuItem(title: "Edit", systemImage: "pencil", disabled: chat.isReplying, action: { chat.startEdit(entry) }),
         ThemedMenuItem(title: "Delete", systemImage: "trash", destructive: true, action: { chat.delete(entry) })]
    }

    var body: some View {
        ThemedMenu(items: items, width: 220) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(Circle().stroke(Theme.border, lineWidth: 1))
        }
        .accessibilityLabel("Message options")
    }
}

struct UserBubble: View {
    let entry: ChatEntry
    @State private var viewing = false

    private var photoURL: URL? {
        entry.photoFile.map { CharacterStore.attachmentsFolder.appendingPathComponent($0) }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let url = photoURL, let image = UIImage(contentsOfFile: url.path) {
                ChatAttachmentImage(image: image)
                    .onTapGesture { viewing = true }
                    .fullScreenCover(isPresented: $viewing) {
                        ChatAttachmentViewer(url: url) { viewing = false }
                    }
            }
            if !entry.text.isEmpty {
                SelectableText(attributed: RichText.plain(entry.text, size: 15, color: Color.white))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.2)))
            }
        }
    }
}

// MARK: - Assistant

struct AssistantMessageView: View {
    let entry: ChatEntry
    let character: ChatCharacter?
    let writing: Bool
    @EnvironmentObject private var chat: ChatController

    /// Never an empty bubble. While a photo card is working there's no extra typing
    /// bubble: the caption appears, then the card.
    private var showBubble: Bool {
        let hasText: Bool = !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasText { return true }
        return writing && entry.imageStatus == nil
    }

    private var isAssistant: Bool { character?.isAssistantChat == true }

    var body: some View {
        if isAssistant {
            AssistantAnswerView(entry: entry, character: character, writing: writing)
        } else {
            characterBody
        }
    }

    private var characterBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            // PC thinking: only in the collapsible "Thought for Xs" row, never in the reply.
            if let thought = entry.thinking, !thought.isEmpty {
                ThoughtRow(thinking: thought, seconds: entry.thinkSeconds, live: false)
                    .padding(.leading, 36)
            }
            if showBubble {
                AssistantBubble(text: entry.text, writing: writing, character: character)
            }
            if !writing && entry.note == PCChat.ranOutNote {
                RanOutOfThinkingNote(entry: entry)
                    .padding(.leading, 36)
            }
            if entry.imageStatus != nil {
                ChatImagineCard(entry: entry)
                    .padding(.leading, 36)
            }
            if entry.videoID != nil || entry.videoPending == true || entry.videoNote != nil {
                ChatVideoBubble(entry: entry)
                    .padding(.leading, 36)
            }
            if !writing {
                ChatReplyActions(entry: entry)
                    .padding(.leading, 36)
            }
        }
    }
}

/// An Assistant answer: thinking row (Think mode), the answer as rich text (no bubble),
/// the picture card, actions, and two follow-up chips under the last answer.
struct AssistantAnswerView: View {
    let entry: ChatEntry
    let character: ChatCharacter?
    let writing: Bool
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var characters: CharacterStore

    private var isLast: Bool { characters.currentEntries.last?.id == entry.id }
    private var hasText: Bool { !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ChatAvatar(character: character, size: 24)
                if writing && !hasText && (entry.thinking ?? "").isEmpty && entry.imageStatus == nil {
                    TypingIndicator()
                }
            }
            if let thought = entry.thinking, !thought.isEmpty {
                ThoughtRow(thinking: thought, seconds: entry.thinkSeconds, live: writing && !hasText)
            }
            if hasText {
                MarkdownView(text: entry.text)
            }
            if !writing && entry.note == PCChat.ranOutNote {
                RanOutOfThinkingNote(entry: entry)
            }
            if entry.imageStatus != nil {
                ChatImagineCard(entry: entry)
            }
            if !writing {
                if entry.helperPositive != nil {
                    UseInImagineButton(entry: entry)
                }
                ChatReplyActions(entry: entry)
                if isLast, let list = entry.suggestions, !list.isEmpty, !chat.isReplying {
                    SuggestionChips(suggestions: list) { (s: String) in chat.sendSuggestion(s) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 8)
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
                    SelectableText(attributed: RichText.plain(text, size: 15, color: Theme.textPrimary))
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

/// Copy · Share · Regenerate · Delete · More, and the reply time on the right.
struct ChatReplyActions: View {
    let entry: ChatEntry
    @EnvironmentObject private var chat: ChatController

    private var moreItems: [ThemedMenuItem] {
        var items: [ThemedMenuItem] = [ThemedMenuItem(title: "Copy text", systemImage: "doc.on.doc", action: { chat.copy(entry) })]
        if let prompt = entry.imagePrompt {
            items.append(ThemedMenuItem(title: "Copy picture prompt", systemImage: "text.quote", action: {
                UIPasteboard.general.string = prompt
                Haptics.light()
            }))
        }
        items.append(ThemedMenuItem(title: "Regenerate", systemImage: "arrow.clockwise", disabled: chat.isReplying,
                                    action: { chat.regenerate(entry) }))
        if let info = entry.replyInfo {
            items.append(ThemedMenuItem(title: "Info", subtitle: info, systemImage: "info.circle", action: {
                PopupCenter.shared.notice("Reply info", message: info)
            }))
        }
        items.append(ThemedMenuItem(title: "Delete", systemImage: "trash", destructive: true, action: { chat.delete(entry) }))
        return items
    }

    var body: some View {
        HStack(spacing: 2) {
            ChatActionIcon(systemImage: "doc.on.doc", label: "Copy") { chat.copy(entry) }
            ShareLink(item: entry.text) {
                ChatActionIconLabel(systemImage: "square.and.arrow.up")
            }
            .accessibilityLabel("Share")
            ChatActionIcon(systemImage: "arrow.clockwise", label: "Regenerate") { chat.regenerate(entry) }
                .disabled(chat.isReplying)
            ChatActionIcon(systemImage: "trash", label: "Delete") { chat.delete(entry) }
            ThemedMenu(items: moreItems, width: 240) {
                ChatActionIconLabel(systemImage: "ellipsis")
            }
            .accessibilityLabel("More")
            Spacer(minLength: 8)
            if let seconds = entry.replySeconds {
                Text(String(format: "%.2fs", seconds))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.trailing, 40)
    }
}

struct ChatActionIcon: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChatActionIconLabel(systemImage: systemImage)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct ChatActionIconLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.textTertiary)
            .frame(width: 30, height: 28)
            .contentShape(Rectangle())
    }
}

// MARK: - Imagine card

/// The picture under a reply: progress (with a stop button) while it's made, then the
/// image. Tap opens the viewer; long-press: Save, Share, Info, Regenerate picture, Upscale, Delete.
struct ChatImagineCard: View {
    let entry: ChatEntry
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var chat: ChatController
    @State private var showInfo = false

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
            .overlay(alignment: .topTrailing) {
                if entry.imageStatus == .queued {
                    ChatPictureStopButton { chat.stopPicture(entry) }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let item = galleryItem {
                    AnimateButton { VideoController.shared.animate(item, entryID: entry.id) }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture { open() }
            .contextMenu { ChatPictureMenu(entry: entry, item: galleryItem, onInfo: { showInfo = true }) }
            .tint(Color.primary)
            .sheet(isPresented: $showInfo) {
                if let item = galleryItem {
                    MetadataSheet(item: item)
                        .environmentObject(app)
                        .appSheetStyle(detents: [.medium, .large])
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch entry.imageStatus {
        case .done?:
            if let item = galleryItem {
                ThumbnailView(url: item.imageURL, maxPixel: 1400)
            } else {
                ChatImageNote(icon: "photo", text: "The picture was deleted from the Gallery.", retry: nil)
            }
        case .failed?:
            ChatImageNote(icon: "exclamationmark.triangle", text: entry.imageNote ?? "The picture failed.",
                          retry: { chat.retryPicture(entry) })
        case .refused?:
            ChatImageNote(icon: "hand.raised", text: entry.imageNote ?? "No picture.", retry: nil)
        case .queued?:
            ChatImageProgress(active: isActive, queued: generator.isQueued(tag: entry.tag), note: entry.imageNote)
        case nil:
            EmptyView()
        }
    }

    private func open() {
        if let item = galleryItem { app.viewerItem = item }
    }
}

/// Small round xmark that cancels the picture (running or waiting).
struct ChatPictureStopButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.55)))
                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(8)
        .accessibilityLabel("Stop picture")
    }
}

/// Long-press menu on a chat picture.
struct ChatPictureMenu: View {
    let entry: ChatEntry
    let item: GalleryItem?
    let onInfo: () -> Void
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var characters: CharacterStore

    /// The Mia chat this picture belongs to (nil for normal characters).
    private var personaChatID: UUID? {
        guard let id = chat.conversationID(of: entry),
              characters.conversations.first(where: { $0.id == id })?.persona != nil else { return nil }
        return id
    }

    var body: some View {
        if let item = item {
            Button {
                PhotoSaver.save(fileURL: item.imageURL) { (_: Bool, message: String) in app.showToast(message) }
            } label: { Label("Save", systemImage: "square.and.arrow.down") }
            ShareLink(item: item.imageURL) { Label("Share", systemImage: "square.and.arrow.up") }
            Button(action: onInfo) { Label("Info", systemImage: "info.circle") }
        }
        if entry.scenePrompt != nil {
            Button { chat.regeneratePicture(entry) } label: { Label("Regenerate picture", systemImage: "arrow.clockwise") }
        }
        if let item = item {
            UpscaleContextButtons(item: item)
            Button { VideoController.shared.animate(item, entryID: entry.id) } label: {
                Label(VideoController.shared.available ? "Animate" : "Animate (needs Cloud GPU)", systemImage: "video")
            }
        }
        if entry.imageStatus == .queued {
            Button { chat.stopPicture(entry) } label: { Label("Stop", systemImage: "xmark") }
        }
        if let id = personaChatID {
            Button { chat.savePersonaAsCharacter(conversationID: id) } label: {
                Label("Save as character", systemImage: "person.crop.circle.badge.plus")
            }
        }
        Button(role: .destructive) { chat.deletePicture(entry) } label: { Label("Delete", systemImage: "trash") }
    }
}

/// Attached photo: rounded, the whole picture visible (aspect fit), at most ~60% wide.
struct ChatAttachmentImage: View {
    let image: UIImage

    var body: some View {
        let screen: CGFloat = UIScreen.main.bounds.width
        let maxW: CGFloat = screen * 0.6
        let aspect: CGFloat = image.size.height > 0 ? image.size.width / image.size.height : 1
        let w: CGFloat = min(maxW, aspect >= 1 ? maxW : maxW * max(0.5, aspect))
        Image(uiImage: image)
            .resizable()
            .aspectRatio(aspect, contentMode: .fit)
            .frame(width: w)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityLabel("Attached photo. Tap to view")
    }
}

/// Full-screen view of an attached photo (pinch to zoom).
struct ChatAttachmentViewer: View {
    let url: URL
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            FullImage(url: url, onSingleTap: {})
                .ignoresSafeArea()
            ThemedCloseButton(action: onClose)
                .padding(.trailing, 12)
                .padding(.top, 8)
        }
        .preferredColorScheme(.dark)
    }
}

/// "Ran out of space while thinking" + one tap "Retry without thinking" (PC chat).
struct RanOutOfThinkingNote: View {
    let entry: ChatEntry
    @EnvironmentObject private var chat: ChatController

    var body: some View {
        HStack(spacing: 8) {
            Label(PCChat.ranOutNote, systemImage: "brain.head.profile")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.32))
                .lineLimit(2)
            Spacer(minLength: 4)
            SmallPillButton(title: "Retry without thinking", systemImage: "arrow.clockwise", filled: true) {
                Haptics.light()
                chat.retryWithoutThinking(entry)
            }
            .disabled(chat.isReplying)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}
