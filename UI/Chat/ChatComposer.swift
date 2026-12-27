import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Floating composer like Imagine's: "+" photo, text field, Fast / Detailed pill, Send / Stop.
struct ChatComposer: View {
    let characterName: String
    @EnvironmentObject private var chat: ChatController
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var pickedItem: PhotosPickerItem?
    @FocusState private var focused: Bool

    private var canSend: Bool {
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chat.attachedPhoto != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let editing = chat.editingEntry {
                ChatEditBanner(text: editing.text) { chat.cancelEdit() }
            }
            if let photo = chat.attachedPhoto {
                ChatAttachmentThumb(image: photo) { chat.attachedPhoto = nil }
            }
            TextField(chat.editingEntry == nil ? "Message \(characterName)…" : "Edit message…", text: $chat.draft, axis: .vertical)
                .lineLimit(1...5)
                .font(.system(size: 16))
                .focused($focused)
                // No Done row above the keyboard here: the bar has its own buttons.
                .onChange(of: focused) { (_: Bool, on: Bool) in KeyboardDoneOverlay.shared.chatFieldFocused = on }
                .onDisappear { KeyboardDoneOverlay.shared.chatFieldFocused = false }
                .padding(.horizontal, 6)
                .padding(.top, 6)
            HStack(alignment: .center, spacing: 8) {
                ChatAttachMenu(onPhotos: { showPhotos = true }, onFiles: { showFiles = true })
                ChatPhotoChip(on: chat.photoMode) { chat.photoMode.toggle() }
                PCThinkChip(assistant: CharacterStore.shared.currentCharacter?.isAssistantChat == true)
                ChatModePill()
                Spacer(minLength: 4)
                if focused {
                    // Hides the keyboard (same style as the other composer buttons).
                    CircleIconButton(systemName: "chevron.down", size: 36) { focused = false }
                        .accessibilityLabel("Hide keyboard")
                        .transition(.scale.combined(with: .opacity))
                }
                ChatSendButton(replying: chat.isReplying, enabled: canSend) {
                    if chat.isReplying {
                        chat.stop()
                    } else {
                        chat.send(chat.draft)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .padding(.top, 4)
        .photosPicker(isPresented: $showPhotos, selection: $pickedItem, matching: .images)
        .onChange(of: pickedItem) { (_: PhotosPickerItem?, item: PhotosPickerItem?) in load(item) }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: false) {
            (result: Result<[URL], Error>) in fileImported(result)
        }
    }

    private func load(_ item: PhotosPickerItem?) {
        guard let item = item else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                chat.attachedPhoto = image.normalizedForGeneration(maxSide: 1024)
            }
            pickedItem = nil
        }
    }

    private func fileImported(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
            chat.attachedPhoto = image.normalizedForGeneration(maxSide: 1024)
        }
    }
}

struct ChatSendButton: View {
    let replying: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: replying ? "stop.fill" : "arrow.up")
                .font(.system(size: replying ? 13 : 16, weight: .bold))
                .foregroundStyle(Color.black)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(replying || enabled ? 1 : 0.35)))
        }
        .buttonStyle(PressableStyle())
        .disabled(!replying && !enabled)
        .accessibilityLabel(replying ? "Stop" : "Send")
    }
}

struct ChatAttachmentThumb: View {
    let image: UIImage
    let onRemove: () -> Void

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.white, Color.black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .accessibilityLabel("Remove photo")
            }
            .padding(.top, 4)
    }
}

/// 📷 Photo: when on, the next message always gets a picture.
struct ChatPhotoChip: View {
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: on ? "camera.fill" : "camera")
                    .font(.system(size: 12, weight: .semibold))
                Text("Photo")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(on ? Color.white : Theme.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: 36)
            .background {
                if on {
                    Capsule().fill(Theme.accentGradient).opacity(0.85)
                } else {
                    Capsule().fill(Color.white.opacity(0.1))
                }
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(on ? "Photo on: the next message gets a picture" : "Photo off")
    }
}

/// "Edit message" panel above the text field, with an X to cancel.
struct ChatEditBanner: View {
    let text: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Edit message")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel editing")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

/// "+" → themed menu: Photos / Files.
struct ChatAttachMenu: View {
    let onPhotos: () -> Void
    let onFiles: () -> Void

    private var items: [ThemedMenuItem] {
        [ThemedMenuItem(title: "Photos", systemImage: "photo.on.rectangle", action: onPhotos),
         ThemedMenuItem(title: "Files", systemImage: "folder", action: onFiles)]
    }

    var body: some View {
        ThemedMenu(items: items, title: "Attach", width: 200, arrowEdge: .bottom) {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.1)))
        }
        .accessibilityLabel("Attach a photo")
    }
}

/// Characters: "Fast" / "Detailed". Assistant chats: "Fast" / "Smart" / "Think".
struct ChatModePill: View {
    @EnvironmentObject private var characters: CharacterStore

    var body: some View {
        if characters.currentCharacter?.isAssistantChat == true {
            AssistantModePill()
        } else {
            CharacterModePill()
        }
    }
}

/// Fast (short, no thinking) · Smart (full answers) · Think (thinking on).
struct AssistantModePill: View {
    @ObservedObject private var settings: AssistantSettings = AssistantSettings.shared

    private var items: [ThemedMenuItem] {
        AssistantMode.allCases.map { (m: AssistantMode) -> ThemedMenuItem in
            ThemedMenuItem(title: m.title, subtitle: m.subtitle, systemImage: m.icon,
                           selected: m == settings.mode, action: { settings.mode = m })
        }
    }

    var body: some View {
        ThemedMenu(items: items, title: "Mode", width: 240) {
            HStack(spacing: 4) {
                Image(systemName: settings.mode.icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(settings.mode.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .accessibilityLabel("Mode: \(settings.mode.title)")
    }
}

struct CharacterModePill: View {
    @EnvironmentObject private var chat: ChatController

    private var items: [ThemedMenuItem] {
        ChatReplyMode.allCases.map { (m: ChatReplyMode) -> ThemedMenuItem in
            ThemedMenuItem(title: m.title, subtitle: m == .fast ? "Short replies" : "Longer replies",
                           systemImage: m == .fast ? "bolt.fill" : "text.alignleft",
                           selected: m == chat.mode, action: { chat.mode = m })
        }
    }

    var body: some View {
        ThemedMenu(items: items, title: "Reply length", width: 220, arrowEdge: .bottom) {
            HStack(spacing: 4) {
                Image(systemName: chat.mode == .fast ? "bolt.fill" : "text.alignleft")
                    .font(.system(size: 11, weight: .semibold))
                Text(chat.mode.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .accessibilityLabel("Reply length: \(chat.mode.title)")
    }
}
