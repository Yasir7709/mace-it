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

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            UserBubble(entry: entry)
                .contextMenu {
                    Button { chat.copy(entry) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button { chat.startEdit(entry) } label: { Label("Edit", systemImage: "pencil") }
                        .disabled(chat.isReplying)
                    Button(role: .destructive) { chat.delete(entry) } label: { Label("Delete", systemImage: "trash") }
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

    /// Never an empty bubble: dots while writing, otherwise only when there is text.
    private var showBubble: Bool {
        writing ? true : !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showBubble {
                AssistantBubble(text: entry.text, writing: writing, character: character)
                    .contextMenu {
                        Button { chat.copy(entry) } label: { Label("Copy", systemImage: "doc.on.doc") }
                        Button { chat.regenerate(entry) } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                            .disabled(chat.isReplying)
                        Button(role: .destructive) { chat.delete(entry) } label: { Label("Delete", systemImage: "trash") }
                    }
            }
            if entry.imageStatus != nil {
                ChatImagineCard(entry: entry)
                    .padding(.leading, 36)
            }
            if !writing {
                ChatReplyActions(entry: entry)
                    .padding(.leading, 36)
            }
        }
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
            Menu {
                Button { chat.copy(entry) } label: { Label("Copy text", systemImage: "doc.on.doc") }
                if let prompt = entry.imagePrompt {
                    Button {
                        UIPasteboard.general.string = prompt
                        Haptics.light()
                    } label: { Label("Copy picture prompt", systemImage: "text.quote") }
                }
                Button { chat.regenerate(entry) } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                    .disabled(chat.isReplying)
                Button(role: .destructive) { chat.delete(entry) } label: { Label("Delete", systemImage: "trash") }
            } label: {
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
/// image. Tap opens the viewer; long-press: Save, Share, Regenerate picture, Upscale, Delete.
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
            .overlay(alignment: .topTrailing) {
                if entry.imageStatus == .queued {
                    ChatPictureStopButton { chat.stopPicture(entry) }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture { open() }
            .contextMenu { ChatPictureMenu(entry: entry, item: galleryItem) }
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
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var chat: ChatController

    var body: some View {
        if let item = item {
            Button {
                PhotoSaver.save(fileURL: item.imageURL) { (_: Bool, message: String) in app.showToast(message) }
            } label: { Label("Save", systemImage: "square.and.arrow.down") }
            ShareLink(item: item.imageURL) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        if entry.scenePrompt != nil {
            Button { chat.regeneratePicture(entry) } label: { Label("Regenerate picture", systemImage: "arrow.clockwise") }
        }
        if let item = item {
            UpscaleMenu(item: item)
        }
        if entry.imageStatus == .queued {
            Button { chat.stopPicture(entry) } label: { Label("Stop", systemImage: "xmark") }
        }
        Button(role: .destructive) { chat.deletePicture(entry) } label: { Label("Delete", systemImage: "trash") }
    }
}
