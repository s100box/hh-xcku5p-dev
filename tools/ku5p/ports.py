# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Find the board's CP2105 (USB 10C4:EA70) among the serial ports.

The CP2105 has two ports: the Standard port (interface 1) and the Enhanced
port (interface 0). The tool uses the Standard port by default and the
Enhanced port for both-ports. Windows names each port in its description;
Linux gives both the same description, and the interface number is the last
field of the USB location ("1-3:1.1").
"""

from __future__ import annotations

VID, PID = 0x10C4, 0xEA70


class PortError(RuntimeError):
    """No single CP2105 whose two ports could be told apart."""


def _kind(p) -> str | None:
    text = f"{p.description or ''} {p.interface or ''}"
    if "Standard" in text:
        return "standard"
    if "Enhanced" in text:
        return "enhanced"
    loc = p.location or ""
    if loc.endswith(".1"):
        return "standard"
    if loc.endswith(".0"):
        return "enhanced"
    return None


def _chips(comports) -> dict[str, dict[str, str]]:
    chips: dict[str, dict[str, str]] = {}
    for p in comports:
        if p.vid == VID and p.pid == PID:
            chip = chips.setdefault(p.serial_number or "", {})
            chip[_kind(p) or f"unknown {p.device}"] = p.device
    return chips


def _listed(comports=None):
    if comports is None:
        from serial.tools import list_ports  # pyserial; imported here so the tests need not have it

        comports = list_ports.comports()
    return list(comports)


def find(comports=None) -> tuple[str, str]:
    """The (Standard, Enhanced) ports of the one CP2105 attached."""
    chips = _chips(_listed(comports))
    if not chips:
        raise PortError("no CP2105 (USB 10C4:EA70) found; is the board's USB-C (J6) connected? "
                        "Name the port with --port")
    if len(chips) > 1:
        raise PortError(f"{len(chips)} CP2105s attached (serial numbers {', '.join(sorted(chips))}); "
                        "name the port with --port")
    (serial, chip), = chips.items()
    if "standard" not in chip or "enhanced" not in chip:
        raise PortError(f"cannot tell the CP2105's ports apart ({', '.join(sorted(chip.values()))}); "
                        "name them with --port and --port2")
    return chip["standard"], chip["enhanced"]


def partner(device: str, comports=None) -> str | None:
    """The other port of the CP2105 that ``device`` belongs to, if known."""
    for chip in _chips(_listed(comports)).values():
        if device in chip.values() and "standard" in chip and "enhanced" in chip:
            return chip["enhanced"] if chip["standard"] == device else chip["standard"]
    return None
