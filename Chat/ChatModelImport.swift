import Foundation
import ZIPFoundation

/// "Import from Files": loose files (multi-select: .safetensors incl. split parts, .json,
/// tokenizer.model, .jinja, .txt), a folder, or a .zip with an MLX chat model. The files are
/// grouped into one model, checked, moved (or copied) into the app and then work offline.
extension ChatModelStore {
    func importModel(from urls: [URL]) {
        guard importingName == nil, !urls.isEmpty else { return }
        importingName = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
        importProgressText = nil
        Task { [weak self] in
            let accessed: [URL] = urls.filter { $0.startAccessingSecurityScopedResource() }
            let result: Result<String, ChatImportError> = await Task.detached(priority: .userInitiated) {
                () -> Result<String, ChatImportError> in
                ChatModelImporter.run(sources: urls) { (text: String) in
                    Task { @MainActor in self?.importProgressText = text }
                }
            }.value
            for url in accessed { url.stopAccessingSecurityScopedResource() }
            guard let self = self else { return }
            self.importingName = nil
            self.importProgressText = nil
            switch result {
            case .success(let repo):
                self.refresh()
                self.selectedRepo = repo
                PopupCenter.shared.notice("Chat model added",
                                          message: "“\(repo.split(separator: "/").last.map(String.init) ?? repo)” is ready and works offline.")
            case .failure(let error):
                PopupCenter.shared.notice("Couldn't import the model", message: error.message)
            }
        }
    }
}

struct ChatImportError: Error {
    let message: String
}

enum ChatModelImporter {
    typealias Progress = @Sendable (String) -> Void

    /// Copies / moves / unzips the model into ChatModels/models/local/<name>; returns its id.
    static func run(sources: [URL], progress: Progress) -> Result<String, ChatImportError> {
        let fm = FileManager.default
        let scratch = AppPaths.importScratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }

        // 1) Where are the files? A folder / zip, or loose files gathered into a staging folder.
        var folder: URL
        var ownedByApp = false   // true = the files can simply be moved into place
        let single: URL? = sources.count == 1 ? sources[0] : nil
        var isDir: ObjCBool = false
        if let s = single, s.pathExtension.lowercased() == "zip" {
            progress("Unzipping…")
            do {
                try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
                try fm.unzipItem(at: s, to: scratch)
            } catch {
                return .failure(ChatImportError(message: "The zip couldn't be opened: \(error.localizedDescription)"))
            }
            guard let found = findModelFolder(in: scratch) else {
                return .failure(missingMessage(["config.json"]))
            }
            folder = found
            ownedByApp = true
        } else if let s = single, fm.fileExists(atPath: s.path, isDirectory: &isDir), isDir.boolValue {
            guard let found = findModelFolder(in: s) else {
                return .failure(missingMessage(["config.json"]))
            }
            folder = found
        } else {
            // Loose files: check first (before moving anything), then gather.
            let names = sources.map { $0.lastPathComponent }
            let missing = missingFiles(names: names, indexURL: sources.first { $0.lastPathComponent == "model.safetensors.index.json" })
            if !missing.isEmpty { return .failure(missingMessage(missing)) }
            do {
                try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            } catch {
                return .failure(ChatImportError(message: "Couldn't prepare the import: \(error.localizedDescription)"))
            }
            let total: Int64 = sources.reduce(0) { $0 + AppPaths.sizeOfItem(at: $1) }
            var done: Int64 = 0
            for (i, url) in sources.enumerated() {
                progress("Moving \(i + 1) of \(sources.count) · \(DownloadProgress.size(done, unitOf: total)) / \(DownloadProgress.size(total, unitOf: total))")
                let dest = scratch.appendingPathComponent(url.lastPathComponent)
                if (try? fm.moveItem(at: url, to: dest)) == nil {
                    do {
                        try fm.copyItem(at: url, to: dest)
                    } catch {
                        return .failure(ChatImportError(message: "Couldn't copy \(url.lastPathComponent): \(error.localizedDescription). Is there enough free space?"))
                    }
                }
                done += AppPaths.sizeOfItem(at: dest)
            }
            folder = scratch
            ownedByApp = true
        }

