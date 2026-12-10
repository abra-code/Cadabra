#!/usr/bin/env python3
"""Print 1 when a GGUF model carries its own multi-token prediction (MTP) head, else 0.

Usage: gguf_has_mtp.py <part> [<part> ...]   (every part of a split model)

An MTP head drafts the next few tokens from the model's own hidden states, and llama-server
uses it for speculative decoding with --spec-type draft-mtp. llama.cpp does not turn that on by
itself, and asking for it on a model without the head is fatal: the server exits with "context
type MTP requested but model doesn't contain MTP layers". So the launch asks only when this says
yes.

A model has the head when its metadata sets <arch>.nextn_predict_layers above 0 AND at least one
tensor is named "blk.N.nextn.*". Both, because a converter that ships the head as a separate file
(ggml-org's mtp-*.gguf) may keep the count while leaving the tensors out. Unsloth's Qwen4
GGUFs carry both (qwen4exp.nextn_predict_layers = 1, blk.40.nextn.eh_proj/enorm/hnorm).

Prints 0 when a file cannot be read: no MTP is the answer that cannot break a launch.
"""

import struct
import sys

# Byte width of every fixed-size GGUF metadata type; 8 (string) and 9 (array) are walked.
WIDTH = {0: 1, 1: 1, 7: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 10: 8, 11: 8, 12: 8}
INT_FORMAT = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 10: "Q", 11: "q"}


def mtp_in_file(path):
    """Return (nextn_predict_layers above 0, any blk.N.nextn.* tensor) for one part."""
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
        if version not in (2, 3):
            raise ValueError("unsupported GGUF version %d" % version)
        (n_tensors,) = rd("Q")
        (n_kv,) = rd("Q")
        has_count = False
        for _ in range(n_kv):
            key = read_str()
            (t,) = rd("I")
            if key.endswith(".nextn_predict_layers") and t in INT_FORMAT:
                (count,) = rd(INT_FORMAT[t])
                has_count = has_count or count > 0
            else:
                skip(t)
        has_tensor = False
        for _ in range(n_tensors):
            name = read_str()
            (n_dims,) = rd("I")
            f.seek(8 * n_dims + 4 + 8, 1)         # dimensions, type, offset
            if name.startswith("blk.") and ".nextn." in name:
                has_tensor = True
                break
    return has_count, has_tensor


def main(paths):
    has_count = False
    has_tensor = False
    for path in paths:
        count, tensor = mtp_in_file(path)
        has_count = has_count or count
        has_tensor = has_tensor or tensor
    return 1 if has_count and has_tensor else 0


if __name__ == "__main__":
    try:
        print(main(sys.argv[1:]))
    except Exception as e:                        # no MTP: cannot break a launch
        print("gguf_has_mtp: %s" % e, file=sys.stderr)
        print(0)
