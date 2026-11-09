# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""DDR4: calibration, single-word access and the pattern BIST (ku5p_ddr4,
0x00_1000). 1 GB on a 32-bit bus; the MIG's UI clock is 200 MHz."""

from __future__ import annotations

import time

from . import regs
from .bridge import Bridge
from .report import Result, bits_list

STATUS, INFO = 0x000, 0x004
BIST_CTRL, BIST_BASE, BIST_LEN, BIST_SEED, BIST_STATUS = 0x010, 0x014, 0x018, 0x01C, 0x020
SW_ADDR, SW_DATA, SW_CTRL = 0x080, 0x084, 0x088
# BIST_STATUS .. BIST_RD_MAXOUT, read as one block
BLOCK = ["status", "errors", "err_addr", "err_exp", "err_act", "err_lane", "err_bits",
         "wr_cycles", "rd_cycles", "wr_beats", "rd_beats", "rd_maxout"]

ST_CALIB, ST_UI_CLK_OK, ST_UI_RST = 1, 2, 4
B_BUSY, B_DONE, B_ERROR, B_ABORTED, B_WDOG, B_REFUSED = 1, 2, 4, 8, 16, 32
BIST_BITS = {0: "BUSY", 1: "DONE", 2: "ERROR", 3: "ABORTED", 4: "WDOG", 5: "REFUSED", 6: "CALIB",
             16: "FIRST_VALID"}
SW_REFUSED, SW_TIMEOUT = 1 << 8, 1 << 9
PATTERNS = {0: "ADDR", 1: "INV", 2: "HASH", 3: "WALK1", 4: "WALK0"}
UI_MHZ = 200
SIZE_1G = 1 << 30


def D(off: int) -> int:
    return regs.DDR4 + off


def mbps(beats: int, cycles: int) -> float:
    """MB/s (10^6 bytes) = beats x 32 bytes over cycles of the 200 MHz UI clock."""
    return beats * 32 * UI_MHZ / cycles if cycles else 0.0


def parse_size(text: str) -> int:
    t = text.strip().upper().removesuffix("B")
    mult = {"K": 1 << 10, "M": 1 << 20, "G": 1 << 30}.get(t[-1:], None)
    n = int(float(t[:-1]) * mult) if mult else int(t, 0)
    if n <= 0 or n > SIZE_1G or n % 32:
        raise ValueError(f"size {text!r}: a multiple of 32 bytes, up to 1G")
    return n


def wait_calib(br: Bridge, timeout: float = 5.0) -> int:
    deadline = time.monotonic() + timeout
    while True:
        st = br.rd(D(STATUS))
        if st & ST_CALIB or time.monotonic() > deadline:
            return st
        time.sleep(0.05)


def sw_read(br: Bridge, addr: int) -> int:
    br.wr(D(SW_ADDR), addr)
    return br.rd(D(SW_DATA))


def sw_write(br: Bridge, addr: int, value: int):
    br.write(D(SW_ADDR), [addr, value])      # SW_ADDR then SW_DATA in one command


def single_word(br: Bridge, res: Result, addr: int):
    old = sw_read(br, addr)
    ok = True
    for pat in (0xA5C3_0F96 ^ addr, ~addr & 0xFFFF_FFFF):
        sw_write(br, addr, pat)
        got = sw_read(br, addr)
        ok &= res.check(got == pat, f"single word at {addr:#010x}: wrote {pat:#010x}, read {got:#010x}")
    sw_write(br, addr, old)
    back = sw_read(br, addr)
    ok &= res.check(back == old, f"single word at {addr:#010x}: restore read {back:#010x}, not {old:#010x}")
    res.line(f"  single word {addr:#010x}: {'ok' if ok else 'FAILED'} (held {old:#010x}, restored)")


def stream(br: Bridge, res: Result, addr: int, n: int = 256):
    """AUTOINC: one fixed-address command moves n words."""
    br.wr(D(SW_CTRL), 1)
    try:
        br.wr(D(SW_ADDR), addr)
        old = br.read(D(SW_DATA), n, fixed=True)
        pat = [(0x1357_9BDF * (i + 1) + addr) & 0xFFFF_FFFF for i in range(n)]
        br.wr(D(SW_ADDR), addr)
        br.write(D(SW_DATA), pat, fixed=True)
        br.wr(D(SW_ADDR), addr)
        got = br.read(D(SW_DATA), n, fixed=True)
        bad = sum(1 for a, b in zip(got, pat) if a != b)
        br.wr(D(SW_ADDR), addr)
        br.write(D(SW_DATA), old, fixed=True)
    finally:
        br.wr(D(SW_CTRL), 0)
    res.line(f"  streamed {n} words at {addr:#010x} (AUTOINC): {bad} mismatches, restored")
    res.check(bad == 0, f"AUTOINC stream at {addr:#010x}: {bad} of {n} words wrong")


