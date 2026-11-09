# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""LEDs, keys, DIP switch, PMODs and the spare pins (ku5p_gpio, 0x00_0100)."""

from __future__ import annotations

import re
import time

from . import regs
from .bridge import Bridge
from .report import Result

LED_OUT, LED_MODE, INPUTS, KEY_PRESSED, KEY_COUNT = 0x00, 0x04, 0x08, 0x0C, 0x10
PMOD_OUT, PMOD_OE, PMOD_IN, MISC_IN, MISC_OUT = 0x14, 0x18, 0x1C, 0x20, 0x24

# Auto mode (LED_MODE = 1), from ku5p_board.sv.
AUTO_LEDS = ["heartbeat", "DDR4 calibrated", "QSFP all locked", "HDMI hot-plug",
             "UART activity", "over-temperature", "bus timeout seen", "any key"]


def G(off: int) -> int:
    return regs.GPIO + off


def decode_inputs(v: int) -> dict:
    """INPUTS: keys live [3:0], DIP live [7:4], keys debounced [11:8],
    DIP debounced [15:12]. Key pressed = 1, DIP ON = 1."""
    return {"key_live": v & 0xF, "dip_live": v >> 4 & 0xF,
            "key_db": v >> 8 & 0xF, "dip_db": v >> 12 & 0xF}


def _bits4(v: int) -> str:
    return " ".join(str(v >> i & 1) for i in range(4))


# ---- LEDs ---------------------------------------------------------------------
def run_leds(br: Bridge, res: Result, step: float = 0.25):
    mode = br.rd(G(LED_MODE))
    res.line(f"  LED_MODE was {mode & 1} ({'auto' if mode & 1 else 'register'})")
    res.line("  walking a 1 across LD0..LD7 -- watch the LEDs")
    br.wr(G(LED_MODE), 0)
    try:
        seq = [1 << i for i in range(8)] + [0xFF, 0x00]
        for v in seq:
            br.wr(G(LED_OUT), v)
            got = br.rd(G(LED_OUT)) & 0xFF
            res.check(got == v, f"LED_OUT wrote {v:#04x}, read {got:#04x}")
            time.sleep(step)
    finally:
        br.wr(G(LED_MODE), 1)
    res.line("  restored auto mode: " + ", ".join(f"LD{i} {n}" for i, n in enumerate(AUTO_LEDS)))
    res.summary = "LED_OUT walked LD0..LD7 (visual check), auto mode restored"


# ---- keys and DIP ---------------------------------------------------------------
def snapshot(br: Bridge, res: Result, show_keys: bool = True, show_dip: bool = True):
    inp, pressed, count = br.read(G(INPUTS), 3)   # INPUTS, KEY_PRESSED (clears), KEY_COUNT
    d = decode_inputs(inp)
    if show_keys:
        res.line("  keys        K1 K2 K3 K4")
        res.line(f"    live       {'  '.join(str(d['key_live'] >> i & 1) for i in range(4))}")
        res.line(f"    debounced  {'  '.join(str(d['key_db'] >> i & 1) for i in range(4))}")
        res.line(f"    pressed    {'  '.join(str(pressed >> i & 1) for i in range(4))}   (since last read)")
        res.line(f"    count      {'  '.join(f'{count >> 8 * i & 0xFF}' for i in range(4))}")
    if show_dip:
        res.line("  DIP         1  2  3  4")
        res.line(f"    live       {'  '.join(str(d['dip_live'] >> i & 1) for i in range(4))}   (1 = ON)")
        res.line(f"    debounced  {'  '.join(str(d['dip_db'] >> i & 1) for i in range(4))}")
    return d, pressed, count


def run_keys(br: Bridge, res: Result):
    d, _, count = snapshot(br, res, show_dip=False)
    held = d["key_live"] | d["key_db"]
    for k in range(4):
        res.check(not held >> k & 1, f"K{k + 1} reads pressed at rest (held, or stuck)")
    res.summary = f"keys released; counts {[count >> 8 * i & 0xFF for i in range(4)]}"


