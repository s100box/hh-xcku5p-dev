# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# The board's HDMI output through native-mode TX_BITSLICEs (AMD's High Speed
# SelectIO Wizard), as a configuration rather than a committed .xci.
#
# Why: the HDMI pairs are on bank 65 (HP, 1.2 V), and an OSERDESE3 in
# component mode (hh-hdmi's hdmi_serializer_us) is limited there to a 625 MHz
# CLK (Vivado's pulse-width check, 1.600 ns), 1.25 Gb/s a lane: enough for
# 720p60 (742.5 Mb/s), not for 1080p60 (1485 Mb/s). Native mode is the path
# the DDR4 MIG takes on the same banks. The wizard accepts 1485 Mb/s with
# DIFF_SSTL12.
#
# Sourced by a project's own build (referenced in place, never copied). The
# caller sets:
#
#   HDMI_TX_PART    the FPGA part (xcku5p-ffvb676-2-i)
#   HDMI_TX_DIR     where to generate the IP (the project's ignored build
#                   area); an ABSOLUTE path
#   HDMI_TX_MODULE  the module name (default hdmi_native_tx)
#   HDMI_TX_MBPS    the lane rate in Mb/s, ten times the pixel clock
#                   (default 1485, 1080p60)
#
# and gets the IP generated and synthesized out of context there. Its PLL
# takes the pixel clock from a BUFG (the "clk" port, HDMI_TX_MBPS / 10 MHz)
# and makes the word clock, pll0_clkout0, at HDMI_TX_MBPS / 8: each lane
# takes a byte a word clock (data_from_fabric_*, bit 0 first), so a 10-to-8
# gearbox (hh-hdmi's hdmi_gearbox_10to8) sits between the encoder and it.
#
# The pins (doc/XCKU5P_User_Guide.md, HDMI): the wizard names each by its
# byte group and bitslice in the bank, the P side carrying the data, the N
# side its complement.
#
#   TMDS clock  T25/U25  IO_L14_T2L_N2/N3   bg2_pin2 / bg2_pin3
#   TMDS D0     N24/P24  IO_L15_T2L_N4/N5   bg2_pin4 / bg2_pin5
#   TMDS D1     V24/W24  IO_L12_T1U_N10/N11 bg1_pin10 / bg1_pin11
#   TMDS D2     V23/W23  IO_L11_T1U_N8/N9   bg1_pin8 / bg1_pin9
#
# The IP's own constraints place these pins with DIFF_SSTL12; the top
# leaves them unconstrained.

proc hdmi_native_tx_generate {} {
    set part   $::env(HDMI_TX_PART)
    set dir    [file normalize $::env(HDMI_TX_DIR)]
    set module [expr {[info exists ::env(HDMI_TX_MODULE)] ? $::env(HDMI_TX_MODULE) : "hdmi_native_tx"}]
    set mbps   [expr {[info exists ::env(HDMI_TX_MBPS)] ? $::env(HDMI_TX_MBPS) : 1485}]
    file mkdir $dir

    create_project -in_memory -part $part
    create_ip -name high_speed_selectio_wiz -vendor xilinx.com -library ip -version 3.6 \
        -module_name $module -dir $dir -force
    set ip [get_ips $module]

    # TX only (BUS_DIR 0), bank 65, the PLL fed from a fabric clock, 8 bits a
    # word clock; the wizard's two default pins off, the four pairs on.
    set cfg [list \
        CONFIG.BUS_DIR              0 \
        CONFIG.BANK                 65_(HP) \
        CONFIG.PLL0_CLK_SOURCE      BUFG_TO_PLL \
        CONFIG.PLL0_DATA_SPEED      [format %.2f $mbps] \
        CONFIG.PLL0_INPUT_CLK_FREQ  [format %.3f [expr {$mbps / 10.0}]] \
        CONFIG.SERIALIZATION_FACTOR 8 \
        CONFIG.DIFFERENTIAL_IO_STD  DIFF_SSTL12 \
        CONFIG.ENABLE_BYTE2_PIN0    false \
        CONFIG.ENABLE_BYTE3_PIN12   false]
    foreach {b p} {2 2 2 4 1 10 1 8} {
        lappend cfg CONFIG.ENABLE_BYTE${b}_PIN${p} true \
                    CONFIG.BYTE${b}_PIN${p}_BUS_DIR TX \
                    CONFIG.BYTE${b}_PIN${p}_SIG_TYPE DIFF
    }
    set_property -dict $cfg $ip

    # Every value that matters is read back: a property the wizard silently
    # coerced would otherwise reach the board as a different interface.
    foreach p {BANK BUS_DIR PLL0_CLK_SOURCE PLL0_DATA_SPEED PLL0_INPUT_CLK_FREQ PLL0_PLLOUT0 \
               SERIALIZATION_FACTOR DIFFERENTIAL_IO_STD PLL_LOCS} {
        puts [format "hdmi_native_tx: %-22s %s" $p [get_property CONFIG.$p $ip]]
    }
    foreach {b p loc} {2 2 T25 2 4 N24 1 10 V24 1 8 V23} {
        set got [list [get_property CONFIG.ENABLE_BYTE${b}_PIN${p} $ip] \
                      [get_property CONFIG.BYTE${b}_PIN${p}_BUS_DIR $ip] \
                      [get_property CONFIG.BYTE${b}_PIN${p}_SIG_TYPE $ip] \
                      [get_property CONFIG.BYTE${b}_PIN${p}_LOC $ip]]
        puts "hdmi_native_tx: bg${b}_pin${p} $got"
        if {[string tolower [lindex $got 0]] ne "true" || [lrange $got 1 end] ne [list TX DIFF $loc]} {
            error "hdmi_native_tx: bg${b}_pin${p} is $got, not an enabled TX DIFF pin at $loc"
        }
    }
    if {abs([get_property CONFIG.PLL0_DATA_SPEED $ip] - $mbps) > 0.01} {
        error "hdmi_native_tx: the lane rate is not $mbps Mb/s"
    }

    generate_target all $ip
    synth_ip $ip
    set real [get_property IP_DIR $ip]
    if {![file exists [file join $real ${module}.xci]]} {
        error "hdmi_native_tx: $module.xci is not in $real"
    }
    puts "hdmi_native_tx: $module generated in $real"
}

hdmi_native_tx_generate
