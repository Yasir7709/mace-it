import Foundation

/// Looks a link up BEFORE anything is downloaded: the file list (Hugging Face API / Civitai
/// API), config.json / model_index.json, and the first bytes (header) of .safetensors files
/// to see what they really are. Returns a plan for the confirm card.
enum LinkInspector {
    struct Problem: Error {
        let title: String
        let message: String
    }

    typealias Step = @Sendable (String) -> Void

    static func inspect(_ source: LinkSource, step: Step) async throws -> LinkPlan {
        switch source {
        case .hfRepo(let repo, let folder):
            return try await inspectHF(repo: repo, folder: folder, only: nil, source: source, step: step)
        case .hfFile(let repo, let path):
            return try await inspectHF(repo: repo, folder: nil, only: path, source: source, step: step)
        case .civitai(let model, let version):
            return try await inspectCivitai(model: model, version: version, source: source, step: step)
        }
    }

    // MARK: Network helpers

    static func getJSON(_ url: URL, auth: String?) async throws -> (json: Any?, status: Int) {
        let request = LinkAuth.request(url, auth: auth, timeout: 25)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (try? JSONSerialization.jsonObject(with: data), status)
        } catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .timedOut:
                throw Problem(title: "You're offline", message: "Connect to the internet to add a model from a link.")
            default:
                throw Problem(title: "Couldn't reach the site", message: e.localizedDescription)
            }
        }
    }

    /// Reads only the .safetensors header (8-byte length + JSON) from the start of the
    /// download, then stops. nil when it can't be read.
    static func remoteHeader(_ url: URL, auth: String?) async -> [String: Any]? {
        let request = LinkAuth.request(url, auth: auth, timeout: 25)
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request) else { return nil }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        var lengthBytes: [UInt8] = []
        var length = 0
        var header = Data()
        do {
            for try await b in bytes {
                if lengthBytes.count < 8 {
                    lengthBytes.append(b)
                    if lengthBytes.count == 8 {
                        var n: UInt64 = 0
                        for (i, x) in lengthBytes.enumerated() { n |= UInt64(x) << (8 * UInt64(i)) }
                        guard n > 1, n < 60_000_000 else { return nil }
                        length = Int(n)
                        header.reserveCapacity(length)
                    }
                    continue
                }
                header.append(b)
                if header.count >= length { break }
            }
        } catch {
            return nil
        }
        guard length > 0, header.count == length else { return nil }
        return (try? JSONSerialization.jsonObject(with: header)) as? [String: Any]
    }

    struct HeaderKind {
        var kind: LinkKind
        var vPred: Bool
        var note: String
    }

    /// What a .safetensors file is, from its header alone.
    static func classify(header: [String: Any]) -> HeaderKind {
        var shapes: [String: [Int]] = [:]
        var dtype: String? = nil
        for (key, value) in header where key != "__metadata__" {
            guard let entry = value as? [String: Any] else { continue }
            shapes[key] = ((entry["shape"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }
            if dtype == nil, let d = entry["dtype"] as? String, key.contains("weight") { dtype = d }
        }
        let meta: [String: String] = (header["__metadata__"] as? [String: String]) ?? [:]
        let metaText = meta.map { "\($0.key)=\($0.value)" }.joined(separator: " ").lowercased()
        let vPred: Bool = shapes.keys.contains("v_pred") || metaText.contains("v_prediction") || metaText.contains("v-prediction")
            || meta["ss_v_parameterization"]?.lowercased() == "true"
        var note: String
        switch dtype ?? "" {
        case "F16": note = "fp16"
        case "BF16": note = "bf16"
        case "F32": note = "fp32"
        default: note = dtype ?? ""
        }
        if let d = dtype, d.hasPrefix("F8") {
            return HeaderKind(kind: .unsupported("This file uses fp8 weights, which this app can't read. Pick the fp16 version."),
                              vPred: vPred, note: "fp8")
        }
        switch UpscalerDetect.detect(shapes: shapes) {
        case .upscaler:
            return HeaderKind(kind: .upscaler, vPred: false, note: note)
        case .unsupportedUpscaler(let reason):
            return HeaderKind(kind: .unsupported(reason), vPred: false, note: note)
        case .notUpscaler:
            break
        }
        let kind: LinkKind
        switch SafetensorsInspector.classify(shapes: shapes) {
        case .sd15Checkpoint: kind = .sd15
        case .sdxlCheckpoint: kind = .sdxl
        case .sd15LoRA: kind = .lora(.sd15)
        case .sdxlLoRA: kind = .lora(.sdxl)
        case .rejected(let reason): kind = .unsupported(reason)
        }
        return HeaderKind(kind: kind, vPred: vPred, note: note)
    }

    static func nameLooksVPred(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("v-pred") || t.contains("vpred") || t.contains("v_pred") || t.contains("v-prediction")
    }

    // MARK: Hugging Face

    private static let componentFolders: Set<String> = ["unet", "vae", "text_encoder", "text_encoder_2", "tokenizer", "tokenizer_2",
                                                         "scheduler", "transformer", "image_encoder", "feature_extractor",
                                                         "safety_checker", "vae_decoder", "vae_encoder"]

    private static func resolveURL(_ repo: String, _ path: String) -> URL? {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encoded)")
    }

    private static func unsupportedPlan(_ title: String, source: LinkSource, reason: String) -> LinkPlan {
        LinkPlan(title: title, source: source, kind: .unsupported(reason), files: [])
    }

    static func inspectHF(repo: String, folder: String?, only: String?, source: LinkSource, step: Step) async throws -> LinkPlan {
        let auth: String? = LinkAuth.hfToken != nil ? LinkAuth.hf : nil
        step("Reading the file list…")
        guard let api = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true"),
              let infoURL = URL(string: "https://huggingface.co/api/models/\(repo)") else {
            throw Problem(title: "That link isn't supported", message: "Check the Hugging Face name (owner/repo).")
        }
        let (listAny, status) = try await getJSON(api, auth: auth)
        if status == 401 || status == 403 {
            throw Problem(title: "Login needed", message: LinkAuth.deniedMessage(host: "huggingface.co"))
        }
        if status == 404 {
            throw Problem(title: "Model not found", message: "“\(repo)” wasn't found on Hugging Face. Check the name. Private models need your token in Settings › Models.")
        }
        guard status == 200, let list = listAny as? [[String: Any]] else {
            throw Problem(title: "Couldn't read the model", message: "Hugging Face answered with error \(status). Try again later.")
        }
        var all: [(path: String, size: Int64)] = []
        for entry in list {
            guard (entry["type"] as? String) == "file", let path = entry["path"] as? String, !path.hasPrefix(".") else { continue }
            let lfs = entry["lfs"] as? [String: Any]
            let size = (lfs?["size"] as? NSNumber)?.int64Value ?? (entry["size"] as? NSNumber)?.int64Value ?? 0
            all.append((path, size))
        }
        let names: Set<String> = Set(all.map { $0.path })
        let (infoAny, _) = try await getJSON(infoURL, auth: auth)
        let info: [String: Any] = (infoAny as? [String: Any]) ?? [:]
        let card: [String: Any] = (info["cardData"] as? [String: Any]) ?? [:]
        let baseTag: String = baseModelText(card["base_model"])
        let shortName: String = repo.split(separator: "/").last.map(String.init) ?? repo
        let fileAuth: String? = LinkAuth.hf     // the token is added whenever one is saved

        // 1) Editing add-on: Fooocus inpaint (Inpaint Pro).
        if names.contains(InpaintPro.patchFile) || repo.lowercased() == "lllyasviel/fooocus_inpaint" {
            let wanted: [String] = [InpaintPro.headFile, InpaintPro.patchFile]
            let files: [LinkFile] = all.filter { wanted.contains($0.path) }.compactMap { (f: (path: String, size: Int64)) -> LinkFile? in
                resolveURL(repo, f.path).map { LinkFile(path: f.path, url: $0, size: f.size, kind: .inpaintPro) }
            }
            guard files.count == 2 else {
                return unsupportedPlan(shortName, source: source, reason: "This repo doesn't have the Inpaint Pro files this app uses (\(wanted.joined(separator: ", "))).")
            }
            return LinkPlan(title: EditingModels.title, source: source, kind: .inpaintPro, baseModel: "SDXL", files: files,
                            multiFile: true, auth: fileAuth, repo: repo)
        }

        // The files in scope.
        var scoped: [(path: String, size: Int64)] = all
        if let o = only {
            scoped = all.filter { $0.path == o }
            if scoped.isEmpty {
                throw Problem(title: "File not found", message: "“\(o)” isn't in \(repo) (on the main branch).")
            }
        } else if let f = folder, !f.isEmpty {
            scoped = all.filter { $0.path.hasPrefix(f + "/") }
        }

        // 2) Diffusers pipelines: the class says what family it is.
        var pipelineNote: String? = nil
        if only == nil, names.contains("model_index.json"), let url = resolveURL(repo, "model_index.json") {
            step("Reading model_index.json…")
            let (idx, _) = try await getJSON(url, auth: auth)
            let cls: String = ((idx as? [String: Any])?["_class_name"] as? String) ?? ""
            if let why = unsupportedPipeline(cls) {
                return unsupportedPlan(shortName, source: source, reason: why)
            }
            pipelineNote = "This repo only has the diffusers folder format. This app needs a single-file .safetensors checkpoint: look for a version of this model with one file (often on Civitai)."
        }

        // 3) Chat model: config.json with a model_type + tokenizer + .safetensors.
        let hasTokenizer: Bool = names.contains("tokenizer.json") || names.contains("tokenizer.model")
        let rootWeights: Bool = names.contains { !$0.contains("/") && $0.hasSuffix(".safetensors") }
        if only == nil, folder == nil, !names.contains("model_index.json"), names.contains("config.json"), hasTokenizer, rootWeights,
           let url = resolveURL(repo, "config.json") {
            step("Reading config.json…")
            let (cfgAny, _) = try await getJSON(url, auth: auth)
            if let cfg = cfgAny as? [String: Any], let type = cfg["model_type"] as? String {
                let vision: Bool = cfg["vision_config"] != nil
                let files: [LinkFile] = chatFiles(all, repo: repo)
                return LinkPlan(title: shortName, source: source, kind: .chat(vision: vision), baseModel: type, files: files,
                                multiFile: true, auth: fileAuth, repo: repo)
            }
        }
        if names.contains(where: { $0.hasSuffix(".gguf") }) && !names.contains(where: { $0.hasSuffix(".safetensors") }) {
            return unsupportedPlan(shortName, source: source, reason: "This repo only has GGUF files. GGUF is a llama.cpp format (used for chat models, Flux and video models); this app can't run it. MLX chat models (e.g. from mlx-community) and SD 1.5 / SDXL .safetensors work.")
        }

        // 4) Single-file models: checkpoints, LoRAs, upscalers, Core ML zips.
        let wantedExt: Set<String> = ["safetensors", "pth", "pt", "zip", "gguf", "ckpt", "bin"]
        let candidates: [(path: String, size: Int64)] = scoped.filter { (f: (path: String, size: Int64)) -> Bool in
            let ext = (f.path as NSString).pathExtension.lowercased()
            guard wantedExt.contains(ext) else { return false }
            if only != nil || folder != nil { return true }
            // Diffusers component folders (unet/, vae/…) aren't single-file models.
            if let first = f.path.split(separator: "/").first, f.path.contains("/"), componentFolders.contains(String(first)) { return false }
            return true
        }
        var files: [LinkFile] = []
        var checked = 0
        for c in candidates.sorted(by: { preference($0.path, $0.size) < preference($1.path, $1.size) }) {
            guard let url = resolveURL(repo, c.path) else { continue }
            let ext = (c.path as NSString).pathExtension.lowercased()
            var file = LinkFile(path: c.path, url: url, size: c.size, kind: nil)
            switch ext {
            case "safetensors":
                if checked < 12 {
                    checked += 1
                    step("Checking \(file.name)…")
                    if let header = await remoteHeader(url, auth: auth) {
                        let k = classify(header: header)
                        file.kind = k.kind
                        file.vPred = k.vPred || nameLooksVPred(c.path)
                        file.note = k.note
                    }
                }
            case "pth", "pt":
                file.kind = looksLikeUpscaler(c.path) ? .upscaler
                    : .unsupported("Old .\(ext) files can contain unsafe code; only ESRGAN / Real-ESRGAN upscalers are read from them.")
            case "zip":
                let n = c.path.lowercased()
                file.kind = (n.contains("compiled") || n.contains("coreml") || n.contains("split_einsum") || n.contains("original"))
                    ? .coreML : .unsupported("This zip doesn't look like a compiled Core ML model.")
            case "gguf":
                file.kind = .unsupported("GGUF files can't run in this app (llama.cpp / Flux format).")
            default:
                file.kind = .unsupported("Old .\(ext) files can contain unsafe code and aren't supported. Use the .safetensors version.")
            }
            if file.kind == nil && file.vPred == false { file.vPred = nameLooksVPred(c.path) }
            files.append(file)
        }
        let usable: [LinkFile] = files.filter { $0.kind?.isUsable == true }
        guard let main = usable.min(by: { ($0.kind?.rank ?? 9) < ($1.kind?.rank ?? 9) })?.kind else {
            let firstReason: String? = files.compactMap { (f: LinkFile) -> String? in
                if case .unsupported(let r)? = f.kind { return r }
                return nil
            }.first
            return unsupportedPlan(shortName, source: source,
                                   reason: pipelineNote ?? firstReason ?? "No model file this app can use was found in this repo.")
        }
        let choices: [LinkFile] = usable.sorted { (a: LinkFile, b: LinkFile) -> Bool in
            let ra = a.kind == main ? 0 : 1, rb = b.kind == main ? 0 : 1
            if ra != rb { return ra < rb }
            return preference(a.path, a.size) < preference(b.path, b.size)
        }
        let pick = best(choices, kind: main)
        var plan = LinkPlan(title: shortName, source: source, kind: main, files: choices, selected: pick?.path,
                            auth: fileAuth, repo: repo)
        plan.baseModel = baseModelLabel(main, text: repo + " " + baseTag + " " + (pick?.path ?? ""))
        plan.vPred = nameLooksVPred(repo + " " + baseTag)
        return plan
    }

    /// Lower is better: fp16 / pruned / safetensors at the root first, then smaller.
    static func preference(_ path: String, _ size: Int64) -> Int64 {
        let n = path.lowercased()
        var score: Int64 = size > 0 ? size / 1_000_000 : 50_000
        if n.contains("fp16") || n.contains("pruned") { score -= 20_000 }
        if n.contains("fp32") || n.contains("full") || n.contains("ema") { score += 20_000 }
        if path.contains("/") { score += 5_000 }
        return score
    }

    static func looksLikeUpscaler(_ path: String) -> Bool {
        let n = path.lowercased()
        return ["esrgan", "x4", "x2", "4x", "2x", "upscal", "rrdb"].contains { n.contains($0) }
    }

    /// The best file of a kind for an iPhone.
    static func best(_ files: [LinkFile], kind: LinkKind) -> LinkFile? {
        let same: [LinkFile] = files.filter { $0.kind == kind }
        guard !same.isEmpty else { return files.first }
        switch kind {
        case .sdxl, .sd15:
            // The smallest full model (fp16 / pruned), never a tiny partial file.
            let big: [LinkFile] = same.filter { $0.size == 0 || $0.size > 1_000_000_000 }
            let pool: [LinkFile] = big.isEmpty ? same : big
            return pool.min { (a: LinkFile, b: LinkFile) -> Bool in
                (a.size == 0 ? Int64.max : a.size) < (b.size == 0 ? Int64.max : b.size)
            }
        case .coreML:
            return same.first { $0.path.lowercased().contains("split_einsum") } ?? same.first
        case .upscaler:
            return same.first { $0.path.lowercased().contains("x4plus") } ?? same.first
        default:
            return same.first
        }
    }

    static func baseModelLabel(_ kind: LinkKind, text: String) -> String {
        switch kind {
        case .sdxl, .lora(.sdxl):
            return SDXLStyle.guess(text).label ?? "SDXL"
        case .sd15, .lora(.sd15):
            return "SD 1.5"
        case .coreML:
            return text.lowercased().contains("xl") ? "SDXL" : "SD 1.5"
        default:
            return ""
        }
    }

    static func baseModelText(_ any: Any?) -> String {
        if let s = any as? String { return s }
        if let list = any as? [String] { return list.joined(separator: " ") }
        return ""
    }

    /// Diffusers pipeline classes this app can't run (nil = SD 1.5 / SDXL).
    static func unsupportedPipeline(_ cls: String) -> String? {
        let c = cls.lowercased()
        if c.isEmpty || c.contains("stablediffusionxl") || c == "stablediffusionpipeline" || c.contains("stablediffusioninpaint") { return nil }
        let names: [(String, String)] = [("flux", "Flux"), ("stablediffusion3", "SD3"), ("zimage", "Z-Image"), ("lumina", "Lumina / Z-Image"),
                                         ("wan", "Wan (video)"), ("hunyuan", "Hunyuan"), ("ltx", "LTX Video"), ("cogvideo", "CogVideoX"),
                                         ("video", "a video model"), ("kolors", "Kolors"), ("pixart", "PixArt"), ("sana", "Sana"),
                                         ("auraflow", "AuraFlow"), ("hidream", "HiDream"), ("qwenimage", "Qwen-Image"), ("chroma", "Chroma"),
                                         ("cascade", "Stable Cascade"), ("kandinsky", "Kandinsky")]
        let found: String = names.first { c.contains($0.0) }?.1 ?? cls
        return "This is a \(found) model. It isn't supported: only SD 1.5 and SDXL (including Pony, Illustrious and NoobAI) run in this app."
    }

    /// The files an MLX chat model needs (no images, no other formats).
    static func chatFiles(_ all: [(path: String, size: Int64)], repo: String) -> [LinkFile] {
        let wanted: Set<String> = ["json", "safetensors", "jinja", "txt", "model", "tiktoken"]
        var out: [LinkFile] = []
        for f in all where !f.path.contains("/") {
            let ext = (f.path as NSString).pathExtension.lowercased()
            guard wanted.contains(ext) else { continue }
            if ext == "txt" && !(f.path.hasSuffix("merges.txt") || f.path.hasSuffix("vocab.txt")) { continue }
            guard let url = resolveURL(repo, f.path) else { continue }
            out.append(LinkFile(path: f.path, url: url, size: f.size, kind: nil))
        }
        return out
    }
}

