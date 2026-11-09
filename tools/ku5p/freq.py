# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Frequency counters (ku5p_freq_bank, 0x00_0200; channel map in ku5p_board.sv).

Every count is against the 100 MHz register clock, which is the 50 MHz U1
oscillator multiplied up, so each reading is "this clock on U1's timebase":
a common error in U1 shows in every channel alike.
"""

from __future__ import annotations

import time
from dataclasses import dataclass

from . import regs
from .bridge import Bridge
from .report import Result

HZ, UPDATES, GATE, WINDOWS = 0x00, 0x40, 0x80, 0x84
NCH = 16
TOL_PPM = 300   # two +/-100 ppm-class oscillators and margin


@dataclass
class Channel:
    name: str
    nominal: float | None   # Hz; None = no fixed expectation
    need: str               # "required", "soft" (warn if dead), "optional" (absent is normal) or
                            # "farend" (a clock recovered from another board: reported, never failed)


def channel_map(qsfp_user_hz: float | None = None) -> dict[int, Channel]:
    return {
        0: Channel("DDR4 UI clock (MIG, from X1 100 MHz)", 200e6, "required"),
        1: Channel("QSFP reference X2", 156.25e6, "required"),
        2: Channel("PCIe slot reference", 100e6, "optional"),
        3: Channel("FMC GBTCLK0_M2C", None, "optional"),
        4: Channel("FMC GBTCLK1_M2C", None, "optional"),
        5: Channel("FMC CLK0_M2C", None, "optional"),
        6: Channel("FMC CLK1_M2C", None, "optional"),
        7: Channel("Ethernet PHY TX_CLK (10/100 only)", None, "optional"),
        8: Channel("QSFP TX user clock", qsfp_user_hz, "required"),
        # Each lane's receive clock is recovered from whatever drives that
        # lane, so it runs at the far end's frequency, and free-runs (far off
        # nominal) on a lane with nothing locked.
        **{9 + n: Channel(f"QSFP lane {n} RX user clock (far end)", qsfp_user_hz, "farend") for n in range(4)},
    }


FAREND_PPM = 300    # beyond this a lane's recovered clock is free-running, not locked to a far end


def ppm(hz: float, nominal: float) -> float:
    return (hz - nominal) / nominal * 1e6


def wait_window(br: Bridge, gate_s: float) -> int:
    """Block until WINDOWS changes; return the new value."""
    w0 = br.rd(regs.FREQ + WINDOWS)
    deadline = time.monotonic() + 2.5 * gate_s + 0.5
    while True:
        time.sleep(min(0.05, gate_s / 10))
        w = br.rd(regs.FREQ + WINDOWS)
        if w != w0:
            return w
        if time.monotonic() > deadline:
            raise TimeoutError(f"frequency gate never completed (WINDOWS stuck at {w0})")


def measure(br: Bridge) -> tuple[list[int], list[bool], float]:
    """Hz per channel, alive per channel (UPDATES moved), gate seconds."""
    gate = br.rd(regs.FREQ + GATE) or regs.CLK_HZ
    gate_s = gate / regs.CLK_HZ
    wait_window(br, gate_s)
    first = br.read(regs.FREQ + HZ, 2 * NCH)
    wait_window(br, gate_s)
    second = br.read(regs.FREQ + HZ, 2 * NCH)
    scale = regs.CLK_HZ / gate          # counts per gate -> Hz
    hz = [round(c * scale) for c in second[:NCH]]
    alive = [second[NCH + i] != first[NCH + i] for i in range(NCH)]
    return hz, alive, gate_s


def run_freq(br: Bridge, res: Result, qsfp_user_hz: float | None = None):
    if qsfp_user_hz is None:
        rate_kbps, userw = br.read(regs.QSFP + 0x2C, 2)
        if rate_kbps and userw:
            qsfp_user_hz = rate_kbps * 1000 / userw
    chans = channel_map(qsfp_user_hz)
    hz, alive, gate_s = measure(br)
    res.line(f"  gate {gate_s:.3f} s; tolerance +/-{TOL_PPM} ppm against U1")
    res.line(f"  {'ch':>2}  {'name':<38} {'measured Hz':>14} {'nominal':>14} {'ppm':>9}  state")
    notes = []
    for ch in range(NCH):
        c = chans.get(ch)
        if c is None:
            if hz[ch] or alive[ch]:
                res.line(f"  {ch:>2}  {'(spare)':<38} {hz[ch]:>14,} {'':>14} {'':>9}  unexpected activity")
            continue
        nom = f"{c.nominal:,.0f}" if c.nominal else "-"
        err = ""
        if not alive[ch] or hz[ch] == 0:
            state = {"required": "DEAD", "soft": "dead", "optional": "absent", "farend": "dead"}[c.need]
            if c.need == "required":
                res.fail(f"ch{ch} {c.name}: dead")
            elif c.need in ("soft", "farend"):
                notes.append(f"ch{ch} {c.name} is dead (the RX side needs the GTY up; see `qsfp`)")
        else:
            state = "ok"
            if c.nominal:
                e = ppm(hz[ch], c.nominal)
                err = f"{e:+.1f}"
                if c.need == "farend":
                    if abs(e) > FAREND_PPM:
                        state = "free-running"
                        notes.append(f"ch{ch} {c.name}: {e:+.0f} ppm, so nothing is locked on that lane")
                elif abs(e) > TOL_PPM:
                    state = "OFF-FREQUENCY"
                    if c.need != "optional":
                        res.fail(f"ch{ch} {c.name}: {hz[ch]:,} Hz is {e:+.0f} ppm from {c.nominal:,.0f}")
                    else:
                        notes.append(f"ch{ch} {c.name}: {hz[ch]:,} Hz, not {c.nominal:,.0f}")
            elif c.name.startswith("FMC") and hz[ch] < 10e6:
                # A transceiver reference input with no card on it floats,
                # and its buffer can count noise (about 1.4 MHz on GBTCLK0
                # with the connector empty).
                state = "noise? (no card)"
            else:
                state = "present"
        res.line(f"  {ch:>2}  {c.name:<38} {hz[ch]:>14,} {nom:>14} {err:>9}  {state}")
    ref = hz[1]
    if alive[1] and ref:
        if abs(ppm(ref, 156.25e6)) <= TOL_PPM:
            notes.append("X2 runs at 156.25 MHz: the schematic's \"100M\" is a footprint label")
        elif abs(ppm(ref, 100e6)) <= TOL_PPM:
            notes.append("X2 runs at 100 MHz, as the schematic's label says (not 156.25)")
    if alive[7] and hz[7]:
        notes.append(f"PHY TX_CLK {hz[7] / 1e6:.3f} MHz (25 = 100 Mb/s, 2.5 = 10 Mb/s)")
    for n in notes:
        res.line(f"  note: {n}")
    res.summary = f"DDR4 UI {hz[0] / 1e6:.4f} MHz, QSFP ref {hz[1] / 1e6:.4f} MHz, QSFP user {hz[8] / 1e6:.4f} MHz"
