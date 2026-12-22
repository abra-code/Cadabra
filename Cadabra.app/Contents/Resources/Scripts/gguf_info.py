#!/usr/bin/env python3
"""What Cadabra needs to know about a GGUF model, read from its header without loading it.

Usage:
  gguf_info.py facts [--links STORE] <part> [<part> ...]
                                           every part of a split model, first part first; with
                                           --links, the helper files linked to the model too
  gguf_info.py fits table|mtp|drafter <part> [<part> ...] -- <file> [<file> ...]
                                           the files that can serve the model in that role
  gguf_info.py dump <part> [<part> ...]    every metadata key and tensor, for debugging

"facts" prints one key=value line per fact, always all of them, in this order:

  tools=true|false     the chat template renders tool calls ("tool_call" appears in it)
  lazy_bytes=N         bytes llama.cpp reads on demand instead of loading (see below)
  mtp=1|0              the model carries its own multi-token prediction (MTP) head (see below)
  arch=NAME            general.architecture, empty when absent
  context_length=N     <arch>.context_length, the context the model was trained for, or empty
  role=model|table|mtp|drafter
                       what the file is: a model, or a helper file another model loads beside
                       its own (see below)
  needs_table=1|0      the model needs a per-layer lookup table that none of its parts holds
  mtp_missing=1|0      the model is made for an MTP head (nextn_predict_layers above 0) that
                       none of its parts holds
  helper_bytes=N       the size of the linked helper files read with it (--links), 0 for none
  table_file=PATH      the file holding the per-layer table, when it is not the model's first
                       file (a later part, or a linked file); empty otherwise
  mtp_file=PATH        the same for the MTP head
  drafter_file=PATH    the DFlash drafter linked to the model (see below), or empty

When a part cannot be read, every fact takes its safe value (false, 0, 0, empty, empty, model, 0, 0,
0, empty, empty, empty) and the reason goes to stderr: an unreadable model is sized by its files, offered no tools,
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
A file whose tensors are all of one helper kind has that role; anything else is a model, except:
  - drafter: a DFlash drafter, a small model of its own (general.architecture "dflash") made for
    one particular model. It drafts several tokens at a time from that model's hidden states and
    the model checks them in one pass, which speeds generation up without changing the output.
    llama-server loads it with --spec-draft-model, not --shard, and in llama.cpp b13368 that
    architecture alone decides that it is one (common_speculative_types_from_gguf); DFlash,
    DFlash-2 and DSpark drafters all use it. Nothing in the model's own header names its drafter.
A model needs a table when llama.cpp creates the tensor for it and no part holds it. llama.cpp
b12977 creates it for gemma4 when <arch>.embedding_length_per_layer_input is above 0, and for
qwen4exp when <arch>.ple.layers is present (src/models/gemma4.cpp, qwen4exp.cpp). So: qwen4exp,
or any architecture with <arch>.ple.* keys, needs one when ple.layers lists a layer; gemma4 and
gemma3n when embedding_length_per_layer_input is above 0; any other none, since a wrong yes would
refuse a model that loads. Without the table, llama-server stops with
"tensor 'per_layer_token_embd.weight' not found".

Links (helper_links.py): a helper file the user linked to the model is read as one more part of
it, so a linked table clears needs_table, its size moves to lazy_bytes, and a linked MTP head
turns mtp on. A linked drafter is not a part: it is a model of its own, so only its size counts
(helper_bytes) and its path is drafter_file. A linked file that cannot be read is left out, as if
unlinked: the model is then refused with the reason rather than started with a file llama-server
cannot use.

fits: which files can serve a model as its table, its MTP head or its drafter. llama.cpp checks a tensor's
shape exactly and refuses any other ("tensor ... has wrong shape"), so the same rule decides here:
  - table, qwen4exp (and any architecture with ple.* keys): {embedding_length_per_layer_input,
    rows}, where rows reaches every head's range: at least the largest ple.head_offsets[h] +
    ple.head_vocab_sizes[h] over the first (ple.ngram_size - 1) * ple.heads_per_ngram heads.
  - table, gemma4 and gemma3n: exactly {embedding_length_per_layer_input * block_count,
    vocabulary size}.
  - mtp: every tensor in the last nextn_predict_layers blocks, and nextn.eh_proj, when present,
    {2 * embedding_length, embedding_length}.
  - drafter: dflash.embedding_length equals the model's <arch>.embedding_length; dflash.target_layers
    (the model's layers it reads hidden states from) is present, not empty, and names only layers
    the model has, since llama-server asserts there is one and aborts at the first token on a
    layer it did not extract; and the vocabulary is the model's. llama.cpp b13368 checks the
    vocabulary only for ordinary draft models, not for DFlash, so this is Cadabra's own rule, the
    sign that the drafter was made for this model: llama.cpp's check for draft models
    (common_speculative_are_compatible): the same tokenizer.ggml.model, the same BOS and EOS
    tokens where they are added, sizes at most 128 apart, and the same token text from id 5 to
    the end of the shorter one.
A file that cannot be read, or whose role differs, does not fit.

The file is mapped, not read: walking a 250k-entry vocabulary is then a loop over memory rather
than a quarter-million reads, and none of the tensor data is touched.
"""

