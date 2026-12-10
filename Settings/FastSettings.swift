import Foundation

/// "Use fast settings" for speed LoRAs: remembers the settings from before, and puts
/// them back when that LoRA is turned off.
@MainActor
enum FastSettings {
    private static let backupKey = "fastSettingsBackup"
    private static let loraKey = "fastSettingsLoRA"

    private struct Backup: Codable {
        var steps: Int
        var cfg: Double
        var sampler: Sampler
        var hiresFix: Bool
        var qualityLevel: QualityLevel?
        var presetName: String?
        var loraWeight: Double
    }

    /// The speed LoRA whose fast settings are in use (nil = none).
    static var activeLoRAID: UUID? {
        UserDefaults.standard.string(forKey: loraKey).flatMap(UUID.init(uuidString:))
    }

    static func isUsing(_ lora: ImportedLoRA) -> Bool { activeLoRAID == lora.id }

    /// True when the settings already match what the LoRA needs.
    static func looksFast(_ s: GenerationSettings, for info: SpeedLoRAInfo) -> Bool {
        s.steps <= info.steps + 2 && abs(s.cfgScale - info.cfg) < 0.6 && s.sampler == info.sampler
    }

    /// Turns the LoRA on and sets its steps, CFG, sampler and weight.
    static func use(_ lora: ImportedLoRA, settings: SettingsStore, models: ModelStore) {
        guard let info = lora.speed else { return }
        let current = settings.settings
        if activeLoRAID == nil && activePCLoRA == nil {
            let backup = Backup(steps: current.steps, cfg: current.cfgScale, sampler: current.sampler,
                                hiresFix: current.hiresFix, qualityLevel: current.qualityLevel,
                                presetName: current.presetName, loraWeight: lora.weight)
            if let data = try? JSONEncoder().encode(backup) {
                UserDefaults.standard.set(data, forKey: backupKey)
            }
        }
        UserDefaults.standard.set(lora.id.uuidString, forKey: loraKey)
        let engine = models.activeEngine
        let isXL = models.selectedModel?.isSDXL == true
        settings.silently { s in
            s.steps = info.steps
            s.cfgScale = info.cfg
            s.sampler = engine.supportedSamplers.contains(info.sampler) ? info.sampler : s.sampler
            s.hiresFix = false
            s.qualityLevel = isXL ? .fast : nil
            s.presetName = nil
        }
        settings.currentSpeed = info
        if !lora.enabled { models.setLoRAEnabled(lora.id, true) }
        models.setLoRAWeight(lora.id, info.weight)
    }

    // MARK: PC speed LoRAs ("Use my PC": LoRA files on the PC)

    private static let pcKey = "fastSettingsPCLoRA"

    /// The PC speed LoRA whose preset is in use (file name), nil = none.
    static var activePCLoRA: String? { UserDefaults.standard.string(forKey: pcKey) }

    /// A PC speed LoRA was turned on: its preset once (the person's values are kept as
    /// a backup and come back when it's turned off).
    static func usePC(_ name: String, info: SpeedLoRAInfo, settings: SettingsStore) {
        let current = settings.settings
        if activePCLoRA == nil && activeLoRAID == nil {
            let backup = Backup(steps: current.steps, cfg: current.cfgScale, sampler: current.sampler,
                                hiresFix: current.hiresFix, qualityLevel: current.qualityLevel,
                                presetName: current.presetName, loraWeight: 1.0)
            if let data = try? JSONEncoder().encode(backup) {
                UserDefaults.standard.set(data, forKey: backupKey)
            }
        }
        UserDefaults.standard.set(name, forKey: pcKey)
        settings.silently { (s: inout GenerationSettings) in
            s.steps = info.steps
            s.cfgScale = info.cfg
            s.sampler = info.sampler
            s.hiresFix = false
            s.presetName = nil
        }
    }

    /// The PC speed LoRA was turned off: the person's previous settings come back.
    @discardableResult
    static func restorePC(settings: SettingsStore) -> Bool {
        guard activePCLoRA != nil else { return false }
        UserDefaults.standard.removeObject(forKey: pcKey)
        guard activeLoRAID == nil else { return false }
        defer { UserDefaults.standard.removeObject(forKey: backupKey) }
        guard let data = UserDefaults.standard.data(forKey: backupKey),
              let b = try? JSONDecoder().decode(Backup.self, from: data) else { return false }
        settings.silently { (s: inout GenerationSettings) in
            s.steps = b.steps
            s.cfgScale = b.cfg
            s.sampler = b.sampler
            s.hiresFix = b.hiresFix
            s.qualityLevel = b.qualityLevel == .fast ? nil : b.qualityLevel
            s.presetName = b.presetName
            s.clamp()
        }
        return true
    }

    /// Called when the enabled LoRAs change. Returns true when settings were restored.
    @discardableResult
    static func restoreIfNeeded(settings: SettingsStore, models: ModelStore) -> Bool {
        guard let id = activeLoRAID else { return false }
        if models.enabledLoRAs.contains(where: { $0.id == id }) { return false }
        defer {
            UserDefaults.standard.removeObject(forKey: backupKey)
            UserDefaults.standard.removeObject(forKey: loraKey)
        }
        guard let data = UserDefaults.standard.data(forKey: backupKey),
              let b = try? JSONDecoder().decode(Backup.self, from: data) else { return false }
        settings.silently { s in
            s.steps = b.steps
            s.cfgScale = b.cfg
            s.sampler = b.sampler
            s.hiresFix = b.hiresFix
            s.qualityLevel = b.qualityLevel == .fast ? nil : b.qualityLevel
            s.presetName = b.presetName
            s.clamp()
        }
        models.setLoRAWeight(id, b.loraWeight)
        return true
    }
}
