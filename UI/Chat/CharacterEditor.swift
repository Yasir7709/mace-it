import SwiftUI
import UIKit

/// Create or edit a character: name, age (18+), avatar, personality, appearance,
/// fixed seed and an optional LoRA with trigger words. Themed (no system Form).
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
        ThemedSheet(title: isNew ? "Create character" : "Edit \(original.name)", onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsStyle.cardSpacing) {
                    if original.makesRandomPersonas {
                        SettingsNote(text: "Mia is special: every new chat with her is a different random girl (look, vibe, personality and seed are made when the chat starts). Use \u{201C}Save as character\u{201D} in her chat to keep one.",
                                     color: Theme.textSecondary)
                    }
                    SettingsSectionTitle(text: "Name & age")
                    CharacterBasicsCard(draft: $draft)
                    SettingsSectionTitle(text: "Avatar")
                    CharacterAvatarCard(draft: draft, pending: pendingAvatar, note: note,
                                        onPick: { showGalleryPicker = true },
                                        onGenerate: { generateAvatar() })
                    SettingsSectionTitle(text: "Personality & how they text")
                    CharacterTextCard(text: $draft.personality, placeholder: "Warm, playful, texts casually with short messages…",
                                      hint: "The character's system prompt. The app adds the roleplay rules (stay in character, same language as you).")
                    SettingsSectionTitle(text: "Greeting")
                    CharacterTextCard(text: greetingBinding, placeholder: "hey you 😊 what are you up to?",
                                      hint: "Sent automatically as the first message of every new chat. Leave empty for none.")
                    SettingsSectionTitle(text: "Appearance (never changes)")
                    CharacterTextCard(text: $draft.appearance, placeholder: "25-year-old woman, wavy auburn hair, green eyes…",
                                      hint: "Hair, eyes, face, body type, age (adults only, 18+). Always put first in every picture with extra weight; the chat only adds outfit, place and pose, never hair, eyes or face.")
                    SettingsSectionTitle(text: "Photo style")
                    CharacterTextCard(text: photoStyleBinding, placeholder: "realistic iPhone photo, natural skin texture, slight grain",
                                      hint: "Added to the end of this character's pictures instead of the global positive prompt.")
                    SettingsSectionTitle(text: "Pictures")
                    CharacterPictureCard(draft: $draft)
                    CharacterEditorFooter(problem: problem, isNew: isNew,
                                          onSave: { save(); dismiss() },
                                          onDelete: { confirmDelete = true })
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showGalleryPicker) {
            GalleryImagePicker { (image: UIImage) in pendingAvatar = image }
                .environmentObject(gallery)
                .themedSheetStyle(detents: [.medium, .large])
        }
        .themedConfirm(isPresented: $confirmDelete, title: "Delete \(original.name)?",
                       message: "Their chats are removed too. Pictures stay in the Gallery.",
                       confirmTitle: "Delete") {
            characters.delete(original)
            dismiss()
        }
    }

    private var greetingBinding: Binding<String> {
        Binding(get: { draft.greeting ?? "" }, set: { (v: String) in draft.greeting = v })
    }

    private var photoStyleBinding: Binding<String> {
        Binding(get: { draft.photoStyle ?? "" }, set: { (v: String) in draft.photoStyle = v })
    }

    private func save() {
        characters.save(draft)
        if let image = pendingAvatar { characters.setAvatar(image, for: draft.id) }
        if isNew { chat.selectCharacter(draft.id) }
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

struct CharacterBasicsCard: View {
    @Binding var draft: ChatCharacter

    var body: some View {
        CompactGroup {
            ThemedTextField(placeholder: "Name", text: $draft.name)
                .padding(.vertical, 8)
            SettingsHairline()
            CompactRow(title: "Age (18+)", topic: nil) {
                ThemedStepper(value: draft.age, range: ChatCharacter.minimumAge...99) { (n: Int) in draft.age = n }
            }
        }
    }
}

struct CharacterAvatarCard: View {
    let draft: ChatCharacter
    let pending: UIImage?
    let note: String?
    let onPick: () -> Void
    let onGenerate: () -> Void
    @EnvironmentObject private var characters: CharacterStore

    /// The saved version (it gets the generated avatar).
    private var saved: ChatCharacter? { characters.characters.first { $0.id == draft.id } }

    var body: some View {
        CompactGroup {
            HStack(spacing: 14) {
                if let p = pending {
                    Image(uiImage: p).resizable().scaledToFill()
                        .frame(width: 64, height: 64).clipShape(Circle())
                } else {
                    ChatAvatar(character: saved ?? draft, size: 64)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ThemedPillButton(title: "Pick from Gallery", systemImage: "photo.on.rectangle", style: .glass,
                                     height: 36, action: onPick)
                    ThemedPillButton(title: "Generate", systemImage: "sparkles", style: .gradient,
                                     height: 36, action: onGenerate)
                }
            }
            .padding(.vertical, 10)
            if let n = note {
                SettingsNote(text: n, color: Theme.textSecondary)
            }
        }
    }
}

struct CharacterTextCard: View {
    @Binding var text: String
    let placeholder: String
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ThemedTextField(placeholder: placeholder, text: $text, multiline: true)
            Text(hint)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
    }
}

