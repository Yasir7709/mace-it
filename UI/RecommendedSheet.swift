import SwiftUI
import UniformTypeIdentifiers

/// A model's recommended settings: look them up on Civitai (optional, needs internet)
/// or enter them by hand. Quality levels and model switching use the saved values.
struct RecommendedSheet: View {
    let model: ImportedModel
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var steps: Double = 25
    @State private var cfg: Double = 7
    @State private var sampler: Sampler = .dpmpp2mKarras
    @State private var clipSkip: Int = 1

    @State private var searching = false
    @State private var found: Civitai.Found?
    @State private var lookupMessage: String?
    @State private var showDebug = false
    @State private var pickOriginal = false
    @State private var hashing = false

    private var current: ImportedModel { models.models.first { $0.id == model.id } ?? model }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Recommended settings") { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("For \(current.displayName). Quality levels and switching to this model use these values.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)

                    findButton
                    if current.sha256 == nil {
                        // Older imports have no fingerprint: pick the original file once.
                        Button {
                            pickOriginal = true
                        } label: {
                            Label(hashing ? "Reading the file…" : "Match exactly: pick the original .safetensors file",
                                  systemImage: "doc.text.magnifyingglass")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                        .disabled(hashing)
                        Text("Without it the app searches Civitai by name, which can find the wrong model.")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if let message = lookupMessage {
                        Text(message)
                            .font(Theme.caption)
                            .foregroundStyle(Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let f = found { foundCard(f) }

                    Text("SETTINGS").font(Theme.sectionHeader).foregroundStyle(Theme.textTertiary).padding(.top, 4)
                    CompactGroup {
                        CompactSlider(title: "Steps", topic: .steps, value: $steps, range: 8...50, step: 1,
                                      valueText: "\(Int(steps))")
                        CompactSlider(title: "CFG", topic: .cfg, value: $cfg, range: 1...15, step: 0.5,
                                      valueText: GenerationController.format(cfg))
                        CompactRow(title: "Sampler", topic: .sampler) {
                            Menu {
                                ForEach(current.engine.supportedSamplers) { s in
                                    Button(s.displayName) { sampler = s }
                                }
                            } label: { MenuValueLabel(text: sampler.displayName) }
                        }
                        if current.engine == .mlx {
                            CompactRow(title: "CLIP skip", topic: .clipSkip) {
                                Picker("CLIP skip", selection: $clipSkip) {
                                    Text("1").tag(1)
                                    Text("2").tag(2)
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 96)
                            }
                        }
                    }
                    savedExtras
                    HStack(spacing: 8) {
                        Button { save(source: current.recommended?.source) } label: {
                            Text("Save")
                                .font(Theme.bodyMedium)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Capsule().fill(Theme.accentGradient).opacity(0.9))
                        }
                        .buttonStyle(PressableStyle())
                        if current.recommended != nil {
                            AppTextButton(title: "Clear", role: .destructive) {
                                models.setRecommended(model.id, nil)
                                load()
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .onAppear(perform: load)
        .fileImporter(isPresented: $pickOriginal,
                      allowedContentTypes: [UTType(filenameExtension: "safetensors") ?? .data],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            hashing = true
            let id = model.id
            Task {
                let hash = await Task.detached(priority: .userInitiated) { () -> String? in
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    return Civitai.sha256(of: url)
                }.value
                hashing = false
                if let h = hash {
                    models.setSHA256(id, h)
                    find()
                } else {
                    lookupMessage = "Couldn't read that file."
                }
            }
        }
    }

    // MARK: Lookup

    private var findButton: some View {
        Button {
            find()
        } label: {
            HStack(spacing: 8) {
                if searching { ProgressView().tint(.white) } else { Image(systemName: "magnifyingglass") }
                Text(searching ? "Looking up on Civitai…" : "Find recommended settings")
                    .lineLimit(1)
            }
            .font(Theme.bodyMedium)
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Capsule().fill(Theme.fillStrong))
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .disabled(searching)
        .overlay(alignment: .bottomLeading) {
            Text("Needs internet · optional")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
                .offset(x: 4, y: 14)
        }
        .padding(.bottom, 10)
    }

    private func find() {
        searching = true
        lookupMessage = nil
        found = nil
        let m = current
        Task {
            var hash = m.sha256
            if hash == nil && m.engine == .mlx && m.needsConversion {
                // Older import that still has its original file: fingerprint it once.
                let url = m.url
                hash = await Task.detached(priority: .userInitiated) { Civitai.sha256(of: url) }.value
                if let h = hash { models.setSHA256(m.id, h) }
            }
            do {
                let result = try await Civitai.find(sha256: hash, name: m.name, engine: m.engine)
                found = result
                if result.exampleCount == 0 && result.source != "From the model description" {
                    lookupMessage = "Found the model, but its example images have no settings. Enter them by hand."
                }
            } catch {
                lookupMessage = error.localizedDescription
            }
            searching = false
        }
    }

    private func foundCard(_ f: Civitai.Found) -> some View {
        CompactGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(f.modelName).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                Text("\(f.source) · base \(f.baseModel)")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 3) { withAnimation { showDebug.toggle() } }
                if showDebug {
                    Text(f.debug.isEmpty ? "(no requests logged)" : f.debug.joined(separator: "\n"))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !f.matches(current.familyValue) {
                    Text("This looks like a \(f.baseModel) model, not \(current.familyValue.displayName) — check it's the right one.")
                        .font(Theme.caption).foregroundStyle(Color.orange)
                }
                Divider().opacity(0.3)
                valueLine("Steps", f.steps.map(String.init))
                valueLine("CFG", f.cfg.map { GenerationController.format($0) })
                valueLine("Sampler", f.sampler?.displayName)
                if let note = f.samplerNote {
                    Text(note).font(Theme.caption).foregroundStyle(Color.orange)
                }
                valueLine("CLIP skip", f.clipSkip.map(String.init))
                if let w = f.width, let h = f.height { valueLine("Size", "\(w)×\(h)") }
                if !f.trainedWords.isEmpty { valueLine("Trigger words", f.trainedWords.joined(separator: ", ")) }
                if let neg = f.negativePrompt {
                    Text("Negative prompt: \(neg)").font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(3)
                }
                Button {
                    apply(f)
                } label: {
                    Text("Apply & save")
                        .font(Theme.bodyMedium)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(Capsule().fill(Theme.accentGradient).opacity(0.9))
                }
                .buttonStyle(PressableStyle())
                .padding(.top, 4)
            }
            .padding(.vertical, 6)
        }
    }

    private func valueLine(_ title: String, _ value: String?) -> some View {
        HStack {
            Text(title).font(Theme.body)
            Spacer()
            Text(value ?? "—").font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.textSecondary).lineLimit(2)
        }
    }

    /// Saved trigger words / negative prompt with buttons to insert them.
    @ViewBuilder
    private var savedExtras: some View {
        let rec = current.recommended
        if let words = rec?.trainedWords, !words.isEmpty {
            Text("TRIGGER WORDS").font(Theme.sectionHeader).foregroundStyle(Theme.textTertiary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(words, id: \.self) { word in
                        AppTextButton(title: word, systemImage: "plus") {
                            let p = app.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !p.lowercased().contains(word.lowercased()) {
                                app.prompt = p.isEmpty ? word : p + ", " + word
                            }
                            Haptics.light()
                            app.showToast("Added “\(word)”")
                        }
                    }
                }
            }
        }
        if let neg = rec?.negativePrompt, !neg.isEmpty {
            AppTextButton(title: "Use suggested negative prompt", systemImage: "text.badge.minus") {
                settingsStore.settings.negativePrompt = neg
                Haptics.light()
                app.showToast("Negative prompt set")
            }
        }
    }

    // MARK: Saving

    private func load() {
        let rec = current.recommended
        steps = Double(rec?.steps ?? 25)
        cfg = rec?.cfg ?? 7
        let supported = current.engine.supportedSamplers
        sampler = rec?.sampler ?? (supported.contains(.dpmpp2mKarras) ? .dpmpp2mKarras : (supported.first ?? .dpmpp2m))
        clipSkip = rec?.clipSkip ?? (current.looksAnime ? 2 : 1)
    }

    private func apply(_ f: Civitai.Found) {
        if let v = f.steps { steps = Double(v) }
        if let v = f.cfg { cfg = v }
        if let v = f.sampler { sampler = v }
        if let v = f.clipSkip { clipSkip = v }
        var rec = buildRecommended(source: "Civitai (\(f.exampleCount) example images)")
        rec.trainedWords = f.trainedWords.isEmpty ? nil : f.trainedWords
        rec.negativePrompt = f.negativePrompt
        rec.width = f.width
        rec.height = f.height
        // Civitai says Pony / Illustrious / NoobAI: remember it (CLIP skip 2 default, card label).
        if current.isSDXL && f.style != .standard { models.setStyle(model.id, f.style) }
        commit(rec)
        found = nil
    }

    private func buildRecommended(source: String?) -> RecommendedSettings {
        var rec = current.recommended ?? RecommendedSettings()
        rec.steps = Int(steps)
        rec.cfg = cfg
        rec.sampler = sampler
        rec.clipSkip = current.engine == .mlx ? clipSkip : nil
        rec.source = source ?? "Entered by hand"
        return rec
    }

    private func save(source: String?) {
        commit(buildRecommended(source: source ?? "Entered by hand"))
        dismiss()
    }

    private func commit(_ rec: RecommendedSettings) {
        models.setRecommended(model.id, rec)
        // The selected model uses them right away.
        if models.selectedModelID == model.id {
            var updated = current
            updated.recommended = rec
            settingsStore.applyRecommended(for: updated)
        }
        Haptics.success()
        app.showToast("Recommended settings saved")
    }
}
