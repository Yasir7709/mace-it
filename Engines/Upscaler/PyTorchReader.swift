import Foundation
import ZIPFoundation

/// One tensor read from a PyTorch file, as plain Float values (row-major, contiguous).
struct RawTensor {
    let shape: [Int]
    let values: [Float]
}

enum PyTorchReaderError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

/// Reads the weights of a PyTorch `.pth` file (the zip format used since PyTorch 1.6)
/// WITHOUT running any of its code: the pickle is interpreted by a tiny reader that only
/// understands dictionaries, lists, numbers, strings and tensors. Anything else is ignored,
/// so a malicious file can't do anything. Old (pre-zip) .pth files are not supported.
enum PyTorchReader {

    /// Upscaler .pth files are small (17–70 MB); big files are SD checkpoints we don't read.
    static let maxFileSize: Int64 = 400_000_000

    static func readStateDict(url: URL) throws -> [String: RawTensor] {
        let size = AppPaths.sizeOfItem(at: url)
        if size > maxFileSize {
            throw PyTorchReaderError.message("This .pth file is too big to be an upscaler. Stable Diffusion models must be .safetensors files.")
        }
        // pathEncoding: nil is written out so the call isn't ambiguous with the deprecated init?.
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        } catch {
            // The old (pre-1.6) format: read it with the legacy reader.
            let legacy = try LegacyTorchFile(url: url)
            guard let dict = stateDict(in: legacy.root) else {
                throw PyTorchReaderError.message("This .pth file doesn't contain a list of weights.")
            }
            var result: [String: RawTensor] = [:]
            for (index, keyAny) in dict.keys.enumerated() {
                guard let key = keyAny as? String, let tensor = dict.values[index] as? PTensor else { continue }
                result[key] = try legacy.tensor(tensor, name: key)
            }
            if result.isEmpty { throw PyTorchReaderError.message("No weights were found in this .pth file.") }
            return result
        }
        var pklEntry: Entry? = nil
        for entry in archive where entry.path.hasSuffix("data.pkl") {
            pklEntry = entry
            break
        }
        guard let pkl = pklEntry else {
            throw PyTorchReaderError.message("This .pth file has no PyTorch weights inside.")
        }
        let prefix = String(pkl.path.dropLast("data.pkl".count))
        let pickleData = try readEntry(archive, pkl)

        var unpickler = SafeUnpickler(data: pickleData)
        let root = try unpickler.load()
        guard let dict = stateDict(in: root) else {
            throw PyTorchReaderError.message("This .pth file doesn't contain a list of weights.")
        }

