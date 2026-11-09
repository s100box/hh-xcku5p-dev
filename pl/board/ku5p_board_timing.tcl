# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# ku5p_board's timing, SOURCED by build.tcl after synth_design (never
# read_xdc'd: the XDC interpreter refuses loops and `error`). Every
# constraint that is anchored on a cell or a generated clock proves it
# matched something, because a constraint that matches nothing is a silent
# no-op and the design then meets timing without it.

proc _one {what objs} {
    if {[llength $objs] != 1} { error "timing: expected one $what, found [llength $objs]: $objs" }
    return $objs
}
proc _some {what objs} {
    if {![llength $objs]} { error "timing: $what matched nothing" }
    return $objs
}

# ---- primary clocks ----------------------------------------------------------
create_clock -name sys_clk_50 -period 20.000 [get_ports sys_clk_50]
create_clock -name qsfp_refclk -period 6.400 [get_ports qsfp_refclk_p]
create_clock -name pcie_refclk -period 10.000 [get_ports pcie_refclk_p]
# The FMC clocks come from a mezzanine card, if one is fitted; the periods
# only bound the frequency counters' own paths.
create_clock -name fmc_gbtclk0 -period 4.000 [get_ports fmc_gbtclk0_p]
create_clock -name fmc_gbtclk1 -period 4.000 [get_ports fmc_gbtclk1_p]
create_clock -name fmc_clk0 -period 4.000 [get_ports fmc_clk0_p]
create_clock -name fmc_clk1 -period 4.000 [get_ports fmc_clk1_p]
create_clock -name eth_tx_clk -period 40.000 [get_ports eth_tx_clk]
create_clock -name eth_rx_clk -period 8.000 [get_ports eth_rx_clk]

# The register clock: the MMCM output that clocks the bus.
set reg_clk [_one "register clock" [get_clocks -quiet -of_objects [get_pins -quiet u_sys/clk]]]

# ---- Ethernet (GMII, RTL8211EG) -------------------------------------------------
set eth [_one "ku5p_eth" [get_cells -quiet -hierarchical -filter {ORIG_REF_NAME == ku5p_eth || REF_NAME == ku5p_eth}]]
set ethn [get_property NAME $eth]
# GTX_CLK is forwarded by an ODDRE1, which UltraScale+ implements as an
# OSERDESE3 whose clock pin is CLK, not the C the RTL wrote.
set gtx_cell [_one "GTX_CLK forwarder" [get_cells -quiet -hierarchical -filter "NAME =~ $ethn/u_gmii/u_gtx_clk"]]
set gtx_pin {}
foreach want {CLK C} {
    set gtx_pin [get_pins -quiet -of_objects $gtx_cell -filter "REF_PIN_NAME == $want"]
    if {[llength $gtx_pin] == 1} { break }
}
_one "GTX_CLK forwarder clock pin" $gtx_pin
create_generated_clock -name eth_gtx_clk -divide_by 1 -source $gtx_pin [get_ports eth_gtx_clk]