def run_dip(br: Bridge, res: Result):
    d, _, _ = snapshot(br, res, show_keys=False)
    res.check(d["dip_live"] == d["dip_db"], "DIP live and debounced disagree (switch moving, or bouncing)")
    res.summary = "DIP " + " ".join(f"{i + 1}={'ON' if d['dip_db'] >> i & 1 else 'off'}" for i in range(4))


def _wait(br: Bridge, cond, timeout: float, period: float = 0.05):
    deadline = time.monotonic() + timeout
    while True:
        v = cond()
        if v is not None:
            return v
        if time.monotonic() > deadline:
            return None
        time.sleep(period)


def interactive_keys(br: Bridge, res: Result, timeout: float = 15.0):
    """Ask for each key in turn; its KEY_COUNT byte must move, no other's."""
    br.wr(G(KEY_COUNT), 0xFFFF_FFFF)          # clear every counter
    br.rd(G(KEY_PRESSED))                     # and the pressed bits
    for k in range(4):
        res.line(f"  >>> press and release K{k + 1} (within {timeout:.0f} s)")
        count = _wait(br, lambda: br.rd(G(KEY_COUNT)) or None, timeout)
        if count is None:
            res.fail(f"K{k + 1}: no press counted in {timeout:.0f} s")
            continue
        counts = [count >> 8 * i & 0xFF for i in range(4)]
        others = [i + 1 for i in range(4) if i != k and counts[i]]
        if counts[k] and not others:
            res.line(f"      K{k + 1} counted {counts[k]} press(es)")
        elif others:
            res.fail(f"asked for K{k + 1}, counted K{others} (counts {counts})")
        # wait for release (debounced 0) before the next key
        _wait(br, lambda: True if not decode_inputs(br.rd(G(INPUTS)))["key_db"] else None, timeout)
        br.wr(G(KEY_COUNT), 0xFFFF_FFFF)
        br.rd(G(KEY_PRESSED))


def interactive_dip(br: Bridge, res: Result, timeout: float = 15.0):
    """Ask for each switch to be flipped and flipped back; only it may move."""
    for s in range(4):
        start = decode_inputs(br.rd(G(INPUTS)))["dip_db"]
        for phase in ("flip", "flip back"):
            want = start ^ (1 << s) if phase == "flip" else start
            res.line(f"  >>> {phase} DIP {s + 1} (to {'ON' if want >> s & 1 else 'off'})")
            before = decode_inputs(br.rd(G(INPUTS)))["dip_db"]

            def moved():
                now = decode_inputs(br.rd(G(INPUTS)))["dip_db"]
                return now if now != before else None
            now = _wait(br, moved, timeout)
            if now is None:
                res.fail(f"DIP {s + 1}: no change in {timeout:.0f} s ({phase})")
                break
            time.sleep(0.3)   # let a sloppy flip settle, then judge the level
            now = decode_inputs(br.rd(G(INPUTS)))["dip_db"]
            if now != want:
                res.fail(f"DIP {s + 1} {phase}: switches read {_bits4(now)}, expected {_bits4(want)}")
                break
            res.line(f"      DIP now {_bits4(now)}  ok")


def run_keys_interactive(br: Bridge, res: Result, timeout: float, keys: bool = True, dip: bool = True):
    if keys:
        interactive_keys(br, res, timeout)
    if dip:
        interactive_dip(br, res, timeout)
    res.summary = "operator test: " + " and ".join(
        n for n, on in (("K1-K4 each counted", keys), ("each DIP switch followed", dip)) if on)


# ---- PMOD -------------------------------------------------------------------------
def parse_pin(text: str) -> int:
    """'PMOD1_3', '1_3', '1.3' or a bit number 0..31 -> bit (8 x header + pin)."""
    t = text.strip().upper()
    m = re.fullmatch(r"(?:PMOD)?([0-3])[_.]([0-7])", t)
    if m:
        return 8 * int(m.group(1)) + int(m.group(2))
    if t.isdigit() and 0 <= int(t) < 32:
        return int(t)
    raise ValueError(f"bad PMOD pin {text!r}: use PMODx_k, x_k (x 0-3, k 0-7) or 0-31")


