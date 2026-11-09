# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The system block (ku5p_sys_regs, 0x00_0000) and the two-port check."""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass

from . import regs
from .bridge import DESIGN_ID, Bridge, BridgeError
from .report import Result, bits_list

ID, VERSION, USR_ACCESS, SCRATCH, UPTIME, STATUS, STATUS2, CYCLES = range(0, 0x20, 4)

# STATUS[15:0] is ku5p_board's status_in; [17:16] are the decoder's stickies.
STATUS_BITS = {
    0: "CLK_LOCKED",     # the 100 MHz register-clock MMCM
    1: "DDR4_CALIB",
    3: "QSFP_LOCKED",    # every lane's RXPRBSLOCKED
    4: "SYSMON_OT",
    5: "ETH_IRQ",
    16: "BUS_TIMEOUT",
    17: "BUS_UNMAPPED",
}
STICKY_TIMEOUT, STICKY_UNMAPPED = 1 << 16, 1 << 17

# misc_in, which STATUS2[31:16] carries and GPIO MISC_IN reads directly.
MISC_BITS = {0: "PERST#", 1: "W14", 2: "Y13", 3: "AA13", 4: "HPD"}


@dataclass
class BuildTime:
    year: int
    month: int
    day: int
    hour: int
    minute: int
    second: int

    def __str__(self):
        return (f"{self.year:04d}-{self.month:02d}-{self.day:02d} "
                f"{self.hour:02d}:{self.minute:02d}:{self.second:02d}")


def decode_usr_access(v: int) -> BuildTime | None:
    """Vivado's USR_ACCESS TIMESTAMP: ddddd MMMM yyyyyy hhhhh mmmmmm ssssss
    (day [31:27], month [26:23], year - 2000 [22:17], hour [16:12], minute
    [11:6], second [5:0]). None if the fields cannot be a date, i.e. the
    bitstream was built with a fixed USR_ACCESS value instead."""
    t = BuildTime(year=2000 + (v >> 17 & 0x3F), month=v >> 23 & 0xF, day=v >> 27 & 0x1F,
                  hour=v >> 12 & 0x1F, minute=v >> 6 & 0x3F, second=v & 0x3F)
    if not (1 <= t.month <= 12 and 1 <= t.day <= 31 and t.hour < 24 and t.minute < 60
            and t.second < 60):
        return None
    return t


def encode_usr_access(t: BuildTime) -> int:
    return (t.day << 27 | t.month << 23 | (t.year - 2000) << 17 | t.hour << 12
            | t.minute << 6 | t.second)


def fmt_uptime(ms: int) -> str:
    s, ms = divmod(ms, 1000)
    m, s = divmod(s, 60)
    h, m = divmod(m, 60)
    d, h = divmod(h, 24)
    return (f"{d}d " if d else "") + f"{h:02d}:{m:02d}:{s:02d}.{ms:03d}"


def clear_stickies(br: Bridge):
    br.wr(regs.SYS + STATUS, STICKY_TIMEOUT | STICKY_UNMAPPED)


def run_info(br: Bridge, res: Result, clear: bool = False):
    words = br.read(regs.SYS, 8)
    ident, ver, usr, _scratch, up_ms, status, status2, cyc0 = words
    t0 = time.monotonic()
    res.line(f"  ID          {ident:#010x} {'(KU5P)' if ident == DESIGN_ID else '(WRONG: expected 0x4b553550)'}")
    res.check(ident == DESIGN_ID, f"design ID {ident:#010x}, expected {DESIGN_ID:#010x}")
    res.line(f"  VERSION     {ver:#010x} ({ver >> 16}.{ver & 0xFFFF})")
    bt = decode_usr_access(usr)
    res.line(f"  USR_ACCESS  {usr:#010x} " + (f"built {bt}" if bt else "(not a Vivado timestamp)"))
    res.line(f"  uptime      {fmt_uptime(up_ms)} ({up_ms} ms)")
    res.line(f"  STATUS      {status:#010x}  {bits_list(status, STATUS_BITS)}")
    res.check(bool(status & 1), "register-clock MMCM not locked (STATUS[0] = 0)")
    misc = status2 >> 16
    res.line(f"  STATUS2     {status2:#010x}  misc_in {misc:#06x}: "
             + " ".join(f"{n}={misc >> b & 1}" for b, n in MISC_BITS.items()))
    if status & STICKY_TIMEOUT:
        res.line("  note: a bus access timed out since reset or the last clear "
                 "(a slave in a dead clock domain)")
    if status & STICKY_UNMAPPED:
        res.line("  note: an access hit no window since reset or the last clear")

    # scratch: write two complementary patterns, restore
    old = br.rd(regs.SYS + SCRATCH)
    scratch_ok = True
    for pat in (0xA5A5_5A5A, 0x5A5A_A5A5):
        br.wr(regs.SYS + SCRATCH, pat)
        got = br.rd(regs.SYS + SCRATCH)
        scratch_ok &= res.check(got == pat, f"SCRATCH wrote {pat:#010x}, read {got:#010x}")
    br.wr(regs.SYS + SCRATCH, old)
    if scratch_ok:
        res.line("  SCRATCH     read/write ok")

    # the register clock against the host's clock (rough: USB latency)
    time.sleep(0.5)
    cyc1 = br.rd(regs.SYS + CYCLES)
    dt = time.monotonic() - t0
    if dt > 0:
        mhz = ((cyc1 - cyc0) & 0xFFFF_FFFF) / dt / 1e6
        res.line(f"  clk         ~{mhz:.1f} MHz against the PC clock (100 nominal; USB latency blurs it)")
        res.check(80 < mhz < 120, f"register clock reads {mhz:.1f} MHz")
    if clear:
        clear_stickies(br)
        res.line("  bus stickies cleared")
    res.summary = f"KU5P v{ver >> 16}.{ver & 0xFFFF}" + (f", built {bt}" if bt else "") + f", up {fmt_uptime(up_ms)}"


