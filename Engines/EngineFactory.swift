import Foundation

/// Picks the engine for a model.
/// Phase 1: every model is previewed with the FakeEngine so the UI can be tested.
/// Phase 2/3 will return CoreMLEngine / MLXEngine here instead.
enum EngineFactory {
    static let usesRealEngines = false

    static func makeEngine(for kind: EngineKind) -> ImageGenerationEngine {
        if !usesRealEngines {
            return FakeEngine()
        }
        switch kind {
        case .coreML: return CoreMLEngine()
        case .mlx: return MLXEngine()
        case .preview: return FakeEngine()
        }
    }
}
