import Foundation
import MLX
import os

/// Builds the Inpaint Pro (Fooocus) version of an SDXL model's UNet ON DISK, once, with
/// nothing else loaded.
///
/// Safety first (a crash here closes the app):
/// - Every shape, dtype, bit width and group size is checked in Swift BEFORE any MLX call,
///   from the model's safetensors header and the patch's pickle index. A layer that doesn't
///   fit is skipped ("unmatched"), never handed to MLX. More than 10 % unmatched → stop,
///   nothing is saved.
/// - The patch file's index is read once; each layer's bytes are read from disk only when
///   that layer is processed (uint8, decoded in float16).
/// - ONE layer at a time: read → (dequantize) → add → (requantize with the same bits and
///   group size) → eval → append to the output file → free → clear the MLX cache, inside an
///   autoreleasepool, with the MLX cache limited to 64 MB.
/// - The output is streamed: header first, then each tensor appended in file order;
///   unchanged tensors are copied in 16 MB chunks. Never the whole model in memory.
/// - Under 700 MB free before a layer → stops safely; the next Prepare resumes after the
///   last finished layer.
enum InpaintProBuilder {
    struct Report {
        var total = 0
        var mapped = 0
        /// "name base [..] patch [..] (why)".
        var unmatched: [String] = []
        var seconds: Double = 0
        /// Too many layers didn't fit: nothing was saved.
        var incompatible = false
        var ok: Bool { total > 0 && !incompatible }
    }

    enum BuildError: LocalizedError {
        case message(String)
        case lowMemory(Int)
        var errorDescription: String? {
            switch self {
            case .message(let m): return m
            case .lowMemory(let mb): return "Only \(mb) MB of memory was free, so preparing paused safely."
            }
        }
    }

    private static let marker = ".complete"
    private static let minFreeMB: Int = 700
    private static let chunkBytes: Int = 16 << 20
    private static let detailedLayers: Int = 30

    // MARK: Where it lives

    /// Models/Editing/patched/<model folder name>/ (same file names as the model's UNet).
    static func folder(for modelFolder: URL) -> URL {
        InpaintPro.patchedFolder.appendingPathComponent(modelFolder.lastPathComponent, isDirectory: true)
    }

