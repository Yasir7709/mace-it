import Foundation
import MLX
import MLXNN

/// Small helpers shared by the SD 1.5 text encoder, UNet and VAE.
/// Layout everywhere is NHWC ([batch, height, width, channels]), as MLX expects.
enum SDOps {

    static func silu(_ x: MLXArray) -> MLXArray {
        return x * MLX.sigmoid(x)
    }

    /// CLIP's activation: x * sigmoid(1.702 * x)
    static func quickGelu(_ x: MLXArray) -> MLXArray {
        return x * MLX.sigmoid(x * Float(1.702))
    }

    /// Multi-head attention. q: [B, Nq, C], k/v: [B, Nk, C].
    /// Long query sequences are processed in chunks so the score matrix stays small
    /// (important on iPhone: a 64×64 latent has 4096 positions).
    static func attention(q: MLXArray, k: MLXArray, v: MLXArray, heads: Int,
                          mask: MLXArray? = nil, maxChunk: Int = 1024) -> MLXArray {
        // Keep each chunk's score matrix (batch × heads × chunk × keys) to about 32 M
        // values (~64 MB in fp16), so big images (hi-res fix) don't run out of memory.
        let scoreBudget = 32 * 1024 * 1024
        let perQuery = max(1, q.dim(0) * heads * k.dim(1))
        let budgetChunk = max(64, scoreBudget / perQuery)
        let maxChunk = min(maxChunk, budgetChunk)
        let b = q.dim(0), nq = q.dim(1), c = q.dim(2)
        let nk = k.dim(1)
        let d = c / heads
        let scale = Float(1.0 / Double(d).squareRoot())

        let qh = transposed(q.reshaped([b, nq, heads, d]), axes: [0, 2, 1, 3]) * scale // [B,h,Nq,d]
        let kt = transposed(k.reshaped([b, nk, heads, d]), axes: [0, 2, 3, 1])         // [B,h,d,Nk]
        let vh = transposed(v.reshaped([b, nk, heads, d]), axes: [0, 2, 1, 3])         // [B,h,Nk,d]

        let parts = chunkCount(nq, maxChunk: maxChunk)
        var outputs: [MLXArray] = []
        let chunks: [MLXArray] = parts > 1 ? split(qh, parts: parts, axis: 2) : [qh]
        for chunk in chunks {
            var scores = matmul(chunk, kt)
            if let mask = mask { scores = scores + mask }
            let weights = MLX.softmax(scores, axis: -1)
            let out = matmul(weights, vh)
            // With many chunks, finish each one before the next so only one score
            // matrix is in memory at a time.
            if chunks.count > 4 { eval(out) }
            outputs.append(out)
        }
        let out = outputs.count == 1 ? outputs[0] : concatenated(outputs, axis: 2)
        return transposed(out, axes: [0, 2, 1, 3]).reshaped([b, nq, c])
    }

    /// Smallest number of equal parts with each part ≤ maxChunk.
    static func chunkCount(_ n: Int, maxChunk: Int) -> Int {
        if n <= maxChunk { return 1 }
        var p = (n + maxChunk - 1) / maxChunk
        while p < n && n % p != 0 { p += 1 }
        return p
    }

    /// Nearest-neighbour 2× upsampling of [B,H,W,C].
    static func upsample2x(_ x: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), w = x.dim(2), c = x.dim(3)
        let e = expandedDimensions(x, axes: [2, 4])              // [B,H,1,W,1,C]
        let bc = broadcast(e, to: [b, h, 2, w, 2, c])
        return bc.reshaped([b, h * 2, w * 2, c])
    }

    /// Adds one row of zeros at the bottom and one column at the right
    /// (what the SD VAE encoder does before its stride-2 convolutions).
    static func padBottomRight(_ x: MLXArray) -> MLXArray {
        let b = x.dim(0), h = x.dim(1), w = x.dim(2), c = x.dim(3)
        let column = MLXArray([Float](repeating: 0, count: b * h * c), [b, h, 1, c]).asType(x.dtype)
        let wider = concatenated([x, column], axis: 2)
        let row = MLXArray([Float](repeating: 0, count: b * (w + 1) * c), [b, 1, w + 1, c]).asType(x.dtype)
        return concatenated([wider, row], axis: 1)
    }
}
