import Foundation
import MLX
import MLXNN

// Stable Diffusion 1.5 UNet for MLX (NHWC). Structure follows the diffusers /
// mlx-swift-examples layout, adapted to SD 1.5: 8 heads everywhere, cross-attention
// width 768, channels 320/640/1280/1280, attention in the first three down blocks
// and the last three up blocks. The converter renames the original single-file
// (LDM) weights to these parameter names.

final class TimestepEmbedding: Module {
    @ModuleInfo(key: "linear_1") var linear1: Linear
    @ModuleInfo(key: "linear_2") var linear2: Linear

    init(inChannels: Int, dims: Int) {
        self._linear1.wrappedValue = Linear(inChannels, dims)
        self._linear2.wrappedValue = Linear(dims, dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        return linear2(SDOps.silu(linear1(x)))
    }
}

final class UNetResnetBlock: Module {
    @ModuleInfo(key: "norm1") var norm1: GroupNorm
    @ModuleInfo(key: "conv1") var conv1: Conv2d
    @ModuleInfo(key: "time_emb_proj") var timeEmbProj: Linear
    @ModuleInfo(key: "norm2") var norm2: GroupNorm
    @ModuleInfo(key: "conv2") var conv2: Conv2d
    @ModuleInfo(key: "conv_shortcut") var convShortcut: Conv2d?

    init(inChannels: Int, outChannels: Int) {
        self._norm1.wrappedValue = GroupNorm(groupCount: SD15.unetGroups, dimensions: inChannels, eps: 1e-5, pytorchCompatible: true)
        self._conv1.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: outChannels, kernelSize: 3, stride: 1, padding: 1)
        self._timeEmbProj.wrappedValue = Linear(SD15.timeEmbedDim, outChannels)
        self._norm2.wrappedValue = GroupNorm(groupCount: SD15.unetGroups, dimensions: outChannels, eps: 1e-5, pytorchCompatible: true)
        self._conv2.wrappedValue = Conv2d(inputChannels: outChannels, outputChannels: outChannels, kernelSize: 3, stride: 1, padding: 1)
        if inChannels != outChannels {
            self._convShortcut.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: outChannels, kernelSize: 1, stride: 1, padding: 0)
        } else {
            self._convShortcut.wrappedValue = nil
        }
        super.init()
    }

    /// x: [B,H,W,C], temb: [B, 1280]
    func callAsFunction(_ x: MLXArray, temb: MLXArray) -> MLXArray {
        var h = conv1(SDOps.silu(norm1(x)))
        let t = timeEmbProj(SDOps.silu(temb))                 // [B, C]
        h = h + expandedDimensions(t, axes: [1, 2])           // [B,1,1,C]
        h = conv2(SDOps.silu(norm2(h)))
        let skip = convShortcut.map { $0(x) } ?? x
        return skip + h
    }
}

final class CrossAttention: Module {
    @ModuleInfo(key: "to_q") var toQ: Linear
    @ModuleInfo(key: "to_k") var toK: Linear
    @ModuleInfo(key: "to_v") var toV: Linear
    @ModuleInfo(key: "to_out") var toOut: Linear
    let heads: Int

    init(queryDims: Int, contextDims: Int, heads: Int) {
        self.heads = heads
        self._toQ.wrappedValue = Linear(queryDims, queryDims, bias: false)
        self._toK.wrappedValue = Linear(contextDims, queryDims, bias: false)
        self._toV.wrappedValue = Linear(contextDims, queryDims, bias: false)
        self._toOut.wrappedValue = Linear(queryDims, queryDims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, context: MLXArray? = nil) -> MLXArray {
        let ctx = context ?? x
        let out = SDOps.attention(q: toQ(x), k: toK(ctx), v: toV(ctx), heads: heads)
        return toOut(out)
    }
}

/// GEGLU feed-forward: Linear(C → 8C) split into value/gate, value * gelu(gate), Linear(4C → C).
final class FeedForward: Module {
    @ModuleInfo(key: "geglu") var geglu: Linear
    @ModuleInfo(key: "out") var out: Linear

    init(dims: Int) {
        self._geglu.wrappedValue = Linear(dims, dims * 4 * 2)
        self._out.wrappedValue = Linear(dims * 4, dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let parts = split(geglu(x), parts: 2, axis: -1)
        return out(parts[0] * MLXNN.gelu(parts[1]))
    }
}

final class BasicTransformerBlock: Module {
    @ModuleInfo(key: "norm1") var norm1: LayerNorm
    @ModuleInfo(key: "attn1") var attn1: CrossAttention
    @ModuleInfo(key: "norm2") var norm2: LayerNorm
    @ModuleInfo(key: "attn2") var attn2: CrossAttention
    @ModuleInfo(key: "norm3") var norm3: LayerNorm
    @ModuleInfo(key: "ff") var ff: FeedForward

