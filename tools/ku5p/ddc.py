# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""HDMI DDC: find which FPGA pins reach the connector's DDC, and read EDID.

The schematic takes the HDMI DDC through a PCA9306 (U27) to nets
FPGA_I2C_SCL1/SDA1 and never connects them to an FPGA pin. Bank 84 has
three pins with wires drawn and no label -- W14, Y13, AA13 -- on the same
3.3V side. ku5p_board can route its third I2C master (the FMC one, 0x880)
to any ordered pair of them (GPIO MISC_OUT[3:1], see ku5p_board.sv), open
drain only, so this module tries each pair for an EDID at 0x50 with a
monitor or receiver attached. A pair that returns the EDID header proves
the wiring end to end.
"""

from __future__ import annotations

from . import regs
from .bridge import Bridge
from .i2c import I2C, I2CError, read, start, stop, write
from .report import Result

MISC_OUT = 0x24                 # in the GPIO block
PAIRS = {1: ("W14", "Y13"), 2: ("Y13", "W14"), 3: ("W14", "AA13"),
         4: ("AA13", "W14"), 5: ("Y13", "AA13"), 6: ("AA13", "Y13")}
EDID_ADDR = 0x50
HEADER = bytes([0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00])


def select(br: Bridge, sel: int):
    """Route the third I2C master: 0 = the FMC pins, 1..6 = a PAIRS entry."""
    gpio = regs.GPIO + MISC_OUT
    v = br.rd(gpio)
    br.wr(gpio, (v & ~0xE) | (sel & 7) << 1)


def read_block(bus: I2C, offset: int, n: int) -> bytes:
    out = b""
    while len(out) < n:
        k = min(32, n - len(out))
        cmds = [start(), write(EDID_ADDR << 1), write(offset + len(out)),
                start(), write(EDID_ADDR << 1 | 1)] + [read(False)] * (k - 1) + [read(True), stop()]
        st, d = bus.run(cmds, k)
        if len(d) != k:
            raise I2CError(f"short read at {offset + len(out):#x}")
        out += d
    return out


def decode(edid: bytes) -> list[str]:
    lines = []
    m = edid[8] << 8 | edid[9]
    mfg = "".join(chr(ord("A") - 1 + (m >> s & 0x1F)) for s in (10, 5, 0))
    lines.append(f"manufacturer {mfg}, product {edid[10] | edid[11] << 8:#06x}, "
                 f"EDID {edid[18]}.{edid[19]}, made week {edid[16]} of {1990 + edid[17]}")
    for i in range(4):
        d = edid[54 + 18 * i:72 + 18 * i]
        if d[0] or d[1]:
            pclk = (d[0] | d[1] << 8) * 10_000
            ha = d[2] | (d[4] & 0xF0) << 4
            va = d[5] | (d[7] & 0xF0) << 4
            lines.append(f"detailed timing {i}: {ha}x{va}, pixel clock {pclk / 1e6:.2f} MHz")
        elif d[3] == 0xFC:
            lines.append("monitor name: " + d[5:18].split(b"\n")[0].decode(errors="replace").strip())
    lines.append(f"extension blocks: {edid[126]}; checksum {'ok' if sum(edid[:128]) % 256 == 0 else 'BAD'}")
    return lines


def run_ddc(br: Bridge, res: Result):
    bus = I2C(br, regs.I2C_FMC)
    found = []
    try:
        for sel, (scl, sda) in PAIRS.items():
            select(br, sel)
            bus.reset()
            try:
                hdr = read_block(bus, 0, 8)
                ok = hdr == HEADER
            except I2CError as e:
                hdr, ok = str(e).encode(), False
            st = bus.status()
            res.line(f"  SCL {scl:<4} SDA {sda:<4}  {'EDID header' if ok else 'no EDID'}"
                     f"  ({hdr.hex() if isinstance(hdr, bytes) and len(hdr) == 8 else 'NAK/stuck'}, status {st:#06x})")
            if ok:
                found.append(sel)
        if not found:
            res.skip("no pin pair reaches an EDID: W14/Y13/AA13 are not the DDC "
                     "(or no monitor/receiver with an EDID is attached)")
            return
        sel = found[0]
        select(br, sel)
        bus.reset()
        edid = read_block(bus, 0, 128)
        for line in decode(edid):
            res.line("    " + line)
        res.check(sum(edid) % 256 == 0, "EDID base block checksum is bad")
        scl, sda = PAIRS[sel]
        res.summary = f"DDC reaches the FPGA: SCL {scl}, SDA {sda}; EDID read"
    finally:
        select(br, 0)
