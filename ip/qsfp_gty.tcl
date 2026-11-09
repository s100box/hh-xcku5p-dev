# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# The QSFP28 cage's four GTY transceivers as a Transceivers Wizard
# configuration rather than a committed .xci -- sourced in place by a design's
# own build, the way ddr4_ku5p.tcl is. The caller sets:
#
#   QSFP_PART    the FPGA part (xcku5p-ffvb676-2-i)
#   QSFP_DIR     where to generate the IP; an ABSOLUTE path (Vivado's batch
#                working directory is not the caller's)
#   QSFP_MODULE  the module name to instantiate (default qsfp_gty)
#   QSFP_GBPS    the line rate: 25 = 25.78125 Gb/s (100GBASE lane rate),
#                10 = 10.3125 Gb/s (10GBASE-R), with QPLL1 set up for the
#                run-time rates 6.25 and 3.125 Gb/s (see below); 6 = 6.25 and
#                3 = 3.125 Gb/s fixed, a core generated for that rate alone
#                with no run-time switching; default 25
#   QSFP_COUPLING  the receivers' coupling: AC (default; termination
#                programmable, 800 mV) or DC (the Wizard leaves the
#                termination floating, so the receiver takes the far
#                transmitter's common mode). The board has no series
#                capacitors on the lanes, so a passive loopback plug without
#                its own capacitors is a DC path.
#   QSFP_INS_LOSS  the channel's insertion loss at Nyquist, in dB, that the
#                Wizard sizes the receivers' equalizer for; unset keeps the
#                Wizard's default (20 dB, a long backplane). A short passive
#                cable loses a few dB, and an equalizer sized for 20 dB then
#                over-boosts it.
#
# The board (doc/XCKU5P_User_Guide.md section 11): QSFP lanes 1-4 on GTY quad
# 225 = GTYE4_CHANNEL_X0Y4..X0Y7 (TX AA5 W5 U5 R5, RX Y2 V2 T2 P2), the
# 156.25 MHz oscillator X2 on MGTREFCLK1_225 (T7/T6) = GTYE4_COMMON_X0Y1's
# refclk 1 (site names read from Vivado for this package).
#
# RAW data with no encoding: the design uses the transceivers' own PRBS
# generators and checkers, so the user data path only has to exist -- it
# carries nothing. The TX user clocking helper is located in the core, so the
# core hands back tx usrclk/usrclk2 ready to use: every lane transmits from
# the same PLL. The RX user clocking is left to the design (ku5p_gt_userclk,
# one per lane): each lane's receive side must run on its own recovered
# clock, because each lane can face a different far end, and the core's
# single helper would clock all four from one lane.
#
# The 10.3125 Gb/s core is also the multi-rate one: QPLL0 at 10.3125 GHz
# carries 10.3125 Gb/s, and the Wizard's secondary QPLL, QPLL1, runs a
# 12.5 GHz VCO (feedback divider 80) from which the output dividers make
# 6.25 and 3.125 Gb/s. ku5p_qsfp moves the lanes between them at run time: it
# rewrites the rate-dependent channel attributes over the DRP and drives the
# PLL-select ports enabled here. The 25.78125 Gb/s core (fractional QPLL0,
# 64-bit internal width) is a build of its own.
#
# The free-running (and DRP) clock is 25 MHz in every build: the Wizard bounds
# it by the user clock, which is 48.8 MHz at 3.125 Gb/s.

