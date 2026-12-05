import Foundation
import MLX
import MLXNN

// SDXL networks for MLX (NHWC), adapted from mlx-swift-examples' StableDiffusion
// (UNet.swift / Clip.swift, MIT licence, © 2024 Apple Inc.) and our SD 1.5 code.
// Every Linear layer is quantized (4 or 8 bit, groups of 64) and can carry LoRAs
// "on the fly" (an extra low-rank path), so switching LoRAs never reloads weights.

// MARK: - Quantized linear layer with live LoRAs

/// LoRAs attached to one layer: y += (x · A) · B, with A = downᵀ and B = upᵀ × scale.
final class LoRAHolder {
    struct Path {
        let a: MLXArray   // [in, rank]
        let b: MLXArray   // [rank, out], already multiplied by weight × alpha / rank
    }
    var paths: [Path] = []
}

final class LoRAQuantizedLinear: QuantizedLinear {
    /// Not an MLXArray or Module, so MLX's parameter tree ignores it.
    let lora = LoRAHolder()

    /// Placeholder arrays of the right shapes (never computed); the real weights are
    /// loaded over them from the converted file.
    init(_ inDims: Int, _ outDims: Int, bias: Bool = true, bits: Int) {
        let g = SDXL.groupSize
        super.init(weight: MLXArray.zeros([outDims, inDims * bits / 32], dtype: .uint32),
                   bias: bias ? MLXArray.zeros([outDims], dtype: .float16) : nil,
                   scales: MLXArray.zeros([outDims, inDims / g], dtype: .float16),
                   biases: MLXArray.zeros([outDims, inDims / g], dtype: .float16),
                   groupSize: g, bits: bits)
    }

    override func callAsFunction(_ x: MLXArray) -> MLXArray {
        var y = super.callAsFunction(x)
        for p in lora.paths {
            y = y + matmul(matmul(x, p.a), p.b)
        }
        return y
    }
}

// MARK: - UNet parts

final class XLTimestepEmbedding: Module {
    @ModuleInfo(key: "linear_1") var linear1: Linear
    @ModuleInfo(key: "linear_2") var linear2: Linear

    init(inChannels: Int, dims: Int, bits: Int) {
        self._linear1.wrappedValue = LoRAQuantizedLinear(inChannels, dims, bits: bits)
        self._linear2.wrappedValue = LoRAQuantizedLinear(dims, dims, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        linear2(SDOps.silu(linear1(x)))
    }
}

final class XLResnetBlock: Module {
    @ModuleInfo(key: "norm1") var norm1: GroupNorm
    @ModuleInfo(key: "conv1") var conv1: Conv2d
    @ModuleInfo(key: "time_emb_proj") var timeEmbProj: Linear
    @ModuleInfo(key: "norm2") var norm2: GroupNorm
    @ModuleInfo(key: "conv2") var conv2: Conv2d
    @ModuleInfo(key: "conv_shortcut") var convShortcut: Conv2d?

    init(inChannels: Int, outChannels: Int, bits: Int) {
        self._norm1.wrappedValue = GroupNorm(groupCount: 32, dimensions: inChannels, eps: 1e-5, pytorchCompatible: true)
        self._conv1.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: outChannels, kernelSize: 3, stride: 1, padding: 1)
        self._timeEmbProj.wrappedValue = LoRAQuantizedLinear(SDXL.timeEmbedDim, outChannels, bits: bits)
        self._norm2.wrappedValue = GroupNorm(groupCount: 32, dimensions: outChannels, eps: 1e-5, pytorchCompatible: true)
        self._conv2.wrappedValue = Conv2d(inputChannels: outChannels, outputChannels: outChannels, kernelSize: 3, stride: 1, padding: 1)
        self._convShortcut.wrappedValue = inChannels != outChannels
            ? Conv2d(inputChannels: inChannels, outputChannels: outChannels, kernelSize: 1, stride: 1, padding: 0)
            : nil
        super.init()
    }

    func callAsFunction(_ x: MLXArray, temb: MLXArray) -> MLXArray {
        var h = conv1(SDOps.silu(norm1(x)))
        h = h + expandedDimensions(timeEmbProj(SDOps.silu(temb)), axes: [1, 2])
        h = conv2(SDOps.silu(norm2(h)))
        return (convShortcut.map { $0(x) } ?? x) + h
    }
}

final class XLAttention: Module {
    @ModuleInfo(key: "to_q") var toQ: Linear
    @ModuleInfo(key: "to_k") var toK: Linear
    @ModuleInfo(key: "to_v") var toV: Linear
    @ModuleInfo(key: "to_out") var toOut: Linear
    let heads: Int

