#!/usr/bin/env python3
"""Minimal RAR 4.x writer (method "store") for the compressman suite.

  mkrar.py OUT.rar [--volume] [--dir NAME] FILE...

--volume sets the multi-volume flag in the main header (to test refusal);
--dir adds a directory entry NAME (to test the flat-archive policy).
"""

import struct
import sys
import zlib
from pathlib import Path


def hdr(htype: int, flags: int, body: bytes) -> bytes:
    # header = CRC16(2) TYPE(1) FLAGS(2) SIZE(2) body ; CRC over TYPE..end, low 16 bits of CRC32
    size = 7 + len(body)
    core = struct.pack("<BHH", htype, flags, size) + body
    crc = zlib.crc32(core) & 0xFFFF
    return struct.pack("<H", crc) + core


def main() -> None:
    args = sys.argv[1:]
    out = args.pop(0)
    volume = False
    dirs = []
    files = []
    while args:
        a = args.pop(0)
        if a == "--volume":
            volume = True
        elif a == "--dir":
            dirs.append(args.pop(0))
        else:
            files.append(a)
    with open(out, "wb") as f:
        f.write(b"Rar!\x1a\x07\x00")
        f.write(hdr(0x73, 0x0001 if volume else 0x0000, struct.pack("<HI", 0, 0)))
        for d in dirs:
            name = d.encode()
            # ATTR IS A UNIX MODE because HOST_OS is 3 (see the file entry below).
            body = struct.pack("<IIBIIBBHI", 0, 0, 3, 0, 0, 20, 0x30, len(name), 0o40755) + name
            f.write(hdr(0x74, 0x8000 | 0x00E0, body))  # LONG_BLOCK + directory window mask
        for path in files:
            data = Path(path).read_bytes()
            name = Path(path).name.encode()
            # HOST_OS = 3 is Unix, so unrar reads the final field as st_mode --
            # NOT as DOS attribute bits. It used to be 0x20, the DOS "archive"
            # flag, which as a mode is 0o40: `----r-----`, no permissions for
            # the OWNER. Root ignores that, so the suite passed by hand and
            # failed in a Nix builder, where the build user is unprivileged and
            # could not read what it had just extracted.
            body = (
                struct.pack(
                    "<IIBIIBBHI",
                    len(data),
                    len(data),
                    3,
                    zlib.crc32(data) & 0xFFFFFFFF,
                    0,
                    20,
                    0x30,
                    len(name),
                    0o100644,
                )
                + name
            )
            f.write(hdr(0x74, 0x8000, body))
            f.write(data)
        f.write(b"\xc4\x3d\x7b\x00\x40\x07\x00")  # end-of-archive block


main()
