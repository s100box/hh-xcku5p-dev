# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Vivado non-project build of ku5p_board. Driven by build.sh, which exports:
#   KU5P_REPO  the repository root        KU5P_OUT   the build area
#   KU5P_IMPL  this configuration's dir   KU5P_BASE  its name (ku5p_board_25)
#   KU5P_GBPS  25, 10, 6 or 3             KU5P_PART  xcku5p-ffvb676-2-i
#   KU5P_QSFP_IP     the GTY core's directory under ip/ (qsfp25, qsfp25_dc, ...)
#   KU5P_QSFP_RX_DC  1 if that core was generated for DC coupling
#
# Batch only; open the checkpoints it writes in the GUI to inspect a run.

set repo  $env(KU5P_REPO)
set out   $env(KU5P_OUT)
set impl  $env(KU5P_IMPL)
set base  $env(KU5P_BASE)
set gbps  $env(KU5P_GBPS)
set part  $env(KU5P_PART)
set qsfp_ip $env(KU5P_QSFP_IP)
set rx_dc   $env(KU5P_QSFP_RX_DC)
set ws    [file dirname $repo]
file mkdir $impl

# KU5P_FROM_SYNTH=1 (build.sh impl) reopens the last post-synthesis
# checkpoint instead of synthesizing again: a constraint fix then costs an
# implementation run, not a synthesis one.
set from_synth [expr {[info exists env(KU5P_FROM_SYNTH)] && $env(KU5P_FROM_SYNTH) eq "1"}]

if {$from_synth} {
    open_checkpoint $impl/${base}_post_synth.dcp
    puts "\[$base\] resumed from $impl/${base}_post_synth.dcp"
} else {
# ---- sources ---------------------------------------------------------------
source $repo/pl/board/sources.tcl
set srcs [ku5p_sources $repo]
puts "\[$base\] [llength $srcs] source files"
read_verilog -sv $srcs

set ddr4_xci $out/ip/ddr4/ddr4_0/ddr4_0.xci
set qsfp_xci $out/ip/$qsfp_ip/qsfp_gty/qsfp_gty.xci
foreach x [list $ddr4_xci $qsfp_xci] {
    if {![file exists $x]} { error "\[$base\] $x is not generated -- run build.sh ip" }
    read_ip $x
}

read_xdc $repo/pl/board/xdc/ku5p_board.xdc
read_xdc $repo/xdc/ddr4_pins.xdc

# ---- synthesis -------------------------------------------------------------
switch -- $gbps {
    25 { set rate_kbps 25781250; set userw 128; set multi 0 }
    10 { set rate_kbps 10312500; set userw 64;  set multi 1 }
    6  { set rate_kbps 6250000;  set userw 64;  set multi 0 }
    3  { set rate_kbps 3125000;  set userw 64;  set multi 0 }
}
synth_design -top ku5p_board -part $part -flatten_hierarchy rebuilt \
    -verilog_define VENDOR_XILINX_US \
    -generic QSFP_RATE_KBPS=$rate_kbps -generic QSFP_USER_W=$userw -generic QSFP_RX_DC=$rx_dc -generic QSFP_MULTI_RATE=$multi
write_checkpoint -force $impl/${base}_post_synth.dcp
}

# Timing constraints anchored on the clocks the MMCMs, the MIG and the GTY
# core create, and on named cells -- sourced, not read_xdc'd, because they
# need loops and assertions the XDC interpreter refuses.
source $repo/pl/board/ku5p_board_timing.tcl

# ---- every port placed by US -----------------------------------------------
# IS_LOC_FIXED, not PACKAGE_PIN: the placer fills PACKAGE_PIN in for a port
# nobody constrained (doc/XCKU5P_User_Guide.md section 13).
set unplaced {}
foreach p [get_ports] {
    if {![get_property -quiet IS_LOC_FIXED $p]} { lappend unplaced [get_property NAME $p] }
}
if {[llength $unplaced]} {
    error "\[$base\] port(s) with no location of ours: $unplaced"
}
puts "\[$base\] all [llength [get_ports]] ports carry a fixed location"

# ---- implementation --------------------------------------------------------
opt_design
place_design
phys_opt_design
route_design
proc _slack {dt} { return [get_property SLACK [get_timing_paths -delay_type $dt -max_paths 1]] }
set wns [_slack max]
set whs [_slack min]
if {$wns < 0.100 || $whs < 0.0} {
    puts [format "\[$base\] post-route WNS %.3f WHS %.3f -- running phys_opt" $wns $whs]
    phys_opt_design -directive AggressiveExplore
    set wns [_slack max]
    set whs [_slack min]
}
write_checkpoint -force $impl/${base}_routed.dcp
report_timing_summary -max_paths 20 -file $impl/${base}_timing.rpt
report_utilization -file $impl/${base}_util.rpt
report_clock_interaction -file $impl/${base}_clock_interaction.rpt
report_clocks -file $impl/${base}_clocks.rpt
report_drc -file $impl/${base}_drc.rpt
report_io -file $impl/${base}_io.rpt
puts [format "\[$base\] WNS %.3f ns  WHS %.3f ns" $wns $whs]
if {$wns < 0.0 || $whs < 0.0} {
    error "\[$base\] TIMING FAILED -- see $impl/${base}_timing.rpt"
}

# ---- bitstream -------------------------------------------------------------
write_bitstream -force -bin_file $impl/$base.bit
write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
    -loadbit "up 0x0 $impl/$base.bit" $impl/$base.mcs
puts "\[$base\] wrote $impl/$base.bit"
