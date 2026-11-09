# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The RK-ZYNQ7100 board's SFP transceivers as a far end for the QSFP lanes.

That board (the sibling repository hh-rk-zynq7100-dev) runs Linux, and its
full design has a GTX PRBS exerciser on its two SFP+ cages: gtx_prbs.v,
register block 3 at 0x8010_0100, the registers its pl/tools/gtxtest.sh
drives. This module drives the same registers over ssh with ``devmem``,
batching each step's reads and writes into one shell script.

Per channel (0 = SFP1, 1 = SFP2): CTRL [2:0] loopback, [6:4] TX PRBS and
[10:8] RX PRBS (4 = PRBS-31), [12] TX and [13] RX polarity; PULSE [0] inject
one TX bit error, [1] clear the counters; STAT [4:0] all ones when the
channel is up; ERRS erroneous 40-bit words and CYCS user clocks (the line
rate / 40), both saturating after 2^32 of them (16.7 s at 10.3125 Gb/s).
RATE 0 is 3.125 Gb/s and 1 is 6.25 Gb/s, from each channel's CPLL; 2 is
10.3125 Gb/s, from the quad's QPLL.
"""

from __future__ import annotations

import subprocess
import time

# Every script starts with this: an AXI access to an unconfigured PL hangs
# the Zynq outright, so nothing touches the registers unless the PL is up.
GUARD = ('[ "$(cat /sys/class/fpga_manager/fpga0/state)" = operating ] || '
         '{ echo "the Zynq\'s PL is not operating" >&2; exit 3; }')

ID = 0x4758_0003
CTRL, PULSE, STAT, ERRS, CYCS = (0x08, 0x1C), (0x0C, 0x20), (0x10, 0x24), (0x14, 0x28), (0x18, 0x2C)
RESET, RATE, RATE_STAT = 0x04, 0x30, 0x34
RATE_CODE = {3_125_000: 0, 6_250_000: 1, 10_312_500: 2}   # line rate in kb/s -> RATE
PRBS31 = 4
WORD_BITS = 40
NAMES = ("SFP1", "SFP2")


def max_seconds(rate_kbps: int) -> float:
    """A measurement window that stays clear of the 32-bit counters' saturation."""
    return int(0.95 * 2**32 * WORD_BITS / (rate_kbps * 1000))


class PeerError(RuntimeError):
    """The Zynq could not be reached, or its exerciser is not what we expect."""


def ssh_runner(host: str, key: str | None = None, timeout: float = 30.0):
    """A function that runs a shell script on ``host`` over ssh and returns
    its standard output."""
    cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
    if key:
        cmd += ["-i", key]
    cmd.append(host)

    def run(script: str) -> str:
        # Bytes, not text: text mode on Windows would send the script with CRLF
        # line endings, which the remote shell rejects.
        try:
            p = subprocess.run(cmd + ["sh -s"], input=script.encode(), capture_output=True, timeout=timeout)
        except (OSError, subprocess.TimeoutExpired) as e:
            raise PeerError(f"ssh {host}: {e}") from e
        out, err = p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")
        if p.returncode:
            raise PeerError(f"ssh {host}: {(err or out).strip() or f'exit {p.returncode}'}")
        return out

    return run


class ZynqPeer:
    LABEL = "Zynq"
    DESCRIPTION = "GTX exerciser"
    WORD_BITS = WORD_BITS
    NAMES = NAMES
    RATE_CODE = RATE_CODE

    def __init__(self, run, regbase: int = 0x8010_0000):
        self.run = run
        self.base = regbase + 0x100
        self.rxpol = [0, 0]
        self.txpol = [0, 0]

    def max_seconds(self, rate_kbps: int) -> float:
        return max_seconds(rate_kbps)

    def _ctrl(self, c: int) -> int:
        return PRBS31 << 4 | PRBS31 << 8 | self.txpol[c] << 12 | self.rxpol[c] << 13

    def _do(self, ops) -> list[int]:
        """Run ("r", off) and ("w", off, value) in order; return the reads."""
        lines = [GUARD]
        for op in ops:
            addr = f"0x{self.base + op[1]:08x}"
            lines.append(f"devmem {addr} 32" if op[0] == "r" else f"devmem {addr} 32 0x{op[2]:x}")
        out = self.run("\n".join(lines) + "\n").split()
        want = sum(op[0] == "r" for op in ops)
        if len(out) != want:
            raise PeerError(f"expected {want} register values from the Zynq, got {out!r}")
        return [int(v, 16) for v in out]

    def rd(self, *offs) -> list[int]:
        return self._do([("r", o) for o in offs])

    def wr(self, *pairs):
        self._do([("w", o, v) for o, v in pairs])

    def check(self):
        ident, = self.rd(0x00)
        if ident != ID:
            raise PeerError(f"the Zynq's exerciser ID reads {ident:#010x}, not {ID:#010x}: "
                            "load hh-rk-zynq7100-dev's full design")

    def set_rate(self, code: int, timeout: float = 5.0):
        """Both channels to RATE ``code``, unless they are there already."""
        def there(st):
            # [1:0] busy, [5:4] failed, [8] QPLL locked (needed at 10.3125 only),
            # [17:16] and [21:20] the rates in effect
            return (not st & 0x33 and (code != 2 or st & 0x100) and st >> 16 & 3 == code
                    and st >> 20 & 3 == code)

        st, = self.rd(RATE_STAT)
        if there(st):
            return
        self.wr((RATE, code | code << 4))
        deadline = time.monotonic() + timeout
        while True:
            st, = self.rd(RATE_STAT)
            if not st & 3:
                break
            if time.monotonic() > deadline:
                raise PeerError(f"the Zynq's rate sequence did not finish: RATE_STAT {st:#010x}")
            time.sleep(0.1)
        if not there(st):
            raise PeerError(f"the Zynq did not reach RATE {code}: RATE_STAT {st:#010x}")

    def configure(self, rxpol=(0, 0), txpol=(0, 0), timeout: float = 5.0):
        """PRBS-31 both ways on both channels, no loopback, the given
        polarities; then reset the receivers and wait for both to come up."""
        self.rxpol, self.txpol = list(rxpol), list(txpol)
        self.wr(*[(CTRL[c], self._ctrl(c)) for c in (0, 1)], (RESET, 0xA))
        time.sleep(0.1)
        self.wr((RESET, 0x0))
        deadline = time.monotonic() + timeout
        while True:
            s = self.rd(*STAT)
            if all(v & 0x1F == 0x1F for v in s):
                return
            if time.monotonic() > deadline:
                raise PeerError(f"the Zynq's receivers did not come up: STAT {s[0]:#x} {s[1]:#x}")
            time.sleep(0.1)

    def set_txpol(self, ch: int, inverted: int):
        """Invert one channel's TX, or put it back, without resetting anything."""
        self.txpol[ch] = inverted
        self.wr((CTRL[ch], self._ctrl(ch)))

    def clear(self):
        self.wr((PULSE[0], 2), (PULSE[1], 2))
        time.sleep(0.1)                     # the counts cross clock domains every 4096 user clocks

    def counts(self) -> list[tuple[int, int]]:
        """(erroneous words, user clocks) per channel."""
        e0, y0, e1, y1 = self.rd(ERRS[0], CYCS[0], ERRS[1], CYCS[1])
        return [(e0, y0), (e1, y1)]

    def inject(self, ch: int):
        self.wr((PULSE[ch], 1))
