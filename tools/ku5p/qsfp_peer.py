# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The QSFP lanes against another board's transceivers, through a QSFP+ to
4x SFP+ active optical cable: each direction of each lane on its own. (The
board has no AC-coupling capacitors on its QSFP lines, so passive copper is
not reliable at any rate.)

The far end is the RK-ZYNQ7100's two SFP+ cages (``zynqpeer``), or a Tang
Mega 138K Pro's (``m138peer``, mega138kpro-sfp); either has two channels.
The far end runs at 3.125, 6.25 or 10.3125 Gb/s, so this needs an XCKU5P
bitstream built for one of those (``pl/board/build.sh synth 10`` is the
multi-rate one). The Zynq is set to the XCKU5P's rate; the 138K Pro's rate
is fixed per bitstream and must match. Both ends run PRBS-31 generators and
checkers. The text below says Zynq and SFP; the 138K Pro's lanes take their
place.

The run finds the path before it measures it:

1. Into the QSFP lanes: which lanes' checkers lock on what the Zynq sends,
   trying both RX polarities; then inverting each SFP's TX in turn shows
   which lane it feeds, because that lane's checker then errs on nearly
   every cycle. (Not by its lock: RXPRBSLOCKED stays high once set until
   the receiver is reset.)
2. Out of the QSFP lanes: which SFP checker receives the pattern (errs on
   fewer than half its words), trying both RX polarities; then inverting
   each lane's TX in turn shows which SFP it feeds, because that SFP then
   errs on nearly every word.
3. After one more QSFP RX reset, PRBS-31 for the given time, counted at
   both ends.

