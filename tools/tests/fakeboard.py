# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""A fake ku5p_board for the unit tests.

``FakeSerial`` speaks the UART bridge protocol byte by byte (SPEC.md) against
a ``Board``, a register map of peripheral models. The models follow each
RTL module's header, and the device models behind them (24Cxx EEPROMs, the
MS5607/MS5611 barometer, the DS18B20, the MT25QU, an SD card, a LAN peer)
follow their datasheets -- written here independently of the tool's own code
where the tool computes the same thing (the LAN peer packs its packets by
hand).

Time is a ``FakeClock``: every bridge exchange advances it by the bytes'
time on the wire plus a USB turnaround, and the tool's sleeps advance it
without waiting, so a 10-second QSFP run takes milliseconds.
"""

from __future__ import annotations

import collections
import struct
import threading
import types


# ---- time ---------------------------------------------------------------------------
class FakeClock:
    def __init__(self):
        self.now = 1000.0

    def monotonic(self):
        return self.now

    perf_counter = monotonic

    def sleep(self, dt):
        self.now += max(0.0, dt)

    def time_module(self):
        """A stand-in for the ``time`` module inside the tool's modules."""
        import time as real
        return types.SimpleNamespace(monotonic=self.monotonic, perf_counter=self.perf_counter,
                                     sleep=self.sleep, strftime=real.strftime, time=lambda: self.now)


class BusTimeout(Exception):
    """Raised by a model to make the decoder time the access out."""


# ---- bus + bridge ----------------------------------------------------------------------
class Board:
    def __init__(self, clock: FakeClock):
        self.clock = clock
        self.windows = []            # (base, size, model)
        self.timeout_sticky = False
        self.unmapped_sticky = False
        self.log = []                # (op, addr, value) of every bus access
        self.lock = threading.Lock()  # ku5p_bus_arb: one whole command at a time

    def map(self, base: int, size: int, model):
        self.windows.append((base, size, model))
        return model

    def _find(self, addr):
        for base, size, m in self.windows:
            if base <= addr < base + size:
                return m, addr - base
        return None, 0

    def read(self, addr):
        m, off = self._find(addr)
        if m is None:
            self.unmapped_sticky = True
            return 0, False
        try:
            v = m.rd(off) & 0xFFFF_FFFF
        except BusTimeout:
            self.timeout_sticky = True
            return 0xDEAD_BEEF, True
        self.log.append(("r", addr, v))
        return v, False

    def write(self, addr, value):
        self.log.append(("w", addr, value))
        m, off = self._find(addr)
        if m is None:
            self.unmapped_sticky = True
            return False
        try:
            m.wr(off, value)
        except BusTimeout:
            self.timeout_sticky = True
            return True
        return False

    def writes_to(self, lo, hi):
        return [(a, v) for op, a, v in self.log if op == "w" and lo <= a < hi]


class FakeSerial:
    """pyserial's write/read/reset_input_buffer/close on the bridge protocol."""
    BYTE_S = 10 / 921_600
    TURNAROUND_S = 0.0005

    def __init__(self, board: Board, design_id: int = 0x4B55_3550):
        self.board = board
        self.id = design_id
        self.rx = bytearray()        # host -> board, not yet a whole frame
        self.tx = bytearray()        # board -> host
        self.frames = 0

    def write(self, data: bytes):
        self.rx += data
        self.board.clock.sleep(len(data) * self.BYTE_S)
        self._process()
        return len(data)

    def read(self, n: int) -> bytes:
        if not self.tx:              # pyserial blocks for its timeout before giving up
            self.board.clock.sleep(0.1)
        out, self.tx = bytes(self.tx[:n]), self.tx[n:]
        return out

    def reset_input_buffer(self):
        self.tx.clear()

    def close(self):
        pass

    def _reply(self, data: bytes):
        self.tx += data
        self.board.clock.sleep(len(data) * self.BYTE_S + self.TURNAROUND_S)

    def _process(self):
        while True:
            i = self.rx.find(0xA5)
            if i < 0:
                self.rx.clear()
                return
            del self.rx[:i]
            if len(self.rx) < 6:
                return
            cmd, a2, a1, a0, n = self.rx[1:6]
            addr = (a2 << 16 | a1 << 8 | a0) & ~3
            nw = n + 1
            need = 6 + (4 * nw if cmd in (2, 4) else 0)
            if len(self.rx) < need:
                return
            payload = bytes(self.rx[6:need])
            del self.rx[:need]
            self.frames += 1
            self._execute(cmd, addr, nw, payload)

    def _execute(self, cmd, addr, nw, payload):
        b = self.board
        if cmd == 0:
            self._reply(bytes([0x5A, 0]) + self.id.to_bytes(4, "big"))
            return
        if cmd not in (1, 2, 3, 4):
            self._reply(bytes([0x5A, 0x02]))
            return
        to = False
        data = b""
        with b.lock:
            to, data = self._words(cmd, addr, nw, payload)
        self._reply(bytes([0x5A, 1 if to else 0]) + data)

    def _words(self, cmd, addr, nw, payload):
        b = self.board
        to = False
        data = b""
        for k in range(nw):
            a = (addr + (4 * k if cmd in (1, 2) else 0)) & 0xFF_FFFC
            if cmd in (1, 3):
                v, t = b.read(a)
                data += v.to_bytes(4, "big")
            else:
                t = b.write(a, int.from_bytes(payload[4 * k:4 * k + 4], "big"))
            to |= t
        return to, data


# ---- register-file helper ------------------------------------------------------------
class Regs:
    """Plain RW registers; subclasses override rd/wr for the special ones."""

    def __init__(self, **init):
        self.r = collections.defaultdict(int, init)

    def rd(self, off):
        return self.r[off]

    def wr(self, off, v):
        self.r[off] = v


# ---- system ---------------------------------------------------------------------------
class SysModel:
    def __init__(self, board, usr_access=0, status_in=0x0B):
        self.board = board
        self.usr = usr_access
        self.status_in = status_in
        self.scratch = 0
        self.misc_in = 0

    def rd(self, off):
        c = self.board.clock.now - 1000.0
        return {0x00: 0x4B55_3550, 0x04: 0x0001_0000, 0x08: self.usr, 0x0C: self.scratch,
                0x10: int(c * 1000), 0x14: self.status_in | self.board.timeout_sticky << 16
                | self.board.unmapped_sticky << 17, 0x18: self.misc_in << 16,
                0x1C: int(c * 100e6) & 0xFFFF_FFFF}.get(off, 0)

    def wr(self, off, v):
        if off == 0x0C:
            self.scratch = v
        elif off == 0x14:
            if v >> 16 & 1:
                self.board.timeout_sticky = False
            if v >> 17 & 1:
                self.board.unmapped_sticky = False


