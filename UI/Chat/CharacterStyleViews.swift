import SwiftUI

/// Style at the very top of the editor: Realistic | Anime.
struct CharacterStyleCard: View {
    @Binding var draft: ChatCharacter
    let onChanged: () -> Void

    private var style: Binding<CharacterStyle> {
        Binding(get: { draft.style }, set: { (s: CharacterStyle) in
            guard s != draft.style else { return }
            draft.style = s
            onChanged()
        })
    }

    var body: some View {
        CompactGroup {
            HStack(spacing: 8) {
                Text("Style").font(Theme.body).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                ThemedSegmented(options: [(title: "Realistic", value: CharacterStyle.realistic), (title: "Anime", value: CharacterStyle.anime)],
                                selection: style)
                    .frame(width: 200)
            }
            .frame(minHeight: 44)
            Text(draft.style == .realistic ? "Photo look; pictures with Lustify Endgame unless you pick another model."
                 : "Anime look (Danbooru tags); pictures with waiIllustriousSDXL v170 unless you pick another model.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 6)
        }
    }
}

/// Age stepper + one button that cycles Number → Auto → Off (the stepper is greyed out and
/// can't be tapped on Auto and Off; Off shows "—").
struct CharacterAgeRow: View {
    @Binding var draft: ChatCharacter

    var body: some View {
        HStack(spacing: 8) {
            Text("Age (18+)").font(Theme.body).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 6)
            if draft.ageMode == .off {
                Text("—").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textTertiary).frame(width: 96)
            } else {
                ThemedStepper(value: draft.age, range: ChatCharacter.minimumAge...99) { (n: Int) in draft.age = n }
                    .disabled(draft.ageMode != .number)
                    .opacity(draft.ageMode == .number ? 1 : 0.35)
            }
            Button {
                Haptics.light()
                draft.ageMode = draft.ageMode.next
            } label: {
                Text(draft.ageMode.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 70, height: 32)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Age: \(draft.ageMode.title). Tap to change")
        }
        .frame(minHeight: 44)
    }
}

/// Vibe chips (quick ideas: tapping adds to the Idea box), the Idea box and "Randomize"
/// (keeps everything typed, completes the rest, then makes the avatar).
struct CharacterRandomizeCard: View {
    @Binding var idea: String
    let busy: Bool
    let onRandomize: () -> Void

    var body: some View {
        CompactGroup {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(CharacterWriter.vibes, id: \.self) { (v: String) in
                            VibeChip(title: v, on: idea.lowercased().contains(v.lowercased())) { add(v) }
                        }
                    }
                }
                ThemedTextField(placeholder: "Idea (optional), e.g. Brazilian beach volleyball player", text: $idea)
                ThemedPillButton(title: busy ? "Writing…" : "Randomize", systemImage: "dice", style: .gradient, height: 42,
                                 action: onRandomize)
                    .disabled(busy)
                Text("Keeps everything you filled (name, gender, style, age setting, appearance, personality) and completes the rest, then makes the avatar.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 10)
        }
    }

    private func add(_ v: String) {
        Haptics.light()
        if idea.lowercased().contains(v.lowercased()) {
            idea = idea.replacingOccurrences(of: v, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        } else {
            idea = idea.isEmpty ? v : idea + ", " + v
        }
    }
}

struct VibeChip: View {
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background {
                    if on { Capsule().fill(Theme.accentGradient) } else { Capsule().fill(Color.white.opacity(0.1)) }
                }
        }
        .buttonStyle(PressableStyle())
    }
}

/// The 4 avatar options in a 2×2 grid: tap one to keep it (it then gets the hires fix);
/// "More" makes 4 new ones.
struct AvatarOptionsGrid: View {
    let character: ChatCharacter
    let onMore: () -> Void
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var gallery: GalleryStore

    private var items: [GalleryItem] {
        (chat.avatarOptions[character.id] ?? []).compactMap { (id: String) -> GalleryItem? in gallery.items.first { $0.id == id } }
    }

    private var pending: Int { chat.avatarOptionsPending[character.id] ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pending > 0 ? "Making 4 avatars… tap the one you like" : "Tap the avatar you like")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(items) { (item: GalleryItem) in
                    Button { Haptics.light(); chat.chooseAvatar(item, for: character) } label: {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay(ThumbnailView(url: item.imageURL, maxPixel: 500))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(PressableStyle())
                }
                ForEach(0..<pending, id: \.self) { (_: Int) in
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(ProgressView().tint(Theme.accent))
                }
            }
            if let info = chat.avatarOptionsInfo[character.id] {
                Text(info).font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
            ThemedPillButton(title: "More", systemImage: "arrow.clockwise", style: .glass, height: 36, action: onMore)
                .fixedSize()
        }
    }
}
