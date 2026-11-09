# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""QSFP28 cage J14, four GTY lanes as a PRBS bit-error-rate tester
(ku5p_qsfp, 0x00_4000).

The GTYs' own PRBS generators and checkers make and check the traffic. The
fabric counts, per lane, rx usrclk2 cycles with RXPRBSERR high (a lower
bound on errors) and cycles with RXPRBSLOCKED high; the exact bit-error
count is the GTY's RX_PRBS_ERR_CNT, read through the DRP.
"""

from __future__ import annotations

import time

from . import regs
from .bridge import Bridge
from .report import FAIL, PASS, SKIP, Result, combine

CTRL, STATUS, PRBS, LOOPBACK, POLARITY, FORCEERR, CNTRST = 0x000, 0x004, 0x008, 0x00C, 0x010, 0x014, 0x018
RXLPMEN, TXDIFF, TXPOST, TXPRE, RATE, USERW, COUPLING = 0x01C, 0x020, 0x024, 0x028, 0x02C, 0x030, 0x034
RATE_SEL, RATE_STAT = 0x038, 0x03C
LANE0, DRP_CTRL, DRP_WDATA, DRP_RDATA = 0x040, 0x100, 0x104, 0x108
R_ALL, R_TX_PLL_DP, R_TX_DP, R_RX_PLL_DP, R_RX_DP = 1, 2, 4, 8, 16
PRBS31 = 5
LB_NORMAL, LB_NEAR_PMA = 0, 2

# GTYE4_CHANNEL DRP (UG578 v1.3, Appendix C, and Table 4-26): RX_PRBS_ERR_CNT
# is a 32-bit count of BIT errors, cleared by RXPRBSCNTRESET, saturating;
# read the low half (0x25E) first, then the high half (0x25F).
DRP_PRBS_ERR_CNT_LO, DRP_PRBS_ERR_CNT_HI = 0x25E, 0x25F

NLANES = 4

# RATE_SEL codes of a multi-rate (10.3125 Gb/s) build, and RATE_STAT's reasons
RATE_GBPS = {0: "3.125", 1: "6.25", 2: "10.3125"}
RATE_CODE = {"3": 0, "3.125": 0, "6": 1, "6.25": 1, "10": 2, "10.3125": 2}
RATE_WHY = {0: "refused (a fixed-rate build, or busy)", 1: "a DRP access timed out",
            2: "QPLL1 did not lock", 3: "the core's reset did not complete"}


class RateError(RuntimeError):
    """A line-rate change failed; the message says why."""


def set_rate(br: Bridge, code: int, timeout: float = 2.0):
    """Move every lane to RATE_SEL ``code`` and wait for the change to finish."""
    br.wr(Q(RATE_SEL), code)
    deadline = time.monotonic() + timeout
    while True:
        st = br.rd(Q(RATE_STAT))
        if not st & 1:
            break
        if time.monotonic() > deadline:
            raise RateError(f"still busy after {timeout:.0f} s (RATE_STAT {st:#x})")
        time.sleep(0.05)
    if st >> 1 & 1:
        raise RateError(RATE_WHY[st >> 2 & 3])


def Q(off: int) -> int:
    return regs.QSFP + off


def decode_status(st: int) -> dict:
    return {"tx_done": st & 1, "rx_done": st >> 1 & 1, "cdr_stable": st >> 2 & 1,
            "txclk": st >> 3 & 1, "rxclk": st >> 4 & 1, "powergood": st >> 8 & 0xF,
            "cdrlock": st >> 12 & 0xF, "prbslocked": st >> 16 & 0xF,
            "txpmadone": st >> 20 & 0xF, "rxpmadone": st >> 24 & 0xF}


def fmt_status(st: int) -> str:
    d = decode_status(st)
    return (f"tx_done {d['tx_done']} rx_done {d['rx_done']} cdr_stable {d['cdr_stable']} "
            f"txclk {d['txclk']} rxclk {d['rxclk']} | per lane 3..0: powergood {d['powergood']:04b} "
            f"cdrlock {d['cdrlock']:04b} prbslocked {d['prbslocked']:04b} "
            f"txpma {d['txpmadone']:04b} rxpma {d['rxpmadone']:04b}")


def ber_bound(errors: int, bits: int) -> tuple[str, float]:
    """With zero errors, BER < 3 / bits at 95 % confidence (-ln 0.05 = 3.0);
    otherwise the measured ratio."""
    if not bits:
        return "n/a", 0.0
    if errors == 0:
        return "<", 3.0 / bits
    return "=", errors / bits


class Qsfp:
    def __init__(self, br: Bridge):
        self.br = br

    def status(self) -> int:
        return self.br.rd(Q(STATUS))

    def drp_read(self, lane: int, addr: int, timeout: float = 0.2) -> int:
        self.br.wr(Q(DRP_CTRL), (addr & 0x3FF) | (lane & 3) << 12)
        deadline = time.monotonic() + timeout
        while True:
            v = self.br.rd(Q(DRP_RDATA))
            if v >> 31:
                if v >> 30 & 1:
                    raise TimeoutError(f"DRP read lane {lane} {addr:#05x} timed out (no DRDY)")
                return v & 0xFFFF
            if time.monotonic() > deadline:
                raise TimeoutError(f"DRP read lane {lane} {addr:#05x} never completed")

    def prbs_err_cnt(self, lane: int) -> int:
        lo = self.drp_read(lane, DRP_PRBS_ERR_CNT_LO)
        hi = self.drp_read(lane, DRP_PRBS_ERR_CNT_HI)
        return hi << 16 | lo

    def lanes(self) -> list[dict]:
        w = self.br.read(Q(LANE0), 4 * NLANES)
        return [{"errcyc": w[4 * n], "lockcyc": w[4 * n + 2] << 32 | w[4 * n + 1], "lost": w[4 * n + 3]}
                for n in range(NLANES)]

    def counts(self) -> list[dict]:
        ls = self.lanes()
        for n, lane in enumerate(ls):
            lane["drp"] = self.prbs_err_cnt(n)
        return ls

    def clear(self):
        self.br.wr(Q(CNTRST), 1)
        time.sleep(0.05)            # the snapshot handshake carries the zeros over

    def wait(self, mask_fn, timeout: float) -> int:
        deadline = time.monotonic() + timeout
        while True:
            st = self.status()
            if mask_fn(st) or time.monotonic() > deadline:
                return st
            time.sleep(0.05)


def _run_mode(q: Qsfp, res: Result, loopback: int, seconds: float, userw: int, lock_timeout: float) -> str:
    """One BER run and the injection check. Returns this mode's verdict."""
    tag = "near-end PMA loopback" if loopback == LB_NEAR_PMA else "through the cage (loopback plug)"
    res.line(f"  -- {tag} --")
    fails0 = len(res.failures)
    br = q.br
    br.wr(Q(PRBS), PRBS31 << 4 | PRBS31)
    br.wr(Q(LOOPBACK), loopback)
    br.wr(Q(CTRL), R_RX_DP)          # loopback and pattern changes want an RX reset
    st = q.wait(lambda s: s >> 1 & 1 and (s >> 16 & 0xF) == 0xF, lock_timeout)
    res.line(f"  STATUS {st:#010x}: {fmt_status(st)}")
    locked = st >> 16 & 0xF
    if locked == 0:
        why = ("no lane's PRBS checker locked through the cage: no plug in J14, or "
               "the signal does not survive the channel (--pma isolates the GTYs)"
               if loopback == LB_NORMAL else "no lane locked even in PMA loopback")
        if loopback == LB_NORMAL:
            res.skip(why)
            return SKIP
        res.fail(why)
        return FAIL
    if locked != 0xF:
        res.fail(f"{tag}: only lanes {[n for n in range(4) if locked >> n & 1]} locked")
    # The checkers can drop and regain lock once just after the RX reset;
    # let them settle before the counters are zeroed, or that one bounce is
    # counted as a lost lock.
    time.sleep(0.5)
    q.clear()
    time.sleep(seconds)
    ls = q.counts()
    res.line(f"  {seconds:.0f} s of PRBS-31 at {userw} bits per user clock:")
    res.line(f"  {'lane':<5} {'err cycles':>10} {'DRP bit errs':>12} {'locked cycles':>15} "
             f"{'lost lock':>9} {'bits tested':>12}  BER")
    for n, lane in enumerate(ls):
        bits = lane["lockcyc"] * userw
        rel, ber = ber_bound(lane["drp"], bits)
        res.line(f"  {n:<5} {lane['errcyc']:>10} {lane['drp']:>12} {lane['lockcyc']:>15,} "
                 f"{lane['lost']:>9} {bits:>12.3e}  {rel} {ber:.2e}")
        if lane["errcyc"] or lane["drp"] or lane["lost"]:
            res.fail(f"{tag} lane {n}: {lane['drp']} bit errors ({lane['errcyc']} error cycles), "
                     f"lost lock {lane['lost']}x")
    # error injection: one lane at a time, only that lane may count
    res.line("  error injection, one TX lane at a time:")
    for n in range(NLANES):
        q.clear()
        br.wr(Q(FORCEERR), 1 << n)
        time.sleep(0.05)
        ls = q.counts()
        moved = [m for m in range(NLANES) if ls[m]["errcyc"] or ls[m]["drp"]]
        res.line(f"    inject lane {n}: counters moved on {moved or 'none'} "
                 f"(err cycles {[x['errcyc'] for x in ls]}, DRP {[x['drp'] for x in ls]})")
        if moved != [n]:
            res.fail(f"{tag}: an error injected on TX lane {n} showed on RX lanes {moved}")
    q.clear()
    return FAIL if len(res.failures) > fails0 else PASS


