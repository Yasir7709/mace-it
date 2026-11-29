import Foundation
import SwiftUI

/// Loads and saves GenerationSettings as Application Support/settings.json.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: GenerationSettings {
        didSet {
            if settings != oldValue { save() }
        }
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
            settings.sampler = first
        }
    }

    func resetToDefaults() {
        settings = GenerationSettings()
    }
}