def bist(br: Bridge, pattern: int, base: int, length: int, seed: int, mode: int = 0,
         timeout: float = 120.0) -> dict:
    br.write(D(BIST_BASE), [base, length, seed])
    br.wr(D(BIST_CTRL), 1 | mode << 4 | pattern << 8)
    deadline = time.monotonic() + timeout
    while True:
        time.sleep(0.02)
        st = br.rd(D(BIST_STATUS))
        if not st & B_BUSY:
            break
        if time.monotonic() > deadline:
            br.wr(D(BIST_CTRL), 2)       # ABORT
            raise TimeoutError(f"BIST {PATTERNS[pattern]} still busy after {timeout} s")
    return dict(zip(BLOCK, br.read(D(BIST_STATUS), len(BLOCK))))


def run_ddr(br: Bridge, res: Result, size: int = 64 << 20, seed: int = 0x1234_5678):
    st = wait_calib(br)
    info = br.rd(D(INFO))
    res.line(f"  STATUS {st:#x}: CALIB {st & 1}, UI_CLK_OK {st >> 1 & 1}, UI_RST {st >> 2 & 1}")
    res.line(f"  INFO {info:#010x}: {info & 0xFF} bytes/beat, app_addr {info >> 8 & 0xFF} bits, "
             f"{info >> 16 & 0xFF} lanes, version {info >> 24}")
    if not st & ST_UI_CLK_OK:
        res.fail("the MIG's ui_clk is not running")
        return
    if not st & ST_CALIB:
        res.fail("DDR4 calibration did not complete in 5 s")
        return
    br.wr(D(SW_CTRL), SW_REFUSED | SW_TIMEOUT)
    single_word(br, res, 0x0000_0100)
    single_word(br, res, SIZE_1G - 0x40)
    stream(br, res, SIZE_1G - 0x2000)
    sw = br.rd(D(SW_CTRL))
    res.check(not sw & (SW_REFUSED | SW_TIMEOUT), f"SW_CTRL {sw:#x}: single-word access refused or timed out")

    res.line(f"  BIST over {size:,} bytes at 0, seed {seed:#010x}, write then read:")
    res.line(f"  {'pattern':<8} {'errors':>8} {'write MB/s':>11} {'read MB/s':>10} {'max rd out':>11}  status")
    beats = size // 32
    worst_w = worst_r = None
    for p, name in PATTERNS.items():
        r = bist(br, p, 0, size, seed, timeout=max(30.0, size / (50 << 20)))
        w, rd = mbps(r["wr_beats"], r["wr_cycles"]), mbps(r["rd_beats"], r["rd_cycles"])
        worst_w = w if worst_w is None else min(worst_w, w)
        worst_r = rd if worst_r is None else min(worst_r, rd)
        res.line(f"  {name:<8} {r['errors']:>8} {w:>11.0f} {rd:>10.0f} {r['rd_maxout']:>11}  "
                 f"{bits_list(r['status'], BIST_BITS)}")
        if r["status"] & (B_ABORTED | B_WDOG | B_REFUSED) or not r["status"] & B_DONE:
            res.fail(f"BIST {name}: ended {bits_list(r['status'], BIST_BITS)}")
        if r["wr_beats"] != beats or r["rd_beats"] != beats:
            res.fail(f"BIST {name}: moved {r['wr_beats']}/{r['rd_beats']} beats, expected {beats}")
        if r["errors"]:
            res.fail(f"BIST {name}: {r['errors']} lane errors, first at {r['err_addr']:#010x}")
            res.line(f"      first error: address {r['err_addr']:#010x} lane {r['err_lane'] & 7} "
                     f"expected {r['err_exp']:#010x} read {r['err_act']:#010x} "
                     f"(xor {r['err_exp'] ^ r['err_act']:#010x})")
            res.line(f"      lanes wrong in that beat {r['err_lane'] >> 8 & 0xFF:08b}; "
                     f"all bits ever wrong (folded) {r['err_bits']:#010x}")
    res.summary = (f"{size >> 20} MB x {len(PATTERNS)} patterns clean; "
                   f"write >= {worst_w:.0f} MB/s, read >= {worst_r:.0f} MB/s")
