#!/usr/bin/env python3
"""What Cadabra needs to know about a GGUF model, read from its header without loading it.

Usage:
  gguf_info.py facts <part> [<part> ...]   every part of a split model, first part first
  gguf_info.py dump <part> [<part> ...]    every metadata key and tensor, for debugging

"facts" prints one key=value line per fact, always all of them, in this order:

  tools=true|false     the chat template renders tool calls ("tool_call" appears in it)
  lazy_bytes=N         bytes llama.cpp reads on demand instead of loading (see below)
  mtp=1|0              the model carries its own multi-token prediction (MTP) head (see below)
  arch=NAME            general.architecture, empty when absent
  context_length=N     <arch>.context_length, the context the model was trained for, or empty
  role=model|table|mtp what the file is: a model, or a helper file another model loads beside
                       its own (see below)
  needs_table=1|0      the model needs a per-layer lookup table that none of its parts holds

When a part cannot be read, every fact takes its safe value (false, 0, 0, empty, empty, model, 0)
and the reason goes to stderr: an unreadable model is sized by its files, offered no tools,
launched without MTP and listed as a model, so llama-server's own message explains a failed
launch. The status is 0 either way.

lazy_bytes: some architectures carry a per-layer token lookup table ("per_layer_token_embd.weight")
that llama.cpp maps and reads only the rows a batch needs, rather than loading it. In llama.cpp
b12977 Qwen4, Gemma 4, DeepSeek 4.1 and Hunyuan v4 flash mark it so (TENSOR_READ_LAZY in
src/models/*.cpp), and the default lazy mode ("auto") applies it only to tensors over 4 GiB
(llama_model_loader::lazy_read::add). Such a table is never in GPU memory and stays mostly on
disk, so it does not count toward the memory a model needs: 10.7 of the 22.8 GiB of
Qwen4-35B-A3B UD-IQ2_XS. A tensor's size is the distance from its data offset to the next
tensor's (or the end of the file), which needs no table of quantization formats. That includes
at most one alignment's worth of padding, which cannot move a tensor across the 4 GiB line in
practice.

mtp: an MTP head drafts the next few tokens from the model's own hidden states, and llama-server
uses it for speculative decoding with --spec-type draft-mtp. Asking for that on a model without
the head is fatal: the server exits with "context type MTP requested but model doesn't contain
MTP layers", and one whose count is set but whose tensors are missing asserts ("MTP block missing
nextn.eh_proj"). So a model has the head only when its metadata sets <arch>.nextn_predict_layers
above 0 AND at least one tensor is named "blk.N.nextn.*", in any part. A converter that ships the
head as a separate file (ggml-org's mtp-*.gguf) may keep the count while leaving the tensors out.
Unsloth's Qwen4 GGUFs carry both (qwen4exp.nextn_predict_layers = 1, blk.40.nextn.*).

role and needs_table: some models are published without part of what they load, which then
comes in a file of its own that llama-server adds with --shard. Two such helpers exist:
  - table: the per-layer lookup table alone ("per_layer_token_embd.weight"). Every second part
    of Unsloth's split Qwen4-35B-A3B quants is exactly this, and fine-tunes such as the
    Fable 5 distill ship without it.
  - mtp: an MTP head alone (every tensor named "blk.N.nextn.*"), as ggml-org's mtp-*.gguf.
A file whose tensors are all of one helper kind has that role; anything else is a model.
A model needs a table when llama.cpp creates the tensor for it and no part holds it. llama.cpp
b12977 creates it for gemma4 when <arch>.embedding_length_per_layer_input is above 0, and for
qwen4exp when <arch>.ple.layers is present (src/models/gemma4.cpp, qwen4exp.cpp). So: qwen4exp,
or any architecture with <arch>.ple.* keys, needs one when ple.layers lists a layer; gemma4 and
gemma3n when embedding_length_per_layer_input is above 0; any other none, since a wrong yes would
refuse a model that loads. Without the table, llama-server stops with
"tensor 'per_layer_token_embd.weight' not found".

The file is mapped, not read: walking a 250k-entry vocabulary is then a loop over memory rather
than a quarter-million reads, and none of the tensor data is touched.
"""

import mmap
import struct
import sys

