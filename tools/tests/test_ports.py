# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Finding the board's CP2105 among the serial ports, as pyserial lists them
on Windows and on Linux."""

import unittest
from types import SimpleNamespace

from ku5p import ports


def info(device, vid=0x10C4, pid=0xEA70, serial="01660305", description="", location=None, interface=None):
    return SimpleNamespace(device=device, vid=vid, pid=pid, serial_number=serial, description=description,
                           location=location, interface=interface)


# What Windows reports: the driver names each port; only one carries a location.
WINDOWS = [
    info("COM20", vid=0x1A86, pid=0x7523, serial="", description="USB-SERIAL CH340 (COM20)"),
    info("COM13", description="Silicon Labs Dual CP210x USB to UART Bridge: Enhanced COM Port (COM13)"),
    info("COM11", description="Silicon Labs Dual CP210x USB to UART Bridge: Standard COM Port (COM11)",
         location="1-3.4.2:x.1"),
]
# What Linux reports: one description for both; the interface number decides
# (interface 0 is the Enhanced port, interface 1 the Standard port).
LINUX = [
    info("/dev/ttyUSB1", description="CP2105 Dual USB to UART Bridge Controller", location="1-3:1.1"),
    info("/dev/ttyUSB0", description="CP2105 Dual USB to UART Bridge Controller", location="1-3:1.0"),
    info("/dev/ttyACM0", vid=0x0403, pid=0x6010, serial="X", description="FT2232"),
]


class FindPorts(unittest.TestCase):
    def test_windows(self):
        self.assertEqual(ports.find(WINDOWS), ("COM11", "COM13"))

    def test_linux(self):
        self.assertEqual(ports.find(LINUX), ("/dev/ttyUSB1", "/dev/ttyUSB0"))

    def test_none(self):
        with self.assertRaisesRegex(ports.PortError, "no CP2105"):
            ports.find(WINDOWS[:1])

    def test_two_boards(self):
        other = [info("COM30", serial="99", description="x: Standard COM Port"),
                 info("COM31", serial="99", description="x: Enhanced COM Port")]
        with self.assertRaisesRegex(ports.PortError, "2 CP2105s.*01660305.*99"):
            ports.find(WINDOWS + other)

    def test_one_port_unclassified(self):
        # a CP2105 whose ports cannot be told apart is not guessed at
        odd = [info("COM40", description="CP2105"), info("COM41", description="CP2105")]
        with self.assertRaisesRegex(ports.PortError, "cannot tell"):
            ports.find(odd)

    def test_partner(self):
        self.assertEqual(ports.partner("COM11", WINDOWS), "COM13")
        self.assertEqual(ports.partner("COM13", WINDOWS), "COM11")
        self.assertEqual(ports.partner("/dev/ttyUSB1", LINUX), "/dev/ttyUSB0")
        self.assertIsNone(ports.partner("COM20", WINDOWS))


if __name__ == "__main__":
    unittest.main()
