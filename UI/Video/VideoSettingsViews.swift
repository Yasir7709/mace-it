import SwiftUI

/// Every video value (nothing locked), with recommended values and "Reset to recommended".
struct VideoSettingsEditor: View {
    @Binding var s: VideoSettings
    var loraTitle: String = "Video LoRAs"
    private let rec = VideoSettings()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CompactGroup {
                PictureGroupHeader(title: "Video (Cloud GPU · LTX-2.5)", changed: s != rec) { s = rec }
                PictureIntRow(title: "Duration (s)", value: $s.duration, range: 1...20, recommended: rec.duration)
                PictureIntRow(title: "FPS", value: $s.fps, range: 8...30, recommended: rec.fps)
                VideoQualityRow(settings: $s)
                PictureToggleRow(title: "Sound", isOn: $s.sound, recommended: rec.sound)
                PictureToggleRow(title: "Improve my video prompt", isOn: $s.improve, recommended: true)
                VideoStrengthRows(s: $s)
                PictureDoubleRow(title: "Extend strength", value: $s.extendStrength, range: 0.7...1.0, step: 0.05, recommended: rec.extendStrength)
                VideoSeedRow(s: $s)
                VideoEmptyPromptRow(s: $s)
            }
            VideoLoRAsGroup(s: $s, title: loraTitle)
            VideoAdvancedGroup(s: $s)
        }
    }
}

struct VideoSeedRow: View {
    @Binding var s: VideoSettings

    private var seedText: Binding<String> {
        Binding(get: { String(s.fixedSeed) },
                set: { (v: String) in if let n = Int(v.filter { $0.isNumber }) { s.fixedSeed = max(1, min(n, Int(UInt32.max))) } })
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Seed", recommended: "random")
            Spacer(minLength: 6)
            ThemedSegmented(options: [(title: "Random", value: true), (title: "Fixed", value: false)], selection: $s.randomSeed)
                .frame(width: 160)
        }
        .frame(minHeight: 44)
        if !s.randomSeed {
            ThemedTextField(placeholder: "Seed", text: seedText)
                .keyboardType(.numberPad)
                .padding(.bottom, 6)
        }
    }
}

struct VideoEmptyPromptRow: View {
    @Binding var s: VideoSettings

    private var items: [ThemedMenuItem] {
        VideoEmptyPrompt.allCases.map { (m: VideoEmptyPrompt) -> ThemedMenuItem in
            ThemedMenuItem(title: m.title, subtitle: m == .writeFromPicture ? "Recommended" : nil, selected: s.emptyPrompt == m,
                           action: { s.emptyPrompt = m })
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Empty prompt", recommended: "write it")
            Spacer(minLength: 6)
            ThemedMenu(items: items, title: "When prompt is empty", width: 300) {
                ThemedMenuLabel(text: s.emptyPrompt == .writeFromPicture ? "Write it" : (s.emptyPrompt == .ltxEnhancer ? "LTX enhancer" : "No prompt"))
            }
        }
        .frame(minHeight: 44)
    }
}

/// Negative prompt, sampler and the two sigma lists (advanced).
struct VideoAdvancedGroup: View {
    @Binding var s: VideoSettings
    private let rec = VideoSettings()

    private var changed: Bool {
        s.negative != rec.negative || s.sampler != rec.sampler || s.sigmas1 != rec.sigmas1 || s.sigmas2 != rec.sigmas2
    }

    var body: some View {
        CompactGroup {
            PictureGroupHeader(title: "Advanced", changed: changed) {
                s.negative = rec.negative
                s.sampler = rec.sampler
                s.sigmas1 = rec.sigmas1
                s.sigmas2 = rec.sigmas2
            }
            PictureNameRow(title: "Sampler", value: $s.sampler, options: ComfyNames.samplers, recommended: rec.sampler)
            VideoTextRow(title: "Negative prompt", text: $s.negative)
            VideoTextRow(title: "Stage 1 sigmas", text: $s.sigmas1)
            VideoTextRow(title: "Stage 2 sigmas", text: $s.sigmas2)
        }
    }
}

