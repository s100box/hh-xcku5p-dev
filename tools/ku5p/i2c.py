# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The byte-level I2C masters (ku5p_i2c) and 24Cxx EEPROM access on top.

The fabric makes bus conditions from a 64-deep command queue; the host does
the device protocol. A transaction is one bridge write of every command to
CMD (one address, CMD 0x04), a poll of BUSY, and one read of every byte
from RXFIFO (one address, CMD 0x03).
"""

from __future__ import annotations

import time
from dataclasses import dataclass

from . import regs
from .bridge import Bridge

CMD, STATUS, RXDATA, PRESCALE, TIMEOUT, RXFIFO, LEVELS = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18
OP_START, OP_STOP, OP_WRITE, OP_READ_ACK, OP_READ_NACK, OP_BUS_CLEAR = 1, 2, 3, 4, 5, 6
ST_BUSY, ST_NAK, ST_NAK_SEEN, ST_ARB_LOST = 1 << 0, 1 << 2, 1 << 3, 1 << 4
ST_TIMEOUT, ST_OVR, ST_OWNED, ST_SCL, ST_SDA, ST_STUCK = 1 << 5, 1 << 6, 1 << 7, 1 << 8, 1 << 9, 1 << 10
ST_FLUSH = 1 << 16
W1C = ST_NAK_SEEN | ST_ARB_LOST | ST_TIMEOUT | ST_OVR
QUEUE = 64          # command queue and RXFIFO depth

BUSES = {"pl": (regs.I2C_PL, "PL_I2C (U4)"),
         "ee": (regs.I2C_EE, "EEPROM bus (U16, U25)"),
         "fmc": (regs.I2C_FMC, "FMC")}


class I2CError(IOError):
    pass


def start():
    return OP_START


def stop():
    return OP_STOP


def write(b: int):
    return OP_WRITE | (b & 0xFF) << 8


def read(last: bool = False):
    return OP_READ_NACK if last else OP_READ_ACK


class I2C:
    def __init__(self, br: Bridge, base: int):
        self.br = br
        self.base = base

    def status(self) -> int:
        return self.br.rd(self.base + STATUS)

    def reset(self):
        """Flush both queues and clear the stickies."""
        self.br.wr(self.base + STATUS, ST_FLUSH | W1C)

    def bus_clear(self) -> int:
        self.br.wr(self.base + CMD, OP_BUS_CLEAR)
        return self.wait()

    def wait(self, timeout: float = 1.0) -> int:
        deadline = time.monotonic() + timeout
        while True:
            st = self.status()
            if not st & ST_BUSY:
                return st
            if time.monotonic() > deadline:
                raise I2CError(f"I2C at {self.base:#x} still BUSY after {timeout} s (status {st:#x})")

    def run(self, cmds: list[int], nread: int = 0) -> tuple[int, bytes]:
        """Queue ``cmds``, wait, pop ``nread`` bytes. Returns (status, bytes)."""
        if len(cmds) > QUEUE or nread > QUEUE:
            raise ValueError("an I2C transaction is at most 64 commands and 64 bytes read")
        self.br.wr(self.base + STATUS, W1C)
        self.br.write(self.base + CMD, cmds, fixed=True)
        st = self.wait()
        data = b""
        if nread:
            words = self.br.read(self.base + RXFIFO, nread, fixed=True)
            if any(w >> 31 for w in words):
                raise I2CError(f"RXFIFO ran dry: {sum(1 for w in words if w >> 31)} of {nread} missing")
            data = bytes(w & 0xFF for w in words)
        if st & (ST_ARB_LOST | ST_TIMEOUT | ST_OVR):
            raise I2CError(f"I2C at {self.base:#x}: " + ", ".join(
                n for b, n in ((ST_ARB_LOST, "ARB_LOST / bus not free"), (ST_TIMEOUT, "SCL held low"),
                               (ST_OVR, "queue overrun")) if st & b))
        return st, data

    def probe(self, addr7: int) -> bool:
        """Address-only write (START, addr+W, STOP): True if acknowledged.
        Nothing is written to any device."""
        st, _ = self.run([start(), write(addr7 << 1), stop()])
        return not st & ST_NAK

    def scan(self, lo: int = 0x08, hi: int = 0x77) -> list[int]:
        return [a for a in range(lo, hi + 1) if self.probe(a)]

    def health(self) -> tuple[bool, str]:
        """(usable, description) of the bus lines while idle; clears a stuck
        slave with BUS_CLEAR once."""
        st = self.status()
        if st & ST_STUCK:
            st = self.bus_clear()
            if st & ST_STUCK or not st & ST_SDA:
                return False, (f"stuck low (SCL={st >> 8 & 1} SDA={st >> 9 & 1}) even after BUS_CLEAR"
                               " -- no pull-ups (nothing fitted?) or a shorted line")
            return True, "a slave held SDA; BUS_CLEAR freed it"
        if not (st & ST_SCL and st & ST_SDA):
            return False, f"lines low while idle (SCL={st >> 8 & 1} SDA={st >> 9 & 1})"
        return True, "idle, both lines high"


# ---- 24Cxx EEPROMs -------------------------------------------------------------
@dataclass
class EepromPart:
    ref: str
    part: str
    bus: str
    addr7: int
    size: int
    page: int
    addr_bytes: int
    write_protected: bool = False

    @property
    def label(self):
        return f"{self.ref} {self.part} @{self.addr7:#04x}"


# Board facts (user guide section 17), measured on the board: U16 answers at
# 0x50 and U25 at 0x51 (its address pins are 001, not the 111 the schematic
# reading gives). Each part also answers at 0x58 / 0x59 -- device type 1011,
# an identification page as on ST's M24xxx-D.
U4 = EepromPart("U4", "BL24C02", "pl", 0x50, 256, 8, 1)
U16 = EepromPart("U16", "BL24C256", "ee", 0x50, 32768, 64, 2, write_protected=True)
U25 = EepromPart("U25", "BL24C256", "ee", 0x51, 32768, 64, 2)

# ⚠⚠ NEVER WRITE TO DEVICE TYPE 1011 (7-bit 0x58-0x5F). On these parts a
# write there with address bit 10 set and data bit 1 set is the PERMANENT
# "lock identification page" command, and U25's page is already locked.
# Eeprom.write refuses such an address outright.
ID_PAGE_ADDRS = range(0x58, 0x60)
PARTS = [U4, U16, U25]

READ_CHUNK = 32     # bytes per transaction: 32 + 7 commands fit the queue
WRITE_CHUNK = 16    # bytes per page write: 16 + 5 commands


class Eeprom:
    def __init__(self, i2c: I2C, part: EepromPart):
        self.i2c = i2c
        self.p = part

    def _addr(self, a: int) -> list[int]:
        cmds = [start(), write(self.p.addr7 << 1)]
        if self.p.addr_bytes == 2:
            cmds.append(write(a >> 8))
        cmds.append(write(a))
        return cmds

    def read(self, offset: int, n: int, progress=None) -> bytes:
        out = bytearray()
        while n:
            k = min(n, READ_CHUNK)
            cmds = self._addr(offset) + [start(), write(self.p.addr7 << 1 | 1)]
            cmds += [read()] * (k - 1) + [read(last=True), stop()]
            st, data = self.i2c.run(cmds, k)
            if st & ST_NAK_SEEN:
                raise I2CError(f"{self.p.label}: NAK at offset {offset:#x}")
            out += data
            offset += k
            n -= k
            if progress:
                progress(len(out))
        return bytes(out)

    def ack_poll(self, timeout: float = 0.05) -> bool:
        """Wait out the internal write cycle (the part NAKs its address)."""
        deadline = time.monotonic() + timeout
        while True:
            if self.i2c.probe(self.p.addr7):
                return True
            if time.monotonic() > deadline:
                return False

    def write(self, offset: int, data: bytes) -> bool:
        """Page writes of ``data`` at ``offset``. Returns False if the part
        NAKed a data byte (a write-protected part may). Raises on an address
        NAK or a write cycle that never ends."""
        if self.p.addr7 in ID_PAGE_ADDRS:
            raise I2CError(f"refusing to write {self.p.addr7:#04x}: an identification "
                           "page, where a write can be the permanent lock command")
        acked = True
        i = 0
        while i < len(data):
            room = self.p.page - (offset + i) % self.p.page     # never cross a page
            k = min(room, WRITE_CHUNK, len(data) - i)
            cmds = self._addr(offset + i) + [write(b) for b in data[i:i + k]] + [stop()]
            st, _ = self.i2c.run(cmds)
            if st & ST_NAK_SEEN:     # the part was idle (ack-polled), so a data byte was NAKed
                acked = False
            if not self.ack_poll():
                raise I2CError(f"{self.p.label}: write cycle did not finish at {offset + i:#x}")
            i += k
        return acked