        var storageCache: [String: Data] = [:]
        var result: [String: RawTensor] = [:]
        for (index, keyAny) in dict.keys.enumerated() {
            guard let key = keyAny as? String, let tensor = dict.values[index] as? PTensor else { continue }
            let data: Data
            if let cached = storageCache[tensor.storage.key] {
                data = cached
            } else {
                guard let entry = archive[prefix + "data/" + tensor.storage.key] else {
                    throw PyTorchReaderError.message("Weight data for “\(key)” is missing in the .pth file.")
                }
                data = try readEntry(archive, entry)
                storageCache[tensor.storage.key] = data
            }
            result[key] = try makeTensor(tensor, data: data, name: key)
        }
        if result.isEmpty {
            throw PyTorchReaderError.message("No weights were found in this .pth file.")
        }
        return result
    }

    private static func readEntry(_ archive: Archive, _ entry: Entry) throws -> Data {
        var out = Data()
        _ = try archive.extract(entry, skipCRC32: true) { (chunk: Data) in
            out.append(chunk)
        }
        return out
    }

    /// The weights dictionary: the root itself, or inside "params_ema" / "params" /
    /// "state_dict" / "model" (Real-ESRGAN and BasicSR save it that way).
    static func stateDict(in root: Any) -> PDict? {
        guard let dict = root as? PDict else { return nil }
        for wrapper in ["params_ema", "params", "state_dict", "model", "net_g", "_parameters"] {
            if let inner = dict.value(for: wrapper) as? PDict {
                // A pickled module inside a wrapper: its _parameters.
                if let params = inner.value(for: "_parameters") as? PDict { return params }
                return inner
            }
        }
        return dict
    }

    static func makeTensor(_ t: PTensor, data: Data, name: String) throws -> RawTensor {
        let count = t.shape.reduce(1, *)
        // Contiguous (row-major) tensors are read straight; views (other strides, e.g.
        // channels-last or a slice of a bigger storage) are gathered element by element.
        var contiguous = true
        var expected = 1
        for axis in stride(from: t.shape.count - 1, through: 0, by: -1) {
            if t.shape[axis] > 1 && (axis >= t.stride.count || t.stride[axis] != expected) { contiguous = false }
            expected *= t.shape[axis]
        }
        if !contiguous {
            return try gatherStrided(t, data: data, name: name)
        }
        let elementSize: Int
        switch t.storage.dtype {
        case .float32: elementSize = 4
        case .float16, .bfloat16: elementSize = 2
        case .float64: elementSize = 8
        case .uint8: elementSize = 1
        }
        let start = t.offset * elementSize
        let end = start + count * elementSize
        guard start >= 0, end <= data.count else {
            throw PyTorchReaderError.message("The data for “\(name)” is cut short.")
        }
        var values = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.baseAddress!.advanced(by: start)
            switch t.storage.dtype {
            case .float32:
                for i in 0..<count {
                    values[i] = Float(bitPattern: UInt32(littleEndian: base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                }
            case .float16:
                for i in 0..<count {
                    let bits = UInt16(littleEndian: base.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                    values[i] = Float(Float16(bitPattern: bits))
                }
            case .bfloat16:
                for i in 0..<count {
                    let bits = UInt16(littleEndian: base.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                    values[i] = Float(bitPattern: UInt32(bits) << 16)
                }
            case .float64:
                for i in 0..<count {
                    let bits = UInt64(littleEndian: base.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self))
                    values[i] = Float(Double(bitPattern: bits))
                }
            case .uint8:
                for i in 0..<count {
                    values[i] = Float(base.load(fromByteOffset: i, as: UInt8.self))
                }
            }
        }
        return RawTensor(shape: t.shape, values: values)
    }
}

extension PyTorchReader {
    /// A tensor view with any strides: each element is read from offset + Σ index·stride.
    static func gatherStrided(_ t: PTensor, data: Data, name: String) throws -> RawTensor {
        let size: Int
        switch t.storage.dtype {
        case .float32: size = 4
        case .float16, .bfloat16: size = 2
        case .float64: size = 8
        case .uint8: size = 1
        }
        let dims = t.shape
        let strides = t.stride.count == dims.count ? t.stride : dims.indices.map { (i: Int) -> Int in
            dims[(i + 1)...].reduce(1, *)
        }
        let count = dims.reduce(1, *)
        var values = [Float](repeating: 0, count: count)
        var index = [Int](repeating: 0, count: dims.count)
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { throw PyTorchReaderError.message("“\(name)” has no data.") }
            for n in 0..<count {
                var element = t.offset
                for (i, v) in index.enumerated() { element += v * strides[i] }
                let byteOffset = element * size
                guard byteOffset >= 0, byteOffset + size <= raw.count else {
                    throw PyTorchReaderError.message("The data for “\(name)” is cut short.")
                }
                switch t.storage.dtype {
                case .float32:
                    values[n] = Float(bitPattern: UInt32(littleEndian: base.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self)))
                case .float16:
                    values[n] = Float(Float16(bitPattern: UInt16(littleEndian: base.loadUnaligned(fromByteOffset: byteOffset, as: UInt16.self))))
                case .bfloat16:
                    values[n] = Float(bitPattern: UInt32(UInt16(littleEndian: base.loadUnaligned(fromByteOffset: byteOffset, as: UInt16.self))) << 16)
                case .float64:
                    values[n] = Float(Double(bitPattern: UInt64(littleEndian: base.loadUnaligned(fromByteOffset: byteOffset, as: UInt64.self))))
                case .uint8:
                    values[n] = Float(base.load(fromByteOffset: byteOffset, as: UInt8.self))
                }
                // Next index (row-major).
                var axis = dims.count - 1
                while axis >= 0 {
                    index[axis] += 1
                    if index[axis] < dims[axis] { break }
                    index[axis] = 0
                    axis -= 1
                }
            }
        }
        return RawTensor(shape: dims, values: values)
    }

    /// Element size of a storage type.
    static func elementSize(_ type: PStorageType) -> Int {
        switch type {
        case .float32: return 4
        case .float16, .bfloat16: return 2
        case .float64: return 8
        case .uint8: return 1
        }
    }
}

