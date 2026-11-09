#!/usr/bin/env bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Build ku5p_board -- the design that exercises the whole XCKU5P board -- and
# put it on the board.
#
#   pl/board/build.sh [synth|impl|ip|prog|prog-flash] [GBPS] [COUPLING]
#
#   synth       generate the IPs if needed, then synthesize, place, route,
#               check and write the bitstream
#   impl        implement again from the last post-synthesis checkpoint
#               (after a constraint change; the RTL must not have changed)
#   ip          only generate the IPs (the DDR4 MIG and the QSFP GTY core)
#   prog        load the bitstream over JTAG (volatile; the flash is untouched)
#   prog-flash  write it into the configuration flash
#   GBPS        the QSFP line rate the bitstream is built for:
#                 25  25.78125 Gb/s, fixed (default)
#                 10  10.3125 Gb/s, switchable to 6.25 and 3.125 at run time
#                 6   6.25 Gb/s, fixed
#                 3   3.125 Gb/s, fixed
#   COUPLING    the QSFP receivers' coupling: ac (default) or dc, for
#               DC-coupling experiments; passive copper is not reliable on this board
#
# KU5P_INS_LOSS=<dB> sizes the QSFP receivers' equalizer for that insertion
# loss at Nyquist instead of the Wizard's 20 dB (ip/qsfp_gty.tcl); its builds
# are named with _l<dB>, so they sit beside the default ones.
#
# Output goes OUTSIDE the repository, to $KU5P_BUILD (default C:/ku5p-build on
# Windows, ~/ku5p-build elsewhere): Vivado's IP flow trips over Windows'
# 260-character path limit, and a short path of its own avoids it. One
# directory per configuration, impl_ku5p_board_<gbps>[_dc][_l<dB>], so `prog`
# loads exactly the configuration named.
#
# When several boards share one JTAG server, set VIVADO_TARGET to this
# board's cable (see ../../doc/XCKU5P_User_Guide.md, section 23, "Quick start").
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
ws="$(cd "$repo/.." && pwd)"
. "$here/freshness.sh"

vivado_lib="$ws/retrosim-build/vivado.sh"
[ -f "$vivado_lib" ] || { echo "missing ../retrosim-build sibling (check it out beside hh-xcku5p-dev)" >&2; exit 1; }
. "$vivado_lib"
vivado_board xcku5p

target="${1:-synth}"
gbps="${2:-25}"
case "$gbps" in 25|10|6|3) ;; *) echo "build.sh: GBPS must be 25, 10, 6 or 3 (got '$gbps')" >&2; exit 2 ;; esac
coupling="${3:-ac}"
case "$coupling" in
  ac) sfx="";    rx_dc=0 ;;
  dc) sfx="_dc"; rx_dc=1 ;;
  *) echo "build.sh: COUPLING must be ac or dc (got '$coupling')" >&2; exit 2 ;;
esac

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) default_out="C:/ku5p-build" ;;
  *) default_out="$HOME/ku5p-build" ;;
esac
out="${KU5P_BUILD:-$default_out}"
mkdir -p "$out"
# A Windows-form path for Vivado (pwd -W exists only in Git Bash / MSYS).
out="$(cd "$out" && { pwd -W 2>/dev/null || pwd; })"
loss="${KU5P_INS_LOSS:-}"
[ -n "$loss" ] && sfx="${sfx}_l${loss}"
base="ku5p_board_${gbps}${sfx}"
qsfp_ip="qsfp${gbps}${sfx}"
impl="$out/impl_$base"

for f in "$ws/hh-uart/rtl/uart_baud_dds.sv" "$ws/hh-hdmi/rtl/hdmi_encoder.sv" \
         "$ws/hh-emac/rtl/emac_core.sv" "$ws/hh-sdcard/rtl/hh_sdcard.sv"; do
  [ -f "$f" ] || { echo "build.sh: sibling $f not present (see README.md: Sibling repositories)" >&2; exit 1; }
done

do_ip() {
  mkdir -p "$out/ip"
  cd "$out/ip"   # the IP runs' scratch files land here, not in the repository
  if [ ! -f "$out/ip/ddr4/ddr4_0/ddr4_0.xci" ]; then
    echo "=== generating the DDR4 MIG (once) ==="
    DDR4_PART="$VIVADO_PART" DDR4_DIR="$out/ip/ddr4" DDR4_MODULE=ddr4_0 DDR4_ADDN_MHZ=0 \
      VIVADO_LOG="$out/ip/ddr4.log" vivado_run "$repo/ip/ddr4_ku5p.tcl"
  fi
  # The core is regenerated whenever ip/qsfp_gty.tcl changes: an old core
  # would build silently with the ports and settings it had.
  stamp="$(md5sum < "$repo/ip/qsfp_gty.tcl" | cut -d' ' -f1)"
  if [ ! -f "$out/ip/$qsfp_ip/qsfp_gty/qsfp_gty.xci" ] ||
     [ "$(cat "$out/ip/$qsfp_ip/qsfp_gty.tcl.md5" 2>/dev/null)" != "$stamp" ]; then
    echo "=== generating the QSFP GTY core at $gbps Gb/s, $coupling-coupled ==="
    rm -rf "$out/ip/$qsfp_ip"
    QSFP_PART="$VIVADO_PART" QSFP_DIR="$out/ip/$qsfp_ip" QSFP_GBPS="$gbps" \
      QSFP_COUPLING="$coupling" QSFP_INS_LOSS="$loss" VIVADO_LOG="$out/ip/$qsfp_ip.log" vivado_run "$repo/ip/qsfp_gty.tcl"
    echo "$stamp" > "$out/ip/$qsfp_ip/qsfp_gty.tcl.md5"
  fi
}

case "$target" in
  ip)
    vivado_require || exit $?
    do_ip ;;
  synth|impl)
    vivado_require || exit $?
    do_ip
    mkdir -p "$impl"
    [ "$target" = impl ] && export KU5P_FROM_SYNTH=1
    # Vivado writes .Xil/, clockInfo.txt and the like into its working
    # directory, so it runs in the build area, not the repository.
    (cd "$impl" && KU5P_REPO="$repo" KU5P_OUT="$out" KU5P_IMPL="$impl" KU5P_BASE="$base" \
      KU5P_GBPS="$gbps" KU5P_QSFP_IP="$qsfp_ip" KU5P_QSFP_RX_DC="$rx_dc" \
      KU5P_PART="$VIVADO_PART" VIVADO_LOG="$impl/vivado_build.log" \
      vivado_synth "$here/build.tcl") ;;
  prog)
    vivado_require || exit $?
    ku5p_require_fresh "$impl/$base.bit" "$repo" "$ws"
    # The freshness gate compares the bitstream with the sources, which live
    # in the repository and not beside the bitstream.
    (cd "$out" && RETROSIM_RTL_DIRS="$repo/pl/board/rtl" VIVADO_LOG="$impl/vivado_prog.log" vivado_prog "$base") ;;
  prog-flash)
    vivado_require || exit $?
    ku5p_require_fresh "$impl/$base.mcs" "$repo" "$ws"
    (cd "$out" && RETROSIM_RTL_DIRS="$repo/pl/board/rtl" VIVADO_LOG="$impl/vivado_prog_flash.log" vivado_prog_flash "$base") ;;
  *) echo "unknown target: $target (synth|impl|ip|prog|prog-flash)" >&2; exit 2 ;;
esac
