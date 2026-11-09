# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The Tang Mega 138K Pro Dock's SFP+ cages as a far end for the QSFP lanes.

That board runs ``m138_peer`` (the sibling repository mega138kpro-sfp): PRBS-31 on the Gowin
SerDes quad 1, lanes 0 and 1 (the dock's two SFP+ cages), one line rate per
bitstream, registers behind the same UART bridge as the XCKU5P's, at
115200 baud on the dock debugger's channel B. This is the same interface as
``zynqpeer.ZynqPeer``, so ``qsfp_peer`` drives either.

Per lane n: LANE_CFG [8n] RX invert, [8n+1] TX invert, [8n+2] RX bit
reverse, [8n+3] TX bit reverse; counters at 0x40 + 0x20 n: error bits (about
three per line error: the checker predicts each bit from two earlier ones),
words with errors, and 80-bit words checked while locked. A lane that is
not locked when read counts as garbled (every word in error): its counters
stop while it is out of lock, so a clear then shows nothing either way.
"""

from __future__ import annotations

import time

from .bridge import Bridge
from .zynqpeer import PeerError

ID = 0x4D31_3338                    # "M138"
BAUD = 115_200
R_ID, R_RATE, R_CTRL, R_STATUS, R_CFG, R_INJECT = 0x000, 0x004, 0x008, 0x00C, 0x010, 0x014
LANE = 0x040
WORD_BITS = 80
NAMES = ("138K lane 0", "138K lane 1")
RATES = (3_125_000, 6_250_000, 10_312_500)
RATE_CODE = {3_125_000: 0, 6_250_000: 1, 10_312_500: 2}
CODE_RATE = {v: k for k, v in RATE_CODE.items()}


def max_seconds(rate_kbps: int) -> float:
    """The 64-bit word count never saturates; the 32-bit error counts could
    only on a garbage line, which is caught long before."""
    return 3600.0


class M138Peer:
    LABEL = "138K Pro"
    DESCRIPTION = "SerDes PRBS peer"
    WORD_BITS = WORD_BITS
    NAMES = NAMES
    RATE_CODE = RATE_CODE

    def __init__(self, br: Bridge, rev: int = 0):
        self.br = br
        self.rev = rev                  # 1: both reversal bits on both lanes
        self.rxpol = [0, 0]
        self.txpol = [0, 0]
        self.rate = None

    @classmethod
    def open(cls, port: str, rev: int = 0):
        return cls(Bridge.open(port, baud=BAUD), rev=rev)

    def max_seconds(self, rate_kbps: int) -> float:
        return max_seconds(rate_kbps)

    def _cfg(self) -> int:
        v = 0
        for n in (0, 1):
            v |= (self.rxpol[n] | self.txpol[n] << 1 | self.rev << 2 | self.rev << 3) << (8 * n)
        return v

    def check(self):
        try:
            ident, self.rate = self.br.read(R_ID, 2)
        except IOError as e:
            raise PeerError(f"the 138K Pro does not answer on its UART: {e}") from e
        if ident != ID:
            raise PeerError(f"the 138K Pro's design ID reads {ident:#010x}, not {ID:#010x}: "
                            "load mega138kpro-sfp's m138_peer")

    def set_rate(self, code: int, timeout: float = 5.0):
        """The rate is fixed per bitstream: check it is the one wanted."""
        if self.rate is None:
            self.check()
        if RATE_CODE.get(self.rate) != code:
            raise PeerError(f"the 138K Pro's bitstream runs at {self.rate / 1e6:g} Gb/s, not "
                            f"{CODE_RATE[code] / 1e6:g}: load its {CODE_RATE[code] / 1e6:g} Gb/s build "
                            f"(mega138kpro-sfp: fpga/build.sh prog {int(CODE_RATE[code] / 1e6)})")

    def status(self) -> int:
        return self.br.rd(R_STATUS)

    def configure(self, rxpol=(0, 0), txpol=(0, 0), timeout: float = 5.0):
        """The given polarities, a PMA reset, and both lanes' PLLs locked.

        A PMA reset, not a PCS one: a Gowin CDR can settle on the wrong
        frequency (seen at 3.125 Gb/s: 3.47 Gb/s, with its lock flag high),
        and only a PMA reset makes it acquire again; a PCS reset leaves it
        there. One reset, no retries -- a lane that still does not lock is
        reported, not hidden."""
        self.rxpol, self.txpol = list(rxpol), list(txpol)
        self.br.wr(R_CFG, self._cfg())
        self.br.wr(R_CTRL, 0x2)
        time.sleep(0.5)
        deadline = time.monotonic() + timeout
        while True:
            st = self.status()
            if st & 0x1 and st >> 8 & 0x1:
                return
            if time.monotonic() > deadline:
                raise PeerError(f"the 138K Pro's SerDes PLLs are not locked: STATUS {st:#010x} "
                                "(no reference clock? see mega138kpro-sfp's README)")
            time.sleep(0.1)

    def set_txpol(self, ch: int, inverted: int):
        self.txpol[ch] = inverted
        self.br.wr(R_CFG, self._cfg())

    def clear(self):
        self.br.wr(R_CTRL, 0x1)
        time.sleep(0.1)

    def lane(self, n: int) -> dict:
        eb, ew, lo, hi, lost = self.br.read(LANE + 0x20 * n, 5)
        return {"err_bits": eb, "err_words": ew, "words": hi << 32 | lo, "lost": lost}

    def counts(self) -> list[tuple[int, int]]:
        """(erroneous words, words) per lane, a lane out of lock as all errors."""
        st = self.status()
        out = []
        for n in (0, 1):
            c = self.lane(n)
            if not st >> (8 * n + 4) & 1:
                w = max(c["words"], 1)
                out.append((w, w))
            else:
                out.append((c["err_words"], c["words"]))
        return out

    def inject(self, ch: int):
        self.br.wr(R_INJECT, 1 << ch)
