import Foundation

/// Simple › Quality on a server (Cloud GPU / My PC, SDXL): its own presets, never the
/// iPhone's LoRA switches. Fast = the server's speed LoRA; Low–Ultra = no speed LoRA, the
/// model family's recommended CFG / sampler.
struct ServerPreset {
    var steps: Int
    var cfg: Double
    var sampler: String
    var scheduler: String
    /// The server LoRA file used for Fast (nil = none).
    var speedLoRA: String?
    var hires: Bool

    /// "4 steps · CFG 1 · lcm · sgm_uniform"
    var detail: String {
        let c: String = cfg == cfg.rounded() ? String(Int(cfg)) : String(format: "%.1f", cfg)
        return "\(steps) steps · CFG \(c) · \(sampler) · \(scheduler)" + (hires ? " · hi-res 1.5×" : "")
    }
}

enum ServerQuality {
    static let levels: [QualityLevel] = [.fast, .veryLow, .low, .medium, .high, .ultra]

    /// CFG / sampler / scheduler the model family recommends.
    static func family(_ model: String) -> (cfg: Double, sampler: String, scheduler: String) {
        switch QualityTags.family(name: model) {
        case .anime?: return (5, "euler_ancestral", "normal")
        case .pony?: return (7, "euler_ancestral", "normal")
        default: return (5, "dpmpp_2m", "karras")
        }
    }

    static func preset(_ level: QualityLevel, model: String, loras: [String]) -> ServerPreset {
        let fam = family(model)
        switch level {
        case .fast:
            if let dmd = loras.first(where: { $0.lowercased().contains("dmd2") }) {
                return ServerPreset(steps: 4, cfg: 1, sampler: "lcm", scheduler: "sgm_uniform", speedLoRA: dmd, hires: false)
            }
            if let hyper = loras.first(where: { SpeedLoRAInfo.detect(($0 as NSString).lastPathComponent)?.kind == .hyper }) {
                return ServerPreset(steps: 8, cfg: 1, sampler: "euler", scheduler: "sgm_uniform", speedLoRA: hyper, hires: false)
            }
            return ServerPreset(steps: 10, cfg: fam.cfg, sampler: fam.sampler, scheduler: fam.scheduler, speedLoRA: nil, hires: false)
        case .veryLow:
            return ServerPreset(steps: 10, cfg: fam.cfg, sampler: fam.sampler, scheduler: fam.scheduler, speedLoRA: nil, hires: false)
        case .low:
            return ServerPreset(steps: 15, cfg: fam.cfg, sampler: fam.sampler, scheduler: fam.scheduler, speedLoRA: nil, hires: false)
        case .medium:
            return ServerPreset(steps: 22, cfg: fam.cfg, sampler: fam.sampler, scheduler: fam.scheduler, speedLoRA: nil, hires: false)
        case .high:
            return ServerPreset(steps: 30, cfg: fam.cfg, sampler: fam.sampler, scheduler: fam.scheduler, speedLoRA: nil, hires: false)
        case .ultra:
            return ServerPreset(steps: 30, cfg: fam.cfg, sampler: fam.sampler, scheduler: fam.scheduler, speedLoRA: nil, hires: true)
        }
    }
}

/// Measured speed per server (seconds per step + the fixed part), for the Quality cards.
@MainActor
final class ServerTiming: ObservableObject {
    static let shared = ServerTiming()
    @Published private(set) var version = 0

    private init() {}

    func record(key: String, secondsPerStep: Double, overhead: Double) {
        guard secondsPerStep > 0, secondsPerStep < 60 else { return }
        let d = UserDefaults.standard
        let old = d.double(forKey: "server.sps." + key)
        let mix = old > 0 ? old * 0.6 + secondsPerStep * 0.4 : secondsPerStep
        d.set(mix, forKey: "server.sps." + key)
        let oldO = d.double(forKey: "server.overhead." + key)
        d.set(oldO > 0 ? oldO * 0.6 + overhead * 0.4 : overhead, forKey: "server.overhead." + key)
        version += 1
    }

    /// Seconds for `steps` on that server (nil until a job was measured there).
    func estimate(key: String, steps: Int, hires: Bool) -> Double? {
        let d = UserDefaults.standard
        let sps = d.double(forKey: "server.sps." + key)
        guard sps > 0 else { return nil }
        let pass = sps * Double(steps)
        return d.double(forKey: "server.overhead." + key) + pass + (hires ? pass * 0.5 * 2.25 / 2 : 0)
    }
}

extension PCLink {
    /// "Qwen Image 2.1 Turbo (edit + generate)" in the model menu.
    static let qwenModelID = "qwen21:generate"

    /// Cloud icon for a Cloud GPU, a monitor for My PC.
    var icon: String { isCloud ? "cloud" : "desktopcomputer" }

    /// The Qwen 2.1 model is picked (and available) on the active server.
    var usesQwenModel: Bool { model == PCLink.qwenModelID && lists.qwenReady }
}

extension PCChat {
    var icon: String { activeCloudServer == nil ? "desktopcomputer" : "cloud" }
}

// MARK: Warm-up and list refresh

extension PCLink {
    /// After a "missing node / model" error: read the lists again (in the background).
    func refreshListsSoon() {
        listsAt[activeKey] = nil
        Task { [weak self] in _ = await self?.test(refreshLists: false) }
    }

    /// A tiny job per model (SDXL and Qwen 2.1: 1 step, 256×256, thrown away), so the first
    /// real picture doesn't pay the full model load. Once per server session; never blocks.
    func warmUp() {
        let key = activeKey
        guard isActive, !warmed.contains(key), !warming, let c = client else { return }
        warmed.insert(key)
        let l = lists
        let checkpoint: String? = (model != nil && model != PCLink.qwenModelID ? model : nil) ?? l.checkpoints.first
        let cloud = isCloud
        warming = true
        Task { [weak self] in
            var graphs: [[String: Any]] = []
            if let ckpt = checkpoint {
                let spec = ComfyJobSpec(model: ckpt, loras: [], positive: "warm up", negative: "", width: 256, height: 256,
                                        steps: 1, cfg: 1, sampler: "euler", scheduler: "normal", seed: 1, clipSkip: 1)
                graphs.append(ComfyWorkflow.toTemp(ComfyWorkflow.txt2img(spec)))
            }
            if let q = ComfyWorkflow.qwenGenerate(lists: l, prompt: "warm up", width: 256, height: 256, batch: 1, seed: 1,
                                                  sigmas: "1.0, 0") {
                graphs.append(q)
            }
            for g in graphs {
                if let result = try? await c.runJob(g, previews: false, onEvent: { (_: ComfyEvent) in }), cloud {
                    await c.deleteHistory(result.promptID)
                }
            }
            self?.warming = false
        }
    }
}
