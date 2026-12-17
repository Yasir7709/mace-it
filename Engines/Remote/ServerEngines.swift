import Foundation

/// The model family a server job loads. Switching between them makes ComfyUI reload
/// (~20 s on a 32 GB GPU next to the chat model).
enum ServerEngine: String {
    case sdxl, qwen, zImage, krea

    var title: String {
        switch self {
        case .sdxl: return "SDXL"
        case .qwen: return "Qwen Image 2.1"
        case .zImage: return "Z-Image Turbo"
        case .krea: return "Krea 2 Turbo"
        }
    }
}

/// Z-Image Turbo and Krea 2 Turbo: Cloud GPU text-to-image models (Imagine only, never in
/// chat). Shown in the model menu only when their files are on the server.
enum TurboModel: String, CaseIterable {
    case zImage = "zimage:turbo"
    case krea = "krea2:turbo"

    var title: String { self == .zImage ? "Z-Image Turbo" : "Krea 2 Turbo" }
    var engine: ServerEngine { self == .zImage ? .zImage : .krea }
    private var ruleKey: String { self == .zImage ? "model.zImage." : "model.krea." }
    var unetFile: String { RulesStore.shared.text(ruleKey + "unet") }
    var clipFile: String { RulesStore.shared.text(ruleKey + "clip") }
    var clipType: String { self == .zImage ? "lumina2" : "krea2" }
    var vaeFile: String { RulesStore.shared.text(ruleKey + "vae") }
    var steps: Int { max(1, RulesStore.shared.int(ruleKey + "steps")) }
    var sampler: String { RulesStore.shared.text(ruleKey + "sampler") }
    var scheduler: String { RulesStore.shared.text("model.turbo.scheduler") }
    var defaultSize: (Int, Int) { self == .zImage ? (1088, 1632) : (960, 1440) }

    /// The nodes the graph needs (checked against the cached /object_info before sending).
    var nodes: [String] {
        var n: [String] = ["UNETLoader", "CLIPLoader", "VAELoader", "EmptySD3LatentImage", "KSampler", "CLIPTextEncode", "VAEDecode"]
        if self == .zImage { n.append("ModelSamplingAuraFlow") }
        return n
    }

    /// "9 steps · CFG 1 · res_multistep · simple · 1024×1536"
    var recommended: String {
        "\(steps) steps · CFG 1 · \(sampler) · \(scheduler) · \(defaultSize.0)×\(defaultSize.1)"
    }

    /// The server's file with this name (any folder), or nil.
    private static func find(_ file: String, in list: [String]) -> String? {
        list.first { ($0 as NSString).lastPathComponent.lowercased() == file.lowercased() }
    }

    func unet(_ l: ComfyLists) -> String? { TurboModel.find(unetFile, in: l.unets ?? []) }
    func clip(_ l: ComfyLists) -> String? { TurboModel.find(clipFile, in: l.clips ?? []) }
    func vae(_ l: ComfyLists) -> String? { TurboModel.find(vaeFile, in: l.vaes) }

    /// All three files are on the server (from the saved model lists).
    func installed(_ l: ComfyLists) -> Bool { unet(l) != nil && clip(l) != nil && vae(l) != nil }

    /// "This server's ComfyUI doesn't have …; update ComfyUI" (nil = everything is there).
    func missingMessage(_ l: ComfyLists) -> String? {
        if let have = l.nodes {
            if let missing = nodes.first(where: { !have.contains($0) }) {
                return "This server's ComfyUI doesn't have \(missing); update ComfyUI"
            }
        }
        if let types = l.clipTypes, !types.isEmpty, !types.contains(clipType) {
            return "This server's ComfyUI doesn't have CLIPLoader type \"\(clipType)\"; update ComfyUI"
        }
        return nil
    }

    /// The size for Imagine's shape at this model's default area (multiples of 16).
    func size(width: Int, height: Int) -> (Int, Int) {
        let area = Double(defaultSize.0 * defaultSize.1)
        let ratio = Double(max(1, width)) / Double(max(1, height))
        let w = Int((area * ratio).squareRoot()) / 16 * 16
        let h = Int((area / ratio).squareRoot()) / 16 * 16
        return (max(256, w), max(256, h))
    }

