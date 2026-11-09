#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Verify the MIG bus model discards all pending work on reset."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class MigReset(unittest.TestCase):
    def test_reset_discards_commands_data_and_replies(self):
        sim = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory(prefix="ku5p-mig-reset-") as directory:
            image = Path(directory) / "test.vvp"
            built = subprocess.run([
                "iverilog", "-g2012", "-s", "ku5p_mig_reset_tb", "-o", str(image),
                str(sim / "models/mig_ui_bfm.sv"), str(sim / "ku5p_mig_reset_tb.sv"),
            ], capture_output=True, text=True, timeout=30)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            result = subprocess.run(["vvp", str(image)], capture_output=True,
                                    text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("ku5p_mig_reset_tb: PASS", result.stdout)


if __name__ == "__main__":
    unittest.main()
