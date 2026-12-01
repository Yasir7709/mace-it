import Foundation
import ZIPFoundation

/// "Import from Files": a folder or a .zip with an MLX chat model (config.json, tokenizer
/// files, *.safetensors — also split "model-00001-of-00002" files). It is copied into the
/// app, checked, and then works offline like a downloaded one.
extension ChatModelStore {
    func importModel(from url: URL) {
        guard importingName == nil else { return }
        importingName = url.lastPathComponent
        Task { [weak self] in
            let accessed = url.startAccessingSecurityScopedResource()
            let result: Result<String, ChatImportError> = await Task.detached(priority: .userInitiated) {
                () -> Result<String, ChatImportError> in
                ChatModelImporter.run(source: url)
            }.value
            if accessed { url.stopAccessingSecurityScopedResource() }
            guard let self = self else { return }
            self.importingName = nil
            switch result {
            case .success(let repo):
                self.refresh()
                self.selectedRepo = repo
                PopupCenter.shared.notice("Chat model added", message: "“\(repo.split(separator: "/").last.map(String.init) ?? repo)” is ready and works offline.")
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
    /// Copies (or unzips) the model into ChatModels/models/local/<name>; returns its id.
    static func run(source: URL) -> Result<String, ChatImportError> {
        let fm = FileManager.default
        let scratch = AppPaths.importScratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }
        var root = source
        if source.pathExtension.lowercased() == "zip" {
            do {
                try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
                try fm.unzipItem(at: source, to: scratch)
            } catch {
                return .failure(ChatImportError(message: "The zip couldn't be opened: \(error.localizedDescription)"))
            }
            root = scratch
        }
        guard let folder = findModelFolder(in: root) else {
            return .failure(ChatImportError(message: "No MLX chat model was found. The folder needs config.json, tokenizer files and .safetensors weights."))
        }
        if let problem = validate(folder) { return .failure(ChatImportError(message: problem)) }
        let name = cleanName(source.deletingPathExtension().lastPathComponent)
        let base = AppPaths.chatModelsFolder.appendingPathComponent("models/local", isDirectory: true)
        AppPaths.ensureDirectory(base)
        var dest = base.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = base.appendingPathComponent("\(name)-\(n)", isDirectory: true)
            n += 1
        }
        do {
            if root == scratch {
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

    /// nil = fine; otherwise what is missing.
    static func validate(_ folder: URL) -> String? {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        let weights = files.filter { $0.hasSuffix(".safetensors") }
        if weights.isEmpty { return "No .safetensors weights were found." }
        if !files.contains("tokenizer.json") && !files.contains("tokenizer_config.json") {
            return "The tokenizer files (tokenizer.json / tokenizer_config.json) are missing."
        }
        // Split weights: every part listed in the index must be there.
        if let data = try? Data(contentsOf: folder.appendingPathComponent("model.safetensors.index.json")),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let map = json["weight_map"] as? [String: String] {
            let needed = Set(map.values)
            let missing = needed.filter { !files.contains($0) }
            if !missing.isEmpty {
                return "Some weight files are missing: \(missing.sorted().prefix(3).joined(separator: ", "))."
            }
        }
        // "model-00001-of-00003.safetensors": all parts present.
        for w in weights {
            guard let range = w.range(of: "-of-") else { continue }
            let totalText = w[range.upperBound...].prefix(while: { $0.isNumber })
            if let total = Int(totalText), weights.filter({ $0.contains("-of-\(totalText)") }).count < total {
                return "Only part of a split model was found (\(total) parts expected)."
            }
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("config.json")),
           (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] == nil {
            return "config.json can't be read."
        }
        return nil
    }

    static func cleanName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return cleaned.isEmpty ? "chat-model" : String(cleaned.prefix(60))
    }
}
