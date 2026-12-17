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
    /// "Generate random character" (new characters; stays after the first save).
    @State private var showsGenerator: Bool
    @State private var male: Bool
    @State private var shimmer = false
    @State private var idea: String = ""
    @State private var writing = false
    @State private var offerRemake = false

    init(original: ChatCharacter) {
        self.original = original
        _draft = State(initialValue: original)
        let isNewOne: Bool = !CharacterStore.shared.characters.contains { $0.id == original.id }
        _showsGenerator = State(initialValue: isNewOne && !original.makesRandomPersonas && !original.isAssistantChat)
        _male = State(initialValue: original.isMale)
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
                    if !original.isAssistantChat {
                        CharacterStyleCard(draft: $draft) { if draft.avatarFile != nil || pendingAvatar != nil { offerRemake = true } }
                    }
                    if showsGenerator {
                        CharacterRandomCard(male: $male, onGenerate: { generateRandom() })
                    }
                    SettingsSectionTitle(text: "Name & age")
                    CharacterBasicsCard(draft: $draft)
                        .modifier(FieldShimmer(active: shimmer))
                    if !original.isAssistantChat && !original.makesRandomPersonas {
                        CharacterRandomizeCard(idea: $idea, busy: writing, onRandomize: { randomize() })
                    }
                    SettingsSectionTitle(text: "Avatar")
                    CharacterAvatarCard(draft: draft, pending: pendingAvatar, note: note,
                                        onPick: { showGalleryPicker = true },
                                        onGenerate: { generateAvatar() },
                                        onPickRecent: { (image: UIImage) in pendingAvatar = image })
                    SettingsSectionTitle(text: "Personality & how they text")
                    CharacterTextCard(text: $draft.personality, placeholder: "Warm, playful, texts casually with short messages…",
                                      hint: "The character's system prompt. The app adds the roleplay rules (stay in character, same language as you).")
                        .modifier(FieldShimmer(active: shimmer))
                    SettingsSectionTitle(text: "Greeting")
                    CharacterTextCard(text: greetingBinding, placeholder: "hey you 😊 what are you up to?",
                                      hint: "Sent automatically as the first message of every new chat. Leave empty for none.")
                        .modifier(FieldShimmer(active: shimmer))
                    SettingsSectionTitle(text: "Look")
                    CharacterTextCard(text: $draft.appearance, placeholder: "25-year-old woman, wavy auburn hair, high ponytail, green eyes, choker…",
                                      hint: "Body, face, skin, hair (one hairstyle), eyes, makeup and accessories always worn (choker, earrings). Adults only, 18+. No clothes here.")
                        .modifier(FieldShimmer(active: shimmer))
                    SettingsSectionTitle(text: "Default outfit")
                    CharacterTextCard(text: outfitBinding, placeholder: "black oversized hoodie, cropped leggings, chunky sneakers",
                                      hint: "Clothes and shoes. The chat's outfit replaces it (nude = no clothes or shoes, only the accessories); it comes back when she dresses again.")
                        .modifier(FieldShimmer(active: shimmer))
                    SettingsSectionTitle(text: "Photo style")
                    CharacterTextCard(text: photoStyleBinding, placeholder: "realistic iPhone photo, natural skin texture, slight grain",
                                      hint: "Added to the end of this character's pictures instead of the global positive prompt.")
                        .modifier(FieldShimmer(active: shimmer))
                    SettingsSectionTitle(text: "Pictures")
                    CharacterPictureCard(draft: $draft)
                    SettingsSectionTitle(text: "Chat picture settings")
                    ChatPictureSettingsSection(config: pictureConfigBinding, model: PCLink.shared.characterModel(draft))
                    SettingsSectionTitle(text: "Video")
                    CharacterVideoSettingsCard(draft: $draft)
                    CharacterEditorFooter(problem: problem, isNew: isNew,
                                          onSave: { save(); dismiss() },
                                          onDelete: { confirmDelete = true })
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
                .hidesKeyboardOnTap()
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showGalleryPicker) {
            GalleryImagePicker { (image: UIImage) in pendingAvatar = image }
                .environmentObject(gallery)
                .themedSheetStyle(detents: [.medium, .large])
        }
        .themedConfirm(isPresented: $offerRemake, title: "Remake avatar in this style?",
                       message: "The avatar is made again as \(draft.style.title.lowercased()).", confirmTitle: "Remake") {
            generateAvatar()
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

    private var pictureConfigBinding: Binding<ChatPictureConfig> {
        Binding(get: { draft.pictureConfigOrDefault }, set: { (v: ChatPictureConfig) in draft.pictureConfig = v })
    }

    private var outfitBinding: Binding<String> {
        Binding(get: { draft.outfit ?? "" }, set: { (v: String) in draft.outfit = v })
    }

    private var photoStyleBinding: Binding<String> {
        Binding(get: { draft.photoStyle ?? "" }, set: { (v: String) in draft.photoStyle = v })
    }

    /// Saves the character, then the picked avatar (file first, then the character), then
    /// reloads the editor from the saved character (never an older copy).
    private func save() {
        var c = draft
        let wasNew: Bool = isNew
        // Clothes typed into the look move to the default outfit; one hairstyle.
        let parts = CharacterLook.split(c.appearance)
        if !parts.outfit.isEmpty {
            c.appearance = parts.look
            c.outfit = [c.outfit ?? "", parts.outfit].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: ", ")
        } else {
            c.appearance = parts.look
            if c.outfit == nil { c.outfit = "" }
        }
        characters.save(c)
        if let image = pendingAvatar {
            characters.setAvatar(image, for: c.id)
            pendingAvatar = nil
        }
        if let saved = characters.character(c.id) { draft = saved }
        if wasNew { chat.selectCharacter(c.id) }
    }

    /// Fills every field for a random girl or man (like Mia), then makes the avatar.
    /// "Generate random character": fully random (the style still applies) by the smart writer;
    /// the built-in generator when no chat model is reachable.
    private func generateRandom() {
        Haptics.light()
        var base = draft
        base.gender = male ? "male" : "female"
        base.name = ""
        base.appearance = ""
        base.personality = ""
        write(base, keep: false) { PersonaGenerator.randomCharacter(male: male, keeping: draft) }
    }

    /// "Randomize": keeps everything typed and completes the rest.
    private func randomize() {
        Haptics.light()
        write(draft, keep: true) { PersonaGenerator.fill(draft) }
    }

    private func write(_ base: ChatCharacter, keep: Bool, fallback: @escaping () -> ChatCharacter) {
        writing = true
        withAnimation(appSpring) { shimmer = true }
        note = VideoController.shared.isBusy ? "Waiting for the video to finish…" : "Writing the character…"
        let typedIdea = idea
        Task { @MainActor in
            let result: CharacterWriter.Result? = await CharacterWriter.write(base, idea: typedIdea, keep: keep)
            var fresh: ChatCharacter = result?.character ?? fallback()
            fresh.style = base.style
            fresh.ageModeRaw = base.ageModeRaw
            withAnimation(appSpring) {
                draft = fresh
                pendingAvatar = nil
            }
            note = result == nil ? "Written on the phone (no chat model reachable)." : ("Written by the chat model" + (result?.webUsed == true ? " · web ideas used" : "") + (result?.customFailed == true ? " · Custom prompt failed — used original" : ""))
            writing = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                withAnimation(.easeOut(duration: 0.3)) { shimmer = false }
                generateAvatar()
            }
        }
    }

    private func generateAvatar() {
        // No appearance yet: auto-fill it (from the name and other fields) first.
        if draft.appearance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let filled: ChatCharacter = PersonaGenerator.fill(draft)
            withAnimation(appSpring) {
                draft.appearance = filled.appearance
                draft.gender = filled.gender
                if (draft.photoStyle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draft.photoStyle = filled.photoStyle
                }
            }
        }
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty {
            draft.name = draft.isMale ? "Adam" : "Lina"
        }
        guard problem == nil else { note = problem; return }
        pendingAvatar = nil
        save()
        let result = chat.generateAvatar(for: draft)
        if let error = result.error {
            note = error
        } else {
            // The avatar's seed is the character's seed (Fixed seed on): same look in chat.
            if draft.useFixedSeed { draft.fixedSeed = result.seed }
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
            CharacterAgeRow(draft: $draft)
            SettingsHairline()
            CompactRow(title: "Gender", topic: nil) {
                ThemedSegmented(options: [(title: "Woman", value: false), (title: "Man", value: true)],
                                selection: maleBinding)
                    .frame(width: 170)
            }
        }
    }

    private var maleBinding: Binding<Bool> {
        Binding(get: { draft.isMale }, set: { (m: Bool) in draft.gender = m ? "male" : "female" })
    }
}

