import Foundation
import MLX
import MLXNN

// Standard Stable Diffusion VAE (scaling factor 0.18215), NHWC.
// Channels 128/256/512/512, two resnets per encoder level, three per decoder level,
// one single-head attention in each mid block.

final class VAEResnetBlock: Module {
    @ModuleInfo(key: "norm1") var norm1: GroupNorm
    @ModuleInfo(key: "conv1") var conv1: Conv2d
    @ModuleInfo(key: "norm2") var norm2: GroupNorm
    @ModuleInfo(key: "conv2") var conv2: Conv2d
    @ModuleInfo(key: "conv_shortcut") var convShortcut: Conv2d?

    init(inChannels: Int, outChannels: Int) {
        self._norm1.wrappedValue = GroupNorm(groupCount: 32, dimensions: inChannels, eps: 1e-6, pytorchCompatible: true)
        self._conv1.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: outChannels, kernelSize: 3, stride: 1, padding: 1)
        self._norm2.wrappedValue = GroupNorm(groupCount: 32, dimensions: outChannels, eps: 1e-6, pytorchCompatible: true)
        self._conv2.wrappedValue = Conv2d(inputChannels: outChannels, outputChannels: outChannels, kernelSize: 3, stride: 1, padding: 1)
        if inChannels != outChannels {
            self._convShortcut.wrappedValue = Conv2d(inputChannels: inChannels, outputChannels: outChannels, kernelSize: 1, stride: 1, padding: 0)
        } else {
            self._convShortcut.wrappedValue = nil
        }
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var h = conv1(SDOps.silu(norm1(x)))
        h = conv2(SDOps.silu(norm2(h)))
        let skip = convShortcut.map { $0(x) } ?? x
        return skip + h
    }
}

/// Single-head self-attention over all pixels. The original file stores q/k/v/proj_out
/// as 1×1 convolutions; the converter reshapes them to Linear weights.
final class VAEAttention: Module {
    @ModuleInfo(key: "group_norm") var groupNorm: GroupNorm
    @ModuleInfo(key: "query") var query: Linear
    @ModuleInfo(key: "key") var key: Linear
    @ModuleInfo(key: "value") var value: Linear
    @ModuleInfo(key: "proj_attn") var projAttn: Linear

    init(channels: Int) {
        self._groupNorm.wrappedValue = GroupNorm(groupCount: 32, dimensions: channels, eps: 1e-6, pytorchCompatible: true)
        self._query.wrappedValue = Linear(channels, channels)
        self._key.wrappedValue = Linear(channels, channels)
        self._value.wrappedValue = Linear(channels, channels)
        self._projAttn.wrappedValue = Linear(channels, channels)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), w = x.dim(2), c = x.dim(3)
        let y = groupNorm(x).reshaped([b, h * w, c])
        let out = SDOps.attention(q: query(y), k: key(y), v: value(y), heads: 1)
        return x + projAttn(out).reshaped([b, h, w, c])
    }
}

final class VAEMidBlock: Module {
    @ModuleInfo(key: "resnets") var resnets: [VAEResnetBlock]
    @ModuleInfo(key: "attention") var attention: VAEAttention

    init(channels: Int) {
        self._resnets.wrappedValue = [VAEResnetBlock(inChannels: channels, outChannels: channels),
                                      VAEResnetBlock(inChannels: channels, outChannels: channels)]
        self._attention.wrappedValue = VAEAttention(channels: channels)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        return resnets[1](attention(resnets[0](x)))
    }
}

final class VAEEncoderDown: Module {
    @ModuleInfo(key: "resnets") var resnets: [VAEResnetBlock]
    @ModuleInfo(key: "downsample") var downsample: Downsample2DPadded?

    init(inChannels: Int, outChannels: Int, hasDownsample: Bool) {
        self._resnets.wrappedValue = (0..<SD15.vaeLayersPerBlock).map { i in
            VAEResnetBlock(inChannels: i == 0 ? inChannels : outChannels, outChannels: outChannels)
        }
        self._downsample.wrappedValue = hasDownsample ? Downsample2DPadded(channels: outChannels) : nil
        super.init()
    }
}

/// VAE encoder downsampling: pad right/bottom by one, then 3×3 conv with stride 2.
final class Downsample2DPadded: Module {
    @ModuleInfo(key: "conv") var conv: Conv2d

    init(channels: Int) {
        self._conv.wrappedValue = Conv2d(inputChannels: channels, outputChannels: channels, kernelSize: 3, stride: 2, padding: 0)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        return conv(SDOps.padBottomRight(x))
    }
}

final class VAEDecoderUp: Module {
    @ModuleInfo(key: "resnets") var resnets: [VAEResnetBlock]
    @ModuleInfo(key: "upsample") var upsample: Upsample2D?

    init(inChannels: Int, outChannels: Int, hasUpsample: Bool) {
        self._resnets.wrappedValue = (0...SD15.vaeLayersPerBlock).map { i in
            VAEResnetBlock(inChannels: i == 0 ? inChannels : outChannels, outChannels: outChannels)
        }
        self._upsample.wrappedValue = hasUpsample ? Upsample2D(channels: outChannels) : nil
        super.init()
    }
}