        // 2) Check everything a model needs is there.
        let files = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        let missing = missingFiles(names: files, indexURL: folder.appendingPathComponent("model.safetensors.index.json"))
        if !missing.isEmpty { return .failure(missingMessage(missing)) }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("config.json")),
           (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] == nil {
            return .failure(ChatImportError(message: "config.json can't be read."))
        }

        // 3) Into the app.
        let baseName: String = single.map { $0.deletingPathExtension().lastPathComponent }
            ?? sources.first?.deletingLastPathComponent().lastPathComponent ?? "chat-model"
        let name = cleanName(baseName)
        let base = AppPaths.chatModelsFolder.appendingPathComponent("models/local", isDirectory: true)
        AppPaths.ensureDirectory(base)
        var dest = base.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = base.appendingPathComponent("\(name)-\(n)", isDirectory: true)
            n += 1
        }
        progress("Adding the model…")
        do {
            if ownedByApp {
                try fm.moveItem(at: folder, to: dest)
            } else {
                try fm.copyItem(at: folder, to: dest)
            }
        } catch {
            try? fm.removeItem(at: dest)
            return .failure(ChatImportError(message: "Copying failed: \(error.localizedDescription). Is there enough free space?"))
        }
        fm.createFile(atPath: dest.appendingPathComponent(ChatModelStore.completeMarker).path, contents: Data())
        return .success("local/" + dest.lastPathComponent)
    }

    /// Exactly which files are missing (config, tokenizer, every weight part).
    static func missingFiles(names: [String], indexURL: URL?) -> [String] {
        var missing: [String] = []
        let set = Set(names)
        if !set.contains("config.json") { missing.append("config.json") }
        if !set.contains("tokenizer.json") && !set.contains("tokenizer.model") {
            missing.append("tokenizer.json (or tokenizer.model)")
        }
        if !set.contains("tokenizer_config.json") { missing.append("tokenizer_config.json") }
        let weights = names.filter { $0.hasSuffix(".safetensors") }
        if weights.isEmpty { missing.append("the .safetensors weights") }
        // Parts listed in model.safetensors.index.json.
        if let url = indexURL, let data = try? Data(contentsOf: url),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let map = json["weight_map"] as? [String: String] {
            for part in Set(map.values).sorted() where !set.contains(part) { missing.append(part) }
        } else if weights.contains(where: { $0.contains("-of-") }) && !set.contains("model.safetensors.index.json") {
            missing.append("model.safetensors.index.json")
        }
        // "model-00001-of-00003.safetensors": every numbered part.
        if let sample = weights.first(where: { $0.contains("-of-") }), let range = sample.range(of: "-of-") {
            let totalText = String(sample[range.upperBound...].prefix(while: { $0.isNumber }))
            let prefix = String(sample[..<range.lowerBound].reversed().drop(while: { $0.isNumber }).reversed())
            if let total = Int(totalText), total > 0, total < 100 {
                for i in 1...total {
                    let number = String(format: "%0\(totalText.count)d", i)
                    let part = "\(prefix)\(number)-of-\(totalText).safetensors"
                    if !set.contains(part) && !missing.contains(part) { missing.append(part) }
                }
            }
        }
        return missing
    }

    static func missingMessage(_ missing: [String]) -> ChatImportError {
        let list = missing.prefix(12).map { "• \($0)" }.joined(separator: "\n")
        let more = missing.count > 12 ? "\n• …and \(missing.count - 12) more" : ""
        return ChatImportError(message: "These files are missing:\n\(list)\(more)\n\nSelect all the model's files together, or paste its Hugging Face name in “Add from link” instead.")
    }

    /// The folder (or a sub-folder, up to 3 levels) that holds config.json.
    static func findModelFolder(in root: URL) -> URL? {
        let fm = FileManager.default
        var queue: [URL] = [root]
        for _ in 0..<4 {
            var nextLevel: [URL] = []
            for folder in queue {
                if fm.fileExists(atPath: folder.appendingPathComponent("config.json").path) { return folder }
                let children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
                for child in children where !child.lastPathComponent.hasPrefix("__MACOSX") && !child.lastPathComponent.hasPrefix(".") {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue { nextLevel.append(child) }
                }
            }
            queue = nextLevel
        }
        return nil
    }

    static func cleanName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return cleaned.isEmpty ? "chat-model" : String(cleaned.prefix(60))
    }
}
