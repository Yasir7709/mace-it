import Foundation
import MLX

/// Builds the Inpaint Pro (Fooocus) version of an SDXL model's UNet ON DISK, once, with
/// nothing else loaded. The patched file has exactly the same layout as the original (same
/// names, dtypes, shapes, byte offsets), so the original header is copied and each tensor
/// is written at its own place: unchanged tensors are copied byte for byte, patched ones are
/// computed one layer at a time (read base layer → dequantize → add the patch delta, read
/// lazily → quantize to the same bits → write → free). Never more than one layer in memory.
/// Interrupted? It resumes from the layers already written.
enum InpaintProBuilder {
    struct Report {
        var total = 0
        var mapped = 0
        var unmatched: [String] = []
        var seconds: Double = 0
        var ok: Bool { total > 0 && unmatched.isEmpty }
    }

    enum BuildError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): return m }
        }
    }

    private static let marker = ".complete"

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

    // MARK: Building

    private struct Entry {
        let key: String
        let dtype: String
        let shape: [Int]
        let start: UInt64
        let end: UInt64
    }

    /// Reads a .safetensors header: tensors (sorted by offset), raw header bytes, data start.
    private static func header(_ url: URL) throws -> (entries: [Entry], raw: Data, base: UInt64) {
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
                  let shape = info["shape"] as? [Int], let offs = info["data_offsets"] as? [NSNumber], offs.count == 2 else { continue }
            entries.append(Entry(key: key, dtype: dtype, shape: shape, start: offs[0].uint64Value, end: offs[1].uint64Value))
        }
        entries.sort { $0.start < $1.start }
        return (entries, lenData + json, 8 + length)
    }

    /// Builds (or resumes) the patched UNet for `modelFolder`. `progress(fraction, text)`.
    static func build(modelFolder: URL, patchFolder: URL, isCancelled: () -> Bool,
                      progress: (Double, String) -> Void) throws -> Report {
        let started = Date()
        let shards = SDXLConverter.files(.unet, in: modelFolder)
        guard !shards.isEmpty else { throw BuildError.message("This model has no converted UNet. Convert it for MLX first.") }
        let out = folder(for: modelFolder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // The patch: our parameter name → its packed change (read lazily, one at a time).
        let patch = try TorchFiles.open(patchFolder.appendingPathComponent(InpaintPro.patchFile))
        guard let dict = patch.root as? PDict else { throw BuildError.message("The Inpaint Pro patch has an unexpected layout.") }
        var byOurName: [String: (key: String, value: Any)] = [:]
        var report = Report()
        for (i, keyAny) in dict.keys.enumerated() {
            guard let key = keyAny as? String else { continue }
            report.total += 1
            if let ours = InpaintPro.ourName(key) { byOurName[ours] = (key, dict.values[i]) } else { report.unmatched.append(key) }
        }
        var used = Set<String>()

        var headers: [(url: URL, entries: [Entry], raw: Data, base: UInt64)] = []
        var totalEntries = 0
        for s in shards {
            let h = try header(s)
            headers.append((s, h.entries, h.raw, h.base))
            totalEntries += h.entries.count
        }
        var doneCount = 0
        var lastTenth = -1
        for (shardURL, entries, raw, base) in headers {
            let target = out.appendingPathComponent(shardURL.lastPathComponent)
            let progressURL = out.appendingPathComponent(shardURL.lastPathComponent + ".progress")
            var done: Set<String> = Set((try? String(contentsOf: progressURL, encoding: .utf8))?
                .split(separator: "\n").map(String.init) ?? [])
            let totalBytes = base + (entries.last?.end ?? 0)
            if !FileManager.default.fileExists(atPath: target.path) || done.isEmpty {
                FileManager.default.createFile(atPath: target.path, contents: raw)
                let w = try FileHandle(forWritingTo: target)
                try w.truncate(atOffset: totalBytes)
                try w.close()
                done = []
            }
            let reader = try FileHandle(forReadingFrom: shardURL)
            let writer = try FileHandle(forWritingTo: target)
            defer { try? reader.close(); try? writer.close() }
            var arrays: [String: MLXArray] = try loadArrays(url: shardURL)   // lazy: read on use
            let names = Set(entries.map { $0.key })
            let byKey: [String: Entry] = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })

            func write(_ a: MLXArray, _ e: Entry) throws {
                let data = a.asData(access: .copy).data
                guard UInt64(data.count) == e.end - e.start else {
                    throw BuildError.message("“\(e.key)” changed size while patching.")
                }
                try writer.seek(toOffset: base + e.start)
                try writer.write(contentsOf: data)
            }
            func copyRaw(_ e: Entry) throws {
                var offset = e.start
                while offset < e.end {
                    let n = Int(min(UInt64(32 << 20), e.end - offset))
                    try reader.seek(toOffset: base + offset)
                    guard let chunk = try reader.read(upToCount: n), chunk.count == n else {
                        throw BuildError.message("The model file ended early.")
                    }
                    try writer.seek(toOffset: base + offset)
                    try writer.write(contentsOf: chunk)
                    offset += UInt64(n)
                }
            }

            for e in entries {
                if isCancelled() { throw CancellationError() }
                doneCount += 1
                let tenth = doneCount * 10 / max(1, totalEntries)
                if tenth != lastTenth {
                    lastTenth = tenth
                    PendingDecode.preNote("prepare layer \(doneCount)/\(totalEntries): \(PendingDecode.free())")
                    try? done.joined(separator: "\n").write(to: progressURL, atomically: true, encoding: .utf8)
                }
                progress(Double(doneCount) / Double(max(1, totalEntries)), "layer \(doneCount)/\(totalEntries)")
                if done.contains(e.key) { arrays[e.key] = nil; continue }
                // Quantized linear: weight (packed) + scales + biases are patched together.
                let isQuantWeight = e.key.hasSuffix(".weight") && names.contains(String(e.key.dropLast(7)) + ".scales")
                if isQuantWeight, let p = byOurName[e.key] {
                    let stem = String(e.key.dropLast(7))
                    guard let w = arrays[e.key], let s = arrays[stem + ".scales"], let b = arrays[stem + ".biases"],
                          let es = byKey[stem + ".scales"], let eb = byKey[stem + ".biases"] else {
                        report.unmatched.append(p.key)
                        continue
                    }
                    let inDims = s.dim(-1) * SDXL.groupSize
                    let bits = w.dim(-1) * 32 / max(1, inDims)
                    let delta = try decodeDelta(p.value, file: patch, name: p.key)
                    let full = dequantized(w, scales: s, biases: b, groupSize: SDXL.groupSize, bits: bits)
                    let d = delta.reshaped([full.dim(0), -1])
                    guard d.shape == full.shape else { report.unmatched.append(p.key + " (shape)"); try copyRaw(e); continue }
                    let updated = (full.asType(.float32) + d).asType(.float16)
                    let (wq, sq, bq) = quantized(updated, groupSize: SDXL.groupSize, bits: bits)
                    try write(wq, e)
                    try write(sq.asType(s.dtype), es)
                    if let bq = bq { try write(bq.asType(b.dtype), eb) }
                    done.formUnion([e.key, es.key, eb.key])
                    used.insert(e.key)
                    report.mapped += 1
                    arrays[e.key] = nil; arrays[es.key] = nil; arrays[eb.key] = nil
                } else if let p = byOurName[e.key], !e.key.hasSuffix(".scales"), !e.key.hasSuffix(".biases"),
                          let cur = arrays[e.key] {
                    var d = try decodeDelta(p.value, file: patch, name: p.key)
                    if d.ndim == 4 && cur.ndim == 4 { d = d.transposed(0, 2, 3, 1) }
                    guard d.size == cur.size else { report.unmatched.append(p.key + " (shape)"); try copyRaw(e); continue }
                    let updated = (cur.asType(.float32) + d.reshaped(cur.shape)).asType(cur.dtype)
                    try write(updated, e)
                    done.insert(e.key)
                    used.insert(e.key)
                    report.mapped += 1
                    arrays[e.key] = nil
                } else {
                    try copyRaw(e)
                    done.insert(e.key)
                    // Scales / biases stay available (lazy, not read) for their weight, which may
                    // come later in the file and be patched.
                    if !e.key.hasSuffix(".scales") && !e.key.hasSuffix(".biases") { arrays[e.key] = nil }
                }
                Memory.clearCache()
            }
            try? done.joined(separator: "\n").write(to: progressURL, atomically: true, encoding: .utf8)
        }
        // Patch layers that never found a place in the model.
        for (ours, p) in byOurName where !used.contains(ours) { report.unmatched.append(p.key) }
        report.seconds = Date().timeIntervalSince(started)
        guard report.ok else {
            deletePrepared(modelFolder)
            return report
        }
        for s in shards { try? FileManager.default.removeItem(at: out.appendingPathComponent(s.lastPathComponent + ".progress")) }
        let info = "patched \(report.mapped) / unmatched 0 layers · \(Int(report.seconds)) s"
        try? info.write(to: out.appendingPathComponent(marker), atomically: true, encoding: .utf8)
        return report
    }

    /// w1 / 255 · (max − min) + min for one packed patch entry.
    private static func decodeDelta(_ value: Any, file: TorchTensorSource, name: String) throws -> MLXArray {
        guard let t = value as? PTuple, t.items.count >= 3, let w1 = t.items[0] as? PTensor else {
            throw BuildError.message("“\(name)” isn't a packed change.")
        }
        let raw = try file.tensor(w1, name: name)
        return try InpaintPro.decode(raw, min: t.items[1], max: t.items[2], file: file, name: name)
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
