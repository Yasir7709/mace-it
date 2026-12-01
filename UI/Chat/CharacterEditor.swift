import SwiftUI
import UIKit

/// Create or edit a character: name, age (18+), avatar, personality, appearance,
/// fixed seed and an optional LoRA with trigger words.
struct CharacterEditor: View {
    let original: ChatCharacter
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var gallery: GalleryStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ChatCharacter
    @State private var pendingAvatar: UIImage?
    @State private var showGalleryPicker = false
    @State private var confirmDelete = false
    @State private var note: String?

    init(original: ChatCharacter) {
        self.original = original
        _draft = State(initialValue: original)
    }

    private var isNew: Bool { !characters.characters.contains { $0.id == original.id } }

    private var problem: String? {
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the character a name." }
        if draft.age < ChatCharacter.minimumAge { return "Characters must be 18 or older." }
        if ChatPrompts.mentionsMinor(draft.appearance) || ChatPrompts.mentionsMinor(draft.personality) {
            return "Characters must be adults: remove words that describe someone under 18."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                CharacterBasicsSection(draft: $draft)
                CharacterAvatarSection(draft: draft, pending: pendingAvatar, note: note,
                                       onPick: { showGalleryPicker = true },
                                       onGenerate: { generateAvatar() })
                CharacterTextSection(title: "Personality & how to talk", text: $draft.personality,
                                     hint: "Goes into the chat model's instructions.")
                CharacterTextSection(title: "Appearance (used in every picture)", text: $draft.appearance,
                                     hint: "Hair, eyes, face, body type, age 21+. Always put first in every picture with extra weight; the chat only adds outfit, place and pose, never hair, eyes or face.")
                CharacterPictureSection(draft: $draft)
                if let p = problem {
                    Section { Text(p).font(.footnote).foregroundStyle(Theme.danger) }
                }
                if !isNew {
                    Section {
                        Button("Delete character", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle(isNew ? "Create character" : "Edit \(original.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(); dismiss() }.disabled(problem != nil)
                }
            }
            .sheet(isPresented: $showGalleryPicker) {
                GalleryImagePicker { (image: UIImage) in pendingAvatar = image }
                    .environmentObject(gallery)
                    .appSheetStyle(detents: [.medium, .large])
            }
            .confirmationDialog("Delete \(original.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    characters.delete(original)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The conversation is removed too. Pictures stay in the Gallery.")
            }
        }
    }

    private func save() {
        characters.save(draft)
        if let image = pendingAvatar { characters.setAvatar(image, for: draft.id) }
        if isNew { characters.selectedID = draft.id }
    }

    private func generateAvatar() {
        guard problem == nil else { note = problem; return }
        save()
        if let error = chat.generateAvatar(for: draft) {
            note = error
        } else {
            note = "Making the avatar… it appears here and in the chat when it's ready."
        }
    }
}

struct CharacterBasicsSection: View {
    @Binding var draft: ChatCharacter

    var body: some View {
        Section("Name & age") {
            TextField("Name", text: $draft.name)
            Stepper(value: $draft.age, in: ChatCharacter.minimumAge...99) {
                HStack {
                    Text("Age")
                    Spacer()
                    Text("\(draft.age)").monospacedDigit().foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }
}

struct CharacterAvatarSection: View {
    let draft: ChatCharacter
    let pending: UIImage?
    let note: String?
    let onPick: () -> Void
    let onGenerate: () -> Void
    @EnvironmentObject private var characters: CharacterStore

    /// The saved version (it gets the generated avatar).
    private var saved: ChatCharacter? { characters.characters.first { $0.id == draft.id } }

    var body: some View {
        Section("Avatar") {
            HStack(spacing: 14) {
                if let p = pending {
                    Image(uiImage: p).resizable().scaledToFill()
                        .frame(width: 64, height: 64).clipShape(Circle())
                } else {
                    ChatAvatar(character: saved ?? draft, size: 64)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onPick) { Label("Pick from Gallery", systemImage: "photo.on.rectangle") }
                    Button(action: onGenerate) { Label("Generate from appearance", systemImage: "sparkles") }
                }
                .font(.system(size: 14, weight: .medium))
                .buttonStyle(.borderless)
            }
            if let n = note {
                Text(n).font(.footnote).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

struct CharacterTextSection: View {
    let title: String
    @Binding var text: String
    let hint: String

    var body: some View {
        Section {
            TextEditor(text: $text)
                .frame(minHeight: 90)
                .scrollContentBackground(.hidden)
        } header: {
            Text(title)
        } footer: {
            Text(hint)
        }
    }
}

struct CharacterPictureSection: View {
    @Binding var draft: ChatCharacter
    @EnvironmentObject private var models: ModelStore

    private var seedText: Binding<String> {
        Binding(get: { String(draft.fixedSeed) },
                set: { (v: String) in if let n = Int(v.filter { $0.isNumber }) { draft.fixedSeed = min(n, Int(UInt32.max)) } })
    }

    var body: some View {
        Section {
            Toggle("Fixed seed (same look every time)", isOn: $draft.useFixedSeed)
            if draft.useFixedSeed {
                TextField("Seed", text: seedText)
                    .keyboardType(.numberPad)
                    .monospacedDigit()
            }
            Picker("LoRA", selection: $draft.loraID) {
                Text("None").tag(UUID?.none)
                ForEach(models.loras) { (l: ImportedLoRA) in
                    Text(l.displayName).tag(UUID?.some(l.id))
                }
            }
            if draft.loraID != nil {
                HStack {
                    Text("Weight")
                    Slider(value: $draft.loraWeight, in: -1...2, step: 0.05)
                    Text(String(format: "%.2f", draft.loraWeight)).monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                TextField("Trigger words (optional)", text: $draft.triggerWords)
            }
        } header: {
            Text("Pictures")
        } footer: {
            Text("Pictures use the image model, LoRAs and quality chosen in Imagine. The character's LoRA is added on top (MLX models only).")
        }
    }
}

/// Grid of Gallery images to pick one (e.g. an avatar).
struct GalleryImagePicker: View {
    let onPick: (UIImage) -> Void
    @EnvironmentObject private var gallery: GalleryStore
    @Environment(\.dismiss) private var dismiss

    private let columns: [GridItem] = [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3),
                                       GridItem(.flexible(), spacing: 3)]

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Pick from Gallery") { dismiss() }
            if gallery.items.isEmpty {
                Text("No images yet.").foregroundStyle(Theme.textSecondary).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(gallery.items) { (item: GalleryItem) in
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(ThumbnailView(url: item.imageURL, maxPixel: 300))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(Rectangle())
                                .onTapGesture { pick(item) }
                        }
                    }
                    .padding(3)
                }
            }
        }
    }

    private func pick(_ item: GalleryItem) {
        if let image = UIImage(contentsOfFile: item.imageURL.path) {
            onPick(image)
        }
        dismiss()
    }
}
