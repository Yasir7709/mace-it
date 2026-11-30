import Foundation

/// What we learn about a folder of compiled Core ML Stable Diffusion resources.
struct CoreMLModelInfo: Equatable {
    /// The folder that directly contains TextEncoder.mlmodelc, Unet..., vocab.json...
    var resourcesURL: URL
    var width: Int
    var height: Int
    /// False when the size couldn't be read and 512×512 was assumed.
    var sizeWasRead: Bool
    /// VAEEncoder.mlmodelc present → Edit Picture (image-to-image) works.
    var hasEncoder: Bool
    var chunkedUnet: Bool
    /// SafetyChecker.mlmodelc present (used by Safe mode).
    var hasSafetyChecker: Bool = false
    /// TextEncoder2.mlmodelc present → an SDXL model (runs with StableDiffusionXLPipeline).
    var isXL: Bool = false
}

/// Checks a folder of compiled Core ML resources (as made by apple/ml-stable-diffusion)
/// without loading any model. Cheap: only looks at file names and small JSON files.
enum CoreMLModelInspector {

    enum Result {
        case valid(CoreMLModelInfo)
        /// Human-readable names of the missing files.
        case missing([String])
    }

    static func exists(_ name: String, in folder: URL) -> Bool {
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    static func inspect(folder: URL) -> Result {
        var missing: [String] = []
        if !exists("TextEncoder.mlmodelc", in: folder) && exists("TextEncoder.mlpackage", in: folder) {
            // The "packages" download instead of the "compiled" one.
            return .missing(["the compiled .mlmodelc files (this is the uncompiled .mlpackage version — download the \"compiled\" one)"])
        }
        let isXL = exists("TextEncoder2.mlmodelc", in: folder)
        if isXL && !exists("TextEncoder.mlmodelc", in: folder) {
            return .missing(["TextEncoder.mlmodelc (this looks like an SDXL refiner, which isn't supported — use a base or fine-tuned SDXL model)"])
        }
        if !exists("TextEncoder.mlmodelc", in: folder) { missing.append("TextEncoder.mlmodelc") }

        let single = exists("Unet.mlmodelc", in: folder)
        let chunk1 = exists("UnetChunk1.mlmodelc", in: folder)
        let chunk2 = exists("UnetChunk2.mlmodelc", in: folder)
        if !single && !(chunk1 && chunk2) {
            if chunk1 && !chunk2 {
                missing.append("UnetChunk2.mlmodelc")
            } else if chunk2 && !chunk1 {
                missing.append("UnetChunk1.mlmodelc")
            } else {
                missing.append("Unet.mlmodelc (or UnetChunk1.mlmodelc + UnetChunk2.mlmodelc)")
            }
        }
        if !exists("VAEDecoder.mlmodelc", in: folder) { missing.append("VAEDecoder.mlmodelc") }
        if !exists("vocab.json", in: folder) { missing.append("vocab.json") }
        if !exists("merges.txt", in: folder) { missing.append("merges.txt") }

        if !missing.isEmpty { return .missing(missing) }

        let unetName = single ? "Unet.mlmodelc" : "UnetChunk1.mlmodelc"
        var size = latentSize(model: folder.appendingPathComponent(unetName), input: "sample")
        if size == nil {
            size = latentSize(model: folder.appendingPathComponent("VAEDecoder.mlmodelc"), input: "z")
        }
        let info = CoreMLModelInfo(
            resourcesURL: folder,
            width: (size?.width ?? (isXL ? 128 : 64)) * 8,
            height: (size?.height ?? (isXL ? 128 : 64)) * 8,
            sizeWasRead: size != nil,
            hasEncoder: exists("VAEEncoder.mlmodelc", in: folder),
            chunkedUnet: !single,
            hasSafetyChecker: exists("SafetyChecker.mlmodelc", in: folder),
            isXL: isXL
        )
        return .valid(info)
    }

    /// Friendly message for missing files.
    static func missingMessage(_ files: [String]) -> String {
        if files.count == 1 {
            return "This Core ML model is missing \(files[0]). Please download the complete compiled model (a .zip or folder with TextEncoder, Unet, VAEDecoder, vocab.json and merges.txt)."
        }
        return "This Core ML model is missing these files: \(files.joined(separator: ", ")). Please download the complete compiled model."
    }

    /// Reads the latent width/height (the last two numbers of the input's shape) from the
    /// compiled model's metadata.json, e.g. "sample" [2, 4, 64, 64] → 64×64 (= 512×512 pixels).
    static func latentSize(model: URL, input: String) -> (width: Int, height: Int)? {
        let metaURL = model.appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: metaURL),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) else { return nil }
        var entries: [[String: Any]] = []
        if let array = json as? [[String: Any]] {
            entries = array
        } else if let dict = json as? [String: Any] {
            entries = [dict]
        }
        for entry in entries {
            guard let schema = entry["inputSchema"] as? [[String: Any]] else { continue }
            for field in schema {
                guard (field["name"] as? String) == input else { continue }
                var numbers: [Int] = []
                if let shape = field["shape"] as? String {
                    numbers = integers(in: shape)
                } else if let shape = field["shape"] as? [Any] {
                    numbers = shape.compactMap { ($0 as? NSNumber)?.intValue }
                }
                if numbers.count < 2, let formatted = field["formattedType"] as? String {
                    // e.g. "MultiArray (Float16 2 × 4 × 64 × 64)"
                    numbers = integers(in: formatted).filter { $0 != 16 && $0 != 32 }
                }
                if numbers.count >= 2 {
                    let h = numbers[numbers.count - 2]
                    let w = numbers[numbers.count - 1]
                    if h >= 16 && h <= 256 && w >= 16 && w <= 256 {
                        return (w, h)
                    }
                }
            }
        }
        return nil
    }

    private static func integers(in text: String) -> [Int] {
        var result: [Int] = []
        var current = ""
        for ch in text {
            if ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                if let n = Int(current) { result.append(n) }
                current = ""
            }
        }
        if let n = Int(current), !current.isEmpty { result.append(n) }
        return result
    }
}