    init(queryDims: Int, contextDims: Int, heads: Int, bits: Int) {
        self.heads = heads
        self._toQ.wrappedValue = LoRAQuantizedLinear(queryDims, queryDims, bias: false, bits: bits)
        self._toK.wrappedValue = LoRAQuantizedLinear(contextDims, queryDims, bias: false, bits: bits)
        self._toV.wrappedValue = LoRAQuantizedLinear(contextDims, queryDims, bias: false, bits: bits)
        self._toOut.wrappedValue = LoRAQuantizedLinear(queryDims, queryDims, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, context: MLXArray? = nil) -> MLXArray {
        let ctx = context ?? x
        return toOut(SDOps.attention(q: toQ(x), k: toK(ctx), v: toV(ctx), heads: heads))
    }
}

final class XLFeedForward: Module {
    @ModuleInfo(key: "geglu") var geglu: Linear
    @ModuleInfo(key: "out") var out: Linear

    init(dims: Int, bits: Int) {
        self._geglu.wrappedValue = LoRAQuantizedLinear(dims, dims * 8, bits: bits)
        self._out.wrappedValue = LoRAQuantizedLinear(dims * 4, dims, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let parts = split(geglu(x), parts: 2, axis: -1)
        return out(parts[0] * MLXNN.gelu(parts[1]))
    }
}

final class XLTransformerBlock: Module {
    @ModuleInfo(key: "norm1") var norm1: LayerNorm
    @ModuleInfo(key: "attn1") var attn1: XLAttention
    @ModuleInfo(key: "norm2") var norm2: LayerNorm
    @ModuleInfo(key: "attn2") var attn2: XLAttention
    @ModuleInfo(key: "norm3") var norm3: LayerNorm
    @ModuleInfo(key: "ff") var ff: XLFeedForward

    init(dims: Int, heads: Int, bits: Int) {
        self._norm1.wrappedValue = LayerNorm(dimensions: dims)
        self._attn1.wrappedValue = XLAttention(queryDims: dims, contextDims: dims, heads: heads, bits: bits)
        self._norm2.wrappedValue = LayerNorm(dimensions: dims)
        self._attn2.wrappedValue = XLAttention(queryDims: dims, contextDims: SDXL.contextDim, heads: heads, bits: bits)
        self._norm3.wrappedValue = LayerNorm(dimensions: dims)
        self._ff.wrappedValue = XLFeedForward(dims: dims, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, context: MLXArray) -> MLXArray {
        var h = x + attn1(norm1(x))
        h = h + attn2(norm2(h), context: context)
        return h + ff(norm3(h))
    }
}

/// GroupNorm → Linear proj_in → N transformer blocks → Linear proj_out, plus residual.
final class XLTransformer2D: Module {
    @ModuleInfo(key: "norm") var norm: GroupNorm
    @ModuleInfo(key: "proj_in") var projIn: Linear
    @ModuleInfo(key: "transformer_blocks") var blocks: [XLTransformerBlock]
    @ModuleInfo(key: "proj_out") var projOut: Linear

    init(channels: Int, depth: Int, bits: Int) {
        self._norm.wrappedValue = GroupNorm(groupCount: 32, dimensions: channels, eps: 1e-6, pytorchCompatible: true)
        self._projIn.wrappedValue = LoRAQuantizedLinear(channels, channels, bits: bits)
        self._blocks.wrappedValue = (0..<depth).map { _ in
            XLTransformerBlock(dims: channels, heads: channels / SDXL.headDim, bits: bits)
        }
        self._projOut.wrappedValue = LoRAQuantizedLinear(channels, channels, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, context: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), w = x.dim(2), c = x.dim(3)
        var y = projIn(norm(x).reshaped([b, h * w, c]))
        for block in blocks {
            y = block(y, context: context)
        }
        y = projOut(y)
        return x + y.reshaped([b, h, w, c])
    }
}

final class XLDownBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [XLResnetBlock]
    @ModuleInfo(key: "attentions") var attentions: [XLTransformer2D]
    @ModuleInfo(key: "downsample") var downsample: Downsample2D?