/// The old (before PyTorch 1.6) torch.save format: several pickles in a row (magic number,
/// protocol, system info, the object, the storage keys), then each storage as an 8-byte
/// element count + its raw bytes. The file is memory-mapped; tensors are read on demand.
final class LegacyTorchFile: TorchTensorSource {
    let root: Any
    private let data: Data
    /// Storage key → byte range of its raw data.
    private var ranges: [String: Range<Int>] = [:]

    init(url: URL) throws {
        let d = try Data(contentsOf: url, options: .alwaysMapped)
        data = d
        var offset = 0
        // magic number, protocol version, system info
        for _ in 0..<3 {
            var p = SafeUnpickler(data: d, start: offset)
            _ = try p.load()
            offset = p.position
        }
        var main = SafeUnpickler(data: d, start: offset)
        let object = try main.load()
        offset = main.position
        var keysPickle = SafeUnpickler(data: d, start: offset)
        let keysAny = try keysPickle.load()
        offset = keysPickle.position
        let keys: [String] = ((keysAny as? PList)?.items ?? (keysAny as? PTuple)?.items ?? []).compactMap { (k: Any) -> String? in
            if let s = k as? String { return s }
            if let i = SafeUnpickler.int(k) { return String(i) }
            return nil
        }
        // Element sizes come from the tensors that use each storage.
        var sizes: [String: Int] = [:]
        LegacyTorchFile.collectStorages(object, into: &sizes)
        for key in keys {
            guard offset + 8 <= d.count else { throw PyTorchReaderError.message("The legacy .pth file is cut short.") }
            var count: UInt64 = 0
            for i in 0..<8 { count |= UInt64(d[d.startIndex + offset + i]) << (8 * UInt64(i)) }
            offset += 8
            let bytes = Int(count) * (sizes[key] ?? 4)
            ranges[key] = offset..<(offset + bytes)
            offset += bytes
        }
        root = object
    }

    private static func collectStorages(_ v: Any, into sizes: inout [String: Int]) {
        if let t = v as? PTensor { sizes[t.storage.key] = PyTorchReader.elementSize(t.storage.dtype); return }
        if let d = v as? PDict { for x in d.values { collectStorages(x, into: &sizes) }; return }
        if let l = v as? PList { for x in l.items { collectStorages(x, into: &sizes) }; return }
        if let t = v as? PTuple { for x in t.items { collectStorages(x, into: &sizes) } }
    }

    func tensor(_ t: PTensor, name: String) throws -> RawTensor {
        guard let r = ranges[t.storage.key] else { throw PyTorchReaderError.message("Weight data for “\(name)” is missing.") }
        let slice = data.subdata(in: (data.startIndex + r.lowerBound)..<(data.startIndex + r.upperBound))
        return try PyTorchReader.makeTensor(t, data: slice, name: name)
    }

    func bytes(_ t: PTensor, name: String) throws -> Data {
        guard let r = ranges[t.storage.key] else { throw PyTorchReaderError.message("Weight data for “\(name)” is missing.") }
        let size = PyTorchReader.elementSize(t.storage.dtype)
        let start = r.lowerBound + t.offset * size
        let end = start + t.shape.reduce(1, *) * size
        guard start >= r.lowerBound, end <= r.upperBound else { throw PyTorchReaderError.message("The data for “\(name)” is cut short.") }
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + end))
    }
}

