// Header.swift - reading a GGUF file's header (metadata and tensor table) from a mapped file.
//
// The file is mapped, not read: walking a 250k-entry vocabulary is then a loop over memory, and
// none of the tensor data is touched. The mapping is shared (MAP_SHARED): a private mapping of a
// file that a running llama-server holds mapped took seconds to fault in, against milliseconds
// shared. Every read is checked against the mapped length and every size computation for
// overflow, as the files come from the internet; a malformed file throws, never reads past the
// end.

import Darwin

struct GGUFError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// GGUF metadata value types (gguf.h). 8 (string) and 9 (array) are walked; the rest are fixed size.
let typeString: UInt32 = 8
let typeArray: UInt32 = 9
let intTypes: Set<UInt32> = [0, 1, 2, 3, 4, 5, 10, 11]
let shortArray: UInt64 = 1024        // integer arrays up to this length keep their elements
let maxArrayNesting = 64             // arrays of arrays deeper than this are refused, not recursed

func scalarSize(_ type: UInt32) -> Int? {
    switch type {
    case 0, 1, 7: return 1
    case 2, 3: return 2
    case 4, 5, 6: return 4
    case 10, 11, 12: return 8
    default: return nil
    }
}

/// An array value: its element type and length, and the elements of a short integer array
/// (else nil): the table's fit needs the PLE head offsets and sizes.
struct GGUFArray {
    let elemType: UInt32
    let length: UInt64
    let values: [Int]?
}

/// A metadata value. Integers of every width are Int; a u64 above Int.max is bigUInt.
enum Value {
    case int(Int)
    case bigUInt(UInt64)
    case float(Double)
    case bool(Bool)
    case string(String)
    case array(GGUFArray)
}

/// A count, as Python's int_value read it: any integer type, never a bool or a float.
func intValue(_ value: Value?) -> Int? {
    switch value {
    case .int(let i): return i
    case .bigUInt: return Int.max
    default: return nil
    }
}

func stringValue(_ value: Value?) -> String? {
    if case .string(let s) = value { return s }
    return nil
}

func arrayValue(_ value: Value?) -> GGUFArray? {
    if case .array(let a) = value { return a }
    return nil
}