class GpioModel:
    def __init__(self):
        self.led_out, self.led_mode = 0, 1
        self.keys = 0
        self.dip = 0b0101
        self.counts = [0, 0, 0, 0]
        self.pressed = 0
        self.pmod_out = self.pmod_oe = 0
        self.pmod_float = 0x00FF_00FF          # what undriven pins read
        self.jumpers = {}                      # driven bit -> bit that follows it
        self.misc_in = 0b0_1111                 # HPD 0, AA13/Y13/W14 1, PERST# 1
        self.misc_out = 0
        self.wrong_key = None                  # the operator presses this one instead, once
        self.todo = None                       # [kind, n, polls left]: what the operator is about to do

    def prompt(self, kind: str, n: int, polls: int = 3):
        """The operator saw a prompt; they act ``polls`` register reads later."""
        self.todo = [kind, n, polls]

    def _operator(self):
        if self.todo is None:
            return
        self.todo[2] -= 1
        if self.todo[2] > 0:
            return
        kind, n, _ = self.todo
        self.todo = None
        if kind == "press":
            if self.wrong_key is not None:
                n, self.wrong_key = self.wrong_key, None
            self.counts[n] += 1
            self.pressed |= 1 << n
        else:
            self.dip ^= 1 << n

    def pmod_in(self):
        v = (self.pmod_float & ~self.pmod_oe) | (self.pmod_out & self.pmod_oe)
        for a, b in self.jumpers.items():
            if self.pmod_oe >> a & 1:
                v = v & ~(1 << b) | (self.pmod_out >> a & 1) << b
        return v

    def rd(self, off):
        if off in (0x08, 0x10):
            self._operator()
        if off == 0x08:
            k = self.keys
            return k | self.dip << 4 | k << 8 | self.dip << 12
        if off == 0x0C:
            p, self.pressed = self.pressed, 0
            return p
        if off == 0x10:
            return sum(c << 8 * i for i, c in enumerate(self.counts))
        return {0x00: self.led_out, 0x04: self.led_mode, 0x14: self.pmod_out, 0x18: self.pmod_oe,
                0x1C: self.pmod_in(), 0x20: self.misc_in, 0x24: self.misc_out}.get(off, 0)

    def wr(self, off, v):
        if off == 0x00:
            self.led_out = v & 0xFF
        elif off == 0x04:
            self.led_mode = v & 1
        elif off == 0x10:
            self.counts = [0 if v >> 8 * i & 0xFF else c for i, c in enumerate(self.counts)]
        elif off == 0x14:
            self.pmod_out = v
        elif off == 0x18:
            self.pmod_oe = v
        elif off == 0x24:
            self.misc_out = v & 0xFFFF


class FreqModel:
    GATE_S = 1.0 + 1 / 256

    def __init__(self, clock, hz: dict[int, int]):
        self.clock = clock
        self.hz = hz                  # channel -> Hz; missing = dead
        self.t0 = clock.now

    def windows(self):
        return int((self.clock.now - self.t0) / self.GATE_S)

    def rd(self, off):
        n = off // 4
        if off < 0x40:
            return self.hz.get(n, 0)
        if off < 0x80:
            return self.windows() if (n - 16) in self.hz else 7
        return {0x80: 100_000_000, 0x84: self.windows()}.get(off, 0)

    def wr(self, off, v):
        pass