    init(inChannels: Int, outChannels: Int, depth: Int, hasDownsample: Bool, bits: Int) {
        self._resnets.wrappedValue = (0..<SDXL.layersPerBlock).map { i in
            XLResnetBlock(inChannels: i == 0 ? inChannels : outChannels, outChannels: outChannels, bits: bits)
        }
        self._attentions.wrappedValue = depth > 0
            ? (0..<SDXL.layersPerBlock).map { _ in XLTransformer2D(channels: outChannels, depth: depth, bits: bits) }
            : []
        self._downsample.wrappedValue = hasDownsample ? Downsample2D(channels: outChannels) : nil
        super.init()
    }
}

final class XLUpBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [XLResnetBlock]
    @ModuleInfo(key: "attentions") var attentions: [XLTransformer2D]
    @ModuleInfo(key: "upsample") var upsample: Upsample2D?

    init(inputs: [Int], outChannels: Int, depth: Int, hasUpsample: Bool, bits: Int) {
        self._resnets.wrappedValue = inputs.map { XLResnetBlock(inChannels: $0, outChannels: outChannels, bits: bits) }
        self._attentions.wrappedValue = depth > 0
            ? inputs.map { _ in XLTransformer2D(channels: outChannels, depth: depth, bits: bits) }
            : []
        self._upsample.wrappedValue = hasUpsample ? Upsample2D(channels: outChannels) : nil
        super.init()
    }
}

final class XLMidBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [XLResnetBlock]
    @ModuleInfo(key: "attentions") var attentions: [XLTransformer2D]

    init(channels: Int, depth: Int, bits: Int) {
        self._resnets.wrappedValue = [XLResnetBlock(inChannels: channels, outChannels: channels, bits: bits),
                                      XLResnetBlock(inChannels: channels, outChannels: channels, bits: bits)]
        self._attentions.wrappedValue = [XLTransformer2D(channels: channels, depth: depth, bits: bits)]
        super.init()
    }
}

final class SDXLUNet: Module {
    @ModuleInfo(key: "conv_in") var convIn: Conv2d
    @ModuleInfo(key: "time_embedding") var timeEmbedding: XLTimestepEmbedding
    @ModuleInfo(key: "add_embedding") var addEmbedding: XLTimestepEmbedding
    @ModuleInfo(key: "down_blocks") var downBlocks: [XLDownBlock]
    @ModuleInfo(key: "mid_block") var midBlock: XLMidBlock
    @ModuleInfo(key: "up_blocks") var upBlocks: [XLUpBlock]
    @ModuleInfo(key: "conv_norm_out") var convNormOut: GroupNorm
    @ModuleInfo(key: "conv_out") var convOut: Conv2d

    let inChannels: Int
    let bits: Int
    /// Inpaint Pro: the inpaint head's output, added right after conv_in (Fooocus).
    let inpaint = InpaintFeatureHolder()

    init(inChannels: Int, bits: Int) {
        self.inChannels = inChannels
        self.bits = bits
        let ch = SDXL.blockChannels
        let depth = SDXL.transformerDepth
        self._convIn.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: ch[0], kernelSize: 3, stride: 1, padding: 1)
        self._timeEmbedding.wrappedValue = XLTimestepEmbedding(inChannels: ch[0], dims: SDXL.timeEmbedDim, bits: bits)
        self._addEmbedding.wrappedValue = XLTimestepEmbedding(inChannels: SDXL.addEmbedInput, dims: SDXL.timeEmbedDim, bits: bits)

        var downs: [XLDownBlock] = []
        var previous = ch[0]
        for i in 0..<ch.count {
            let last = i == ch.count - 1
            downs.append(XLDownBlock(inChannels: previous, outChannels: ch[i], depth: depth[i], hasDownsample: !last, bits: bits))
            previous = ch[i]
        }
        self._downBlocks.wrappedValue = downs
        self._midBlock.wrappedValue = XLMidBlock(channels: ch[ch.count - 1], depth: depth[depth.count - 1], bits: bits)

