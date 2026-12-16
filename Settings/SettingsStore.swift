import Foundation
import SwiftUI

/// Loads and saves GenerationSettings as Application Support/settings.json.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: GenerationSettings {
        didSet {
            guard settings != oldValue else { return }
            // Changing a quality-related value by hand turns the level into "Custom".
            if !suppressCustom, settings.qualityLevel != nil || settings.presetName != nil,
               settings.qualityLevel == oldValue.qualityLevel, settings.presetName == oldValue.presetName,
               GenerationSettings.qualityFieldsDiffer(settings, oldValue) {
                settings.qualityLevel = nil // (does not re-run didSet; saved below)
                settings.presetName = nil
            }
            save()
        }
    }

    /// Set while the app itself changes values (quality level, model switch).
    private var suppressCustom = false

    /// The enabled speed LoRA's needs (kept up to date by the root view), used by "Fast".
    var currentSpeed: SpeedLoRAInfo?

    /// Applies a quality level for the selected model.
    func applyQuality(_ level: QualityLevel, model: ImportedModel?) {
        suppressCustom = true
        settings = level.apply(to: settings, model: model, speed: currentSpeed)
        suppressCustom = false
    }

    /// Uses a model's saved recommended settings: through the quality level when one is
    /// chosen, otherwise directly (steps, CFG, sampler, CLIP skip).
    func applyRecommended(for model: ImportedModel) {
        if let level = settings.qualityLevel {
            applyQuality(level, model: model)
            return
        }
        let rec = model.recommended
        silently { s in
            if let v = rec?.steps { s.steps = v }
            if let v = rec?.cfg { s.cfgScale = v }
            if let v = rec?.sampler, model.engine.supportedSamplers.contains(v) { s.sampler = v }
            if let v = rec?.clipSkip { s.clipSkip = v } else if model.looksAnime { s.clipSkip = 2 }
            s.clamp()
        }
    }

    /// Changes made by the app (not the person) that must not switch to "Custom".
    func silently(_ change: (inout GenerationSettings) -> Void) {
        suppressCustom = true
        var s = settings
        change(&s)
        settings = s
        suppressCustom = false
    }

    private let fileURL: URL

    init() {
        fileURL = AppPaths.applicationSupport.appendingPathComponent("settings.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(GenerationSettings.self, from: data) {
            var s = decoded
            if s.settingsVersion < 2 {
                // Version 1 could leave a very low step count saved (e.g. 7), which makes
                // poor Core ML images. Reset steps to the default of 20 once.
                s.steps = GenerationSettings().steps
            }
            if s.settingsVersion < 3 {
                // Phase 4: Edit Picture strength now defaults to 65 %.
                s.strength = GenerationSettings.editStrengthDefault
            }
            s.settingsVersion = GenerationSettings.currentVersion
            s.clamp()
            settings = s
        } else {
            settings = GenerationSettings()
        }
        // Write back right away so a migrated file is stored in the new format.
        save()
    }

    func save() {
        let snapshot = settings
        let url = fileURL
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            print("Settings save failed: \(error)")
        }
    }

    /// Makes sure the chosen sampler is one the engine supports.
    func ensureSamplerSupported(by engine: EngineKind) {
        let list = engine.supportedSamplers
        if !list.contains(settings.sampler), let first = list.first {
            silently { $0.sampler = first }
        }
    }

    func resetToDefaults() {
        settings = GenerationSettings()
    }
}

// MARK: Settings per model

/// The quality values one model keeps (switching models restores its own values).
struct ModelQualityValues: Codable {
    var steps: Int
    var cfgScale: Double
    var sampler: Sampler
    var clipSkip: Int
    var width: Int
    var height: Int
    var hiresFix: Bool
    var hiresSteps: Int
    var hiresStrength: Double
    var qualityLevel: QualityLevel?
    var presetName: String?

    init(_ s: GenerationSettings) {
        steps = s.steps; cfgScale = s.cfgScale; sampler = s.sampler; clipSkip = s.clipSkip
        width = s.width; height = s.height; hiresFix = s.hiresFix; hiresSteps = s.hiresSteps
        hiresStrength = s.hiresStrength; qualityLevel = s.qualityLevel; presetName = s.presetName
    }

    func apply(to s: inout GenerationSettings) {
        s.steps = steps; s.cfgScale = cfgScale; s.sampler = sampler; s.clipSkip = clipSkip
        s.width = width; s.height = height; s.hiresFix = hiresFix; s.hiresSteps = hiresSteps
        s.hiresStrength = hiresStrength; s.qualityLevel = qualityLevel; s.presetName = presetName
    }
}

extension SettingsStore {
    /// The selected model changed (phone model or a server model): the old model's values
    /// are saved, the new model's own values come back (first time: the values stay).
    /// Returns true when the new model had its own saved values.
    @discardableResult
    func switchModelSettings(from old: String, to new: String) -> Bool {
        guard old != new else { return true }
        let d = UserDefaults.standard
        if !old.isEmpty, let data = try? JSONEncoder().encode(ModelQualityValues(settings)) {
            d.set(data, forKey: "settings.model." + old)
        }
        guard let data = d.data(forKey: "settings.model." + new),
              let saved = try? JSONDecoder().decode(ModelQualityValues.self, from: data) else { return false }
        silently { (s: inout GenerationSettings) in
            saved.apply(to: &s)
            s.clamp()
        }
        return true
    }
}

/// "phone|<model id>" or "server|<server key>|<model file>": the one selected model.
@MainActor
enum SelectedModelKey {
    static func current(models: ModelStore, pc: PCLink) -> String {
        if pc.isActive { return "server|" + pc.activeKey + "|" + (pc.effectiveModel ?? "") }
        return "phone|" + (models.selectedModelID?.uuidString ?? "preview")
    }
}

extension SettingsStore {
    /// Imagine's saved settings (read from settings.json, for code without the store).
    nonisolated static func savedSettings() -> GenerationSettings {
        let url = AppPaths.applicationSupport.appendingPathComponent("settings.json")
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(GenerationSettings.self, from: d) else {
            return GenerationSettings()
        }
        return s
    }
}