class FanBeepModel:
    def __init__(self, clock, fan_full_pps=80, tach=True, follows_pwm=True):
        self.clock = clock
        self.duty, self.force = 255, 0
        self.full = fan_full_pps
        self.tach = tach
        self.follows = follows_pwm
        self.half = self.ms = 0
        self.beep_t0 = 0.0
        self.t0 = clock.now
        self.notes = []

    def line_high(self):
        return not self.force and self.duty > 0

    def pps(self):
        if not self.tach:
            return 0
        if self.force:
            return 0 if self.follows else self.full
        return max(8, self.full * self.duty // 255) if self.follows else self.full

    def rd(self, off):
        now = self.clock.now
        if self.half and self.ms and now >= self.beep_t0 + self.ms / 1000:
            self.half = 0
        left = max(0, int(self.beep_t0 * 1000 + self.ms - now * 1000)) if self.half and self.ms else 0
        return {0x00: self.duty, 0x04: self.force,
                0x08: self.pps() | self.line_high() << 17, 0x0C: int(now - self.t0),
                0x10: self.half, 0x14: self.ms, 0x18: left | (self.half != 0) << 16}.get(off, 0)

    def wr(self, off, v):
        if off == 0x00:
            self.duty = v & 0xFF
        elif off == 0x04:
            self.force = v & 1
        elif off == 0x10:
            self.half = v & 0xFF_FFFF
            self.beep_t0 = self.clock.now
            if self.half:
                self.notes.append(round(100e6 / (2 * self.half), 1))
        elif off == 0x14:
            self.ms = v & 0xFFFF


class SysmonModel:
    def __init__(self, temp=45.0, vccint=0.851, vccaux=1.799, vccbram=0.850):
        def vc(v):
            return int(v * 65536 / 3.0)

        def tc(t):
            return int((t + 280.23087870) * 65536 / 509.3140064)
        self.drp = collections.defaultdict(int)
        for a, v in ((0, tc(temp)), (1, vc(vccint)), (2, vc(vccaux)), (6, vc(vccbram)),
                     (0x20, tc(temp + 3)), (0x21, vc(vccint + 0.004)), (0x22, vc(vccaux + 0.004)),
                     (0x23, vc(vccbram + 0.004)), (0x24, tc(temp - 10)), (0x25, vc(vccint - 0.004)),
                     (0x26, vc(vccaux - 0.004)), (0x27, vc(vccbram - 0.004))):
            self.drp[a] = v

    def rd(self, off):
        return self.drp[off // 4]

    def wr(self, off, v):
        pass


# ---- I2C and 24Cxx EEPROMs ------------------------------------------------------------
class Eeprom24:
    def __init__(self, clock, size, page, addr_bytes, wp=False, fill=None):
        self.clock = clock
        self.size, self.page, self.addr_bytes, self.wp = size, page, addr_bytes, wp
        self.mem = bytearray(fill if fill is not None else bytes((i * 7 + 3) & 0xFF for i in range(size)))
        self.ptr = 0
        self.busy_until = 0.0
        self.writes = 0              # committed page writes

    def busy(self):
        return self.clock.now < self.busy_until

    def commit(self, start, data):
        if self.wp or not data:
            return
        base = start - start % self.page
        for i, b in enumerate(data):
            self.mem[base + (start - base + i) % self.page] = b     # wraps within the page
        self.writes += 1
        self.busy_until = self.clock.now + 0.004


class I2CModel:
    def __init__(self, clock, devices: dict[int, Eeprom24], stuck=False):
        self.clock = clock
        self.dev = devices
        self.stuck = stuck
        self.tear = 0                # nonzero: TIMEOUT reads back off by this (a torn pair)
        self.nak = self.nak_seen = False
        self.rxq = collections.deque()
        self.prescale, self.timeout = 249, 977
        self.phase = None
        self.cur = None
        self.acc = []
        self.wbuf = []
        self.wstart = 0

    def _write(self, b):
        ack = True
        if self.phase == "addr":
            d = self.dev.get(b >> 1)
            if d is None or d.busy():
                ack, self.phase = False, "nak"
            else:
                self.cur = d
                self.phase = "read" if b & 1 else "waddr"
                self.acc = []
        elif self.phase == "waddr":
            self.acc.append(b)
            if len(self.acc) == self.cur.addr_bytes:
                a = int.from_bytes(bytes(self.acc), "big") % self.cur.size
                self.cur.ptr = self.wstart = a
                self.wbuf = []
                self.phase = "data"
        elif self.phase == "data":
            self.wbuf.append(b)
        else:
            ack = False
        self.nak = not ack
        self.nak_seen |= self.nak

    def _read(self):
        if self.phase == "read":
            d = self.cur
            self.rxq.append(d.mem[d.ptr])
            d.ptr = (d.ptr + 1) % d.size
        else:
            self.rxq.append(0xFF)

    def _stop(self):
        if self.phase == "data" and self.wbuf:
            self.cur.commit(self.wstart, self.wbuf)
        self.phase = None
        self.wbuf = []

    def rd(self, off):
        if off == 0x04:
            lines = 0 if self.stuck else 0x300
            return self.nak << 2 | self.nak_seen << 3 | lines | self.stuck << 10
        if off == 0x0C:
            return self.prescale
        if off == 0x10:
            return self.timeout + self.tear
        if off == 0x14:
            return self.rxq.popleft() if self.rxq else 0x8000_0000
        return 0

    def wr(self, off, v):
        if off == 0x00:
            op, b = v & 0xF, v >> 8 & 0xFF
            if self.stuck and op in (1, 3, 4, 5):
                return
            if op == 1:
                self.phase = "addr"
            elif op == 2:
                self._stop()
            elif op == 3:
                self._write(b)
            elif op in (4, 5):
                self._read()
        elif off == 0x04:
            if v >> 16 & 1:
                self.rxq.clear()
            if v >> 3 & 1:
                self.nak_seen = False
        elif off == 0x0C:
            self.prescale = v & 0xFFFF
        elif off == 0x10:
            self.timeout = v & 0xFFFF


# ---- MS5611/MS5607 barometer on SPI -------------------------------------------------------
class Ms5611Model:
    """MS5611/MS5607 on the SPI master. The default D1/D2 are the MS5611
    datasheet's worked example (9085466, 8569150); the caller gives the PROM."""

    def __init__(self, clock, prom: list[int], d1=9085466, d2=8569150):
        self.clock = clock
        self.prom = prom
        self.d1, self.d2 = d1, d2
        self.cs = 0
        self.first = True
        self.out = collections.deque()
        self.adc = 0
        self.conv_done = 0.0
        self.pending = 0

    def rd(self, off):
        if off == 0x08:
            return self.out.popleft() if self.out else 0
        return {0x00: self.cs, 0x10: 24}.get(off, 0)

    def wr(self, off, v):
        if off == 0x00:
            if v & 1 and not self.cs:
                self.first = True
                self.out.clear()
            self.cs = v & 1
        elif off in (0x04, 0x08) and self.cs:
            b = v & 0xFF
            if not self.first:
                return
            self.first = False
            if 0xA0 <= b <= 0xAE:
                w = self.prom[(b - 0xA0) // 2]
                self.out.extend([w >> 8, w & 0xFF])
            elif 0x40 <= b <= 0x48 or 0x50 <= b <= 0x58:
                self.pending = self.d1 if b < 0x50 else self.d2
                self.conv_done = self.clock.now + 0.0091
            elif b == 0x00:
                v = self.pending if self.clock.now >= self.conv_done else 0
                self.pending = 0
                self.out.extend(v.to_bytes(3, "big"))


# ---- DS18B20 on 1-Wire ----------------------------------------------------------------
class Ds18b20Model:
    def __init__(self, clock, rom: bytes, scratch: bytes, present=True):
        self.clock = clock
        self.rom, self.scratch, self.present = rom, scratch, present
        self.presence = False
        self.state = None
        self.out = collections.deque()
        self.rx = collections.deque()
        self.conv_done = 0.0

    def _cmd(self, v):
        op = v & 7
        if op == 1:
            self.presence = self.present
            self.state = "rom" if self.present else None
            self.out.clear()
        elif op == 4:
            b = v >> 8 & 0xFF
            if self.state == "rom":
                if b == 0x33:
                    self.out.extend(self.rom)
                    self.state = "func"
                elif b == 0xCC:
                    self.state = "func"
            elif self.state == "func":
                if b == 0x44:
                    self.conv_done = self.clock.now + 0.2
                elif b == 0xBE:
                    self.out.extend(self.scratch)
        elif op == 5:
            self.rx.append(self.out.popleft() if self.out and self.present else 0xFF)
        elif op == 3:
            self.rx.append(1 if self.clock.now >= self.conv_done else 0)

    def rd(self, off):
        if off == 0x04:
            return self.presence << 1 | 1 << 8
        if off == 0x0C:
            return self.rx.popleft() if self.rx else 0x8000_0000
        return 0

    def wr(self, off, v):
        if off == 0x00:
            self._cmd(v)
        elif off == 0x04 and v >> 16 & 1:
            self.rx.clear()


# ---- configuration flash ---------------------------------------------------------------
ALLOWED = {0x03, 0x0B, 0x13, 0x0C, 0x05, 0x70, 0x9E, 0x9F, 0x5A, 0xB5, 0x85, 0x65, 0xC8, 0x4B, 0xE8,
           0xE2, 0xA7, 0x06, 0x04, 0x50}


class QspiModel:
    def __init__(self, mem: bytes, jedec=bytes([0x20, 0xBB, 0x18]), sfdp: bytes = b""):
        self.mem = mem
        self.jedec = jedec
        self.sfdp = sfdp
        self.cs = 0
        self.bytes_in = []
        self.lock_err = 0
        self.refused_op = 0
        self.refusing = False
        self.opcodes = []

    def _data_out(self):
        op = self.bytes_in[0]
        k = len(self.bytes_in)          # bytes shifted so far, this one included
        if op == 0x9F:
            i = k - 2
            return self.jedec[i] if 0 <= i < len(self.jedec) else 0
        if op == 0x5A:
            i = k - 6                   # opcode, 3 address bytes, 1 dummy
            a = int.from_bytes(bytes(self.bytes_in[1:4]), "big") if k > 4 else 0
            return self.sfdp[a + i] if 0 <= i and a + i < len(self.sfdp) else 0xFF
        if op == 0x03:
            i = k - 5
            a = int.from_bytes(bytes(self.bytes_in[1:4]), "big") if k > 4 else 0
            return self.mem[a + i] if 0 <= i and a + i < len(self.mem) else 0xFF
        if op in (0x05, 0x70):
            return 0x00 if op == 0x05 else 0x80
        return 0xFF

    def _shift(self, b):
        if not self.cs:
            return 0xFF
        self.bytes_in.append(b)
        if len(self.bytes_in) == 1:
            self.opcodes.append(b)
            if b not in ALLOWED:
                self.refusing = True
                self.lock_err = 1
                self.refused_op = b
        if self.refusing:
            return 0xFF
        return self._data_out()

    def rd(self, off):
        if off == 0x08:
            return self._shift(0xFF)
        if off == 0x0C:
            return (self.lock_err << 1 | 1 << 5 | self.refusing << 4 | (self.cs and not self.refusing) << 6
                    | self.refused_op << 16)
        return {0x00: self.cs, 0x10: 3}.get(off, 0)

    def wr(self, off, v):
        if off == 0x00:
            if v & 1 and not self.cs:
                self.bytes_in = []
                self.refusing = False
            self.cs = v & 1
        elif off in (0x04, 0x08):
            self._shift(v & 0xFF)
        elif off == 0x0C and v & 2:
            self.lock_err = 0
        elif off == 0x14:
            raise AssertionError("the tool wrote the flash UNLOCK register")


# ---- DDR4 -----------------------------------------------------------------------------------
class DdrModel:
    def __init__(self, calib=True, error_pattern=None):
        self.calib = calib
        self.mem = {}
        self.sw_addr = 0
        self.sw_ctrl = 0
        self.base = self.len = self.seed = 0
        self.bist = {}
        self.error_pattern = error_pattern
        self.runs = []

    def rd(self, off):
        if off == 0x000:
            return self.calib | 2
        if off == 0x004:
            return 0x0108_1C20
        if off == 0x084:
            v = self.mem.get(self.sw_addr, (self.sw_addr * 2654435761) & 0xFFFF_FFFF)
            if self.sw_ctrl & 1:
                self.sw_addr += 4
            return v
        if 0x020 <= off <= 0x04C:
            return self.bist.get(off, 0)
        return {0x014: self.base, 0x018: self.len, 0x01C: self.seed, 0x080: self.sw_addr,
                0x088: self.sw_ctrl}.get(off, 0)

    def wr(self, off, v):
        if off == 0x010 and v & 1:
            pat = v >> 8 & 7
            beats = self.len // 32
            err = pat == self.error_pattern
            self.runs.append((pat, self.base, self.len))
            self.bist = {0x020: 2 | (4 if err else 0) | 64 | (1 << 16 if err else 0), 0x024: 3 if err else 0,
                         0x028: 0x0012_3450 if err else 0, 0x02C: 0x0012_3450 if err else 0,
                         0x030: 0x0012_3451 if err else 0, 0x034: 0x0104 if err else 0,
                         0x038: 1 if err else 0, 0x03C: beats * 13 // 10, 0x040: beats * 12 // 10,
                         0x044: beats, 0x048: beats, 0x04C: 24}
        elif off == 0x014:
            self.base = v & 0x3FFF_FFE0
        elif off == 0x018:
            self.len = v & ~31
        elif off == 0x01C:
            self.seed = v
        elif off == 0x080:
            self.sw_addr = v & 0x3FFF_FFFC
        elif off == 0x084:
            self.mem[self.sw_addr] = v
            if self.sw_ctrl & 1:
                self.sw_addr += 4
        elif off == 0x088:
            self.sw_ctrl = (self.sw_ctrl & ~0x300 & ~1) | (v & 1)


# ---- micro-SD ---------------------------------------------------------------------------------
class SdModel:
    def __init__(self, cid: int, csd: int, sectors: dict[int, bytes], present=True):
        self.cid, self.csd, self.sectors, self.present = cid, csd, sectors, present
        self.status = 1 << 11
        self.lba = 0
        self.buf = bytes(512)
        self.write_attempted = False
        self.unlock_written = False

    def rd(self, off):
        if off == 0x004:
            return self.status
        if 0x020 <= off < 0x030:
            return self.cid >> 32 * ((off - 0x020) // 4) & 0xFFFF_FFFF
        if 0x030 <= off < 0x040:
            return self.csd >> 32 * ((off - 0x030) // 4) & 0xFFFF_FFFF
        if 0x800 <= off < 0xA00:
            k = (off - 0x800) // 4
            return int.from_bytes(self.buf[4 * k:4 * k + 4], "little")
        return {0x008: self.lba, 0x010: 12_345, 0x014: 0xAAAA, 0x018: 0xC0FF_8000,
                0x040: 0x0000_017F}.get(off, 0)

    def wr(self, off, v):
        if off == 0x000:
            if v & 4:
                self.write_attempted = True
            if v & 1:
                self.status = (0x8 | 0x2 | 1 << 8 | 1 << 12) if self.present else (0x4 | 1 << 4 | 1 << 12)
            elif v & 2:
                self.buf = self.sectors.get(self.lba, bytes(512))
                self.status = 0x8 | 0x2 | 1 << 8 | 2 << 12
        elif off == 0x008:
            self.lba = v
        elif off == 0x00C:
            self.unlock_written = True
        elif 0x800 <= off:
            self.write_attempted = True


# ---- HDMI -----------------------------------------------------------------------------------
class HdmiModel:
    def __init__(self, clock, hpd=True):
        self.clock = clock
        self.ctrl = 3
        self.hpd = hpd
        self.solid, self.inc_l, self.inc_r, self.amp = 0x808080, 0x0555_5555, 0x0800_0000, 0x2000_2000
        self.t0 = clock.now

    def rd(self, off):
        frames = int((self.clock.now - self.t0) * 60) if self.ctrl & 1 else 0
        return {0x00: self.ctrl, 0x04: 1 | self.hpd << 1 | self.hpd << 2 | 8, 0x08: frames,
                0x0C: int(self.hpd), 0x10: self.solid, 0x14: self.inc_l, 0x18: self.inc_r, 0x1C: self.amp,
                0x20: 0x042D_0500}.get(off, 0)

    def wr(self, off, v):
        if off == 0x00:
            self.ctrl = v & 0x8000_0737
        elif off == 0x10:
            self.solid = v & 0xFF_FFFF
        elif off == 0x14:
            self.inc_l = v
        elif off == 0x18:
            self.inc_r = v
        elif off == 0x1C:
            self.amp = v


# ---- QSFP -----------------------------------------------------------------------------------
class QsfpModel:
    """ku5p_qsfp. With no ``cable``, the cage holds a loopback plug (``plug``)
    or nothing; with a ``Cable``, its legs join lanes to a Zynq's SFP cages."""

    KBPS = {0: 3_125_000, 1: 6_250_000, 2: 10_312_500}

    def __init__(self, clock, plug=True, lane_map=(0, 1, 2, 3), noisy_lane=None, rx_dc=False,
                 rate=25_781_250, cable=None, multi=None, rate_fails=None, eyes=None):
        self.clock = clock
        self.rx_dc = rx_dc                    # COUPLING[0]: the bitstream's receivers are DC-coupled
        self.RATE = rate
        self.USERW = 128 if rate > 20_000_000 else 64
        self.multi = rate == 10_312_500 if multi is None else multi   # a MULTI_RATE build
        self.rate_sel = 2
        self.rate_failed, self.rate_why = 0, 0
        self.rate_fails = rate_fails          # a rate change fails with this reason (1..3)
        self.plug = plug
        self.lane_map = lane_map              # TX lane n arrives on RX lane lane_map[n]
        self.noisy = noisy_lane
        self.cable = cable
        if cable:
            cable.ku = self
        self.loopback = 0
        self.prbs = 0x55
        self.pol = 0                          # POLARITY: [3:0] TX, [7:4] RX
        self.sticky = [False] * 4             # RXPRBSLOCKED: once high, high until the RX resets
        self.t_clear = clock.now
        self.err = [0] * 4
        self.drp_err = [0] * 4
        self.drp_rd = 0
        self.drp_done = True
        self.drp_wd = 0
        self.drp_mem = [dict() for _ in range(4)]   # DRP words the tool wrote, per lane
        self.es_resets = 0                          # RX resets seen after eye scan was enabled
        # Eye scan: per lane, the open eye's half-width (in UI) and half-height
        # (in vertical codes), or None for a lane with no eye at all.
        self.eyes = eyes if eyes is not None else [(0.3, 60)] * 4

    def lane_locked(self, n):
        if self.prbs != 0x55:
            return False
        if self.loopback == 2:
            return True
        if self.cable:
            return self.cable.into_ku_clean(n)
        return self.plug

    def locked(self):
        return all(self.lane_locked(n) for n in range(4))

    def _observe(self):
        for n in range(4):
            self.sticky[n] |= self.lane_locked(n)

    def rx_error(self, n):
        """One TX bit error arrived on RX lane n."""
        if self.lane_locked(n):
            self.err[n] += 1
            self.drp_err[n] += 3          # PRBS-31 self-synchronizing checker: 3 bit errors

    @property
    def USERCLK(self):
        return self.RATE * 1000 / self.USERW

    def _counts(self):
        cyc = int((self.clock.now - self.t_clear) * self.USERCLK)
        lock = [cyc if self.sticky[n] else 0 for n in range(4)]
        err = list(self.err)
        drp = list(self.drp_err)
        if self.noisy is not None and self.loopback == 0:
            err[self.noisy] += 2
            drp[self.noisy] += 5
        for n in range(4):
            if self.sticky[n] and not self.lane_locked(n):   # locked once, now garbage: every cycle errs
                err[n] += cyc
                drp[n] += cyc * self.USERW // 2
        return lock, err, drp

    def rd(self, off):
        self._observe()
        lock, err, drp = self._counts()
        if off == 0x004:
            pl = sum(1 << n for n in range(4) if self.sticky[n])
            return 0x1F | 0xF << 8 | 0xF << 12 | pl << 16 | 0xF << 20 | 0xF << 24
        if 0x040 <= off < 0x080:
            n, k = (off - 0x040) // 16, (off - 0x040) % 16
            return {0: err[n], 4: lock[n] & 0xFFFF_FFFF, 8: lock[n] >> 32, 12: 0}[k]
        if off == 0x108:
            return self.drp_done << 31 | self.drp_rd
        if off == 0x03C:
            eff = {v: k for k, v in self.KBPS.items()}.get(self.RATE, 3) if self.multi else 3
            return (self.multi << 8 | 0xC0 | eff << 4 | self.rate_why << 2 | self.rate_failed << 1)
        return {0x008: self.prbs, 0x00C: self.loopback, 0x010: self.pol, 0x02C: self.RATE,
                0x030: self.USERW, 0x034: int(self.rx_dc), 0x038: self.rate_sel}.get(off, 0)

    def wr(self, off, v):
        self._observe()
        _, _, drp = self._counts()
        if off == 0x000 and v & 0x19 or off == 0x008:    # an RX reset or a pattern change
            self.sticky = [False] * 4
        if off == 0x008:
            self.prbs = v & 0xFF
        elif off == 0x00C:
            self.loopback = v & 7
        elif off == 0x010:
            self.pol = v & 0xFF
        elif off == 0x038:
            code = v & 3
            if not self.multi or code == 3:
                self.rate_failed, self.rate_why = 1, 0
            elif self.rate_fails:
                self.rate_failed, self.rate_why = 1, self.rate_fails
            else:
                self.rate_sel = code
                self.RATE = self.KBPS[code]
                self.rate_failed, self.rate_why = 0, 0
                self.sticky = [False] * 4       # the change ends with reset_all
                self.t_clear = self.clock.now
        elif off == 0x014:
            for n in range(4):
                if not v >> n & 1:
                    continue
                if self.cable and self.loopback == 0:
                    self.cable.ku_tx_error(n)
                elif self.plug or self.loopback == 2:
                    self.rx_error(self.lane_map[n])
        elif off == 0x018:
            self.err = [0] * 4
            self.drp_err = [0] * 4
            self.t_clear = self.clock.now
        elif off == 0x104:
            self.drp_wd = v & 0xFFFF
        elif off == 0x000 and v & 0x10:
            if any(m.get(0x03C, 0) & 0x300 == 0x300 for m in self.drp_mem):
                self.es_resets += 1
        elif off == 0x100:
            lane, addr = v >> 12 & 3, v & 0x3FF
            mem = self.drp_mem[lane]
            if v >> 16 & 1:
                mem[addr] = self.drp_wd
                self.drp_rd = self.drp_wd
            else:
                cnt = drp[lane]
                self.drp_rd = {0x25E: cnt & 0xFFFF, 0x25F: cnt >> 16}.get(addr, mem.get(addr, 0))
                if addr in (0x251, 0x252, 0x253):
                    self.drp_rd = self._eyescan(lane, addr)
            self.drp_done = True

    def _eyescan(self, lane, addr):
        """es_error_count / es_sample_count / es_control_status for the
        offsets in the lane's DRP words: no errors inside the lane's eye,
        errors on half the samples outside it (and everywhere with no eye)."""
        mem = self.drp_mem[lane]
        es = mem.get(0x03C, 0)
        running = es >> 10 & 1
        if addr == 0x253:
            return 0b0101 if running else 0b0001        # END (done) or WAIT (done)
        h = mem.get(0x04F, 0) >> 4 & 0x7FF
        h = h - 0x800 if h & 0x400 else h
        vs = mem.get(0x097, 0)
        v = (vs >> 2 & 0x7F) * (-1 if vs >> 10 & 1 else 1)
        div = {3_125_000: 4, 6_250_000: 2}.get(self.RATE, 1)
        ui = abs(h) / (64 * div)                      # 32 * div counts = 0.5 UI
        eye = self.eyes[lane]
        inside = eye is not None and ui < eye[0] and abs(v) < eye[1]
        if addr == 0x252:
            return 0xFFFF if inside else 0x1000
        return 0 if inside else 0xFFFF


class Leg:
    """One leg of a QSFP-to-4xSFP breakout: QSFP lane ``lane`` to Zynq SFP
    channel ``ch``. Each direction can be dead or P/N-swapped, and the leg's
    receive pair can land on another lane (``z_to_ku_lane``, a crossed leg)."""

    def __init__(self, lane, ch, ku_to_z=True, z_to_ku=True, ku_to_z_inv=False, z_to_ku_inv=False,
                 z_to_ku_lane=None, ku_to_z_errors=0):
        self.lane, self.ch = lane, ch
        self.ku_to_z_errors = ku_to_z_errors   # word errors the SFP counts in any window
        self.ku_to_z, self.z_to_ku = ku_to_z, z_to_ku
        self.ku_to_z_inv, self.z_to_ku_inv = ku_to_z_inv, z_to_ku_inv
        self.z_to_ku_lane = lane if z_to_ku_lane is None else z_to_ku_lane


class Cable:
    """A breakout between the XCKU5P's QSFP cage and the Zynq's SFP cages."""

    def __init__(self, *legs):
        self.legs = legs
        self.ku = None
        self.zynq = None

    def into_ku_clean(self, lane):
        for leg in self.legs:
            if leg.z_to_ku and leg.z_to_ku_lane == lane:
                inv = leg.z_to_ku_inv ^ self.zynq.txpol(leg.ch) ^ (self.ku.pol >> (4 + lane) & 1)
                return self.zynq.tx_prbs31(leg.ch) and not inv
        return False

    def into_z_clean(self, ch):
        for leg in self.legs:
            if leg.ku_to_z and leg.ch == ch:
                ku = self.ku
                inv = leg.ku_to_z_inv ^ (ku.pol >> leg.lane & 1) ^ self.zynq.rxpol(ch)
                return ku.prbs == 0x55 and ku.loopback == 0 and not inv
        return False

    def noise(self, ch):
        return sum(leg.ku_to_z_errors for leg in self.legs if leg.ch == ch)

    def ku_tx_error(self, lane):
        for leg in self.legs:
            if leg.lane == lane and leg.ku_to_z:
                self.zynq.rx_error(leg.ch)

    def z_tx_error(self, ch):
        for leg in self.legs:
            if leg.ch == ch and leg.z_to_ku:
                self.ku.rx_error(leg.z_to_ku_lane)


class ZynqGtxModel:
    """The RK-ZYNQ7100 design's GTX exerciser (gtx_prbs.v, register block 3 at
    0x80100100), as ``devmem`` sees it."""

    BASE = 0x8010_0100
    CTRL, PULSE, STAT, ERRS, CYCS = (0x08, 0x1C), (0x0C, 0x20), (0x10, 0x24), (0x14, 0x28), (0x18, 0x2C)

    def __init__(self, clock, cable=None, rate=0, operating=True):
        self.clock = clock
        self.cable = cable
        if cable:
            cable.zynq = self
        self.operating = operating
        self.rate = rate                      # both channels' rate in effect: 0, 1, 2
        self.ctrl = [0x440, 0x440]            # PRBS-31 both ways, no loopback
        self.reset = 0
        self.err = [0, 0]
        self.t_clear = [clock.now, clock.now]

    def same_rate(self):
        """Both ends at one line rate, or neither checker can lock."""
        return self.cable is not None and self.cable.ku is not None and             {3_125_000: 0, 6_250_000: 1, 10_312_500: 2}.get(self.cable.ku.RATE) == self.rate

    def tx_prbs31(self, ch):
        return self.ctrl[ch] >> 4 & 7 == 4 and self.same_rate()

    def txpol(self, ch):
        return self.ctrl[ch] >> 12 & 1

    def rxpol(self, ch):
        return self.ctrl[ch] >> 13 & 1

    def up(self, ch):
        return not self.reset >> (2 * ch + 1) & 1

    def clean(self, ch):
        return (self.up(ch) and self.ctrl[ch] >> 8 & 7 == 4 and self.same_rate()
                and self.cable.into_z_clean(ch))

    def rx_error(self, ch):
        if self.clean(ch):
            self.err[ch] += 2                 # one bit error: a burst of two 40-bit words

    def _cycles(self, ch):
        if not self.up(ch):
            return 0
        userclk = {0: 3.125e9, 1: 6.25e9, 2: 10.3125e9}[self.rate] / 40
        return min(int((self.clock.now - self.t_clear[ch]) * userclk), 0xFFFF_FFFF)

    def rd(self, off):
        if off == 0x00:
            return 0x4758_0003
        if off == 0x04:
            return self.reset
        for ch in (0, 1):
            if off == self.CTRL[ch]:
                return self.ctrl[ch]
            if off == self.STAT[ch]:
                return 0x1F if self.up(ch) else 0x01
            if off == self.CYCS[ch]:
                return self._cycles(ch)
            if off == self.ERRS[ch]:
                garbage = self.cable.noise(ch) if self.clean(ch) else self._cycles(ch)
                return min(self.err[ch] + garbage, 0xFFFF_FFFF)
        if off == 0x30:
            return self.rate | self.rate << 4
        if off == 0x34:
            return self.rate << 16 | self.rate << 20 | (0x100 if self.rate == 2 else 0)
        return 0

    def wr(self, off, v):
        if off == 0x04:
            self.reset = v & 0xF
            if not v:
                self.t_clear = [self.clock.now] * 2
        elif off == 0x30:
            self.rate = v & 3
        for ch in (0, 1):
            if off == self.CTRL[ch]:
                self.ctrl[ch] = v
            elif off == self.PULSE[ch]:
                if v & 1 and self.cable:
                    self.cable.z_tx_error(ch)
                if v & 2:
                    self.err[ch] = 0
                    self.t_clear[ch] = self.clock.now


class M138Model:
    """mega138kpro-sfp's m138_peer as its UART bridge sees it: two SerDes
    lanes at one fixed rate. It takes the Zynq's place in a Cable (the same
    txpol/rxpol/tx_prbs31/rx_error), so ``ch`` is the 138K lane. ``msb_first``
    makes the SerDes send and take bit 79 first: a lane is then clean only
    with both of its reversal bits set."""

    def __init__(self, clock, cable=None, rate_kbps=10_312_500, msb_first=False, pll_lock=True):
        self.clock = clock
        self.cable = cable
        if cable:
            cable.zynq = self
        self.rate_kbps = rate_kbps
        self.msb_first = msb_first
        self.pll_lock = pll_lock
        self.cfg = 0
        self.err = [0, 0]
        self.t_clear = [clock.now, clock.now]
        self.resets = 0

    def same_rate(self):
        return self.cable is not None and self.cable.ku is not None and self.cable.ku.RATE == self.rate_kbps

    def _c(self, ch):
        return self.cfg >> (8 * ch) & 0x1F

    def txpol(self, ch):
        return self._c(ch) >> 1 & 1

    def rxpol(self, ch):
        return self._c(ch) & 1

    def tx_prbs31(self, ch):
        return self.same_rate() and not self._c(ch) >> 4 & 1 and (self._c(ch) >> 3 & 1) == self.msb_first

    def clean(self, ch):
        return (self.pll_lock and self.same_rate() and (self._c(ch) >> 2 & 1) == self.msb_first
                and self.cable.into_z_clean(ch))

    def rx_error(self, ch):
        if self.clean(ch):
            self.err[ch] += 1

    def _words(self, ch):
        if not self.clean(ch):
            return 0
        return int((self.clock.now - self.t_clear[ch]) * self.rate_kbps * 1000 / 80)

    def rd(self, off):
        if off == 0x000:
            return 0x4D31_3338
        if off == 0x004:
            return self.rate_kbps
        if off == 0x00C:
            v = 0
            for ch in (0, 1):
                b = (0xF if self.pll_lock else 0) | (self.clean(ch) << 4) | (0x20 if self.pll_lock else 0)
                v |= b << (8 * ch)
            return v
        if off == 0x010:
            return self.cfg
        for ch in (0, 1):
            base = 0x40 + 0x20 * ch
            if not self.clean(ch):
                continue
            noise = self.cable.noise(ch)
            if off == base:
                return 3 * (self.err[ch] + noise)
            if off == base + 4:
                return self.err[ch] + noise
            if off == base + 8:
                return self._words(ch) & 0xFFFF_FFFF
            if off == base + 0xC:
                return self._words(ch) >> 32
        return 0

    def wr(self, off, v):
        if off == 0x008:
            if v & 1:
                self.err = [0, 0]
                self.t_clear = [self.clock.now] * 2
            if v & 0xE:
                self.resets += 1
                self.last_reset = v & 0xE
        elif off == 0x010:
            self.cfg = v & 0x1F1F
        elif off == 0x014 and self.cable:
            for ch in (0, 1):
                if v >> ch & 1:
                    self.cable.z_tx_error(ch)


class DirectLink:
    """Direct SFP DAC cables between the Zynq's cages and the 138K Pro's:
    ``pairs`` maps a Zynq channel to a 138K lane, both ways. Each model sees
    the link through its own view, in the place of a Cable (the far side's
    rate as ``ku.RATE``, into_z_clean, noise, z_tx_error)."""

    def __init__(self, clock, pairs=((0, 0), (1, 1)), z_rate=1, m_rate_kbps=6_250_000,
                 z_to_m_inv=(), m_to_z_inv=(), z_to_m_errors=None, m_to_z_errors=None, dead=()):
        self.pairs = dict(pairs)                 # zynq ch -> m138 lane
        self.back = {n: c for c, n in self.pairs.items()}
        self.z_to_m_inv, self.m_to_z_inv = set(z_to_m_inv), set(m_to_z_inv)
        self.z_to_m_errors = dict(z_to_m_errors or {})   # zynq ch -> line errors per window
        self.m_to_z_errors = dict(m_to_z_errors or {})   # m138 lane -> word errors per window
        self.dead = set(dead)                    # ("z", ch) or ("m", lane): that TX reaches nothing
        link = self

        class ZView:
            ku = None
            zynq = None

            def into_z_clean(self, ch):
                n = link.back.get(ch)
                if n is None or ("m", n) in link.dead:
                    return False
                inv = (n in link.m_to_z_inv) ^ link.m.txpol(n) ^ link.z.rxpol(ch)
                return link.m.tx_prbs31(n) and not inv

            def noise(self, ch):
                n = link.back.get(ch)
                return link.m_to_z_errors.get(n, 0)

            def z_tx_error(self, ch):
                if ch in link.pairs:
                    link.m.rx_error(link.pairs[ch])

        class MView:
            ku = None
            zynq = None

            def into_z_clean(self, n):
                c = link.back.get(n)
                if c is None or ("z", c) in link.dead:
                    return False
                inv = (c in link.z_to_m_inv) ^ link.z.txpol(c) ^ link.m.rxpol(n)
                return link.z.tx_prbs31(c) and not inv

            def noise(self, n):
                return link.z_to_m_errors.get(link.back.get(n), 0)

            def z_tx_error(self, n):
                if n in link.back:
                    link.z.rx_error(link.back[n])

        class _Rate:
            def __init__(self, get):
                self._get = get

            @property
            def RATE(self):
                return self._get()

        self.zview, self.mview = ZView(), MView()
        self.z = ZynqGtxModel(clock, self.zview, rate=z_rate)
        self.m = M138Model(clock, self.mview, rate_kbps=m_rate_kbps)
        # each side sees the other's rate as the "ku" rate of its cable
        self.zview.ku = _Rate(lambda: self.m.rate_kbps)
        self.mview.ku = _Rate(lambda: {0: 3_125_000, 1: 6_250_000, 2: 10_312_500}[self.z.rate])


def m138_bridge(model: M138Model):
    """A Bridge to the model through the bridge protocol."""
    from ku5p.bridge import Bridge
    board = Board(model.clock)
    board.map(0, 0x1000, model)
    return Bridge(FakeSerial(board, design_id=0x4D31_3338))


class FakeSsh:
    """Runs the shell scripts ``ku5p.zynqpeer`` sends, against a ZynqGtxModel:
    ``devmem`` reads and writes, and the PL-state guard."""

    def __init__(self, zynq: ZynqGtxModel, clock: FakeClock):
        self.zynq, self.clock = zynq, clock
        self.scripts = []

    def __call__(self, script: str) -> str:
        from ku5p import zynqpeer
        self.scripts.append(script)
        self.clock.sleep(0.3)                 # an ssh round trip
        out = []
        for line in script.strip().splitlines():
            f = line.split()
            if line == zynqpeer.GUARD:
                if not self.zynq.operating:
                    raise zynqpeer.PeerError("the Zynq's PL is not operating")
            elif f[0] == "devmem" and f[2] == "32":
                off = int(f[1], 16) - self.zynq.BASE
                if len(f) == 4:
                    self.zynq.wr(off, int(f[3], 16))
                else:
                    out.append(f"0x{self.zynq.rd(off):08X}")
            else:
                raise ValueError(f"FakeSsh: cannot run {line!r}")
        return "\n".join(out) + "\n"


# ---- Ethernet and a LAN peer ------------------------------------------------------------------
def _csum(data: bytes) -> int:
    if len(data) % 2:
        data += b"\0"
    s = 0
    for i in range(0, len(data), 2):
        s += data[i] << 8 | data[i + 1]
    s = (s & 0xFFFF) + (s >> 16)
    s = (s & 0xFFFF) + (s >> 16)
    return ~s & 0xFFFF


def _ip(src, dst, proto, payload):
    h = bytearray(struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(payload), 7, 0, 64, proto, 0) + src + dst)
    h[10:12] = _csum(bytes(h)).to_bytes(2, "big")
    return bytes(h) + payload


class LanPeer:
    """A router (ARP, DHCP server) and a host that answers ping, packed by hand."""
    ROUTER_MAC = bytes.fromhex("0200000000fe")
    HOST_MAC = bytes.fromhex("02000000aa01")

    def __init__(self):
        self.router = bytes([192, 168, 1, 1])
        self.host = bytes([192, 168, 1, 50])
        self.lease = bytes([192, 168, 1, 77])
        self.sent = []               # frames the board transmitted
        self.dhcp_seen = []

    def udp(self, src, dst, sport, dport, payload):
        ln = 8 + len(payload)
        pseudo = src + dst + bytes([0, 17]) + ln.to_bytes(2, "big")
        hdr = struct.pack(">HHHH", sport, dport, ln, 0)
        c = _csum(pseudo + hdr + payload) or 0xFFFF
        return _ip(src, dst, 17, struct.pack(">HHHH", sport, dport, ln, c) + payload)

    def dhcp_reply(self, req: bytes, mtype: int) -> bytes:
        xid = req[4:8]
        chaddr = req[28:34]
        body = bytes([2, 1, 6, 0]) + xid + b"\0\0\x80\0" + b"\0" * 4 + self.lease + self.router + b"\0" * 4
        body += chaddr + b"\0" * 10 + b"\0" * 192 + bytes([99, 130, 83, 99])
        body += bytes([53, 1, mtype, 54, 4]) + self.router + bytes([51, 4, 0, 0, 0x0E, 0x10])
        body += bytes([1, 4, 255, 255, 255, 0, 3, 4]) + self.router + bytes([6, 8, 8, 8, 8, 8, 1, 1, 1, 1])
        body += bytes([15, 3]) + b"lan" + bytes([255])
        return b"\xff" * 6 + self.ROUTER_MAC + b"\x08\x00" + self.udp(self.router, b"\xff" * 4, 67, 68, body)

    def on_tx(self, frame: bytes) -> list[bytes]:
        self.sent.append(frame)
        dst, src, et = frame[0:6], frame[6:12], frame[12:14]
        if et == b"\x08\x06":
            op, spa, tpa = frame[20:22], frame[28:32], frame[38:42]
            if op == b"\x00\x01" and tpa in (self.router, self.host) and spa != tpa:
                mac = self.ROUTER_MAC if tpa == self.router else self.HOST_MAC
                arp = b"\x00\x01\x08\x00\x06\x04\x00\x02" + mac + tpa + src + spa
                return [src + mac + b"\x08\x06" + arp]
            return []
        if et != b"\x08\x00":
            return []
        ip = frame[14:]
        assert _csum(ip[:20]) == 0, "board sent a bad IPv4 header checksum"
        proto, sip, dip = ip[9], ip[12:16], ip[16:20]
        body = ip[20:struct.unpack(">H", ip[2:4])[0]]
        if proto == 17:
            ln = struct.unpack(">H", body[4:6])[0]
            pseudo = sip + dip + bytes([0, 17]) + ln.to_bytes(2, "big")
            assert _csum(pseudo + body[:ln]) == 0, "board sent a bad UDP checksum"
            if body[2:4] == b"\x00\x43":
                dh = body[8:]
                mtype = dh[dh.index(bytes([53, 1])) + 2]
                self.dhcp_seen.append(mtype)
                if mtype == 1:
                    return [self.dhcp_reply(dh, 2)]
                if mtype == 3:
                    return [self.dhcp_reply(dh, 5)]
            return []
        if proto == 1 and body[0] == 8:
            assert _csum(body) == 0, "board sent a bad ICMP checksum"
            if dip in (self.host, bytes([8, 8, 8, 8])):
                rep = bytearray(body)
                rep[0] = 0
                rep[2:4] = b"\0\0"
                rep[2:4] = _csum(bytes(rep)).to_bytes(2, "big")
                mac = self.HOST_MAC if dip == self.host else self.ROUTER_MAC
                return [src + mac + b"\x08\x00" + _ip(dip, sip, 1, bytes(rep))]
        return []

    def ping_request(self, board_mac, board_ip, seq) -> bytes:
        body = bytearray(struct.pack(">BBHHH", 8, 0, 0, 0x4242, seq) + b"hello ku5p")
        body[2:4] = _csum(bytes(body)).to_bytes(2, "big")
        return board_mac + self.HOST_MAC + b"\x08\x00" + _ip(self.host, board_ip, 1, bytes(body))

    def arp_request(self, board_ip) -> bytes:
        arp = b"\x00\x01\x08\x00\x06\x04\x00\x01" + self.HOST_MAC + self.host + b"\0" * 6 + board_ip
        return b"\xff" * 6 + self.HOST_MAC + b"\x08\x06" + arp


class EthModel:
    """emac_core's byte bus at 0x1_0000 (window) and the wrapper at 0x1_8000."""

    def __init__(self, clock, peer: LanPeer | None = None, link=True, rxclk_khz=125_000):
        self.clock = clock
        self.peer = peer
        self.link = link
        self.rxclk = rxclk_khz
        self.txbuf = bytearray(2048)
        self.txlen = 0
        self.irq = 0
        self.cmd = 0
        self.mac = bytearray(bytes.fromhex("0200005c0504"))
        self.ring = collections.deque()      # (frame, bad)
        self.tx_frames = 0
        self.t0 = clock.now
        self.inject = []                     # frames that arrive later: (time, frame)

    def deliver(self, frame: bytes, bad=False):
        if len(self.ring) < 8:
            self.ring.append((frame + b"\0" * max(0, 60 - len(frame)), bad))

    def _arrivals(self):
        while self.inject and self.inject[0][0] <= self.clock.now:
            self.deliver(self.inject.pop(0)[1])

    def window(self):
        m = self

        class W:
            def rd(self, off):
                n = off // 4
                m._arrivals()
                if n < 0x800:
                    return m.txbuf[n]
                if n < 0x1000:
                    i = n - 0x800
                    f = m.ring[0][0] if m.ring else b""
                    return f[i] if i < len(f) else 0
                r = n - 0x1000
                head = m.ring[0] if m.ring else None
                if r == 0:
                    return (bool(head) | (bool(head and head[1]) << 2) | (m.link and m.rxclk == 125_000) << 4)
                if r == 1:
                    return m.cmd & 0x30
                if r == 4:
                    return len(head[0]) & 0xFF if head else 0
                if r == 5:
                    return len(head[0]) >> 8 if head else 0
                if r == 6:
                    return m.irq
                if 8 <= r <= 0xD:
                    return m.mac[r - 8]
                if r == 0x15:
                    return 4
                if r == 0x17:
                    return len(m.ring)
                return 0

            def wr(self, off, v):
                n = off // 4
                v &= 0xFF
                if n < 0x800:
                    m.txbuf[n] = v
                    return
                r = n - 0x1000
                if r == 1:
                    m.cmd = v
                    if v & 1 and 14 <= m.txlen <= 1522 and m.link:
                        m.tx_frames += 1
                        m.irq |= 2
                        frame = bytes(m.txbuf[:m.txlen])
                        if m.peer:
                            for f in m.peer.on_tx(frame):
                                m.deliver(f)
                    if v & 2 and m.ring:
                        m.ring.popleft()
                elif r == 2:
                    m.txlen = m.txlen & 0xF00 | v
                elif r == 3:
                    m.txlen = m.txlen & 0xFF | (v & 0xF) << 8
                elif r == 6:
                    m.irq &= ~v
                elif 8 <= r <= 0xD:
                    m.mac[r - 8] = v
        return W()

    def wrapper(self):
        m = self

        class R:
            def rd(self, off):
                up = m.link and m.rxclk == 125_000
                st = 1 | (m.rxclk > 1000) << 3 | up << 4 | up << 5 | (m.rxclk > 1000) << 6 | 3 << 8
                bursts = int((m.clock.now - m.t0) * 20) if m.link else 0
                return {0x00: 0x4554_4801, 0x04: 0x18, 0x08: st, 0x0C: m.rxclk, 0x10: 1000,
                        0x20: m.tx_frames, 0x24: bursts, 0x28: bursts}.get(off, 0)

            def wr(self, off, v):
                pass
        return R()


# ---- a whole board -------------------------------------------------------------------------
def standard_board(clock: FakeClock, **opt):
    """Every window with healthy devices. ``opt`` swaps pieces out."""
    from ku5p import baro as ms
    from ku5p import ds18b20 as ow
    from ku5p import sysinfo

    b = Board(clock)
    usr = sysinfo.encode_usr_access(sysinfo.BuildTime(2026, 1, 1, 0, 0, 0))
    m = types.SimpleNamespace()
    m.sys = b.map(0x0000, 0x100, SysModel(b, usr_access=usr))
    m.gpio = b.map(0x0100, 0x100, GpioModel())
    m.freq = b.map(0x0200, 0x100, FreqModel(clock, opt.get("freq_hz", {
        0: 200_000_012, 1: 156_250_020, 8: 201_416_016,
        9: 201_416_016, 10: 201_416_016, 11: 201_416_016, 12: 201_416_016})))
    m.fan = b.map(0x0300, 0x100, opt.get("fan") or FanBeepModel(clock))
    m.sysmon = b.map(0x0400, 0x400, opt.get("sysmon") or SysmonModel())
    m.u4 = Eeprom24(clock, 256, 8, 1)
    m.u16 = Eeprom24(clock, 32768, 64, 2, wp=opt.get("u16_wp", True))
    m.u25 = Eeprom24(clock, 32768, 64, 2, fill=b"\xff" * 32768)
    # Each BL24C256's identification page (device type 1011): read-only here,
    # as the tool must never write one.
    m.u16_id = Eeprom24(clock, 64, 64, 2, wp=True, fill=b"\xff" * 64)
    m.u25_id = Eeprom24(clock, 64, 64, 2, wp=True, fill=b"\xff" * 64)
    m.i2c_pl = b.map(0x0800, 0x40, I2CModel(clock, {0x50: m.u4}))
    m.i2c_ee = b.map(0x0840, 0x40, I2CModel(clock, {0x50: m.u16, 0x51: m.u25, 0x58: m.u16_id, 0x59: m.u25_id}))
    m.i2c_fmc = b.map(0x0880, 0x40, I2CModel(clock, {}, stuck=opt.get("fmc_stuck", True)))
    # The fitted part behaves as an MS5607 (measured), so the fake answers
    # with the MS5607 datasheet's worked example: 1100.02 mbar, 20.00 degC.
    prom = [0x0000, 46372, 43981, 29059, 27842, 31553, 28165, 0x0000]
    prom[7] = ms.crc4(prom)
    m.baro = b.map(0x0900, 0x40, Ms5611Model(clock, prom, d1=6465444, d2=8077636))
    rom7 = bytes([0x28, 0x61, 0x64, 0x12, 0x34, 0x56, 0x00])
    sp8 = bytes([0x78, 0x01, 0x4B, 0x46, 0x7F, 0xFF, 0x08, 0x10])
    m.ow = b.map(0x0A00, 0x40, Ds18b20Model(clock, rom7 + bytes([ow.crc8(rom7)]), sp8 + bytes([ow.crc8(sp8)]),
                                            present=opt.get("ds18b20", True)))
    img = b"\xff" * 16 + bytes.fromhex("000000bb11220044ffffffffffffffffaa99556620000000") + b"\x00" * 216
    sfdp = b"SFDP" + bytes([6, 1, 1, 0xFF, 0x00, 6, 1, 16, 0x30, 0, 0, 0xFF]) + b"\x00" * 48
    m.qspi = b.map(0x0B00, 0x40, QspiModel(img, sfdp=sfdp))
    m.ddr = b.map(0x1000, 0x1000, opt.get("ddr") or DdrModel())
    m.sd = b.map(0x2000, 0x1000, opt.get("sd") or default_sd())
    m.hdmi = b.map(0x3000, 0x1000, HdmiModel(clock))
    m.qsfp = b.map(0x4000, 0x4000, opt.get("qsfp") or QsfpModel(clock))
    m.peer = LanPeer()
    m.eth = EthModel(clock, m.peer, link=opt.get("eth_link", True))
    b.map(0x1_0000, 0x8000, m.eth.window())
    b.map(0x1_8000, 0x100, m.eth.wrapper())
    return b, m


def make_cid(mid=0x03, oid=b"SD", pnm=b"SC64G", prv=0x80, psn=0x1234_5678, year=2026, month=1) -> int:
    v = mid << 120 | int.from_bytes(oid, "big") << 104 | int.from_bytes(pnm, "big") << 64
    v |= prv << 56 | psn << 24 | (year - 2000) << 12 | month << 8
    return v                   # CRC7/end bit read 0 through ku5p_sd


# CSD v2.0 of a SanDisk 8 GB card, as a card sends it.
CSD_V2 = int("400E00325B5900003B377F800A4040AF", 16)


def mbr_entry(boot: bool, ptype: int, start: int, sectors: int) -> bytes:
    return bytes([0x80 if boot else 0, 0, 0, 0, ptype, 0, 0, 0]) + start.to_bytes(4, "little")         + sectors.to_bytes(4, "little")


def default_sd(present=True):
    mbr = bytearray(512)
    mbr[446:462] = mbr_entry(True, 0x0C, 2048, 524288)
    mbr[462:478] = mbr_entry(False, 0x83, 526336, 4194304)
    mbr[510:512] = b"\x55\xaa"
    return SdModel(make_cid(), CSD_V2, {0: bytes(mbr), 5: bytes(range(256)) * 2}, present=present)