    /// UNETLoader → (ModelSamplingAuraFlow) → KSampler with EmptySD3LatentImage; empty negative.
    func graph(lists l: ComfyLists, prompt: String, width: Int, height: Int, batch: Int, seed: UInt32) -> [String: Any]? {
        guard let u = unet(l), let c = clip(l), let v = vae(l) else { return nil }
        var g: [String: Any] = [:]
        g["1"] = ["class_type": "UNETLoader", "inputs": ["unet_name": u, "weight_dtype": "default"]]
        g["2"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": c, "type": clipType]]
        g["3"] = ["class_type": "VAELoader", "inputs": ["vae_name": v]]
        var model: [Any] = ["1", 0]
        if self == .zImage {
            g["4"] = ["class_type": "ModelSamplingAuraFlow", "inputs": ["shift": 3, "model": ["1", 0] as [Any]] as [String: Any]]
            model = ["4", 0]
        }
        g["5"] = ["class_type": "CLIPTextEncode", "inputs": ["text": prompt, "clip": ["2", 0] as [Any]] as [String: Any]]
        g["6"] = ["class_type": "CLIPTextEncode", "inputs": ["text": "", "clip": ["2", 0] as [Any]] as [String: Any]]
        g["7"] = ["class_type": "EmptySD3LatentImage", "inputs": ["width": width, "height": height,
                                                                 "batch_size": max(1, batch)] as [String: Any]]
        g["8"] = ["class_type": "KSampler",
                  "inputs": ["seed": Int(seed), "steps": steps, "cfg": 1, "sampler_name": sampler, "scheduler": scheduler,
                             "denoise": 1, "model": model, "positive": ["5", 0] as [Any], "negative": ["6", 0] as [Any],
                             "latent_image": ["7", 0] as [Any]] as [String: Any]]
        g["9"] = ["class_type": "VAEDecode", "inputs": ["samples": ["8", 0] as [Any], "vae": ["3", 0] as [Any]] as [String: Any]]
        g["10"] = ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI", "images": ["9", 0] as [Any]] as [String: Any]]
        return g
    }
}

/// Warm-up jobs on the active server (prompt id → engine): taken out of the queue (or
/// stopped) before a real picture.
@MainActor
final class WarmUps {
    static let shared = WarmUps()
    var jobs: [String: ServerEngine] = [:]
    private init() {}
}

extension PCLink {
    /// Z-Image / Krea picked in the model menu (and installed on the active server).
    var turboModel: TurboModel? {
        guard let m = model, let t = TurboModel(rawValue: m), t.installed(lists) else { return nil }
        return t
    }

    /// Qwen, Z-Image or Krea is the Imagine model (no SDXL settings apply).
    var usesNonSDXLModel: Bool { usesQwenModel || turboModel != nil }

    /// Chat pictures: always the same SDXL checkpoint — Imagine's server model when it is
    /// one, else the last SDXL picked on this server, else the first.
    var chatSDXLModel: String? {
        let list: [String] = lists.checkpoints
        if let m = model, list.contains(m) { return m }
        if let last = UserDefaults.standard.string(forKey: "pc.lastSDXL." + activeKey), list.isEmpty || list.contains(last) {
            return last
        }
        return list.first
    }

    /// Remembers the SDXL checkpoint picked on this server (for chat pictures).
    func rememberSDXL(_ name: String?) {
        guard let n = name, n != PCLink.qwenModelID, TurboModel(rawValue: n) == nil else { return }
        UserDefaults.standard.set(n, forKey: "pc.lastSDXL." + activeKey)
    }

    /// The engine the Imagine model uses (nil for Z-Image / Krea: never warmed up).
    var imagineEngine: ServerEngine? {
        if usesQwenModel { return .qwen }
        return turboModel == nil ? .sdxl : nil
    }

    /// Test connection: a fresh session, so every engine may warm up again.
    func resetWarm(_ key: String) {
        warmed = warmed.filter { !$0.hasPrefix(key + "|") }
    }

    /// Test connection / Imagine: warm up the engine the Imagine model uses.
    func warmUp() {
        warmUp(engines: imagineEngine.map { [$0] } ?? [])
    }

    /// Chat: only the engines this chat's "Pictures in chat" setting uses (SDXL only → no
    /// Qwen warm-up). Qwen first, so SDXL (the first and most pictures) stays loaded.
    func warmUpForChat(_ engine: ChatPictureEngine) {
        warmUp(engines: engine == .sdxlQwen && lists.qwenReady ? [.qwen, .sdxl] : [.sdxl])
    }

    /// A tiny job per engine (1 step, 256×256, thrown away), queued at once so they can be
    /// taken out again when a real picture comes. Once per engine per server session.
    func warmUp(engines: [ServerEngine]) {
        let key = activeKey
        let todo: [ServerEngine] = engines.filter { !warmed.contains(key + "|" + $0.rawValue) }
        // No warm-up while a video is queued or running (it needs the whole GPU).
        guard isActive, !todo.isEmpty, !VideoController.shared.isBusy || BigGPUMode.active, let c = client else { return }
        for e in todo { warmed.insert(key + "|" + e.rawValue) }
        let l = lists
        let checkpoint: String? = chatSDXLModel
        let cloud = isCloud
        warming = true
        Task { [weak self] in
            var ids: [String] = []
            for e in todo {
                guard let g = PCLink.warmGraph(e, lists: l, checkpoint: checkpoint) else { continue }
                if let id = try? await c.queue(g, clientID: "maceit-warmup-" + UUID().uuidString) {
                    ids.append(id)
                    WarmUps.shared.jobs[id] = e
                }
            }
            // The server answered: "Warming up…" clears now (the jobs finish in the background).
            self?.warming = false
            let started = Date()
            while !ids.isEmpty && Date().timeIntervalSince(started) < 240 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                var still: [String] = []
                for id in ids where WarmUps.shared.jobs[id] != nil {
                    if await c.isInHistory(id) {
                        WarmUps.shared.jobs[id] = nil
                        if cloud { await c.deleteHistory(id) }
                    } else {
                        still.append(id)
                    }
                }
                ids = still
            }
            for id in ids { WarmUps.shared.jobs[id] = nil }
            self?.warming = false
        }
    }

