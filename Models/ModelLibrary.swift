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

    var url: URL { AppPaths.lorasFolder.appendingPathComponent(relativePath) }
}

/// What the library file stores.
struct LibraryFile: Codable {
    var models: [ImportedModel] = []
    var loras: [ImportedLoRA] = []
    var selectedModelID: UUID?
}

/// The list of models and LoRAs, saved as Application Support/library.json.
@MainActor
final class ModelStore: ObservableObject {
    @Published private(set) var models: [ImportedModel] = []
    @Published private(set) var loras: [ImportedLoRA] = []
    @Published var selectedModelID: UUID? {
        didSet { if oldValue != selectedModelID { save() } }
    }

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
            selectedModelID = file.selectedModelID
            if let sel = selectedModelID, !models.contains(where: { $0.id == sel }) {
                selectedModelID = models.first?.id
            }
        }
        refreshCoreMLInfo()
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

    var enabledLoRAs: [ImportedLoRA] {
        return loras.filter { $0.enabled }
    }

    func save() {
        let file = LibraryFile(models: models, loras: loras, selectedModelID: selectedModelID)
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

    func setLoRAEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = loras.firstIndex(where: { $0.id == id }) else { return }
        loras[index].enabled = enabled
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
                    messages.append("Added LoRA “\(lora.name)”. LoRAs work with MLX models only.")
                case .rejected(let fileName, let reason):
                    messages.append("\(fileName): \(reason)")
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
            if let index = models.firstIndex(where: { $0.id == model.id }) {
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
        return await Task.detached(priority: .utility) { () -> Int64 in
            return AppPaths.sizeOfItem(at: modelsURL) + AppPaths.sizeOfItem(at: lorasURL)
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