struct CharacterPictureCard: View {
    @Binding var draft: ChatCharacter
    @EnvironmentObject private var models: ModelStore

    private var seedText: Binding<String> {
        Binding(get: { String(draft.fixedSeed) },
                set: { (v: String) in if let n = Int(v.filter { $0.isNumber }) { draft.fixedSeed = min(n, Int(UInt32.max)) } })
    }

    private var loraName: String {
        guard let id = draft.loraID, let l = models.loras.first(where: { $0.id == id }) else { return "None" }
        return l.displayName
    }

    private var loraItems: [ThemedMenuItem] {
        var items: [ThemedMenuItem] = [ThemedMenuItem(title: "None", selected: draft.loraID == nil,
                                                      action: { draft.loraID = nil })]
        for l in models.loras {
            items.append(ThemedMenuItem(title: l.displayName, subtitle: l.familyValue.displayName,
                                        selected: draft.loraID == l.id, action: { draft.loraID = l.id }))
        }
        return items
    }

    private var modelName: String {
        guard let id = draft.preferredModelID, let m = models.models.first(where: { $0.id == id }) else {
            return "Same as Imagine"
        }
        return m.displayName
    }

    private var modelItems: [ThemedMenuItem] {
        var items: [ThemedMenuItem] = [ThemedMenuItem(title: "Same as Imagine", subtitle: "The model selected in Imagine",
                                                      selected: draft.preferredModelID == nil,
                                                      action: { draft.preferredModelID = nil })]
        for m in models.models {
            items.append(ThemedMenuItem(title: m.displayName, subtitle: m.familyLabel, systemImage: "cube",
                                        selected: draft.preferredModelID == m.id, action: { draft.preferredModelID = m.id }))
        }
        return items
    }

    var body: some View {
        CompactGroup {
            CompactRow(title: "Size", topic: nil) {
                CharacterSizeMenu(draft: $draft)
            }
            SettingsHairline()
            CompactRow(title: "Image model", topic: nil) {
                ThemedMenu(items: modelItems, title: "Image model", width: 280) {
                    ThemedMenuLabel(text: modelName)
                }
            }
            SettingsHairline()
            ThemedToggleRow(title: "Fixed seed", subtitle: "Same look every time", isOn: $draft.useFixedSeed)
            if draft.useFixedSeed {
                ThemedTextField(placeholder: "Seed", text: seedText)
                    .keyboardType(.numberPad)
                    .padding(.bottom, 8)
            }
            SettingsHairline()
            CompactRow(title: "LoRA", topic: nil) {
                ThemedMenu(items: loraItems, title: "LoRA", width: 260) {
                    ThemedMenuLabel(text: loraName)
                }
            }
            if draft.loraID != nil {
                HStack(spacing: 10) {
                    Text("Weight").font(Theme.body).foregroundStyle(Theme.textPrimary)
                    Slider(value: $draft.loraWeight, in: -1...2, step: 0.05).tint(Theme.accent)
                    Text(String(format: "%.2f", draft.loraWeight))
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                .frame(minHeight: 44)
                ThemedTextField(placeholder: "Trigger words (optional)", text: $draft.triggerWords)
                    .padding(.bottom, 8)
            }
            SettingsNote(text: "Pictures use the image model, LoRAs and quality chosen in Imagine. The character's LoRA is added on top (MLX models only).")
        }
    }
}

/// "2:3 Fast · 640×960" — opens THE size menu (same as Imagine), for the character's
/// image model type (Fast sizes only for SDXL).
struct CharacterSizeMenu: View {
    @Binding var draft: ChatCharacter
    @EnvironmentObject private var models: ModelStore

    private var sdxl: Bool {
        if let id = draft.preferredModelID, let m = models.models.first(where: { $0.id == id }) { return m.isSDXL }
        return models.selectedModel?.isSDXL == true
    }

    var body: some View {
        let current: SizeChoice = SizeTable.choice(id: draft.sizeID, sdxl: sdxl)
        let rows: CGFloat = CGFloat(SizeTable.choices(sdxl: sdxl).count)
        ThemedPopover(width: 280, estimate: rows * 46 + (sdxl ? 80 : 20), scrollTarget: nil, label: {
            ThemedMenuLabel(text: current.detail)
        }) { (close: @escaping () -> Void) in
            SizeMenuList(sdxl: sdxl, selectedID: current.id) { (c: SizeChoice) in
                draft.aspectRatio = c.id
                close()
            }
            .padding(6)
        }
        .accessibilityLabel("Size \(current.detail)")
    }
}

struct CharacterEditorFooter: View {
    let problem: String?
    let isNew: Bool
    let onSave: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if let p = problem {
                Text(p).font(.footnote).foregroundStyle(Theme.danger)
            }
            ThemedPillButton(title: isNew ? "Create character" : "Save", style: .primary, action: onSave)
                .disabled(problem != nil)
                .opacity(problem == nil ? 1 : 0.5)
            if !isNew {
                Button(action: onDelete) {
                    Text("Delete character")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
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
        ThemedSheet(title: "Pick from Gallery", onClose: { dismiss() }) {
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