/// Equality of two values the way the Python reader compared them: absent equals absent,
/// numbers by value (a bool as 0 or 1), strings by text, and two arrays never.
func sameValue(_ a: Value?, _ b: Value?) -> Bool {
    func number(_ v: Value) -> Double? {
        switch v {
        case .int(let i): return Double(i)
        case .bigUInt(let u): return Double(u)
        case .float(let f): return f
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }
    switch (a, b) {
    case (nil, nil): return true
    case (nil, _), (_, nil): return false
    case (.string(let x)?, .string(let y)?): return x.bytesEqual(y)
    case (.int(let x)?, .int(let y)?): return x == y
    case (.bigUInt(let x)?, .bigUInt(let y)?): return x == y
    case (.array?, _), (_, .array?): return false
    case (let x?, let y?):
        guard let p = number(x), let q = number(y) else { return false }
        return p == q
    }
}

/// A file mapped read-only for as long as this object lives.
final class MappedFile {
    let base: UnsafeRawPointer
    let count: Int

    init(path: String) throws {
        // O_NONBLOCK: a named pipe called *.gguf would otherwise block here until something wrote
        // to it; it is refused below as not a regular file. A regular file ignores the flag.
        let fd = open(path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { throw GGUFError("\(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw GGUFError("\(path): \(String(cString: strerror(errno)))") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw GGUFError("\(path): not a regular file") }
        guard info.st_size > 0 else { throw GGUFError("\(path): cannot map an empty file") }
        guard let count = Int(exactly: info.st_size) else { throw GGUFError("\(path): too large") }
        guard let mapped = mmap(nil, count, PROT_READ, MAP_SHARED, fd, 0), mapped != MAP_FAILED else {
            throw GGUFError("\(path): \(String(cString: strerror(errno)))")
        }
        self.base = UnsafeRawPointer(mapped)
        self.count = count
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: base), count)
    }
}

/// A position in a mapped file; every read is checked against the file's length.
struct Cursor {
    let file: MappedFile
    var pos: Int

    init(_ file: MappedFile, at pos: Int = 0) {
        self.file = file
        self.pos = pos
    }

    @inline(__always) func need(_ n: Int) throws {
        guard n >= 0, pos <= file.count, n <= file.count - pos else { throw GGUFError("truncated") }
    }

    /// Advances past n bytes, which must be in the file.
    @inline(__always) mutating func skip(_ n: Int) throws {
        try need(n)
        pos += n
    }

    @inline(__always) mutating func load<T: FixedWidthInteger>(_: T.Type) throws -> T {
        try need(MemoryLayout<T>.size)
        let v = file.base.loadUnaligned(fromByteOffset: pos, as: T.self)
        pos += MemoryLayout<T>.size
        return T(littleEndian: v)
    }

    mutating func u32() throws -> UInt32 { try load(UInt32.self) }
    mutating func u64() throws -> UInt64 { try load(UInt64.self) }

    /// A byte count from the file as an Int, refused when it cannot be one.
    mutating func length() throws -> Int {
        guard let n = Int(exactly: try u64()) else { throw GGUFError("truncated string") }
        return n
    }

    mutating func string() throws -> String {
        let n = try length()
        guard n <= file.count - pos else { throw GGUFError("truncated string") }
        let bytes = UnsafeRawBufferPointer(start: file.base + pos, count: n)
        pos += n
        return String(decoding: bytes, as: UTF8.self)       // invalid UTF-8 becomes U+FFFD
    }

    mutating func skipString() throws {
        let n = try length()
        guard n <= file.count - pos else { throw GGUFError("truncated string") }
        pos += n
    }

    mutating func scalar(_ type: UInt32) throws -> Value {
        switch type {
        case 0: return .int(Int(try load(UInt8.self)))
        case 1: return .int(Int(try load(Int8.self)))
        case 2: return .int(Int(try load(UInt16.self)))
        case 3: return .int(Int(try load(Int16.self)))
        case 4: return .int(Int(try load(UInt32.self)))
        case 5: return .int(Int(try load(Int32.self)))
        case 6: return .float(Double(Float(bitPattern: try load(UInt32.self))))
        case 7: return .bool(try load(UInt8.self) != 0)
        case 10:
            let u = try load(UInt64.self)
            if let i = Int(exactly: u) { return .int(i) }
            return .bigUInt(u)
        case 11: return .int(Int(try load(Int64.self)))
        case 12: return .float(Double(bitPattern: try load(UInt64.self)))
        default: throw GGUFError("unknown metadata type \(type)")
        }
    }

    mutating func value(_ type: UInt32, depth: Int = 0) throws -> Value {
        if type == typeString { return .string(try string()) }
        if type == typeArray {
            guard depth < maxArrayNesting else { throw GGUFError("arrays nested too deep") }
            let elem = try u32()
            let n = try u64()
            if let size = scalarSize(elem) {
                let (bytes, overflow) = n.multipliedReportingOverflow(by: UInt64(size))
                guard !overflow, let total = Int(exactly: bytes) else { throw GGUFError("truncated array") }
                try need(total)
                var values: [Int]? = nil
                if intTypes.contains(elem) && n <= shortArray {
                    var kept: [Int] = []
                    kept.reserveCapacity(Int(n))
                    for _ in 0..<n { kept.append(intValue(try scalar(elem)) ?? 0) }
                    values = kept
                    return .array(GGUFArray(elemType: elem, length: n, values: values))
                }
                pos += total
                return .array(GGUFArray(elemType: elem, length: n, values: values))
            }
            var i: UInt64 = 0
            if elem == typeString {
                while i < n { try skipString(); i += 1 }
            } else {                                         // nested arrays: walked, kept as nothing
                while i < n { _ = try value(elem, depth: depth + 1); i += 1 }
            }
            return .array(GGUFArray(elemType: elem, length: n, values: nil))
        }
        return try scalar(type)
    }
}

let tokensKey = "tokenizer.ggml.tokens"
let archKey = "general.architecture"

/// One part's metadata (key -> value, and the keys in file order), tensors ((data offset, name),
/// in file order) and each tensor's shape (name -> (dimensions, GGML type)); also the mapped
/// file and where in it the vocabulary's strings start (tokensAt: the offset of the first
/// string, or nil), for the drafter's vocabulary check.
final class Header {
    let file: MappedFile
    let path: String
    var metadata: [String: Value] = [:]
    var keys: [String] = []
    var tensors: [(offset: UInt64, name: String)] = []
    var shapes: [String: (dims: [UInt64], type: UInt32)] = [:]
    var dataSize = 0
    var tokensAt: Int? = nil

    init(file: MappedFile, path: String) {
        self.file = file
        self.path = path
    }

    func set(_ key: String, _ value: Value) {
        if metadata.updateValue(value, forKey: key) == nil { keys.append(key) }
    }
}

/// Parses up to the end of the tensor table; with `until`, stops at that key and returns its
/// value (nil when the file has no such key) without a header.
private func parse(_ file: MappedFile, path: String, until: String?) throws -> (Header?, Value?) {
    guard file.count >= 4,
          file.base.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == UInt32(littleEndian: 0x4655_4747) else {
        throw GGUFError("not a GGUF file")
    }
    var c = Cursor(file, at: 4)
    let version = try c.u32()
    guard version == 2 || version == 3 else {        // v1 used 32-bit counts; big-endian reads huge
        throw GGUFError("unsupported GGUF version \(version)")
    }
    let nTensors = try c.u64()
    let nKV = try c.u64()
    let header = Header(file: file, path: path)
    var i: UInt64 = 0
    while i < nKV {
        let key = try c.string()
        let type = try c.u32()
        if key == tokensKey && type == typeArray {
            header.tokensAt = c.pos + 12                 // past the element type and the count
        }
        let value = try c.value(type)
        header.set(key, value)
        if let until = until, key.bytesEqual(until) { return (nil, value) }
        i += 1
    }
    if until != nil { return (nil, nil) }
    i = 0
    while i < nTensors {
        let name = try c.string()
        let nDims = try c.u32()
        guard nDims <= 8 else { throw GGUFError("tensor \(name) has \(nDims) dimensions") }   // GGML_MAX_DIMS is 4
        var dims: [UInt64] = []
        for _ in 0..<nDims { dims.append(try c.u64()) }
        let type = try c.u32()
        let offset = try c.u64()
        header.shapes[name] = (dims, type)
        header.tensors.append((offset, name))
        i += 1
    }
    var alignment = intValue(header.metadata["general.alignment"]) ?? 32
    if alignment <= 0 { alignment = 32 }
    let rest = c.pos % alignment
    let (dataStart, overflow) = c.pos.addingReportingOverflow(rest == 0 ? 0 : alignment - rest)
    header.dataSize = overflow ? Int.min : file.count - dataStart
    return (header, nil)
}

func readHeader(_ path: String) throws -> Header {
    let file = try MappedFile(path: path)
    return try parse(file, path: path, until: nil).0!
}

/// The value of key, read only as far as that key, or nil. For screening files before reading a
/// whole header: converters write general.architecture first and the architecture's own keys
/// before the vocabulary.
func peek(_ path: String, _ key: String) throws -> Value? {
    let file = try MappedFile(path: path)
    return try parse(file, path: path, until: key).1
}

/// The number of tensors, from the first 24 bytes alone.
func tensorCount(_ path: String) throws -> UInt64 {
    let fd = open(path, O_RDONLY | O_NONBLOCK)          // a named pipe: no wait, a short read
    guard fd >= 0 else { throw GGUFError("\(path): \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    var head = [UInt8](repeating: 0, count: 24)
    let got = head.withUnsafeMutableBytes { read(fd, $0.baseAddress, 24) }
    guard got == 24, head[0] == 0x47, head[1] == 0x47, head[2] == 0x55, head[3] == 0x46 else {
        throw GGUFError("not a GGUF file")
    }
    return head.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }
}

/// The offset just past `count` GGUF strings starting at `pos`.
func stringEnd(_ file: MappedFile, _ pos: Int, _ count: Int) throws -> Int {
    var c = Cursor(file, at: pos)
    for _ in 0..<max(count, 0) { try c.skipString() }
    return c.pos
}

/// Text tests by code point, as the Python reader made them. Swift's own String comparisons work
/// on whole characters (a letter and the accents that follow it) and treat canonically equivalent
/// text as equal, so "tool_call" followed by a combining accent would not count as containing
/// "tool_call". Comparing the UTF-8 bytes is comparing code points: UTF-8 never starts a code
/// point in the middle of another.
extension String {
    func bytesEqual(_ other: String) -> Bool {
        utf8.elementsEqual(other.utf8)
    }

    func bytesHavePrefix(_ prefix: String) -> Bool {
        utf8.starts(with: prefix.utf8)
    }

    func bytesHaveSuffix(_ suffix: String) -> Bool {
        utf8.count >= suffix.utf8.count && utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8)
    }

    func bytesContain(_ needle: String) -> Bool {
        let n = Array(needle.utf8)
        guard let lead = n.first else { return true }
        var copy = self
        return copy.withUTF8 { h in
            guard h.count >= n.count else { return false }
            for i in 0...(h.count - n.count) where h[i] == lead {
                if h[i..<(i + n.count)].elementsEqual(n) { return true }
            }
            return false
        }
    }
}

/// Python's str.isprintable: no control, format, surrogate, private-use, unassigned or separator
/// character other than the ASCII space. A value printed as key=value must not add a line.
func isPrintable(_ s: String) -> Bool {
    for u in s.unicodeScalars where u != " " {
        switch u.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned,
             .lineSeparator, .paragraphSeparator, .spaceSeparator:
            return false
        default:
            continue
        }
    }
    return true
}