proc qsfp_gty_generate {} {
    set part   $::env(QSFP_PART)
    set dir    [file normalize $::env(QSFP_DIR)]
    set module [expr {[info exists ::env(QSFP_MODULE)] ? $::env(QSFP_MODULE) : "qsfp_gty"}]
    set gbps   [expr {[info exists ::env(QSFP_GBPS)] ? $::env(QSFP_GBPS) : 25}]
    set coupl  [string toupper [expr {[info exists ::env(QSFP_COUPLING)] ? $::env(QSFP_COUPLING) : "AC"}]]
    if {$coupl ni {AC DC}} { error "qsfp_gty: QSFP_COUPLING must be AC or DC (got $coupl)" }
    set loss   [expr {[info exists ::env(QSFP_INS_LOSS)] ? $::env(QSFP_INS_LOSS) : ""}]
    switch -- $gbps {
        25 { set rate 25.78125; set intw 64; set usrw 128; set fracn 8388608 }
        10 { set rate 10.3125;  set intw 32; set usrw 64;  set fracn 0 }
        6  { set rate 6.25;     set intw 32; set usrw 64;  set fracn 0 }
        3  { set rate 3.125;    set intw 32; set usrw 64;  set fracn 0 }
        default { error "qsfp_gty: QSFP_GBPS must be 25, 10, 6 or 3 (got $gbps)" }
    }
    file mkdir $dir

    create_project -in_memory -part $part
    create_ip -name gtwizard_ultrascale -vendor xilinx.com -library ip -module_name $module -dir $dir -force
    set ip [get_ips $module]

    set chans {X0Y4 X0Y5 X0Y6 X0Y7}
    set src {}
    foreach c $chans { lappend src "$c clk1" }
    set cfg [list \
        CONFIG.GT_TYPE                      {GTY} \
        CONFIG.CHANNEL_ENABLE               [join $chans " "] \
        CONFIG.TX_MASTER_CHANNEL            {X0Y4} \
        CONFIG.RX_MASTER_CHANNEL            {X0Y4} \
        CONFIG.TX_LINE_RATE                 $rate \
        CONFIG.RX_LINE_RATE                 $rate \
        CONFIG.TX_QPLL_FRACN_NUMERATOR      $fracn \
        CONFIG.RX_QPLL_FRACN_NUMERATOR      $fracn \
        CONFIG.TX_PLL_TYPE                  {QPLL0} \
        CONFIG.RX_PLL_TYPE                  {QPLL0} \
        CONFIG.TX_REFCLK_FREQUENCY          {156.25} \
        CONFIG.RX_REFCLK_FREQUENCY          {156.25} \
        CONFIG.TX_REFCLK_SOURCE             [join $src " "] \
        CONFIG.RX_REFCLK_SOURCE             [join $src " "] \
        CONFIG.TX_DATA_ENCODING             {RAW} \
        CONFIG.RX_DATA_DECODING             {RAW} \
        CONFIG.TX_INT_DATA_WIDTH            $intw \
        CONFIG.RX_INT_DATA_WIDTH            $intw \
        CONFIG.TX_USER_DATA_WIDTH           $usrw \
        CONFIG.RX_USER_DATA_WIDTH           $usrw \
        CONFIG.RX_EQ_MODE                   {AUTO} \
        CONFIG.RX_COUPLING                  $coupl \
        CONFIG.FREERUN_FREQUENCY            {25} \
        CONFIG.LOCATE_COMMON                {CORE} \
        CONFIG.LOCATE_RESET_CONTROLLER      {CORE} \
        CONFIG.LOCATE_TX_USER_CLOCKING      {CORE} \
        CONFIG.LOCATE_RX_USER_CLOCKING      {EXAMPLE_DESIGN} \
        CONFIG.LOCATE_USER_DATA_WIDTH_SIZING {CORE} \
        CONFIG.ENABLE_OPTIONAL_PORTS        {drpaddr_in drpclk_in drpdi_in drpen_in drpwe_in drpdo_out drprdy_out loopback_in rxpolarity_in txpolarity_in rxprbscntreset_in rxprbssel_in txprbssel_in txprbsforceerr_in rxprbserr_out rxprbslocked_out rxcdrlock_out rxlpmen_in txdiffctrl_in txpostcursor_in txprecursor_in rxpmaresetdone_out txpmaresetdone_out eyescanreset_in gtrefclk01_in qpll0lock_out qpll1lock_out qpll1reset_in rxpllclksel_in rxsysclksel_in txpllclksel_in txsysclksel_in} \
        ]
    if {$gbps == 10} {
        lappend cfg CONFIG.SECONDARY_QPLL_ENABLE true CONFIG.SECONDARY_QPLL_LINE_RATE 6.25 \
            CONFIG.SECONDARY_QPLL_REFCLK_FREQUENCY 156.25
    }
    if {$loss ne ""} { lappend cfg CONFIG.INS_LOSS_NYQ $loss }
    set_property -dict $cfg $ip

    # Read back what matters: a rate or reference Vivado coerced would build
    # a transceiver other than the one this file describes.
    foreach p {GT_TYPE CHANNEL_ENABLE TX_LINE_RATE RX_LINE_RATE TX_PLL_TYPE TX_QPLL_FRACN_NUMERATOR TX_REFCLK_FREQUENCY \
               TX_REFCLK_SOURCE TX_INT_DATA_WIDTH TX_USER_DATA_WIDTH RX_COUPLING RX_TERMINATION \
               RX_TERMINATION_PROG_VALUE FREERUN_FREQUENCY SECONDARY_QPLL_ENABLE SECONDARY_QPLL_LINE_RATE                INS_LOSS_NYQ RX_EQ_MODE \
               ENABLE_OPTIONAL_PORTS} {
        puts [format "qsfp_gty: %-24s %s" $p [get_property CONFIG.$p $ip]]
    }
    if {[get_property CONFIG.TX_LINE_RATE $ip] != $rate} {
        error "qsfp_gty: the line rate is not $rate"
    }
    if {$gbps == 10 && [get_property CONFIG.SECONDARY_QPLL_LINE_RATE $ip] != 6.25} {
        error "qsfp_gty: the secondary QPLL is not at 6.25 Gb/s"
    }
    # gtrefclk01_in is QPLL1's reference: left out, the Wizard ties it to 0.
    foreach port {gtrefclk01_in qpll1reset_in txpllclksel_in txsysclksel_in} {
        if {[string first $port [get_property CONFIG.ENABLE_OPTIONAL_PORTS $ip]] < 0} {
            error "qsfp_gty: optional port $port was not enabled"
        }
    }
    if {$loss ne "" && [get_property CONFIG.INS_LOSS_NYQ $ip] != $loss} {
        error "qsfp_gty: the insertion loss is not $loss dB"
    }
    if {[get_property CONFIG.RX_COUPLING $ip] ne $coupl} {
        error "qsfp_gty: the receivers are not $coupl-coupled"
    }
    if {[llength [get_property CONFIG.CHANNEL_ENABLE $ip]] != 4} {
        error "qsfp_gty: not four channels"
    }

    generate_target all $ip
    synth_ip $ip
    set real [get_property IP_DIR $ip]
    if {![file exists [file join $real ${module}.xci]]} {
        error "qsfp_gty: $module.xci is not in $real"
    }
    puts "qsfp_gty: $module generated in $real"
}

qsfp_gty_generate
