import SwiftUI

/// Every video value (nothing locked), with recommended values and "Reset to recommended".
struct VideoSettingsEditor: View {
    @Binding var s: VideoSettings
    var loraTitle: String = "Video LoRAs"
    private let rec = VideoSettings()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CompactGroup {
                PictureGroupHeader(title: "Video (Cloud GPU)", changed: s != rec) { s = rec }
                VideoCommonRows(s: $s)
                if s.engine == .ltx {
                    PictureIntRow(title: "FPS", value: $s.fps, range: 8...30, recommended: rec.fps)
                    PictureDoubleRow(title: "Extend strength", value: $s.extendStrength, range: 0.7...1.0, step: 0.05, recommended: rec.extendStrength)
                }
            }
            if s.engine == .wan {
                WanSettingsGroup(w: $s.wanValues)
            }
            VideoLoRAsGroup(s: $s, title: loraTitle)
            if s.engine == .ltx {
                VideoAdvancedGroup(s: $s)
            }
        }
    }
}

/// "Video model": Wan 2.2 (better motion, default) or LTX-2.5 (with sound).
struct VideoEngineRow: View {
    @Binding var s: VideoSettings
    /// Also remember it as the default for next time (Animate sheet).
    var remember: Bool = false

    private var engine: Binding<VideoEngine> {
        Binding(get: { s.engine }, set: { (e: VideoEngine) in
            s.engine = e
            if remember {
                var g = VideoSettings.global
                g.engine = e
                VideoSettings.global = g
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                PictureRowTitle(title: "Video model", recommended: "Wan 2.2")
                Spacer(minLength: 6)
                ThemedSegmented(options: [(title: "Wan 2.2", value: VideoEngine.wan), (title: "LTX-2.5", value: VideoEngine.ltx)],
                                selection: engine)
                    .frame(width: 190)
            }
            Text(s.engine.title).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
        }
        .frame(minHeight: 44)
    }
}

/// Wan 2.2: steps, split, the two CFGs, shift, "Lightning on motion stage", negative;
/// "Fast mode" preset and "Reset to recommended". Nothing locked.
struct WanSettingsGroup: View {
    @Binding var w: WanSettings
    private let rec = WanSettings.recommended

