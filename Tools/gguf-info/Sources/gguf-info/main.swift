// What Cadabra needs to know about a GGUF model, read from its header without loading it.
//
// Usage:
//   gguf-info facts [--links STORE] <part> [<part> ...]
//                                            every part of a split model, first part first; with
//                                            --links, the helper files linked to the model too
//   gguf-info fits table|mtp|drafter <part> [<part> ...] -- <file> [<file> ...]
//                                            the files that can serve the model in that role
//   gguf-info dump <part> [<part> ...]    every metadata key and tensor, for debugging
//
// "facts" prints one key=value line per fact, always all of them, in this order:
//
//   tools=true|false     the chat template renders tool calls ("tool_call" appears in it)
//   lazy_bytes=N         bytes llama.cpp reads on demand instead of loading (see below)
//   mtp=1|0              the model carries its own multi-token prediction (MTP) head (see below)
//   arch=NAME            general.architecture, empty when absent
//   context_length=N     <arch>.context_length, the context the model was trained for, or empty
//   role=model|table|mtp|drafter
//                        what the file is: a model, or a helper file another model loads beside
//                        its own (see below)
//   needs_table=1|0      the model needs a per-layer lookup table that none of its parts holds
//   mtp_missing=1|0      the model is made for an MTP head (nextn_predict_layers above 0) that
//                        none of its parts holds
//   helper_bytes=N       the size of the linked helper files read with it (--links), 0 for none
//   table_file=PATH      the file holding the per-layer table, when it is not the model's first
//                        file (a later part, or a linked file); empty otherwise
//   mtp_file=PATH        the same for the MTP head
//   drafter_file=PATH    the DFlash drafter linked to the model (see below), or empty
//
// When a part cannot be read, every fact takes its safe value (false, 0, 0, empty, empty, model, 0, 0,
// 0, empty, empty, empty) and the reason goes to stderr: an unreadable model is sized by its files, offered no tools,
// launched without MTP and listed as a model, so llama-server's own message explains a failed
// launch. The status is 0 either way.
//
// lazy_bytes: some architectures carry a per-layer token lookup table ("per_layer_token_embd.weight")
// that llama.cpp maps and reads only the rows a batch needs, rather than loading it. In llama.cpp
// b12977 Qwen4, Gemma 4, DeepSeek 4.1 and Hunyuan v4 flash mark it so (TENSOR_READ_LAZY in
// src/models/*.cpp), and the default lazy mode ("auto") applies it only to tensors over 4 GiB
// (llama_model_loader::lazy_read::add). Such a table is never in GPU memory and stays mostly on
// disk, so it does not count toward the memory a model needs: 10.7 of the 22.8 GiB of
// Qwen4-35B-A3B UD-IQ2_XS. A tensor's size is the distance from its data offset to the next
// tensor's (or the end of the file), which needs no table of quantization formats. That includes
// at most one alignment's worth of padding, which cannot move a tensor across the 4 GiB line in
// practice.
//
// mtp: an MTP head drafts the next few tokens from the model's own hidden states, and llama-server
// uses it for speculative decoding with --spec-type draft-mtp. Asking for that on a model without
// the head is fatal: the server exits with "context type MTP requested but model doesn't contain
// MTP layers", and one whose count is set but whose tensors are missing asserts ("MTP block missing
// nextn.eh_proj"). So a model has the head only when its metadata sets <arch>.nextn_predict_layers
// above 0 AND at least one tensor is named "blk.N.nextn.*", in any part. A converter that ships the
// head as a separate file (ggml-org's mtp-*.gguf) may keep the count while leaving the tensors out.
// Unsloth's Qwen4 GGUFs carry both (qwen4exp.nextn_predict_layers = 1, blk.40.nextn.*).
//
// role and needs_table: some models are published without part of what they load, which then
// comes in a file of its own that llama-server adds with --shard. Two such helpers exist:
//   - table: the per-layer lookup table alone ("per_layer_token_embd.weight"). Every second part
//     of Unsloth's split Qwen4-35B-A3B quants is exactly this, and fine-tunes such as the
//     Fable 5 distill ship without it.
//   - mtp: an MTP head alone (every tensor named "blk.N.nextn.*"), as ggml-org's mtp-*.gguf.
// A file whose tensors are all of one helper kind has that role; anything else is a model, except:
//   - drafter: a DFlash drafter, a small model of its own (general.architecture "dflash") made for
//     one particular model. It drafts several tokens at a time from that model's hidden states and
//     the model checks them in one pass, which speeds generation up without changing the output.
//     llama-server loads it with --spec-draft-model, not --shard, and in llama.cpp b13368 that
//     architecture alone decides that it is one (common_speculative_types_from_gguf); DFlash,
//     DFlash-2 and DSpark drafters all use it. Nothing in the model's own header names its drafter.
// A model needs a table when llama.cpp creates the tensor for it and no part holds it. llama.cpp
// b12977 creates it for gemma4 when <arch>.embedding_length_per_layer_input is above 0, and for
// qwen4exp when <arch>.ple.layers is present (src/models/gemma4.cpp, qwen4exp.cpp). So: qwen4exp,
// or any architecture with <arch>.ple.* keys, needs one when ple.layers lists a layer; gemma4 and
// gemma3n when embedding_length_per_layer_input is above 0; any other none, since a wrong yes would
// refuse a model that loads. Without the table, llama-server stops with
// "tensor 'per_layer_token_embd.weight' not found".
//
// Links (written by Scripts/helper_links.py, read here by Links.swift): a helper file the user linked to the model is read as one more part of
// it, so a linked table clears needs_table, its size moves to lazy_bytes, and a linked MTP head
// turns mtp on. A linked drafter is not a part: it is a model of its own, so only its size counts
// (helper_bytes) and its path is drafter_file. A linked file that cannot be read is left out, as if
// unlinked: the model is then refused with the reason rather than started with a file llama-server
// cannot use.
//
// fits: which files can serve a model as its table, its MTP head or its drafter. llama.cpp checks a tensor's
// shape exactly and refuses any other ("tensor ... has wrong shape"), so the same rule decides here:
//   - table, qwen4exp (and any architecture with ple.* keys): {embedding_length_per_layer_input,
//     rows}, where rows reaches every head's range: at least the largest ple.head_offsets[h] +
//     ple.head_vocab_sizes[h] over the first (ple.ngram_size - 1) * ple.heads_per_ngram heads.
//   - table, gemma4 and gemma3n: exactly {embedding_length_per_layer_input * block_count,
//     vocabulary size}.
//   - mtp: every tensor in the last nextn_predict_layers blocks, and nextn.eh_proj, when present,
//     {2 * embedding_length, embedding_length}.
//   - drafter: dflash.embedding_length equals the model's <arch>.embedding_length; dflash.target_layers
//     (the model's layers it reads hidden states from) is present, not empty, and names only layers
//     the model has, since llama-server asserts there is one and aborts at the first token on a
//     layer it did not extract; and the vocabulary is the model's. llama.cpp b13368 checks the
//     vocabulary only for ordinary draft models, not for DFlash, so this is Cadabra's own rule, the
//     sign that the drafter was made for this model: llama.cpp's check for draft models
//     (common_speculative_are_compatible): the same tokenizer.ggml.model, the same BOS and EOS
//     tokens where they are added, sizes at most 128 apart, and the same token text from id 5 to
//     the end of the shorter one.
// A file that cannot be read, or whose role differs, does not fit.
//
// The file is mapped, not read: walking a 250k-entry vocabulary is then a loop over memory rather
// than a quarter-million reads, and none of the tensor data is touched (Header.swift).
//
// Why native: Cadabra reads these facts for every GGUF model it lists and shows. The Python reader
// this replaces (Scripts/gguf_info.py, until 2026-12) took about 45 ms to start and 130-160 ms to
// walk a large vocabulary, about 200 ms per model; this takes 6-7 ms to start and 3-4 ms to walk.
// Swift rather than C, at the same speed: it parses files downloaded from the internet, and its
// bounds and overflow checks stop a malformed file from reading past the end.

