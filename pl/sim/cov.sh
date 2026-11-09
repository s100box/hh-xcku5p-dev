#!/bin/sh
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Consumer manifests and verdict policy are declared in suite.json.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
py=$(command -v python3 || command -v python)
exec "$py" "$here/../../../retrosim-build/tools/bench_suite.py" "$here/suite.json" "${1:-}" --mode coverage --output "${KU5P_COV:-${TMPDIR:-/tmp}/ku5p-cov}"