    static func warmGraph(_ e: ServerEngine, lists l: ComfyLists, checkpoint: String?) -> [String: Any]? {
        switch e {
        case .sdxl:
            guard let ckpt = checkpoint else { return nil }
            let spec = ComfyJobSpec(model: ckpt, loras: [], positive: "warm up", negative: "", width: 256, height: 256,
                                    steps: 1, cfg: 1, sampler: "euler", scheduler: "normal", seed: 1, clipSkip: 1)
            return ComfyWorkflow.toTemp(ComfyWorkflow.txt2img(spec))
        case .qwen:
            return ComfyWorkflow.qwenGenerate(lists: l, prompt: "warm up", width: 256, height: 256, batch: 1, seed: 1,
                                              sigmas: "1.0, 0")
        case .zImage, .krea:
            return nil
        }
    }

    /// Before a real picture: waiting warm-ups leave the queue (POST /queue delete); a
    /// running warm-up for another engine is stopped (POST /interrupt). Returns how many
    /// jobs are ahead (GET /queue) and lines for Info.
    func clearWarmUps(for engine: ServerEngine, client c: ComfyClient) async -> (ahead: Int?, lines: [String]) {
        guard let q = await c.queueState() else { return (nil, []) }
        var lines: [String] = []
        let pendingWarm: [String] = q.pending.filter { WarmUps.shared.jobs[$0] != nil }
        if !pendingWarm.isEmpty {
            await c.deleteFromQueue(ids: pendingWarm)
            for id in pendingWarm { WarmUps.shared.jobs[id] = nil }
            lines.append("Removed \(pendingWarm.count) waiting warm-up\(pendingWarm.count == 1 ? "" : "s") from the queue")
        }
        var running: Int = q.running.count
        if let r = q.running.first, let e = WarmUps.shared.jobs[r], e != engine {
            await c.interrupt()
            WarmUps.shared.jobs[r] = nil
            running = max(0, running - 1)
            lines.append("Stopped a running \(e.title) warm-up (this picture uses \(engine.title))")
        }
        return (running + q.pending.count - pendingWarm.count, lines)
    }
}

extension ComfyClient {
    /// GET /queue: prompt ids running and waiting.
    func queueState() async -> (running: [String], pending: [String])? {
        guard let any = try? await json("/queue", timeout: 5), let obj = any as? [String: Any] else { return nil }
        func ids(_ k: String) -> [String] {
            ((obj[k] as? [Any]) ?? []).compactMap { (item: Any) -> String? in
                guard let a = item as? [Any], a.count > 1 else { return nil }
                return a[1] as? String
            }
        }
        return (ids("queue_running"), ids("queue_pending"))
    }

    /// POST /queue {"delete": [ids]}.
    func deleteFromQueue(ids: [String]) async {
        guard !ids.isEmpty else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["delete": ids])
        _ = try? await data("/queue", method: "POST", body: body, contentType: "application/json", timeout: 5)
    }

    /// The job is finished (it's in /history).
    func isInHistory(_ id: String) async -> Bool {
        guard let (d, status) = try? await data("/history/\(id)", timeout: 8), status == 200,
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        return obj[id] != nil
    }
}

extension PCLink {
    /// "Upscale + refine" on the server (default off).
    static var upscaleRefine: Bool {
        get { UserDefaults.standard.bool(forKey: "pc.upscaleRefine") }
        set { UserDefaults.standard.set(newValue, forKey: "pc.upscaleRefine") }
    }

    /// The server makes the pictures and has upscale models.
    var canUpscale: Bool { isActive && effectiveUpscaler != nil }
}

// MARK: One engine at a time

extension PCLink {
    /// A server model was picked: that server is the engine now (the phone model unchecks).
    func selectServerModel(key: String, name: String) {
        if key == "mypc" {
            activeCloudID = nil
            if mode == .phone { mode = .pc }
        } else {
            activeCloudID = key
        }
        model = name
        if listsByKeyIsEmpty(key) == false { objectWillChange.send() }
    }

    /// A phone model was picked: the phone is the engine (no server checkmark).
    func usePhone() {
        activeCloudID = nil
        mode = .phone
    }

    private func listsByKeyIsEmpty(_ key: String) -> Bool { lists(for: key).checkpoints.isEmpty }
}
