#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Check real top-level housekeeping under a four-state simulator."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class BoardHousekeeping(unittest.TestCase):
    def test_startup_and_counter_boundaries(self):
        sim = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory(prefix="ku5p-housekeeping-") as directory:
            image = Path(directory) / "test.vvp"
            built = subprocess.run([
                "iverilog", "-g2012", "-i", "-s", "ku5p_board_housekeeping_tb",
                "-o", str(image), str(sim.parent / "board/rtl/ku5p_board.sv"),
                str(sim / "ku5p_board_housekeeping_tb.sv"),
            ], capture_output=True, text=True, timeout=30)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            result = subprocess.run(["vvp", str(image)], capture_output=True,
                                    text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("ku5p_board_housekeeping_tb: PASS", result.stdout)


if __name__ == "__main__":
    unittest.main()