LAZY_TENSOR_NAMES = {"per_layer_token_embd.weight"}
LAZY_MIN_BYTES = 4 * 1024 * 1024 * 1024    # llama.cpp: lazy only when ggml_nbytes > this

# GGUF metadata value types. Fixed-size ones by struct format; 8 (string) and 9 (array) are walked.
SCALAR_FORMAT = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?",
                 10: "Q", 11: "q", 12: "d"}
INT_TYPES = {0, 1, 2, 3, 4, 5, 10, 11}
TYPE_STRING = 8
TYPE_ARRAY = 9


class Array:
    """An array value, kept as its element type and length: no fact needs the elements."""

    def __init__(self, elem_type, length):
        self.elem_type = elem_type
        self.length = length

    def __repr__(self):
        return "array(type %d, %d entries)" % (self.elem_type, self.length)


class Header:
    """One part's metadata (key -> value), tensors ((data offset, name), in file order) and
    each tensor's shape (name -> (dimensions, GGML type))."""

    def __init__(self, metadata, tensors, shapes, data_size):
        self.metadata = metadata
        self.tensors = tensors
        self.shapes = shapes
        self.data_size = data_size


def read_header(path):
    with open(path, "rb") as f:
        with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
            return parse(m)


def parse(m):
    pos = 0

    def take(fmt):
        nonlocal pos
        values = struct.unpack_from("<" + fmt, m, pos)    # struct.error past the end
        pos += struct.calcsize(fmt)
        return values[0]

    def read_str():
        nonlocal pos
        n = take("Q")
        if pos + n > len(m):
            raise ValueError("truncated string")
        s = m[pos:pos + n].decode("utf-8", errors="replace")
        pos += n
        return s

    def skip_str():
        nonlocal pos
        n = take("Q")         # first: "pos += take()" would read pos before take moved it
        pos += n
        if pos > len(m):
            raise ValueError("truncated string")

    def read_value(t):
        nonlocal pos
        if t == TYPE_STRING:
            return read_str()
        if t == TYPE_ARRAY:
            et = take("I")
            n = take("Q")
            if et in SCALAR_FORMAT:
                pos += n * struct.calcsize(SCALAR_FORMAT[et])
            elif et == TYPE_STRING:
                for _ in range(n):
                    skip_str()
            else:                                 # nested arrays: walked, kept as nothing
                for _ in range(n):
                    read_value(et)
            if pos > len(m):
                raise ValueError("truncated array")
            return Array(et, n)
        if t in SCALAR_FORMAT:
            return take(SCALAR_FORMAT[t])
        raise ValueError("unknown metadata type %d" % t)

    if m[:4] != b"GGUF":
        raise ValueError("not a GGUF file")
    pos = 4
    version = take("I")
    if version not in (2, 3):                     # v1 used 32-bit counts; big-endian reads huge
        raise ValueError("unsupported GGUF version %d" % version)
    n_tensors = take("Q")
    n_kv = take("Q")
    metadata = {}
    for _ in range(n_kv):
        key = read_str()
        metadata[key] = read_value(take("I"))
    tensors = []
    shapes = {}
    for _ in range(n_tensors):
        name = read_str()
        n_dims = take("I")
        if n_dims > 8:                            # GGML_MAX_DIMS is 4
            raise ValueError("tensor %s has %d dimensions" % (name, n_dims))
        dims = tuple(take("Q") for _ in range(n_dims))
        shapes[name] = (dims, take("I"))
        tensors.append((take("Q"), name))
    alignment = int_value(metadata.get("general.alignment"))
    if alignment is None or alignment <= 0:
        alignment = 32
    data_start = (pos + alignment - 1) // alignment * alignment
    return Header(metadata, tensors, shapes, len(m) - data_start)


def lazy_bytes(header):
    tensors = sorted(header.tensors)
    total = 0
    for i, (offset, name) in enumerate(tensors):
        if name not in LAZY_TENSOR_NAMES:
            continue
        end = tensors[i + 1][0] if i + 1 < len(tensors) else header.data_size
        size = end - offset
        if size > LAZY_MIN_BYTES:
            total += size
    return total


def int_value(value):
    # bool is an int subclass in Python; a GGUF bool is not a count.
    if isinstance(value, int) and not isinstance(value, bool):
        return value
    return None


