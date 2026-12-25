#!/usr/bin/env python3
"""Generate structurally plausible fake GameCube / Wii disc images for the compressman suite.

mkwii.py gc  OUT MEGABYTES [GAMEID]   GameCube disc: magic 0xC2339F3D at 0x1C
mkwii.py wii OUT MEGABYTES [GAMEID]   Wii disc: magic 0x5D1C9EA3 at 0x18, empty partition table
"""

import random
import struct
import sys
from pathlib import Path


def payload(n: int, seed: int) -> bytes:
    rnd = random.Random(seed)
    out = bytearray()
    while len(out) < n:
        if rnd.random() < 0.7:
            out += (b"WII MOCK DATA %d " % rnd.randrange(50)) * 64
        else:
            out += rnd.randbytes(1024)
    return bytes(out[:n])


def header(kind: str, game_id: str) -> bytes:
    h = bytearray(0x440)
    h[0:6] = game_id.encode()[:6].ljust(6, b"0")
    if kind == "gc":
        h[0x1C:0x20] = struct.pack(">I", 0xC2339F3D)
    else:
        h[0x18:0x1C] = struct.pack(">I", 0x5D1C9EA3)
    h[0x20:0x40] = b"MOCK DISC FOR TESTING".ljust(0x20, b"\0")
    if kind == "gc":
        # minimal but valid GameCube layout: DOL at 0x10000, FST at 0x8000 (root only), apploader at
        # 0x2440
        h[0x420:0x424] = struct.pack(">I", 0x10000)  # DOL offset
        h[0x424:0x428] = struct.pack(">I", 0x8000)  # FST offset
        h[0x428:0x42C] = struct.pack(
            ">I", 31
        )  # FST size: 2 entries (24) + "\0a.bin\0" (7); last byte must be 0
        h[0x42C:0x430] = struct.pack(">I", 31)  # max FST size
    return bytes(h)


def make(kind: str, out: str, mb: int, game_id: str) -> None:
    total = mb * 1024 * 1024
    with open(out, "wb") as f:
        f.write(header(kind, game_id))
        written = 0x440
        if kind == "wii":
            # zero partition table region at 0x40000 (no partitions) is fine for our purposes
            pass
        chunk = 1 << 20
        i = 0
        while written < total:
            n = min(chunk, total - written)
            data = bytearray(payload(n, i))
            if kind == "wii" and written <= 0x40000 < written + n:
                off = 0x40000 - written
                data[off : off + 32] = b"\0" * 32  # 0 partitions
            if kind == "gc" and i == 0:
                # apploader header at 0x2440, root-only FST at 0x8000 (one file entry), tiny DOL at
                # 0x10000
                data[0x2440 - 0x440 : 0x2440 - 0x440 + 0x20] = b"2004/01/01".ljust(
                    0x10, b"\0"
                ) + struct.pack(">IIII", 0x81200000, 0x100, 0, 0)
                fst = struct.pack(">BBHII", 1, 0, 0, 0, 2)  # root dir, 2 entries total
                fst += struct.pack(">BBHII", 0, 0, 1, 0x12000, 0x1000)  # file "a.bin" at 0x12000
                fst += b"\0a.bin\0"
                data[0x8000 - 0x440 : 0x8000 - 0x440 + len(fst)] = fst
                dol = bytearray(0x100)
                dol[0xE0:0xE4] = struct.pack(">I", 0x80003100)
                data[0x10000 - 0x440 : 0x10000 - 0x440 + 0x100] = dol
            f.write(bytes(data))
            written += n
            i += 1


if __name__ == "__main__" and sys.argv[1] != "wbfs":
    kind, out, mb = sys.argv[1], sys.argv[2], int(sys.argv[3])
    gid = sys.argv[4] if len(sys.argv) > 4 else ("GMOCK1" if kind == "gc" else "RMOCK1")
    make(kind, out, mb, gid)


def wbfs(out: str, disc_path: str, split_at: int | None = None) -> None:
    """Wrap the first 2 MiB of a disc image into a minimal WBFS container (one disc).

    Layout follows libwbfs: hd sector 512 B, wbfs sector 2 MiB, disc 0 info at hd sector 1.
    """
    hd_s, wb_s = 9, 21
    hd, wb = 1 << hd_s, 1 << wb_s
    wii_sectors = 143432  # Wii disc size / 0x8000
    n_per_disc = wii_sectors >> (wb_s - 15)  # 2241 wbfs sectors per disc
    with open(disc_path, "rb") as f:
        first = f.read(wb)
    first = first.ljust(wb, b"\0")
    total = 2 * wb  # sector 0 (header area) + one data sector
    head = bytearray(hd)
    head[0:4] = b"WBFS"
    head[4:8] = struct.pack(">I", total // hd)
    head[8] = hd_s
    head[9] = wb_s
    head[12] = 1  # disc_table[0] = used
    info = bytearray(0x100 + 2 * n_per_disc)
    info[0:0x100] = first[0:0x100]
    info[0x100:0x102] = struct.pack(
        ">H", 1
    )  # wlba[0] -> data sector 1; the rest stay 0 (unmapped = zeros)
    data = bytearray(total)
    data[0:hd] = head
    data[hd : hd + len(info)] = info
    data[wb : 2 * wb] = first
    if split_at is None:
        Path(out).write_bytes(data)
    else:
        Path(out).write_bytes(data[:split_at])
        Path(out[:-4] + "wbf1").write_bytes(data[split_at:])


if __name__ == "__main__" and sys.argv[1] == "wbfs":
    wbfs(sys.argv[2], sys.argv[3], int(sys.argv[4]) if len(sys.argv) > 4 else None)