    init(dims: Int, heads: Int) {
        self._norm1.wrappedValue = LayerNorm(dimensions: dims)
        self._attn1.wrappedValue = CrossAttention(queryDims: dims, contextDims: dims, heads: heads)
        self._norm2.wrappedValue = LayerNorm(dimensions: dims)
        self._attn2.wrappedValue = CrossAttention(queryDims: dims, contextDims: SD15.crossAttentionDim, heads: heads)
        self._norm3.wrappedValue = LayerNorm(dimensions: dims)
        self._ff.wrappedValue = FeedForward(dims: dims)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, context: MLXArray) -> MLXArray {
        var h = x + attn1(norm1(x))
        h = h + attn2(norm2(h), context: context)
        h = h + ff(norm3(h))
        return h
    }
}

/// SpatialTransformer: GroupNorm → proj_in → transformer block → proj_out, plus residual.
/// SD 1.5 stores proj_in/proj_out as 1×1 convolutions; the converter turns them into Linear.
final class Transformer2D: Module {
    @ModuleInfo(key: "norm") var norm: GroupNorm
    @ModuleInfo(key: "proj_in") var projIn: Linear
    @ModuleInfo(key: "transformer_blocks") var blocks: [BasicTransformerBlock]
    @ModuleInfo(key: "proj_out") var projOut: Linear

    init(channels: Int) {
        self._norm.wrappedValue = GroupNorm(groupCount: SD15.unetGroups, dimensions: channels, eps: 1e-6, pytorchCompatible: true)
        self._projIn.wrappedValue = Linear(channels, channels)
        self._blocks.wrappedValue = [BasicTransformerBlock(dims: channels, heads: SD15.attentionHeads)]
        self._projOut.wrappedValue = Linear(channels, channels)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, context: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), w = x.dim(2), c = x.dim(3)
        var y = norm(x).reshaped([b, h * w, c])
        y = projIn(y)
        for block in blocks {
            y = block(y, context: context)
        }
        y = projOut(y)
        return x + y.reshaped([b, h, w, c])
    }
}

final class Downsample2D: Module {
    @ModuleInfo(key: "conv") var conv: Conv2d

    init(channels: Int) {
        self._conv.wrappedValue = Conv2d(inputChannels: channels, outputChannels: channels, kernelSize: 3, stride: 2, padding: 1)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray { conv(x) }
}

final class Upsample2D: Module {
    @ModuleInfo(key: "conv") var conv: Conv2d

    init(channels: Int) {
        self._conv.wrappedValue = Conv2d(inputChannels: channels, outputChannels: channels, kernelSize: 3, stride: 1, padding: 1)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray { conv(SDOps.upsample2x(x)) }
}

final class UNetDownBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [UNetResnetBlock]
    @ModuleInfo(key: "attentions") var attentions: [Transformer2D]
    @ModuleInfo(key: "downsample") var downsample: Downsample2D?

    init(inChannels: Int, outChannels: Int, hasAttention: Bool, hasDownsample: Bool) {
        self._resnets.wrappedValue = (0..<SD15.layersPerBlock).map { i in
            UNetResnetBlock(inChannels: i == 0 ? inChannels : outChannels, outChannels: outChannels)
        }
        self._attentions.wrappedValue = hasAttention
            ? (0..<SD15.layersPerBlock).map { _ in Transformer2D(channels: outChannels) }
            : []
        self._downsample.wrappedValue = hasDownsample ? Downsample2D(channels: outChannels) : nil
        super.init()
    }
}

final class UNetUpBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [UNetResnetBlock]
    @ModuleInfo(key: "attentions") var attentions: [Transformer2D]
    @ModuleInfo(key: "upsample") var upsample: Upsample2D?

    init(inputs: [Int], outChannels: Int, hasAttention: Bool, hasUpsample: Bool) {
        self._resnets.wrappedValue = inputs.map { UNetResnetBlock(inChannels: $0, outChannels: outChannels) }
        self._attentions.wrappedValue = hasAttention ? inputs.map { _ in Transformer2D(channels: outChannels) } : []
        self._upsample.wrappedValue = hasUpsample ? Upsample2D(channels: outChannels) : nil
        super.init()
    }
}

final class UNetMidBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [UNetResnetBlock]
    @ModuleInfo(key: "attentions") var attentions: [Transformer2D]