import mmap
import os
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
SHORT_ARRAY = 1024    # integer arrays up to this length keep their elements


class Array:
    """An array value, kept as its element type and length, and the elements of a short integer
    array (values, else None): the table's fit needs the PLE head offsets and sizes."""

    def __init__(self, elem_type, length, values=None):
        self.elem_type = elem_type
        self.length = length
        self.values = values

    def __repr__(self):
        return "array(type %d, %d entries)" % (self.elem_type, self.length)


class Header:
    """One part's metadata (key -> value), tensors ((data offset, name), in file order) and
    each tensor's shape (name -> (dimensions, GGML type)); also the file it came from and where
    in it the vocabulary's strings start (tokens_at: the offset of the first string, or None),
    for the drafter's vocabulary check."""

    def __init__(self, metadata, tensors, shapes, data_size, path=None, tokens_at=None):
        self.metadata = metadata
        self.tensors = tensors
        self.shapes = shapes
        self.data_size = data_size
        self.path = path
        self.tokens_at = tokens_at


TOKENS_KEY = "tokenizer.ggml.tokens"
ARCH_KEY = "general.architecture"


def read_header(path):
    with open(path, "rb") as f:
        with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
            header = parse(m)
    header.path = path
    return header


def peek(path, key):
    """The value of key, read only as far as that key, or None. For screening files before
    reading a whole header: converters write general.architecture first and the architecture's
    own keys before the vocabulary."""
    with open(path, "rb") as f:
        with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
            return parse(m, until=key)


def parse(m, until=None):
    """The file's Header; with until, the value of that key alone, read only as far as the key
    (None when the file has no such key)."""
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
                values = None
                if et in INT_TYPES and n <= SHORT_ARRAY:
                    values = struct.unpack_from("<%d%s" % (n, SCALAR_FORMAT[et]), m, pos)
                pos += n * struct.calcsize(SCALAR_FORMAT[et])
                if pos > len(m):
                    raise ValueError("truncated array")
                return Array(et, n, values)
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
    tokens_at = None
    for _ in range(n_kv):
        key = read_str()
        value_type = take("I")
        if key == TOKENS_KEY and value_type == TYPE_ARRAY:
            tokens_at = pos + 12              # past the element type (u32) and the count (u64)
        metadata[key] = read_value(value_type)
        if until is not None and key == until:
            return metadata[key]
    if until is not None:
        return None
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
    return Header(metadata, tensors, shapes, len(m) - data_start, tokens_at=tokens_at)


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


DRAFTER_ARCH = "dflash"


def file_role(headers):
    if headers and headers[0].metadata.get(ARCH_KEY) == DRAFTER_ARCH:
        return "drafter"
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


def mtp_layers(header):
    for key, value in header.metadata.items():
        if key.endswith(".nextn_predict_layers"):
            count = int_value(value)
            if count is not None and count > 0:
                return count
    return 0


