// Rules.swift - what a file is (its role), what a model lacks, and which files fit it.
// main.swift's usage text says why each rule is what llama.cpp requires.

import Darwin

let tableTensor = "per_layer_token_embd.weight"
let lazyTensorNames: Set<String> = [tableTensor]
let lazyMinBytes = 4 * 1024 * 1024 * 1024        // llama.cpp: lazy only when ggml_nbytes > this
let drafterArch = "dflash"
// Architectures whose table llama.cpp creates whenever the per-layer width is above 0. Any other
// architecture without ple.* keys is taken to need none: a wrong "needs a table" would refuse a
// model that loads, while a missed one only leaves llama-server's own message, as before.
let widthRuleArchs: Set<String> = ["gemma4", "gemma3n"]
// llama.cpp's limits for a draft model's vocabulary (common/speculative.cpp, b13368).
let vocabMaxSizeDifference: UInt64 = 128
let vocabCheckStartTokenId = 5
// A helper holds one tensor (a table) or one MTP block's handful; a model holds hundreds. Counted
// from the first 24 bytes, so a model file is passed over without walking its vocabulary. A
// drafter is a model of its own, so drafters are screened by their architecture instead.
let helperMaxTensors: UInt64 = 64

func lazyBytes(_ header: Header) -> Int {
    let sorted = header.tensors.sorted {
        $0.offset != $1.offset ? $0.offset < $1.offset
            : $0.name.unicodeScalars.lexicographicallyPrecedes($1.name.unicodeScalars)
    }
    var total = 0
    for (i, tensor) in sorted.enumerated() where lazyTensorNames.contains(tensor.name) {
        let start = Int(exactly: tensor.offset) ?? Int.max
        let end = i + 1 < sorted.count ? (Int(exactly: sorted[i + 1].offset) ?? Int.max) : header.dataSize
        let (size, overflow) = end.subtractingReportingOverflow(start)
        if !overflow && size > lazyMinBytes {
            total = total.addingReportingOverflow(size).overflow ? Int.max : total + size
        }
    }
    return total
}

func isMTPTensor(_ name: String) -> Bool {
    name.bytesHavePrefix("blk.") && name.bytesContain(".nextn.")
}

/// The count of the first key ending ".nextn_predict_layers" above 0, in file order, or 0.
func mtpLayers(_ header: Header) -> Int {
    for key in header.keys where key.bytesHaveSuffix(".nextn_predict_layers") {
        if let count = intValue(header.metadata[key]), count > 0 { return count }
    }
    return 0
}

func hasMTPTensors(_ header: Header) -> Bool {
    header.tensors.contains { isMTPTensor($0.name) }
}

func fileRole(_ headers: [Header]) -> String {
    if let first = headers.first, stringValue(first.metadata[archKey]) == drafterArch {
        return "drafter"
    }
    let names = headers.flatMap { $0.tensors.map(\.name) }
    if !names.isEmpty && names.allSatisfy({ $0 == tableTensor }) { return "table" }
    if !names.isEmpty && names.allSatisfy(isMTPTensor) { return "mtp" }
    return "model"
}

func hasPLEKeys(_ metadata: [String: Value], _ arch: String) -> Bool {
    arch == "qwen4exp" || metadata.keys.contains { $0.bytesHavePrefix(arch + ".ple.") }
}

func needsTable(_ headers: [Header], _ arch: String) -> Bool {
    if arch.isEmpty || headers.contains(where: { $0.shapes[tableTensor] != nil }) { return false }
    let first = headers[0].metadata
    if hasPLEKeys(first, arch) {
        guard let layers = arrayValue(first[arch + ".ple.layers"]) else { return false }
        return layers.length > 0
    }
    guard widthRuleArchs.contains(arch) else { return false }
    guard let width = intValue(first[arch + ".embedding_length_per_layer_input"]) else { return false }
    return width > 0
}

