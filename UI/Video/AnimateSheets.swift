import SwiftUI

// MARK: - Animate

/// Prompt (editable; empty = automatic), duration, sound, quality, then "Make video".
/// "Write prompt" turns a short idea into LTX's step-by-step format.
struct AnimateSheet: View {
    let request: AnimateRequest
    let onClose: () -> Void
    @ObservedObject private var videos: VideoController = VideoController.shared
    @State private var prompt: String = ""
    @State private var settings: VideoSettings = VideoSettings.global
    @State private var writing = false
    @State private var sent = false

    var body: some View {
        ThemedSheet(title: "Animate", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        ThumbnailView(url: request.imageURL, maxPixel: 300)
                            .frame(width: 84, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Text("LTX-2.5 with sound on the Cloud GPU · about 50–55 s for 10 s (first video ~70 s). The chat model pauses meanwhile.")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    VideoPromptField(prompt: $prompt, writing: writing, emptyMode: settings.emptyPrompt, onWrite: writePrompt)
                    VideoQuickSettings(settings: $settings)
                    VideoLoRAsGroup(s: $settings)
                    ThemedPillButton(title: sent ? "Make another" : "Make video", systemImage: "video", style: .gradient,
                                     height: 46, action: make)
                        .disabled(!videos.available)
                        .opacity(videos.available ? 1 : 0.45)
                    if !videos.available {
                        Text("Needs Cloud GPU (Settings › Servers).").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
                .hidesKeyboardOnTap()
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            settings = VideoSettings.forCharacter(request.character)
            prompt = request.prompt.isEmpty ? (request.imageID.flatMap { videos.lastPromptForSource[$0] } ?? "") : request.prompt
        }
        .onChange(of: videos.lastPromptForSource) { (_: [String: String], new: [String: String]) in
            // The automatic prompt appears here afterwards (edit it, then "Make another").
            if prompt.isEmpty, let id = request.imageID, let p = new[id] { prompt = p }
        }
    }

    private func writePrompt() {
        guard let img = UIImage(contentsOfFile: request.imageURL.path)?.cgImage else { return }
        writing = true
        let idea = prompt
        Task { @MainActor in
            if let p = await VideoPromptWriter.write(image: img, idea: idea, character: request.character,
                                                     history: request.history, previous: nil) {
                prompt = p
            } else {
                PopupCenter.shared.notice("No chat model", message: "The Cloud GPU's chat model didn't answer. Write the prompt yourself, or leave it empty.")
            }
            writing = false
        }
    }

    private func make() {
        Haptics.light()
        let job = VideoJob(kind: .animate, sourceImage: request.imageURL, sourceImageID: request.imageID, prompt: prompt,
                           settings: settings, character: request.character, conversationID: request.conversationID,
                           entryID: request.entryID, history: request.history)
        VideoController.shared.enqueue(job)
        sent = true
        // Close at once: the progress card shows in the chat / at the top of the feed.
        onClose()
    }
}

/// The prompt box with "Write prompt" and what an empty prompt does.
struct VideoPromptField: View {
    @Binding var prompt: String
    let writing: Bool
    let emptyMode: VideoEmptyPrompt
    let onWrite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ThemedTextField(placeholder: "What happens (empty = automatic)", text: $prompt, multiline: true)
            HStack(spacing: 8) {
                ThemedPillButton(title: writing ? "Writing…" : "Write prompt", systemImage: "text.badge.plus", style: .glass,
                                 height: 34, action: onWrite)
                    .disabled(writing)
                    .fixedSize()
                PromptWandButton(text: $prompt, family: .video)
                Spacer(minLength: 0)
            }
            Text(prompt.isEmpty ? "Empty: " + emptyMode.title + "." : "LTX follows step-by-step descriptions: what she does first, next, how it ends, the camera, then the sounds.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Duration, sound and quality (the full list is in Settings › Video).
struct VideoQuickSettings: View {
    @Binding var settings: VideoSettings

    var body: some View {
        CompactGroup {
            VideoEngineRow(s: $settings, remember: true)
            PictureIntRow(title: "Duration (s)", value: $settings.duration, range: 1...20, recommended: 10)
            if settings.engine == .ltx {
                PictureToggleRow(title: "Sound", isOn: $settings.sound, recommended: true)
                VideoQualityRow(settings: $settings)
            }
            PictureToggleRow(title: "Improve my video prompt", isOn: $settings.improve, recommended: true)
            if settings.engine == .ltx { VideoStrengthRows(s: $settings) }
        }
    }
}

/// Fast 0.5 MP / Default 0.9 / High 1.2 as pills.
struct VideoQualityRow: View {
    @Binding var settings: VideoSettings

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Quality", recommended: "Default")
            Spacer(minLength: 6)
            ThemedSegmented(options: [(title: "Fast", value: 0.5), (title: "Default", value: 0.9), (title: "High", value: 1.2)],
                            selection: $settings.megapixels)
                .frame(width: 200)
        }
        .frame(minHeight: 44)
    }
}

// MARK: - Extend

/// What happens next (empty = automatic from the last frame and the previous prompt),
/// duration and sound; same size, fps and seed mode as the original.
struct ExtendVideoSheet: View {
    let item: VideoItem
    let onClose: () -> Void
    @State private var prompt: String = ""
    @State private var settings: VideoSettings = VideoSettings.global

    var body: some View {
        ThemedSheet(title: "Extend video", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Now \(item.lengthText). The new part starts from the exact last frame and is joined on the phone.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                    ThemedTextField(placeholder: "What happens next (empty = automatic)", text: $prompt, multiline: true)
                    CompactGroup {
                        PictureIntRow(title: "Duration (s)", value: $settings.duration, range: 1...20, recommended: 10)
                        if item.settings.engine == .ltx {
                            PictureToggleRow(title: "Sound", isOn: $settings.sound, recommended: true)
                            PictureDoubleRow(title: "First-frame strength", value: $settings.extendStrength, range: 0.7...1.0,
                                             step: 0.05, recommended: 0.9)
                        }
                    }
                    ThemedPillButton(title: "Extend", systemImage: "forward.end", style: .gradient, height: 46, action: extend)
                        .disabled(!VideoController.shared.available)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            settings = item.settings
            settings.duration = 10
        }
    }

    private func extend() {
        Haptics.light()
        let entry: UUID? = VideoExtend.entry(for: item)
        let job = VideoJob(kind: .extend(videoID: item.id), sourceImage: nil, sourceImageID: item.sourceImageID, prompt: prompt,
                           settings: settings, character: nil, conversationID: item.conversationID, entryID: entry)
        VideoController.shared.enqueue(job)
        onClose()
    }
}

enum VideoExtend {
    /// The chat message that shows this video (its bubble gets the progress).
    @MainActor
    static func entry(for item: VideoItem) -> UUID? {
        guard let conv = item.conversationID else { return nil }
        return CharacterStore.shared.entries(conversation: conv).last { $0.videoID == item.id }?.id
    }
}
