import Foundation

/// Models removed from the server (Dec 2026): Krea 2 Turbo, the DMD2 / Hyper-SDXL speed LoRAs,
/// the server's Fooocus inpaint files and the LTX Oral Suite LoRA. Old settings that used
/// Krea switch to Z-Image Turbo once (and say so once).
@MainActor
enum RemovedModels {
    private static let doneKey = "migration.kreaToZImage"

    static func migrate() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: doneKey) else { return }
        d.set(true, forKey: doneKey)
        var changed: [String] = []
        // Imagine model per server (saved as pc.model / pc.model.<server>).
        for (key, value) in d.dictionaryRepresentation() where key.hasPrefix("pc.model") {
            if (value as? String) == TurboModel.removedKreaID {
                d.set(TurboModel.zImage.rawValue, forKey: key)
                if !changed.contains("Imagine model") { changed.append("Imagine model") }
            }
        }
        let pc = PCLink.shared
        if pc.model == TurboModel.removedKreaID {
            pc.model = TurboModel.zImage.rawValue
            if !changed.contains("Imagine model") { changed.append("Imagine model") }
        }
        // Characters that used Krea.
        let store = CharacterStore.shared
        for c in store.characters where c.serverModel == TurboModel.removedKreaID {
            var copy: ChatCharacter = c
            copy.serverModel = TurboModel.zImage.rawValue
            store.save(copy)
            changed.append(c.name)
        }
        guard !changed.isEmpty else { return }
        PopupCenter.shared.notice("Krea 2 was removed",
                                  message: "Krea 2 Turbo is no longer on the server. These now use Z-Image Turbo: "
                                  + changed.joined(separator: ", ") + ".")
    }
}
