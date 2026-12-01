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
