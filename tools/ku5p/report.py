# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Test results: a report printed as it goes, and one verdict at the end.

Every subcommand builds a ``Result``. ``fail`` and ``skip`` record why; the
verdict is FAIL if anything failed, else SKIP if something was absent, else
PASS. The last line printed is ``<name>: <VERDICT>`` plus a one-line summary,
and the process exit code is 0 / 1 / 2 for PASS / FAIL / SKIP.
"""

from __future__ import annotations

import sys

PASS, FAIL, SKIP = "PASS", "FAIL", "SKIP"
EXIT_CODE = {PASS: 0, FAIL: 1, SKIP: 2}


class Result:
    def __init__(self, name: str, out=None, quiet: bool = False):
        self.name = name
        self.out = out if out is not None else sys.stdout
        self.quiet = quiet
        self.failures: list[str] = []
        self.skips: list[str] = []
        self.summary = ""

    # ---- report ---------------------------------------------------------------
    def line(self, text: str = ""):
        if not self.quiet:
            print(text, file=self.out, flush=True)

    def fail(self, why: str):
        self.failures.append(why)
        self.line(f"  FAIL: {why}")

    def skip(self, why: str):
        self.skips.append(why)
        self.line(f"  SKIP: {why}")

    def check(self, ok: bool, why: str) -> bool:
        """Fail with ``why`` unless ``ok``; return ``ok``."""
        if not ok:
            self.fail(why)
        return ok

    # ---- verdict --------------------------------------------------------------
    @property
    def verdict(self) -> str:
        if self.failures:
            return FAIL
        if self.skips:
            return SKIP
        return PASS

    @property
    def one_line(self) -> str:
        if self.failures:
            return self.failures[0] + (f" (+{len(self.failures) - 1} more)" if len(self.failures) > 1 else "")
        if self.skips:
            return self.skips[0]
        return self.summary

    def finish(self) -> int:
        """Print the verdict line; return the exit code."""
        tail = f" -- {self.one_line}" if self.one_line else ""
        print(f"{self.name}: {self.verdict}{tail}", file=self.out, flush=True)
        return EXIT_CODE[self.verdict]


def combine(parts: list[str]) -> str:
    """Verdict of several sub-runs: any FAIL fails, else any PASS passes."""
    if FAIL in parts:
        return FAIL
    if PASS in parts:
        return PASS
    return SKIP


def hexdump(data: bytes, base: int = 0, collapse: bool = True) -> list[str]:
    """Classic 16-bytes-per-line dump; runs of identical lines become ``*``
    (so a blank 32 KB EEPROM is three lines, not two thousand)."""
    out = []
    prev = None
    starred = False
    for off in range(0, len(data), 16):
        row = data[off:off + 16]
        if collapse and row == prev and off + 16 < len(data):
            if not starred:
                out.append("*")
                starred = True
            continue
        starred = False
        prev = row
        hexs = " ".join(f"{b:02x}" for b in row)
        hexs = hexs[:23] + " " + hexs[23:] if len(row) > 8 else hexs
        text = "".join(chr(b) if 32 <= b < 127 else "." for b in row)
        out.append(f"{base + off:08x}  {hexs:<48}  |{text}|")
    return out


def bits_list(value: int, names: dict[int, str]) -> str:
    """``value``'s set bits by name, e.g. 'CALIB UI_CLK_OK'; '-' if none."""
    got = [name for bit, name in sorted(names.items()) if value >> bit & 1]
    return " ".join(got) if got else "-"
