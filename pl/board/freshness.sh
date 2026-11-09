#!/usr/bin/env bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Sourced by build.sh. Check all board and shared RTL inputs before programming.

ku5p_require_fresh() {  # <artifact> <repository> <workspace>
  local artifact="$1" repo="$2" ws="$3" newer
  [ -f "$artifact" ] || { echo "missing $artifact -- build it first" >&2; return 1; }
  [ "${ALLOW_STALE_BITSTREAM:-0}" = 1 ] && return 0
  local -a inputs=(
    "$repo/pl/board" "$repo/ip" "$repo/xdc"
    "$ws/hh-uart/rtl" "$ws/hh-hdmi/rtl"
    "$ws/hh-emac/rtl" "$ws/hh-sdcard/rtl"
  )
  # Scan recursively, including headers, PHY adapters, constraints and build/IP
  # scripts. Shared RTL is checked conservatively, even if a file is unused by
  # this configuration. Quoted array entries also support workspace path spaces.
  newer=$(find "${inputs[@]}" -type f \
    \( -name '*.sv' -o -name '*.v' -o -name '*.svh' -o -name '*.vh' \
       -o -name '*.xdc' -o -name '*.tcl' -o -name '*.sh' \) \
    -newer "$artifact") || return 1
  [ -z "$newer" ] && return 0
  echo "REFUSING TO PROGRAM A STALE BITSTREAM: $artifact" >&2
  echo "$newer" >&2
  echo "Rebuild first; ALLOW_STALE_BITSTREAM=1 deliberately bypasses this check." >&2
  return 3
}
