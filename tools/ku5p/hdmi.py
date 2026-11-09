# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""HDMI output, 1280x720p60 with 48 kHz audio (ku5p_hdmi, 0x00_3000)."""

from __future__ import annotations

import math
import time

from . import regs
from .bridge import Bridge
from .report import Result
from .sysinfo import CYCLES

CTRL, STATUS, FRAMES, HPD_CHANGES, SOLID, TONE_INC_L, TONE_INC_R, TONE_AMP, INFO = range(0, 0x24, 4)
C_VID_EN, C_OUT_EN, C_AUD_EN, C_MUTE_L, C_MUTE_R, C_MMCM_RST = 1, 2, 4, 16, 32, 1 << 31
S_LOCKED, S_HPD_LIVE, S_HPD, S_ALIGNED, S_SLIP = 1, 2, 4, 8, 16
PATTERNS = {0: "color bars", 1: "gray ramp", 2: "checker", 3: "solid", 4: "moving box", 5: "black"}
FS = 48_000
INFO_EXPECTED = 0x042D_0500


def H(off: int) -> int:
    return regs.HDMI + off


def tone_inc(hz: float) -> int:
    """Phase increment: f = 48000 x inc / 2^32."""
    inc = round(hz * (1 << 32) / FS)
    if not 0 <= inc < 1 << 32:
        raise ValueError(f"{hz} Hz is outside 0..24000")
    return inc


def tone_hz(inc: int) -> float:
    return FS * inc / (1 << 32)


def amp_dbfs(amp: int) -> float:
    return 20 * math.log10(amp / 65536) if amp else float("-inf")


def decode_info(v: int) -> tuple[int, int, int]:
    return v & 0xFFF, v >> 12 & 0xFFF, v >> 24


def _frame_edge(br: Bridge, timeout: float = 0.2) -> tuple[int, int] | None:
    """Wait for FRAMES to step; return (frames, clk cycles) read right after."""
    f0 = br.rd(H(FRAMES))
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        f = br.rd(H(FRAMES))
        if f != f0:
            return f, br.rd(regs.SYS + CYCLES)
    return None


def measure_fps(br: Bridge, seconds: float = 2.0) -> tuple[int, float]:
    """Frames counted and frames/s, timed by the board's own clk cycle counter
    between two frame starts (so the count is whole frames, not +/-1)."""
    a = _frame_edge(br)
    if a is None:
        return 0, 0.0
    time.sleep(seconds)
    b = _frame_edge(br)
    if b is None:
        return 0, 0.0
    (f0, c0), (f1, c1) = a, b
    df = (f1 - f0) & 0xFFFF_FFFF
    dc = (c1 - c0) & 0xFFFF_FFFF
    return df, df * regs.CLK_HZ / dc if dc else 0.0


def run_hdmi(br: Bridge, res: Result, pattern: str | None = None, tone: str | None = None,
             left_hz: float | None = None, right_hz: float | None = None, solid: int | None = None,
             dwell: float = 3.0):
    ctrl = br.rd(H(CTRL))
    w, h, vic = decode_info(br.rd(H(INFO)))
    res.line(f"  mode {w}x{h}, VIC {vic}")
    res.check((w, h, vic) == (1280, 720, 4), f"INFO says {w}x{h} VIC {vic}, expected 1280x720 VIC 4")
    new = (ctrl | C_VID_EN | C_OUT_EN) & ~C_MMCM_RST
    if pattern not in (None, "cycle"):
        new = new & ~0x700 | (int(pattern, 0) & 7) << 8
    if tone == "on":
        new |= C_AUD_EN
    elif tone == "off":
        new &= ~C_AUD_EN
    if solid is not None:
        br.wr(H(SOLID), solid & 0xFF_FFFF)
    if left_hz is not None:
        br.wr(H(TONE_INC_L), tone_inc(left_hz))
    if right_hz is not None:
        br.wr(H(TONE_INC_R), tone_inc(right_hz))
    if new != ctrl:
        br.wr(H(CTRL), new)
        res.line(f"  CTRL {ctrl:#010x} -> {new:#010x}")
    deadline = time.monotonic() + 1.0
    while True:
        st = br.rd(H(STATUS))
        if st & S_ALIGNED or time.monotonic() > deadline:
            break
        time.sleep(0.02)
    res.line(f"  STATUS {st:#04x}: MMCMs {'locked' if st & S_LOCKED else 'NOT LOCKED'}, "
             f"TMDS {'aligned' if st & S_ALIGNED else 'NOT aligned'}, "
             f"SLIP {'seen' if st & S_SLIP else 'none'}")
    res.check(bool(st & S_LOCKED), "the HDMI MMCMs are not locked")
    res.check(bool(st & S_ALIGNED), "the TMDS gearboxes are not aligned")
    res.check(not st & S_SLIP, "a gearbox slipped since the MMCMs locked")
    hpd_changes = br.rd(H(HPD_CHANGES))
    res.line(f"  HPD live {st >> 1 & 1}, debounced {st >> 2 & 1}, {hpd_changes} change(s) since reset/clear"
             + "  (HPD is not readable on this board: its HPD circuit is a sink's, "
               "so AB16 reads low with a monitor attached -- user guide section 14)")
    frames, fps = measure_fps(br)
    res.line(f"  frames advancing: {frames} in ~2 s = {fps:.3f} frames/s (60.000 expected)")
    res.check(abs(fps - 60.0) < 0.1, f"frame rate {fps:.3f}/s, expected 60"
              + (" (FRAMES is not advancing)" if not frames else ""))
    cur = br.read(H(CTRL), 8)
    c = cur[0]
    res.line(f"  pattern {c >> 8 & 7} ({PATTERNS.get(c >> 8 & 7, 'black')}), solid #{cur[4]:06x}")
    res.line(f"  audio {'ON' if c & C_AUD_EN else 'off'}: left {tone_hz(cur[5]):.1f} Hz"
             f"{' (muted)' if c & C_MUTE_L else ''}, right {tone_hz(cur[6]):.1f} Hz"
             f"{' (muted)' if c & C_MUTE_R else ''}, amplitude L {amp_dbfs(cur[7] & 0xFFFF):.1f} / "
             f"R {amp_dbfs(cur[7] >> 16):.1f} dBFS")
    if pattern == "cycle":
        for p, name in PATTERNS.items():
            br.wr(H(CTRL), c & ~0x700 | p << 8)
            res.line(f"    showing pattern {p}: {name} ({dwell:.0f} s)")
            time.sleep(dwell)
        br.wr(H(CTRL), c)
    res.summary = (f"720p60 running, {fps:.2f} fps, "
                   f"audio {'on' if c & C_AUD_EN else 'off'}")