def has_mtp_layers(header):
    for key, value in header.metadata.items():
        if key.endswith(".nextn_predict_layers"):
            count = int_value(value)
            if count is not None and count > 0:
                return True
    return False


def has_mtp_tensors(header):
    return any(name.startswith("blk.") and ".nextn." in name for _, name in header.tensors)


TABLE_TENSOR = "per_layer_token_embd.weight"
# Architectures whose table llama.cpp creates whenever the per-layer width is above 0. Any other
# architecture without ple.* keys is taken to need none: a wrong "needs a table" would refuse a
# model that loads, while a missed one only leaves llama-server's own message, as before.
WIDTH_RULE_ARCHS = {"gemma4", "gemma3n"}


def is_mtp_tensor(name):
    return name.startswith("blk.") and ".nextn." in name


def file_role(headers):
    names = [name for h in headers for _, name in h.tensors]
    if names and all(name == TABLE_TENSOR for name in names):
        return "table"
    if names and all(is_mtp_tensor(name) for name in names):
        return "mtp"
    return "model"


def needs_table(headers, arch):
    if not arch or any(TABLE_TENSOR in h.shapes for h in headers):
        return False
    first = headers[0].metadata
    if arch == "qwen4exp" or any(key.startswith(arch + ".ple.") for key in first):
        layers = first.get(arch + ".ple.layers")
        return isinstance(layers, Array) and layers.length > 0
    if arch not in WIDTH_RULE_ARCHS:
        return False
    width = int_value(first.get(arch + ".embedding_length_per_layer_input"))
    return width is not None and width > 0


def facts(paths):
    headers = [read_header(p) for p in paths]
    if not headers:
        raise ValueError("no model given")
    first = headers[0].metadata
    template = ""
    for h in headers:
        value = h.metadata.get("tokenizer.chat_template")
        if isinstance(value, str):
            template = value
            break
    arch = first.get("general.architecture")
    # Printable only: a newline in it would add lines ("mtp=1") to the key=value output.
    arch = arch if isinstance(arch, str) and arch.isprintable() else ""
    context = int_value(first.get(arch + ".context_length")) if arch else None
    mtp = any(has_mtp_layers(h) for h in headers) and any(has_mtp_tensors(h) for h in headers)
    role = file_role(headers)
    return [
        ("tools", "true" if "tool_call" in template else "false"),
        ("lazy_bytes", str(sum(lazy_bytes(h) for h in headers))),
        ("mtp", "1" if mtp else "0"),
        ("arch", arch),
        ("context_length", "" if context is None else str(context)),
        ("role", role),
        ("needs_table", "1" if role == "model" and needs_table(headers, arch) else "0"),
    ]


SAFE_FACTS = [("tools", "false"), ("lazy_bytes", "0"), ("mtp", "0"),
              ("arch", ""), ("context_length", ""), ("role", "model"), ("needs_table", "0")]


def one_line(value):
    text = repr(value) if not isinstance(value, str) else value
    text = text.replace("\n", "\\n")
    return text if len(text) <= 200 else text[:200] + "... (%d characters)" % len(text)


def dump(paths):
    for path in paths:
        header = read_header(path)
        print("== %s" % path)
        print("-- %d metadata keys" % len(header.metadata))
        for key, value in header.metadata.items():
            print("%s = %s" % (key, one_line(value)))
        print("-- %d tensors, %d data bytes" % (len(header.tensors), header.data_size))
        for offset, name in header.tensors:
            dims, ggml_type = header.shapes[name]
            print("%s @ %d %s type %d" % (name, offset, "x".join(str(d) for d in dims), ggml_type))


def main(argv):
    if len(argv) < 1 or argv[0] not in ("facts", "dump"):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    mode, paths = argv[0], argv[1:]
    if mode == "dump":
        try:
            dump(paths)
        except Exception as e:
            print("gguf_info: %s" % e, file=sys.stderr)
            return 1
        return 0
    try:
        lines = facts(paths)
    except Exception as e:                        # the safe values, which cannot break a launch
        print("gguf_info: %s" % e, file=sys.stderr)
        lines = SAFE_FACTS
    for key, value in lines:
        print("%s=%s" % (key, value))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
