# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The RK-ZYNQ7100's SFP+ cages against the Tang Mega 138K Pro's, through
direct SFP DAC cables: Xilinx GTX against Gowin SerDes, with no XCKU5P in the
path.

Both far ends of ``qsfp-peer`` are used here as each other's far end. The
line rate is the 138K Pro's bitstream's (one per build); the Zynq is set to
it. The run finds the path before it measures it, the way ``qsfp_peer`` does:

1. Which receivers take the other end's pattern, at each RX polarity (a
   receiver that errs on fewer than half its words is receiving).
2. Which 138K lane each Zynq channel feeds, by inverting each Zynq TX in turn
   (that lane's checker then loses the pattern), and which Zynq channel each
   138K lane feeds, the same way.
3. PRBS-31 both ways on every link found, for the given time, in windows short
   enough for the Zynq's 32-bit counters, added up.

A link passes when both of its directions are error-free. The 138K Pro counts
error BITS, about three per line error (its checker predicts each bit from
two earlier ones); the Zynq counts erroneous 40-bit WORDS.
"""

from __future__ import annotations

import math
import time

from . import qsfp
from .m138peer import M138Peer
from .report import Result
from .zynqpeer import PeerError, ZynqPeer

RECEIVING = 0.5


def _receiving(c) -> bool:
    e, y = c
    return bool(y) and e < RECEIVING * y


def _window(z: ZynqPeer, m: M138Peer, seconds: float):
    z.clear()
    m.clear()
    time.sleep(seconds)
    return z.counts(), m.counts(), [m.lane(n) for n in (0, 1)], m.status()


def run_zynq_m138(res: Result, z: ZynqPeer, m: M138Peer, seconds: float = 60.0):
    try:
        z.check()
        m.check()
        rate = m.rate
        if rate not in M138Peer.RATE_CODE:
            res.fail(f"the 138K Pro's bitstream runs at {rate / 1e6:g} Gb/s, which the Zynq cannot")
            return
        z.set_rate(M138Peer.RATE_CODE[rate])
        gbps = f"{rate / 1e6:g}"
        res.line(f"  {gbps} Gb/s (the 138K Pro's build), PRBS-31 both ways")

        # 1. polarity
        zpol, mpol = [None, None], [None, None]
        for p in (0, 1):
            z.configure(rxpol=(p, p))
            m.configure(rxpol=(p, p))
            zc, mc, _, _ = _window(z, m, 0.5)
            for c in (0, 1):
                if zpol[c] is None and _receiving(zc[c]):
                    zpol[c] = p
                if mpol[c] is None and _receiving(mc[c]):
                    mpol[c] = p
        zp = tuple(v or 0 for v in zpol)
        mp = tuple(v or 0 for v in mpol)
        z.configure(rxpol=zp)
        m.configure(rxpol=mp)
        for name, pol, names in (("Zynq", zpol, z.NAMES), ("138K Pro", mpol, m.NAMES)):
            for c in (0, 1):
                state = "nothing" if pol[c] is None else ("the pattern, inverted" if pol[c] else "the pattern")
                res.line(f"    {names[c]} receives {state}")

        # 2. map, by inverting each transmitter in turn
        z2m, m2z = {}, {}
        for c in (0, 1):
            z.set_txpol(c, 1)
            _, mc, _, _ = _window(z, m, 0.3)
            z.set_txpol(c, 0)
            hit = [n for n in (0, 1) if mpol[n] is not None and not _receiving(mc[n])]
            if len(hit) == 1:
                z2m[c] = hit[0]
            elif hit:
                res.fail(f"inverting {z.NAMES[c]}'s TX garbled {' and '.join(m.NAMES[n] for n in hit)}")
        for n in (0, 1):
            m.set_txpol(n, 1)
            zc, _, _, _ = _window(z, m, 0.3)
            m.set_txpol(n, 0)
            hit = [c for c in (0, 1) if zpol[c] is not None and not _receiving(zc[c])]
            if len(hit) == 1:
                m2z[n] = hit[0]
            elif hit:
                res.fail(f"inverting {m.NAMES[n]}'s TX garbled {' and '.join(z.NAMES[c] for c in hit)}")
        if not z2m and not m2z:
            res.fail("nothing crosses in either direction: are the DAC cables seated?")
            return

        # 3. measure
        nwin = max(1, math.ceil(seconds / z.max_seconds(rate)))
        win = seconds / nwin                # whole time, each window within the counters' reach
        z.configure(rxpol=zp)
        m.configure(rxpol=mp)
        tot = {}
        lost = {}
        for _ in range(nwin):
            zc, mc, ml, st = _window(z, m, win)
            for c, n in z2m.items():
                e, b = tot.get(("z", c), (0, 0))
                tot[("z", c)] = (e + ml[n]["err_bits"], b + mc[n][1] * m.WORD_BITS)
                if not st >> (8 * n + 4) & 1:
                    lost[("z", c)] = lost.get(("z", c), 0) + 1
            for n, c in m2z.items():
                e, b = tot.get(("m", n), (0, 0))
                tot[("m", n)] = (e + zc[c][0], b + zc[c][1] * z.WORD_BITS)
        res.line(f"  -- {nwin * win:.0f} s ({nwin} x {win:.0f} s) at {gbps} Gb/s --")
        for (side, k), (e, bits) in sorted(tot.items()):
            if side == "z":
                what = f"{z.NAMES[k]} -> {m.NAMES[z2m[k]]}"
                unit = "error bits (~3 per line error)"
            else:
                what = f"{m.NAMES[k]} -> {z.NAMES[m2z[k]]}"
                unit = "word errors"
            rel, ber = qsfp.ber_bound(e, bits)
            res.line(f"    {what}: {e} {unit} in {bits:.3e} bits  {rel} {ber:.2e}")
            if e or not bits:
                res.fail(f"{what}: {e} {unit} in {bits:.3e} bits")
            if lost.get((side, k)):
                res.fail(f"{what}: out of lock at the end of {lost[(side, k)]} window(s)")

        # a link: a Zynq channel and a 138K lane that reach each other both ways
        links = []
        for c, n in sorted(z2m.items()):
            if m2z.get(n) == c:
                res.line(f"  {z.NAMES[c]} <-> {m.NAMES[n]}")
                links.append(f"{z.NAMES[c]} <-> {m.NAMES[n]}")
            else:
                res.fail(f"{z.NAMES[c]} -> {m.NAMES[n]} works, but {m.NAMES[n]} does not reach {z.NAMES[c]}")
        for n, c in sorted(m2z.items()):
            if z2m.get(c) != n:
                res.fail(f"{m.NAMES[n]} -> {z.NAMES[c]} works, but {z.NAMES[c]} does not reach {m.NAMES[n]}")
        res.summary = (f"{', '.join(links)} error-free both ways ({nwin * win:.0f} s, PRBS-31, {gbps} Gb/s)"
                       if links else "no link works both ways")
    except PeerError as e:
        res.fail(str(e))
    finally:
        try:
            z.configure()
            m.configure()
        except (PeerError, IOError):
            pass
