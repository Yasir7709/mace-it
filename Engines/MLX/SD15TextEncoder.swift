import Foundation
import MLX
import MLXNN

/// CLIP ViT-L/14 text encoder used by SD 1.5 (768 wide, 12 layers, 12 heads,
/// quick_gelu, 77 tokens). Parameter names match the converted file:
///   embeddings.token_embedding.weight, encoder.layers.N.self_attn.q_proj.weight, …
final class CLIPAttention: Module {
    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "out_proj") var outProj: Linear
    let heads: Int

    init(dims: Int, heads: Int) {
        self.heads = heads
        self._qProj.wrappedValue = Linear(dims, dims)
        self._kProj.wrappedValue = Linear(dims, dims)
        self._vProj.wrappedValue = Linear(dims, dims)
        self._outProj.wrappedValue = Linear(dims, dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, mask: MLXArray) -> MLXArray {
        let out = SDOps.attention(q: qProj(x), k: kProj(x), v: vProj(x), heads: heads, mask: mask)
        return outProj(out)
    }
}

final class CLIPMLP: Module {
    @ModuleInfo(key: "fc1") var fc1: Linear
    @ModuleInfo(key: "fc2") var fc2: Linear

    init(dims: Int, hidden: Int) {
        self._fc1.wrappedValue = Linear(dims, hidden)
        self._fc2.wrappedValue = Linear(hidden, dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        return fc2(SDOps.quickGelu(fc1(x)))
    }
}

final class CLIPEncoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: CLIPAttention
    @ModuleInfo(key: "layer_norm1") var layerNorm1: LayerNorm
    @ModuleInfo(key: "mlp") var mlp: CLIPMLP
    @ModuleInfo(key: "layer_norm2") var layerNorm2: LayerNorm

    init(dims: Int, heads: Int, hidden: Int) {
        self._selfAttn.wrappedValue = CLIPAttention(dims: dims, heads: heads)
        self._layerNorm1.wrappedValue = LayerNorm(dimensions: dims)
        self._mlp.wrappedValue = CLIPMLP(dims: dims, hidden: hidden)
        self._layerNorm2.wrappedValue = LayerNorm(dimensions: dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, mask: MLXArray) -> MLXArray {
        var h = x + selfAttn(layerNorm1(x), mask: mask)
        h = h + mlp(layerNorm2(h))
        return h
    }
}

final class CLIPEmbeddings: Module {
    @ModuleInfo(key: "token_embedding") var tokenEmbedding: Embedding
    @ModuleInfo(key: "position_embedding") var positionEmbedding: Embedding

    override init() {
        self._tokenEmbedding.wrappedValue = Embedding(embeddingCount: SD15.vocabSize, dimensions: SD15.textHidden)
        self._positionEmbedding.wrappedValue = Embedding(embeddingCount: SD15.maxTokens, dimensions: SD15.textHidden)
        super.init()
    }
}

final class CLIPEncoder: Module {
    @ModuleInfo(key: "layers") var layers: [CLIPEncoderLayer]

    override init() {
        self._layers.wrappedValue = (0..<SD15.textLayers).map { _ in
            CLIPEncoderLayer(dims: SD15.textHidden, heads: SD15.textHeads, hidden: SD15.textMLP)
        }
        super.init()
    }
}

final class CLIPTextModel: Module {
    @ModuleInfo(key: "embeddings") var embeddings: CLIPEmbeddings
    @ModuleInfo(key: "encoder") var encoder: CLIPEncoder
    @ModuleInfo(key: "final_layer_norm") var finalLayerNorm: LayerNorm

    override init() {
        self._embeddings.wrappedValue = CLIPEmbeddings()
        self._encoder.wrappedValue = CLIPEncoder()
        self._finalLayerNorm.wrappedValue = LayerNorm(dimensions: SD15.textHidden)
        super.init()
    }

    /// ids: [B, 77] Int32. clipSkip 1 = last layer, 2 = the layer before it
    /// (then the final layer norm, like AUTOMATIC1111). Returns [B, 77, 768].
    func callAsFunction(_ ids: MLXArray, clipSkip: Int) -> MLXArray {
        let n = SD15.maxTokens
        let positions = MLXArray((0..<n).map { Int32($0) }, [1, n])
        var x = embeddings.tokenEmbedding(ids) + embeddings.positionEmbedding(positions)
        let mask = CLIPTextModel.causalMask(n).asType(x.dtype)
        let count = max(1, SD15.textLayers - (max(1, min(2, clipSkip)) - 1))
        for i in 0..<count {
            x = encoder.layers[i](x, mask: mask)
        }
        return finalLayerNorm(x)
    }

    /// Additive causal mask [77, 77]: 0 on/below the diagonal, large negative above.
    static func causalMask(_ n: Int) -> MLXArray {
        var values = [Float](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in (i + 1)..<max(i + 1, n) where j < n {
                values[i * n + j] = -1e4
            }
        }
        return MLXArray(values, [n, n])
    }
}