    var body: some View {
        CompactGroup {
            PictureGroupHeader(title: "Wan 2.2", changed: w != rec) { w = rec }
            PictureIntRow(title: "Total steps", value: $w.steps, range: 2...40, recommended: rec.steps)
            PictureIntRow(title: "Split step", value: $w.split, range: 1...39, recommended: rec.split)
            PictureDoubleRow(title: "Motion CFG", value: $w.cfgMotion, range: 1...10, step: 0.5, recommended: rec.cfgMotion)
            PictureDoubleRow(title: "Detail CFG", value: $w.cfgDetail, range: 1...10, step: 0.5, recommended: rec.cfgDetail)
            PictureDoubleRow(title: "Shift", value: $w.shift, range: 1...16, step: 0.5, recommended: rec.shift)
            PictureDoubleRow(title: "Lightning on motion stage", value: $w.lightningMotion, range: 0...1.5, step: 0.05,
                             recommended: rec.lightningMotion)
            VideoTextRow(title: "Negative prompt", text: $w.negative)
            HStack(spacing: 8) {
                ThemedPillButton(title: "Fast mode", systemImage: "bolt", style: .glass, height: 36) { w = WanSettings.fast }
                    .fixedSize()
                Spacer(minLength: 0)
            }
            SettingsNote(text: "Fast mode = Lightning 1.0 on the motion stage, 4 steps, split 2, CFG 1 / 1. One Wan run is 5 s (81 frames, 16 fps); 10 or 15 s are made in parts from the last frame and joined. No sound with Wan.")
            if w.split >= w.steps {
                PictureWarnings(warnings: ["The split step should be lower than the total steps."])
            }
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

/// "Video LoRAs": the Cloud GPU's LoRA files for the selected video model only (Wan or LTX),
/// a high + low pair as one row, each with on/off and one strength (0.0–1.5; default 0.9
/// for Wan, 0.5 for LTX). Picture LoRAs and the Wan Lightning LoRAs aren't listed; unknown
/// files are under "Other (may not work)". Nothing locked.
struct VideoLoRAsGroup: View {
    @Binding var s: VideoSettings
    var title: String = "Video LoRAs"
    @ObservedObject private var list: VideoLoRAList = VideoLoRAList.shared
    @State private var showOther = false

    /// Read from the Cloud GPU each time this opens (with subfolders like "wan/…", "ltx/…").
    private var files: [String] {
        _ = list.version
        return list.files
    }

    /// Rows for a kind: files grouped by their pair name.
    private func rows(_ kind: VideoLoRAKind) -> [VideoLoRAPair] {
        var groups: [String: [String]] = [:]
        for f in files where VideoLoRAKind.of(f) == kind {
            groups[VideoLoRAKind.pairKey(f), default: []].append(f)
        }
        return groups.keys.sorted().map { (k: String) -> VideoLoRAPair in VideoLoRAPair(key: k, files: groups[k] ?? []) }
    }

    var body: some View {
        let kind: VideoLoRAKind = s.engine == .wan ? .wan : .ltx
        let main: [VideoLoRAPair] = rows(kind)
        let other: [VideoLoRAPair] = rows(.other)
        CompactGroup {
            if list.loading && list.files.isEmpty { ProgressView().tint(Theme.accent).padding(.vertical, 6) }
            HStack {
                Text(title + " · " + s.engine.shortName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                Text("\(s.loras(for: s.engine).count) on").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.vertical, 8)
            if main.isEmpty {
                SettingsNote(text: "No \(s.engine.shortName) LoRAs found on the Cloud GPU (ComfyUI/models/loras). Tap Test in Settings › Servers to read them again.")
            }
            ForEach(main) { (p: VideoLoRAPair) in
                VideoLoRARow(pair: p, s: $s)
            }
            if !other.isEmpty {
                Button { withAnimation(appSpring) { showOther.toggle() } } label: {
                    HStack {
                        Text("Other (may not work) · \(other.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
                        Spacer(minLength: 6)
                        Image(systemName: showOther ? "chevron.up" : "chevron.down").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showOther {
                    ForEach(other) { (p: VideoLoRAPair) in
                        VideoLoRARow(pair: p, s: $s)
                    }
                }
            }
        }
        .onAppear { VideoLoRAList.shared.refresh() }
    }
}

/// One LoRA row: a single file, or a high + low pair.
struct VideoLoRAPair: Identifiable {
    let key: String
    let files: [String]
    var id: String { key }

    var title: String {
        files.count > 1 ? key + " (high + low)" : (((files.first ?? key) as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}

struct VideoLoRARow: View {
    let pair: VideoLoRAPair
    @Binding var s: VideoSettings

    private var defaultStrength: Double { s.engine == .wan ? 0.9 : 0.5 }

    private var on: Binding<Bool> {
        Binding(get: { pair.files.contains { s.videoLoRAs[$0] != nil } },
                set: { (v: Bool) in
                    var l = s.videoLoRAs
                    let current: Double = pair.files.compactMap { l[$0] }.first ?? defaultStrength
                    for f in pair.files { l[f] = v ? current : nil }
                    s.videoLoRAs = l
                })
    }

    private var strength: Binding<Double> {
        Binding(get: { pair.files.compactMap { s.videoLoRAs[$0] }.first ?? defaultStrength },
                set: { (v: Double) in
                    var l = s.videoLoRAs
                    for f in pair.files { l[f] = (v * 20).rounded() / 20 }
                    s.videoLoRAs = l
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(pair.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                LoRAInfoButton(file: pair.files.first ?? pair.title, worksWith: s.engine == .wan ? "Wan 2.2 video" : "LTX video",
                               strength: defaultStrength)
                VideoLoRAUseMenu(files: pair.files)
                Toggle("", isOn: on).labelsHidden().tint(Theme.accent)
            }
            if on.wrappedValue {
                PictureDoubleRow(title: "Strength", value: strength, range: 0...1.5, step: 0.05, recommended: defaultStrength)
            }
        }
        .padding(.vertical, 4)
    }
}

/// "⋯" → Use for: Wan / LTX / Pictures / Hide (saved per file), or automatic.
struct VideoLoRAUseMenu: View {
    let files: [String]

    private func item(_ title: String, _ kind: VideoLoRAKind?) -> ThemedMenuItem {
        let current: VideoLoRAKind? = files.first.flatMap { VideoLoRAUse.get($0) }
        return ThemedMenuItem(title: title, selected: current == kind, action: {
            for f in files { VideoLoRAList.shared.setUse(f, kind) }
        })
    }

    var body: some View {
        ThemedMenu(items: [ThemedMenuItem(title: "Use for", disabled: true),
                           item("Automatic (from the name)", nil), item("Wan", .wan), item("LTX", .ltx),
                           item("Pictures", .picture), item("Hide", .hidden)],
                   title: "LoRA", width: 240) {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 30, height: 30)
        }
        .accessibilityLabel("Use this LoRA for")
    }
}
