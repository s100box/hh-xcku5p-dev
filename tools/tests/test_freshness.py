# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Programming guard checks, using temporary sources and no FPGA tools."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


GIT_BASH = Path("C:/Program Files/Git/bin/bash.exe")
BASH = str(GIT_BASH) if os.name == "nt" and GIT_BASH.is_file() else shutil.which("bash")
GUARD = Path(__file__).resolve().parents[2] / "pl/board/freshness.sh"


@unittest.skipUnless(BASH, "Bash is required for the programming guard")
class Freshness(unittest.TestCase):
    def test_programming_inputs(self):
        with tempfile.TemporaryDirectory(prefix="ku5p sources ") as temp:
            ws = Path(temp)
            repo = ws / "hh-xcku5p-dev"
            paths = [repo / "pl/board/rtl/top.sv", repo / "pl/board/xdc/pins.xdc",
                     repo / "pl/board/build.tcl", repo / "ip/ddr4.tcl",
                     repo / "xdc/ddr4.xdc", ws / "hh-uart/rtl/uart.sv",
                     ws / "hh-hdmi/rtl/serializer.sv", ws / "hh-emac/rtl/phy/gmii.sv",
                     ws / "hh-sdcard/rtl/include/config.svh"]
            for path in paths:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("// fixture\n", encoding="utf-8")
            artifact = ws / "board.bit"
            artifact.write_bytes(b"fixture")
            stamp = artifact.stat().st_mtime
            env = dict(os.environ)
            env.pop("ALLOW_STALE_BITSTREAM", None)

            def run():
                return subprocess.run(
                    [BASH, "-c", '. "$1"; ku5p_require_fresh "$2" "$3" "$4"',
                     "freshness-test", GUARD.as_posix(), artifact.as_posix(),
                     repo.as_posix(), ws.as_posix()],
                    env=env, capture_output=True, text=True,
                )

            for path in paths:
                os.utime(path, (stamp - 60, stamp - 60))
            self.assertEqual(run().returncode, 0)
            for path in paths:
                with self.subTest(input=path.relative_to(ws)):
                    os.utime(path, (stamp + 60, stamp + 60))
                    result = run()
                    self.assertEqual(result.returncode, 3, result.stderr)
                    self.assertIn("STALE BITSTREAM", result.stderr)
                    os.utime(path, (stamp - 60, stamp - 60))
            os.utime(paths[0], (stamp + 60, stamp + 60))
            env["ALLOW_STALE_BITSTREAM"] = "1"
            self.assertEqual(run().returncode, 0)
            env.pop("ALLOW_STALE_BITSTREAM")
            artifact.unlink()
            self.assertEqual(run().returncode, 1)
