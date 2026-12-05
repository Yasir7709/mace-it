import Foundation

/// A base model the user imported.
struct ImportedModel: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    /// Path inside the Models folder (a file or a folder).
    var relativePath: String
    var engine: EngineKind
    var sizeBytes: Int64
    var architecture: String
    var importedAt: Date
    // Core ML only (optional so older library files still load):
    /// The one image size this model was built for (e.g. 512×512).
    var nativeWidth: Int? = nil
    var nativeHeight: Int? = nil
    /// VAEEncoder.mlmodelc present → Edit Picture works.
    var supportsEdit: Bool? = nil
    /// Name chosen by the user in the Models screen (nil = automatic short name).
    var customName: String? = nil
    /// The model author's recommended settings (used by the quality levels).
    var recommended: RecommendedSettings? = nil
    /// Base family ("sd15", "sdxl", …) — used for LoRA compatibility.
    var family: String? = nil
    /// SHA-256 of the original file (for the optional Civitai lookup), computed once.
    var sha256: String? = nil
    /// SDXL (MLX): UNet quantization chosen at conversion (4 or 8 bit).
    var quantBits: Int? = nil
    /// SDXL fine-tune style ("pony", "illustrious", "noobai"), guessed from the name/metadata.
    var style: String? = nil

    var sdxlStyle: SDXLStyle { SDXLStyle(rawValue: style ?? "") ?? .standard }
    var isSDXL: Bool { familyValue == .sdxl }

    /// "SDXL", "SDXL · Pony", "SD 1.5"…
    var familyLabel: String {
        if isSDXL, let s = sdxlStyle.label { return "SDXL · " + s }
        return familyValue.displayName
    }

    /// "8-bit" / "4-bit" for converted SDXL models.
    var quantLabel: String? {
        guard engine == .mlx, isSDXL, let b = quantBits else { return nil }
        return b == 4 ? "Small · 4-bit" : "Balanced · 8-bit"
    }

    /// Anime-style models usually want CLIP skip 2 (used when nothing is saved).
    var looksAnime: Bool {
        let n = (name + " " + (customName ?? "")).lowercased()
        if sdxlStyle.wantsClipSkip2 { return true }
        return ["anime", "meina", "counterfeit", "anything", "mix", "pony", "illustrious", "noob"].contains { n.contains($0) }
    }

    var familyValue: ModelFamily { ModelFamily(rawValue: family ?? "") ?? .sd15 }

    /// Short name for chips, cards and image info, e.g. "SD 1.5 (Core ML)".
    var displayName: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return ImportedModel.autoName(fileName: name, engine: engine, architecture: architecture)
    }

    /// Builds a short readable name from a long file name.
    static func autoName(fileName: String, engine: EngineKind, architecture: String) -> String {
        if engine == .coreML {
            let lower = fileName.lowercased()
            let bits = lower.contains("palettized") ? " 6-bit" : ""
            return "\(architecture)\(bits) (Core ML)"
        }
        // MLX: tidy the file name ("dreamshaper_8_pruned-fp16" → "dreamshaper 8").
        var cleaned = fileName.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        for junk in [" pruned", " fp16", " fp32", " emaonly", " safetensors", " inpainting"] {
            cleaned = cleaned.replacingOccurrences(of: junk, with: "", options: .caseInsensitive)
        }
        cleaned = cleaned.split(separator: " ").joined(separator: " ")
        if cleaned.isEmpty { cleaned = architecture }
        if cleaned.count > 24 { cleaned = String(cleaned.prefix(23)) + "…" }
        return cleaned
    }

    var url: URL { AppPaths.modelsFolder.appendingPathComponent(relativePath) }

    /// Fixed size for Core ML models; nil = any size.
    var lockedSize: (width: Int, height: Int)? {
        guard engine == .coreML else { return nil }
        return (nativeWidth ?? 512, nativeHeight ?? 512)
    }

    /// MLX models are converted once at import into a folder of fp16 files. Models
    /// imported before Phase 3 are a plain .safetensors copy and need converting.
    var isConvertedMLX: Bool {
        return engine == .mlx && !relativePath.lowercased().hasSuffix(".safetensors")
    }

    var needsConversion: Bool {
        return engine == .mlx && !isConvertedMLX
    }

    /// Core ML models without VAEEncoder can't do Edit Picture.
    var canEditPictures: Bool {
        return engine != .coreML || (supportsEdit ?? false)
    }
}

