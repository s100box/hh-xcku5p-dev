# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Fan (J10) and buzzer (B1): ku5p_fan_beep at 0x00_0300."""

from __future__ import annotations

import time

from . import regs
from .bridge import Bridge
from .report import Result

FAN_DUTY, FAN_CTRL, FAN_TACH, TACH_WINDOWS = 0x00, 0x04, 0x08, 0x0C
BEEP_HALF, BEEP_MS, BEEP_LEFT = 0x10, 0x14, 0x18
PULSES_PER_REV = 2     # the usual 4-pin fan tach


def F(off: int) -> int:
    return regs.FANBEEP + off


def tach_after_windows(br: Bridge, n: int) -> int:
    """FAN_TACH pulses/s from the n-th whole one-second window from now."""
    w0 = br.rd(F(TACH_WINDOWS))
    deadline = time.monotonic() + n * 1.5 + 1.0
    while True:
        time.sleep(0.1)
        w = br.rd(F(TACH_WINDOWS))
        if (w - w0) & 0xFFFF_FFFF >= n:
            return br.rd(F(FAN_TACH))
        if time.monotonic() > deadline:
            raise TimeoutError("tach window counter stopped")


def run_fan(br: Bridge, res: Result, duties=(255, 192, 128, 64, 0), settle_windows: int = 3):
    duty0, ctrl0 = br.read(F(FAN_DUTY), 2)
    res.line(f"  was: duty {duty0 & 0xFF}, force_off {ctrl0 & 1}")
    res.line(f"  {'setting':<14} {'pulses/s':>9} {'rpm':>7}  PWM line")
    steps = {}
    try:
        br.wr(F(FAN_CTRL), 0)
        for d in duties:
            br.wr(F(FAN_DUTY), d)
            t = tach_after_windows(br, settle_windows)
            steps[f"duty {d}"] = t & 0xFFFF
            res.line(f"  {'duty ' + str(d):<14} {t & 0xFFFF:>9} {(t & 0xFFFF) * 60 // PULSES_PER_REV:>7}  "
                     f"{'high' if t >> 17 & 1 else 'low'} now")
        br.wr(F(FAN_CTRL), 1)
        t = tach_after_windows(br, settle_windows)
        steps["force_off"] = t & 0xFFFF
        res.line(f"  {'force_off':<14} {t & 0xFFFF:>9} {(t & 0xFFFF) * 60 // PULSES_PER_REV:>7}  "
                 f"{'high' if t >> 17 & 1 else 'low'} now")
        res.check(not t >> 17 & 1, "force_off set but FAN_TACH[17] says the PWM line is high")
    finally:
        br.wr(F(FAN_CTRL), 0)
        br.wr(F(FAN_DUTY), 255)
    res.line("  restored: duty 255 (full speed), force_off 0")
    full = steps[f"duty {max(duties)}"]
    slow = steps[f"duty {min(duties)}"]
    if full == 0:
        res.skip("no tach pulses at full speed: no 4-pin fan on J10, or it has no tach wire")
        return
    res.check(slow < 0.8 * full,
              f"speed does not follow PWM ({slow} vs {full} pulses/s): a 3-pin fan, or PWM not reaching it")
    res.summary = (f"{full * 60 // PULSES_PER_REV} rpm at duty {max(duties)}, "
                   f"{slow * 60 // PULSES_PER_REV} at duty {min(duties)}, "
                   f"{steps['force_off'] * 60 // PULSES_PER_REV} forced off")


# ---- buzzer ----------------------------------------------------------------------
SCALE = [523.25, 587.33, 659.26, 698.46, 783.99, 880.00, 987.77, 1046.50]   # C5..C6


def half_period(hz: float) -> int:
    """BEEP_HALF: the pin toggles every BEEP_HALF clocks, f = CLK / (2 x HALF)."""
    h = round(regs.CLK_HZ / (2 * hz))
    if not 1 <= h < 1 << 24:
        raise ValueError(f"{hz} Hz is outside the buzzer's range")
    return h


def beep(br: Bridge, hz: float, ms: int, res: Result | None = None) -> bool:
    """Sound one note with the hardware auto-off; check it starts and stops."""
    h = half_period(hz)
    br.wr(F(BEEP_MS), ms)        # BEEP_MS first: a BEEP_HALF write loads the timer
    br.wr(F(BEEP_HALF), h)
    left = br.rd(F(BEEP_LEFT))
    sounding = bool(left >> 16 & 1)
    time.sleep(ms / 1000 + 0.03)
    after = br.rd(F(BEEP_LEFT))
    ok = sounding and not after >> 16 & 1
    if res is not None:
        res.line(f"  {hz:8.2f} Hz  {ms} ms  half={h:<7} "
                 f"{'sounding' if sounding else 'NOT sounding'}, "
                 f"{'auto-off ok' if not after >> 16 & 1 else 'STILL ON after its time'}")
        res.check(sounding, f"{hz} Hz: BEEP_LEFT[16] not set after the write")
        res.check(not after >> 16 & 1, f"{hz} Hz: auto-off did not stop the tone")
    return ok


def run_beep(br: Bridge, res: Result, hz: float | None = None, ms: int = 150):
    try:
        for f in ([hz] if hz else SCALE):
            beep(br, f, ms, res)
    finally:
        br.wr(F(BEEP_HALF), 0)
    res.summary = f"{hz:.0f} Hz for {ms} ms" if hz else "C5..C6 scale played; listen"
