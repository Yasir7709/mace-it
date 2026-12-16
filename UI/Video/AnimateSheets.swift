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
                        VideoTimeEstimate(settings: settings)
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
            VideoCommonRows(s: $settings, rememberEngine: true)
        }
    }
}

/// The rows both video models share: Video model, Duration, Quality, (LTX: Sound and
/// First-frame strength; Wan: "No sound with Wan"), Improve my video prompt, Seed, Empty prompt.
struct VideoCommonRows: View {
    @Binding var s: VideoSettings
    var rememberEngine: Bool = false

    var body: some View {
        VideoEngineRow(s: $s, remember: rememberEngine)
        PictureIntRow(title: "Duration (s)", value: $s.duration, range: 1...20, recommended: s.engine == .wan ? 5 : 10)
        VideoQualityRow(settings: $s)
        if s.engine == .ltx {
            PictureToggleRow(title: "Sound", isOn: $s.sound, recommended: true)
            VideoStrengthRows(s: $s)
        } else {
            Text("No sound with Wan. One part = 5 s. 10 s = 2 parts ≈ 2× the time.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .padding(.vertical, 4)
        }
        PictureToggleRow(title: "Improve my video prompt", isOn: $s.improve, recommended: true)
        VideoSeedRow(s: $s)
        VideoEmptyPromptRow(s: $s)
    }
}

/// Fast / Default / High (Wan fills its steps, split, CFGs and Lightning; LTX the megapixels).
/// Changed by hand (Wan) = "Custom".
struct VideoQualityRow: View {
    @Binding var settings: VideoSettings

    private var options: [(title: String, value: String)] {
        var o: [(title: String, value: String)] = [(title: "Fast", value: "Fast"), (title: "Default", value: "Default"),
                                                   (title: "High", value: "High")]
        if settings.qualityName == "Custom" { o.append((title: "Custom", value: "Custom")) }
        return o
    }

    private var selection: Binding<String> {
        Binding(get: { settings.qualityName },
                set: { (v: String) in if v != "Custom" { settings.setQuality(v) } })
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Quality", recommended: "Default")
            Spacer(minLength: 6)
            ThemedSegmented(options: options, selection: selection)
                .frame(width: settings.qualityName == "Custom" ? 250 : 200)
        }
        .frame(minHeight: 44)
    }
}

/// "≈ 52 s (average of your last 3)" for this model, quality and duration.
struct VideoTimeEstimate: View {
    let settings: VideoSettings

    var body: some View {
        let e = VideoTimeStats.estimate(engine: settings.engine, quality: settings.qualityName, duration: settings.duration)
        Text(settings.engine.shortName + String(format: " · ≈ %.0f s", e.seconds)
             + (e.measured ? " (average of your last runs)" : " (first guess until you've made some)")
             + ". The chat model pauses meanwhile.")
            .font(Theme.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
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