/// A LoRA the user imported (MLX models only).
struct ImportedLoRA: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var relativePath: String
    var sizeBytes: Int64
    var enabled: Bool
    /// -1.0 ... 2.0, default 0.8
    var weight: Double
    var importedAt: Date
    /// Trigger words read from the file's metadata (tap to add to the prompt).
    var triggerWords: [String]? = nil
    /// Base family ("sd15", "sdxl", …) from the tensor shapes / metadata.
    var family: String? = nil
    /// Layers in the file, and how many apply to an SD 1.5 model (from the header).
    var layersTotal: Int? = nil
    var layersMatched: Int? = nil
    /// Name chosen by the user, or found in the file's metadata.
    var customName: String? = nil
    /// Turned off automatically because the selected model can't use it.
    var autoDisabled: Bool? = nil
    /// Metadata text used to recognise speed LoRAs ("" = checked, nothing found).
    var speedHint: String? = nil

    var familyValue: ModelFamily { ModelFamily(rawValue: family ?? "") ?? .sd15 }

    var displayName: String {
        if let c = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { return c }
        return name
    }

    var url: URL { AppPaths.lorasFolder.appendingPathComponent(relativePath) }
}

/// An ESRGAN / Real-ESRGAN (RRDBNet) upscaler the user imported.
struct ImportedUpscaler: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    /// The converted .safetensors inside the Upscalers folder.
    var relativePath: String
    var sizeBytes: Int64
    var importedAt: Date
    var info: UpscalerInfo
    var customName: String? = nil

    var displayName: String {
        if let c = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { return c }
        return name
    }

    var url: URL { AppPaths.upscalersFolder.appendingPathComponent(relativePath) }
}

/// What the library file stores.
struct LibraryFile: Codable {
    var models: [ImportedModel] = []
    var loras: [ImportedLoRA] = []
    var selectedModelID: UUID?
    /// Optional so library files from before upscalers still load.
    var upscalers: [ImportedUpscaler]? = nil
    var selectedUpscalerID: UUID? = nil
}

/// The list of models and LoRAs, saved as Application Support/library.json.
@MainActor
final class ModelStore: ObservableObject {
    @Published private(set) var models: [ImportedModel] = []
    @Published private(set) var loras: [ImportedLoRA] = []
    @Published private(set) var upscalers: [ImportedUpscaler] = []
    /// The upscaler used by "Upscale" (nil = the first one).
    @Published var selectedUpscalerID: UUID? {
        didSet { if oldValue != selectedUpscalerID { save() } }
    }
    @Published var selectedModelID: UUID? {
        didSet {
            if oldValue != selectedModelID {
                updateLoRAsForSelectedModel()
                save()
            }
        }
    }

    /// Short note after a model switch, e.g. "2 LoRAs turned off: not compatible…".
    @Published var loraNote: String?

    @Published private(set) var isImporting: Bool = false
    @Published private(set) var importStatus: String = ""
    /// 0…1 while an MLX conversion runs (nil = no progress bar).
    @Published private(set) var importProgress: Double?
    /// Friendly messages to show in an alert after an import.
    @Published var importMessages: [String] = []

    private let fileURL: URL

