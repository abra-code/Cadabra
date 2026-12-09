#!/usr/bin/env python3
"""Write a GGUF file whose header names tensors at given data offsets, for size tests.

Usage: make_gguf.py <out> <data_bytes> <name>:<offset> [<name>:<offset> ...]

The file is a valid GGUF header (one metadata key, general.alignment = 32, and the tensors
as one-dimensional F32) followed by <data_bytes> of tensor data. The data is a hole: the file
is truncated to its full length, so APFS stores a 5 GiB fixture in a few blocks. Nothing
reads the data; gguf_lazy_bytes.py sizes each tensor from the gaps between offsets.
"""

import struct
import sys

ALIGN = 32


def gguf_str(s):
    b = s.encode("utf-8")
    return struct.pack("<Q", len(b)) + b


def main(out, data_bytes, specs):
    tensors = []
    for spec in specs:
        name, offset = spec.rsplit(":", 1)
        tensors.append((name, int(offset)))
    head = b"GGUF" + struct.pack("<I", 3)
    head += struct.pack("<Q", len(tensors)) + struct.pack("<Q", 1)
    head += gguf_str("general.alignment") + struct.pack("<I", 4) + struct.pack("<I", ALIGN)
    for name, offset in tensors:
        head += gguf_str(name) + struct.pack("<I", 1) + struct.pack("<Q", 1)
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
