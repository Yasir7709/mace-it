import Foundation

/// The video model: Wan 2.2 (better motion, default) or LTX-2.5 (with sound).
enum VideoEngine: String, Codable, CaseIterable, Hashable {
    case wan, ltx

    var title: String { self == .wan ? "Wan 2.2 · better motion (default)" : "LTX-2.5 · with sound" }
    var shortName: String { self == .wan ? "Wan 2.2" : "LTX-2.5" }
}

/// Wan 2.2 values (nothing locked, with recommended values and a "Fast mode" preset).
struct WanSettings: Codable, Hashable {
    var steps: Int = 6
    var split: Int = 3
    var cfgMotion: Double = 3.5
    var cfgDetail: Double = 1.0
    var shift: Double = 8.0
    /// "Lightning on motion stage" (the high-noise lightx2v LoRA).
    var lightningMotion: Double = 0.0
    var negative: String = WanSettings.defaultNegative

    static var defaultNegative: String { RulesStore.shared.text("video.wan.negative") }
    static let recommended = WanSettings()

    /// Quality presets (shift 8, Lightning on the detail stage always 1.0).
    static var high: WanSettings {
        var s = WanSettings()
        s.steps = 8
        s.split = 4
        return s
    }

    /// "Fast": Lightning 1.0 on the motion stage, 4 steps, split 2, CFG 1 / 1.
    static var fast: WanSettings {
        var s = WanSettings()
        s.steps = 4
        s.split = 2
        s.cfgMotion = 1
        s.cfgDetail = 1
        s.lightningMotion = 1.0
        return s
    }
}

extension VideoSettings {
    /// Wan 2.2 unless LTX was chosen.
    var engine: VideoEngine {
        get { VideoEngine(rawValue: engineRaw ?? "") ?? .wan }
        set {
            // Wan is made in 5 s parts (rec. 5 s); LTX rec. 10 s.
            if newValue == .wan && engine == .ltx && duration == 10 { duration = 5 }
            if newValue == .ltx && engine == .wan && duration == 5 { duration = 10 }
            engineRaw = newValue.rawValue
        }
    }

    var wanValues: WanSettings {
        get { wan ?? WanSettings() }
        set { wan = newValue }
    }

    /// Wan runs are 5 s each (81 frames at 16 fps); longer videos are joined parts.
    var wanParts: Int { max(1, Int((Double(duration) / 5.0).rounded(.up))) }

    /// "Fast" / "Default" / "High" (Wan: from its values; changed by hand = "Custom").
    var qualityName: String {
        guard engine == .wan else { return qualityTitle }
        let w = wanValues
        func same(_ p: WanSettings) -> Bool {
            w.steps == p.steps && w.split == p.split && w.cfgMotion == p.cfgMotion && w.cfgDetail == p.cfgDetail
                && w.shift == p.shift && w.lightningMotion == p.lightningMotion
        }
        if same(.fast) { return "Fast" }
        if same(WanSettings()) { return "Default" }
        if same(.high) { return "High" }
        return "Custom"
    }

    /// Sets the quality preset (Wan: its values; LTX: the megapixels).
    mutating func setQuality(_ name: String) {
        if engine == .wan {
            var w: WanSettings = name == "Fast" ? .fast : (name == "High" ? .high : WanSettings())
            w.negative = wanValues.negative
            wanValues = w
        } else {
            megapixels = RulesStore.shared.double(name == "Fast" ? "video.ltx.mp.fast" : (name == "High" ? "video.ltx.mp.high" : "video.ltx.mp.default"))
        }
    }

    /// The enabled LoRAs that belong to this video model.
    func loras(for engine: VideoEngine) -> [(name: String, strength: Double)] {
        loraList.filter { (l: (name: String, strength: Double)) -> Bool in
            let k = VideoLoRAKind.of(l.name)
            return k == (engine == .wan ? .wan : .ltx) || k == .other
        }
    }
}

/// Which video model a LoRA file is for (from its name).
enum VideoLoRAKind: Equatable {
    case wan, ltx, picture, lightning, other, hidden