    static func isPrepared(_ modelFolder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder(for: modelFolder).appendingPathComponent(marker).path)
    }

    /// The prepared UNet files (nil until it's fully built).
    static func preparedShards(_ modelFolder: URL) -> [URL]? {
        guard isPrepared(modelFolder) else { return nil }
        let out = folder(for: modelFolder)
        let shards = SDXLConverter.files(.unet, in: modelFolder).map { out.appendingPathComponent($0.lastPathComponent) }
        return shards.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } && !shards.isEmpty ? shards : nil
    }

    static func preparedSize(_ modelFolder: URL) -> Int64 {
        isPrepared(modelFolder) ? AppPaths.sizeOfItem(at: folder(for: modelFolder)) : 0
    }

    static func deletePrepared(_ modelFolder: URL) {
        try? FileManager.default.removeItem(at: folder(for: modelFolder))
    }

    // MARK: Plan (Swift only, no MLX)

    private struct Entry {
        let key: String
        let dtype: String
        let shape: [Int]
        let start: UInt64
        let end: UInt64
        var bytes: Int { Int(end - start) }
    }

    private struct ShardHeader {
        let url: URL
        let entries: [Entry]
        let raw: Data
        let base: UInt64
    }

    /// One patch layer: its packed uint8 change (+ min / max) or a plain float change.
    private struct PatchRef {
        let name: String
        let tensor: PTensor
        let packed: Bool
        let lo: Any?
        let hi: Any?
        var shape: [Int] { tensor.shape }
    }

    /// A quantized linear layer: weight (packed uint32) + scales + biases.
    private struct QuantJob {
        let stem: String
        let weight: Entry
        let scales: Entry
        let biases: Entry
        let outDims: Int
        let inDims: Int
        let groupSize: Int
        let bits: Int
        let patch: PatchRef
    }

    /// A float layer (norm, bias, conv, unquantized linear).
    private struct PlainJob {
        let entry: Entry
        let patch: PatchRef
        /// torch conv [O, I, kh, kw] → MLX [O, kh, kw, I].
        let transpose: Bool
    }

    private enum Job {
        case quant(QuantJob)
        case plain(PlainJob)
    }

    private enum Checked {
        case ok(PatchRef)
        case bad(String)
    }

    private static func count(_ s: [Int]) -> Int { s.reduce(1, *) }

    private static func text(_ s: [Int]) -> String { "[" + s.map { String($0) }.joined(separator: ",") + "]" }

    private static func mlxType(_ dtype: String) -> DType? {
        switch dtype {
        case "F16": return .float16
        case "BF16": return .bfloat16
        case "F32": return .float32
        case "U32": return .uint32
        default: return nil
        }
    }

    /// Row-major with no gaps (size-1 axes may have any stride).
    private static func contiguous(_ t: PTensor) -> Bool {
        guard t.stride.count == t.shape.count else { return t.shape.isEmpty }
        var expected = 1
        var i = t.shape.count - 1
        while i >= 0 {
            if t.shape[i] != 1 && t.stride[i] != expected { return false }
            expected *= t.shape[i]
            i -= 1
        }
        return true
    }

    private static func rangeCount(_ v: Any) -> Int? {
        if let t = v as? PTensor { return count(t.shape) }
        if v is Double || SafeUnpickler.int(v) != nil { return 1 }
        return nil
    }

    private static func rangeFits(_ c: Int, shape: [Int]) -> Bool {
        c == 1 || c == count(shape) || (!shape.isEmpty && c == shape[0])
    }

    private static func checkPatch(_ value: Any, name: String) -> Checked {
        if let tup = value as? PTuple {
            guard tup.items.count >= 3, let w1 = tup.items[0] as? PTensor else { return .bad("not a packed change") }
            guard w1.storage.dtype == .uint8 else { return .bad("packed change isn't uint8") }
            guard contiguous(w1), w1.offset >= 0, count(w1.shape) > 0 else { return .bad("unusual patch layout") }
            guard let lc = rangeCount(tup.items[1]), let hc = rangeCount(tup.items[2]),
                  rangeFits(lc, shape: w1.shape), rangeFits(hc, shape: w1.shape) else { return .bad("min/max don't fit") }
            return .ok(PatchRef(name: name, tensor: w1, packed: true, lo: tup.items[1], hi: tup.items[2]))
        }
        if let t = value as? PTensor {
            let floats: [PStorageType] = [.float16, .float32, .bfloat16]
            guard floats.contains(t.storage.dtype) else { return .bad("unsupported patch dtype") }
            guard contiguous(t), t.offset >= 0, count(t.shape) > 0 else { return .bad("unusual patch layout") }
            return .ok(PatchRef(name: name, tensor: t, packed: false, lo: nil, hi: nil))
        }
        return .bad("unknown patch format")
    }

    private static func patchShapeText(_ value: Any) -> String {
        if let tup = value as? PTuple, let t = tup.items.first as? PTensor { return text(t.shape) }
        if let t = value as? PTensor { return text(t.shape) }
        return "?"
    }

    /// Matches every patch layer to the model's layers, checking everything in Swift.
    private static func plan(patch dict: PDict, headers: [ShardHeader], report: inout Report) -> [String: Job] {
        var byKey: [String: Entry] = [:]
        for h in headers {
            for e in h.entries { byKey[e.key] = e }
        }
        var jobs: [String: Job] = [:]
        let pairs: Int = min(dict.keys.count, dict.values.count)
        for i in 0..<pairs {
            guard let key = dict.keys[i] as? String else { continue }
            report.total += 1
            let value: Any = dict.values[i]
            func miss(_ base: String, _ why: String) {
                report.unmatched.append("\(key) base \(base) patch \(patchShapeText(value)) (\(why))")
            }
            guard let ours = InpaintPro.ourName(key) else { miss("none", "no matching layer name"); continue }
            let ref: PatchRef
            switch checkPatch(value, name: key) {
            case .ok(let r): ref = r
            case .bad(let why): miss(byKey[ours].map { text($0.shape) } ?? "none", why); continue
            }
            let p: [Int] = ref.shape
            let stem: String = ours.hasSuffix(".weight") ? String(ours.dropLast(".weight".count)) : ""
            if !stem.isEmpty, let sc = byKey[stem + ".scales"], let w = byKey[ours] {
                guard let bi = byKey[stem + ".biases"] else { miss(text(w.shape), "quantized without biases"); continue }
                guard w.dtype == "U32", w.shape.count == 2, sc.shape.count == 2, bi.shape == sc.shape,
                      let st = mlxType(sc.dtype), let bt = mlxType(bi.dtype), st != .uint32, bt != .uint32 else {
                    miss(text(w.shape), "unsupported quantized layout"); continue
                }
                let o = w.shape[0], cols = w.shape[1], groups = sc.shape[1]
                guard o > 0, cols > 0, groups > 0, sc.shape[0] == o, p.first == o else {
                    miss(text(w.shape) + " packed", "output size differs"); continue
                }
                let inDims = count(p) / o
                guard inDims > 0, inDims % groups == 0, (cols * 32) % inDims == 0 else {
                    miss(text(w.shape) + " packed", "input size doesn't fit the packing"); continue
                }
                let group = inDims / groups
                let bits = cols * 32 / inDims
                let full = text([o, inDims])
                guard [32, 64, 128].contains(group), [2, 3, 4, 5, 6, 8].contains(bits) else {
                    miss(full, "unsupported \(bits)-bit / group \(group)"); continue
                }
                guard w.bytes == o * cols * 4, sc.bytes == o * groups * st.size, bi.bytes == o * groups * bt.size else {
                    miss(full, "byte size differs from its shape"); continue
                }
                let job = Job.quant(QuantJob(stem: stem, weight: w, scales: sc, biases: bi, outDims: o, inDims: inDims,
                                             groupSize: group, bits: bits, patch: ref))
                jobs[w.key] = job
                jobs[sc.key] = job
                jobs[bi.key] = job
            } else if let e = byKey[ours] {
                guard let t = mlxType(e.dtype), t != .uint32 else { miss(text(e.shape), "unsupported model dtype \(e.dtype)"); continue }
                let b: [Int] = e.shape
                guard e.bytes == count(b) * t.size, e.bytes > 0 else { miss(text(b), "byte size differs from its shape"); continue }
                var transpose = false
                if p.count == 4 && b.count == 4 {
                    guard b == [p[0], p[2], p[3], p[1]] else { miss(text(b), "conv shape differs"); continue }
                    transpose = true
                } else {
                    guard count(b) == count(p), b.first == p.first else { miss(text(b), "shape differs"); continue }
                }
                jobs[e.key] = .plain(PlainJob(entry: e, patch: ref, transpose: transpose))
            } else {
                miss("none", "not in this model")
            }
        }
        return jobs
    }

    /// Reads a .safetensors header: tensors (sorted by offset), raw header bytes, data start.
    private static func header(_ url: URL) throws -> ShardHeader {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        guard let lenData = try h.read(upToCount: 8), lenData.count == 8 else { throw BuildError.message("A model file is too short.") }
        var length: UInt64 = 0
        for (i, b) in lenData.enumerated() { length |= UInt64(b) << (8 * UInt64(i)) }
        guard length > 1, length < 200_000_000, let json = try h.read(upToCount: Int(length)), json.count == Int(length),
              let dict = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            throw BuildError.message("A model file's header couldn't be read.")
        }
        var entries: [Entry] = []
        for (key, value) in dict where key != "__metadata__" {
            guard let info = value as? [String: Any], let dtype = info["dtype"] as? String,
                  let shape = info["shape"] as? [Int], let offs = info["data_offsets"] as? [NSNumber], offs.count == 2,
                  offs[1].uint64Value >= offs[0].uint64Value else {
                throw BuildError.message("A model file's header has an unusual entry (\(key)).")
            }
            entries.append(Entry(key: key, dtype: dtype, shape: shape, start: offs[0].uint64Value, end: offs[1].uint64Value))
        }
        entries.sort { $0.start < $1.start }
        return ShardHeader(url: url, entries: entries, raw: lenData + json, base: 8 + length)
    }

    // MARK: Building

    /// Breadcrumbs for one layer ("layer 3/3166 name: read base", "… dequant"…).
    private final class Trail {
        var label = ""
        var detailed = false
        func step(_ s: String) {
            if detailed { PendingDecode.preNote(label + s) }
        }
    }

    private final class Run {
        let total: Int
        var index = 0
        var inThisRun = 0
        var patchedDetailed = 0
        var lastTwentieth = -1
        var lastPercent = -1
        var report: Report
        var failedStems = Set<String>()
        init(total: Int, report: Report) {
            self.total = total
            self.report = report
        }
    }

    static func availableMB() -> Int {
        Int(os_proc_available_memory()) / 1_048_576
    }

    private static func freeText() -> String {
        let mb = availableMB()
        return mb > 0 ? "\(mb) MB free" : "free memory unknown"
    }

    /// Builds (or resumes) the patched UNet for `modelFolder`. `progress(fraction, text)`.
    static func build(modelFolder: URL, patchFolder: URL, isCancelled: () -> Bool,
                      progress: (Double, String) -> Void) throws -> Report {
        let started = Date()
        let shards = SDXLConverter.files(.unet, in: modelFolder)
        guard !shards.isEmpty else { throw BuildError.message("This model has no converted UNet. Convert it for MLX first.") }
        let out = folder(for: modelFolder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: out.appendingPathComponent(marker))

        // The patch: only its index (pickle) is read here; each layer's bytes come later.
        PendingDecode.preNote("reading patch index: \(freeText())")
        let patch = try TorchFiles.open(patchFolder.appendingPathComponent(InpaintPro.patchFile))
        guard let dict = patch.root as? PDict else { throw BuildError.message("The Inpaint Pro patch has an unexpected layout.") }
        var headers: [ShardHeader] = []
        for s in shards { headers.append(try header(s)) }
        var report = Report()
        let jobs = plan(patch: dict, headers: headers, report: &report)
        let fit = report.total - report.unmatched.count
        PendingDecode.preNote("patch index: \(report.total) layers · \(fit) fit · \(report.unmatched.count) unmatched · \(freeText())")
        for u in report.unmatched.prefix(20) { PendingDecode.preNote("unmatched: " + u) }
        guard report.total > 0 else { throw BuildError.message("The Inpaint Pro patch is empty.") }
        if report.unmatched.count * 10 > report.total {
            report.incompatible = true
            report.seconds = Date().timeIntervalSince(started)
            deletePrepared(modelFolder)
            return report
        }

        let oldLimit = Memory.cacheLimit
        Memory.cacheLimit = 64 << 20
        defer {
            Memory.cacheLimit = oldLimit
            Memory.clearCache()
        }
        Memory.clearCache()

        let run = Run(total: headers.reduce(0) { (n: Int, h: ShardHeader) -> Int in n + h.entries.count }, report: report)
        for h in headers {
            try buildShard(h, out: out, jobs: jobs, patch: patch, run: run, isCancelled: isCancelled, progress: progress)
        }
        report = run.report
        report.mapped = max(0, report.total - report.unmatched.count)
        report.seconds = Date().timeIntervalSince(started)
        if report.unmatched.count * 10 > report.total {
            report.incompatible = true
            deletePrepared(modelFolder)
            return report
        }
        for s in shards {
            try? FileManager.default.removeItem(at: out.appendingPathComponent(s.lastPathComponent + ".resume"))
        }
        let info = "patched \(report.mapped) / unmatched \(report.unmatched.count) layers · \(Int(report.seconds)) s"
        try? info.write(to: out.appendingPathComponent(marker), atomically: true, encoding: .utf8)
        PendingDecode.preNote("prepare finished: " + info)
        return report
    }

    // MARK: One shard, streamed

    private static func readResume(_ url: URL) -> (index: Int, bytes: UInt64)? {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parts = s.split(separator: "\n")
        guard parts.count >= 2, let i = Int(parts[0]), let b = UInt64(parts[1]) else { return nil }
        return (i, b)
    }

    private static func saveResume(_ url: URL, index: Int, bytes: UInt64) {
        try? "\(index)\n\(bytes)".write(to: url, atomically: true, encoding: .utf8)
    }

    private static func fileSize(_ url: URL) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return nil }
        return n.uint64Value
    }

    private static func buildShard(_ h: ShardHeader, out: URL, jobs: [String: Job], patch: TorchTensorSource, run: Run,
                                   isCancelled: () -> Bool, progress: (Double, String) -> Void) throws {
        let name = h.url.lastPathComponent
        let target = out.appendingPathComponent(name)
        let resumeURL = out.appendingPathComponent(name + ".resume")
        try? FileManager.default.removeItem(at: out.appendingPathComponent(name + ".progress"))   // older format
        var startIndex = 0
        var written: UInt64 = UInt64(h.raw.count)
        if let r = readResume(resumeURL), r.index >= 0, r.index <= h.entries.count, r.bytes >= UInt64(h.raw.count),
           let size = fileSize(target), size >= r.bytes {
            startIndex = r.index
            written = r.bytes
            let w = try FileHandle(forWritingTo: target)
            try w.truncate(atOffset: written)
            try w.close()
            PendingDecode.preNote("resuming \(name) at layer \(startIndex + 1)/\(h.entries.count)")
        } else {
            try? FileManager.default.removeItem(at: target)
            guard FileManager.default.createFile(atPath: target.path, contents: h.raw) else {
                throw BuildError.message("Couldn't create the Inpaint Pro file. Is the storage full?")
            }
            saveResume(resumeURL, index: 0, bytes: written)
        }
        run.index += startIndex
        guard startIndex < h.entries.count else { return }

        let reader = try FileHandle(forReadingFrom: h.url)
        let writer = try FileHandle(forWritingTo: target)
        defer {
            try? reader.close()
            try? writer.close()
        }
        _ = try writer.seekToEnd()
        var stash: [String: Data] = [:]
        let trail = Trail()

        for i in startIndex..<h.entries.count {
            if isCancelled() { throw CancellationError() }
            let e = h.entries[i]
            run.index += 1
            run.inThisRun += 1
            let job: Job? = jobs[e.key]
            let mb = availableMB()
            if mb > 0 && mb < minFreeMB {
                PendingDecode.preNote("paused before layer \(run.index)/\(run.total): \(mb) MB free")
                throw BuildError.lowMemory(mb)
            }
            trail.label = "layer \(run.index)/\(run.total) \(e.key): "
            trail.detailed = run.inThisRun <= detailedLayers || (job != nil && run.patchedDetailed < detailedLayers)
            if job != nil && trail.detailed { run.patchedDetailed += 1 }
            let twentieth = run.index * 20 / max(1, run.total)
            if twentieth != run.lastTwentieth {
                run.lastTwentieth = twentieth
                if !trail.detailed { PendingDecode.preNote("prepare layer \(run.index)/\(run.total) (\(twentieth * 5)%): \(freeText())") }
            }
            let percent = run.index * 100 / max(1, run.total)
            if percent != run.lastPercent {
                run.lastPercent = percent
                progress(Double(run.index) / Double(max(1, run.total)), "layer \(run.index)/\(run.total)")
            }

            let at = h.base + e.start
            guard written <= at else { throw BuildError.message("The model file's layers overlap (\(e.key)).") }
            if written < at {
                try writer.write(contentsOf: Data(count: Int(at - written)))
                written = at
            }
            try autoreleasepool {
                switch job {
                case .some(.quant(let q)):
                    try writeQuant(q, member: e, stash: &stash, run: run, reader: reader, writer: writer, base: h.base,
                                   patch: patch, trail: trail)
                case .some(.plain(let p)):
                    trail.step("read base")
                    if let data = try patchedPlain(p, reader: reader, base: h.base, patch: patch, trail: trail) {
                        try writer.write(contentsOf: data)
                    } else {
                        run.report.unmatched.append("\(p.patch.name) base \(text(p.entry.shape)) patch \(text(p.patch.shape)) (result size differs)")
                        PendingDecode.preNote("unmatched: \(p.patch.name) base \(text(p.entry.shape)) patch \(text(p.patch.shape))")
                        try copyRaw(e, reader: reader, writer: writer, base: h.base)
                    }
                case .none:
                    trail.step("copy")
                    try copyRaw(e, reader: reader, writer: writer, base: h.base)
                }
            }
            Memory.clearCache()
            written = at + UInt64(e.bytes)
            saveResume(resumeURL, index: i + 1, bytes: written)
            trail.step("written · \(freeText())")
        }
    }

    /// Writes one part of a quantized layer. The whole layer (weight + scales + biases) is
    /// computed when its first part comes up; the later parts wait in `stash` (small Data).
    private static func writeQuant(_ q: QuantJob, member e: Entry, stash: inout [String: Data], run: Run,
                                   reader: FileHandle, writer: FileHandle, base: UInt64,
                                   patch: TorchTensorSource, trail: Trail) throws {
        if let ready = stash.removeValue(forKey: e.key) {
            trail.step("from the same layer")
            try writer.write(contentsOf: ready)
            return
        }
        if run.failedStems.contains(q.stem) {
            try copyRaw(e, reader: reader, writer: writer, base: base)
            return
        }
        if let parts = try patchedQuant(q, reader: reader, base: base, patch: patch, trail: trail), let mine = parts[e.key] {
            try writer.write(contentsOf: mine)
            for other in [q.weight, q.scales, q.biases] where other.key != e.key && other.start > e.start {
                stash[other.key] = parts[other.key]
            }
        } else {
            run.failedStems.insert(q.stem)
            let line = "\(q.patch.name) base \(text([q.outDims, q.inDims])) patch \(text(q.patch.shape))"
            run.report.unmatched.append(line + " (requantized size differs)")
            PendingDecode.preNote("unmatched: " + line)
            try copyRaw(e, reader: reader, writer: writer, base: base)
        }
    }

    /// Dequantize → add the patch in float16 → quantize with the same bits and group size.
    /// nil when the result doesn't have the original's exact shapes and sizes.
    private static func patchedQuant(_ q: QuantJob, reader: FileHandle, base: UInt64, patch: TorchTensorSource,
                                     trail: Trail) throws -> [String: Data]? {
        guard let st = mlxType(q.scales.dtype), let bt = mlxType(q.biases.dtype) else { return nil }
        trail.step("read base")
        let wData = try readEntry(q.weight, reader: reader, base: base)
        let sData = try readEntry(q.scales, reader: reader, base: base)
        let bData = try readEntry(q.biases, reader: reader, base: base)
        let w = MLXArray(wData, q.weight.shape, dtype: .uint32)
        let s = MLXArray(sData, q.scales.shape, dtype: st)
        let b = MLXArray(bData, q.biases.shape, dtype: bt)
        let full: MLXArray = dequantized(w, scales: s, biases: b, groupSize: q.groupSize, bits: q.bits, dtype: .float16)
        eval(full)
        trail.step("dequant (\(q.bits)-bit, group \(q.groupSize))")
        let delta: MLXArray = try decodePatch(q.patch, file: patch)
        eval(delta)
        trail.step("read patch")
        let updated: MLXArray = full + delta.reshaped([q.outDims, q.inDims])
        eval(updated)
        trail.step("add")
        let (wq, sq, bqOpt) = quantized(updated, groupSize: q.groupSize, bits: q.bits)
        guard let bq = bqOpt, wq.shape == q.weight.shape, sq.shape == q.scales.shape, bq.shape == q.biases.shape,
              wq.dtype == .uint32 else { return nil }
        let sOut = sq.asType(st)
        let bOut = bq.asType(bt)
        eval(wq, sOut, bOut)
        trail.step("requant")
        let parts: [String: Data] = [q.weight.key: wq.asData(access: .copy).data,
                                     q.scales.key: sOut.asData(access: .copy).data,
                                     q.biases.key: bOut.asData(access: .copy).data]
        for e in [q.weight, q.scales, q.biases] where parts[e.key]?.count != e.bytes { return nil }
        return parts
    }

    /// Float layers: add the change directly (float16; float32 layers stay float32).
    private static func patchedPlain(_ p: PlainJob, reader: FileHandle, base: UInt64, patch: TorchTensorSource,
                                     trail: Trail) throws -> Data? {
        guard let t = mlxType(p.entry.dtype) else { return nil }
        let data = try readEntry(p.entry, reader: reader, base: base)
        let cur = MLXArray(data, p.entry.shape, dtype: t)
        var d: MLXArray = try decodePatch(p.patch, file: patch)
        eval(d)
        trail.step("read patch")
        if p.transpose { d = d.transposed(0, 2, 3, 1) }
        let work: DType = t == .float32 ? .float32 : .float16
        let updated: MLXArray = (cur.asType(work) + d.asType(work).reshaped(p.entry.shape)).asType(t)
        eval(updated)
        trail.step("add")
        let out = updated.asData(access: .copy).data
        return out.count == p.entry.bytes ? out : nil
    }

    /// w1 / 255 · (max − min) + min in float16 (or a plain float change), torch shape.
    private static func decodePatch(_ p: PatchRef, file: TorchTensorSource) throws -> MLXArray {
        let bytes = try file.bytes(p.tensor, name: p.name)
        let n = count(p.shape)
        if !p.packed {
            let t: DType
            switch p.tensor.storage.dtype {
            case .float32: t = .float32
            case .bfloat16: t = .bfloat16
            default: t = .float16
            }
            guard n > 0, bytes.count == n * t.size else { throw BuildError.message("The patch data for “\(p.name)” is cut short.") }
            return MLXArray(bytes, p.shape, dtype: t).asType(.float16)
        }
        guard n > 0, bytes.count == n else { throw BuildError.message("The patch data for “\(p.name)” is cut short.") }
        let w = MLXArray(bytes, p.shape, dtype: .uint8).asType(.float16) / MLXArray(Float(255)).asType(.float16)
        let lo = try rangeArray(p.lo, shape: p.shape, file: file, name: p.name)
        let hi = try rangeArray(p.hi, shape: p.shape, file: file, name: p.name)
        return w * (hi - lo) + lo
    }

    private static func rangeArray(_ v: Any?, shape: [Int], file: TorchTensorSource, name: String) throws -> MLXArray {
        var values: [Float] = []
        if let t = v as? PTensor {
            values = try file.tensor(t, name: name).values
        } else if let v = v, let f = try file.scalar(v, name: name) {
            values = [f]
        }
        let n = count(shape)
        let a: MLXArray
        if values.count == 1 {
            a = MLXArray(values[0])
        } else if values.count == n && n > 0 {
            a = MLXArray(values, shape)
        } else if !shape.isEmpty && values.count == shape[0] && values.count > 0 {
            var s = [Int](repeating: 1, count: shape.count)
            s[0] = values.count
            a = MLXArray(values, s)
        } else {
            throw BuildError.message("The min / max of “\(name)” don't fit.")
        }
        return a.asType(.float16)
    }

    private static func readEntry(_ e: Entry, reader: FileHandle, base: UInt64) throws -> Data {
        let n = e.bytes
        guard n > 0 else { throw BuildError.message("“\(e.key)” is empty.") }
        try reader.seek(toOffset: base + e.start)
        guard let d = try reader.read(upToCount: n), d.count == n else { throw BuildError.message("The model file ended early.") }
        return d
    }

    /// Unchanged layer: copied byte for byte in 16 MB chunks.
    private static func copyRaw(_ e: Entry, reader: FileHandle, writer: FileHandle, base: UInt64) throws {
        guard e.end > e.start else { return }
        try reader.seek(toOffset: base + e.start)
        var offset = e.start
        while offset < e.end {
            let n = Int(min(UInt64(chunkBytes), e.end - offset))
            try autoreleasepool {
                guard let chunk = try reader.read(upToCount: n), chunk.count == n else {
                    throw BuildError.message("The model file ended early.")
                }
                try writer.write(contentsOf: chunk)
            }
            offset += UInt64(n)
        }
    }
}

extension InpaintProBuilder {
    /// "patched 2583 / unmatched 0 layers · 118 s" (written when it was prepared).
    static func summary(_ modelFolder: URL) -> String {
        let url = folder(for: modelFolder).appendingPathComponent(".complete")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? "prepared"
    }
}

extension MLXEngine {
    /// For code that doesn't import MLX.
    static func clearMemoryCache() { Memory.clearCache() }
}