# Receive bus: RTL8211E(G) Table 58, tGSUT 2.5 / tGHTT 0.5 in 8 ns.
set rx_bus [get_ports {eth_rxd[*] eth_rx_dv eth_rx_er}]
if {[llength $rx_bus] != 10} { error "timing: expected 10 GMII inputs, found [llength $rx_bus]" }
create_clock -name eth_rx_virtual -period 8.000
set_input_delay -clock eth_rx_virtual -max 5.5 $rx_bus
set_input_delay -clock eth_rx_virtual -min 0.5 $rx_bus
# Transmit bus against the forwarded clock (a budget proven on this board).
set tx_bus [get_ports {eth_txd[*] eth_tx_en eth_tx_er}]
if {[llength $tx_bus] != 10} { error "timing: expected 10 GMII outputs, found [llength $tx_bus]" }
set_output_delay -clock eth_gtx_clk -max 2.5 $tx_bus
set_output_delay -clock eth_gtx_clk -min -0.5 $tx_bus
# Gray-coded crossings: the clock groups below cut them, so bound the skew.
foreach {from to} [list \
    $ethn/pc_gray_reg*                $ethn/pc_meta_reg* \
    $ethn/u_emac/u_rx/write_gray_reg* $ethn/u_emac/rx_wr_meta_reg* \
    $ethn/u_emac/rx_rd_gray_reg*      $ethn/u_emac/u_rx/rd_gray_meta_reg*] {
    set f [_some "Gray source $from" [get_cells -quiet -hierarchical -filter "NAME =~ $from && IS_SEQUENTIAL"]]
    set t [_some "Gray destination $to" [get_cells -quiet -hierarchical -filter "NAME =~ $to && IS_SEQUENTIAL"]]
    set_bus_skew -from $f -to $t 8.000
}
# Levels set from counters, not timed paths.
set_false_path -to [get_ports {eth_rst_n eth_rxd[7] eth_rx_er}]

# ---- clock routing ------------------------------------------------------------
# The 50 MHz pin (E18, bank 67) feeds two MMCMs in different clock regions:
# the register clock's beside it and the first of HDMI's pair beside the
# TMDS pins in bank 65. The HDMI pair cascade through a BUFG. Both take the
# clock backbone rather than the dedicated same-region path.
set_property CLOCK_DEDICATED_ROUTE BACKBONE [_one "50 MHz net" [get_nets clk50]]
set_property CLOCK_DEDICATED_ROUTE BACKBONE [_one "HDMI cascade net" [get_nets u_hdmi/u_clocks/clk27]]
# Ethernet TX_CLK (C13) is not a clock-capable pin; it is only counted.
set_property CLOCK_DEDICATED_ROUTE FALSE [_one "TX_CLK input net" [get_nets -of_objects [get_pins u_eth_txclk_bufg/I]]]

# ---- clock groups ----------------------------------------------------------------
# Every crossing between these groups is a designed one (toggle handshakes,
# Gray counters, synchronized levels, the MIG's and the GTY core's own).
#
# The HDMI clocks come from the same 50 MHz pin as the register clock, so
# Vivado would time the crossings between them as synchronous; ku5p_hdmi
# crosses them by handshake, so they are a group of their own. The pixel-to-
# word gearbox stays timed: its two clocks share the group. The MIG's tree
# (c0_sys_clk_p, from the 100 MHz X1) is unrelated to all of it.
set hdmi_clks [get_clocks -quiet {clk27_raw pix_raw word_raw bit_raw}]
if {[llength $hdmi_clks] != 4} { error "timing: expected the four HDMI clocks, found: $hdmi_clks" }
set_clock_groups -asynchronous \
    -group [get_clocks {sys_clk_50 clk_mmcm dclk_mmcm clkfb}] \
    -group $hdmi_clks \
    -group [get_clocks -include_generated_clocks c0_sys_clk_p] \
    -group [get_clocks {eth_rx_clk eth_gtx_clk eth_rx_virtual}] \
    -group [get_clocks eth_tx_clk] \
    -group [get_clocks -include_generated_clocks qsfp_refclk] \
    -group [get_clocks -include_generated_clocks pcie_refclk] \
    -group [get_clocks fmc_gbtclk0] -group [get_clocks fmc_gbtclk1] \
    -group [get_clocks fmc_clk0] -group [get_clocks fmc_clk1]

# ---- proof that the GMII constraints reached paths --------------------------------
set n_rx [llength [get_timing_paths -quiet -from $rx_bus -max_paths 50]]
set n_tx [llength [get_timing_paths -quiet -to $tx_bus -max_paths 50]]
if {$n_rx == 0 || $n_tx == 0} { error "timing: a GMII constraint matched no paths ($n_rx rx, $n_tx tx)" }
puts "timing: constraints applied (GMII $n_rx rx / $n_tx tx paths)"
