# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Configuration flash (MT25QU) through STARTUPE3 (ku5p_qspi, 0x00_0B00).

READ ONLY. The flash holds the board's boot bitstream. This module sends
only read opcodes (9F, 5A, 03, 05, 70), never writes UNLOCK, and checks at
the end that the block's lock never had to refuse anything.
"""

from __future__ import annotations

import time

from . import regs
from .bridge import Bridge
from .report import Result, hexdump

CTRL, DATA, XFER, STATUS, DIV, UNLOCK = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14
ST_BUSY, ST_LOCK_ERR, ST_WARM, ST_UNLOCKED, ST_REFUSING, ST_EOS, ST_SELECTED = 1, 2, 4, 8, 16, 32, 64

# Only these are ever sent. Every one is on the block's locked allow-list.
RDID, RDSFDP, READ, RDSR, RDFSR = 0x9F, 0x5A, 0x03, 0x05, 0x70
SAFE_OPCODES = {RDID, RDSFDP, READ, RDSR, RDFSR}

SYNC = bytes.fromhex("aa995566")

MANUFACTURERS = {0x20: "Micron", 0xC2: "Macronix", 0xEF: "Winbond", 0x01: "Spansion/Infineon"}
MICRON_TYPES = {0xBB: "MT25QU (1.8V)", 0xBA: "MT25QL (3V)"}
CAPACITY_MBIT = {0x17: 64, 0x18: 128, 0x19: 256, 0x20: 512, 0x21: 1024, 0x22: 2048}


def decode_jedec(idb: bytes) -> tuple[str, int | None]:
    """(description, Mbit) from the three JEDEC ID bytes."""
    mfr, typ, cap = idb[0], idb[1], idb[2]
    mbit = CAPACITY_MBIT.get(cap)
    name = MANUFACTURERS.get(mfr, f"manufacturer {mfr:#04x}")
    if mfr == 0x20 and typ in MICRON_TYPES and mbit:
        family = MICRON_TYPES[typ].split()[0]
        return f"Micron {family}{mbit} ({MICRON_TYPES[typ]}, {mbit} Mb = {mbit // 8} MB)", mbit
    return f"{name}, type {typ:#04x}, capacity code {cap:#04x}" + (f" ({mbit} Mb)" if mbit else ""), mbit


def parse_sfdp(h: bytes) -> dict | None:
    """SFDP header (JESD216): 'SFDP', minor, major, NPH-1, 0xFF, then the
    first parameter header."""
    if h[0:4] != b"SFDP":
        return None
    return {"rev": f"{h[5]}.{h[4]}", "headers": h[6] + 1,
            "p0_id": h[8] | h[15] << 8, "p0_rev": f"{h[10]}.{h[9]}",
            "p0_dwords": h[11], "p0_ptr": int.from_bytes(h[12:15], "little")}


def find_sync(data: bytes) -> int:
    return data.find(SYNC)


class Flash:
    def __init__(self, br: Bridge, base: int = regs.QSPI):
        self.br = br
        self.base = base

    def status(self) -> int:
        return self.br.rd(self.base + STATUS)

    def wait_ready(self, timeout: float = 0.5) -> int:
        deadline = time.monotonic() + timeout
        while True:
            st = self.status()
            if not st & (ST_WARM | ST_BUSY):
                return st
            if time.monotonic() > deadline:
                raise TimeoutError(f"QSPI never left warm-up (STATUS {st:#x})")

    def txn(self, opcode: int, out: bytes = b"", nread: int = 0) -> bytes:
        """CS on, opcode + ``out`` bytes, ``nread`` bytes in, CS off."""
        if opcode not in SAFE_OPCODES:
            raise ValueError(f"opcode {opcode:#04x} is not a read; this tool never sends it")
        self.br.write(self.base + CTRL, [1, opcode])
        if out:
            self.br.write(self.base + DATA, list(out), fixed=True)
        data = b""
        while nread:
            k = min(nread, 256)
            data += bytes(w & 0xFF for w in self.br.read(self.base + XFER, k, fixed=True))
            nread -= k
        self.br.wr(self.base + CTRL, 0)
        return data

    def jedec(self) -> bytes:
        return self.txn(RDID, nread=3)

    def sfdp(self, n: int = 16) -> bytes:
        return self.txn(RDSFDP, bytes([0, 0, 0, 0]), n)        # 3 address bytes + 8 dummy clocks

    def read(self, addr: int, n: int) -> bytes:
        return self.txn(READ, addr.to_bytes(3, "big"), n)


def run_flash(br: Bridge, res: Result):
    fl = Flash(br)
    st = fl.wait_ready()
    res.line(f"  QSPI STATUS {st:#010x}: EOS {st >> 5 & 1}, UNLOCKED {st >> 3 & 1}, LOCK_ERR {st >> 1 & 1}")
    res.check(bool(st & ST_EOS), "STARTUPE3 EOS is low: end of start-up never seen")
    if st & ST_LOCK_ERR:
        res.line(f"  note: LOCK_ERR was already set (opcode {st >> 16 & 0xFF:#04x} refused earlier); clearing")
        br.wr(fl.base + STATUS, ST_LOCK_ERR)
    idb = fl.jedec()
    desc, mbit = decode_jedec(idb)
    res.line(f"  JEDEC ID {idb.hex(' ')}: {desc}")
    if idb in (b"\xff\xff\xff", b"\x00\x00\x00"):
        res.fail(f"JEDEC ID reads {idb.hex()}: the flash does not answer")
        return
    if idb[0] == 0x20 and idb[1] == 0xBB:
        if mbit == 256:
            res.line("  an MT25QU256, as the schematic says (this board's part reads as an MT25QU128)")
        elif mbit == 128:
            res.line("  an MT25QU128, as fitted on this board (the schematic says MT25QU256)")
    sr, fsr = fl.txn(RDSR, nread=1)[0], fl.txn(RDFSR, nread=1)[0]
    res.line(f"  status {sr:#04x} (WIP {sr & 1}, WEL {sr >> 1 & 1}, BP {(sr >> 2 & 7) | (sr >> 3 & 8)}, "
             f"TB {sr >> 5 & 1}, SRWD {sr >> 7 & 1})   flag status {fsr:#04x}")
    h = fl.sfdp()
    sfdp = parse_sfdp(h)
    if sfdp:
        res.line(f"  SFDP rev {sfdp['rev']}, {sfdp['headers']} parameter header(s); first: ID "
                 f"{sfdp['p0_id']:#06x} rev {sfdp['p0_rev']}, {sfdp['p0_dwords']} dwords at {sfdp['p0_ptr']:#08x}")
    else:
        res.fail(f"no SFDP signature (read {h[:4].hex(' ')})")
    first = fl.read(0, 256)
    pos = find_sync(first)
    if pos >= 0:
        res.line(f"  bitstream sync word AA995566 at {pos:#x}: a bitstream is stored")
    elif first.count(0xFF) == 256:
        res.line("  first 256 bytes are erased (0xFF): no bitstream at address 0")
    else:
        res.line("  no sync word in the first 256 bytes: not a bitstream at address 0")
    for ln in hexdump(first[:64]):
        res.line("    " + ln)
    st = fl.status()
    res.check(not st & ST_LOCK_ERR, f"the lock refused opcode {st >> 16 & 0xFF:#04x} (this tool sends reads only)")
    res.check(not st & ST_UNLOCKED, "UNLOCK holds the magic value: something armed flash writes")
    res.summary = desc + ("; bitstream present" if pos >= 0 else "; no bitstream at 0")