import Darwin

let usage = """
Usage:
  gguf-info facts [--links STORE] <part> [<part> ...]
                                           every part of a split model, first part first; with
                                           --links, the helper files linked to the model too
  gguf-info fits table|mtp|drafter <part> [<part> ...] -- <file> [<file> ...]
                                           the files that can serve the model in that role
  gguf-info dump <part> [<part> ...]    every metadata key and tensor, for debugging
"""

func writeError(_ text: String) {
    fputs(text + "\n", stderr)
}

func run(_ arguments: [String]) -> Int32 {
    guard let mode = arguments.first, ["facts", "dump", "fits"].contains(mode) else {
        writeError(usage)
        return 2
    }
    var paths = Array(arguments.dropFirst())
    if mode == "fits" {
        guard paths.count >= 3, ["table", "mtp", "drafter"].contains(paths[0]),
              let split = paths.firstIndex(of: "--") else {
            writeError(usage)
            return 2
        }
        do {
            for path in try fits(paths[0], Array(paths[1..<split]), Array(paths[(split + 1)...])) {
                print(path)
            }
        } catch {
            writeError("gguf-info: \(error)")
            return 1
        }
        return 0
    }
    if mode == "dump" {
        do {
            try dump(paths)
        } catch {
            writeError("gguf-info: \(error)")
            return 1
        }
        return 0
    }
    var store: String? = nil
    if paths.count >= 2 && paths[0] == "--links" {
        store = paths[1]
        paths = Array(paths.dropFirst(2))
    }
    var lines = safeFacts
    do {
        lines = try facts(paths, store: store)
    } catch {                                        // the safe values, which cannot break a launch
        writeError("gguf-info: \(error)")
    }
    for (key, value) in lines {
        print("\(key)=\(value)")
    }
    return 0
}

exit(run(Array(CommandLine.arguments.dropFirst())))