Inverting a transmitter turns the far checker's result from a few errors
into nearly all, so the mapping holds on a noisy link, where one injected
bit error would be lost in the noise. A leg is good when its SFP receives
lane n and transmits into lane n and both directions are error-free. Each
far end has two cages, so one run covers two lanes; move the legs to cover
the others.
"""

from __future__ import annotations

import time

from . import qsfp
from .bridge import Bridge
from .qsfp import CTRL, LOOPBACK, POLARITY, PRBS, PRBS31, R_ALL, R_RX_DP, RATE, Q
from .report import FAIL, PASS, SKIP, Result
from .zynqpeer import PeerError, ZynqPeer

SETTLE = 1.0                  # after an RX reset, for the CDRs and checkers to lock
RECEIVING = 0.5               # a checker erring on fewer words than this is receiving the pattern;
                              # a wrong pattern or polarity errs on nearly every 40-bit word


def _ku_rx_reset(q: qsfp.Qsfp, rxpol: int, lock_timeout: float) -> int:
    """Set the QSFP RX polarities (TX normal), reset the receivers, return the locked lanes."""
    q.br.wr(Q(POLARITY), rxpol << 4)
    q.br.wr(Q(CTRL), R_RX_DP)
    q.wait(lambda s: s >> 1 & 1, lock_timeout)
    time.sleep(SETTLE)
    return q.status() >> 16 & 0xF


def _into_ku(q: qsfp.Qsfp, peer: ZynqPeer, res: Result, lock_timeout: float) -> tuple[dict, int]:
    """SFP channel -> QSFP lane, and the QSFP RX polarity mask that locks them."""
    res.line(f"  -- into the QSFP lanes ({peer.LABEL} TX -> XCKU5P RX) --")
    pol_of = {}
    for pol in (0, 1):
        locked = _ku_rx_reset(q, 0xF if pol else 0, lock_timeout)
        res.line(f"    RX polarity {'inverted' if pol else 'normal'}: lanes locked {locked:04b} (3..0)")
        for n in range(qsfp.NLANES):
            if locked >> n & 1:
                pol_of.setdefault(n, pol)
    rxpol = sum(p << n for n, p in pol_of.items())
    locked = _ku_rx_reset(q, rxpol, lock_timeout)
    z2ku = {}
    for ch in (0, 1):
        peer.set_txpol(ch, 1)
        q.clear()
        time.sleep(0.1)
        ls = q.lanes()
        peer.set_txpol(ch, 0)
        hit = [n for n in range(qsfp.NLANES)
               if locked >> n & 1 and ls[n]["lockcyc"] and ls[n]["errcyc"] >= RECEIVING * ls[n]["lockcyc"]]
        res.line(f"    {peer.NAMES[ch]}'s TX inverted: garbled at QSFP lanes {hit or 'none'}")
        if len(hit) == 1:
            z2ku[ch] = hit[0]
            if rxpol >> hit[0] & 1:
                res.line(f"    QSFP lane {hit[0]} receives {peer.NAMES[ch]} inverted (its RX polarity is set)")
        elif hit:
            res.fail(f"inverting {peer.NAMES[ch]}'s TX garbled QSFP lanes {hit}")
    return z2ku, rxpol


def _into_zynq(q: qsfp.Qsfp, peer: ZynqPeer, res: Result, rxpol: int) -> dict:
    """QSFP lane -> far-end channel; leaves the far end at the RX polarities that work."""
    res.line(f"  -- out of the QSFP lanes (XCKU5P TX -> {peer.LABEL} RX) --")
    pol_of = {}
    for pol in (0, 1):
        peer.configure(rxpol=(pol, pol))
        peer.clear()
        time.sleep(SETTLE)
        c = peer.counts()
        res.line(f"    RX polarity {'inverted' if pol else 'normal'}: "
                 + ", ".join(f"{peer.NAMES[ch]} {e} word errors in {y} words" for ch, (e, y) in enumerate(c)))
        for ch, (e, y) in enumerate(c):
            if y and e < RECEIVING * y:
                pol_of.setdefault(ch, pol)
    zrx = (pol_of.get(0, 0), pol_of.get(1, 0))
    peer.configure(rxpol=zrx)
    ku2z = {}
    for n in range(qsfp.NLANES):
        q.br.wr(Q(POLARITY), rxpol << 4 | 1 << n)
        peer.clear()
        time.sleep(0.1)
        c = peer.counts()
        q.br.wr(Q(POLARITY), rxpol << 4)
        hit = [ch for ch in pol_of if c[ch][1] and c[ch][0] >= RECEIVING * c[ch][1]]
        res.line(f"    QSFP lane {n}'s TX inverted: garbled at {', '.join(peer.NAMES[ch] for ch in hit) or 'neither SFP'}")
        if len(hit) == 1:
            ku2z[n] = hit[0]
            if zrx[hit[0]]:
                res.line(f"    {peer.NAMES[hit[0]]} receives QSFP lane {n} inverted (its RX polarity is set)")
        elif hit:
            res.fail(f"inverting QSFP lane {n}'s TX garbled {' and '.join(peer.NAMES[c] for c in hit)}")
    return ku2z


def _measure(q: qsfp.Qsfp, peer: ZynqPeer, res: Result, z2ku: dict, ku2z: dict, seconds: float, userw: int,
             gbps: str):
    q.clear()
    peer.clear()
    time.sleep(seconds)
    ls = q.counts()
    zc = peer.counts()
    res.line(f"  -- {seconds:.0f} s of PRBS-31 at {gbps} Gb/s --")
    for lane, ch in sorted(ku2z.items()):
        e, y = zc[ch]
        bits = y * peer.WORD_BITS
        rel, ber = qsfp.ber_bound(e, bits)
        res.line(f"    QSFP lane {lane} -> {peer.NAMES[ch]}: {e} word errors in {bits:.3e} bits  {rel} {ber:.2e}")
        if e or not y:
            res.fail(f"QSFP lane {lane} -> {peer.NAMES[ch]}: {e} word errors in {y} words")
    for ch, lane in sorted(z2ku.items()):
        n = ls[lane]
        bits = n["lockcyc"] * userw
        rel, ber = qsfp.ber_bound(n["drp"], bits)
        res.line(f"    {peer.NAMES[ch]} -> QSFP lane {lane}: {n['drp']} bit errors ({n['errcyc']} error cycles, "
                 f"lost lock {n['lost']}x) in {bits:.3e} bits  {rel} {ber:.2e}")
        if n["drp"] or n["errcyc"] or n["lost"] or not bits:
            res.fail(f"{peer.NAMES[ch]} -> QSFP lane {lane}: {n['drp']} bit errors, lost lock {n['lost']}x")


def _judge(res: Result, peer, z2ku: dict, ku2z: dict) -> list[int]:
    tested = []
    for ch in (0, 1):
        name = peer.NAMES[ch]
        tx_lane = z2ku.get(ch)
        rx_lane = next((lane for lane, c in ku2z.items() if c == ch), None)
        if tx_lane is None and rx_lane is None:
            res.line(f"  {name}: nothing either way (no leg plugged in?)")
        elif rx_lane is None:
            res.fail(f"{name}: {name} -> QSFP lane {tx_lane} works, but no QSFP lane reaches {name}")
        elif tx_lane is None:
            res.fail(f"{name}: QSFP lane {rx_lane} -> {name} works, but {name} reaches no QSFP lane")
        elif tx_lane != rx_lane:
            res.fail(f"{name} receives QSFP lane {rx_lane} but transmits into QSFP lane {tx_lane}")
        else:
            res.line(f"  {name} <-> QSFP lane {rx_lane}")
            tested.append(rx_lane)
    return sorted(tested)


def run_qsfp_peer(br: Bridge, res: Result, peer: ZynqPeer, seconds: float = 10.0, lock_timeout: float = 5.0):
    q = qsfp.Qsfp(br)
    rate, userw, coupling = br.read(Q(RATE), 3)
    res.line(f"  XCKU5P built for {rate / 1e6:.5f} Gb/s per lane, receivers {'DC' if coupling & 1 else 'AC'}-coupled")
    if rate not in peer.RATE_CODE:
        res.skip(f"the loaded bitstream runs its lanes at {rate / 1e6:.5f} Gb/s, and the {peer.LABEL}'s exerciser "
                 "runs at 3.125, 6.25 or 10.3125: load one built for one of those (pl/board/build.sh synth 10)")
        return
    gbps = f"{rate / 1e6:g}"
    cap = peer.max_seconds(rate)
    if seconds > cap:
        res.line(f"  the {peer.LABEL}'s counters saturate at this rate: measuring for {cap:.0f} s")
        seconds = cap
    try:
        peer.check()
        peer.set_rate(peer.RATE_CODE[rate])
        peer.configure()
    except PeerError as e:
        res.fail(str(e))
        return
    res.line(f"  {peer.LABEL}: {peer.DESCRIPTION} at {gbps} Gb/s, PRBS-31 both ways on "
             f"{peer.NAMES[0]} and {peer.NAMES[1]}")

    st = q.status()
    if not (st & 1 and st >> 1 & 1):
        br.wr(Q(CTRL), R_ALL)
        st = q.wait(lambda s: s & 1 and s >> 1 & 1, 2.0)
    if not st & 1:
        res.skip("the XCKU5P's TX side never finished reset (QPLL not locked: no 156.25 MHz reference?)")
        return
    br.wr(Q(PRBS), PRBS31 << 4 | PRBS31)
    br.wr(Q(LOOPBACK), qsfp.LB_NORMAL)
    try:
        z2ku, rxpol = _into_ku(q, peer, res, lock_timeout)
        ku2z = _into_zynq(q, peer, res, rxpol)
        if not z2ku and not ku2z:
            res.fail("nothing crossed the breakout in either direction: are the QSFP end and an SFP leg seated?")
            return
        # _into_zynq's configure restarts the far end's transmitters (a 138K
        # Pro PMA reset). The QSFP checkers ride through it, but their next
        # count window opens with a few error cycles however long it waits;
        # a fresh RX reset leaves them clean.
        _ku_rx_reset(q, rxpol, lock_timeout)
        _measure(q, peer, res, z2ku, ku2z, seconds, userw, gbps)
        tested = _judge(res, peer, z2ku, ku2z)
        untested = [n for n in range(qsfp.NLANES) if n not in tested]
        if tested and untested:
            res.line(f"  lanes {', '.join(map(str, untested))} not tested: move the SFP legs to cover them")
        res.summary = (f"QSFP lanes {', '.join(map(str, tested))} error-free both ways through the breakout "
                       f"({seconds:.0f} s, PRBS-31, {gbps} Gb/s)")
    except PeerError as e:
        res.fail(str(e))
    finally:
        br.wr(Q(POLARITY), 0)
        br.wr(Q(CTRL), R_RX_DP)
        try:
            peer.configure()
        except PeerError:
            pass


def run_qsfp_peer_rates(br: Bridge, res: Result, peer: ZynqPeer, rates=(0, 1, 2), seconds: float = 10.0):
    """run_qsfp_peer at each RATE_SEL code in ``rates`` on a multi-rate build,
    then back at 10.3125 Gb/s; the summary gives each rate's verdict."""
    verdicts = []
    for code in rates:
        gbps = qsfp.RATE_GBPS[code]
        res.line(f"==== {gbps} Gb/s ====")
        f0, s0 = len(res.failures), len(res.skips)
        try:
            qsfp.set_rate(br, code)
        except qsfp.RateError as e:
            res.fail(f"the rate change to {gbps} Gb/s failed: {e}")
        else:
            run_qsfp_peer(br, res, peer, seconds=seconds)
        for i in range(f0, len(res.failures)):
            res.failures[i] = f"{gbps} Gb/s: {res.failures[i]}"
        verdicts.append((gbps, FAIL if len(res.failures) > f0 else SKIP if len(res.skips) > s0 else PASS))
    if rates and rates[-1] != 2:
        try:
            qsfp.set_rate(br, 2)
        except qsfp.RateError as e:
            res.fail(f"returning to 10.3125 Gb/s failed: {e}")
    summary = ", ".join(f"{g} Gb/s {v}" for g, v in verdicts)
    res.line(f"  by rate: {summary}")
    res.summary = summary
