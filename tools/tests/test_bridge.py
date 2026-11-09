# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""The bridge client against the byte-level fake of the UART bridge."""

import unittest
from unittest import mock

from ku5p import bridge
from ku5p.bridge import Bridge, BridgeError, BusTimeout
from tests.fakeboard import Board, BusTimeout as ModelTimeout, FakeClock, FakeSerial, Regs


class Dead:
    def rd(self, off):
        raise ModelTimeout()

    def wr(self, off, v):
        raise ModelTimeout()


class Fifo:
    def __init__(self):
        self.pushed = []
        self.n = 0

    def rd(self, off):
        self.n += 1
        return self.n

    def wr(self, off, v):
        self.pushed.append(v)


class BridgeTest(unittest.TestCase):
    def setUp(self):
        clock = FakeClock()
        p = mock.patch.object(bridge, "time", clock.time_module())
        p.start()
        self.addCleanup(p.stop)
        self.board = Board(clock)
        self.ram = self.board.map(0x1000, 0x1000, Regs())
        self.fifo = self.board.map(0x2000, 0x10, Fifo())
        self.board.map(0x3000, 0x100, Dead())
        self.port = FakeSerial(self.board)
        self.br = Bridge(self.port)

    def test_ping(self):
        self.assertEqual(self.br.ping(), 0x4B55_3550)

    def test_incrementing_write_read_splits_at_256(self):
        data = list(range(0x100_0000, 0x100_0000 + 300))
        self.br.write(0x1000, data)
        self.assertEqual(self.port.frames, 2)
        self.assertEqual(self.br.read(0x1000, 300), data)
        self.assertEqual(self.port.frames, 4)
        self.assertEqual(self.ram.r[0x4], data[1])

    def test_fixed_address(self):
        self.br.write(0x2000, [5, 6, 7], fixed=True)
        self.assertEqual(self.fifo.pushed, [5, 6, 7])
        self.assertEqual(self.br.read(0x2000, 4, fixed=True), [1, 2, 3, 4])

    def test_big_endian_on_the_wire(self):
        self.br.wr(0x1000, 0x1122_3344)
        self.assertEqual(self.ram.r[0], 0x1122_3344)

    def test_timeout_strict_and_lenient(self):
        with self.assertRaises(BusTimeout) as cm:
            self.br.rd(0x3000)
        self.assertEqual(cm.exception.data, [0xDEAD_BEEF])
        lenient = Bridge(self.port, strict=False)
        self.assertEqual(lenient.rd(0x3000), 0xDEAD_BEEF)
        self.assertEqual(lenient.last_status & 1, 1)
        self.assertTrue(self.board.timeout_sticky)

    def test_unknown_command(self):
        with self.assertRaises(BridgeError):
            self.br._command(0x09, 0, 1)

    def test_garbage_before_sync_is_ignored(self):
        self.port.write(b"\x00\x13\x37")
        self.assertEqual(self.br.ping(), 0x4B55_3550)

    def test_short_reply(self):
        class Mute(FakeSerial):
            def _reply(self, data):
                self.tx += data[:1]
        br = Bridge(Mute(self.board))
        with self.assertRaises(BridgeError):
            br.ping()

    def test_argument_checks(self):
        self.assertRaises(ValueError, self.br.read, 0x1002)
        self.assertRaises(ValueError, self.br._command, 1, 0, 257)


if __name__ == "__main__":
    unittest.main()