/// Whether candidate can serve the model (its parts' headers) as its table.
func tableFits(_ model: [Header], _ candidate: Header) -> Bool {
    guard fileRole([candidate]) == "table" else { return false }
    let first = model[0].metadata
    guard let arch = stringValue(first[archKey]), !arch.isEmpty else { return false }
    guard let dims = candidate.shapes[tableTensor]?.dims, dims.count == 2 else { return false }
    guard let width = intValue(first[arch + ".embedding_length_per_layer_input"]), width > 0 else { return false }
    if hasPLEKeys(first, arch) {
        guard let ngram = intValue(first[arch + ".ple.ngram_size"]),
              let perNgram = intValue(first[arch + ".ple.heads_per_ngram"]),
              let offsets = arrayValue(first[arch + ".ple.head_offsets"])?.values,
              let sizes = arrayValue(first[arch + ".ple.head_vocab_sizes"])?.values,
              ngram >= 2, perNgram >= 1 else { return false }
        let (heads, overflow) = (ngram - 1).multipliedReportingOverflow(by: perNgram)
        guard !overflow, offsets.count >= heads, sizes.count >= heads else { return false }
        var rows = Int.min
        for h in 0..<heads {
            let (end, o) = offsets[h].addingReportingOverflow(sizes[h])
            rows = max(rows, o ? Int.max : end)
        }
        return dims[0] == UInt64(width) && (rows < 0 || dims[1] >= UInt64(rows))
    }
    if widthRuleArchs.contains(arch) {
        guard let layers = intValue(first[arch + ".block_count"]),
              let tokens = arrayValue(first[tokensKey]) else { return false }
        let (rows, overflow) = width.multipliedReportingOverflow(by: layers)
        guard !overflow, rows >= 0 else { return false }
        return dims == [UInt64(rows), tokens.length]
    }
    return false
}

/// Whether candidate can serve the model as its MTP head.
func mtpFits(_ model: [Header], _ candidate: Header) -> Bool {
    guard fileRole([candidate]) == "mtp" else { return false }
    let first = model[0].metadata
    guard let arch = stringValue(first[archKey]), !arch.isEmpty else { return false }
    let count = mtpLayers(model[0])
    guard count > 0, let blocks = intValue(first[arch + ".block_count"]), blocks >= count else { return false }
    for tensor in candidate.tensors {
        // Split by code point: a "." followed by a combining mark is one Character, not a ".".
        let parts = tensor.name.unicodeScalars.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, !parts[1].isEmpty,
              parts[1].allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
              let index = Int(String(Substring(parts[1]))), blocks - count <= index, index < blocks else { return false }
    }
    if let width = intValue(first[arch + ".embedding_length"]) {
        for (name, shape) in candidate.shapes where name.bytesHaveSuffix(".nextn.eh_proj.weight") {
            let (twice, overflow) = width.multipliedReportingOverflow(by: 2)
            guard !overflow, width >= 0, shape.dims == [UInt64(twice), UInt64(width)] else { return false }
        }
    }
    return true
}

/// Whether two headers' vocabularies hold the same text for ids start..<end. The strings are
/// compared as the bytes they are stored as (length, then text), so equal bytes are equal texts.
func sameTokenTexts(_ a: Header, _ b: Header, _ start: Int, _ end: Int) throws -> Bool {
    guard let aAt = a.tokensAt, let bAt = b.tokensAt else { return false }
    let aFrom = try stringEnd(a.file, aAt, start)
    let bFrom = try stringEnd(b.file, bAt, start)
    let aTo = try stringEnd(a.file, aFrom, end - start)
    let bTo = try stringEnd(b.file, bFrom, end - start)
    guard aTo - aFrom == bTo - bFrom else { return false }
    return memcmp(a.file.base + aFrom, b.file.base + bFrom, aTo - aFrom) == 0
}

