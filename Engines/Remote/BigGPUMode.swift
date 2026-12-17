import Foundation

/// Big GPU mode: a Cloud GPU with 80 GB or more VRAM (vram_total from /system_stats, read when
/// the server connects). Everything stays loaded: the chat model is never unloaded, ComfyUI is
/// never freed between jobs, and chat (Ollama) and ComfyUI run at the same time.
/// Below 80 GB the models swap (fix A) exactly as before.
@MainActor
enum BigGPUMode {
    /// 80 GB in GiB as ComfyUI reports it (a 96 GB card shows ~95.6 GiB, a 32 GB one ~31.4).
    static var thresholdGiB: Double { RulesStore.shared.double("num.bigGPU.thresholdGiB") }

    /// Remembers a server's total VRAM (bytes) from /system_stats.
    static func remember(_ key: String, bytes: Int64) {
        guard bytes > 0 else { return }
        UserDefaults.standard.set(Double(bytes), forKey: "gpu.vram." + key)
    }

    /// The server's total VRAM in GiB (0 = not known yet).
    static func vramGiB(_ key: String) -> Double {
        UserDefaults.standard.double(forKey: "gpu.vram." + key) / 1_073_741_824
    }

    static func isOn(_ key: String) -> Bool { vramGiB(key) >= thresholdGiB }

    /// The Cloud GPU in use (pictures / videos, else chat) is a big one.
    static var active: Bool {
        guard let s = PCLink.shared.activeServer ?? PCChat.shared.activeCloudServer else { return false }
        return isOn(s.id)
    }

    /// Settings › Servers: "Big GPU (96 GB): everything stays loaded" / "32 GB GPU: models swap".
    static func line(_ key: String) -> String? {
        let gb = vramGiB(key)
        guard gb > 0 else { return nil }
        let rounded = Int(gb.rounded(.up))
        return isOn(key) ? "Big GPU (\(rounded) GB): everything stays loaded" : "\(rounded) GB GPU: models swap"
    }
}
