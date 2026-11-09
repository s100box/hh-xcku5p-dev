# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Statistical eye scan of the QSFP lanes, with the GTYs' own eye-scan
hardware over the DRP (UG578, "RX Margin Analysis").

The eye-scan sampler runs beside the data sampler at an offset in phase
(ES_HORZ_OFFSET) and voltage (RX_EYESCAN_VS_*), and counts the bits where the
two disagree. Where they never disagree the eye is open. The scan shows
whether a data eye exists at all, and how wide and tall it is -- the thing a
PRBS checker that will not lock cannot say.

The Wizard leaves the scan circuit off (ES_EYE_SCAN_EN and ES_ERRDET_EN
FALSE), so ``enable`` turns it on and resets the receivers, as UG578
requires. The scan compares at the PMA's internal width, half the user width
here (32 bits at 3.125-10.3125 Gb/s, 64 at 25.78125), left-justified in
Sdata: the valid bits are [79:48] or [79:16], and the rest are masked. In DFE
mode (RXLPMEN 0) every point takes two counts, one per threshold sign
(RX_EYESCAN_VS_UT_SIGN).

DRP addresses (UG578 Table C-2): 0x03C ES_CONTROL [15:10], ES_ERRDET_EN [9],
ES_EYE_SCAN_EN [8], ES_PRESCALE [4:0]; 0x044-0x048 and 0x0EC-0x0F0
ES_QUAL_MASK0-9; 0x049-0x04D and 0x0F1-0x0F5 ES_SDATA_MASK0-9; 0x04F
ES_HORZ_OFFSET [15:4]; 0x097 RX_EYESCAN_VS_NEG_DIR [10], _UT_SIGN [9],
_CODE [8:2], _RANGE [1:0]; 0x251 es_error_count, 0x252 es_sample_count,
0x253 es_control_status.
"""

from __future__ import annotations

import time

from . import qsfp
from .bridge import Bridge
from .qsfp import CTRL, DRP_CTRL, DRP_RDATA, DRP_WDATA, R_RX_DP, RATE, RXLPMEN, USERW, Q
from .report import Result

ES_CTRL, ES_HORZ, ES_VS = 0x03C, 0x04F, 0x097
ES_ERR, ES_SAMPLES, ES_STATUS = 0x251, 0x252, 0x253
QUAL_MASK = (*range(0x044, 0x049), *range(0x0EC, 0x0F1))
SDATA_MASK = (*range(0x049, 0x04E), *range(0x0F1, 0x0F6))
MV_PER_CODE = {0: 1.6, 1: 2.0, 2: 2.4, 3: 3.3}
RXOUT_DIV = {3_125_000: 4, 6_250_000: 2, 10_312_500: 1, 25_781_250: 1}


class EyeScanError(RuntimeError):
    pass


def drp_write(br: Bridge, lane: int, addr: int, value: int, timeout: float = 0.2):
    br.wr(Q(DRP_WDATA), value & 0xFFFF)
    br.wr(Q(DRP_CTRL), (addr & 0x3FF) | (lane & 3) << 12 | 1 << 16)
    deadline = time.monotonic() + timeout
    while not br.rd(Q(DRP_RDATA)) >> 31:
        if time.monotonic() > deadline:
            raise EyeScanError(f"DRP write lane {lane} {addr:#05x} never completed")


def enable(br: Bridge, q: qsfp.Qsfp, lanes, prescale: int, userw: int):
    """Turn the scan circuit on for these lanes, set the masks, and reset the
    receivers so the PMA picks the enable up."""
    # The comparison runs at the internal width (half the user width in every
    # build here), left-justified in Sdata[79:0]; the bits below it hold
    # stale data, and leaving them unmasked makes a lane read as closed or
    # open at random from one RX reset to the next. The previous cycle,
    # [159:80], is always masked for a statistical eye.
    below = 80 - userw // 2
    low = [(1 << max(0, min(16, below - 16 * k))) - 1 for k in range(5)]
    for n in lanes:
        es = q.drp_read(n, ES_CTRL)
        drp_write(br, n, ES_CTRL, (es & ~0xFC1F) | 0x300 | (prescale & 0x1F))
        for a in QUAL_MASK:
            drp_write(br, n, a, 0xFFFF)
        for a, v in zip(SDATA_MASK, low + [0xFFFF] * 5):
            drp_write(br, n, a, v)
    br.wr(Q(CTRL), R_RX_DP)
    time.sleep(0.5)


def out_of_phase(br: Bridge, q: qsfp.Qsfp, lanes) -> list[int]:
    """Lanes whose scan sampler came up on the wrong phase.

    After about half of all RX resets at the 32-bit internal width, a lane's
    scan counts every sample as an error, even at the eye's center, while its
    PRBS checker is locked and error-free; the next reset clears it or not,
    at random. A lane that is PRBS-clean but saturates the center point is
    in that state. A lane not receiving the pattern is left to the scan."""
    q.clear()
    time.sleep(0.1)
    locked = q.status() >> 16 & 0xF
    ls = q.lanes()
    bad = []
    for n in lanes:
        if locked >> n & 1 and ls[n]["lockcyc"] and not ls[n]["errcyc"]:
            e, s = count(br, q, n, 0, 0, 0)
            if e and e >= s:
                bad.append(n)
    return bad


def count(br: Bridge, q: qsfp.Qsfp, lane: int, horz: int, vert: int, ut: int,
          timeout: float = 5.0) -> tuple[int, int]:
    """One accumulation at (horz, vert, ut): (errors, samples)."""
    drp_write(br, lane, ES_HORZ, (horz & 0x7FF) << 4)
    vs = q.drp_read(lane, ES_VS)
    drp_write(br, lane, ES_VS, (vs & 0x3) | (1 if vert < 0 else 0) << 10 | ut << 9 | min(abs(vert), 127) << 2)
    es = q.drp_read(lane, ES_CTRL)
    drp_write(br, lane, ES_CTRL, (es & ~0xFC00) | 1 << 10)         # RUN
    deadline = time.monotonic() + timeout
    while True:
        st = q.drp_read(lane, ES_STATUS)
        if st & 0xF == 0b0101:                                      # END, done
            break
        if time.monotonic() > deadline:
            drp_write(br, lane, ES_CTRL, es & ~0xFC00)
            raise EyeScanError(f"lane {lane}: eye scan never reached END (status {st:#x})")
        time.sleep(0.005)
    errors = q.drp_read(lane, ES_ERR)
    samples = q.drp_read(lane, ES_SAMPLES)
    drp_write(br, lane, ES_CTRL, es & ~0xFC00)                      # back to WAIT
    return errors, samples


def glyph(ber: float | None) -> str:
    if ber is None or ber == 0:
        return " "
    if ber < 1e-6:
        return "."
    if ber < 1e-4:
        return ":"
    if ber < 1e-2:
        return "+"
    return "#"


def run_eyescan(br: Bridge, res: Result, lanes=(0, 1, 2, 3), cols: int = 17, rows: int = 17,
                prescale: int = 3, max_resets: int = 16):
    q = qsfp.Qsfp(br)
    rate, userw = br.read(Q(RATE), 2)
    div = RXOUT_DIV.get(rate, 1)
    lpm = br.rd(Q(RXLPMEN))
    per_sample = 2 ** (1 + prescale) * userw
    span = 32 * div                                   # counts for 0.5 UI
    hs = [round(-span + 2 * span * c / (cols - 1)) for c in range(cols)]
    vs = [round(127 - 254 * r / (rows - 1)) for r in range(rows)]
    summaries = {}

    def scan(n):
        dfe = not lpm >> n & 1
        mv = MV_PER_CODE[q.drp_read(n, ES_VS) & 3]
        res.line(f"  lane {n} at {rate / 1e6:g} Gb/s ({'DFE' if dfe else 'LPM'}; columns -0.5..+0.5 UI, "
                 f"rows +{127 * mv:.0f}..-{127 * mv:.0f} mV; ' ' no errors, . < 1e-6, : < 1e-4, + < 1e-2, # worse)")
        grid = {}
        for v in vs:
            row = ""
            for h in hs:
                ber = 0.0
                for ut in ((0, 1) if dfe else (0,)):
                    e, s = count(br, q, n, h, v, ut)
                    ber += e / max(1, s * per_sample)
                ber /= 2 if dfe else 1
                grid[h, v] = ber
                row += glyph(ber)
            res.line(f"    {v * mv:+5.0f} mV |{row}|")
        center_v = min(vs, key=abs)
        center_h = min(hs, key=abs)
        open_h = [h for h in hs if grid[h, center_v] == 0]
        open_v = [v for v in vs if grid[center_h, v] == 0]
        if grid[center_h, center_v] != 0 or not open_h:
            res.fail(f"lane {n}: no open eye (BER {grid[center_h, center_v]:.1e} at the center)")
            summaries[n] = f"lane {n} closed"
            return
        width = (max(open_h) - min(open_h)) / (2 * span)
        height = (max(open_v) - min(open_v)) * mv
        res.line(f"  lane {n}: eye open {width:.2f} UI wide, {height:.0f} mV high at the center")
        summaries[n] = f"lane {n}: eye open {width:.2f} UI wide, {height:.0f} mV high"

    # Each RX reset puts every lane's scan sampler in or out of phase at
    # random (see out_of_phase), so a lane is scanned after the first reset
    # that leaves it in phase, and only the lanes still waiting ask for another.
    pending = list(lanes)
    try:
        enable(br, q, lanes, prescale, userw)
        for resets in range(max_resets + 1):
            bad = out_of_phase(br, q, pending)
            for n in [n for n in pending if n not in bad]:
                try:
                    scan(n)
                except EyeScanError as e:
                    res.fail(str(e))
                pending.remove(n)
            if not pending:
                break
            if resets == max_resets:
                for n in pending:
                    res.fail(f"lane {n}: the scan sampler stayed out of phase through {max_resets} RX resets "
                             "(PRBS-clean, every sample an error)")
                    summaries[n] = f"lane {n} not scanned"
                break
            res.line(f"  lanes {pending}: scan sampler out of phase (PRBS-clean, center saturated); "
                     f"RX reset {resets + 1}")
            br.wr(Q(CTRL), R_RX_DP)
            time.sleep(0.5)
    except EyeScanError as e:
        res.fail(str(e))
        return
    for n in lanes:                                  # leave the scan stopped
        try:
            es = q.drp_read(n, ES_CTRL)
            drp_write(br, n, ES_CTRL, es & ~0xFC00)
        except (EyeScanError, TimeoutError):
            pass
    res.summary = "; ".join(summaries[n] for n in lanes if n in summaries)
