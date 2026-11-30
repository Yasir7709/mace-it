import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Floating composer like Imagine's: "+" photo, text field, Fast / Detailed pill, Send / Stop.
struct ChatComposer: View {
    let characterName: String
    @EnvironmentObject private var chat: ChatController
    @State private var text: String = ""
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var pickedItem: PhotosPickerItem?
    @FocusState private var focused: Bool

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chat.attachedPhoto != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let photo = chat.attachedPhoto {
                ChatAttachmentThumb(image: photo) { chat.attachedPhoto = nil }
            }
            HStack(alignment: .bottom, spacing: 8) {
                ChatAttachMenu(onPhotos: { showPhotos = true }, onFiles: { showFiles = true })
                TextField("Message \(characterName)…", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.system(size: 16))
                    .focused($focused)
                    .padding(.vertical, 9)
                ChatModePill()
                ChatSendButton(replying: chat.isReplying, enabled: canSend) {
                    if chat.isReplying {
                        chat.stop()
                    } else {
                        chat.send(text)
                        text = ""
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

struct ChatAttachMenu: View {
    let onPhotos: () -> Void
    let onFiles: () -> Void

    var body: some View {
        Menu {
            Button(action: onPhotos) { Label("Photos", systemImage: "photo.on.rectangle") }
            Button(action: onFiles) { Label("Files", systemImage: "folder") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.1)))
        }
        .accessibilityLabel("Attach a photo")
    }
}

/// "Fast" (short replies) / "Detailed" (longer replies).
struct ChatModePill: View {
    @EnvironmentObject private var chat: ChatController

    var body: some View {
        Menu {
            ForEach(ChatReplyMode.allCases) { (m: ChatReplyMode) in
                Button {
                    chat.mode = m
                } label: {
                    if m == chat.mode { Label(m.title, systemImage: "checkmark") } else { Text(m.title) }
                }
            }
        } label: {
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
