# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""SYSMONE4 through its DRP (ku5p_sysmon, 0x00_0400: DRP n at 0x400 + 4n)."""

from __future__ import annotations

from . import regs
from .bridge import Bridge
from .report import Result

# UG580, on-die sensors with the internal reference.
def temp_c(code: int) -> float:
    return (code & 0xFFFF) * 509.3140064 / 65536 - 280.23087870


def supply_v(code: int) -> float:
    return (code & 0xFFFF) * 3.0 / 65536


# (name, DRP current, DRP max, DRP min, converter, low limit, high limit, unit)
# XCKU5P -2: VCCINT and VCCBRAM 0.85 V, VCCAUX 1.8 V, each +/-5 %.
SENSORS = [
    ("temperature", 0x00, 0x20, 0x24, temp_c, 0.0, 95.0, "degC"),
    ("VCCINT", 0x01, 0x21, 0x25, supply_v, 0.85 * 0.95, 0.85 * 1.05, "V"),
    ("VCCAUX", 0x02, 0x22, 0x26, supply_v, 1.8 * 0.95, 1.8 * 1.05, "V"),
    ("VCCBRAM", 0x06, 0x23, 0x27, supply_v, 0.85 * 0.95, 0.85 * 1.05, "V"),
]
FLAG = 0x3F


def read_all(br: Bridge) -> dict[int, int]:
    """DRP 0x00-0x27 in one bridge read, and the flag register."""
    words = br.read(regs.SYSMON, 0x28)
    d = {i: w for i, w in enumerate(words)}
    d[FLAG] = br.rd(regs.SYSMON + 4 * FLAG)
    return d


def run_sysmon(br: Bridge, res: Result):
    d = read_all(br)
    if any(w >> 31 for w in d.values()):
        res.fail("a DRP access timed out (bit 31): DRDY never came")
    if d[0] >> 19 & 1:
        res.line("  note: JTAGLOCKED -- the DRP is owned by JTAG (a Vivado hardware session?)")
    res.line(f"  {'sensor':<12} {'now':>9} {'min':>9} {'max':>9}   limits")
    vals = {}
    for name, now, mx, mn, conv, lo, hi, unit in SENSORS:
        v, vmax, vmin = conv(d[now]), conv(d[mx]), conv(d[mn])
        vals[name] = v
        fmt = "{:9.1f}" if unit == "degC" else "{:9.4f}"
        res.line(f"  {name:<12} {fmt.format(v)} {fmt.format(vmin)} {fmt.format(vmax)}   "
                 f"{lo:.3f}..{hi:.3f} {unit}")
        res.check(lo <= v <= hi, f"{name} {v:.3f} {unit} outside {lo:.3f}..{hi:.3f}")
    ot, alm = d[0] >> 16 & 1, d[0] >> 17 & 1
    res.line(f"  OT {ot}  ALM {alm}  flag register 3Fh = {d[FLAG] & 0xFFFF:#06x}")
    res.check(not ot, "over-temperature (OT) is asserted")
    res.summary = (f"{vals['temperature']:.1f} degC, VCCINT {vals['VCCINT']:.3f} V, "
                   f"VCCAUX {vals['VCCAUX']:.3f} V, VCCBRAM {vals['VCCBRAM']:.3f} V")
