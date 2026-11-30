#!/bin/sh
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
#
# Verible lint and format check over every tracked .sv file: the board RTL,
# the benches, the behavioral models and the primitive stubs. Rules come from
# .rules.verible_lint, file-scoped waivers from .verible_lint.waive, and the
# formatter profile from .verible.format.
#
#   pl/sim/lint.sh          lint, then verify formatting (writes nothing)
#   pl/sim/lint.sh --fix    reformat in place, then lint
#
# Exits 2 when Verible is not found; the commit hook reports that and skips.
set -eu
# The repository root, two levels above this script. git rev-parse is not
# used: inside a hook in a linked worktree GIT_DIR is set, and
# --show-toplevel then answers with the current directory.
top=$(cd "$(dirname "$0")/../.." && pwd)
cd "$top"
_build="${RETROSIM_BUILD:-$top/../retrosim-build}"
[ -f "$_build/hooks/gate-env.sh" ] && . "$_build/hooks/gate-env.sh"
unset _build
if ! command -v verible-verilog-lint >/dev/null 2>&1 ||
   ! command -v verible-verilog-format >/dev/null 2>&1; then
    echo "lint.sh: Verible not found (set VERIBLE_ROOT or verible_root" \
         "in retrosim-build/toolchain.local.ninja)" >&2
    exit 2
fi
files=$(git ls-files '*.sv')
if [ "${1:-}" = "--fix" ]; then
    # shellcheck disable=SC2086
    verible-verilog-format --flagfile=.verible.format --inplace $files
fi
# shellcheck disable=SC2086
verible-verilog-lint --rules_config=.rules.verible_lint \
    --waiver_files=.verible_lint.waive $files
if [ "${1:-}" != "--fix" ]; then
    # shellcheck disable=SC2086
    verible-verilog-format --flagfile=.verible.format --inplace --verify $files
fi
echo "lint.sh: Verible lint and format PASS ($(echo "$files" | wc -l | tr -d ' ') files)"
