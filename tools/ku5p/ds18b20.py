# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""DS18B20 on header J11 through the 1-Wire master (ku5p_onewire, 0x00_0A00).

J11: 1 = +3.3V, 2 = DQ (W13, 4.7K pull-up), 3 = GND. The probe is powered,
not parasitic, so CONVERT T can be polled with read slots.
"""

from __future__ import annotations

import time

from . import regs
from .bridge import Bridge
from .report import Result

CMD, STATUS, RXDATA, RXFIFO, LEVELS = 0x00, 0x04, 0x08, 0x0C, 0x10
OP_RESET, OP_WRITE_BIT, OP_READ_BIT, OP_WRITE_BYTE, OP_READ_BYTE = 1, 2, 3, 4, 5
ST_BUSY, ST_PRESENCE, ST_STUCK, ST_OVR, ST_LINE, ST_FLUSH = 1, 2, 8, 16, 1 << 8, 1 << 16
QUEUE = 32

READ_ROM, SKIP_ROM, CONVERT_T, READ_SCRATCH = 0x33, 0xCC, 0x44, 0xBE
FAMILY_DS18B20 = 0x28


def crc8(data: bytes) -> int:
    """Maxim 1-Wire CRC8, x^8 + x^5 + x^4 + 1 (reflected 0x8C). Over a whole
    ROM code or scratchpad including its CRC byte it gives 0."""
    crc = 0
    for byte in data:
        for _ in range(8):
            mix = (crc ^ byte) & 1
            crc >>= 1
            if mix:
                crc ^= 0x8C
            byte >>= 1
    return crc


def scratch_temp(sp: bytes) -> float:
    """Temperature from scratchpad bytes 0 (LSB) and 1 (MSB), 1/16 degC."""
    raw = int.from_bytes(sp[0:2], "little", signed=True)
    return raw / 16


def wbyte(b: int) -> int:
    return OP_WRITE_BYTE | (b & 0xFF) << 8


class OneWireError(IOError):
    pass


class OneWire:
    def __init__(self, br: Bridge, base: int = regs.ONEWIRE):
        self.br = br
        self.base = base

    def run(self, cmds: list[int], nread: int = 0, timeout: float = 0.5) -> tuple[int, bytes]:
        if len(cmds) > QUEUE or nread > QUEUE:
            raise ValueError("at most 32 commands and 32 results per transaction")
        self.br.wr(self.base + STATUS, ST_FLUSH | ST_STUCK | ST_OVR)
        self.br.write(self.base + CMD, cmds, fixed=True)
        deadline = time.monotonic() + timeout
        while True:
            st = self.br.rd(self.base + STATUS)
            if not st & ST_BUSY:
                break
            if time.monotonic() > deadline:
                raise OneWireError(f"1-Wire still BUSY after {timeout} s")
            time.sleep(0.002)
        if st & ST_STUCK:
            raise OneWireError("DQ stuck low (a shorted probe or a reversed J11 plug?)")
        data = b""
        if nread:
            words = self.br.read(self.base + RXFIFO, nread, fixed=True)
            if any(w >> 31 for w in words):
                raise OneWireError("RXFIFO ran dry")
            data = bytes(w & 0xFF for w in words)
        return st, data


def run_temp(br: Bridge, res: Result, conv_timeout: float = 1.0):
    ow = OneWire(br)
    st, rom = ow.run([OP_RESET, wbyte(READ_ROM)] + [OP_READ_BYTE] * 8, 8)
    if not st & ST_PRESENCE:
        res.skip(f"no presence pulse on J11 (DQ {'high' if st & ST_LINE else 'LOW'}): no DS18B20 plugged in")
        return
    res.line(f"  ROM  {rom.hex(' ')}   family {rom[0]:#04x}, serial "
             f"{int.from_bytes(rom[1:7], 'little'):012x}, CRC {rom[7]:#04x}")
    res.check(crc8(rom) == 0, f"ROM CRC8 fails ({crc8(rom[:7]):#04x} computed, {rom[7]:#04x} read)")
    res.check(rom[0] == FAMILY_DS18B20, f"family {rom[0]:#04x} is not a DS18B20 (0x28)")
    if res.failures:
        return
    st, _ = ow.run([OP_RESET, wbyte(SKIP_ROM), wbyte(CONVERT_T)])
    res.check(bool(st & ST_PRESENCE), "no presence at CONVERT T")
    t0 = time.monotonic()
    while True:                     # a read slot returns 0 while converting
        _, bit = ow.run([OP_READ_BIT], 1)
        if bit[0] & 1:
            break
        if time.monotonic() - t0 > conv_timeout:
            res.fail(f"conversion not finished after {conv_timeout} s")
            return
        time.sleep(0.05)
    conv_ms = (time.monotonic() - t0) * 1000
    st, sp = ow.run([OP_RESET, wbyte(SKIP_ROM), wbyte(READ_SCRATCH)] + [OP_READ_BYTE] * 9, 9)
    res.line(f"  scratchpad {sp.hex(' ')}  (conversion ~{conv_ms:.0f} ms)")
    if sp == bytes(9) or sp == b"\xff" * 9:
        res.fail(f"scratchpad reads all {sp[0]:#04x}: nobody answered")
        return
    res.check(crc8(sp) == 0, f"scratchpad CRC8 fails ({crc8(sp[:8]):#04x} computed, {sp[8]:#04x} read)")
    t = scratch_temp(sp)
    bits = 9 + (sp[4] >> 5 & 3)
    res.line(f"  temperature {t:.4f} degC ({bits}-bit resolution)")
    if t == 85.0:
        res.line("  note: 85.0000 is the power-on value -- was the conversion skipped?")
    res.check(-20 <= t <= 70, f"{t:.2f} degC outside -20..70")
    res.summary = f"{t:.2f} degC, ROM {rom.hex()}"
