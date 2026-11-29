import Foundation
import CoreGraphics

/// Phase 1 placeholder engine.
/// It makes colourful gradient "paintings" that start as noise and get clearer
/// step by step, so the whole app (progress, previews, saving, gallery) can be
/// tested without a real AI model. The same seed + prompt always gives the same picture.
final class FakeEngine: ImageGenerationEngine, @unchecked Sendable {
    let kind: EngineKind = .preview
    private(set) var isLoaded: Bool = false

    private let lock = NSLock()
    private var currentTask: Task<Void, Never>?

    /// How long each fake step takes, so progress is visible.
    var stepDelayNanoseconds: UInt64 = 110_000_000

    func load(model: EngineModelDescriptor?) async throws {
        if isLoaded { return }
        // Pretend loading takes a moment.
        try await Task.sleep(nanoseconds: 250_000_000)
        isLoaded = true
    }

    func unload() {
        isLoaded = false
    }

    func generate(_ request: GenerationRequest) -> AsyncStream<GenerationEvent> {
        let delay = stepDelayNanoseconds
        return AsyncStream<GenerationEvent> { continuation in
            let work = Task.detached(priority: .userInitiated) {
                let renderer = FakeRenderer(request: request)
                let total = max(1, request.steps)
                var cancelled = false
                for step in 1...total {
                    if Task.isCancelled { cancelled = true; break }
                    try? await Task.sleep(nanoseconds: delay)
                    if Task.isCancelled { cancelled = true; break }
                    let progress = Double(step) / Double(total)
                    let every = request.previewEvery
                    let wantPreview = every > 0 && (step % every == 0 || step == total)
                    let batch = max(1, min(4, request.batchCount))
                    let preview = (wantPreview && batch == 1) ? renderer.render(progress: progress, scale: 0.25) : nil
                    continuation.yield(.progress(step: step, total: total, preview: preview))
                    if wantPreview && batch > 1 {
                        for k in 0..<batch {
                            var r = request
                            r.seed = request.seed &+ UInt32(k)
                            if let img = FakeRenderer(request: r).render(progress: progress, scale: 0.25) {
                                continuation.yield(.imagePreview(index: k, image: img))
                            }
                        }
                    }
                }
                if !cancelled && !Task.isCancelled {
                    // One picture per image of the batch (seed, seed+1, …).
                    for k in 0..<max(1, min(4, request.batchCount)) {
                        var r = request
                        r.seed = request.seed &+ UInt32(k)
                        let painter = k == 0 ? renderer : FakeRenderer(request: r)
                        if let image = painter.render(progress: 1.0, scale: 1.0) {
                            continuation.yield(.finished(image))
                        } else {
                            continuation.yield(.failed("Could not draw the preview image."))
                        }
                    }
                }
                continuation.finish()
            }
            self.setTask(work)
            continuation.onTermination = { _ in
                work.cancel()
            }
        }
    }

    func cancel() {
        lock.lock()
        let task = currentTask
        currentTask = nil
        lock.unlock()
        task?.cancel()
    }

    private func setTask(_ task: Task<Void, Never>) {
        lock.lock()
        currentTask = task
        lock.unlock()
    }
}

// MARK: - Drawing

/// Small deterministic random generator (same seed -> same numbers).
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double {
        return Double(next() >> 11) / Double(1 << 53)
    }
}

/// Stable text hash (Swift's hashValue changes every launch, this one doesn't).
func stableHash(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01B3
    }
    return hash
}

private struct Blob {
    var x: Double
    var y: Double
    var radius: Double
    var r: Double
    var g: Double
    var b: Double
}

/// Draws the fake picture at a given progress (0 = noise, 1 = clean).
final class FakeRenderer {
    private let request: GenerationRequest
    private let blobs: [Blob]
    private let top: (Double, Double, Double)
    private let bottom: (Double, Double, Double)
    private let baseSeed: UInt64
    private var inputCache: [Int: [UInt8]] = [:]

    init(request: GenerationRequest) {
        self.request = request
        let seed = stableHash(request.prompt) ^ UInt64(request.seed)
        self.baseSeed = seed
        var rng = SplitMix64(seed: seed)

        func color(_ rng: inout SplitMix64) -> (Double, Double, Double) {
            // Pick a hue, turn it into a saturated colour.
            let hue = rng.unit()
            return FakeRenderer.hsv(hue, 0.55 + 0.4 * rng.unit(), 0.55 + 0.45 * rng.unit())
        }
        top = color(&rng)
        let bottomBase = color(&rng)
        bottom = (bottomBase.0 * 0.35, bottomBase.1 * 0.35, bottomBase.2 * 0.35)

        var list: [Blob] = []
        let count = 4 + Int(rng.next() % 4)
        for _ in 0..<count {
            let c = color(&rng)
            list.append(Blob(x: rng.unit(), y: rng.unit(),
                             radius: 0.12 + 0.3 * rng.unit(),
                             r: c.0, g: c.1, b: c.2))
        }
        blobs = list
    }