# ---- both ports ----------------------------------------------------------------
# The arbiter check writes a pair of registers in one command and reads the
# pair back in one command, from both ports at once. A command-level grant
# means every read sees a pair written by ONE command (both words equal); a
# word-level interleave would tear some pairs. The pair is the FMC I2C
# master's PRESCALE and TIMEOUT (0x88C, 0x890): plain 16-bit RW registers of
# an idle bus with no card fitted, restored afterwards.
PAIR = regs.I2C_FMC + 0x0C


def _hammer(br: Bridge, tag_base: int, iters: int, out: dict, err: list):
    torn = ids_bad = 0
    try:
        for i in range(iters):
            tag = tag_base + (i % 0x3FFF)
            br.write(PAIR, [tag, tag])
            a, b = br.read(PAIR, 2)
            if a != b:
                torn += 1
            # a long command in between: 256 reads of ID from one address
            ids = br.read(regs.SYS + ID, 256, fixed=True, idempotent=True)
            ids_bad += sum(1 for w in ids if w != DESIGN_ID)
    except BridgeError as e:  # recorded; the other thread carries on
        err.append(str(e))
    out.update(torn=torn, ids_bad=ids_bad)


def run_both_ports(br1: Bridge, br2: Bridge, res: Result, iters: int = 200):
    for name, br in (("port 1", br1), ("port 2", br2)):
        ident = br.ping()
        res.line(f"  {name}: ping -> ID {ident:#010x}")
        res.check(ident == DESIGN_ID, f"{name} ping answered {ident:#010x}")
    if res.failures:
        return
    saved = br1.read(PAIR, 2)
    r1, r2, errs = {}, {}, []
    t0 = time.monotonic()
    th = [threading.Thread(target=_hammer, args=(br1, 0x4000, iters, r1, errs)),
          threading.Thread(target=_hammer, args=(br2, 0x8000, iters, r2, errs))]
    for t in th:
        t.start()
    for t in th:
        t.join()
    dt = time.monotonic() - t0
    br1.write(PAIR, saved)
    for e in errs:
        res.fail(f"bridge error during the concurrent run: {e}")
    words = 2 * iters * (2 + 2 + 256)
    res.line(f"  concurrent: {iters} rounds per port, {words} bus words in {dt:.2f} s")
    for name, r in (("port 1", r1), ("port 2", r2)):
        res.line(f"  {name}: torn pairs {r.get('torn', '?')}, wrong ID words {r.get('ids_bad', '?')}")
        res.check(r.get("torn") == 0, f"{name} read {r.get('torn')} torn pairs: commands interleaved")
        res.check(r.get("ids_bad") == 0, f"{name} read {r.get('ids_bad')} wrong words in a 256-word burst")
    retries = br1.retries + br2.retries
    if retries:
        res.line(f"  {retries} long reply(ies) arrived short and were read again "
                 "(the CP2105 drops bytes with both ports streaming; no flow control is wired)")
    res.summary = (f"both ports answer; {2 * iters} concurrent command pairs, none torn"
                   + (f"; {retries} short reply(ies) re-read" if retries else ""))