def array_values(metadata, key):
    value = metadata.get(key)
    return value.values if isinstance(value, Array) and value.values is not None else None


def table_fits(model, candidate):
    """Whether candidate (a header) can serve the model (a list of headers) as its table."""
    if file_role([candidate]) != "table":
        return False
    first = model[0].metadata
    arch = first.get("general.architecture")
    if not isinstance(arch, str) or not arch:
        return False
    dims = candidate.shapes[TABLE_TENSOR][0]
    if len(dims) != 2:
        return False
    width = int_value(first.get(arch + ".embedding_length_per_layer_input"))
    if width is None or width <= 0:
        return False
    if arch == "qwen4exp" or any(key.startswith(arch + ".ple.") for key in first):
        ngram = int_value(first.get(arch + ".ple.ngram_size"))
        per_ngram = int_value(first.get(arch + ".ple.heads_per_ngram"))
        offsets = array_values(first, arch + ".ple.head_offsets")
        sizes = array_values(first, arch + ".ple.head_vocab_sizes")
        if None in (ngram, per_ngram, offsets, sizes) or ngram < 2 or per_ngram < 1:
            return False
        heads = (ngram - 1) * per_ngram
        if len(offsets) < heads or len(sizes) < heads:
            return False
        rows = max(offsets[h] + sizes[h] for h in range(heads))
        return dims[0] == width and dims[1] >= rows
    if arch in WIDTH_RULE_ARCHS:
        layers = int_value(first.get(arch + ".block_count"))
        tokens = first.get("tokenizer.ggml.tokens")
        if layers is None or not isinstance(tokens, Array):
            return False
        return dims == (width * layers, tokens.length)
    return False


def mtp_fits(model, candidate):
    """Whether candidate (a header) can serve the model (a list of headers) as its MTP head."""
    if file_role([candidate]) != "mtp":
        return False
    first = model[0].metadata
    arch = first.get("general.architecture")
    if not isinstance(arch, str) or not arch:
        return False
    count = mtp_layers(model[0])
    blocks = int_value(first.get(arch + ".block_count"))
    if count <= 0 or blocks is None or blocks < count:
        return False
    for _, name in candidate.tensors:
        index = name.split(".")[1]
        if not index.isdigit() or not blocks - count <= int(index) < blocks:
            return False
    width = int_value(first.get(arch + ".embedding_length"))
    for name, (dims, _) in candidate.shapes.items():
        if name.endswith(".nextn.eh_proj.weight") and width is not None and dims != (2 * width, width):
            return False
    return True


# llama.cpp's limits for a draft model's vocabulary (common/speculative.cpp, b13368).
VOCAB_MAX_SIZE_DIFFERENCE = 128
VOCAB_CHECK_START_TOKEN_ID = 5


def string_end(m, pos, count):
    """The offset just past count GGUF strings starting at pos (each a u64 length, then bytes)."""
    for _ in range(count):
        n = struct.unpack_from("<Q", m, pos)[0]
        pos += 8 + n
        if pos > len(m):
            raise ValueError("truncated string")
    return pos


def same_token_texts(a, b, start, end):
    """Whether two headers' vocabularies hold the same text for ids start..end-1. The strings are
    compared as the bytes they are stored as (length, then text), so equal bytes are equal texts."""
    with open(a.path, "rb") as fa, open(b.path, "rb") as fb:
        with mmap.mmap(fa.fileno(), 0, access=mmap.ACCESS_READ) as ma, \
                mmap.mmap(fb.fileno(), 0, access=mmap.ACCESS_READ) as mb:
            a_from = string_end(ma, a.tokens_at, start)
            b_from = string_end(mb, b.tokens_at, start)
            a_to = string_end(ma, a_from, end - start)
            b_to = string_end(mb, b_from, end - start)
            return ma[a_from:a_to] == mb[b_from:b_to]


