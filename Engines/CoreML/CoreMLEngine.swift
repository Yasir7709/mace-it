import Foundation
import CoreGraphics

/// Core ML engine — placeholder for Phase 2.
/// Phase 2 will use apple/ml-stable-diffusion's StableDiffusionPipeline with
/// .cpuAndNeuralEngine compute units, reduceMemory = true, and img2img via
/// startingImage + strength. Until then it reports a friendly message.
final class CoreMLEngine: ImageGenerationEngine, @unchecked Sendable {
    let kind: EngineKind = .coreML
    private(set) var isLoaded: Bool = false

    func load(model: EngineModelDescriptor?) async throws {
        throw EngineError.notAvailableYet("Core ML generation arrives in Phase 2.")
    }

    func unload() {
        isLoaded = false
    }

    func generate(_ request: GenerationRequest) -> AsyncStream<GenerationEvent> {
        return AsyncStream<GenerationEvent> { continuation in
            continuation.yield(.failed("Core ML generation arrives in Phase 2."))
            continuation.finish()
        }
    }

    func cancel() {}
}
