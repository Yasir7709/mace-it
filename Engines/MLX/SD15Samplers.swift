import Foundation
import MLX
import MLXRandom

/// SD 1.5 noise schedule (scaled_linear betas, 1000 training steps) and helpers to go
/// between timesteps and k-diffusion "sigmas".
struct SD15Schedule {
    let alphasCumprod: [Double]      // 1000 values
    let sigmas: [Double]             // sqrt((1 - a) / a), increasing with t
    let logSigmas: [Double]

    init() {
        let n = SD15.trainSteps
        let start = SD15.betaStart.squareRoot(), end = SD15.betaEnd.squareRoot()
        var ac: [Double] = []
        var product = 1.0
        for i in 0..<n {
            let s = start + (end - start) * Double(i) / Double(n - 1)
            let beta = s * s
            product *= (1 - beta)
            ac.append(product)
        }
        alphasCumprod = ac
        sigmas = ac.map { ((1 - $0) / $0).squareRoot() }
        logSigmas = sigmas.map { log($0) }
    }

    var sigmaMin: Double { sigmas[0] }
    var sigmaMax: Double { sigmas[sigmas.count - 1] }

    /// Sigma at a (possibly fractional) timestep, interpolating log-sigma.
    func sigma(atTimestep t: Double) -> Double {
        let clamped = min(Double(sigmas.count - 1), max(0, t))
        let low = Int(clamped.rounded(.down))
        let high = min(low + 1, sigmas.count - 1)
        let w = clamped - Double(low)
        return exp(logSigmas[low] * (1 - w) + logSigmas[high] * w)
    }

    /// Fractional timestep for a sigma (inverse of the above).
    func timestep(forSigma sigma: Double) -> Double {
        let ls = log(max(sigma, 1e-10))
        if ls <= logSigmas[0] { return 0 }
        if ls >= logSigmas[logSigmas.count - 1] { return Double(logSigmas.count - 1) }
        var lo = 0, hi = logSigmas.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if logSigmas[mid] <= ls { lo = mid } else { hi = mid }
        }
        let w = (ls - logSigmas[lo]) / (logSigmas[hi] - logSigmas[lo])
        return Double(lo) + w
    }

    /// k-diffusion "discrete" schedule: timesteps evenly spaced from 999 to 0, then 0.
    func normalSigmas(steps: Int) -> [Double] {
        let n = max(1, steps)
        var result: [Double] = []
        for i in 0..<n {
            let t = n == 1 ? 999.0 : 999.0 * (1 - Double(i) / Double(n - 1))
            result.append(sigma(atTimestep: t))
        }
        result.append(0)
        return result
    }

    /// "Trailing" spacing (diffusers) ≈ sgm_uniform: 999, 749, 499, 249 for 4 steps, then 0.
    /// Used by speed LoRAs (Lightning, Hyper-SD, DMD2, LCM, Turbo).
    func trailingSigmas(steps: Int) -> [Double] {
        let n = max(1, steps)
        var result: [Double] = []
        for i in 0..<n {
            let t = (1000.0 - Double(i) * 1000.0 / Double(n)).rounded() - 1
            result.append(sigma(atTimestep: t))
        }
        result.append(0)
        return result
    }

    /// Karras et al. (2022) schedule, rho = 7.
    func karrasSigmas(steps: Int) -> [Double] {
        let n = max(1, steps)
        let rho = 7.0
        let minInv = pow(sigmaMin, 1 / rho), maxInv = pow(sigmaMax, 1 / rho)
        var result: [Double] = []
        for i in 0..<n {
            let ramp = n == 1 ? 0 : Double(i) / Double(n - 1)
            result.append(pow(maxInv + ramp * (minInv - maxInv), rho))
        }
        result.append(0)
        return result
    }
}

/// Runs the denoising loop. `denoise(x, sigma)` must return the model's prediction of
/// the clean latents (k-diffusion "denoised"); `onStep` gets (step, total, preview latents)
/// and returns false to stop.
enum SD15Sampler {

    typealias Denoiser = (_ x: MLXArray, _ sigma: Double) -> MLXArray
    typealias StepCallback = (_ step: Int, _ total: Int, _ denoised: MLXArray) -> Bool

    /// Gaussian noise with a fixed seed (same seed → same image).
    static func noise(shape: [Int], seed: UInt64) -> MLXArray {
        return MLXRandom.normal(shape, key: MLXRandom.key(seed))
    }