/// "Generate random character": Girl | Man, then one big gradient button.
struct CharacterRandomCard: View {
    @Binding var male: Bool
    let onGenerate: () -> Void

    var body: some View {
        CompactGroup {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Random character")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    ThemedSegmented(options: [(title: "Girl", value: false), (title: "Man", value: true)], selection: $male)
                        .frame(width: 150)
                }
                ThemedPillButton(title: "Generate random character", systemImage: "dice", style: .gradient,
                                 height: 44, action: onGenerate)
                Text("Fills everything (name, look, personality, greeting, photo style, size) and makes the avatar. Edit anything after, or tap again for a new one.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
        }
    }
}

/// A soft light sweep over a field while it's being filled.
struct FieldShimmer: ViewModifier {
    let active: Bool
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                if active {
                    GeometryReader { (g: GeometryProxy) in
                        LinearGradient(colors: [Color.white.opacity(0), Color.white.opacity(0.18), Color.white.opacity(0)],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5)
                            .offset(x: phase * g.size.width)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .allowsHitTesting(false)
                    .onAppear {
                        phase = -0.5
                        withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { phase = 1.2 }
                    }
                    .transition(.opacity)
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
    var onPickRecent: (UIImage) -> Void = { (_: UIImage) in }
    @EnvironmentObject private var characters: CharacterStore
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var gallery: GalleryStore

    private var tag: String { "avatar:" + draft.id.uuidString }

    /// 0…1 while this avatar is being made (nil = not running).
    private var progress: Double? {
        if generator.isGenerating, let active = generator.activeTag, active.hasPrefix(tag) {
            guard let j = generator.jobs.first, j.total > 0 else { return 0.02 }
            return max(0.02, Double(j.step) / Double(j.total))
        }
        return generator.isQueued(prefix: tag) ? 0.02 : nil
    }

    private var recent: [GalleryItem] {
        _ = chat.avatarHistoryVersion
        let files: [String] = chat.avatarHistory(for: draft.id)
        return files.compactMap { (f: String) -> GalleryItem? in gallery.items.first { $0.id == f } }
    }

    /// The saved version (it gets the generated avatar).
    private var saved: ChatCharacter? { characters.characters.first { $0.id == draft.id } }

    var body: some View {
        CompactGroup {
            HStack(spacing: 14) {
                ZStack {
                    if let p = pending {
                        Image(uiImage: p).resizable().scaledToFill()
                            .frame(width: 64, height: 64).clipShape(Circle())
                    } else {
                        ChatAvatar(character: saved ?? draft, size: 64)
                    }
                    if let p = progress {
                        AvatarProgressRing(progress: p)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    ThemedPillButton(title: "Pick from Gallery", systemImage: "photo.on.rectangle", style: .glass,
                                     height: 36, action: onPick)
                    ThemedPillButton(title: "Generate", systemImage: "sparkles", style: .gradient,
                                     height: 36, action: onGenerate)
                }
            }
            .padding(.vertical, 10)
            if !(chat.avatarOptions[draft.id] ?? []).isEmpty || (chat.avatarOptionsPending[draft.id] ?? 0) > 0 {
                AvatarOptionsGrid(character: saved ?? draft, onMore: onGenerate)
                    .padding(.bottom, 8)
            }
            if recent.count > 1 {
                RecentAvatarsRow(items: recent, onPick: onPickRecent)
                    .padding(.bottom, 8)
            }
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
            ThemedToggleRow(title: "Same seed for the first picture", subtitle: "The first picture in a chat uses this seed; later ones get new seeds (the look stays from the appearance)", isOn: $draft.useFixedSeed)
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

    private var editBinding: Binding<Double> {
        Binding(get: { draft.chatEditDenoise }, set: { (v: Double) in draft.editDenoise = v })
    }

    private var remixBinding: Binding<Double> {
        Binding(get: { draft.chatRemixDenoise }, set: { (v: Double) in draft.remixDenoise = v })
    }
}

/// "Edit strength  [slider]  0.45"
struct CharacterDenoiseRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary)
            Slider(value: $value, in: range, step: 0.05).tint(Theme.accent)
            Text(String(format: "%.2f", value))
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 44, alignment: .trailing)
        }
        .frame(minHeight: 44)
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

/// Gradient ring around the avatar while it's being made.
struct AvatarProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: 3)
            Circle()
                .trim(from: 0, to: CGFloat(progress))
                .stroke(Theme.accentGradient, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: progress)
        }
        .frame(width: 72, height: 72)
        .accessibilityLabel("Making the avatar")
    }
}

/// The last 4 generated avatars: tap one to use it.
struct RecentAvatarsRow: View {
    let items: [GalleryItem]
    let onPick: (UIImage) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Recent")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            ForEach(items) { (item: GalleryItem) in
                Button {
                    if let image = UIImage(contentsOfFile: item.imageURL.path) {
                        Haptics.light()
                        onPick(image)
                    }
                } label: {
                    ThumbnailView(url: item.imageURL, maxPixel: 120)
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
            }
            Spacer(minLength: 0)
        }
    }
}
