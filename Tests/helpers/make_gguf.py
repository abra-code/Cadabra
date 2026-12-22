#!/usr/bin/env python3
"""Write a GGUF file whose header names tensors at given data offsets, for model-facts tests.

Usage: make_gguf.py <out> <data_bytes> <spec> [<spec> ...]

A spec is either a tensor, <name>:<offset> or <name>:<offset>:<dims> (dims as "128x150", the
first dimension first; one-dimensional of 1 element by default), or a metadata key, @<key>=<type>:<value>, where
<type> is u32, i32, f32, bool (true/false), str, strs (a string array, values split on ","),
or i32s (an int32 array, values split on ",").

The file is a valid GGUF header (general.alignment = 32, then the keys given, then the tensors
as F32 of the dimensions given) followed by <data_bytes> of tensor data. The data is a hole: the file
is truncated to its full length, so APFS stores a 5 GiB fixture in a few blocks. Nothing
reads the data; the reader (gguf-info) sizes each tensor from the gaps between offsets.
"""

import struct
import sys

ALIGN = 32


def gguf_str(s):
    b = s.encode("utf-8")
    return struct.pack("<Q", len(b)) + b


def gguf_value(kind, text):
    """The GGUF type id and encoded value of one @key=<type>:<value> spec."""
    if kind == "u32":
        return 4, struct.pack("<I", int(text))
    if kind == "i32":
        return 5, struct.pack("<i", int(text))
    if kind == "f32":
        return 6, struct.pack("<f", float(text))
    if kind == "bool":
        return 7, struct.pack("<?", text == "true")
    if kind == "str":
        return 8, gguf_str(text)
    if kind == "strs":
        items = text.split(",")
        body = struct.pack("<I", 8) + struct.pack("<Q", len(items))
        return 9, body + b"".join(gguf_str(i) for i in items)
    if kind == "i32s":
        items = [int(i) for i in text.split(",")]
        body = struct.pack("<I", 5) + struct.pack("<Q", len(items))
        return 9, body + b"".join(struct.pack("<i", i) for i in items)
    raise ValueError("unknown metadata type " + kind)


def main(out, data_bytes, specs):
    tensors = []
    kvs = [("general.alignment", 4, struct.pack("<I", ALIGN))]
    for spec in specs:
        if spec.startswith("@"):
            key, typed = spec[1:].split("=", 1)
            kind, text = typed.split(":", 1)
            type_id, value = gguf_value(kind, text)
            kvs.append((key, type_id, value))
        else:
            fields = spec.split(":")
            dims = [int(d) for d in fields[2].split("x")] if len(fields) == 3 else [1]
            tensors.append((fields[0], int(fields[1]), dims))
    head = b"GGUF" + struct.pack("<I", 3)
    head += struct.pack("<Q", len(tensors)) + struct.pack("<Q", len(kvs))
    for key, type_id, value in kvs:
        head += gguf_str(key) + struct.pack("<I", type_id) + value
    for name, offset, dims in tensors:
        head += gguf_str(name) + struct.pack("<I", len(dims))
        head += b"".join(struct.pack("<Q", d) for d in dims)
        head += struct.pack("<I", 0) + struct.pack("<Q", offset)
    data_start = (len(head) + ALIGN - 1) // ALIGN * ALIGN
    with open(out, "wb") as f:
        f.write(head)
        f.write(b"\0" * (data_start - len(head)))
        f.truncate(data_start + data_bytes)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    main(sys.argv[1], int(sys.argv[2]), sys.argv[3:])