// MARK: Civitai

extension LinkInspector {
    static func inspectCivitai(model: Int?, version: Int?, source: LinkSource, step: Step) async throws -> LinkPlan {
        let auth: String? = LinkAuth.civitaiToken != nil ? LinkAuth.civitai : nil
        step("Reading the Civitai page…")
        var modelJSON: [String: Any] = [:]
        var versionJSON: [String: Any] = [:]
        if let m = model, let url = URL(string: "https://civitai.com/api/v1/models/\(m)") {
            let (any, status) = try await getJSON(url, auth: auth)
            try check(status)
            guard let dict = any as? [String: Any] else { throw Problem(title: "Couldn't read the model", message: "Civitai sent something unexpected.") }
            modelJSON = dict
            let versions: [[String: Any]] = (dict["modelVersions"] as? [[String: Any]]) ?? []
            if let v = version, let match = versions.first(where: { (($0["id"] as? NSNumber)?.intValue ?? -1) == v }) {
                versionJSON = match
            } else if let first = versions.first {
                versionJSON = first
            }
        } else if let v = version, let url = URL(string: "https://civitai.com/api/v1/model-versions/\(v)") {
            let (any, status) = try await getJSON(url, auth: auth)
            try check(status)
            versionJSON = (any as? [String: Any]) ?? [:]
            modelJSON = (versionJSON["model"] as? [String: Any]) ?? [:]
        }
        guard !versionJSON.isEmpty else { throw Problem(title: "Model not found", message: "This Civitai model has no downloadable version.") }
        let type: String = (modelJSON["type"] as? String) ?? ((versionJSON["model"] as? [String: Any])?["type"] as? String) ?? ""
        let modelName: String = (modelJSON["name"] as? String) ?? ((versionJSON["model"] as? [String: Any])?["name"] as? String) ?? "Civitai model"
        let versionName: String = (versionJSON["name"] as? String) ?? ""
        let base: String = (versionJSON["baseModel"] as? String) ?? ""
        let trained: [String] = ((versionJSON["trainedWords"] as? [String]) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let title: String = versionName.isEmpty ? modelName : modelName + " · " + versionName
        if let why = unsupportedCivitai(type: type, base: base) {
            return LinkPlan(title: title, source: source, kind: .unsupported(why), files: [])
        }
        let family: ModelFamily = civitaiFamily(base)
        let fileKind: LinkKind = civitaiKind(type: type, family: family)
        var files: [LinkFile] = []
        var reasons: [String] = []
        for f in (versionJSON["files"] as? [[String: Any]]) ?? [] {
            guard let name = f["name"] as? String, let link = f["downloadUrl"] as? String, let url = URL(string: link) else { continue }
            let meta: [String: Any] = (f["metadata"] as? [String: Any]) ?? [:]
            let format: String = ((meta["format"] as? String) ?? "").lowercased()
            let role: String = ((f["type"] as? String) ?? "").lowercased()
            if ["vae", "config", "training data", "archive"].contains(role) && fileKind != .coreML { continue }
            let size = Int64(((f["sizeKB"] as? NSNumber)?.doubleValue ?? 0) * 1024)
            let ext = (name as NSString).pathExtension.lowercased()
            var file = LinkFile(path: name, url: url, size: size, kind: fileKind)
            var notes: [String] = []
            if let fp = meta["fp"] as? String { notes.append(fp) }
            if let s = meta["size"] as? String { notes.append(s) }
            file.note = notes.joined(separator: " · ")
            if format == "gguf" || ext == "gguf" {
                file.kind = .unsupported("GGUF files can't run in this app.")
            } else if format == "diffusers" {
                file.kind = .unsupported("The diffusers format isn't supported; pick the .safetensors file.")
            } else if format == "pickletensor" || ["ckpt", "bin", "pt", "pth"].contains(ext) {
                if fileKind == .upscaler && (ext == "pth" || ext == "pt") {
                    file.kind = .upscaler
                } else {
                    file.kind = .unsupported("Old .ckpt / pickle files can contain unsafe code. Pick the SafeTensor file.")
                }
            } else if format == "core ml" || ext == "zip" {
                file.kind = fileKind == .sd15 || fileKind == .sdxl || fileKind == .coreML ? .coreML : .unsupported("This zip can't be used.")
            } else if ext != "safetensors" {
                file.kind = .unsupported("This file type (.\(ext)) can't be used.")
            }
            if (meta["fp"] as? String)?.lowercased().hasPrefix("fp8") == true {
                file.kind = .unsupported("fp8 files can't be read by this app. Pick the fp16 file.")
            }
            file.vPred = nameLooksVPred(name)
            if case .unsupported(let r)? = file.kind { reasons.append(r) }
            files.append(file)
        }
        var usable: [LinkFile] = files.filter { $0.kind?.isUsable == true }
        guard let main = usable.min(by: { ($0.kind?.rank ?? 9) < ($1.kind?.rank ?? 9) })?.kind else {
            return LinkPlan(title: title, source: source,
                            kind: .unsupported(reasons.first ?? "This Civitai version has no file this app can use."), files: [])
        }
        usable.sort { preference($0.path, $0.size) < preference($1.path, $1.size) }
        var pick: LinkFile? = best(usable, kind: main)
        // Confirm with the file's own header when the site lets us read it.
        if var p = pick, p.path.lowercased().hasSuffix(".safetensors") {
            step("Checking \(p.name)…")
            if let header = await remoteHeader(p.url, auth: LinkAuth.civitai) {
                let k = classify(header: header)
                p.kind = k.kind
                p.vPred = p.vPred || k.vPred
                if p.note.isEmpty { p.note = k.note }
                if let i = usable.firstIndex(where: { $0.path == p.path }) { usable[i] = p }
                pick = p
                if case .unsupported(let why) = k.kind {
                    return LinkPlan(title: title, source: source, kind: .unsupported(why), files: [])
                }
            }
        }
        let finalKind: LinkKind = pick?.kind ?? main
        var plan = LinkPlan(title: title, source: source, kind: finalKind, files: usable, selected: pick?.path,
                            triggerWords: Array(trained.prefix(12)), auth: LinkAuth.civitai)
        plan.baseModel = base.isEmpty ? baseModelLabel(finalKind, text: title) : base
        plan.vPred = nameLooksVPred(title + " " + base)
        return plan
    }

    private static func check(_ status: Int) throws {
        if status == 401 || status == 403 {
            throw Problem(title: "Login needed", message: LinkAuth.deniedMessage(host: "civitai.com"))
        }
        if status == 404 { throw Problem(title: "Model not found", message: "This Civitai model wasn't found. It may have been removed.") }
        guard status == 200 else { throw Problem(title: "Couldn't read the model", message: "Civitai answered with error \(status). Try again later.") }
    }

    static func civitaiFamily(_ base: String) -> ModelFamily {
        let b = base.lowercased()
        if b.contains("sd 1") || b.contains("sd1") { return .sd15 }
        if b.contains("sdxl") || b.contains("pony") || b.contains("illustrious") || b.contains("noob") { return .sdxl }
        return .unknown
    }

    static func civitaiKind(type: String, family: ModelFamily) -> LinkKind {
        switch type.lowercased() {
        case "checkpoint": return family == .sd15 ? .sd15 : .sdxl
        case "lora", "locon", "dora", "lycoris": return .lora(family == .sd15 ? .sd15 : .sdxl)
        case "upscaler": return .upscaler
        default: return .unsupported("“\(type)” models aren't supported.")
        }
    }

    /// Civitai types / base models this app can't run (nil = fine).
    static func unsupportedCivitai(type: String, base: String) -> String? {
        let t = type.lowercased()
        let b = base.lowercased()
        let supportedTypes: Set<String> = ["checkpoint", "lora", "locon", "dora", "lycoris", "upscaler"]
        if !supportedTypes.contains(t) {
            let label = type.isEmpty ? "This kind of" : "“\(type)”"
            return "\(label) files aren't supported here. This app can add checkpoints, LoRAs and upscalers (SD 1.5 and SDXL, including Pony, Illustrious and NoobAI)."
        }
        if t == "upscaler" { return nil }
        let blocked: [(String, String)] = [("flux", "Flux"), ("sd 3", "SD3"), ("sd3", "SD3"), ("hunyuan", "Hunyuan"), ("wan", "Wan (video)"),
                                           ("ltx", "LTX Video"), ("cogvideo", "CogVideoX"), ("mochi", "Mochi (video)"), ("svd", "Stable Video"),
                                           ("video", "a video model"), ("z-image", "Z-Image"), ("zimage", "Z-Image"), ("z image", "Z-Image"),
                                           ("anime z", "Z-Anime"), ("lumina", "Lumina"), ("hidream", "HiDream"), ("qwen", "Qwen-Image"),
                                           ("chroma", "Chroma"), ("aura", "AuraFlow"), ("pixart", "PixArt"), ("sana", "Sana"),
                                           ("kolors", "Kolors"), ("cascade", "Stable Cascade"), ("sd 2", "SD 2.x"), ("pony v7", "Pony V7"),
                                           ("anima", "Anima"), ("playground", "Playground v2.5"), ("hi-dream", "HiDream")]
        if let hit = blocked.first(where: { b.contains($0.0) }) {
            return "This is a \(hit.1) \(t == "checkpoint" ? "model" : "LoRA"). It isn't supported: only SD 1.5 and SDXL (including Pony, Illustrious and NoobAI) run in this app."
        }
        if civitaiFamily(base) == .unknown && !b.isEmpty && b != "other" {
            return "This is made for “\(base)”, which this app can't run. Only SD 1.5 and SDXL (including Pony, Illustrious and NoobAI) work."
        }
        return nil
    }
}