def run_qsfp(br: Bridge, res: Result, seconds: float = 10.0, pma: bool = False, lock_timeout: float = 5.0,
             rate: int | None = None):
    q = Qsfp(br)
    if rate is not None:
        try:
            set_rate(br, rate)
        except RateError as e:
            res.fail(f"the rate change to {RATE_GBPS[rate]} Gb/s failed: {e}")
            return
        res.line(f"  line rate {RATE_GBPS[rate]} Gb/s (RATE_SEL {rate})")
    rate, userw, coupling = br.read(Q(RATE), 3)
    res.line(f"  built for {rate / 1e6:.5f} Gb/s per lane, {userw} bits per user clock "
             f"(user clock {rate * 1e3 / userw / 1e6:.4f} MHz)" if userw else "  USERW reads 0")
    res.line(f"  receivers {'DC' if coupling & 1 else 'AC'}-coupled")
    st = q.status()
    res.line(f"  STATUS {st:#010x}: {fmt_status(st)}")
    if not (st & 1 and st >> 1 & 1):
        res.line("  reset not done: pulsing reset_all")
        br.wr(Q(CTRL), R_ALL)
        st = q.wait(lambda s: s & 1 and s >> 1 & 1, 2.0)
        res.line(f"  STATUS {st:#010x}: {fmt_status(st)}")
    if not st & 1:
        res.skip("the TX side never finished reset (QPLL not locked: no 156.25 MHz reference?)")
        return
    verdicts = []
    try:
        verdicts.append(_run_mode(q, res, LB_NORMAL, seconds, userw, lock_timeout))
        if pma:
            verdicts.append(_run_mode(q, res, LB_NEAR_PMA, seconds, userw, lock_timeout))
    finally:
        br.wr(Q(LOOPBACK), LB_NORMAL)
        br.wr(Q(CTRL), R_RX_DP)
    v = combine(verdicts)
    if v == PASS and res.skips:
        res.skips.clear()           # the PMA run passed; the cage run's skip is only a note
        res.line("  note: nothing locked through the cage; the PMA loopback run passed")
    res.summary = (f"{NLANES} lanes x {seconds:.0f} s PRBS-31 error-free, injection isolated per lane"
                   + (" (+ PMA loopback)" if pma else ""))
