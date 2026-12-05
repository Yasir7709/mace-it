import Foundation
import MLX
import MLXNN
import CoreGraphics

// Inpaint Pro (Fooocus inpaint v2.6, lllyasviel/fooocus_inpaint) — EXPERIMENTAL.
//
// Ported from Fooocus (modules/inpaint_worker.py, modules/patch.py):
//  • inpaint_v26.fooocus.patch: for every UNet weight, a packed change
//    (w1: uint8, w_min, w_max) → delta = w1 / 255 · (w_max − w_min) + w_min, added to the
//    weight (patch type "fooocus", alpha 1). Applied only for Repaint / Extend jobs; the
//    UNet is always reloaded clean afterwards (it's unloaded before every decode anyway).
//  • fooocus_inpaint_head.pth: one 3×3 conv (320 ← 5 channels, replicate padding) run on
//    [mask, latents of the picture with the painted area blanked]. Its output is added to
//    the UNet's hidden state right after the first layer (input block 0 = conv_in).

/// What happened when Inpaint Pro was applied (shown in Info).
struct InpaintProReport {
    var total = 0
    var mapped = 0
    var unmatched: [String] = []
    var mismatched: [String] = []
    var seconds: Double = 0

    var ok: Bool { total > 0 && unmatched.isEmpty && mismatched.isEmpty }

    /// "patched 2583 / unmatched 0 layers · patch time 41.2 s"
    var summary: String {
        var text = "patched \(mapped) / unmatched \(unmatched.count + mismatched.count) layers"
        if !mismatched.isEmpty { text += " (\(mismatched.count) wrong shape)" }
        text += String(format: " · patch time %.1f s", seconds)
        return text
    }

    /// A few names for Info when something didn't fit.
    var details: String {
        let names = (unmatched.prefix(4).map { "unmatched: " + $0 }) + (mismatched.prefix(4).map { "shape: " + $0 })
        return names.joined(separator: "\n")
    }
}

/// Holder for the inpaint head's output (not an MLXArray property, so the UNet's
/// parameter tree ignores it).
final class InpaintFeatureHolder {
    var feature: MLXArray?
}

enum InpaintPro {
    static let headFile = "fooocus_inpaint_head.pth"
    static let patchFile = "inpaint_v26.fooocus.patch"

    // MARK: Head

    /// The head's 3×3 conv weight in MLX layout [320, 3, 3, 5].
    static func loadHead(folder: URL) throws -> MLXArray {
        let dict = try PyTorchReader.readStateDict(url: folder.appendingPathComponent(headFile))
        guard let raw = dict["head"] ?? dict.values.first(where: { $0.shape.count == 4 }) else {
            throw PyTorchReaderError.message("The Inpaint Pro head has no weights.")
        }
        guard raw.shape.count == 4 else { throw PyTorchReaderError.message("The Inpaint Pro head has an unexpected shape.") }
        let torch = MLXArray(raw.values, raw.shape)                 // [O, I, kh, kw]
        return torch.transposed(0, 2, 3, 1).asType(.float16)        // [O, kh, kw, I]
    }

    /// Head output for [mask (1), masked-picture latents (4)] at latent size: [1, h, w, 320].
    static func feature(head: MLXArray, mask: MLXArray, maskedLatents: MLXArray) -> MLXArray {
        let feed = concatenated([mask.asType(.float16), maskedLatents.asType(.float16)], axis: -1)
        let out = conv2d(edgePadded(feed), head, stride: 1, padding: 0)
        eval(out)
        return out
    }

    /// Replicate ("edge") padding of one pixel on each side of an NHWC array.
    static func edgePadded(_ x: MLXArray) -> MLXArray {
        let h = x.dim(1), w = x.dim(2)
        let top = x[0..., 0 ..< 1, 0..., 0...]
        let bottom = x[0..., (h - 1) ..< h, 0..., 0...]
        let tall = concatenated([top, x, bottom], axis: 1)
        let left = tall[0..., 0..., 0 ..< 1, 0...]
        let right = tall[0..., 0..., (w - 1) ..< w, 0...]
        return concatenated([left, tall, right], axis: 2)
    }

