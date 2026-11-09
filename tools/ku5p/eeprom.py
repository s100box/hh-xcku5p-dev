# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""I2C bus scan, EEPROM dumps and the EEPROM write test.

Board facts (user guide section 17): U4 BL24C02 at 0x50 on PL_I2C (WP not
connected); U16 BL24C256 at 0x50 on the EEPROM bus, WP pulled HIGH (write
protected); U25 BL24C256 at 0x51 on the same bus, WP not connected (measured;
the schematic reading gives 0x57). Each BL24C256 also answers at 0x58/0x59,
its identification page, which this tool only ever reads. The FMC bus has a
card's EEPROM at 0x50 when a card is fitted (GA0/GA1 grounded).
"""

from __future__ import annotations

import os
import time

from .bridge import Bridge
from .i2c import BUSES, I2C, PARTS, U4, U16, U25, Eeprom, EepromPart, I2CError
from .report import Result, hexdump

EXPECTED = {"pl": {0x50: "U4 BL24C02"},
            "ee": {0x50: "U16 BL24C256 (WP)", 0x51: "U25 BL24C256",
                   0x58: "U16 identification page", 0x59: "U25 identification page"},
            "fmc": {}}


def scan_all(br: Bridge, res: Result) -> dict[str, list[int]]:
    found = {}
    for key, (base, name) in BUSES.items():
        bus = I2C(br, base)
        bus.reset()
        ok, how = bus.health()
        if not ok:
            found[key] = []
            res.line(f"  {name:<24} {how}")
            if key == "fmc":
                res.line("  " + " " * 24 + " (no FMC card fitted: expected)")
            else:
                res.fail(f"{name}: {how}")
            continue
        try:
            acks = bus.scan()
        except I2CError as e:
            found[key] = []
            res.fail(f"{name}: scan failed: {e}")
            continue
        found[key] = acks
        labels = [f"{a:#04x}" + (f" {EXPECTED[key][a]}" if a in EXPECTED[key] else "") for a in acks]
        res.line(f"  {name:<24} " + (", ".join(labels) if labels else "no device answers"))
        for a, what in EXPECTED[key].items():
            res.check(a in acks, f"{name}: {what} does not answer at {a:#04x}")
        if key == "fmc" and acks:
            res.line("  " + " " * 24 + " an FMC card is fitted (its EEPROM is at 0x50)")
    return found


def dump_part(br: Bridge, part: EepromPart) -> bytes:
    bus = I2C(br, BUSES[part.bus][0])
    return Eeprom(bus, part).read(0, part.size)


def save(dirname: str, part: EepromPart, data: bytes) -> str:
    os.makedirs(dirname, exist_ok=True)
    path = os.path.join(dirname, f"{part.ref}_{part.part}_{part.addr7:02x}.bin")
    with open(path, "wb") as f:
        f.write(data)
    return path


def run_eeprom(br: Bridge, res: Result, save_dir: str | None = None, show: bool = True):
    res.line("  I2C scan, addresses 0x08-0x77 (address-only writes; nothing is stored):")
    found = scan_all(br, res)
    dumps = {}
    for part in PARTS:
        if part.addr7 not in found.get(part.bus, []):
            continue
        t0 = time.monotonic()
        data = dump_part(br, part)
        dumps[part.ref] = data
        blank = data.count(0xFF) == len(data)
        res.line(f"  {part.label}: {len(data)} bytes in {time.monotonic() - t0:.1f} s"
                 + (" -- blank (all 0xFF)" if blank else ""))
        if show:
            for ln in hexdump(data):
                res.line("    " + ln)
        if save_dir:
            res.line(f"    saved {save(save_dir, part, data)}")
    res.summary = "; ".join(f"{k}: " + (",".join(f"{a:#04x}" for a in v) or "-") for k, v in found.items())
    return dumps


def backup_dir() -> str:
    return time.strftime("ku5p-eeprom-backup-%Y%m%d-%H%M%S")


def _write_verify_restore(br: Bridge, res: Result, part: EepromPart, offset: int, n: int):
    ee = Eeprom(I2C(br, BUSES[part.bus][0]), part)
    orig = ee.read(offset, n)
    pattern = bytes(b ^ 0xFF for b in orig)       # every bit of the region toggles
    res.line(f"  {part.label}: scratch {offset:#06x}..{offset + n - 1:#06x} ({n} bytes)")
    try:
        acked = ee.write(offset, pattern)
        got = ee.read(offset, n)
        ok = got == pattern
        res.line(f"    write inverted pattern: {'verified' if ok else 'MISMATCH'}"
                 + ("" if acked else " (a data byte was NAKed)"))
        if not ok:
            bad = [i for i in range(n) if got[i] != pattern[i]]
            res.fail(f"{part.label}: {len(bad)} bytes did not take the pattern, first at "
                     f"{offset + bad[0]:#06x} (wrote {pattern[bad[0]]:#04x}, read {got[bad[0]]:#04x})")
    finally:
        ee.write(offset, orig)
        back = ee.read(offset, n)
        res.line(f"    restore original bytes: {'verified' if back == orig else 'MISMATCH'}")
        res.check(back == orig, f"{part.label}: the restore did not verify -- the saved dump has the original")


def _wp_check(br: Bridge, res: Result, part: EepromPart, offset: int):
    ee = Eeprom(I2C(br, BUSES[part.bus][0]), part)
    orig = ee.read(offset, 1)[0]
    trial = orig ^ 0xFF
    res.line(f"  {part.label}: one-byte write of {trial:#04x} at {offset:#06x} (holds {orig:#04x})")
    acked = ee.write(offset, bytes([trial]))
    now = ee.read(offset, 1)[0]
    if now == orig:
        res.line(f"    unchanged ({now:#04x}), data byte {'ACKed' if acked else 'NAKed'}: write-protected")
        return
    ee.write(offset, bytes([orig]))
    back = ee.read(offset, 1)[0]
    res.line(f"    CHANGED to {now:#04x}; restored, reads {back:#04x}")
    res.fail(f"{part.label}: WP not effective (the byte changed; restore "
             f"{'verified' if back == orig else 'FAILED -- see the saved dump'})")


def run_write_test(br: Bridge, res: Result, save_dir: str | None = None, wp_check: bool = True):
    save_dir = save_dir or backup_dir()
    res.line(f"  saving full dumps to {save_dir}/ before anything is written")
    for part in PARTS:
        data = dump_part(br, part)
        res.line(f"    {save(save_dir, part, data)}")
    _write_verify_restore(br, res, U25, U25.size - U25.page, U25.page)
    _write_verify_restore(br, res, U4, U4.size - U4.page, U4.page)
    if wp_check:
        _wp_check(br, res, U16, U16.size - 1)
    else:
        res.line("  U16: write-protection probe not run (`all` never writes U16)")
    res.summary = (f"U25 and U4 last page written/verified/restored"
                   + ("; U16 protected" if wp_check else "") + f"; backup in {save_dir}")
