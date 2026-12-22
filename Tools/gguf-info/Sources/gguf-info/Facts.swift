// Facts.swift - the "facts" a caller reads from a model (main.swift's usage text lists them).

import Darwin

let factKeys = ["tools", "lazy_bytes", "mtp", "arch", "context_length", "role", "needs_table",
                "mtp_missing", "helper_bytes", "table_file", "mtp_file", "drafter_file"]

let safeFacts: [(String, String)] = [
    ("tools", "false"), ("lazy_bytes", "0"), ("mtp", "0"), ("arch", ""), ("context_length", ""),
    ("role", "model"), ("needs_table", "0"), ("mtp_missing", "0"), ("helper_bytes", "0"),
    ("table_file", ""), ("mtp_file", ""), ("drafter_file", ""),
]

func fileSize(_ path: String) throws -> Int {
    var info = stat()
    guard stat(path, &info) == 0 else { throw GGUFError("\(path): \(String(cString: strerror(errno)))") }
    return Int(info.st_size)
}

/// The file whose header passes test, when it is not the model's own first file (a later part
/// of a split model, or a linked helper); otherwise empty. Printable only: a newline in a path
/// would add lines to the key=value output.
func fileHolding(_ files: [String], _ headers: [Header], _ test: (Header) -> Bool) -> String {
    for (path, header) in zip(files.dropFirst(), headers.dropFirst()) where test(header) {
        return isPrintable(path) ? path : ""
    }
    return ""
}

func facts(_ paths: [String], store: String?) throws -> [(String, String)] {
    var headers = try paths.map(readHeader)
    guard !headers.isEmpty else { throw GGUFError("no model given") }
    var files = paths
    var helperBytes = 0
    var drafterFile = ""
    if let store = store {
        for link in usableLinks(store: store, model: paths[0]) {
            do {
                if link.role == "drafter" {
                    // A drafter is a model of its own, not a part: only its size counts, and its
                    // whole header is not needed; its architecture says it is still one.
                    guard stringValue(try peek(link.path, archKey)) == drafterArch else {
                        throw GGUFError("not a DFlash drafter")
                    }
                    helperBytes += try fileSize(link.path)
                    drafterFile = isPrintable(link.path) ? link.path : ""
                } else {
                    let header = try readHeader(link.path)
                    helperBytes += try fileSize(link.path)
                    files.append(link.path)
                    headers.append(header)
                }
            } catch {
                writeError("gguf-info: linked \(link.path): \(error)")
            }
        }
    }
    let first = headers[0].metadata
    var template = ""
    for header in headers {
        if let value = stringValue(header.metadata["tokenizer.chat_template"]) {
            template = value
            break
        }
    }
    var arch = stringValue(first[archKey]) ?? ""
    if !isPrintable(arch) { arch = "" }
    let context = arch.isEmpty ? nil : intValue(first[arch + ".context_length"])
    let mtp = headers.contains { mtpLayers($0) > 0 } && headers.contains(where: hasMTPTensors)
    let role = fileRole(headers)
    let lazy = headers.reduce(0) { total, header in
        let (sum, overflow) = total.addingReportingOverflow(lazyBytes(header))
        return overflow ? Int.max : sum
    }
    return [
        ("tools", template.bytesContain("tool_call") ? "true" : "false"),
        ("lazy_bytes", String(lazy)),
        ("mtp", mtp ? "1" : "0"),
        ("arch", arch),
        ("context_length", context.map(String.init) ?? ""),
        ("role", role),
        ("needs_table", role == "model" && needsTable(headers, arch) ? "1" : "0"),
        ("mtp_missing", role == "model" && mtpLayers(headers[0]) > 0
            && !headers.contains(where: hasMTPTensors) ? "1" : "0"),
        ("helper_bytes", String(helperBytes)),
        ("table_file", fileHolding(files, headers) { $0.shapes[tableTensor] != nil }),
        ("mtp_file", fileHolding(files, headers, hasMTPTensors)),
        ("drafter_file", drafterFile),
    ]
}

/// Python's repr of a value, as dump shows it on one line.
func display(_ value: Value) -> String {
    switch value {
    case .int(let i): return String(i)
    case .bigUInt(let u): return String(u)
    case .float(let f): return pythonFloat(f)
    case .bool(let b): return b ? "True" : "False"
    case .string(let s): return s
    case .array(let a): return "array(type \(a.elemType), \(a.length) entries)"
    }
}

/// Python's repr of a float: the shortest digits that read back as the same value (Swift's
/// description finds the same ones), laid out as Python does, with an exponent when the decimal
/// point is 4 or more places left of the first digit or more than 16 right of it. Swift's own
/// layout switches at other places (9.1e15 is "9.1e+15" in Swift, "9100000000000000.0" in Python).
func pythonFloat(_ f: Double) -> String {
    if f.isNaN { return "nan" }
    if f.isInfinite { return f < 0 ? "-inf" : "inf" }
    var text = Substring(f.description)
    let sign = text.hasPrefix("-") ? "-" : ""
    if !sign.isEmpty { text = text.dropFirst() }
    var exponent = 0
    if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        exponent = Int(text[text.index(after: e)...]) ?? 0
        text = text[..<e]
    }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    var digits = Array(parts[0] + (parts.count > 1 ? parts[1] : ""))
    var point = parts[0].count + exponent            // digits before the decimal point
    while digits.first == "0" { digits.removeFirst(); point -= 1 }
    while digits.last == "0" { digits.removeLast() }
    if digits.isEmpty { return sign + "0.0" }
    if point <= -4 || point > 16 {
        let e = point - 1
        let mantissa = String(digits[0]) + (digits.count > 1 ? "." + String(digits.dropFirst()) : "")
        return sign + mantissa + (e < 0 ? "e-" : "e+") + (abs(e) < 10 ? "0" : "") + String(abs(e))
    }
    if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + String(digits) }
    if point >= digits.count {
        return sign + String(digits) + String(repeating: "0", count: point - digits.count) + ".0"
    }
    return sign + String(digits[..<point]) + "." + String(digits[point...])
}

/// Python's one_line: newlines as "\n" (by code point: a newline followed by a combining mark is
/// one Character to Swift), and at most 200 code points.
func oneLine(_ value: Value) -> String {
    var scalars = String.UnicodeScalarView()
    for u in display(value).unicodeScalars {
        if u == "\n" {
            scalars.append("\\")
            scalars.append("n")
        } else {
            scalars.append(u)
        }
    }
    if scalars.count <= 200 { return String(scalars) }
    var head = String.UnicodeScalarView()
    head.append(contentsOf: scalars.prefix(200))
    return String(head) + "... (\(scalars.count) characters)"
}

func dump(_ paths: [String]) throws {
    for path in paths {
        let header = try readHeader(path)
        print("== \(path)")
        print("-- \(header.keys.count) metadata keys")
        for key in header.keys {
            print("\(key) = \(oneLine(header.metadata[key]!))")
        }
        print("-- \(header.tensors.count) tensors, \(header.dataSize) data bytes")
        for tensor in header.tensors {
            let shape = header.shapes[tensor.name]!
            print("\(tensor.name) @ \(tensor.offset) \(shape.dims.map(String.init).joined(separator: "x")) type \(shape.type)")
        }
    }
}