final class VAEEncoder: Module {
    @ModuleInfo(key: "conv_in") var convIn: Conv2d
    @ModuleInfo(key: "down_blocks") var downBlocks: [VAEEncoderDown]
    @ModuleInfo(key: "mid_block") var midBlock: VAEMidBlock
    @ModuleInfo(key: "conv_norm_out") var convNormOut: GroupNorm
    @ModuleInfo(key: "conv_out") var convOut: Conv2d

    override init() {
        let ch = SD15.vaeBlockChannels
        self._convIn.wrappedValue = Conv2d(inputChannels: 3, outputChannels: ch[0], kernelSize: 3, stride: 1, padding: 1)
        var blocks: [VAEEncoderDown] = []
        var previous = ch[0]
        for i in 0..<ch.count {
            blocks.append(VAEEncoderDown(inChannels: previous, outChannels: ch[i], hasDownsample: i < ch.count - 1))
            previous = ch[i]
        }
        self._downBlocks.wrappedValue = blocks
        self._midBlock.wrappedValue = VAEMidBlock(channels: ch[ch.count - 1])
        self._convNormOut.wrappedValue = GroupNorm(groupCount: 32, dimensions: ch[ch.count - 1], eps: 1e-6, pytorchCompatible: true)
        self._convOut.wrappedValue = Conv2d(inputChannels: ch[ch.count - 1], outputChannels: 2 * SD15.latentChannels, kernelSize: 3, stride: 1, padding: 1)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var h = convIn(x)
        for block in downBlocks {
            for resnet in block.resnets { h = resnet(h) }
            if let down = block.downsample { h = down(h) }
        }
        h = midBlock(h)
        return convOut(SDOps.silu(convNormOut(h)))
    }
}

final class VAEDecoder: Module {
    @ModuleInfo(key: "conv_in") var convIn: Conv2d
    @ModuleInfo(key: "mid_block") var midBlock: VAEMidBlock
    @ModuleInfo(key: "up_blocks") var upBlocks: [VAEDecoderUp]
    @ModuleInfo(key: "conv_norm_out") var convNormOut: GroupNorm
    @ModuleInfo(key: "conv_out") var convOut: Conv2d

    override init() {
        let ch = SD15.vaeBlockChannels
        let reversed = Array(ch.reversed())                 // 512, 512, 256, 128
        self._convIn.wrappedValue = Conv2d(inputChannels: SD15.latentChannels, outputChannels: reversed[0], kernelSize: 3, stride: 1, padding: 1)
        self._midBlock.wrappedValue = VAEMidBlock(channels: reversed[0])
        var blocks: [VAEDecoderUp] = []
        var previous = reversed[0]
        for i in 0..<reversed.count {
            blocks.append(VAEDecoderUp(inChannels: previous, outChannels: reversed[i], hasUpsample: i < reversed.count - 1))
            previous = reversed[i]
        }
        self._upBlocks.wrappedValue = blocks
        self._convNormOut.wrappedValue = GroupNorm(groupCount: 32, dimensions: ch[0], eps: 1e-6, pytorchCompatible: true)
        self._convOut.wrappedValue = Conv2d(inputChannels: ch[0], outputChannels: 3, kernelSize: 3, stride: 1, padding: 1)
        super.init()
    }

    func callAsFunction(_ z: MLXArray) -> MLXArray {
        var h = convIn(z)
        h = midBlock(h)
        for block in upBlocks {
            for resnet in block.resnets { h = resnet(h) }
            if let up = block.upsample { h = up(h) }
        }
        return convOut(SDOps.silu(convNormOut(h)))
    }
}

final class SD15VAE: Module {
    @ModuleInfo(key: "encoder") var encoder: VAEEncoder
    @ModuleInfo(key: "decoder") var decoder: VAEDecoder
    @ModuleInfo(key: "quant_conv") var quantConv: Conv2d
    @ModuleInfo(key: "post_quant_conv") var postQuantConv: Conv2d
    /// Latent scale: 0.18215 for SD 1.5, 0.13025 for SDXL.
    var scale: Float = SD15.vaeScale

    override init() {
        self._encoder.wrappedValue = VAEEncoder()
        self._decoder.wrappedValue = VAEDecoder()
        self._quantConv.wrappedValue = Conv2d(inputChannels: 8, outputChannels: 8, kernelSize: 1, stride: 1, padding: 0)
        self._postQuantConv.wrappedValue = Conv2d(inputChannels: 4, outputChannels: 4, kernelSize: 1, stride: 1, padding: 0)
        super.init()
    }

    /// Image in [-1, 1], [1,H,W,3] → scaled latents [1,H/8,W/8,4] (uses the mean).
    func encode(_ image: MLXArray) -> MLXArray {
        let moments = quantConv(encoder(image))
        let mean = split(moments, parts: 2, axis: -1)[0]
        return mean * scale
    }

    /// Scaled latents → image in [-1, 1], [1,H,W,3].
    func decode(_ latents: MLXArray) -> MLXArray {
        let z = latents * (1 / scale)
        return decoder(postQuantConv(z))
    }
}