    // MARK: Patch

    /// Fooocus key → our UNet parameter path ("down_blocks.0.resnets.0.conv1.weight").
    static func ourName(_ key: String) -> String? {
        var k = key
        if k.hasPrefix("model.") { k = String(k.dropFirst("model.".count)) }
        if k.hasPrefix("diffusion_model.") { k = String(k.dropFirst("diffusion_model.".count)) }
        return SDXLKeyMap.mapUNet(k)
    }

    /// Adds the patch to the UNet, one layer at a time (old arrays are replaced at once, so
    /// memory never holds two UNets). Never throws for a layer that doesn't fit: it's
    /// counted and the caller falls back to Standard.
    static func apply(folder: URL, to unet: SDXLUNet, isCancelled: () -> Bool,
                      progress: (Double) -> Void = { (_: Double) in }) throws -> InpaintProReport {
        let started = Date()
        let file = try TorchFiles.open(folder.appendingPathComponent(patchFile))
        guard let dict = file.root as? PDict else {
            throw PyTorchReaderError.message("The Inpaint Pro patch has an unexpected layout.")
        }
        // Our layers by path ("down_blocks.0.resnets.0.conv1") and parameters by full name.
        var modules: [String: Module] = [:]
        for (path, m) in unet.leafModules().flattened() { modules[path] = m }
        var params: [String: MLXArray] = [:]
        for (path, a) in unet.parameters().flattened() { params[path] = a }

        var report = InpaintProReport()
        let count = max(1, dict.keys.count)
        for (index, keyAny) in dict.keys.enumerated() {
            if isCancelled() { throw CancellationError() }
            if index % max(1, count / 20) == 0 { progress(Double(index) / Double(count)) }
            guard let key = keyAny as? String else { continue }
            report.total += 1
            guard let ours = ourName(key) else { report.unmatched.append(key); continue }
            let parts = ours.split(separator: ".")
            guard let last = parts.last else { report.unmatched.append(key); continue }
            let modulePath = parts.dropLast().joined(separator: ".")
            let paramName = String(last)
            guard let module = modules[modulePath] else { report.unmatched.append(key); continue }
            guard let packed = dict.values[index] as? PTuple, packed.items.count >= 3,
                  let w1 = packed.items[0] as? PTensor else {
                report.mismatched.append(key + " (not a packed change)")
                continue
            }
            do {
                let raw = try file.tensor(w1, name: key)
                let delta = try decode(raw, min: packed.items[1], max: packed.items[2], file: file, name: key)
                if try add(delta, torchShape: raw.shape, to: module, param: paramName, current: params[ours]) {
                    report.mapped += 1
                } else {
                    report.mismatched.append(key)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                report.mismatched.append(key)
            }
            if index % 64 == 0 { Memory.clearCache() }
        }
        report.seconds = Date().timeIntervalSince(started)
        return report
    }

    /// w1 / 255 · (max − min) + min, with min / max as one number or one per output channel.
    static func decode(_ raw: RawTensor, min minAny: Any, max maxAny: Any, file: TorchTensorSource,
                       name: String) throws -> MLXArray {
        let w = MLXArray(raw.values, raw.shape) / Float(255)
        let lo = try range(minAny, like: raw.shape, file: file, name: name)
        let hi = try range(maxAny, like: raw.shape, file: file, name: name)
        return w * (hi - lo) + lo
    }

    private static func range(_ v: Any, like shape: [Int], file: TorchTensorSource, name: String) throws -> MLXArray {
        if let t = v as? PTensor {
            let r = try file.tensor(t, name: name)
            if r.values.count == 1 { return MLXArray(r.values[0]) }
            // One value per output channel: broadcast over the other axes.
            var s = [Int](repeating: 1, count: shape.count)
            if !s.isEmpty { s[0] = r.values.count }
            return MLXArray(r.values, s)
        }
        if let f = try file.scalar(v, name: name) { return MLXArray(f) }
        throw PyTorchReaderError.message("Missing range for \(name)")
    }

    /// Adds `delta` to one parameter of `module` (conv: torch [O,I,kh,kw] → MLX [O,kh,kw,I];
    /// quantized linear: dequantize → add → quantize again). False when shapes don't fit.
    static func add(_ delta: MLXArray, torchShape: [Int], to module: Module, param: String,
                    current: MLXArray?) throws -> Bool {
        if let q = module as? QuantizedLinear, param == "weight" {
            let full = dequantized(q.weight, scales: q.scales, biases: q.biases, groupSize: q.groupSize, bits: q.bits)
            let d = delta.reshaped([full.dim(0), -1])
            guard d.shape == full.shape else { return false }
            let updated = (full.asType(.float32) + d).asType(.float16)
            let (wq, scales, biases) = quantized(updated, groupSize: q.groupSize, bits: q.bits)
            var items: [String: MLXArray] = ["weight": wq, "scales": scales]
            if let b = biases { items["biases"] = b }
            try module.update(parameters: ModuleParameters.unflattened(items), verify: .all)
            eval(q.weight, q.scales)
            return true
        }
        guard let cur = current else { return false }
        var d = delta
        if torchShape.count == 4 && cur.ndim == 4 {
            d = d.transposed(0, 2, 3, 1)                               // conv
        }
        if d.size != cur.size { return false }
        d = d.reshaped(cur.shape)
        let updated = (cur.asType(.float32) + d).asType(cur.dtype)
        try module.update(parameters: ModuleParameters.unflattened([param: updated]), verify: .all)
        eval(updated)
        return true
    }
}

extension MLXEngine {
    /// Identifies an edit picture + working size cheaply (sampled bytes), so the same
    /// picture isn't VAE-encoded again for the next try.
    static func imageKey(_ image: CGImage, width: Int, height: Int) -> String {
        var hasher = Hasher()
        hasher.combine(image.width)
        hasher.combine(image.height)
        hasher.combine(width)
        hasher.combine(height)
        if let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) {
            let count = CFDataGetLength(data)
            hasher.combine(count)
            let step = max(1, count / 65_536)
            var i = 0
            while i < count {
                hasher.combine(ptr[i])
                i += step
            }
        }
        return String(hasher.finalize())
    }
}

