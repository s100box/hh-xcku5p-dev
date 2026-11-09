# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# The one list of ku5p_board's synthesis sources: this directory's rtl/ in
# full, plus the shared cores it references in place from sibling repos.
# Packages come first, because Vivado elaborates in the order it is given.

proc ku5p_sources {repo} {
    set ws [file dirname $repo]
    set shared [list \
        $ws/hh-emac/rtl/emac_pkg.sv \
        $ws/hh-sdcard/rtl/hh_sdcard_pkg.sv \
        $ws/hh-uart/rtl/uart_baud_dds.sv \
        $ws/hh-uart/rtl/uart_rx_core.sv \
        $ws/hh-uart/rtl/uart_tx_core.sv \
        $ws/hh-hdmi/rtl/hdmi_channel.sv \
        $ws/hh-hdmi/rtl/hdmi_packet.sv \
        $ws/hh-hdmi/rtl/hdmi_audio_src.sv \
        $ws/hh-hdmi/rtl/hdmi_encoder.sv \
        $ws/hh-hdmi/rtl/hdmi_serializer_us.sv \
        $ws/hh-emac/rtl/emac_tx_engine.sv \
        $ws/hh-emac/rtl/emac_rx_engine.sv \
        $ws/hh-emac/rtl/phy/emac_mdio.sv \
        $ws/hh-emac/rtl/emac_core.sv \
        $ws/hh-emac/rtl/phy/emac_gmii_xilinx.sv \
        $ws/hh-sdcard/rtl/sd_spi.sv \
        $ws/hh-sdcard/rtl/sd_sd4.sv \
        $ws/hh-sdcard/rtl/sdcard_clock_dds.sv \
        $ws/hh-sdcard/rtl/sdcard_speed_auto.sv \
        $ws/hh-sdcard/rtl/hh_sdcard.sv]
    foreach f $shared {
        if {![file exists $f]} { error "ku5p_sources: $f is missing (see README.md: Sibling repositories)" }
    }
    return [concat $shared [lsort [glob $repo/pl/board/rtl/*.sv]]]
}