        // Up blocks: same channel arithmetic as diffusers' UNet2DConditionModel.
        let reversed = Array(ch.reversed())                 // 1280, 640, 320
        let reversedDepth = Array(depth.reversed())         // 10, 2, 0
        var ups: [XLUpBlock] = []
        var outputChannel = reversed[0]
        for i in 0..<reversed.count {
            let prevOutput = outputChannel
            outputChannel = reversed[i]
            let inputChannel = reversed[min(i + 1, reversed.count - 1)]
            var inputs: [Int] = []
            for j in 0...SDXL.layersPerBlock {
                let skip = (j == SDXL.layersPerBlock) ? inputChannel : outputChannel
                let resIn = (j == 0) ? prevOutput : outputChannel
                inputs.append(resIn + skip)
            }
            let last = i == reversed.count - 1
            ups.append(XLUpBlock(inputs: inputs, outChannels: outputChannel, depth: reversedDepth[i],
                                 hasUpsample: !last, bits: bits))
        }
        self._upBlocks.wrappedValue = ups
        self._convNormOut.wrappedValue = GroupNorm(groupCount: 32, dimensions: ch[0], eps: 1e-5, pytorchCompatible: true)
        self._convOut.wrappedValue = Conv2d(inputChannels: ch[0], outputChannels: SDXL.latentChannels, kernelSize: 3, stride: 1, padding: 1)
        super.init()
    }

    /// The extra SDXL conditioning: pooled text [B, 1280] + size ids
    /// (original h, w, crop top, left, target h, w) → [B, 1280]. Independent of the
    /// timestep, so it's computed once per image.
    func addedEmbedding(pooled: MLXArray, width: Int, height: Int) -> MLXArray {
        let batch = pooled.dim(0)
        let ids = [height, width, 0, 0, height, width]
        let feats = ids.map { SD15UNet.timestepFeatures(Double($0), batch: batch, dims: SDXL.timeIdDim) }
        let timeFeatures = concatenated(feats, axis: -1).asType(pooled.dtype)   // [B, 1536]
        return addEmbedding(concatenated([pooled, timeFeatures], axis: -1))
    }

    /// x: [B,h,w,C] latents, t: timestep, context: [B, 77·n, 2048], added: [B, 1280].
    func callAsFunction(_ x: MLXArray, timestep t: Double, context: MLXArray, added: MLXArray) -> MLXArray {
        let batch = x.dim(0)
        let temb = timeEmbedding(SD15UNet.timestepFeatures(t, batch: batch).asType(x.dtype)) + added.asType(x.dtype)

        var h = convIn(x)
        if let f = inpaint.feature { h = h + f.asType(h.dtype) }
        var skips: [MLXArray] = [h]
        for block in downBlocks {
            for (i, resnet) in block.resnets.enumerated() {
                h = resnet(h, temb: temb)
                if i < block.attentions.count {
                    h = block.attentions[i](h, context: context)
                }
                skips.append(h)
            }
            if let down = block.downsample {
                h = down(h)
                skips.append(h)
            }
        }

        h = midBlock.resnets[0](h, temb: temb)
        h = midBlock.attentions[0](h, context: context)
        h = midBlock.resnets[1](h, temb: temb)

        for block in upBlocks {
            for (i, resnet) in block.resnets.enumerated() {
                h = concatenated([h, skips.removeLast()], axis: -1)
                h = resnet(h, temb: temb)
                if i < block.attentions.count {
                    h = block.attentions[i](h, context: context)
                }
            }
            if let up = block.upsample {
                h = up(h)
            }
        }
        return convOut(SDOps.silu(convNormOut(h)))
    }

    /// Every LoRA-capable layer by its parameter path (e.g. "down_blocks.1.attentions.0.proj_in").
    func loraLayers() -> [String: LoRAQuantizedLinear] {
        var result: [String: LoRAQuantizedLinear] = [:]
        for (path, module) in namedModules() {
            if let l = module as? LoRAQuantizedLinear { result[path] = l }
        }
        return result
    }
}

// MARK: - Text encoders

final class XLCLIPAttention: Module {
    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "out_proj") var outProj: Linear
    let heads: Int

    init(dims: Int, heads: Int, bits: Int) {
        self.heads = heads
        self._qProj.wrappedValue = LoRAQuantizedLinear(dims, dims, bits: bits)
        self._kProj.wrappedValue = LoRAQuantizedLinear(dims, dims, bits: bits)
        self._vProj.wrappedValue = LoRAQuantizedLinear(dims, dims, bits: bits)
        self._outProj.wrappedValue = LoRAQuantizedLinear(dims, dims, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, mask: MLXArray) -> MLXArray {
        outProj(SDOps.attention(q: qProj(x), k: kProj(x), v: vProj(x), heads: heads, mask: mask))
    }
}

final class XLCLIPMLP: Module {
    @ModuleInfo(key: "fc1") var fc1: Linear
    @ModuleInfo(key: "fc2") var fc2: Linear
    let exactGelu: Bool

    init(dims: Int, hidden: Int, exactGelu: Bool, bits: Int) {
        self.exactGelu = exactGelu
        self._fc1.wrappedValue = LoRAQuantizedLinear(dims, hidden, bits: bits)
        self._fc2.wrappedValue = LoRAQuantizedLinear(hidden, dims, bits: bits)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let h = fc1(x)
        return fc2(exactGelu ? MLXNN.gelu(h) : SDOps.quickGelu(h))
    }
}