def pin_name(bit: int) -> str:
    return f"PMOD{bit >> 3}_{bit & 7}"


def run_pmod(br: Bridge, res: Result, loop: str | None = None):
    _out, oe, pin = br.read(G(PMOD_OUT), 3)
    res.line("  header  pins 7..0   (PMOD3 is behind a TXS0108E level shifter)")
    for h in range(4):
        b = pin >> 8 * h & 0xFF
        res.line(f"  PMOD{h}   {b:08b}   {b:#04x}")
    if oe:
        res.line(f"  note: PMOD_OE = {oe:#010x}: pins left driven by an earlier command")
    if loop is None:
        res.line("  inputs only; nothing driven. An open pin may read either level.")
        res.summary = "PMOD_IN " + " ".join(f"{pin >> 8 * h & 0xFF:02x}" for h in range(4))
        return
    a_s, _, b_s = loop.partition(":")
    a, b = parse_pin(a_s), parse_pin(b_s)
    if a == b:
        raise ValueError("--loop needs two different pins")
    res.line(f"  loop test: driving {pin_name(a)}, reading {pin_name(b)} (jumper them)")
    try:
        br.wr(G(PMOD_OE), 1 << a)
        ok = 0
        for lvl in (1, 0, 1, 0, 1, 0):
            br.wr(G(PMOD_OUT), lvl << a)
            time.sleep(0.002)
            got = br.rd(G(PMOD_IN))
            ga, gb = got >> a & 1, got >> b & 1
            res.line(f"    drive {lvl}: {pin_name(a)} reads {ga}, {pin_name(b)} reads {gb}")
            if ga != lvl:
                res.fail(f"{pin_name(a)} driven {lvl} reads {ga} (shorted or overdriven)")
            elif gb != lvl:
                res.fail(f"{pin_name(b)} reads {gb} while {pin_name(a)} drives {lvl}: no jumper?")
            else:
                ok += 1
    finally:
        br.wr(G(PMOD_OE), 0)
        br.wr(G(PMOD_OUT), 0)
    res.summary = f"{pin_name(b)} followed {pin_name(a)} {ok}/6 levels"


# ---- misc pins ----------------------------------------------------------------------
def run_misc(br: Bridge, res: Result):
    misc, mout = br.read(G(MISC_IN), 2)
    perst, w14, y13, aa13, hpd = (misc >> i & 1 for i in range(5))
    res.line(f"  MISC_IN {misc:#06x}   MISC_OUT {mout:#06x} (bit 0 = FMC PG_C2M: "
             f"{'asserted' if mout & 1 else 'low'})")
    res.line(f"  PCIe PERST#  F22   {perst}  " + (
        "high: released (10K pull-up; not in a host, or the host is out of reset)" if perst
        else "LOW: a PCIe host is holding the slot in reset"))
    res.line("  unlabeled bank-84 pins, read with internal pull-ups (the related RK-XCKU5P-F "
             "board routes them to the QSFP cage):")
    res.line(f"    W14   {w14}  " + (
        "high: undriven. If it went to LPMode it would read low (LPMode is tied to GND "
        "through 1K here), so it is probably not connected" if w14 else
        "LOW: something pulls it down -- consistent with the QSFP LPMode net (1K to GND)"))
    res.line(f"    Y13   {y13}  " + (
        "high: undriven, or an idle IntL (open drain, no interrupt)" if y13 else
        "LOW: driven low -- an asserted IntL from a fitted module?"))
    res.line(f"    AA13  {aa13}  " + (
        "high: undriven -- no module grounding ModPrsL, or not wired to the cage" if aa13 else
        "LOW: grounded -- consistent with ModPrsL and a module/plug fitted in J14"))
    res.line(f"  HDMI HPD     AB16  {hpd}  "
             "(not a hot-plug reading: this board wires HPD like a sink, so AB16 "
             "reads low with or without a monitor -- user guide section 14)")
    res.summary = f"PERST#={perst} W14={w14} Y13={y13} AA13={aa13} HPD={hpd}"