struct VideoTextRow: View {
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            ThemedTextField(placeholder: title, text: $text, multiline: true)
        }
        .padding(.vertical, 6)
    }
}

/// Settings › Video: the global default.
struct GlobalVideoSettingsCard: View {
    @State private var s: VideoSettings = VideoSettings.global

    var body: some View {
        VideoSettingsEditor(s: $s)
            .onChange(of: s) { (_: VideoSettings, new: VideoSettings) in VideoSettings.global = new }
    }
}

/// Edit character › Video: own settings or the global default.
struct CharacterVideoSettingsCard: View {
    @Binding var draft: ChatCharacter

    private var own: Binding<Bool> {
        Binding(get: { draft.videoSettings != nil },
                set: { (on: Bool) in draft.videoSettings = on ? VideoSettings.global : nil })
    }

    private var values: Binding<VideoSettings> {
        Binding(get: { draft.videoSettings ?? VideoSettings.global }, set: { (v: VideoSettings) in draft.videoSettings = v })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CompactGroup {
                ThemedToggleRow(title: "Own video settings",
                                subtitle: draft.videoSettings == nil ? "Off: the global video settings (Settings › Video) are used" : nil,
                                isOn: own)
            }
            if draft.videoSettings != nil {
                VideoSettingsEditor(s: values, loraTitle: "Default video LoRAs")
            }
        }
    }
}

/// "First-frame strength": Auto (from the motion: small 0.7, big 0.45) or manual 0.3–1.0.
struct VideoStrengthRows: View {
    @Binding var s: VideoSettings

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "First-frame strength", recommended: "Auto")
            Spacer(minLength: 6)
            ThemedSegmented(options: [(title: "Auto", value: true), (title: "Manual", value: false)], selection: $s.strengthAuto)
                .frame(width: 160)
        }
        .frame(minHeight: 44)
        if !s.strengthAuto {
            PictureDoubleRow(title: "Strength", value: $s.strength, range: 0.3...1.0, step: 0.05, recommended: 0.7)
        }
    }
}

/// "Video LoRAs": the Cloud GPU's LoRA files, each with on/off and strength (0.0–1.5,
/// default 0.5). Nothing locked.
struct VideoLoRAsGroup: View {
    @Binding var s: VideoSettings
    var title: String = "Video LoRAs"
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var files: [String] {
        guard let server = pc.activeServer ?? RemoteServers.shared.enabledServers.first else { return [] }
        return pc.lists(for: server.id).loras
    }

    var body: some View {
        CompactGroup {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                Text("\(s.videoLoRAs.count) on").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.vertical, 8)
            if files.isEmpty {
                SettingsNote(text: "No LoRAs found on the Cloud GPU (ComfyUI/models/loras). Tap Test in Settings › Servers to read them again.")
            }
            ForEach(files, id: \.self) { (name: String) in
                VideoLoRARow(name: name, s: $s)
            }
            if !s.videoLoRAs.isEmpty {
                SettingsNote(text: "Each LoRA on is chained after the video model (LoraLoaderModelOnly). Info shows the ones used.")
            }
        }
    }
}

struct VideoLoRARow: View {
    let name: String
    @Binding var s: VideoSettings

    private var on: Binding<Bool> {
        Binding(get: { s.videoLoRAs[name] != nil },
                set: { (v: Bool) in
                    var l = s.videoLoRAs
                    l[name] = v ? (l[name] ?? 0.5) : nil
                    s.videoLoRAs = l
                })
    }

    private var strength: Binding<Double> {
        Binding(get: { s.videoLoRAs[name] ?? 0.5 },
                set: { (v: Double) in
                    var l = s.videoLoRAs
                    l[name] = (v * 20).rounded() / 20
                    s.videoLoRAs = l
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(PCLink.displayName(name))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Toggle("", isOn: on).labelsHidden().tint(Theme.accent)
            }
            if s.videoLoRAs[name] != nil {
                PictureDoubleRow(title: "Strength", value: strength, range: 0...1.5, step: 0.05, recommended: 0.5)
            }
        }
        .padding(.vertical, 4)
    }
}
