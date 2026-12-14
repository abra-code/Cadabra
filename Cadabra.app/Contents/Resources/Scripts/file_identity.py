#!/usr/bin/env python3
"""Which model files are the same: APFS clone identity, and SHA-256 checksums with progress.

Usage:
  file_identity.py clones <path> [<path> ...]
  file_identity.py sha256 --status <file> <path> [<path> ...]

"clones" prints one line per path: "<clone id> TAB <clone count> TAB <path>". Two files with the
same clone id share their storage on disk: one is an APFS clone of the other (cp -c), and
deleting either frees nothing while the other remains. The count is how many files share it; a
file nobody cloned has a count of 1 and an id of its own. Both come from getattrlist with
FSOPT_ATTR_CMN_EXTENDED (ATTR_CMNEXT_CLONEID, ATTR_CMNEXT_CLONE_REFCNT). They are facts read from
the disk, so they stay right when Cadabra's checksum record is lost, and they see clones made by
other tools. A path that cannot be asked (gone, or a disk that is not APFS) prints "- TAB -".
Checked on macOS 27: a cp -c clone and its source report the same id with a count of 2, and a
full copy reports its own id with a count of 1.

"sha256" hashes each path in turn and prints "sha256 TAB <hex> TAB <bytes> <mtime> TAB <path>" as
each one finishes, so a stopped run keeps the files it completed. "<bytes> <mtime>" is the size
and modification time (whole seconds) the file had while it was read, as stat -f '%z %m' prints
them: the caller records the checksum only while the file still has them, since a file written
to after it was read no longer has that checksum. While it runs it rewrites <file> with the total
number of bytes read so far, for a progress bar. A path that cannot be read, or that was written
to while it was read, prints "error TAB <reason> TAB <path>" and the rest go on.

The hashing is Apple's CommonCrypto, not hashlib. CommonCrypto uses the chip's SHA-256
instructions: 2.45 GB/s on one core of an M1 Pro, below the disk's read speed, so one file
cannot go faster and files are hashed one after another. The bundled Python's hashlib measured
0.36 GB/s (2026-12-14), which made an 11.5 GB file take 35 seconds instead of about 5.

The status is 0 unless the arguments are wrong.
"""

import binascii
import ctypes
import os
import struct
import sys
import time

CHUNK = 16 * 1024 * 1024
STATUS_INTERVAL = 0.25

ATTR_BIT_MAP_COUNT = 5
FSOPT_ATTR_CMN_EXTENDED = 0x20
ATTR_CMNEXT_CLONEID = 0x100
ATTR_CMNEXT_CLONE_REFCNT = 0x1000


class Sha256:
    """SHA-256 through CommonCrypto (CC_SHA256_Init / Update / Final)."""

    _lib = None

    def __init__(self):
        if Sha256._lib is None:
            lib = ctypes.CDLL("/usr/lib/system/libcommonCrypto.dylib")
            lib.CC_SHA256_Init.argtypes = [ctypes.c_void_p]
            lib.CC_SHA256_Update.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
            lib.CC_SHA256_Final.argtypes = [ctypes.c_char_p, ctypes.c_void_p]
            Sha256._lib = lib
        # CC_SHA256_CTX is 104 bytes; the buffer is larger on purpose.
        self._ctx = ctypes.create_string_buffer(256)
        Sha256._lib.CC_SHA256_Init(self._ctx)

    def update(self, data):
        # One call per chunk: CHUNK is far below the 4 GiB a CC_LONG can count.
        Sha256._lib.CC_SHA256_Update(self._ctx, data, len(data))

    def hexdigest(self):
        out = ctypes.create_string_buffer(32)
        Sha256._lib.CC_SHA256_Final(out, self._ctx)
        return binascii.hexlify(out.raw).decode("ascii")


class AttrList(ctypes.Structure):
    _fields_ = [("bitmapcount", ctypes.c_ushort), ("reserved", ctypes.c_ushort),
                ("commonattr", ctypes.c_uint), ("volattr", ctypes.c_uint),
                ("dirattr", ctypes.c_uint), ("fileattr", ctypes.c_uint),
                ("forkattr", ctypes.c_uint)]


def clone_identity(libc, path):
    """(clone id, clone count) of the file at path, or None."""
    request = AttrList(ATTR_BIT_MAP_COUNT, 0, 0, 0, 0, 0,
                       ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)
    buf = ctypes.create_string_buffer(64)
    # Links are followed (no FSOPT_NOFOLLOW): a huggingface_hub snapshot entry is a link to the
    # file that holds the data.
    if libc.getattrlist(os.fsencode(path), ctypes.byref(request), buf, len(buf),
                        FSOPT_ATTR_CMN_EXTENDED) != 0:
        return None
    length, clone_id, count = struct.unpack_from("<IQI", buf.raw)
    if length < 16 or clone_id == 0:
        return None
    return clone_id, count


def cmd_clones(paths):
    libc = ctypes.CDLL("/usr/lib/libc.dylib", use_errno=True)
    # int getattrlist(const char *, struct attrlist *, void *, size_t, unsigned int): declared, so
    # the size and the options are passed at their full width.
    libc.getattrlist.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p,
                                 ctypes.c_size_t, ctypes.c_uint]
    libc.getattrlist.restype = ctypes.c_int
    for path in paths:
        identity = clone_identity(libc, path)
        if identity is None:
            print("-\t-\t%s" % path)
        else:
            print("%d\t%d\t%s" % (identity[0], identity[1], path))
    return 0


def write_status(status_path, done):
    tmp = status_path + ".tmp"
    with open(tmp, "w") as f:
        f.write("%d\n" % done)
    os.replace(tmp, status_path)


def cmd_sha256(status_path, paths):
    done = 0
    last = 0.0
    write_status(status_path, done)
    for path in paths:
        digest = Sha256()
        try:
            with open(path, "rb", buffering=0) as f:
                before = os.fstat(f.fileno())
                while True:
                    block = f.read(CHUNK)
                    if not block:
                        break
                    digest.update(block)
                    done += len(block)
                    now = time.monotonic()
                    if now - last >= STATUS_INTERVAL:
                        write_status(status_path, done)
                        last = now
                after = os.fstat(f.fileno())
        except OSError as error:
            print("error\t%s\t%s" % (error.strerror or "unreadable", path), flush=True)
            continue
        if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
            print("error\tchanged while read\t%s" % path, flush=True)
            continue
        print("sha256\t%s\t%d %d\t%s" % (digest.hexdigest(), before.st_size,
                                          int(before.st_mtime), path), flush=True)
    write_status(status_path, done)
    return 0


def main(argv):
    if len(argv) >= 2 and argv[0] == "clones":
        return cmd_clones(argv[1:])
    if len(argv) >= 4 and argv[0] == "sha256" and argv[1] == "--status":
        return cmd_sha256(argv[2], argv[3:])
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