    /// Folder "wan/" → Wan, "ltx/" → LTX; otherwise by name. A "Use for" choice (⋯ menu) wins.
    static func of(_ file: String) -> VideoLoRAKind {
        if let o = VideoLoRAUse.get(file) { return o }
        let full = file.lowercased().replacingOccurrences(of: "\\", with: "/")
        let n = (full as NSString).lastPathComponent
        if n.contains("lightx2v") || n.contains("lightning") { return .lightning }
        if full.hasPrefix("wan/") || full.contains("/wan/") { return .wan }
        if full.hasPrefix("ltx/") || full.contains("/ltx/") { return .ltx }
        if n.contains("ltx") { return .ltx }
        let wanWords: [String] = ["wan", "wan22", "wan2.2", "nsfw-22", "high_noise", "low_noise", "i2v_high", "i2v_low"]
        if wanWords.contains(where: { n.contains($0) }) { return .wan }
        if n.contains("sdxl") || n.contains("dmd2") || n.contains("hyper") { return .picture }
        return .other
    }

    /// High-noise branch ("-H-", "_H_", "high") or low ("-L-", "_L_", "low"); nil = no marker.
    static func branch(_ file: String) -> Bool? {
        let n = (file as NSString).lastPathComponent
        let l = n.lowercased()
        if n.contains("-H-") || n.contains("_H_") || n.contains("-H.") || n.contains("_H.") || l.contains("high") { return true }
        if n.contains("-L-") || n.contains("_L_") || n.contains("-L.") || n.contains("_L.") || l.contains("low") { return false }
        return nil
    }

    /// "NSFW-22-H-e8.safetensors" → "NSFW-22-e8" (the pair's shared name).
    static func pairKey(_ file: String) -> String {
        var n = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        for marker in ["-H-", "_H_", "-L-", "_L_"] { n = n.replacingOccurrences(of: marker, with: "-") }
        for marker in ["high_noise", "low_noise", "highnoise", "lownoise", "-high", "-low", "_high", "_low", "high", "low"] {
            n = n.replacingOccurrences(of: marker, with: "", options: .caseInsensitive)
        }
        if n.hasSuffix("-H") || n.hasSuffix("_H") || n.hasSuffix("-L") || n.hasSuffix("_L") { n = String(n.dropLast(2)) }
        return n.trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
    }
}

/// One Wan 2.2 run (5 s from a first frame).
struct WanJob {
    var imageName: String
    var width: Int
    var height: Int
    var prompt: String
    var settings: WanSettings
    var seed: UInt32
    /// The user's Wan LoRAs (each goes on the high and / or low branch).
    var loras: [(name: String, strength: Double)]
}

enum WanWorkflow {
    static var highUnet: String { RulesStore.shared.text("model.wan.highUnet") }
    static var lowUnet: String { RulesStore.shared.text("model.wan.lowUnet") }
    static var highLightning: String { RulesStore.shared.text("model.wan.highLightning") }
    static var lowLightning: String { RulesStore.shared.text("model.wan.lowLightning") }
    static var textEncoder: String { RulesStore.shared.text("model.wan.textEncoder") }
    static var vae: String { RulesStore.shared.text("model.wan.vae") }
    static let modelName = "Wan 2.2 i2v 14B (fp8)"
    static var fps: Int { RulesStore.shared.int("video.wan.fps") }
    static var frames: Int { RulesStore.shared.int("video.wan.frames") }

    static let nodes: [String] = ["UNETLoader", "LoraLoaderModelOnly", "ModelSamplingSD3", "CLIPLoader", "VAELoader",
                                  "LoadImage", "CLIPTextEncode", "WanImageToVideo", "KSamplerAdvanced", "VAEDecode",
                                  "CreateVideo", "SaveVideo"]
    static let files: [(String, String, String)] = [
        ("UNETLoader", "unet_name", highUnet), ("UNETLoader", "unet_name", lowUnet),
        ("LoraLoaderModelOnly", "lora_name", highLightning), ("LoraLoaderModelOnly", "lora_name", lowLightning),
        ("CLIPLoader", "clip_name", textEncoder), ("VAELoader", "vae_name", vae)]

