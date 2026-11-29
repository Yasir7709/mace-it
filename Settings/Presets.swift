import Foundation
import SwiftUI

/// A LoRA and its weight inside a preset.
struct PresetLoRA: Codable, Hashable {
    var id: UUID
    var weight: Double
}

/// Saved generation settings ("Anime portrait", …), optionally linked to models.
struct SettingsPreset: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var settings: GenerationSettings
    var loras: [PresetLoRA]
    var linkedModelIDs: [UUID]
    var createdAt: Date
}

/// Presets are stored in Application Support/presets.json.
@MainActor
final class PresetStore: ObservableObject {
    static let shared = PresetStore()
    @Published private(set) var presets: [SettingsPreset] = []
    private let url = AppPaths.applicationSupport.appendingPathComponent("presets.json")

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url),
           let list = try? decoder.decode([SettingsPreset].self, from: data) {
            presets = list
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(presets) { try? data.write(to: url, options: .atomic) }
    }

    @discardableResult
    func add(name: String, settings: GenerationSettings, loras: [ImportedLoRA]) -> SettingsPreset {
        let preset = SettingsPreset(id: UUID(), name: PresetStore.clean(name), settings: settings,
                                    loras: loras.filter { $0.enabled }.map { PresetLoRA(id: $0.id, weight: $0.weight) },
                                    linkedModelIDs: [], createdAt: Date())
        presets.append(preset)
        save()
        return preset
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].name = PresetStore.clean(name)
        save()
    }

    func update(_ id: UUID, settings: GenerationSettings, loras: [ImportedLoRA]) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].settings = settings
        presets[i].loras = loras.filter { $0.enabled }.map { PresetLoRA(id: $0.id, weight: $0.weight) }
        save()
    }

    func duplicate(_ id: UUID) {
        guard let p = presets.first(where: { $0.id == id }) else { return }
        var copy = p
        copy.id = UUID()
        copy.name = p.name + " copy"
        copy.linkedModelIDs = []
        copy.createdAt = Date()
        presets.append(copy)
        save()
    }

    func delete(_ id: UUID) {
        presets.removeAll { $0.id == id }
        save()
    }

    /// Links a preset to models. A model can only be linked to one preset.
    func setLinks(_ id: UUID, models: [UUID]) {
        for i in presets.indices where presets[i].id != id {
            presets[i].linkedModelIDs.removeAll { models.contains($0) }
        }
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].linkedModelIDs = models
        save()
    }

    func preset(forModel modelID: UUID?) -> SettingsPreset? {
        guard let id = modelID else { return nil }
        return presets.first { $0.linkedModelIDs.contains(id) }
    }

    private static func clean(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "My preset" : String(t.prefix(40))
    }
}

extension SettingsStore {
    /// Applies a preset's generation settings and LoRAs; the label shows the preset name.
    func applyPreset(_ preset: SettingsPreset, models: ModelStore) {
        let p = preset.settings
        silently { s in
            s.steps = p.steps
            s.cfgScale = p.cfgScale
            s.sampler = p.sampler
            s.width = p.width
            s.height = p.height
            s.clipSkip = p.clipSkip
            s.hiresFix = p.hiresFix
            s.hiresSteps = p.hiresSteps
            s.hiresStrength = p.hiresStrength
            s.negativePrompt = p.negativePrompt
            s.safeMode = p.safeMode
            s.tiledVAE = p.tiledVAE
            s.qualityLevel = nil
            s.presetName = preset.name
            s.clamp()
        }
        ensureSamplerSupported(by: models.activeEngine)
        models.applyPresetLoRAs(preset.loras)
    }
}

extension ModelStore {
    /// Turns on exactly the preset's LoRAs with their weights (others off).
    func applyPresetLoRAs(_ list: [PresetLoRA]) {
        for lora in loras {
            if let entry = list.first(where: { $0.id == lora.id }) {
                setLoRAWeight(lora.id, entry.weight)
                setLoRAEnabled(lora.id, true)
            } else if lora.enabled {
                setLoRAEnabled(lora.id, false)
            }
        }
    }
}