    static func hsv(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let i = Int(h * 6.0) % 6
        let f = h * 6.0 - Double(Int(h * 6.0))
        let p = v * (1 - s)
        let q = v * (1 - f * s)
        let t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    /// Returns RGBA bytes of the input photo drawn to fill w x h (cached per size).
    private func inputPixels(width: Int, height: Int) -> [UInt8]? {
        guard let input = request.inputImage else { return nil }
        let key = width * 100_000 + height
        if let cached = inputCache[key] { return cached }
        guard let ctx = FakeRenderer.makeContext(width: width, height: height) else { return nil }
        // Aspect-fill the photo into the canvas.
        let iw = Double(input.width), ih = Double(input.height)
        let scale = max(Double(width) / iw, Double(height) / ih)
        let dw = iw * scale, dh = ih * scale
        let rect = CGRect(x: (Double(width) - dw) / 2, y: (Double(height) - dh) / 2, width: dw, height: dh)
        ctx.interpolationQuality = .medium
        ctx.draw(input, in: rect)
        guard let data = ctx.data else { return nil }
        let count = width * height * 4
        let ptr = data.bindMemory(to: UInt8.self, capacity: count)
        let bytes = Array(UnsafeBufferPointer(start: ptr, count: count))
        inputCache[key] = bytes
        return bytes
    }

    static func makeContext(width: Int, height: Int) -> CGContext? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: width * 4, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    func render(progress: Double, scale: Double) -> CGImage? {
        let width = max(16, Int(Double(request.width) * scale))
        let height = max(16, Int(Double(request.height) * scale))
        guard let ctx = FakeRenderer.makeContext(width: width, height: height),
              let data = ctx.data else { return nil }
        let ptr = data.bindMemory(to: UInt8.self, capacity: width * height * 4)

        let input = inputPixels(width: width, height: height)
        // 1.0 = ignore photo; lower keeps more of the photo.
        let keepPhoto = input == nil ? 0.0 : max(0.0, min(1.0, 1.0 - request.strength))
        let noiseAmount = pow(max(0.0, 1.0 - progress), 1.3)
        var rng = SplitMix64(seed: baseSeed &+ UInt64(progress * 1000.0))

        for y in 0..<height {
            // CoreGraphics bitmap rows go top to bottom in memory.
            let fy = Double(y) / Double(height)
            for x in 0..<width {
                let fx = Double(x) / Double(width)
                var r = top.0 * (1 - fy) + bottom.0 * fy
                var g = top.1 * (1 - fy) + bottom.1 * fy
                var b = top.2 * (1 - fy) + bottom.2 * fy
                for blob in blobs {
                    let dx = fx - blob.x
                    let dy = fy - blob.y
                    let w = exp(-(dx * dx + dy * dy) / (blob.radius * blob.radius))
                    r += (blob.r - r) * w * 0.8
                    g += (blob.g - g) * w * 0.8
                    b += (blob.b - b) * w * 0.8
                }
                let index = (y * width + x) * 4
                if let input = input, keepPhoto > 0 {
                    let pr = Double(input[index]) / 255.0
                    let pg = Double(input[index + 1]) / 255.0
                    let pb = Double(input[index + 2]) / 255.0
                    r = r * (1 - keepPhoto) + pr * keepPhoto
                    g = g * (1 - keepPhoto) + pg * keepPhoto
                    b = b * (1 - keepPhoto) + pb * keepPhoto
                }
                if noiseAmount > 0.001 {
                    let nr = rng.unit(), ng = rng.unit(), nb = rng.unit()
                    r = r * (1 - noiseAmount) + nr * noiseAmount
                    g = g * (1 - noiseAmount) + ng * noiseAmount
                    b = b * (1 - noiseAmount) + nb * noiseAmount
                }
                ptr[index] = UInt8(max(0, min(255, r * 255.0)))
                ptr[index + 1] = UInt8(max(0, min(255, g * 255.0)))
                ptr[index + 2] = UInt8(max(0, min(255, b * 255.0)))
                ptr[index + 3] = 255
            }
        }
        return ctx.makeImage()
    }
}