// MARK: - Minimal, safe pickle reader

enum PStorageType {
    case float32, float16, bfloat16, float64, uint8
}

/// Dictionary with reference semantics (pickle fills it after creating it).
final class PDict {
    var keys: [Any] = []
    var values: [Any] = []

    func set(_ key: Any, _ value: Any) {
        if let s = key as? String, let i = keys.firstIndex(where: { ($0 as? String) == s }) {
            values[i] = value
            return
        }
        keys.append(key)
        values.append(value)
    }

    func value(for key: String) -> Any? {
        guard let i = keys.firstIndex(where: { ($0 as? String) == key }) else { return nil }
        return values[i]
    }
}

final class PList {
    var items: [Any] = []
}

struct PTuple { let items: [Any] }
struct PGlobal { let module: String; let name: String }
struct PStorage { let key: String; let dtype: PStorageType }
struct PTensor { let storage: PStorage; let offset: Int; let shape: [Int]; let stride: [Int] }
struct PNone {}
struct PMark {}
/// Something we don't understand (kept as a placeholder, never executed).
struct POpaque {}

struct SafeUnpickler {
    private let bytes: Data
    private var pos = 0
    private var stack: [Any] = []
    private var memo: [Int: Any] = [:]

    init(data: Data, start: Int = 0) {
        bytes = data
        pos = data.startIndex + start
    }

    /// Where the next pickle starts (legacy files hold several in a row).
    var position: Int { pos - bytes.startIndex }

    private func fail(_ text: String) -> PyTorchReaderError {
        PyTorchReaderError.message("The .pth file couldn't be read (\(text)).")
    }

    private mutating func byte() throws -> UInt8 {
        guard pos < bytes.endIndex else { throw fail("unexpected end") }
        let b = bytes[pos]
        pos += 1
        return b
    }

    private mutating func take(_ n: Int) throws -> [UInt8] {
        guard n >= 0, pos + n <= bytes.endIndex else { throw fail("unexpected end") }
        let out = [UInt8](bytes[pos..<(pos + n)])
        pos += n
        return out
    }

    private mutating func uint(_ n: Int) throws -> Int {
        let b = try take(n)
        var v = 0
        for (i, x) in b.enumerated() { v |= Int(x) << (8 * i) }
        return v
    }