def vocab_compatible(model, drafter):
    """Whether a drafter shares the model's vocabulary (both headers), by llama.cpp's check for
    ordinary draft models, common_speculative_are_compatible (llama.cpp does not run it for
    DFlash). A key absent from both counts as equal; a flag that is absent is taken as set, so its
    token ids are compared (stricter than llama.cpp where a converter left the flag out, which
    then refuses a pair llama.cpp would take)."""
    mm = model.metadata
    dm = drafter.metadata
    if mm.get("tokenizer.ggml.model") != dm.get("tokenizer.ggml.model"):
        return False
    for flag, token in (("tokenizer.ggml.add_bos_token", "tokenizer.ggml.bos_token_id"),
                        ("tokenizer.ggml.add_eos_token", "tokenizer.ggml.eos_token_id")):
        if mm.get(flag) != dm.get(flag):
            return False
        if mm.get(flag) is not False and mm.get(token) != dm.get(token):
            return False
    tokens_m = mm.get(TOKENS_KEY)
    tokens_d = dm.get(TOKENS_KEY)
    if not (isinstance(tokens_m, Array) and isinstance(tokens_d, Array)
            and tokens_m.elem_type == TYPE_STRING and tokens_d.elem_type == TYPE_STRING
            and model.tokens_at is not None and drafter.tokens_at is not None):
        return False
    if abs(tokens_m.length - tokens_d.length) > VOCAB_MAX_SIZE_DIFFERENCE:
        return False
    shorter = min(tokens_m.length, tokens_d.length)
    if shorter <= VOCAB_CHECK_START_TOKEN_ID:
        return True
    return same_token_texts(model, drafter, VOCAB_CHECK_START_TOKEN_ID, shorter)


def drafter_fits(model, candidate):
    """Whether candidate (a header) can serve the model (a list of headers) as its DFlash
    drafter."""
    if file_role([candidate]) != "drafter":
        return False
    first = model[0]
    arch = first.metadata.get(ARCH_KEY)
    if not isinstance(arch, str) or not arch or arch == DRAFTER_ARCH:
        return False
    width = int_value(first.metadata.get(arch + ".embedding_length"))
    blocks = int_value(first.metadata.get(arch + ".block_count"))
    if width is None or blocks is None:
        return False
    if int_value(candidate.metadata.get(DRAFTER_ARCH + ".embedding_length")) != width:
        return False
    # llama.cpp asserts a DFlash drafter has target layers: none would abort llama-server.
    layers = array_values(candidate.metadata, DRAFTER_ARCH + ".target_layers")
    if not layers or not all(0 <= layer < blocks for layer in layers):
        return False
    # The vocabulary is in the first part of a split model.
    return vocab_compatible(first, candidate)


# A helper holds one tensor (a table) or one MTP block's handful; a model holds hundreds. Counted
# from the first 24 bytes, so a model file is passed over without walking its vocabulary. A
# drafter is a model of its own, so drafters are screened by their architecture instead.
HELPER_MAX_TENSORS = 64


def tensor_count(path):
    with open(path, "rb") as f:
        head = f.read(24)
    if len(head) < 24 or head[:4] != b"GGUF":
        raise ValueError("not a GGUF file")
    return struct.unpack_from("<Q", head, 8)[0]


def fits(role, model_paths, candidates):
    if not model_paths:
        raise ValueError("no model given")
    test = {"table": table_fits, "mtp": mtp_fits, "drafter": drafter_fits}[role]
    # The candidates are screened before any whole header is read: Model Info asks for a drafter
    # on every model it shows, there is usually none that fits, and a header holds a vocabulary
    # of up to a quarter million tokens. A drafter on disk is usually made for another model, and
    # the widths, written before the vocabulary, tell that cheaply.
    width = None
    if role == "drafter":
        try:
            arch = peek(model_paths[0], ARCH_KEY)
            if isinstance(arch, str):
                width = int_value(peek(model_paths[0], arch + ".embedding_length"))
        except Exception:
            width = None
        if width is None:
            return []
    screened = []
    for path in candidates:
        try:
            if role == "drafter":
                if peek(path, ARCH_KEY) != DRAFTER_ARCH:
                    continue
                if int_value(peek(path, DRAFTER_ARCH + ".embedding_length")) != width:
                    continue
            elif tensor_count(path) > HELPER_MAX_TENSORS:
                continue
            screened.append((path, read_header(path)))
        except Exception:
            continue
    if not screened:
        return []
    model = [read_header(p) for p in model_paths]
    found = []
    for path, header in screened:
        try:
            if test(model, header):
                found.append(path)
        except Exception:                         # e.g. a file changed since its header was read
            continue
    return found