    init(channels: Int) {
        self._resnets.wrappedValue = [UNetResnetBlock(inChannels: channels, outChannels: channels),
                                      UNetResnetBlock(inChannels: channels, outChannels: channels)]
        self._attentions.wrappedValue = [Transformer2D(channels: channels)]
        super.init()
    }
}

final class SD15UNet: Module {
    @ModuleInfo(key: "conv_in") var convIn: Conv2d
    @ModuleInfo(key: "time_embedding") var timeEmbedding: TimestepEmbedding
    @ModuleInfo(key: "down_blocks") var downBlocks: [UNetDownBlock]
    @ModuleInfo(key: "mid_block") var midBlock: UNetMidBlock
    @ModuleInfo(key: "up_blocks") var upBlocks: [UNetUpBlock]
    @ModuleInfo(key: "conv_norm_out") var convNormOut: GroupNorm
    @ModuleInfo(key: "conv_out") var convOut: Conv2d

    /// Input channels: 4 for normal models, 9 for inpainting models
    /// (latents + mask + masked-image latents).
    let inChannels: Int

    convenience override init() {
        self.init(inChannels: SD15.latentChannels)
    }

    init(inChannels: Int) {
        self.inChannels = inChannels
        let ch = SD15.blockChannels
        self._convIn.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: ch[0], kernelSize: 3, stride: 1, padding: 1)
        self._timeEmbedding.wrappedValue = TimestepEmbedding(inChannels: ch[0], dims: SD15.timeEmbedDim)

        var downs: [UNetDownBlock] = []
        var previous = ch[0]
        for i in 0..<ch.count {
            let last = i == ch.count - 1
            downs.append(UNetDownBlock(inChannels: previous, outChannels: ch[i], hasAttention: !last, hasDownsample: !last))
            previous = ch[i]
        }
        self._downBlocks.wrappedValue = downs
        self._midBlock.wrappedValue = UNetMidBlock(channels: ch[ch.count - 1])

        // Up blocks (same channel arithmetic as diffusers' UNet2DConditionModel).
        let reversed = Array(ch.reversed())               // 1280, 1280, 640, 320
        var ups: [UNetUpBlock] = []
        var outputChannel = reversed[0]
        for i in 0..<reversed.count {
            let prevOutput = outputChannel
            outputChannel = reversed[i]
            let inputChannel = reversed[min(i + 1, reversed.count - 1)]
            var inputs: [Int] = []
            for j in 0...SD15.layersPerBlock {
                let skip = (j == SD15.layersPerBlock) ? inputChannel : outputChannel
                let resIn = (j == 0) ? prevOutput : outputChannel
                inputs.append(resIn + skip)
            }
            let last = i == reversed.count - 1
            ups.append(UNetUpBlock(inputs: inputs, outChannels: outputChannel, hasAttention: i > 0, hasUpsample: !last))
        }
        self._upBlocks.wrappedValue = ups
        self._convNormOut.wrappedValue = GroupNorm(groupCount: SD15.unetGroups, dimensions: ch[0], eps: 1e-5, pytorchCompatible: true)
        self._convOut.wrappedValue = Conv2d(inputChannels: ch[0], outputChannels: SD15.latentChannels, kernelSize: 3, stride: 1, padding: 1)
        super.init()
    }

    /// Sinusoidal timestep features (cos first, as in SD / flip_sin_to_cos).
    static func timestepFeatures(_ t: Double, batch: Int, dims: Int = 320) -> MLXArray {
        let half = dims / 2
        var row = [Float](repeating: 0, count: dims)
        for i in 0..<half {
            let freq = exp(-log(10000.0) * Double(i) / Double(half))
            let arg = t * freq
            row[i] = Float(cos(arg))
            row[half + i] = Float(sin(arg))
        }
        var all: [Float] = []
        all.reserveCapacity(dims * batch)
        for _ in 0..<batch { all.append(contentsOf: row) }
        return MLXArray(all, [batch, dims])
    }

    /// x: [B,h,w,4] latents, t: timestep (0…999, may be fractional), context: [B,77,768].
    func callAsFunction(_ x: MLXArray, timestep t: Double, context: MLXArray) -> MLXArray {
        let batch = x.dim(0)
        let temb = timeEmbedding(SD15UNet.timestepFeatures(t, batch: batch).asType(x.dtype))

        var h = convIn(x)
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
                let skip = skips.removeLast()
                h = concatenated([h, skip], axis: -1)
                h = resnet(h, temb: temb)
                if i < block.attentions.count {
                    h = block.attentions[i](h, context: context)
                }
            }
            if let up = block.upsample {
                h = up(h)
            }
        }

        h = convOut(SDOps.silu(convNormOut(h)))
        return h
    }
}