    /// 480×832 portrait, 832×480 landscape, 640×640 square.
    static func size(width: Int, height: Int) -> (Int, Int) {
        let r = Double(max(1, width)) / Double(max(1, height))
        if r < 0.85 { return (480, 832) }
        if r > 1.18 { return (832, 480) }
        return (640, 640)
    }

    private static func l(_ id: String, _ i: Int) -> [Any] { [id, i] }

    static func graph(_ j: WanJob) -> [String: Any] {
        let s = j.settings
        var g: [String: Any] = [:]
        g["1"] = ["class_type": "UNETLoader", "inputs": ["unet_name": highUnet, "weight_dtype": "default"]]
        g["2"] = ["class_type": "UNETLoader", "inputs": ["unet_name": lowUnet, "weight_dtype": "default"]]
        g["3"] = ["class_type": "LoraLoaderModelOnly",
                  "inputs": ["lora_name": highLightning, "strength_model": s.lightningMotion, "model": l("1", 0)] as [String: Any]]
        g["4"] = ["class_type": "LoraLoaderModelOnly",
                  "inputs": ["lora_name": lowLightning, "strength_model": 1.0, "model": l("2", 0)] as [String: Any]]
        // The user's LoRAs: high-noise files after "3", low-noise (and unpaired) files after "4".
        var high: [Any] = l("3", 0)
        var low: [Any] = l("4", 0)
        for (i, lora) in j.loras.enumerated() {
            let id = "\(100 + i)"
            let onHigh: Bool = VideoLoRAKind.branch(lora.name) == true
            g[id] = ["class_type": "LoraLoaderModelOnly",
                     "inputs": ["lora_name": lora.name, "strength_model": lora.strength, "model": onHigh ? high : low] as [String: Any]]
            if onHigh { high = l(id, 0) } else { low = l(id, 0) }
        }
        g["7"] = ["class_type": "ModelSamplingSD3", "inputs": ["shift": s.shift, "model": high] as [String: Any]]
        g["8"] = ["class_type": "ModelSamplingSD3", "inputs": ["shift": s.shift, "model": low] as [String: Any]]
        g["9"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": textEncoder, "type": "wan", "device": "default"]]
        g["10"] = ["class_type": "VAELoader", "inputs": ["vae_name": vae]]
        g["11"] = ["class_type": "LoadImage", "inputs": ["image": j.imageName]]
        g["12"] = ["class_type": "CLIPTextEncode", "inputs": ["text": j.prompt, "clip": l("9", 0)] as [String: Any]]
        g["13"] = ["class_type": "CLIPTextEncode", "inputs": ["text": s.negative, "clip": l("9", 0)] as [String: Any]]
        g["14"] = ["class_type": "WanImageToVideo",
                   "inputs": ["width": j.width, "height": j.height, "length": frames, "batch_size": 1,
                              "positive": l("12", 0), "negative": l("13", 0), "vae": l("10", 0),
                              "start_image": l("11", 0)] as [String: Any]]
        g["15"] = ["class_type": "KSamplerAdvanced",
                   "inputs": ["add_noise": "enable", "noise_seed": Int(j.seed), "steps": s.steps, "cfg": s.cfgMotion,
                              "sampler_name": "euler", "scheduler": "simple", "start_at_step": 0, "end_at_step": s.split,
                              "return_with_leftover_noise": "enable", "model": l("7", 0), "positive": l("14", 0),
                              "negative": l("14", 1), "latent_image": l("14", 2)] as [String: Any]]
        g["16"] = ["class_type": "KSamplerAdvanced",
                   "inputs": ["add_noise": "disable", "noise_seed": 0, "steps": s.steps, "cfg": s.cfgDetail,
                              "sampler_name": "euler", "scheduler": "simple", "start_at_step": s.split, "end_at_step": 10000,
                              "return_with_leftover_noise": "disable", "model": l("8", 0), "positive": l("14", 0),
                              "negative": l("14", 1), "latent_image": l("15", 0)] as [String: Any]]
        g["17"] = ["class_type": "VAEDecode", "inputs": ["samples": l("16", 0), "vae": l("10", 0)] as [String: Any]]
        g["18"] = ["class_type": "CreateVideo", "inputs": ["fps": fps, "images": l("17", 0)] as [String: Any]]
        g["19"] = ["class_type": "SaveVideo",
                   "inputs": ["filename_prefix": "video/Wan22", "format": "auto", "codec": "auto", "video": l("18", 0)] as [String: Any]]
        return g
    }
}

extension LTXServerCheck {
    /// Wan 2.2: every node, model file and user LoRA must be on the server.
    func checkWan(_ client: ComfyClient, key: String, loras: [String]) async throws {
        let all = try await objectInfo(client, key: key)
        if let missing = WanWorkflow.nodes.first(where: { all[$0] == nil }) {
            forget(key)
            throw ComfyError(kind: .comfy, message: "The Cloud GPU's ComfyUI doesn't have the node \(missing). Update ComfyUI.")
        }
        for (node, input, file) in WanWorkflow.files {
            let list: [String] = ComfyClient.options(all, node: node, input: input)
            if !list.contains(where: { ($0 as NSString).lastPathComponent == file }) {
                forget(key)
                throw ComfyError(kind: .comfy, message: "The Cloud GPU is missing the Wan 2.2 file \(file) (\(node)).")
            }
        }
        let have: [String] = ComfyClient.options(all, node: "LoraLoaderModelOnly", input: "lora_name")
        if let missing = loras.first(where: { !have.contains($0) }) {
            forget(key)
            throw ComfyError(kind: .comfy, message: "The Cloud GPU is missing the LoRA \(missing) (models/loras).")
        }
    }
}

/// "Use for: Wan / LTX / Pictures / Hide" per LoRA file (fixes anything sorted wrong).
enum VideoLoRAUse {
    static func get(_ file: String) -> VideoLoRAKind? {
        switch UserDefaults.standard.string(forKey: "video.loraUse." + file) {
        case "wan"?: return .wan
        case "ltx"?: return .ltx
        case "pictures"?: return .picture
        case "hide"?: return .hidden
        default: return nil
        }
    }