    /// k-diffusion samplers (Euler A, Euler, DPM++ 2M, DPM++ 2M Karras).
    /// `sigmas` is the full schedule ending in 0; `x` already includes the starting noise.
    /// `afterStep(x, i)` (optional) can change the latents after step i; used for
    /// masked edits to put the (noised) original back outside the painted area.
    static func runK(sampler: Sampler, x start: MLXArray, sigmas: [Double], seed: UInt64,
                     denoise: Denoiser, onStep: StepCallback,
                     afterStep: ((MLXArray, Int) -> MLXArray)? = nil) -> MLXArray? {
        var x = start
        let total = sigmas.count - 1
        var oldDenoised: MLXArray? = nil
        for i in 0..<total {
            let sigma = sigmas[i], sigmaNext = sigmas[i + 1]
            let denoised = denoise(x, sigma)

            switch sampler {
            case .euler, .eulerTrailing:
                let d = (x - denoised) / Float(sigma)
                x = x + d * Float(sigmaNext - sigma)

            case .eulerA, .eulerATrailing:
                // Ancestral step (eta = 1).
                var sigmaUp = 0.0
                if sigmaNext > 0 {
                    let up = sigmaNext * sigmaNext * (sigma * sigma - sigmaNext * sigmaNext) / (sigma * sigma)
                    sigmaUp = min(sigmaNext, max(0, up).squareRoot())
                }
                let sigmaDown = max(0, sigmaNext * sigmaNext - sigmaUp * sigmaUp).squareRoot()
                let d = (x - denoised) / Float(sigma)
                x = x + d * Float(sigmaDown - sigma)
                if sigmaNext > 0 && sigmaUp > 0 {
                    let n = noise(shape: x.shape, seed: seed &+ UInt64(i + 1) &* 7919).asType(x.dtype)
                    x = x + n * Float(sigmaUp)
                }

            case .lcm:
                // Latent consistency: jump to the clean prediction, then add fresh noise
                // for the next (lower) level.
                x = denoised
                if sigmaNext > 0 {
                    let n = noise(shape: x.shape, seed: seed &+ UInt64(i + 1) &* 7919).asType(x.dtype)
                    x = x + n * Float(sigmaNext)
                }

            default:
                // DPM++ 2M (multistep, second order); Karras only changes the sigmas.
                if sigmaNext == 0 {
                    x = denoised
                } else {
                    let t = -log(sigma), tNext = -log(sigmaNext)
                    let h = tNext - t
                    let ratio = Float(sigmaNext / sigma)
                    let coeff = Float(-expm1(-h))           // 1 - e^(-h)
                    if let old = oldDenoised, i > 0 {
                        let hLast = t - (-log(sigmas[i - 1]))
                        let r = hLast / h
                        let a = Float(1 + 1 / (2 * r)), b = Float(1 / (2 * r))
                        let mixed = denoised * a - old * b
                        x = x * ratio + mixed * coeff
                    } else {
                        x = x * ratio + denoised * coeff
                    }
                }
                oldDenoised = denoised
            }

            if let hook = afterStep { x = hook(x, i) }
            eval(x)
            if !onStep(i + 1, total, denoised) { return nil }
        }
        return x
    }

    /// DDIM (eta = 0) in the original x-space formulation.
    /// `predictNoise(x, t)` returns the UNet's epsilon for latents x at integer timestep t.
    static func runDDIM(x start: MLXArray, timesteps: [Int], schedule: SD15Schedule,
                        predictNoise: (_ x: MLXArray, _ t: Int) -> MLXArray,
                        onStep: StepCallback,
                        afterStep: ((MLXArray, Int) -> MLXArray)? = nil) -> MLXArray? {
        var x = start
        let total = timesteps.count
        for (i, t) in timesteps.enumerated() {
            let a = schedule.alphasCumprod[t]
            let prevT = i + 1 < timesteps.count ? timesteps[i + 1] : -1
            let aPrev = prevT >= 0 ? schedule.alphasCumprod[prevT] : schedule.alphasCumprod[0]
            let eps = predictNoise(x, t)
            let predX0 = (x - eps * Float((1 - a).squareRoot())) / Float(a.squareRoot())
            x = predX0 * Float(aPrev.squareRoot()) + eps * Float((1 - aPrev).squareRoot())
            if let hook = afterStep { x = hook(x, i) }
            eval(x)
            if !onStep(i + 1, total, predX0) { return nil }
        }
        return x
    }

    /// DDIM timesteps for SD ("leading" spacing with steps_offset = 1), high → low.
    static func ddimTimesteps(steps: Int) -> [Int] {
        let n = max(1, min(steps, 1000))
        let ratio = 1000 / n
        return (0..<n).map { $0 * ratio + 1 }.map { min($0, 999) }.reversed()
    }
}