    private mutating func line() throws -> String {
        var out: [UInt8] = []
        while true {
            let b = try byte()
            if b == 0x0A { break }
            out.append(b)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private mutating func pop() throws -> Any {
        guard let v = stack.popLast() else { throw fail("empty stack") }
        return v
    }

    /// Everything above the last MARK (the MARK is removed).
    private mutating func popToMark() throws -> [Any] {
        var items: [Any] = []
        while let v = stack.popLast() {
            if v is PMark { return items.reversed() }
            items.append(v)
        }
        throw fail("missing mark")
    }

    static func int(_ v: Any) -> Int? {
        if let i = v as? Int { return i }
        if let b = v as? Bool { return b ? 1 : 0 }
        return nil
    }

    private static func intList(_ v: Any) -> [Int] {
        if let t = v as? PTuple { return t.items.compactMap { int($0) } }
        if let l = v as? PList { return l.items.compactMap { int($0) } }
        return []
    }

    private static func storageType(_ v: Any) -> PStorageType {
        let name = (v as? PGlobal)?.name ?? ""
        switch name {
        case "HalfStorage": return .float16
        case "BFloat16Storage": return .bfloat16
        case "DoubleStorage": return .float64
        case "ByteStorage": return .uint8
        default: return .float32
        }
    }

    /// The only "functions" we understand; nothing is ever really called.
    private func call(_ fn: Any, _ args: [Any]) -> Any {
        guard let g = fn as? PGlobal else { return POpaque() }
        switch (g.module, g.name) {
        case ("collections", "OrderedDict"), ("builtins", "dict"), ("__builtin__", "dict"):
            return PDict()
        case ("torch._utils", "_rebuild_tensor_v2"), ("torch._utils", "_rebuild_tensor"):
            guard args.count >= 4, let storage = args[0] as? PStorage, let offset = SafeUnpickler.int(args[1]) else {
                return POpaque()
            }
            return PTensor(storage: storage, offset: offset,
                           shape: SafeUnpickler.intList(args[2]), stride: SafeUnpickler.intList(args[3]))
        case ("torch._utils", "_rebuild_parameter"), ("torch._utils", "_rebuild_parameter_with_state"):
            if let t = args.first as? PTensor { return t }
            return POpaque()
        default:
            return POpaque()
        }
    }

    private func persistentLoad(_ pid: Any) -> Any {
        guard let t = pid as? PTuple, t.items.count >= 3, (t.items[0] as? String) == "storage" else { return POpaque() }
        let key: String
        if let s = t.items[2] as? String { key = s } else if let i = t.items[2] as? Int { key = String(i) } else { return POpaque() }
        return PStorage(key: key, dtype: SafeUnpickler.storageType(t.items[1]))
    }

    private mutating func setItems(_ pairs: [Any], into target: Any) {
        guard let dict = target as? PDict else { return }
        var i = 0
        while i + 1 < pairs.count {
            dict.set(pairs[i], pairs[i + 1])
            i += 2
        }
    }

    mutating func load() throws -> Any {
        var steps = 0
        while true {
            steps += 1
            if steps > 50_000_000 { throw fail("too long") }
            let op = try byte()
            switch op {
            case 0x80: _ = try byte()                                  // PROTO
            case 0x95: _ = try take(8)                                 // FRAME
            case 0x2E: return try pop()                                // STOP
            case 0x7D: stack.append(PDict())                           // EMPTY_DICT
            case 0x5D: stack.append(PList())                           // EMPTY_LIST
            case 0x29: stack.append(PTuple(items: []))                 // EMPTY_TUPLE
            case 0x8F: stack.append(PList())                           // EMPTY_SET
            case 0x28: stack.append(PMark())                           // MARK
            case 0x4E: stack.append(PNone())                           // NONE
            case 0x88: stack.append(true)                              // NEWTRUE
            case 0x89: stack.append(false)                             // NEWFALSE
            case 0x4B: stack.append(Int(try byte()))                   // BININT1
            case 0x4D: stack.append(try uint(2))                       // BININT2
            case 0x4A:                                                 // BININT (signed)
                let v = try uint(4)
                stack.append(Int(Int32(truncatingIfNeeded: v)))
            case 0x8A:                                                 // LONG1
                let n = Int(try byte())
                let b = try take(n)
                var v = 0
                for (i, x) in b.prefix(8).enumerated() { v |= Int(x) << (8 * i) }
                if n > 0 && n < 8 && (b[n - 1] & 0x80) != 0 { v -= 1 << (8 * n) }
                stack.append(v)
            case 0x47:                                                 // BINFLOAT (big-endian)
                let b = try take(8)
                var bits: UInt64 = 0
                for x in b { bits = (bits << 8) | UInt64(x) }
                stack.append(Double(bitPattern: bits))
            case 0x58:                                                 // BINUNICODE
                let n = try uint(4)
                stack.append(String(decoding: try take(n), as: UTF8.self))
            case 0x8C:                                                 // SHORT_BINUNICODE
                let n = Int(try byte())
                stack.append(String(decoding: try take(n), as: UTF8.self))
            case 0x8D:                                                 // BINUNICODE8
                let n = try uint(8)
                stack.append(String(decoding: try take(n), as: UTF8.self))
            case 0x54:                                                 // BINSTRING
                let n = try uint(4)
                stack.append(String(decoding: try take(n), as: UTF8.self))
            case 0x55:                                                 // SHORT_BINSTRING
                let n = Int(try byte())
                stack.append(String(decoding: try take(n), as: UTF8.self))
            case 0x42:                                                 // BINBYTES
                let n = try uint(4)
                stack.append(Data(try take(n)))
            case 0x43:                                                 // SHORT_BINBYTES
                let n = Int(try byte())
                stack.append(Data(try take(n)))
            case 0x63:                                                 // GLOBAL
                let module = try line()
                let name = try line()
                stack.append(PGlobal(module: module, name: name))
            case 0x93:                                                 // STACK_GLOBAL
                let name = try pop() as? String ?? ""
                let module = try pop() as? String ?? ""
                stack.append(PGlobal(module: module, name: name))
            case 0x71: memo[Int(try byte())] = stack.last ?? PNone()   // BINPUT
            case 0x72: memo[try uint(4)] = stack.last ?? PNone()       // LONG_BINPUT
            case 0x94: memo[memo.count] = stack.last ?? PNone()        // MEMOIZE
            case 0x68: stack.append(memo[Int(try byte())] ?? PNone())  // BINGET
            case 0x6A: stack.append(memo[try uint(4)] ?? PNone())      // LONG_BINGET
            case 0x74: stack.append(PTuple(items: try popToMark()))    // TUPLE
            case 0x85: stack.append(PTuple(items: [try pop()]))        // TUPLE1
            case 0x86:                                                 // TUPLE2
                let b = try pop(); let a = try pop()
                stack.append(PTuple(items: [a, b]))
            case 0x87:                                                 // TUPLE3
                let c = try pop(); let b = try pop(); let a = try pop()
                stack.append(PTuple(items: [a, b, c]))
            case 0x6C: let items = try popToMark(); let l = PList(); l.items = items; stack.append(l) // LIST
            case 0x64: let items = try popToMark(); let d = PDict(); setItems(items, into: d); stack.append(d) // DICT
            case 0x52, 0x81:                                           // REDUCE, NEWOBJ
                let args = try pop()
                let fn = try pop()
                stack.append(call(fn, (args as? PTuple)?.items ?? []))
            case 0x51:                                                 // BINPERSID
                let pid = try pop()
                stack.append(persistentLoad(pid))
            case 0x73:                                                 // SETITEM
                let value = try pop(); let key = try pop()
                if let target = stack.last { setItems([key, value], into: target) }
            case 0x75:                                                 // SETITEMS
                let items = try popToMark()
                if let target = stack.last { setItems(items, into: target) }
            case 0x61:                                                 // APPEND
                let value = try pop()
                if let l = stack.last as? PList { l.items.append(value) }
            case 0x65, 0x90:                                           // APPENDS, ADDITEMS
                let items = try popToMark()
                if let l = stack.last as? PList { l.items.append(contentsOf: items) }
            case 0x62:                                                 // BUILD
                // A pickled nn.Module / object becomes its state (__dict__); nothing runs.
                let state = try pop()
                if stack.last is POpaque {
                    if let d = state as? PDict {
                        stack[stack.count - 1] = d
                    } else if let t = state as? PTuple, let d = t.items.first(where: { $0 is PDict }) {
                        stack[stack.count - 1] = d
                    }
                }
            case 0x30: _ = try pop()                                   // POP
            case 0x31: _ = try popToMark()                             // POP_MARK
            case 0x32: if let top = stack.last { stack.append(top) }   // DUP
            default:
                throw fail("unsupported instruction \(op)")
            }
        }
    }
}

// MARK: - Lazy reading (big files: tensors are read one at a time, on demand)

/// A PyTorch file (zip or legacy) whose tensors are read one at a time, on demand.
protocol TorchTensorSource: AnyObject {
    var root: Any { get }
    func tensor(_ t: PTensor, name: String) throws -> RawTensor
    /// Only this tensor's raw bytes (contiguous), read from disk on demand; the rest of
    /// its storage is never held in memory.
    func bytes(_ t: PTensor, name: String) throws -> Data
}

/// Stops a zip extract early once the wanted bytes are in.
struct EnoughBytes: Error {}

extension TorchTensorSource {
    /// A number stored as a tensor (one value) or as a plain float / int.
    func scalar(_ v: Any, name: String) throws -> Float? {
        if let d = v as? Double { return Float(d) }
        if let i = SafeUnpickler.int(v) { return Float(i) }
        if let t = v as? PTensor {
            let raw = try tensor(t, name: name)
            return raw.values.first
        }
        return nil
    }
}

enum TorchFiles {
    /// Zip format first, then the legacy format.
    static func open(_ url: URL) throws -> TorchTensorSource {
        if let zip = try? LazyTorchFile(url: url) { return zip }
        return try LegacyTorchFile(url: url)
    }
}

/// A PyTorch zip file whose pickle has been read, but whose tensors are only read when
/// asked for (one at a time), so a 1.3 GB file never sits in memory whole.
final class LazyTorchFile: TorchTensorSource {
    let archive: Archive
    let prefix: String
    /// The pickle's top-level object (usually a PDict).
    let root: Any
    /// Every file in the zip by path, read once (looking an entry up in the zip itself walks
    /// the whole directory each time).
    private var index: [String: Entry] = [:]

    init(url: URL) throws {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        } catch {
            throw PyTorchReaderError.message("This file isn't a PyTorch zip file.")
        }
        var pklEntry: Entry? = nil
        var all: [String: Entry] = [:]
        for entry in archive {
            all[entry.path] = entry
            if pklEntry == nil && entry.path.hasSuffix("data.pkl") { pklEntry = entry }
        }
        guard let pkl = pklEntry else { throw PyTorchReaderError.message("This file has no PyTorch data inside.") }
        var pickleData = Data()
        _ = try archive.extract(pkl, skipCRC32: true) { (chunk: Data) in pickleData.append(chunk) }
        var unpickler = SafeUnpickler(data: pickleData)
        self.root = try unpickler.load()
        self.archive = archive
        self.prefix = String(pkl.path.dropLast("data.pkl".count))
        self.index = all
    }

    private func storageEntry(_ t: PTensor) -> Entry? {
        index[prefix + "data/" + t.storage.key] ?? archive[prefix + "data/" + t.storage.key]
    }

    /// The values of one tensor (Float; uint8 values come out as 0…255).
    func tensor(_ t: PTensor, name: String) throws -> RawTensor {
        guard let entry = storageEntry(t) else {
            throw PyTorchReaderError.message("Weight data for “\(name)” is missing.")
        }
        var data = Data()
        _ = try archive.extract(entry, skipCRC32: true) { (chunk: Data) in data.append(chunk) }
        return try PyTorchReader.makeTensor(t, data: data, name: name)
    }

    func bytes(_ t: PTensor, name: String) throws -> Data {
        guard let entry = storageEntry(t) else {
            throw PyTorchReaderError.message("Weight data for “\(name)” is missing.")
        }
        let size = PyTorchReader.elementSize(t.storage.dtype)
        let count = t.shape.reduce(1, *)
        let start = t.offset * size
        let end = start + count * size
        var out = Data()
        out.reserveCapacity(max(0, end - start))
        var position = 0
        do {
            _ = try archive.extract(entry, skipCRC32: true) { (chunk: Data) in
                let chunkStart = position
                let chunkEnd = position + chunk.count
                position = chunkEnd
                let lo = max(start, chunkStart), hi = min(end, chunkEnd)
                if lo < hi {
                    let base = chunk.startIndex
                    out.append(chunk[(base + lo - chunkStart)..<(base + hi - chunkStart)])
                }
                if chunkEnd >= end { throw EnoughBytes() }
            }
        } catch is EnoughBytes {
            // Got what we needed; the rest of the storage is never read.
        }
        guard out.count == end - start else { throw PyTorchReaderError.message("The data for “\(name)” is cut short.") }
        return out
    }
}
