# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The UART register bridge of ku5p_board, from the host side.

Protocol (pl/board/SPEC.md): host sends ``A5 CMD A23..A0 N [data]``, the
board answers ``5A STATUS [data]``. ``N`` is the word count minus one, data
is big-endian 32-bit words. STATUS bit 0 = a word timed out on the bus
(the slave never answered, the decoder gave up and returned 0xDEADBEEF),
bit 1 = unknown command.
"""

from __future__ import annotations

import struct
import time

SYNC_TX = 0xA5
SYNC_RX = 0x5A
CMD_PING, CMD_RD, CMD_WR, CMD_RDF, CMD_WRF = 0, 1, 2, 3, 4
ST_TIMEOUT, ST_BADCMD = 0x01, 0x02
DESIGN_ID = 0x4B553550  # "KU5P"
BAUD = 921_600


class BridgeError(IOError):
    """The board did not answer, or answered something other than a reply."""


class BusTimeout(BridgeError):
    """A word timed out on the register bus (STATUS bit 0)."""

    def __init__(self, msg, data=None):
        super().__init__(msg)
        self.data = data


class Bridge:
    """A register bridge on one serial port.

    ``port`` is anything with pyserial's ``write``/``read``/``reset_input_buffer``
    (the unit tests pass a fake). ``strict`` makes a bus timeout an exception;
    otherwise it is recorded in ``last_status`` and the data (0xDEADBEEF words)
    is returned.
    """

    def __init__(self, port, strict: bool = True, read_retries: int = 2):
        self.port = port
        self.strict = strict
        self.last_status = 0
        self.read_retries = read_retries
        self.retries = 0  # incrementing reads re-sent after a short reply

    @classmethod
    def open(cls, name: str, baud: int = BAUD, timeout: float = 1.0, strict: bool = True):
        """Open ``name``, through the serbridge holding it when one does."""
        # bridgeport needs pyserial; imported here so the tests need not have it.
        from . import bridgeport

        return cls(bridgeport.open_port(name, baud, timeout=timeout), strict=strict)

    def close(self):
        self.port.close()

    # ---- framing -----------------------------------------------------------
    def _read_exact(self, n: int) -> bytes:
        buf = b""
        deadline = time.monotonic() + max(1.0, n * 11 / BAUD * 4)
        while len(buf) < n:
            chunk = self.port.read(n - len(buf))
            if chunk:
                buf += chunk
            elif time.monotonic() > deadline:
                raise BridgeError(f"short reply: {len(buf)} of {n} bytes")
        return buf

    def _command(self, cmd: int, addr: int, nwords: int, payload: bytes = b"", rwords: int = 0):
        if not 1 <= nwords <= 256:
            raise ValueError("1 to 256 words per command")
        if addr & 3 or not 0 <= addr < (1 << 24):
            raise ValueError(f"bad address {addr:#x}")
        hdr = bytes([SYNC_TX, cmd, (addr >> 16) & 0xFF, (addr >> 8) & 0xFF, addr & 0xFF, nwords - 1])
        self.port.write(hdr + payload)
        head = self._read_exact(2)
        if head[0] != SYNC_RX:
            raise BridgeError(f"bad reply sync {head[0]:#04x}")
        status = head[1]
        self.last_status = status
        if status & ST_BADCMD:
            raise BridgeError(f"board refused command {cmd:#x}")
        data = self._read_exact(4 * rwords) if rwords else b""
        words = list(struct.unpack(f">{rwords}I", data)) if rwords else []
        if status & ST_TIMEOUT and self.strict:
            raise BusTimeout(f"bus timeout at {addr:#08x}", words)
        return words

    def resync(self):
        """Wait out a half-received frame (the board abandons it after 20 ms)."""
        time.sleep(0.05)
        self.port.reset_input_buffer()

    # ---- operations ----------------------------------------------------------
    def ping(self) -> int:
        return self._command(CMD_PING, 0, 1, rwords=1)[0]

    def read(self, addr: int, count: int = 1, fixed: bool = False, idempotent: bool | None = None):
        """Read ``count`` words. An incrementing read whose reply arrives
        short is waited out and sent again (up to ``read_retries`` times):
        with both CP2105 ports streaming, the Standard port can drop a few
        bytes of a long reply, and no flow control is wired to hold the FPGA
        off. A FIFO read (``fixed``) pops data, so it is retried only when
        the caller says it is ``idempotent`` (a fixed read of an ordinary
        register is)."""
        if idempotent is None:
            idempotent = not fixed
        out = []
        while count:
            n = min(count, 256)
            for attempt in range(self.read_retries if idempotent else 0, -1, -1):
                try:
                    out += self._command(CMD_RDF if fixed else CMD_RD, addr, n, rwords=n)
                    break
                except BusTimeout:
                    raise
                except BridgeError:
                    if attempt == 0:
                        raise
                    self.retries += 1
                    self.resync()
            if not fixed:
                addr += 4 * n
            count -= n
        return out

    def write(self, addr: int, words, fixed: bool = False):
        words = list(words)
        while words:
            chunk, words = words[:256], words[256:]
            self._command(CMD_WRF if fixed else CMD_WR, addr, len(chunk),
                          struct.pack(f">{len(chunk)}I", *chunk))
            if not fixed:
                addr += 4 * len(chunk)

    def rd(self, addr: int) -> int:
        return self.read(addr, 1)[0]

    def wr(self, addr: int, value: int):
        self.write(addr, [value & 0xFFFFFFFF])

    def poll(self, addr: int, mask: int, want: int, timeout: float = 1.0) -> int:
        """Read ``addr`` until ``value & mask == want``; return the value."""
        deadline = time.monotonic() + timeout
        while True:
            v = self.rd(addr)
            if v & mask == want:
                return v
            if time.monotonic() > deadline:
                raise BridgeError(f"poll {addr:#08x}: {v:#010x} & {mask:#x} != {want:#x}")