final class XLCLIPLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: XLCLIPAttention
    @ModuleInfo(key: "layer_norm1") var layerNorm1: LayerNorm
    @ModuleInfo(key: "mlp") var mlp: XLCLIPMLP
    @ModuleInfo(key: "layer_norm2") var layerNorm2: LayerNorm

    init(dims: Int, heads: Int, hidden: Int, exactGelu: Bool, bits: Int) {
        self._selfAttn.wrappedValue = XLCLIPAttention(dims: dims, heads: heads, bits: bits)
        self._layerNorm1.wrappedValue = LayerNorm(dimensions: dims)
        self._mlp.wrappedValue = XLCLIPMLP(dims: dims, hidden: hidden, exactGelu: exactGelu, bits: bits)
        self._layerNorm2.wrappedValue = LayerNorm(dimensions: dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, mask: MLXArray) -> MLXArray {
        let h = x + selfAttn(layerNorm1(x), mask: mask)
        return h + mlp(layerNorm2(h))
    }
}

final class XLCLIPEmbeddings: Module {
    @ModuleInfo(key: "token_embedding") var tokenEmbedding: Embedding
    @ModuleInfo(key: "position_embedding") var positionEmbedding: Embedding

    init(dims: Int) {
        self._tokenEmbedding.wrappedValue = Embedding(embeddingCount: SD15.vocabSize, dimensions: dims)
        self._positionEmbedding.wrappedValue = Embedding(embeddingCount: SD15.maxTokens, dimensions: dims)
        super.init()
    }
}

final class XLCLIPEncoder: Module {
    @ModuleInfo(key: "layers") var layers: [XLCLIPLayer]

    init(dims: Int, layers: Int, heads: Int, hidden: Int, exactGelu: Bool, bits: Int) {
        self._layers.wrappedValue = (0..<layers).map { _ in
            XLCLIPLayer(dims: dims, heads: heads, hidden: hidden, exactGelu: exactGelu, bits: bits)
        }
        super.init()
    }
}

/// CLIP text model. First encoder = CLIP ViT-L (768), second = OpenCLIP bigG (1280).
/// The second encoder's text projection is kept outside the module (see SDXLText).
final class XLCLIPTextModel: Module {
    @ModuleInfo(key: "embeddings") var embeddings: XLCLIPEmbeddings
    @ModuleInfo(key: "encoder") var encoder: XLCLIPEncoder
    @ModuleInfo(key: "final_layer_norm") var finalLayerNorm: LayerNorm
    let layerCount: Int

    init(second: Bool, bits: Int) {
        let dims = second ? SDXL.te2Hidden : SDXL.te1Hidden
        layerCount = second ? SDXL.te2Layers : SDXL.te1Layers
        self._embeddings.wrappedValue = XLCLIPEmbeddings(dims: dims)
        self._encoder.wrappedValue = XLCLIPEncoder(dims: dims, layers: layerCount,
                                                   heads: second ? SDXL.te2Heads : SDXL.te1Heads,
                                                   hidden: second ? SDXL.te2MLP : SDXL.te1MLP,
                                                   exactGelu: second, bits: bits)
        self._finalLayerNorm.wrappedValue = LayerNorm(dimensions: dims)
        super.init()
    }

    /// ids [B, 77]. Returns the hidden state after `layerCount - skip` layers (SDXL uses
    /// the second-to-last layer, without the final norm) and, when asked, the final
    /// normed output of all layers (for the pooled embedding).
    func callAsFunction(_ ids: MLXArray, skip: Int, wantFinal: Bool) -> (hidden: MLXArray, final: MLXArray?) {
        let n = SD15.maxTokens
        let positions = MLXArray((0..<n).map { Int32($0) }, [1, n])
        var x = embeddings.tokenEmbedding(ids) + embeddings.positionEmbedding(positions)
        let mask = CLIPTextModel.causalMask(n).asType(x.dtype)
        let stopAt = max(1, layerCount - max(1, skip))
        var hidden: MLXArray? = nil
        let runLayers = wantFinal ? layerCount : stopAt
        for i in 0..<runLayers {
            x = encoder.layers[i](x, mask: mask)
            if i + 1 == stopAt { hidden = x }
        }
        return (hidden ?? x, wantFinal ? finalLayerNorm(x) : nil)
    }

    func loraLayers() -> [String: LoRAQuantizedLinear] {
        var result: [String: LoRAQuantizedLinear] = [:]
        for (path, module) in namedModules() {
            if let l = module as? LoRAQuantizedLinear { result[path] = l }
        }
        return result
    }
}
