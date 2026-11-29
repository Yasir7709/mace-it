import Foundation

/// Picks the engine for a model.
/// - Core ML models → CoreMLEngine (Phase 2).
/// - MLX models (converted single-file .safetensors) → MLXEngine (Phase 3).
/// - Preview (no model selected) → FakeEngine, kept as a fallback for testing.
enum EngineFactory {
    static func makeEngine(for kind: EngineKind) -> ImageGenerationEngine {
        switch kind {
        case .coreML: return CoreMLEngine()
        case .mlx: return MLXEngine()
        case .preview: return FakeEngine()
        }
    }

    /// True when the engine really runs the model (not the placeholder painter).
    static func isReal(_ kind: EngineKind) -> Bool {
        return kind != .preview
    }
}
