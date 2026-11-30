# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# The board's DDR4 MIG, as a configuration rather than a committed .xci.
#
# Sourced by a project's own build (referenced in place, never copied), so
# every design on this board asks for the same memory controller and a change
# here reaches all of them. The caller sets:
#
#   DDR4_PART     the FPGA part (xcku5p-ffvb676-2-i)
#   DDR4_DIR      where to generate the IP (the project's ignored build area);
#                 pass an ABSOLUTE path -- Vivado's batch working directory is
#                 not the caller's
#   DDR4_MODULE   the module name to instantiate (default ddr4_0)
#   DDR4_ADDN_MHZ an extra MMCM output in MHz, or 0 for none (default 0)
#
# and gets the IP generated and synthesized out of context there.
#
# The board (doc/XCKU5P_User_Guide.md section 9): two MT40A256M16GE-075E
# (4 Gb x16) making a 32-bit, 1 GB interface on banks 64/65, with a 100 MHz
# differential reference on T24/U24.
#
# 1250 ps (DDR4-1600), not the 750 ps the parts are rated for. The user
# interface runs at a quarter of the memory clock, so 1250 ps gives a 200 MHz
# UI, a rate the consumers' fabric logic is built for; the parts are backward
# compatible. On the board this configuration calibrates and passes the
# ku5p_board BIST (doc/hh-xcku5p-design.md, section 8).

proc ddr4_ku5p_generate {} {
    set part   $::env(DDR4_PART)
    set dir    [file normalize $::env(DDR4_DIR)]
    set module [expr {[info exists ::env(DDR4_MODULE)] ? $::env(DDR4_MODULE) : "ddr4_0"}]
    set addn   [expr {[info exists ::env(DDR4_ADDN_MHZ)] ? $::env(DDR4_ADDN_MHZ) : 0}]
    file mkdir $dir

    create_project -in_memory -part $part
    create_ip -name ddr4 -vendor xilinx.com -library ip -module_name $module -dir $dir -force
    set ip [get_ips $module]

    set cfg [list \
        CONFIG.C0.DDR4_MemoryType       {Components} \
        CONFIG.C0.DDR4_MemoryPart       {MT40A256M16GE-075E} \
        CONFIG.C0.DDR4_DataWidth        {32} \
        CONFIG.C0.DDR4_DataMask         {DM_NO_DBI} \
        CONFIG.C0.DDR4_Ecc              {false} \
        CONFIG.C0.DDR4_AxiSelection     {false} \
        CONFIG.C0.DDR4_CasLatency       {11} \
        CONFIG.C0.DDR4_CasWriteLatency  {11} \
        CONFIG.C0.DDR4_TimePeriod       {1250} \
        CONFIG.C0.DDR4_InputClockPeriod {10000} \
        CONFIG.C0.DDR4_Mem_Add_Map      {ROW_COLUMN_BANK} \
        CONFIG.C0.DDR4_isCustom         {false} \
        CONFIG.System_Clock             {Differential} \
        CONFIG.Debug_Signal             {Disable}]
    if {$addn > 0} {
        lappend cfg CONFIG.ADDN_UI_CLKOUT1_FREQ_HZ $addn
    }
    set_property -dict $cfg $ip

    # Every value that matters is read back and printed: a property Vivado
    # silently coerced (a CAS latency the period does not allow, a reference
    # period it rounded) would otherwise reach the board as a different
    # controller from the one this file describes.
    foreach p {C0.DDR4_MemoryPart C0.DDR4_DataWidth C0.DDR4_TimePeriod C0.DDR4_InputClockPeriod \
               C0.DDR4_CasLatency C0.DDR4_CasWriteLatency C0.DDR4_DataMask C0.DDR4_Mem_Add_Map \
               C0.DDR4_AxiSelection C0.DDR4_PhyClockRatio ADDN_UI_CLKOUT1_FREQ_HZ} {
        puts [format "ddr4_ku5p: %-28s %s" $p [get_property CONFIG.$p $ip]]
    }
    if {[get_property CONFIG.C0.DDR4_TimePeriod $ip] != 1250} {
        error "ddr4_ku5p: the memory period is not 1250 ps"
    }
    if {[get_property CONFIG.C0.DDR4_DataWidth $ip] != 32} {
        error "ddr4_ku5p: the data width is not 32"
    }

    generate_target all $ip
    synth_ip $ip
    # Report where the IP actually is, not where this script asked for it.
    # Vivado's batch working directory is not the caller's, so a relative
    # DDR4_DIR can normalize against a different directory from the one the
    # IP is written to. IP_DIR is the tool's own answer.
    set real [get_property IP_DIR $ip]
    if {![file exists [file join $real ${module}.xci]]} {
        error "ddr4_ku5p: $module.xci is not in $real"
    }
    puts "ddr4_ku5p: $module generated in $real"
}

ddr4_ku5p_generate