    static func set(_ file: String, _ kind: VideoLoRAKind?) {
        let value: String?
        switch kind {
        case .wan?: value = "wan"
        case .ltx?: value = "ltx"
        case .picture?: value = "pictures"
        case .hidden?: value = "hide"
        default: value = nil
        }
        UserDefaults.standard.set(value, forKey: "video.loraUse." + file)
    }

    /// Video LoRAs never appear in the picture LoRA list.
    static func isVideoLoRA(_ file: String) -> Bool {
        let k = VideoLoRAKind.of(file)
        return k == .wan || k == .ltx || k == .lightning || k == .hidden
    }
}

/// The Cloud GPU's LoRA files for videos: /object_info/LoraLoaderModelOnly → lora_name
/// (with subfolders), read every time the Animate sheet or Video settings open.
@MainActor
final class VideoLoRAList: ObservableObject {
    static let shared = VideoLoRAList()
    @Published private(set) var files: [String] = []
    @Published private(set) var loading = false
    /// Changes when a "Use for" choice changes (the rows re-sort).
    @Published private(set) var version = 0

    private init() {}

    func refresh() {
        guard let s = PCLink.shared.activeServer ?? RemoteServers.shared.enabledServers.first,
              let c = ComfyClient(address: s.comfyAddress) else { return }
        if files.isEmpty { files = PCLink.shared.lists(for: s.id).loras }
        loading = true
        Task { @MainActor in
            if let any = try? await c.json("/object_info/LoraLoaderModelOnly", timeout: 10) {
                let list: [String] = ComfyClient.options(any, node: "LoraLoaderModelOnly", input: "lora_name")
                if !list.isEmpty { files = list }
            }
            loading = false
        }
    }

    func setUse(_ file: String, _ kind: VideoLoRAKind?) {
        VideoLoRAUse.set(file, kind)
        version += 1
    }
}

extension PCLink {
    /// The server's LoRAs for pictures only (video LoRAs never appear here).
    var pictureLoRAs: [String] { lists.loras.filter { !VideoLoRAUse.isVideoLoRA($0) } }
}