/// Whether a drafter shares the model's vocabulary (both headers), by llama.cpp's check for
/// ordinary draft models, common_speculative_are_compatible (llama.cpp does not run it for
/// DFlash). A key absent from both counts as equal; a flag that is absent is taken as set, so its
/// token ids are compared (stricter than llama.cpp where a converter left the flag out, which
/// then refuses a pair llama.cpp would take).
func vocabCompatible(_ model: Header, _ drafter: Header) throws -> Bool {
    let mm = model.metadata
    let dm = drafter.metadata
    guard sameValue(mm["tokenizer.ggml.model"], dm["tokenizer.ggml.model"]) else { return false }
    for (flag, token) in [("tokenizer.ggml.add_bos_token", "tokenizer.ggml.bos_token_id"),
                          ("tokenizer.ggml.add_eos_token", "tokenizer.ggml.eos_token_id")] {
        guard sameValue(mm[flag], dm[flag]) else { return false }
        var isFalse = false
        if case .bool(false)? = mm[flag] { isFalse = true }
        if !isFalse && !sameValue(mm[token], dm[token]) { return false }
    }
    guard let tm = arrayValue(mm[tokensKey]), let td = arrayValue(dm[tokensKey]),
          tm.elemType == typeString, td.elemType == typeString,
          model.tokensAt != nil, drafter.tokensAt != nil else { return false }
    let difference = tm.length > td.length ? tm.length - td.length : td.length - tm.length
    guard difference <= vocabMaxSizeDifference else { return false }
    guard let shorter = Int(exactly: min(tm.length, td.length)) else { return false }
    if shorter <= vocabCheckStartTokenId { return true }
    return try sameTokenTexts(model, drafter, vocabCheckStartTokenId, shorter)
}

/// Whether candidate can serve the model as its DFlash drafter.
func drafterFits(_ model: [Header], _ candidate: Header) throws -> Bool {
    guard fileRole([candidate]) == "drafter" else { return false }
    let first = model[0]
    guard let arch = stringValue(first.metadata[archKey]), !arch.isEmpty, arch != drafterArch else { return false }
    guard let width = intValue(first.metadata[arch + ".embedding_length"]),
          let blocks = intValue(first.metadata[arch + ".block_count"]) else { return false }
    guard intValue(candidate.metadata[drafterArch + ".embedding_length"]) == width else { return false }
    // llama.cpp asserts a DFlash drafter has target layers: none would abort llama-server.
    guard let layers = arrayValue(candidate.metadata[drafterArch + ".target_layers"])?.values,
          !layers.isEmpty, layers.allSatisfy({ 0 <= $0 && $0 < blocks }) else { return false }
    // The vocabulary is in the first part of a split model.
    return try vocabCompatible(first, candidate)
}

/// The candidates that can serve the model (its parts) in role, in the order given.
func fits(_ role: String, _ modelPaths: [String], _ candidates: [String]) throws -> [String] {
    guard !modelPaths.isEmpty else { throw GGUFError("no model given") }
    // The candidates are screened before any whole header is read: Model Info asks for a drafter
    // on every model it shows, there is usually none that fits, and a header holds a vocabulary
    // of up to a quarter million tokens. A drafter on disk is usually made for another model, and
    // the widths, written before the vocabulary, tell that cheaply.
    var width: Int? = nil
    if role == "drafter" {
        if let arch = stringValue(try? peek(modelPaths[0], archKey)) {
            width = intValue(try? peek(modelPaths[0], arch + ".embedding_length"))
        }
        if width == nil { return [] }
    }
    var screened: [(String, Header)] = []
    for path in candidates {
        do {
            if role == "drafter" {
                guard stringValue(try peek(path, archKey)) == drafterArch,
                      intValue(try peek(path, drafterArch + ".embedding_length")) == width else { continue }
            } else if try tensorCount(path) > helperMaxTensors {
                continue
            }
            screened.append((path, try readHeader(path)))
        } catch {
            continue
        }
    }
    if screened.isEmpty { return [] }
    let model = try modelPaths.map(readHeader)
    var found: [String] = []
    for (path, header) in screened {
        let ok: Bool
        switch role {
        case "table": ok = tableFits(model, header)
        case "mtp": ok = mtpFits(model, header)
        default: ok = (try? drafterFits(model, header)) ?? false   // e.g. a file changed since read
        }
        if ok { found.append(path) }
    }
    return found
}
