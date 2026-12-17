import Foundation

/// How an Imagine Edit / Extend / img2img job is built on the server: by the selected
/// model's family, with the same loaders as that family's text-to-image job.
enum PCEditRoute: Equatable {
    /// SDXL checkpoint (CheckpointLoaderSimple), `model` = the checkpoint file.
    case checkpoint
    /// Qwen Image 2.1 edit (UNETLoader / CLIPLoader / VAELoader).
    case qwenEdit
    /// Z-Image Turbo / Krea 2 Turbo img2img (their own UNET / CLIP / VAE loaders).
    case turbo
}

/// The route for one edit, the model it loads and a note when it fell back.
struct PCEditChoice {
    var route: PCEditRoute
    var model: String
    var note: String?
}

enum PCEditRouter {
    /// Works out the edit job for the selected server model. nil message = fine;
    /// a returned `failure` means nothing can edit pictures on this server.
    @MainActor
    static func choose(selected: String, hasMask: Bool, pc: PCLink) -> (choice: PCEditChoice?, failure: String?) {
        let l: ComfyLists = pc.lists
        // Qwen Image 2.1: edits without a painted area. A painted area / Extend needs a
        // mask, which the Qwen edit graph can't use → the last SDXL model.
        if selected == PCLink.qwenModelID {
            if l.qwenReady && !hasMask { return (PCEditChoice(route: .qwenEdit, model: selected, note: nil), nil) }
            return fallback(from: "Qwen Image 2.1", hasMask: hasMask, pc: pc, allowQwen: false)
        }
        if let t = TurboModel(rawValue: selected) {
            if t.installed(l) && t.editMissingMessage(l) == nil {
                return (PCEditChoice(route: .turbo, model: selected, note: nil), nil)
            }
            return fallback(from: t.title, hasMask: hasMask, pc: pc, allowQwen: true)
        }
        // An SDXL checkpoint: it must be on the server.
        if l.checkpoints.isEmpty || l.checkpoints.contains(selected) {
            return (PCEditChoice(route: .checkpoint, model: selected, note: nil), nil)
        }
        return (nil, missingModelMessage(selected, loader: "CheckpointLoaderSimple", server: pc.serverName))
    }

    /// "<model> can't edit pictures — using <fallback>": Qwen edit (no mask) or the last SDXL model.
    @MainActor
    private static func fallback(from title: String, hasMask: Bool, pc: PCLink, allowQwen: Bool)
        -> (choice: PCEditChoice?, failure: String?) {
        if allowQwen, !hasMask, pc.lists.qwenReady {
            let note = "\(title) can't edit pictures — using Qwen Image 2.1 edit"
            return (PCEditChoice(route: .qwenEdit, model: PCLink.qwenModelID, note: note), nil)
        }
        if let sdxl = lastSDXL(pc) {
            let note = "\(title) can't edit pictures" + (hasMask ? " with a painted area or Extend" : "")
                + " — using " + PCLink.displayName(sdxl)
            return (PCEditChoice(route: .checkpoint, model: sdxl, note: note), nil)
        }
        return (nil, "\(title) can't edit pictures, and \(pc.serverName) has no SDXL model to use instead. Add an SDXL checkpoint or pick another model.")
    }

    /// The last SDXL checkpoint picked on this server (it must still be there), else the first.
    @MainActor
    static func lastSDXL(_ pc: PCLink) -> String? {
        let list: [String] = pc.lists.checkpoints
        if let last = UserDefaults.standard.string(forKey: "pc.lastSDXL." + pc.activeKey), list.contains(last) { return last }
        return list.first
    }

    static func missingModelMessage(_ name: String, loader: String, server: String) -> String {
        "The model “\(ComfyModelCheck.shortName(name))” isn't on \(server) (\(loader) can't find it). Pick another model, or tap Test connection in Settings › Servers to read the server's models again."
    }
}

// MARK: Model names checked before sending

enum ComfyModelCheck {
    /// "SDXL/x.safetensors" → "x" (Z-Image / Krea / Qwen ids → their titles). Not main-actor bound.
    static func shortName(_ file: String) -> String {
        if file == "qwen21:generate" { return "Qwen Image 2.1 Turbo" }
        if let t = TurboModel(rawValue: file) { return t.title }
        return ((file as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The loader inputs whose values must be in the server's lists.
    private static func list(for node: String, input: String, lists l: ComfyLists) -> [String]? {
        switch (node, input) {
        case ("CheckpointLoaderSimple", "ckpt_name"): return l.checkpoints
        case ("LoraLoader", "lora_name"), ("LoraLoaderModelOnly", "lora_name"): return l.loras
        case ("VAELoader", "vae_name"): return l.vaes
        case ("UpscaleModelLoader", "model_name"): return l.upscalers
        case ("UNETLoader", "unet_name"): return l.unets
        case ("CLIPLoader", "clip_name"): return l.clips
        default: return nil
        }
    }

    /// The first model name in the graph that isn't in the server's list for its loader
    /// (lists not read yet are skipped): (name, loader).
    static func firstMissing(_ graph: [String: Any], lists l: ComfyLists) -> (name: String, loader: String)? {
        for key in graph.keys.sorted() {
            guard let node = graph[key] as? [String: Any], let cls = node["class_type"] as? String,
                  let inputs = node["inputs"] as? [String: Any] else { continue }
            for (input, value) in inputs {
                guard let name = value as? String, let known = list(for: cls, input: input, lists: l), !known.isEmpty else { continue }
                if !known.contains(name) { return (name, cls) }
            }
        }
        return nil
    }

    /// ComfyUI's "ckpt_name: 'x' not in ['a', 'b']" → a clear message with the model name.
    static func friendly(_ detail: String, node: String) -> String? {
        guard detail.contains(" not in ") else { return nil }
        let parts: [String] = detail.components(separatedBy: "'")
        guard parts.count >= 2 else { return nil }
        let name: String = parts[1]
        guard !name.isEmpty else { return nil }
        return "The model “\(ComfyModelCheck.shortName(name))” isn't on the server (\(node) can't find it). Pick another model, or tap Test connection to read the server's models again."
    }
}

// MARK: Sizes for uploaded pictures

enum PCEditSize {
    /// The picture's own size rounded to steps of 64 (at least 256, at most 2048 per side).
    static func rounded64(width: Int, height: Int) -> (Int, Int) {
        func r(_ v: Int) -> Int {
            let n: Int = Int((Double(max(1, v)) / 64.0).rounded()) * 64
            return min(2048, max(256, n))
        }
        return (r(width), r(height))
    }
}
