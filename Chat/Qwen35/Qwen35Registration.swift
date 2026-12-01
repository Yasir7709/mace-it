import Foundation
import MLX
import MLXLMCommon
import MLXVLM
import Tokenizers

/// Adds Qwen3.5 ("qwen3_5") to the pinned mlx-swift-lm 2.30.6, which doesn't know it yet.
/// The model code (Qwen35Model / Qwen35Vision / Qwen35Processor) is ported from 2.31.3.
/// Upgrading the package instead would need mlx-swift 0.31.x plus swift-huggingface,
/// swift-xet, async-http-client and swift-nio — too risky for the Xcode 16.4 build.
enum Qwen35Support {
    /// Prompt tokens read per step (long chats are read in chunks to keep memory small).
    static let prefillChunk: Int = 512

    /// Model types handled by our own code.
    static let modelTypes: Set<String> = ["qwen3_5"]

    /// Processor class names the Qwen3.5 / Qwen3-VL preprocessor_config.json may use.
    /// Ours passes enable_thinking = false to the chat template (2.30.6's doesn't).
    static let processorNames: [String] = ["Qwen3VLProcessor", "Qwen3_5Processor", "Qwen35Processor",
                                           "Qwen3_5VLProcessor"]

    /// Registers the model and processor types (safe to call more than once).
    static func register() async {
        await VLMTypeRegistry.shared.registerModelType("qwen3_5") { (data: Data) throws -> any LanguageModel in
            let configuration = try JSONDecoder().decode(Qwen35Configuration.self, from: data)
            return Qwen35(configuration)
        }
        for name in processorNames {
            await VLMProcessorTypeRegistry.shared.registerProcessorType(name) {
                (data: Data, tokenizer: any Tokenizer) throws -> any UserInputProcessor in
                let configuration = try JSONDecoder().decode(Qwen3VLProcessorConfiguration.self, from: data)
                return Qwen35Processor(configuration, tokenizer: tokenizer)
            }
        }
    }
}

/// What a downloaded chat model's config.json says about it.
struct ChatModelTraits {
    let modelType: String
    /// Has a vision tower (can look at attached images).
    let hasVision: Bool

    static func read(directory: URL) -> ChatModelTraits {
        let url = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ChatModelTraits(modelType: "", hasVision: false)
        }
        let type = (json["model_type"] as? String) ?? ""
        let vision = json["vision_config"] != nil
        return ChatModelTraits(modelType: type, hasVision: vision)
    }
}

extension Qwen35Support {
    /// Set from the model folder's safetensors header right before loading
    /// ("__metadata__": {"format": "mlx"} = already converted by mlx-vlm / mlx-lm).
    nonisolated(unsafe) static var loadingFormatIsMLX: Bool? = nil

    /// Reads the "format" of the first .safetensors file in the folder.
    static func readFormatIsMLX(directory: URL) -> Bool? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        guard let first = files.filter({ $0.hasSuffix(".safetensors") }).sorted().first,
              let header = SafetensorsInspector.readHeader(url: directory.appendingPathComponent(first)),
              let meta = header["__metadata__"] as? [String: Any],
              let format = meta["format"] as? String else { return nil }
        return format.lowercased() == "mlx"
    }

    /// True when the weights are already in MLX layout: from the file metadata, or (if
    /// unknown) from the names — converted files use "language_model.model." / "vision_tower.",
    /// original Hugging Face files use "model.language_model." / "model.visual.".
    static func weightsAreMLX(_ weights: [String: MLXArray]) -> Bool {
        if let known = loadingFormatIsMLX { return known }
        let hasOriginalNames = weights.keys.contains { $0.hasPrefix("model.language_model") || $0.hasPrefix("model.visual") }
        let hasConvertedNames = weights.keys.contains { $0.hasPrefix("language_model.model.") || $0.hasPrefix("vision_tower.") }
        return hasConvertedNames && !hasOriginalNames
    }
}
