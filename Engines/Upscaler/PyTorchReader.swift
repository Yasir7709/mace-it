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
            throw PyTorchReaderError.message("This .pth file uses the old PyTorch format, which isn't supported. Look for a .safetensors version or a newer .pth.")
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
    private static func stateDict(in root: Any) -> PDict? {
        guard let dict = root as? PDict else { return nil }
        for wrapper in ["params_ema", "params", "state_dict", "model", "net_g"] {
            if let inner = dict.value(for: wrapper) as? PDict { return inner }
        }
        return dict
    }

    static func makeTensor(_ t: PTensor, data: Data, name: String) throws -> RawTensor {
        let count = t.shape.reduce(1, *)
        // Only contiguous (row-major) tensors, which is how weights are always saved.
        var expected = 1
        for axis in stride(from: t.shape.count - 1, through: 0, by: -1) {
            if t.shape[axis] > 1 && t.stride[axis] != expected {
                throw PyTorchReaderError.message("“\(name)” is stored in an unusual layout that isn't supported.")
            }
            expected *= t.shape[axis]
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
    private let bytes: [UInt8]
    private var pos = 0
    private var stack: [Any] = []
    private var memo: [Int: Any] = [:]

    init(data: Data) {
        bytes = [UInt8](data)
    }

    private func fail(_ text: String) -> PyTorchReaderError {
        PyTorchReaderError.message("The .pth file couldn't be read (\(text)).")
    }

    private mutating func byte() throws -> UInt8 {
        guard pos < bytes.count else { throw fail("unexpected end") }
        let b = bytes[pos]
        pos += 1
        return b
    }

    private mutating func take(_ n: Int) throws -> [UInt8] {
        guard n >= 0, pos + n <= bytes.count else { throw fail("unexpected end") }
        let out = Array(bytes[pos..<(pos + n)])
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
            case 0x62:                                                 // BUILD: state is ignored
                _ = try pop()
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

/// A PyTorch zip file whose pickle has been read, but whose tensors are only read when
/// asked for (one at a time), so a 1.3 GB file never sits in memory whole.
final class LazyTorchFile {
    let archive: Archive
    let prefix: String
    /// The pickle's top-level object (usually a PDict).
    let root: Any

    init(url: URL) throws {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        } catch {
            throw PyTorchReaderError.message("This file isn't a PyTorch zip file.")
        }
        var pklEntry: Entry? = nil
        for entry in archive where entry.path.hasSuffix("data.pkl") {
            pklEntry = entry
            break
        }
        guard let pkl = pklEntry else { throw PyTorchReaderError.message("This file has no PyTorch data inside.") }
        var pickleData = Data()
        _ = try archive.extract(pkl, skipCRC32: true) { (chunk: Data) in pickleData.append(chunk) }
        var unpickler = SafeUnpickler(data: pickleData)
        self.root = try unpickler.load()
        self.archive = archive
        self.prefix = String(pkl.path.dropLast("data.pkl".count))
    }

    /// The values of one tensor (Float; uint8 values come out as 0…255).
    func tensor(_ t: PTensor, name: String) throws -> RawTensor {
        guard let entry = archive[prefix + "data/" + t.storage.key] else {
            throw PyTorchReaderError.message("Weight data for “\(name)” is missing.")
        }
        var data = Data()
        _ = try archive.extract(entry, skipCRC32: true) { (chunk: Data) in data.append(chunk) }
        return try PyTorchReader.makeTensor(t, data: data, name: name)
    }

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
