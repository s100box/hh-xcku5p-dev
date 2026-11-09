# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""micro-SD, READ ONLY (ku5p_sd, 0x00_2000).

The card may hold disk images that other designs boot from. This module
has no write path at all: it never writes UNLOCK, never fills the buffer,
and never sets CTRL.WRITE. It checks at the end that the block's write
guard is not armed and never refused a write.
"""

from __future__ import annotations

import time
from dataclasses import dataclass

from . import regs
from .bridge import Bridge
from .report import Result, hexdump

CTRL, STATUS, LBA, UNLOCK, CYCLES, RCA, OCR, DEBUG = 0x000, 0x004, 0x008, 0x00C, 0x010, 0x014, 0x018, 0x01C
CID0, CSD0, CONFIG, BUF = 0x020, 0x030, 0x040, 0x800
C_INIT, C_READ = 1, 2       # C_WRITE (4) deliberately not defined
ST_BUSY, ST_DONE, ST_ERR, ST_PRESENT = 1, 2, 4, 8
ST_CARD_HC, ST_HS, ST_UNLOCKED, ST_HELD = 1 << 8, 1 << 9, 1 << 10, 1 << 11
ST_WR_REFUSED, ST_OP_REFUSED, ST_BUF_REFUSED = 1 << 16, 1 << 17, 1 << 18

ERR_CODES = {1: "command/data timeout", 2: "CMD8 failed", 3: "R1 status error", 4: "read CRC",
             5: "write CRC token", 6: "write busy timeout", 7: "whole-init timeout",
             8: "read-start timeout", 15: "engine never took the request"}

# SD Association manufacturer IDs seen in the wild (not an official list).
MIDS = {0x01: "Panasonic", 0x02: "Toshiba/Kioxia", 0x03: "SanDisk", 0x1B: "Samsung", 0x1D: "ADATA",
        0x27: "Phison", 0x28: "Lexar", 0x31: "Silicon Power", 0x41: "Kingston", 0x74: "Transcend",
        0x76: "Patriot", 0x82: "Sony", 0x9F: "Kingston/Longsys", 0xAD: "Longsys"}

PART_TYPES = {0x00: "empty", 0x01: "FAT12", 0x04: "FAT16 <32M", 0x05: "extended", 0x06: "FAT16",
              0x07: "NTFS/exFAT", 0x0B: "FAT32 CHS", 0x0C: "FAT32 LBA", 0x0E: "FAT16 LBA",
              0x0F: "extended LBA", 0x82: "Linux swap", 0x83: "Linux", 0x8E: "Linux LVM",
              0xA5: "FreeBSD", 0xA6: "OpenBSD", 0xA9: "NetBSD", 0xDA: "non-FS data",
              0xEE: "GPT protective", 0xEF: "EFI system", 0xFD: "Linux RAID"}


def bits(v: int, hi: int, lo: int) -> int:
    return v >> lo & ((1 << (hi - lo + 1)) - 1)


def words_to_128(words: list[int]) -> int:
    """Register words n = bits [32n+31:32n] -> one 128-bit integer."""
    return sum(w << 32 * i for i, w in enumerate(words))


@dataclass
class Cid:
    mid: int
    oid: str
    pnm: str
    prv: str
    psn: int
    year: int
    month: int

    @property
    def maker(self) -> str:
        return MIDS.get(self.mid, "unknown")


def decode_cid(cid: int) -> Cid:
    def asc(v, n):
        return "".join(chr(c) if 32 <= c < 127 else "?" for c in v.to_bytes(n, "big"))
    prv = bits(cid, 63, 56)
    return Cid(mid=bits(cid, 127, 120), oid=asc(bits(cid, 119, 104), 2), pnm=asc(bits(cid, 103, 64), 5),
               prv=f"{prv >> 4}.{prv & 0xF}", psn=bits(cid, 55, 24),
               year=2000 + bits(cid, 19, 12), month=bits(cid, 11, 8))


@dataclass
class Csd:
    version: int        # 1, 2 or 3 (CSD_STRUCTURE + 1)
    capacity: int       # bytes
    tran_speed: int
    ccc: int


def decode_csd(csd: int) -> Csd:
    struct = bits(csd, 127, 126)
    if struct == 0:
        c_size, mult, bl_len = bits(csd, 73, 62), bits(csd, 49, 47), bits(csd, 83, 80)
        cap = (c_size + 1) * (1 << (mult + 2)) * (1 << bl_len)
    elif struct == 1:
        cap = (bits(csd, 69, 48) + 1) * 512 * 1024
    else:
        cap = (bits(csd, 75, 48) + 1) * 512 * 1024
    return Csd(version=struct + 1, capacity=cap, tran_speed=bits(csd, 103, 96), ccc=bits(csd, 95, 84))


def decode_ocr(ocr: int) -> str:
    volts = [f"{2.7 + 0.1 * (b - 15):.1f}-{2.8 + 0.1 * (b - 15):.1f}" for b in range(15, 24) if ocr >> b & 1]
    rng = f"{volts[0].split('-')[0]}-{volts[-1].split('-')[1]} V" if volts else "no voltage window"
    return (f"{'ready' if ocr >> 31 & 1 else 'BUSY'}, "
            f"{'SDHC/SDXC (block addressed)' if ocr >> 30 & 1 else 'SDSC (byte addressed)'}, {rng}"
            + (", S18A" if ocr >> 24 & 1 else ""))


def fmt_bytes(n: int) -> str:
    for unit, div in (("GiB", 1 << 30), ("MiB", 1 << 20), ("KiB", 1 << 10)):
        if n >= div:
            return f"{n / div:.2f} {unit}"
    return f"{n} B"


def parse_mbr(sector: bytes) -> list[dict] | None:
    """Four primary entries, or None without the 55 AA signature."""
    if sector[510:512] != b"\x55\xaa":
        return None
    parts = []
    for i in range(4):
        e = sector[446 + 16 * i: 462 + 16 * i]
        ptype = e[4]
        if ptype == 0:
            continue
        parts.append({"n": i + 1, "boot": e[0] == 0x80, "type": ptype,
                      "type_name": PART_TYPES.get(ptype, "?"),
                      "start": int.from_bytes(e[8:12], "little"),
                      "sectors": int.from_bytes(e[12:16], "little")})
    return parts


def parse_gpt_header(sector: bytes) -> dict | None:
    if sector[0:8] != b"EFI PART":
        return None
    le = int.from_bytes
    return {"entries_lba": le(sector[72:80], "little"), "entries": le(sector[80:84], "little"),
            "first_usable": le(sector[40:48], "little"), "last_usable": le(sector[48:56], "little")}


class SdCard:
    def __init__(self, br: Bridge, base: int = regs.SD):
        self.br = br
        self.base = base

    def _wait(self, timeout: float) -> int:
        deadline = time.monotonic() + timeout
        while True:
            st = self.br.rd(self.base + STATUS)
            if not st & ST_BUSY:
                return st
            if time.monotonic() > deadline:
                raise TimeoutError(f"SD still BUSY after {timeout} s (STATUS {st:#x})")
            time.sleep(0.01)

    def init(self) -> int:
        self.br.wr(self.base + CTRL, C_INIT)
        return self._wait(4.0)

    def registers(self) -> dict:
        w = self.br.read(self.base + STATUS, 16)      # STATUS .. CONFIG
        return {"status": w[0], "lba": w[1], "cycles": w[3], "rca": w[4] & 0xFFFF, "ocr": w[5],
                "debug": w[6], "cid": words_to_128(w[7:11]), "csd": words_to_128(w[11:15]),
                "config": w[15]}

    def read_block(self, lba: int) -> tuple[bytes, int]:
        """Block ``lba`` into the buffer and back to the host; (data, cycles)."""
        self.br.wr(self.base + LBA, lba)
        self.br.wr(self.base + CTRL, C_READ)
        st = self._wait(1.0)
        if not st & ST_DONE or st & ST_ERR:
            raise IOError(f"read of LBA {lba} failed: STATUS {st:#x}, "
                          f"{ERR_CODES.get(st >> 4 & 0xF, 'error ' + str(st >> 4 & 0xF))}")
        cyc = self.br.rd(self.base + CYCLES)
        words = self.br.read(self.base + BUF, 128)
        return b"".join(w.to_bytes(4, "little") for w in words), cyc


def run_sd(br: Bridge, res: Result, read_lba: int | None = None, count: int = 1):
    """Initialize, inspect metadata and optionally read blocks; never unlock writes."""
    sd = SdCard(br)
    st = sd.init()
    code = st >> 4 & 0xF
    if st & ST_ERR or not st & ST_PRESENT:
        why = ERR_CODES.get(code, f"error {code}")
        if code == 1:
            res.skip(f"no card answered ({why})")
        else:
            res.fail(f"card init failed: {why} (STATUS {st:#x})")
        return
    r = sd.registers()
    cfg = r["config"]
    res.line(f"  STATUS {st:#010x}: PRESENT, {'SDHC/SDXC' if st & ST_CARD_HC else 'SDSC'}, "
             f"{'high speed' if st & ST_HS else 'default speed'}; init {r['cycles'] / 1e5:.1f} ms")
    res.line(f"  clocks: init {100 / (2 * ((cfg & 0x7F) + 1)):.3f} MHz, data "
             f"{100 / (2 * ((cfg >> 8 & 0x7F) + 1)):.1f} MHz; HS_ENABLE {cfg >> 24 & 1}")
    c = decode_cid(r["cid"])
    res.line(f"  CID {r['cid']:032x}")
    res.line(f"    manufacturer {c.mid:#04x} ({c.maker}), OEM '{c.oid}', product '{c.pnm}', "
             f"rev {c.prv}, serial {c.psn:#010x}, made {c.year}-{c.month:02d}")
    d = decode_csd(r["csd"])
    res.line(f"  CSD {r['csd']:032x}")
    res.line(f"    version {d.version}.0, capacity {d.capacity:,} bytes ({fmt_bytes(d.capacity)}), "
             f"TRAN_SPEED {d.tran_speed:#04x}, CCC {d.ccc:#05x}")
    res.line(f"  OCR {r['ocr']:#010x}: {decode_ocr(r['ocr'])}   RCA {r['rca']:#06x}")
    res.check(1 <= c.month <= 12, f"CID date month {c.month} is not a month")
    res.check(d.capacity > 0, "CSD gives no capacity")
    res.check(bool(st & ST_CARD_HC) == bool(r["ocr"] >> 30 & 1), "STATUS.CARD_HC disagrees with OCR.CCS")

    sec0, cyc = sd.read_block(0)
    res.line(f"  sector 0 read in {cyc / 100:.0f} us ({512 * 100 / cyc:.1f} MB/s single block)")
    mbr = parse_mbr(sec0)
    if mbr is None:
        res.line("  sector 0 has no 55 AA signature: no MBR (a raw or superfloppy card)")
    else:
        res.line("  MBR partitions:")
        res.line(f"    {'#':<2} {'boot':<5} {'type':<24} {'start LBA':>12} {'sectors':>12} {'size':>11}")
        for p in mbr:
            res.line(f"    {p['n']:<2} {'*' if p['boot'] else '':<5} {p['type']:#04x} {p['type_name']:<19} "
                     f"{p['start']:>12,} {p['sectors']:>12,} {fmt_bytes(p['sectors'] * 512):>11}")
            end = p["start"] + p["sectors"]
            if p["type"] != 0xEE and end * 512 > d.capacity:
                res.line(f"      note: partition {p['n']} ends past the card's capacity")
        if not mbr:
            res.line("    (no entries)")
        if any(p["type"] == 0xEE for p in mbr):
            gpt = parse_gpt_header(sd.read_block(1)[0])
            if gpt:
                res.line(f"  GPT header at LBA 1: {gpt['entries']} entries at LBA {gpt['entries_lba']}, "
                         f"usable {gpt['first_usable']}..{gpt['last_usable']}")
    if read_lba is not None:
        for lba in range(read_lba, read_lba + count):
            data, _ = sd.read_block(lba)
            res.line(f"  LBA {lba}:")
            for ln in hexdump(data, base=lba * 512):
                res.line("    " + ln)
    st = br.rd(regs.SD + STATUS)
    res.check(not st & ST_WR_REFUSED, "WR_REFUSED is set: something asked the card for a write")
    res.check(not st & ST_UNLOCKED, "the write guard is armed (UNLOCK): not by this tool")
    res.summary = (f"{c.maker} {c.pnm} {fmt_bytes(d.capacity)}, "
                   + (f"{len(mbr)} MBR partition(s)" if mbr is not None else "no MBR"))
