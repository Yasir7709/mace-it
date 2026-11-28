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

    var url: URL { AppPaths.modelsFolder.appendingPathComponent(relativePath) }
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
        return selectedModel?.name ?? "Preview (no model)"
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
            let outcomes = await Task.detached(priority: .userInitiated) { () -> [ModelImporter.Outcome] in
                return ModelImporter.importItem(at: url)
            }.value
            if accessed { url.stopAccessingSecurityScopedResource() }

            for outcome in outcomes {
                switch outcome {
                case .model(let model):
                    models.append(model)
                    if selectedModelID == nil { selectedModelID = model.id }
                    messages.append("Added model “\(model.name)”.")
                case .lora(let lora):
                    loras.append(lora)
                    messages.append("Added LoRA “\(lora.name)”. LoRAs work with MLX models only.")
                case .rejected(let fileName, let reason):
                    messages.append("\(fileName): \(reason)")
                }
            }
        }
        save()
        isImporting = false
        importStatus = ""
        importMessages = messages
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