def linked_helpers(store, model):
    """The (role, path, header) of each helper file linked to model that can be read, and their
    total size."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import helper_links
    linked = []
    size = 0
    for role, path in helper_links.usable_links(store, model):
        try:
            # A drafter is not read as a part, so its whole header (a vocabulary of a quarter
            # million tokens) is not needed: its architecture says it is still one.
            if role == "drafter":
                if peek(path, ARCH_KEY) != DRAFTER_ARCH:
                    raise ValueError("not a DFlash drafter")
                header = None
            else:
                header = read_header(path)
            linked.append((role, path, header))
            size += os.stat(path).st_size
        except Exception as e:
            print("gguf_info: linked %s: %s" % (path, e), file=sys.stderr)
    return linked, size


def facts(paths, store=None):
    headers = [read_header(p) for p in paths]
    if not headers:
        raise ValueError("no model given")
    files = list(paths)
    helper_bytes = 0
    drafter_file = ""
    if store:
        linked, helper_bytes = linked_helpers(store, paths[0])
        for role, path, header in linked:
            if role == "drafter":         # a model of its own, not a part: only its size counts
                drafter_file = path if path.isprintable() else ""
                continue
            files.append(path)
            headers.append(header)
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
        ("mtp_missing", "1" if role == "model" and mtp_layers(headers[0]) > 0
         and not any(has_mtp_tensors(h) for h in headers) else "0"),
        ("helper_bytes", str(helper_bytes)),
        ("table_file", file_holding(files, headers, lambda h: TABLE_TENSOR in h.shapes)),
        ("mtp_file", file_holding(files, headers, has_mtp_tensors)),
        ("drafter_file", drafter_file),
    ]


def file_holding(files, headers, test):
    """The file whose header passes test, when it is not the model's own first file (a later
    part of a split model, or a linked helper); otherwise empty. Printable only: a newline in a
    path would add lines to the key=value output."""
    for path, header in zip(files[1:], headers[1:]):
        if test(header):
            return path if path.isprintable() else ""
    return ""


SAFE_FACTS = [("tools", "false"), ("lazy_bytes", "0"), ("mtp", "0"),
              ("arch", ""), ("context_length", ""), ("role", "model"), ("needs_table", "0"), ("mtp_missing", "0"),
              ("helper_bytes", "0"), ("table_file", ""), ("mtp_file", ""), ("drafter_file", "")]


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
    if len(argv) < 1 or argv[0] not in ("facts", "dump", "fits"):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    mode, paths = argv[0], argv[1:]
    if mode == "fits":
        if len(paths) < 3 or paths[0] not in ("table", "mtp", "drafter") or "--" not in paths:
            print(__doc__.split("\n\n")[1], file=sys.stderr)
            return 2
        split = paths.index("--")
        try:
            for path in fits(paths[0], paths[1:split], paths[split + 1:]):
                print(path)
        except Exception as e:
            print("gguf_info: %s" % e, file=sys.stderr)
            return 1
        return 0
    store = None
    if mode == "facts" and len(paths) >= 2 and paths[0] == "--links":
        store, paths = paths[1], paths[2:]
    if mode == "dump":
        try:
            dump(paths)
        except Exception as e:
            print("gguf_info: %s" % e, file=sys.stderr)
            return 1
        return 0
    try:
        lines = facts(paths, store)
    except Exception as e:                        # the safe values, which cannot break a launch
        print("gguf_info: %s" % e, file=sys.stderr)
        lines = SAFE_FACTS
    for key, value in lines:
        print("%s=%s" % (key, value))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