extension MLXEngine {
    /// "5.8 GB free" for breadcrumbs.
    static func freeText() -> String { PendingDecode.free() }
}

extension InpaintPro {
    /// Patched UNets, one per SDXL model and bit width (Models/Editing/patched).
    static var patchedFolder: URL {
        let url = AppPaths.modelsFolder.appendingPathComponent("Editing/patched", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    static func readyURL(for state: SDXLState) -> URL {
        patchedFolder.appendingPathComponent("\(state.folder.lastPathComponent)-\(state.bits)bit.safetensors")
    }

    /// The patched UNet saved earlier for this model (nil = not built yet).
    static func readyFile(for state: SDXLState) -> URL? {
        let url = readyURL(for: state)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Saves the patched UNet (once), when there's room on the iPhone.
    static func saveReady(_ unet: SDXLUNet, for state: SDXLState) -> Bool {
        let url = readyURL(for: state)
        let values = try? AppPaths.modelsFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let free: Int64 = values?.volumeAvailableCapacityForImportantUsage ?? 0
        let need: Int64 = MLXEngine.filesSizeBytes(SDXLConverter.files(.unet, in: state.folder)) + 500_000_000
        guard free > need else { return false }
        var arrays: [String: MLXArray] = [:]
        for (k, v) in unet.parameters().flattened() { arrays[k] = v }
        do {
            try save(arrays: arrays, url: url)
            return true
        } catch {
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }
}

extension MLXEngine {
    static func filesSizeBytes(_ urls: [URL]) -> Int64 {
        urls.reduce(Int64(0)) { (sum: Int64, u: URL) -> Int64 in sum + AppPaths.sizeOfItem(at: u) }
    }
}
