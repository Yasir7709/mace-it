import Foundation
import CoreGraphics

/// MLX Swift engine — placeholder for Phase 3.
/// Phase 3 will use ml-explore/mlx-swift plus the StableDiffusion code from
/// mlx-swift-examples, with a key-mapping layer for single-file SD 1.5
/// checkpoints (model.diffusion_model.*, cond_stage_model.*, first_stage_model.*).
/// Phase 4 adds LoRA merging at load time.
final class MLXEngine: ImageGenerationEngine, @unchecked Sendable {
    let kind: EngineKind = .mlx
    private(set) var isLoaded: Bool = false

    func load(model: EngineModelDescriptor?) async throws {
        throw EngineError.notAvailableYet("MLX generation arrives in Phase 3.")
    }

    func unload() {
        isLoaded = false
    }

    func generate(_ request: GenerationRequest) -> AsyncStream<GenerationEvent> {
        return AsyncStream<GenerationEvent> { continuation in
            continuation.yield(.failed("MLX generation arrives in Phase 3."))
            continuation.finish()
        }
    }

    func cancel() {}
}