    init() {
        fileURL = AppPaths.applicationSupport.appendingPathComponent("library.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL),
           let file = try? decoder.decode(LibraryFile.self, from: data) {
            // Drop entries whose files were removed outside the app.
            models = file.models.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            loras = file.loras.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            upscalers = (file.upscalers ?? []).filter { FileManager.default.fileExists(atPath: $0.url.path) }
            selectedUpscalerID = file.selectedUpscalerID
            selectedModelID = file.selectedModelID
            if let sel = selectedModelID, !models.contains(where: { $0.id == sel }) {
                selectedModelID = models.first?.id
            }
        }
        refreshCoreMLInfo()
        refreshLoRAAnalysis()
    }

    /// Fills in size / Edit support for Core ML models imported before Phase 2.
    private func refreshCoreMLInfo() {
        var changed = false
        for index in models.indices where models[index].engine == .coreML && models[index].nativeWidth == nil {
            let folder = ModelImporter.findCoreMLFolder(in: models[index].url) ?? models[index].url
            if case .valid(let info) = CoreMLModelInspector.inspect(folder: folder) {
                models[index].nativeWidth = info.width
                models[index].nativeHeight = info.height
                models[index].supportsEdit = info.hasEncoder
                changed = true
            }
        }
        for index in loras.indices where loras[index].triggerWords == nil {
            loras[index].triggerWords = SafetensorsInspector.triggerWords(url: loras[index].url)
            changed = true
        }
        if changed { save() }
    }

    var selectedModel: ImportedModel? {
        guard let id = selectedModelID else { return nil }
        return models.first { $0.id == id }
    }

    /// Engine used for the current selection (Preview when nothing is imported).
    var activeEngine: EngineKind {
        return selectedModel?.engine ?? .preview
    }

    var activeModelName: String {
        return selectedModel?.displayName ?? "Preview"
    }

    /// The only size the selected model can make (Core ML), or nil for any size.
    var activeLockedSize: (width: Int, height: Int)? {
        return selectedModel?.lockedSize
    }

    /// False when the selected Core ML model has no VAEEncoder.
    var activeCanEdit: Bool {
        return selectedModel?.canEditPictures ?? true
    }

    /// LoRAs that are on AND work with the selected model (what generation uses).
    var enabledLoRAs: [ImportedLoRA] {
        return loras.filter { $0.enabled && compatibility($0).isUsable }
    }

    /// The enabled speed LoRA (Lightning, Hyper-SD, DMD2, LCM, Turbo) that works with the selected model.
    var activeSpeedLoRA: ImportedLoRA? {
        enabledLoRAs.first { $0.speed != nil }
    }

    /// Imported speed LoRAs that work with the selected model.
    var availableSpeedLoRAs: [ImportedLoRA] {
        loras.filter { $0.speed != nil && compatibility($0).isUsable }
    }

    /// LoRAs that are on but can't be used with the selected model.
    var enabledIncompatibleLoRAs: [ImportedLoRA] {
        return loras.filter { $0.enabled && !compatibility($0).isUsable }
    }

    func compatibility(_ lora: ImportedLoRA) -> LoRACompatibility {
        return LoRACompatibility.evaluate(lora: lora, model: selectedModel)
    }

    func compatibility(_ lora: ImportedLoRA, with model: ImportedModel?) -> LoRACompatibility {
        return LoRACompatibility.evaluate(lora: lora, model: model)
    }

    /// LoRAs sorted with compatible ones first.
    var sortedLoRAs: [ImportedLoRA] {
        func rank(_ c: LoRACompatibility) -> Int {
            switch c { case .works: return 0; case .partial: return 1; case .incompatible: return 2 }
        }
        return loras.sorted { a, b in
            let ra = rank(compatibility(a)), rb = rank(compatibility(b))
            if ra != rb { return ra < rb }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
    }

    /// "3 of 4 LoRAs work" for a model (nil when there are no LoRAs).
    func loraSummary(for model: ImportedModel?) -> String? {
        guard !loras.isEmpty else { return nil }
        let works = loras.filter { compatibility($0, with: model).isUsable }.count
        return "\(works) of \(loras.count) LoRAs work"
    }

    /// Turns off LoRAs the new model can't use (keeping their weight) and turns back on
    /// the ones that were switched off automatically and work again.
    private func updateLoRAsForSelectedModel() {
        var off = 0, on = 0
        for i in loras.indices {
            let usable = compatibility(loras[i]).isUsable
            if loras[i].enabled && !usable {
                loras[i].enabled = false
                loras[i].autoDisabled = true
                off += 1
            } else if loras[i].autoDisabled == true && usable {
                loras[i].enabled = true
                loras[i].autoDisabled = nil
                on += 1
            }
        }
        if off > 0 {
            loraNote = "\(off) LoRA\(off == 1 ? "" : "s") turned off: not compatible with this model."
        } else if on > 0 {
            loraNote = "\(on) LoRA\(on == 1 ? "" : "s") turned back on."
        }
    }

    func renameLoRA(_ id: UUID, to newName: String) {
        guard let index = loras.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        loras[index].customName = trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        save()
    }

    func setSHA256(_ id: UUID, _ hash: String) {
        guard let index = models.firstIndex(where: { $0.id == id }) else { return }
        models[index].sha256 = hash
        save()
    }

    func setStyle(_ id: UUID, _ style: SDXLStyle) {
        guard let index = models.firstIndex(where: { $0.id == id }) else { return }
        models[index].style = style == .standard ? nil : style.rawValue
        save()
    }

    func setRecommended(_ id: UUID, _ rec: RecommendedSettings?) {
        guard let index = models.firstIndex(where: { $0.id == id }) else { return }
        models[index].recommended = (rec?.isEmpty ?? true) ? nil : rec
        save()
    }

    /// Fills in family / layer counts / names for LoRAs imported before this version.
    func refreshLoRAAnalysis() {
        // Speed-LoRA hints from metadata for LoRAs imported before this version.
        let unhinted = loras.filter { $0.speedHint == nil }.map { ($0.id, $0.url) }
        if !unhinted.isEmpty {
            Task.detached(priority: .utility) {
                let hints = unhinted.map { ($0.0, SpeedLoRAInfo.metadataText(SafetensorsInspector.metadata(url: $0.1))) }
                await MainActor.run {
                    for (id, hint) in hints {
                        if let i = self.loras.firstIndex(where: { $0.id == id }) { self.loras[i].speedHint = hint }
                    }
                    self.save()
                }
            }
        }
        // Also SDXL LoRAs imported before SDXL support (they were counted as 0 matching).
        let pending = loras.filter { $0.layersTotal == nil || ($0.familyValue == .sdxl && ($0.layersMatched ?? 0) == 0) }
            .map { ($0.id, $0.url, $0.name) }
        guard !pending.isEmpty else { return }
        Task.detached(priority: .utility) {
            var results: [(UUID, Int, Int, String?)] = []
            for (id, url, name) in pending {
                let shapes = SafetensorsInspector.shapes(url: url)
                let a = SDXLLoRA.looksSDXL(shapes: shapes) ? SDXLLoRA.analyze(shapes: shapes) : SD15LoRA.analyze(shapes: shapes)
                results.append((id, a.total, a.matched, LoRANaming.betterName(fileName: name, url: url)))
            }
            let finalResults = results
            await MainActor.run {
                for (id, total, matched, betterName) in finalResults {
                    guard let i = self.loras.firstIndex(where: { $0.id == id }) else { continue }
                    self.loras[i].layersTotal = total
                    self.loras[i].layersMatched = matched
                    if self.loras[i].family == nil { self.loras[i].family = ModelFamily.sd15.rawValue }
                    if self.loras[i].customName == nil { self.loras[i].customName = betterName }
                }
                self.save()
            }
        }
    }

    func save() {
        let file = LibraryFile(models: models, loras: loras, selectedModelID: selectedModelID,
                               upscalers: upscalers, selectedUpscalerID: selectedUpscalerID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(file) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: Editing

    func select(_ model: ImportedModel) {
        selectedModelID = model.id
    }

    /// Renames a model (empty name = back to the automatic short name).
    func rename(_ id: UUID, to newName: String) {
        guard let index = models.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        models[index].customName = trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        save()
    }

    /// Use the built-in Preview engine (fake images, for testing).
    func selectPreview() {
        selectedModelID = nil
    }

    func deleteModel(_ model: ImportedModel) {
        try? FileManager.default.removeItem(at: model.url)
        InpaintProBuilder.deletePrepared(model.url)          // its Inpaint Pro copy goes too
        models.removeAll { $0.id == model.id }
        if selectedModelID == model.id {
            selectedModelID = models.first?.id
        }
        save()
    }

    func deleteLoRA(_ lora: ImportedLoRA) {
        try? FileManager.default.removeItem(at: lora.url)
        loras.removeAll { $0.id == lora.id }
        save()
    }

    // MARK: Upscalers

    /// The upscaler "Upscale" uses: the selected one, or the first imported.
    var activeUpscaler: ImportedUpscaler? {
        if let id = selectedUpscalerID, let u = upscalers.first(where: { $0.id == id }) { return u }
        return upscalers.first
    }

    /// Adds a downloaded built-in upscaler (replacing an older copy of the same file).
    func addUpscaler(_ upscaler: ImportedUpscaler) {
        for old in upscalers where old.name == upscaler.name && old.relativePath != upscaler.relativePath {
            try? FileManager.default.removeItem(at: old.url)
        }
        upscalers.removeAll { $0.name == upscaler.name }
        upscalers.append(upscaler)
        if activeUpscaler == nil || selectedUpscalerID == nil { selectedUpscalerID = upscaler.id }
        save()
    }

    /// True when this built-in upscaler is already in the app (downloaded or imported).
    func isInstalled(_ item: BuiltInUpscaler) -> Bool {
        upscalers.contains { $0.name.lowercased() == item.fileBase.lowercased() }
    }

    func selectUpscaler(_ upscaler: ImportedUpscaler) {
        selectedUpscalerID = upscaler.id
    }

    func deleteUpscaler(_ upscaler: ImportedUpscaler) {
        try? FileManager.default.removeItem(at: upscaler.url)
        upscalers.removeAll { $0.id == upscaler.id }
        if selectedUpscalerID == upscaler.id { selectedUpscalerID = upscalers.first?.id }
        save()
    }

    func renameUpscaler(_ id: UUID, to newName: String) {
        guard let index = upscalers.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        upscalers[index].customName = trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        save()
    }

    func setLoRAEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = loras.firstIndex(where: { $0.id == id }) else { return }
        loras[index].enabled = enabled
        loras[index].autoDisabled = nil
        save()
    }

    func setLoRAWeight(_ id: UUID, _ weight: Double) {
        guard let index = loras.firstIndex(where: { $0.id == id }) else { return }
        loras[index].weight = min(2.0, max(-1.0, weight))
        save()
    }

    // MARK: Importing

    /// Imports files picked in the document picker. Heavy work runs off the main thread.
    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImporting = true
        var messages: [String] = []
        for url in urls {
            importStatus = "Importing \(url.lastPathComponent)…"
            let accessed = url.startAccessingSecurityScopedResource()
            let fileName = url.lastPathComponent
            let outcomes = await Task.detached(priority: .userInitiated) { () -> [ModelImporter.Outcome] in
                return ModelImporter.importItem(at: url, progress: { fraction, message in
                    DispatchQueue.main.async {
                        self.importProgress = fraction
                        self.importStatus = "\(message)\n\(fileName)"
                    }
                })
            }.value
            importProgress = nil
            if accessed { url.stopAccessingSecurityScopedResource() }

            for outcome in outcomes {
                switch outcome {
                case .model(let model):
                    models.append(model)
                    if selectedModelID == nil { selectedModelID = model.id }
                    messages.append("Added model “\(model.displayName)”. You can rename it in Models.")
                case .lora(let lora):
                    loras.append(lora)
                    let fam = lora.familyValue
                    if let sp = lora.speed {
                        messages.append("“\(lora.displayName)” is a \(sp.kind.label) speed LoRA: turn it on and tap “Use fast settings” (\(sp.summary)).")
                    }
                    messages.append(fam == .sd15 || fam == .sdxl
                        ? "Added \(fam.displayName) LoRA “\(lora.displayName)” (\(lora.layersMatched ?? 0) of \(lora.layersTotal ?? 0) layers match). It works with \(fam.displayName) MLX models only."
                        : "Added LoRA “\(lora.displayName)”, but it's made for \(fam.displayName), which this app can't run.")
                case .rejected(let fileName, let reason):
                    messages.append("\(fileName): \(reason)")
                case .upscaler(let up):
                    upscalers.append(up)
                    if selectedUpscalerID == nil { selectedUpscalerID = up.id }
                    messages.append("Added upscaler “\(up.displayName)” (\(up.info.scale)x, \(up.info.variantLabel)). Use it from an image: Upscale.")
                case .info(let text):
                    messages.append(text)
                }
            }
        }
        save()
        isImporting = false
        importStatus = ""
        importProgress = nil
        importMessages = messages
    }

    /// "Add from link": a downloaded file, imported like a picked file (same checks,
    /// conversion with progress, and messages), plus what the link said: its name, trigger
    /// words (Civitai) and base model (Pony / Illustrious / NoobAI style).
    func importDownloaded(_ url: URL, name: String?, triggerWords: [String], baseModel: String) async {
        while isImporting {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let oldModels: Set<UUID> = Set(models.map { $0.id })
        let oldLoRAs: Set<UUID> = Set(loras.map { $0.id })
        await importFiles([url])
        let cleanName: String = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for i in models.indices where !oldModels.contains(models[i].id) {
            if !cleanName.isEmpty { models[i].customName = String(cleanName.prefix(60)) }
            if models[i].isSDXL && models[i].style == nil {
                let style = SDXLStyle.guess(baseModel + " " + cleanName)
                if style != .standard { models[i].style = style.rawValue }
            }
        }
        for i in loras.indices where !oldLoRAs.contains(loras[i].id) {
            if !triggerWords.isEmpty { loras[i].triggerWords = Array(triggerWords.prefix(8)) }
            if !cleanName.isEmpty { loras[i].customName = String(cleanName.prefix(60)) }
        }
        save()
    }

    /// Converts an MLX model that was imported before Phase 3 (a plain .safetensors copy
    /// inside the app) into the fast-loading format, then removes the app's copy.
    func convert(_ model: ImportedModel) async {
        guard model.needsConversion, !isImporting else { return }
        isImporting = true
        importStatus = "Converting \(model.displayName)…"
        importProgress = 0
        let source = model.url
        let dest = ModelImporter.uniqueURL(in: AppPaths.modelsFolder, fileName: model.name + "-mlx")
        let name = model.displayName
        let result = await Task.detached(priority: .userInitiated) { () -> ModelImporter.ConvertResult in
            return ModelImporter.convertCheckpoint(source: source, to: dest, progress: { fraction, message in
                DispatchQueue.main.async {
                    self.importProgress = fraction
                    self.importStatus = "\(message)\n\(name)"
                }
            })
        }.value
        switch result {
        case .success:
            let fingerprint = await Task.detached(priority: .utility) { Civitai.sha256(of: source) }.value
            if let index = models.firstIndex(where: { $0.id == model.id }) {
                models[index].sha256 = fingerprint
                try? FileManager.default.removeItem(at: source) // the app's own copy only
                models[index].relativePath = dest.lastPathComponent
                models[index].sizeBytes = AppPaths.sizeOfItem(at: dest)
            }
            importMessages = ["“\(name)” is ready for MLX."]
        case .failure(let message):
            importMessages = ["\(name): \(message)"]
        }
        save()
        isImporting = false
        importStatus = ""
        importProgress = nil
    }

    // MARK: Storage

    /// Bytes used by all models and LoRAs.
    func storageUsed() async -> Int64 {
        let modelsURL = AppPaths.modelsFolder
        let lorasURL = AppPaths.lorasFolder
        let upscalersURL = AppPaths.upscalersFolder
        return await Task.detached(priority: .utility) { () -> Int64 in
            return AppPaths.sizeOfItem(at: modelsURL) + AppPaths.sizeOfItem(at: lorasURL) + AppPaths.sizeOfItem(at: upscalersURL)
        }.value
    }

    /// Removes temporary files (unzip leftovers, thumbnails). Never touches models or images.
    func clearCache() async -> Int64 {
        let cachesURL = AppPaths.caches
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
        ThumbnailCache.shared.clear()
        return await Task.detached(priority: .utility) { () -> Int64 in
            var freed: Int64 = 0
            for folder in [cachesURL, tempURL] {
                let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                for item in items {
                    freed += AppPaths.sizeOfItem(at: item)
                    try? FileManager.default.removeItem(at: item)
                }
            }
            return freed
        }.value
    }
}
