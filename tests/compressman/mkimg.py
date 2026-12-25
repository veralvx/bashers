#!/usr/bin/env python3
"""Generate structurally valid fake disc images for the compressman suite.

mkimg.py dvd  OUT SECTORS          2048-byte sectors, PVD 'CD001' at sector 16
mkimg.py cd   OUT FRAMES MODE      2352-byte raw sectors (MODE 1 or 2 XA), sync+PVD
mkimg.py junk OUT BYTES            random bytes (not a disc image)
"""

import os
import random
import sys


def payload(n: int, seed: int) -> bytes:
    rnd = random.Random(seed)
    # mix of compressible and incompressible data so codecs have something to do
    out = bytearray()
    while len(out) < n:
        if rnd.random() < 0.6:
            out += (b"PS2 MOCK DATA %d " % rnd.randrange(50)) * 64
        else:
            out += rnd.randbytes(1024)
    return bytes(out[:n])


def dvd(out: str, sectors: int, pvdsys: bytes = b"", cnf: bytes = b"") -> None:
    # pvdsys: the ISO 9660 PVD system identifier at offset 8 of sector 16
    # ("PLAYSTATION", "PSP GAME"); empty leaves the field blank as before.
    # cnf: if given, a real (minimal) ISO 9660 tree with SYSTEM.CNF holding it.
    fs = iso9660_sectors(pvdsys, cnf) if cnf else {}
    with open(out, "wb") as f:
        for s in range(sectors):
            d = bytearray(fs[s]) if s in fs else bytearray(payload(2048, s))
            if s == 16 and not fs:
                d[0:6] = b"\x01CD001"
                if pvdsys:
                    d[8 : 8 + len(pvdsys)] = pvdsys
            f.write(d)


def both(n: int, width: int) -> bytes:
    """ISO 9660 'both-byte-order' integer: little-endian then big-endian."""
    return n.to_bytes(width, "little") + n.to_bytes(width, "big")


def dir_record(lba: int, size: int, name: bytes, *, is_dir: bool) -> bytes:
    r"""ECMA-119 9.1 directory record; 'name' bytes, or b"\x00" / b"\x01" for . and .."""
    body = bytearray()
    body += b"\x00"  # extended attribute length
    body += both(lba, 4)  # extent location
    body += both(size, 4)  # data length
    body += bytes(7)  # recording date
    body += bytes([2 if is_dir else 0])  # file flags
    body += b"\x00\x00"  # unit size, interleave gap
    body += both(1, 2)  # volume sequence number
    body += bytes([len(name)]) + name
    if len(body) % 2 == 0:
        body += b"\x00"  # pad so the record length is even
    return bytes([len(body) + 1]) + body


def iso9660_sectors(pvdsys: bytes, cnf: bytes) -> dict[int, bytes]:
    """Make a minimal filesystem, as {lba: 2048-byte data}.

    PVD at 16, terminator at 17, root dir at 18 holding SYSTEM.CNF;1, whose content sits at 19.
    """
    root_rec = dir_record(18, 2048, b"\x00", is_dir=True)
    pvd = bytearray(2048)
    pvd[0] = 1
    pvd[1:6] = b"CD001"
    pvd[6] = 1
    if pvdsys:
        pvd[8 : 8 + len(pvdsys)] = pvdsys
    pvd[80:88] = both(24, 4)  # volume space size
    pvd[120:124] = both(1, 2)  # volume set size
    pvd[124:128] = both(1, 2)  # volume sequence number
    pvd[128:132] = both(2048, 2)  # logical block size
    pvd[156 : 156 + len(root_rec)] = root_rec
    term = bytearray(2048)
    term[0] = 255
    term[1:6] = b"CD001"
    term[6] = 1
    root = bytearray(2048)
    recs = (
        dir_record(18, 2048, b"\x00", is_dir=True)
        + dir_record(18, 2048, b"\x01", is_dir=True)
        + dir_record(19, len(cnf), b"SYSTEM.CNF;1", is_dir=False)
    )
    root[: len(recs)] = recs
    data = bytearray(2048)
    data[: len(cnf)] = cnf
    return {16: bytes(pvd), 17: bytes(term), 18: bytes(root), 19: bytes(data)}


def bcd(v: int) -> int:
    return ((v // 10) << 4) | (v % 10)


def cd(
    out: str,
    frames: int,
    mode: int,
    sysid: bytes = b"",
    pvdsys: bytes = b"",
    cnf: bytes = b"",
) -> None:
    fs = iso9660_sectors(pvdsys, cnf) if cnf else {}
    with open(out, "wb") as f:
        for i in range(frames):
            lba = i + 150
            m, s, fr = lba // 4500, (lba // 75) % 60, lba % 75
            hdr = b"\x00" + b"\xff" * 10 + b"\x00" + bytes([bcd(m), bcd(s), bcd(fr), mode])
            if mode == 2:
                hdr += bytes([0, 0, 0x08, 0, 0, 0, 0x08, 0])  # XA subheader (form 1)
                data = bytearray(fs[i]) if i in fs else bytearray(payload(2048, i))
                if i == 0 and sysid:
                    data[0 : len(sysid)] = sysid
                if i == 16:
                    data[0:6] = b"\x01CD001"
                    if pvdsys:
                        data[8 : 8 + len(pvdsys)] = pvdsys
                sec = hdr + data + b"\x00" * 4 + b"\x00" * 276  # EDC + ECC (dummy)
            else:
                data = bytearray(fs[i]) if i in fs else bytearray(payload(2048, i))
                if i == 0 and sysid:
                    data[0 : len(sysid)] = sysid
                if i == 16:
                    data[0:6] = b"\x01CD001"
                    if pvdsys:
                        data[8 : 8 + len(pvdsys)] = pvdsys
                sec = hdr + data + b"\x00" * 288
            assert len(sec) == 2352
            f.write(sec)


def junk(out: str, n: int) -> None:
    with open(out, "wb") as f:
        f.write(os.urandom(n))


if __name__ == "__main__":
    k = sys.argv[1]
    cnf = b""
    if "--cnf" in sys.argv:
        i = sys.argv.index("--cnf")
        cnf = sys.argv[i + 1].encode()
        del sys.argv[i : i + 2]
    if k == "dvd":
        dvd(
            sys.argv[2],
            int(sys.argv[3]),
            sys.argv[4].encode() if len(sys.argv) > 4 else b"",
            cnf,
        )
    elif k == "cd":
        sysid = sys.argv[5].encode() if len(sys.argv) > 5 else b""
        pvdsys = sys.argv[6].encode() if len(sys.argv) > 6 else b""
        cd(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sysid, pvdsys, cnf)
    elif k == "junk":
        junk(sys.argv[2], int(sys.argv[3]))
    else:
        sys.exit("bad kind")
