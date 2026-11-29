import SwiftUI

/// The model author's recommended settings (e.g. from its Civitai page), saved per model.
/// Quality levels in Settings › Simple start from these values.
struct RecommendedSheet: View {
    let model: ImportedModel
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var steps: Double = 25
    @State private var cfg: Double = 7
    @State private var sampler: Sampler = .dpmpp2mKarras
    @State private var clipSkip: Int = 1

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Recommended settings") { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("For \(model.displayName). Copy the values from the model's page (e.g. Civitai). Quality levels start from them.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                    CompactGroup {
                        CompactSlider(title: "Steps", topic: .steps, value: $steps, range: 8...50, step: 1,
                                      valueText: "\(Int(steps))")
                        CompactSlider(title: "CFG", topic: .cfg, value: $cfg, range: 1...15, step: 0.5,
                                      valueText: GenerationController.format(cfg))
                        CompactRow(title: "Sampler", topic: .sampler) {
                            Menu {
                                ForEach(model.engine.supportedSamplers) { s in
                                    Button(s.displayName) { sampler = s }
                                }
                            } label: { MenuValueLabel(text: sampler.displayName) }
                        }
                        if model.engine == .mlx {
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
                    HStack(spacing: 8) {
                        Button {
                            save()
                        } label: {
                            Text("Save")
                                .font(Theme.bodyMedium)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Capsule().fill(Theme.accentGradient).opacity(0.9))
                        }
                        .buttonStyle(PressableStyle())
                        if model.recommended != nil {
                            AppTextButton(title: "Clear", role: .destructive) {
                                models.setRecommended(model.id, nil)
                                dismiss()
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        let rec = model.recommended
        steps = Double(rec?.steps ?? 25)
        cfg = rec?.cfg ?? 7
        let supported = model.engine.supportedSamplers
        sampler = rec?.sampler ?? (supported.contains(.dpmpp2mKarras) ? .dpmpp2mKarras : (supported.first ?? .dpmpp2m))
        clipSkip = rec?.clipSkip ?? 1
    }

    private func save() {
        let rec = RecommendedSettings(steps: Int(steps), cfg: cfg, sampler: sampler,
                                      clipSkip: model.engine == .mlx ? clipSkip : nil)
        models.setRecommended(model.id, rec)
        // If this is the selected model, re-apply the quality level with the new values.
        if models.selectedModelID == model.id, let level = settingsStore.settings.qualityLevel {
            var updated = model
            updated.recommended = rec
            settingsStore.applyQuality(level, model: updated)
        }
        Haptics.success()
        dismiss()
    }
}
