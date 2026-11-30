import Foundation
import ZIPFoundation
import MLX

/// Copies picked files into Application Support and decides what they are.
/// All functions here are plain (non-UI) code and run on a background thread.
enum ModelImporter {

    enum Outcome {
        case model(ImportedModel)
        case lora(ImportedLoRA)
        case upscaler(ImportedUpscaler)
        case rejected(fileName: String, reason: String)
        case info(String)
    }

    /// Reports conversion progress (0…1) and a short status line. Called on a background thread.
    typealias ProgressHandler = (_ fraction: Double, _ message: String) -> Void

    static func importItem(at source: URL, progress: ProgressHandler? = nil) -> [Outcome] {
        let fileName = source.lastPathComponent
        let ext = source.pathExtension.lowercased()
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir)
        guard exists else {
            return [.rejected(fileName: fileName, reason: "The file couldn't be opened. If it's in iCloud, download it first in the Files app.")]
        }

        // The CLIP tokenizer files (used by MLX models).
        if fileName == "vocab.json" || fileName == "merges.txt" {
            let dest = TokenizerLocator.importedFolder.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: source, to: dest)
                return [.info("Added the tokenizer file \(fileName).")]
            } catch {
                return [.rejected(fileName: fileName, reason: "Couldn't copy it: \(error.localizedDescription)")]
            }
        }

        switch ext {
        case "safetensors":
            return [importSafetensors(at: source, move: false, progress: progress)]
        case "zip":
            return importZip(at: source, progress: progress)
        case "mlpackage":
            return [.rejected(fileName: fileName, reason: "A single .mlpackage can't be used. Please import the compiled Core ML model instead: a .zip or folder containing TextEncoder.mlmodelc, Unet.mlmodelc, VAEDecoder.mlmodelc, vocab.json and merges.txt.")]
        case "mlmodelc":
            // One compiled model is only one part of Stable Diffusion; it may still be a
            // folder that holds all the parts, so check its contents first.
            if isDir.boolValue, let folder = findCoreMLFolder(in: source), folder != source {
                return [importCoreMLFolder(folder, name: source.deletingPathExtension().lastPathComponent)]
            }
            return [.rejected(fileName: fileName, reason: "This is only one part of a Core ML model. Please import the whole folder (or .zip) that contains TextEncoder.mlmodelc, Unet.mlmodelc, VAEDecoder.mlmodelc, vocab.json and merges.txt.")]
        case "pth", "pt":
            // Only ESRGAN / Real-ESRGAN upscalers are read from .pth (safely, no code runs).
            return [importPthUpscaler(at: source, progress: progress)]
        case "ckpt", "bin":
            return [.rejected(fileName: fileName, reason: "Old .\(ext) files can contain unsafe code and aren't supported. Please download the .safetensors version instead.")]
        case "gguf":
            return [.rejected(fileName: fileName, reason: "GGUF files aren't supported (they're used for Flux, Qwen and video models). Please use an SD 1.5 or SDXL .safetensors file.")]
        default:
            if isDir.boolValue {
                if let folder = findCoreMLFolder(in: source) {
                    return [importCoreMLFolder(folder, name: source.lastPathComponent)]
                }
                return [.rejected(fileName: fileName, reason: "This folder doesn't contain a Core ML model. It needs TextEncoder.mlmodelc, Unet.mlmodelc, VAEDecoder.mlmodelc, vocab.json and merges.txt.")]
            }
            return [.rejected(fileName: fileName, reason: "This file type isn't supported. Import an SD 1.5 or SDXL .safetensors file, or a Core ML model as a .zip or folder.")]
        }
    }

    // MARK: safetensors

    static func importSafetensors(at source: URL, move: Bool, progress: ProgressHandler? = nil) -> Outcome {
        let fileName = source.lastPathComponent
        // Upscalers (ESRGAN / Real-ESRGAN) first: their names never look like SD.
        switch UpscalerDetect.detect(shapes: SafetensorsInspector.shapes(url: source)) {
        case .upscaler(let info):
            return importSafetensorsUpscaler(at: source, info: info, progress: progress)
        case .unsupportedUpscaler(let reason):
            return .rejected(fileName: fileName, reason: reason)
        case .notUpscaler:
            break
        }
        let result = SafetensorsInspector.inspect(url: source)
        let name = source.deletingPathExtension().lastPathComponent
        let size = AppPaths.sizeOfItem(at: source)

        switch result.kind {
        case .rejected(let reason):
            // LoRAs for other families (e.g. SDXL) are kept, marked "Not compatible", so
            // they can be used once a matching model type is supported.
            if SafetensorsInspector.looksLikeLoRA(url: source) {
                return importLoRA(source: source, move: move, name: name, size: size,
                                  family: ModelFamily.fromRejection(reason))
            }
            return .rejected(fileName: fileName, reason: reason)

        case .sd15Checkpoint(let inpainting):
            // Convert once into our fast-loading fp16 MLX format. The original file is
            // only read; nothing of it is copied, changed or deleted.
            let dest = uniqueURL(in: AppPaths.modelsFolder, fileName: name + "-mlx")
            switch convertCheckpoint(source: source, to: dest, progress: progress) {
            case .failure(let message):
                return .rejected(fileName: fileName, reason: message)
            case .success:
                break
            }
            _ = size
            // Fingerprint of the original file, for the optional Civitai lookup.
            progress?(1, "Fingerprinting the file…")
            let fingerprint = Civitai.sha256(of: source)
            var model = ImportedModel(id: UUID(), name: name, relativePath: dest.lastPathComponent,
                                      engine: .mlx, sizeBytes: AppPaths.sizeOfItem(at: dest),
                                      architecture: inpainting ? "SD 1.5 Inpainting" : "SD 1.5", importedAt: Date())
            model.sha256 = fingerprint
            return .model(model)

        case .sd15LoRA:
            return importLoRA(source: source, move: move, name: name, size: size, family: .sd15)

        case .sdxlLoRA:
            return importLoRA(source: source, move: move, name: name, size: size, family: .sdxl)

        case .sdxlCheckpoint(let inpainting):
            // Convert once into our quantized MLX format (4-bit or 8-bit UNet).
            let bits = SDXLConverter.chosenBits()
            let meta = SafetensorsInspector.metadata(url: source)
            let style = SDXLStyle.guess([name, meta["modelspec.title"] ?? "", meta["modelspec.description"] ?? ""].joined(separator: " "))
            let dest = uniqueURL(in: AppPaths.modelsFolder, fileName: name + "-mlx")
            switch convertSDXL(source: source, to: dest, bits: bits, progress: progress) {
            case .failure(let message):
                return .rejected(fileName: fileName, reason: message)
            case .success:
                break
            }
            progress?(1, "Fingerprinting the file…")
            let fingerprint = Civitai.sha256(of: source)
            var model = ImportedModel(id: UUID(), name: name, relativePath: dest.lastPathComponent,
                                      engine: .mlx, sizeBytes: AppPaths.sizeOfItem(at: dest),
                                      architecture: inpainting ? "SDXL Inpainting" : "SDXL", importedAt: Date())
            model.family = ModelFamily.sdxl.rawValue
            model.quantBits = bits
            model.style = style == .standard ? nil : style.rawValue
            model.sha256 = fingerprint
            return .model(model)
        }
    }

    // MARK: Upscalers

    static func importSafetensorsUpscaler(at source: URL, info: UpscalerInfo, progress: ProgressHandler?) -> Outcome {
        let fileName = source.lastPathComponent
        let name = source.deletingPathExtension().lastPathComponent
        progress?(0.3, "Preparing the upscaler…")
        let dest = uniqueURL(in: AppPaths.upscalersFolder, fileName: name + ".safetensors")
        do {
            let arrays = try loadArrays(url: source)
            try UpscalerConverter.convert(arrays: arrays, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return .rejected(fileName: fileName, reason: "The upscaler couldn't be read: \(error.localizedDescription)")
        }
        return .upscaler(makeUpscaler(name: name, dest: dest, info: info))
    }

    static func importPthUpscaler(at source: URL, progress: ProgressHandler?) -> Outcome {
        let fileName = source.lastPathComponent
        let name = source.deletingPathExtension().lastPathComponent
        progress?(0.2, "Reading the .pth file (no code is run)…")
        let raw: [String: RawTensor]
        do {
            raw = try PyTorchReader.readStateDict(url: source)
        } catch {
            return .rejected(fileName: fileName, reason: error.localizedDescription + " Only ESRGAN / Real-ESRGAN upscalers can be imported as .pth; Stable Diffusion models must be .safetensors.")
        }
        var shapes: [String: [Int]] = [:]
        for (k, t) in raw { shapes[k] = t.shape }
        let info: UpscalerInfo
        switch UpscalerDetect.detect(shapes: shapes) {
        case .upscaler(let found):
            info = found
        case .unsupportedUpscaler(let reason):
            return .rejected(fileName: fileName, reason: reason)
        case .notUpscaler:
            return .rejected(fileName: fileName, reason: "This .pth file isn't an ESRGAN / Real-ESRGAN upscaler. Stable Diffusion models and LoRAs must be .safetensors files.")
        }
        progress?(0.6, "Preparing the upscaler…")
        let dest = uniqueURL(in: AppPaths.upscalersFolder, fileName: name + ".safetensors")
        do {
            try UpscalerConverter.convert(raw: raw, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return .rejected(fileName: fileName, reason: "The upscaler couldn't be saved: \(error.localizedDescription)")
        }
        return .upscaler(makeUpscaler(name: name, dest: dest, info: info))
    }

    static func makeUpscaler(name: String, dest: URL, info: UpscalerInfo) -> ImportedUpscaler {
        return ImportedUpscaler(id: UUID(), name: name, relativePath: dest.lastPathComponent,
                                sizeBytes: AppPaths.sizeOfItem(at: dest), importedAt: Date(), info: info)
    }

    /// Copies a LoRA in and stores what we know about it: family, how many of its layers
    /// apply to SD 1.5 (from the header only), trigger words and a readable name.
    static func importLoRA(source: URL, move: Bool, name: String, size: Int64, family: ModelFamily) -> Outcome {
        let fileName = source.lastPathComponent
        let dest = uniqueURL(in: AppPaths.lorasFolder, fileName: fileName)
        do {
            try transfer(source, to: dest, move: move)
        } catch {
            return .rejected(fileName: fileName, reason: "Copying failed: \(error.localizedDescription). Is there enough free space?")
        }
        var lora = ImportedLoRA(id: UUID(), name: name, relativePath: dest.lastPathComponent,
                                sizeBytes: size, enabled: false, weight: 0.8, importedAt: Date())
        lora.triggerWords = SafetensorsInspector.triggerWords(url: dest)
        lora.family = family.rawValue
        let shapes = SafetensorsInspector.shapes(url: dest)
        let analysis = family == .sdxl ? SDXLLoRA.analyze(shapes: shapes) : SD15LoRA.analyze(shapes: shapes)
        lora.layersTotal = analysis.total
        lora.layersMatched = (family == .sd15 || family == .sdxl) ? analysis.matched : 0
        lora.customName = LoRANaming.betterName(fileName: name, url: dest)
        lora.speedHint = SpeedLoRAInfo.metadataText(SafetensorsInspector.metadata(url: dest))
        return .lora(lora)
    }

    enum ConvertResult {
        case success
        case failure(String)
    }

    /// Runs the SD 1.5 → MLX conversion; on any failure the partial folder is removed.
    static func convertCheckpoint(source: URL, to dest: URL, progress: ProgressHandler?) -> ConvertResult {
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        if free > 0 && free < 2_600_000_000 {
            return .failure("Not enough free space: converting needs about 2.5 GB, and only \(AppPaths.formatBytes(free)) is free.")
        }
        do {
            try SD15Converter.convert(source: source, to: dest) { fraction, message in
                progress?(fraction, message)
            }
            return .success
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return .failure(error.localizedDescription)
        }
    }

    /// Runs the SDXL → MLX conversion; on any failure the partial folder is removed.
    static func convertSDXL(source: URL, to dest: URL, bits: Int, progress: ProgressHandler?) -> ConvertResult {
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let need = SDXLConverter.estimatedBytes(bits: bits) + 500_000_000
        if free > 0 && free < need {
            return .failure("Not enough free space: converting this SDXL model needs about \(AppPaths.formatBytes(need)), and only \(AppPaths.formatBytes(free)) is free.")
        }
        do {
            try SDXLConverter.convert(source: source, to: dest, bits: bits) { fraction, message in
                progress?(fraction, message)
            }
            return .success
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return .failure(error.localizedDescription)
        }
    }

    // MARK: Core ML

    /// Core ML Stable Diffusion resources are a folder of compiled models
    /// (TextEncoder.mlmodelc, Unet.mlmodelc, VAEDecoder.mlmodelc, vocab.json, merges.txt).
    static func containsCoreMLResources(_ folder: URL) -> Bool {
        return findCoreMLFolder(in: folder) != nil
    }

    /// Returns the folder that directly contains .mlmodelc / .mlpackage items.
    static func findCoreMLFolder(in root: URL) -> URL? {
        let fm = FileManager.default
        var queue: [URL] = [root]
        var depth = 0
        while !queue.isEmpty && depth < 4 {
            var next: [URL] = []
            for folder in queue {
                let children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
                if children.contains(where: { ["mlmodelc", "mlpackage"].contains($0.pathExtension.lowercased()) }) {
                    return folder
                }
                for child in children {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue,
                       !child.lastPathComponent.hasPrefix("__MACOSX") {
                        next.append(child)
                    }
                }
            }
            queue = next
            depth += 1
        }
        return nil
    }

    /// A picked folder that holds compiled Core ML resources: check it, then copy it in.
    static func importCoreMLFolder(_ folder: URL, name: String) -> Outcome {
        let info: CoreMLModelInfo
        switch CoreMLModelInspector.inspect(folder: folder) {
        case .missing(let files):
            return .rejected(fileName: name, reason: CoreMLModelInspector.missingMessage(files))
        case .valid(let found):
            info = found
        }
        let dest = uniqueURL(in: AppPaths.modelsFolder, fileName: name + "-coreml")
        do {
            try transfer(folder, to: dest, move: false)
        } catch {
            return .rejected(fileName: name, reason: "Copying failed: \(error.localizedDescription). Is there enough free space?")
        }
        return .model(makeCoreMLModel(name: name, dest: dest, info: info))
    }

    static func makeCoreMLModel(name: String, dest: URL, info: CoreMLModelInfo) -> ImportedModel {
        var model = ImportedModel(id: UUID(), name: name, relativePath: dest.lastPathComponent,
                                  engine: .coreML, sizeBytes: AppPaths.sizeOfItem(at: dest),
                                  architecture: info.isXL ? "SDXL" : "SD 1.5", importedAt: Date())
        if info.isXL {
            model.family = ModelFamily.sdxl.rawValue
            let style = SDXLStyle.guess(name)
            model.style = style == .standard ? nil : style.rawValue
        }
        model.nativeWidth = info.width
        model.nativeHeight = info.height
        model.supportsEdit = info.hasEncoder
        return model
    }

    // MARK: zip

    static func importZip(at source: URL, progress: ProgressHandler? = nil) -> [Outcome] {
        let fileName = source.lastPathComponent
        let scratch = AppPaths.importScratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            // ZIPFoundation: FileManager.unzipItem(at:to:)
            try FileManager.default.unzipItem(at: source, to: scratch)
        } catch {
            return [.rejected(fileName: fileName, reason: "The zip couldn't be opened: \(error.localizedDescription)")]
        }

        // Core ML resources inside the zip?
        if let coreMLFolder = findCoreMLFolder(in: scratch) {
            let name = source.deletingPathExtension().lastPathComponent
            // Move (not copy) the folder's contents out of the scratch area.
            return [importCoreMLFolderContents(coreMLFolder, name: name)]
        }

        // Otherwise look for .safetensors files.
        let fm = FileManager.default
        var found: [URL] = []
        if let enumerator = fm.enumerator(at: scratch, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where ["safetensors", "pth"].contains(url.pathExtension.lowercased()) {
                if !url.path.contains("__MACOSX") { found.append(url) }
            }
        }
        if found.isEmpty {
            return [.rejected(fileName: fileName, reason: "No model was found inside this zip.")]
        }
        return found.map { (url: URL) -> Outcome in
            url.pathExtension.lowercased() == "pth"
                ? importPthUpscaler(at: url, progress: progress)
                : importSafetensors(at: url, move: true, progress: progress)
        }
    }

    /// The zip's root itself holds the .mlmodelc items: move them into a new folder.
    private static func importCoreMLFolderContents(_ folder: URL, name: String) -> Outcome {
        let info: CoreMLModelInfo
        switch CoreMLModelInspector.inspect(folder: folder) {
        case .missing(let files):
            return .rejected(fileName: name, reason: CoreMLModelInspector.missingMessage(files))
        case .valid(let found):
            info = found
        }
        let dest = uniqueURL(in: AppPaths.modelsFolder, fileName: name + "-coreml")
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let children = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for child in children where !child.lastPathComponent.hasPrefix("__MACOSX") {
                try fm.moveItem(at: child, to: dest.appendingPathComponent(child.lastPathComponent))
            }
        } catch {
            try? fm.removeItem(at: dest)
            return .rejected(fileName: name, reason: "Couldn't unpack the Core ML model: \(error.localizedDescription)")
        }
        return .model(makeCoreMLModel(name: name, dest: dest, info: info))
    }

    // MARK: helpers

    private static func transfer(_ source: URL, to dest: URL, move: Bool) throws {
        if move {
            try FileManager.default.moveItem(at: source, to: dest)
        } else {
            try FileManager.default.copyItem(at: source, to: dest)
        }
    }

    /// "name.ext", "name 2.ext", "name 3.ext"...
    static func uniqueURL(in folder: URL, fileName: String) -> URL {
        var candidate = folder.appendingPathComponent(fileName)
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = folder.appendingPathComponent(next)
            counter += 1
        }
        return candidate
    }
}
