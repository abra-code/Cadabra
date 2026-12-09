#!/usr/bin/env python3
"""Print how many bytes of a GGUF model llama.cpp reads on demand instead of loading.

Usage: gguf_lazy_bytes.py <part> [<part> ...]   (every part of a split model)

Some architectures carry a per-layer token lookup table ("per_layer_token_embd.weight") that
llama.cpp maps and reads only the rows a batch needs, rather than loading it. In llama.cpp
b12977 Qwen4, Gemma 4, DeepSeek 4.1 and Hunyuan v4 flash mark it so (TENSOR_READ_LAZY in
src/models/*.cpp), and the default lazy mode ("auto") applies it only to tensors over 4 GiB
(llama_model_loader::lazy_read::add). Such a table is never in GPU memory and stays mostly on
disk, so it does not count toward the memory a model needs: 10.7 of the 22.8 GiB of
Qwen4-35B-A3B UD-IQ2_XS.

Prints one integer, the bytes of those tensors, and 0 when there are none or a file cannot be
read: an unreadable model is then sized by its files, the conservative answer.

A tensor's size is the distance from its data offset to the next tensor's (or the end of the
file), which needs no table of quantization formats. That includes at most one alignment's
worth of padding, which cannot move a tensor across the 4 GiB line in practice.
"""

import struct
import sys

LAZY_TENSOR_NAMES = {"per_layer_token_embd.weight"}
LAZY_MIN_BYTES = 4 * 1024 * 1024 * 1024    # llama.cpp: lazy only when ggml_nbytes > this

# Byte width of every fixed-size GGUF metadata type; 8 (string) and 9 (array) are walked.
WIDTH = {0: 1, 1: 1, 7: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 10: 8, 11: 8, 12: 8}


def lazy_bytes_in_file(path):
    with open(path, "rb") as f:
        def rd(fmt):
            n = struct.calcsize(fmt)
            data = f.read(n)
            if len(data) != n:
                raise ValueError("truncated header")
            return struct.unpack("<" + fmt, data)

        def read_str():
            (n,) = rd("Q")
            data = f.read(n)
            if len(data) != n:
                raise ValueError("truncated string")
            return data.decode("utf-8", errors="replace")

        def skip(t):
            if t == 8:
                (n,) = rd("Q")
                f.seek(n, 1)
            elif t == 9:
                (et,) = rd("I")
                (n,) = rd("Q")
                w = WIDTH.get(et)
                if w is not None:
                    f.seek(n * w, 1)
                else:
                    for _ in range(n):
                        skip(et)
            elif t in WIDTH:
                f.seek(WIDTH[t], 1)
            else:
                raise ValueError("unknown metadata type %d" % t)

        if f.read(4) != b"GGUF":
            raise ValueError("not a GGUF file")
        (version,) = rd("I")
        if version not in (2, 3):                 # v1 used 32-bit counts; big-endian reads huge
            raise ValueError("unsupported GGUF version %d" % version)
        (n_tensors,) = rd("Q")
        (n_kv,) = rd("Q")
        alignment = 32
        for _ in range(n_kv):
            key = read_str()
            (t,) = rd("I")
            if key == "general.alignment" and t == 4:
                (alignment,) = rd("I")
            else:
                skip(t)
        tensors = []
        for _ in range(n_tensors):
            name = read_str()
            (n_dims,) = rd("I")
            f.seek(8 * n_dims + 4, 1)             # dimensions, then the type
            (offset,) = rd("Q")
            tensors.append((offset, name))
        if alignment <= 0:
            alignment = 32
        data_start = (f.tell() + alignment - 1) // alignment * alignment
        f.seek(0, 2)
        data_size = f.tell() - data_start

    tensors.sort()
    total = 0
    for i, (offset, name) in enumerate(tensors):
        if name not in LAZY_TENSOR_NAMES:
            continue
        end = tensors[i + 1][0] if i + 1 < len(tensors) else data_size
        size = end - offset
        if size > LAZY_MIN_BYTES:
            total += size
    return total


def main(paths):
    total = 0
    for path in paths:
        total += lazy_bytes_in_file(path)
    return total


if __name__ == "__main__":
    try:
        print(main(sys.argv[1:]))
    except Exception as e:                        # sized by its files instead
        print("gguf_lazy_bytes: %s" % e, file=sys.stderr)
        print(0)
