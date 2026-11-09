#!/bin/sh
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Consumer manifests and verdict policy are declared in suite.json.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
py=$(command -v python3 || command -v python)
# This isolated top-level fixture needs Icarus's four-state startup semantics
# and omits unrelated vendor IP, so it stays outside the coverage manifests.
if [ "${1:-}" = "ku5p_board_housekeeping_tb" ]; then
    exec "$py" "$here/test_board_housekeeping.py"
fi
if [ "${1:-}" = "ku5p_mig_reset_tb" ]; then
    exec "$py" "$here/test_mig_reset.py"
fi
"$py" "$here/../../../retrosim-build/tools/bench_suite.py" "$here/suite.json" "${1:-}"
if [ -z "${1:-}" ]; then
    "$py" "$here/test_board_housekeeping.py"
    exec "$py" "$here/test_mig_reset.py"
fi
