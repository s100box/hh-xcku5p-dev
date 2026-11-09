# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The barometer on the SPI master (ku5p_spi, 0x00_0900).

The schematic names an MS5611-01BA03; the vendor's tutorial calls it an
MS5607. On the board, the MS5611 compensation turns its readings into
500 hPa at room pressure and the MS5607's into 1000 hPa, so the fitted part
behaves as an MS5607. The two share the command set, the PROM layout and
CRC4, and differ only in the compensation constants, so ``compensate`` takes
the part; MS5607 is the default.
"""

from __future__ import annotations

import time

from . import regs
from .bridge import Bridge
from .report import Result

CTRL, DATA, XFER, STATUS, DIV = 0x00, 0x04, 0x08, 0x0C, 0x10
CMD_RESET, CMD_PROM, CMD_D1, CMD_D2, CMD_ADC = 0x1E, 0xA0, 0x40, 0x50, 0x00
OSR_4096 = 4
CONV_S = {0: 0.0006, 1: 0.0012, 2: 0.0023, 3: 0.0046, 4: 0.0091}


def crc4(prom: list[int]) -> int:
    """AN520's CRC4 over the eight PROM words, with word 7's low byte
    (the CRC itself and a reserved nibble) taken as zero."""
    p = list(prom)
    p[7] &= 0xFF00
    rem = 0
    for cnt in range(16):
        rem ^= (p[cnt >> 1] & 0xFF) if cnt & 1 else (p[cnt >> 1] >> 8)
        for _ in range(8):
            rem = ((rem << 1) ^ 0x3000) if rem & 0x8000 else rem << 1
            rem &= 0xFFFF
    return rem >> 12 & 0xF


PARTS = ("MS5607", "MS5611")


def compensate(c: list[int], d1: int, d2: int, second_order: bool = True,
               part: str = "MS5607") -> tuple[int, int]:
    """Datasheet pressure/temperature calculation for ``part``. ``c`` is the
    PROM (C1..C6 at c[1]..c[6]). Returns (TEMP in 0.01 degC, P in 0.01
    mbar). The divisions by 2^n are the datasheets' shifts (floor, like C on
    int64)."""
    if part not in PARTS:
        raise ValueError(f"part must be one of {PARTS}")
    ms5607 = part == "MS5607"
    dt = d2 - (c[5] << 8)
    temp = 2000 + ((dt * c[6]) >> 23)
    if ms5607:
        off = (c[2] << 17) + ((c[4] * dt) >> 6)
        sens = (c[1] << 16) + ((c[3] * dt) >> 7)
    else:
        off = (c[2] << 16) + ((c[4] * dt) >> 7)
        sens = (c[1] << 15) + ((c[3] * dt) >> 8)
    if second_order and temp < 2000:
        t2 = (dt * dt) >> 31
        if ms5607:
            off2 = 61 * (temp - 2000) ** 2 >> 4
            sens2 = 2 * (temp - 2000) ** 2
        else:
            off2 = 5 * (temp - 2000) ** 2 >> 1
            sens2 = 5 * (temp - 2000) ** 2 >> 2
        if temp < -1500:
            if ms5607:
                off2 += 15 * (temp + 1500) ** 2
                sens2 += 8 * (temp + 1500) ** 2
            else:
                off2 += 7 * (temp + 1500) ** 2
                sens2 += 11 * (temp + 1500) ** 2 >> 1
        temp -= t2
        off -= off2
        sens -= sens2
    p = (((d1 * sens) >> 21) - off) >> 15
    return temp, p


class MS56xx:
    def __init__(self, br: Bridge, base: int = regs.SPI):
        self.br = br
        self.base = base

    def _cmd(self, op: int, nread: int = 0) -> bytes:
        """CS low, send ``op``, clock ``nread`` bytes in, CS high."""
        self.br.write(self.base + CTRL, [1, op])        # CTRL = 1 then DATA = op
        data = b""
        if nread:
            data = bytes(w & 0xFF for w in self.br.read(self.base + XFER, nread, fixed=True))
        self.br.wr(self.base + CTRL, 0)
        return data

    def reset(self):
        self._cmd(CMD_RESET)
        time.sleep(0.003)       # 2.8 ms reload of the PROM

    def prom(self) -> list[int]:
        return [int.from_bytes(self._cmd(CMD_PROM + 2 * n, 2), "big") for n in range(8)]

    def convert(self, base_cmd: int, osr: int = OSR_4096) -> int:
        self._cmd(base_cmd + 2 * osr)
        time.sleep(CONV_S[osr] + 0.001)
        v = int.from_bytes(self._cmd(CMD_ADC, 3), "big")
        if v == 0:              # not finished: convert again and allow twice the time
            time.sleep(CONV_S[osr])
            self._cmd(base_cmd + 2 * osr)
            time.sleep(2 * CONV_S[osr])
            v = int.from_bytes(self._cmd(CMD_ADC, 3), "big")
        return v


def run_baro(br: Bridge, res: Result, part: str = "MS5607"):
    dev = MS56xx(br)
    dev.reset()
    c = dev.prom()
    res.line("  PROM   " + " ".join(f"{w:04x}" for w in c))
    if all(w == 0 for w in c) or all(w == 0xFFFF for w in c):
        res.fail(f"PROM reads all {c[0]:#06x}: the barometer does not answer (MISO stuck)")
        return
    for i in range(1, 7):
        res.line(f"    C{i} = {c[i]}")
    got, want = crc4(c), c[7] & 0xF
    res.line(f"  CRC4 {got:#x} (stored {want:#x}) {'ok' if got == want else 'MISMATCH'}")
    res.check(got == want, f"PROM CRC4 {got:#x} != stored {want:#x}")
    d1 = dev.convert(CMD_D1)
    d2 = dev.convert(CMD_D2)
    res.line(f"  D1 {d1}  D2 {d2}  (OSR 4096)")
    if not d1 or not d2:
        res.fail("an ADC read returned 0: the conversion never finished")
        return
    temp, p = compensate(c, d1, d2, part=part)
    res.line(f"  compensation: {part}")
    t_c, p_hpa = temp / 100, p / 100
    res.line(f"  temperature {t_c:.2f} degC   pressure {p_hpa:.2f} hPa (mbar)")
    res.check(0 <= t_c <= 60, f"temperature {t_c:.2f} degC outside 0..60")
    res.check(300 <= p_hpa <= 1200, f"pressure {p_hpa:.2f} hPa outside 300..1200 (the sensor's range is 10..1200)")
    res.summary = f"{p_hpa:.2f} hPa, {t_c:.2f} degC"
