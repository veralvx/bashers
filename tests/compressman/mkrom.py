#!/usr/bin/env python3
"""Synthetic cartridge ROMs for the compressman suite.

    mkrom.py gb  OUT [--gbc] [--size KIB]   Game Boy (or Color) cartridge
    mkrom.py gba OUT [--size KIB] [--bad]   Game Boy Advance cartridge
    mkrom.py a78 OUT [--size KIB] [--bad]   Atari 7800 with A78 header
    mkrom.py atr|car|xex OUT [--bad]       Atari 8-bit disk / cartridge / executable
    mkrom.py raw OUT --size KIB            headerless bytes (Atari 2600/5200 dumps)
    mkrom.py n64 OUT [z64|v64|n64]         Nintendo 64, one of the three byte orders
    mkrom.py nds OUT [--bad]               Nintendo DS cartridge header
    mkrom.py 3ds OUT [--bad]               Nintendo 3DS NCSD image

Every byte that identification or a real emulator would inspect is set per the
console's own spec; the rest is random so two fixtures never share a checksum.

Game Boy, per Pan Docs "The Cartridge Header": the 48-byte Nintendo logo at
$0104-$0133 (the boot ROM refuses to start without it), the title at $0134, the
CGB flag at $0143 (bit 7 = Color), and the header checksum at $014D computed as
`x = x - rom[a] - 1` over $0134-$014C. --bad-logo corrupts one logo byte to make
a fixture that must be REFUSED.
"""

import os
import sys
from pathlib import Path

GB_LOGO = bytes.fromhex(
    "ceed6666cc0d000b03730083000c000d0008111f8889000edccc6ee6ddddd999"
    "bbbb67636e0eecccdddc999fbbb9333e"
)


def gb(out: str, *, gbc: bool = False, size_kib: int = 32, bad_logo: bool = False) -> None:
    rom = bytearray(os.urandom(size_kib * 1024))
    rom[0x104:0x134] = GB_LOGO
    if bad_logo:
        rom[0x104] ^= 0xFF
    rom[0x134:0x144] = b"COMPRESSMAN TEST"[:16].ljust(16, b"\0")
    rom[0x143] = 0x80 if gbc else 0x00
    rom[0x147] = 0x00  # ROM ONLY
    rom[0x148] = 0x00  # 32 KiB
    rom[0x149] = 0x00  # no RAM
    x = 0
    for a in range(0x134, 0x14D):
        x = (x - rom[a] - 1) & 0xFF
    rom[0x14D] = x
    with open(out, "wb") as f:
        f.write(rom)


# GBATEK header via devkitPro's gbafix.c: the 156-byte logo at 0x04, fixed 0x96 at 0xB2.
GBA_LOGO = bytes.fromhex(
    "24ffae51699aa2213d84820a84e409ad11248b98c0817f21a352be199309ce2010464a4af82731ec58c7e8"
    "3382e3cebf85f4df94ce4b09c194568ac01372a7fc9f844d73a3ca9a615897a327fc039876231dc7610304"
    "ae56bf38840040a70efdff52fe036f9530f197fbc08560d68025a963be03014e38e2f9a234ffbb3e034478"
    "0090cb88113a9465c07c6387f03cafd625e48b380aac7221d4f807"
)


def gba(out: str, *, size_kib: int = 64, bad: bool = False) -> None:
    rom = bytearray(os.urandom(size_kib * 1024))
    rom[0x04:0xA0] = GBA_LOGO
    rom[0xA0:0xAC] = b"COMPRESSMAN "
    rom[0xB2] = 0x96
    if bad:
        rom[0xB2] = 0x00
    Path(out).write_bytes(rom)


def a78(out: str, *, size_kib: int = 48, bad: bool = False) -> None:
    # MAME a78_slot.cpp: byte 0 version, bytes 1..16 "ATARI7800" space-padded, 128-byte header
    hdr = bytearray(128)
    hdr[0] = 1
    hdr[1:17] = b"ATARI7800".ljust(16, b" ")
    if bad:
        hdr[1:17] = b"NOTATARI".ljust(16, b" ")
    Path(out).write_bytes(bytes(hdr) + os.urandom(size_kib * 1024))


def atari800(out: str, kind: str, *, bad: bool = False) -> None:
    # atari800/atari800: afile.h ATR magic 0x96 0x02; cartridge.c "CART"; binload.c 0xFFFF marker
    if kind == "atr":
        hdr = bytearray(16)
        hdr[0], hdr[1] = 0x96, 0x02
        body = os.urandom(16 * 128)
    elif kind == "car":
        hdr = bytearray(16)
        hdr[0:4] = b"CART"
        body = os.urandom(8 * 1024)
    else:  # xex
        hdr = bytearray(b"\xff\xff")
        body = b"\x00\x20\xff\x20" + os.urandom(256)
    if bad:
        hdr[0] ^= 0xFF
    Path(out).write_bytes(bytes(hdr) + body)


def n64(out: str, order: str = "z64", size_kib: int = 64) -> None:
    # mupen64plus-core rom.c: z64 80371240, v64 37804012 (size % 2), n64 40123780 (size % 4)
    sig = {
        "z64": b"\x80\x37\x12\x40",
        "v64": b"\x37\x80\x40\x12",
        "n64": b"\x40\x12\x37\x80",
    }[order]
    Path(out).write_bytes(sig + os.urandom(size_kib * 1024 - 4))


def nds(out: str, *, size_kib: int = 64, bad: bool = False) -> None:
    # melonDS NDS_Header.h via offsetof: logo at 0xC0 (the GBA logo), its CRC-16 0xCF56 at 0x15C LE
    rom = bytearray(os.urandom(size_kib * 1024))
    rom[0xC0:0x15C] = GBA_LOGO
    rom[0x15C:0x15E] = (0xCF56).to_bytes(2, "little")
    if bad:
        rom[0x15C] ^= 0xFF
    Path(out).write_bytes(rom)


def n3ds(out: str, *, size_kib: int = 64, bad: bool = False) -> None:
    # GodMode9 ncsd.h: 0x100-byte signature, then "NCSD"
    rom = bytearray(os.urandom(size_kib * 1024))
    rom[0x100:0x104] = b"NCSD" if not bad else b"XXXX"
    Path(out).write_bytes(rom)


def raw(out: str, size_kib: int) -> None:
    Path(out).write_bytes(os.urandom(size_kib * 1024))


def main() -> None:
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__)
    kind, out = a[0], a[1]
    bad = "--bad-logo" in a or "--bad" in a
    size = int(a[a.index("--size") + 1]) if "--size" in a else None
    if kind == "gb":
        gb(out, gbc="--gbc" in a, size_kib=size or 32, bad_logo=bad)
    elif kind == "gba":
        gba(out, size_kib=size or 64, bad=bad)
    elif kind == "a78":
        a78(out, size_kib=size or 48, bad=bad)
    elif kind in ("atr", "car", "xex"):
        atari800(out, kind, bad=bad)
    elif kind == "n64":
        n64(
            out,
            order=next((x for x in ("z64", "v64", "n64") if x in a[2:]), "z64"),
            size_kib=size or 64,
        )
    elif kind == "nds":
        nds(out, size_kib=size or 64, bad=bad)
    elif kind == "3ds":
        n3ds(out, size_kib=size or 64, bad=bad)
    elif kind == "raw":
        raw(out, size or 4)
    else:
        sys.exit(__doc__)


main()
