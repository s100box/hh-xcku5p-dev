# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Pins of ku5p_board, the design that exercises the whole XCKU5P board.
#
# Every location and standard below comes from ../../../XCKU5P_master.xdc
# (the board's reading of the vendor schematic, doc/XCKU5P_User_Guide.md);
# the DDR4's are read in place from ../../../xdc/ddr4_pins.xdc by build.tcl,
# locations only, because the MIG owns their standards. Timing lives in
# ku5p_board_timing.tcl, sourced after synthesis, because most of it is
# anchored on clocks the MMCMs and the GTY core create.

# ---- configuration --------------------------------------------------------
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 51.0 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN Pullup [current_design]
# USR_ACCESS carries the bitstream's own timestamp, readable at SYS 0x08.
set_property BITSTREAM.CONFIG.USR_ACCESS TIMESTAMP [current_design]

# ---- clocks ----------------------------------------------------------------
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVCMOS18} [get_ports sys_clk_50]    ;# CLK_50M, U1
set_property PACKAGE_PIN T7  [get_ports qsfp_refclk_p]                             ;# GTCLK156P25M_P, MGTREFCLK1_225
set_property PACKAGE_PIN T6  [get_ports qsfp_refclk_n]
set_property PACKAGE_PIN AB7 [get_ports pcie_refclk_p]                             ;# PCIE_CLK_P, MGTREFCLK0_224 (only in a slot)
set_property PACKAGE_PIN AB6 [get_ports pcie_refclk_n]
set_property PACKAGE_PIN M7  [get_ports fmc_gbtclk0_p]                             ;# FMC GBTCLK0_M2C, MGTREFCLK1_226
set_property PACKAGE_PIN M6  [get_ports fmc_gbtclk0_n]
set_property PACKAGE_PIN K7  [get_ports fmc_gbtclk1_p]                             ;# FMC GBTCLK1_M2C, MGTREFCLK0_227
set_property PACKAGE_PIN K6  [get_ports fmc_gbtclk1_n]
set_property -dict {PACKAGE_PIN J23 IOSTANDARD LVDS DIFF_TERM_ADV TERM_100} [get_ports fmc_clk0_p]  ;# FMC CLK0_M2C (bank 66, VADJ 1.8V)
set_property -dict {PACKAGE_PIN J24 IOSTANDARD LVDS DIFF_TERM_ADV TERM_100} [get_ports fmc_clk0_n]
set_property -dict {PACKAGE_PIN H23 IOSTANDARD LVDS DIFF_TERM_ADV TERM_100} [get_ports fmc_clk1_p]  ;# FMC CLK1_M2C
set_property -dict {PACKAGE_PIN H24 IOSTANDARD LVDS DIFF_TERM_ADV TERM_100} [get_ports fmc_clk1_n]

# ---- USB-UART (CP2105), bank 67 --------------------------------------------
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS18} [get_ports uart1_rxd]     ;# SCI, "Standard COM Port"
set_property -dict {PACKAGE_PIN G16 IOSTANDARD LVCMOS18} [get_ports uart1_txd]
set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS18} [get_ports uart2_rxd]     ;# ECI, "Enhanced COM Port"
set_property -dict {PACKAGE_PIN G19 IOSTANDARD LVCMOS18} [get_ports uart2_txd]

# ---- LEDs (bank 67), keys and DIP switch (bank 65, 1.2V) -------------------
set_property -dict {PACKAGE_PIN E16 IOSTANDARD LVCMOS18} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN E17 IOSTANDARD LVCMOS18} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN F15 IOSTANDARD LVCMOS18} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN D15 IOSTANDARD LVCMOS18} [get_ports {led[3]}]
set_property -dict {PACKAGE_PIN B16 IOSTANDARD LVCMOS18} [get_ports {led[4]}]
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS18} [get_ports {led[5]}]
set_property -dict {PACKAGE_PIN G15 IOSTANDARD LVCMOS18} [get_ports {led[6]}]
set_property -dict {PACKAGE_PIN E22 IOSTANDARD LVCMOS18} [get_ports {led[7]}]
set_property -dict {PACKAGE_PIN T19 IOSTANDARD LVCMOS12} [get_ports {key[0]}]      ;# K1
set_property -dict {PACKAGE_PIN N22 IOSTANDARD LVCMOS12} [get_ports {key[1]}]      ;# K2
set_property -dict {PACKAGE_PIN N21 IOSTANDARD LVCMOS12} [get_ports {key[2]}]      ;# K3
set_property -dict {PACKAGE_PIN P19 IOSTANDARD LVCMOS12} [get_ports {key[3]}]      ;# K4
set_property -dict {PACKAGE_PIN N19 IOSTANDARD LVCMOS12} [get_ports {dip[0]}]      ;# SW3-1
set_property -dict {PACKAGE_PIN N23 IOSTANDARD LVCMOS12} [get_ports {dip[1]}]
set_property -dict {PACKAGE_PIN R21 IOSTANDARD LVCMOS12} [get_ports {dip[2]}]
set_property -dict {PACKAGE_PIN R20 IOSTANDARD LVCMOS12} [get_ports {dip[3]}]

# ---- fan and buzzer --------------------------------------------------------
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS18} [get_ports fan_pwm]       ;# through N-MOSFET Q9: pin high = PWM low
set_property -dict {PACKAGE_PIN G17 IOSTANDARD LVCMOS18} [get_ports fan_tach]
set_property -dict {PACKAGE_PIN W12 IOSTANDARD LVCMOS33} [get_ports beep]

# ---- sensors, I2C, 1-Wire ---------------------------------------------------
set_property -dict {PACKAGE_PIN B10 IOSTANDARD LVCMOS33} [get_ports baro_csb]      ;# barometer (MS5611 on the schematic, behaves as an MS5607)
set_property -dict {PACKAGE_PIN B11 IOSTANDARD LVCMOS33} [get_ports baro_sclk]
set_property -dict {PACKAGE_PIN C11 IOSTANDARD LVCMOS33} [get_ports baro_sdi]
set_property -dict {PACKAGE_PIN A10 IOSTANDARD LVCMOS33} [get_ports baro_sdo]
set_property -dict {PACKAGE_PIN W13 IOSTANDARD LVCMOS33} [get_ports ow_dq]         ;# DS18B20 on J11
# ⚠ The schematic's PL_I2C net NAMES are crossed at U4: net PL_I2C_SDA goes
# to U4 pin 6 (SCL) and PL_I2C_SCL to pin 5 (SDA) (sheet 1, CONFIG). So the
# FPGA's SCL is W16 (the "SDA" net) and its SDA is AB14. With the names
# taken at face value, U4 does not answer.
set_property -dict {PACKAGE_PIN W16  IOSTANDARD LVCMOS33} [get_ports pl_i2c_scl]   ;# net PL_I2C_SDA -> U4 SCL
set_property -dict {PACKAGE_PIN AB14 IOSTANDARD LVCMOS33} [get_ports pl_i2c_sda]   ;# net PL_I2C_SCL -> U4 SDA
set_property -dict {PACKAGE_PIN A9   IOSTANDARD LVCMOS33} [get_ports ee_scl]       ;# U16, U25 BL24C256
set_property -dict {PACKAGE_PIN B9   IOSTANDARD LVCMOS33} [get_ports ee_sda]
set_property -dict {PACKAGE_PIN K9   IOSTANDARD LVCMOS33} [get_ports fmc_scl]
set_property -dict {PACKAGE_PIN K10  IOSTANDARD LVCMOS33} [get_ports fmc_sda]
set_property -dict {PACKAGE_PIN W15  IOSTANDARD LVCMOS33} [get_ports fmc_pg_c2m]

# ---- PCIe PERST#, and three unlabeled bank-84 pins --------------------------
# PERST# is pulled up to 3.3V through 10K into a VADJ bank (guide section 20).
set_property -dict {PACKAGE_PIN F22 IOSTANDARD LVCMOS18} [get_ports pcie_perst_n]
# W14, Y13 and AA13 have wires but no net labels; on the related RK-XCKU5P-F
# they are QSFP LPMode, IntL and ModPrsL. Read with pull-ups: all three read
# high with a plug in the cage, so AA13 is not ModPrsL and W14 is not LPMode;
# Y13 may be IntL (guide sections 11 and 21).
set_property -dict {PACKAGE_PIN W14  IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports {nc84[0]}]
set_property -dict {PACKAGE_PIN Y13  IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports {nc84[1]}]
set_property -dict {PACKAGE_PIN AA13 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports {nc84[2]}]

# ---- PMODs -------------------------------------------------------------------
set_property -dict {PACKAGE_PIN D10  IOSTANDARD LVCMOS33} [get_ports {pmod[0]}]
set_property -dict {PACKAGE_PIN D9   IOSTANDARD LVCMOS33} [get_ports {pmod[1]}]
set_property -dict {PACKAGE_PIN C9   IOSTANDARD LVCMOS33} [get_ports {pmod[2]}]
set_property -dict {PACKAGE_PIN E11  IOSTANDARD LVCMOS33} [get_ports {pmod[3]}]
set_property -dict {PACKAGE_PIN D11  IOSTANDARD LVCMOS33} [get_ports {pmod[4]}]
set_property -dict {PACKAGE_PIN E10  IOSTANDARD LVCMOS33} [get_ports {pmod[5]}]
set_property -dict {PACKAGE_PIN F9   IOSTANDARD LVCMOS33} [get_ports {pmod[6]}]
set_property -dict {PACKAGE_PIN F10  IOSTANDARD LVCMOS33} [get_ports {pmod[7]}]
set_property -dict {PACKAGE_PIN J10  IOSTANDARD LVCMOS33} [get_ports {pmod[8]}]
set_property -dict {PACKAGE_PIN J9   IOSTANDARD LVCMOS33} [get_ports {pmod[9]}]
set_property -dict {PACKAGE_PIN H9   IOSTANDARD LVCMOS33} [get_ports {pmod[10]}]
set_property -dict {PACKAGE_PIN G11  IOSTANDARD LVCMOS33} [get_ports {pmod[11]}]
set_property -dict {PACKAGE_PIN J11  IOSTANDARD LVCMOS33} [get_ports {pmod[12]}]
set_property -dict {PACKAGE_PIN H11  IOSTANDARD LVCMOS33} [get_ports {pmod[13]}]
set_property -dict {PACKAGE_PIN G10  IOSTANDARD LVCMOS33} [get_ports {pmod[14]}]
set_property -dict {PACKAGE_PIN G9   IOSTANDARD LVCMOS33} [get_ports {pmod[15]}]
set_property -dict {PACKAGE_PIN AA14 IOSTANDARD LVCMOS33} [get_ports {pmod[16]}]
set_property -dict {PACKAGE_PIN Y15  IOSTANDARD LVCMOS33} [get_ports {pmod[17]}]
set_property -dict {PACKAGE_PIN AC13 IOSTANDARD LVCMOS33} [get_ports {pmod[18]}]
set_property -dict {PACKAGE_PIN AD13 IOSTANDARD LVCMOS33} [get_ports {pmod[19]}]
set_property -dict {PACKAGE_PIN AB15 IOSTANDARD LVCMOS33} [get_ports {pmod[20]}]
set_property -dict {PACKAGE_PIN AA15 IOSTANDARD LVCMOS33} [get_ports {pmod[21]}]
set_property -dict {PACKAGE_PIN AD14 IOSTANDARD LVCMOS33} [get_ports {pmod[22]}]
set_property -dict {PACKAGE_PIN AC14 IOSTANDARD LVCMOS33} [get_ports {pmod[23]}]
set_property -dict {PACKAGE_PIN K22  IOSTANDARD LVCMOS18} [get_ports {pmod[24]}]   ;# PMOD3 via TXS0108E
set_property -dict {PACKAGE_PIN K23  IOSTANDARD LVCMOS18} [get_ports {pmod[25]}]
set_property -dict {PACKAGE_PIN M26  IOSTANDARD LVCMOS18} [get_ports {pmod[26]}]
set_property -dict {PACKAGE_PIN K25  IOSTANDARD LVCMOS18} [get_ports {pmod[27]}]
set_property -dict {PACKAGE_PIN M25  IOSTANDARD LVCMOS18} [get_ports {pmod[28]}]
set_property -dict {PACKAGE_PIN K26  IOSTANDARD LVCMOS18} [get_ports {pmod[29]}]
set_property -dict {PACKAGE_PIN L25  IOSTANDARD LVCMOS18} [get_ports {pmod[30]}]
set_property -dict {PACKAGE_PIN L24  IOSTANDARD LVCMOS18} [get_ports {pmod[31]}]

# ---- micro-SD (bank 84) -------------------------------------------------------
set_property -dict {PACKAGE_PIN AE15 IOSTANDARD LVCMOS33} [get_ports sd_clk]
set_property -dict {PACKAGE_PIN AD15 IOSTANDARD LVCMOS33} [get_ports sd_cmd]
set_property -dict {PACKAGE_PIN AF13 IOSTANDARD LVCMOS33} [get_ports {sd_dat[0]}]
set_property -dict {PACKAGE_PIN AE13 IOSTANDARD LVCMOS33} [get_ports {sd_dat[1]}]
set_property -dict {PACKAGE_PIN AF15 IOSTANDARD LVCMOS33} [get_ports {sd_dat[2]}]
set_property -dict {PACKAGE_PIN AF14 IOSTANDARD LVCMOS33} [get_ports {sd_dat[3]}]

# ---- HDMI ---------------------------------------------------------------------
# ⚠ Bank 65 runs at 1.2V and carries the DDR4 address/command, so the TMDS
# pairs cannot be LVDS (an HP bank drives LVDS only at 1.8V). DIFF_SSTL12
# swings the full 1.2V; through the AC coupling into the connector's 51R
# pull-ups and the sink's 50R termination that is roughly 0.45V peak-to-peak
# per leg, inside TMDS's 0.4-0.6V. See the guide's HDMI section.
set_property -dict {PACKAGE_PIN T25 IOSTANDARD DIFF_SSTL12} [get_ports hdmi_clk_p]
set_property -dict {PACKAGE_PIN U25 IOSTANDARD DIFF_SSTL12} [get_ports hdmi_clk_n]
set_property -dict {PACKAGE_PIN N24 IOSTANDARD DIFF_SSTL12} [get_ports {hdmi_d_p[0]}]
set_property -dict {PACKAGE_PIN P24 IOSTANDARD DIFF_SSTL12} [get_ports {hdmi_d_n[0]}]
set_property -dict {PACKAGE_PIN V24 IOSTANDARD DIFF_SSTL12} [get_ports {hdmi_d_p[1]}]
set_property -dict {PACKAGE_PIN W24 IOSTANDARD DIFF_SSTL12} [get_ports {hdmi_d_n[1]}]
set_property -dict {PACKAGE_PIN V23 IOSTANDARD DIFF_SSTL12} [get_ports {hdmi_d_p[2]}]
set_property -dict {PACKAGE_PIN W23 IOSTANDARD DIFF_SSTL12} [get_ports {hdmi_d_n[2]}]
set_property -dict {PACKAGE_PIN Y16  IOSTANDARD LVCMOS33} [get_ports hdmi_out_en]
set_property -dict {PACKAGE_PIN AB16 IOSTANDARD LVCMOS33} [get_ports hdmi_hpd]

# ---- Ethernet, RTL8211EG in GMII (bank 87) -------------------------------------
set_property -dict {PACKAGE_PIN E13 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports eth_gtx_clk]
set_property -dict {PACKAGE_PIN C13 IOSTANDARD LVCMOS33} [get_ports eth_tx_clk]
set_property -dict {PACKAGE_PIN D14 IOSTANDARD LVCMOS33} [get_ports eth_rx_clk]
set_property -dict {PACKAGE_PIN E12 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[0]}]
set_property -dict {PACKAGE_PIN F13 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[1]}]
set_property -dict {PACKAGE_PIN C14 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[2]}]
set_property -dict {PACKAGE_PIN C12 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[3]}]
set_property -dict {PACKAGE_PIN B12 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[4]}]
set_property -dict {PACKAGE_PIN A12 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[5]}]
set_property -dict {PACKAGE_PIN A13 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[6]}]
set_property -dict {PACKAGE_PIN B14 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {eth_txd[7]}]
set_property -dict {PACKAGE_PIN F14 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports eth_tx_en]
set_property -dict {PACKAGE_PIN A14 IOSTANDARD LVCMOS33 SLEW FAST} [get_ports eth_tx_er]
set_property -dict {PACKAGE_PIN F12 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[0]}]
set_property -dict {PACKAGE_PIN G14 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[1]}]
set_property -dict {PACKAGE_PIN G12 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[2]}]
set_property -dict {PACKAGE_PIN H14 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[3]}]
set_property -dict {PACKAGE_PIN J15 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[4]}]
set_property -dict {PACKAGE_PIN J14 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[5]}]
set_property -dict {PACKAGE_PIN H13 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[6]}]
set_property -dict {PACKAGE_PIN J13 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[7]}]    ;# also the AN[0] strap
set_property -dict {PACKAGE_PIN H12 IOSTANDARD LVCMOS33} [get_ports eth_rx_dv]
set_property -dict {PACKAGE_PIN J12 IOSTANDARD LVCMOS33} [get_ports eth_rx_er]       ;# also the AN[1] strap
set_property -dict {PACKAGE_PIN D13 IOSTANDARD LVCMOS33} [get_ports eth_rst_n]

# ---- QSFP28 serial pins (GTY quad 225; the core's channel LOCs agree) ---------
set_property PACKAGE_PIN AA5 [get_ports {qsfp_txp[0]}]
set_property PACKAGE_PIN W5  [get_ports {qsfp_txp[1]}]
set_property PACKAGE_PIN U5  [get_ports {qsfp_txp[2]}]
set_property PACKAGE_PIN R5  [get_ports {qsfp_txp[3]}]
set_property PACKAGE_PIN Y2  [get_ports {qsfp_rxp[0]}]
set_property PACKAGE_PIN V2  [get_ports {qsfp_rxp[1]}]
set_property PACKAGE_PIN T2  [get_ports {qsfp_rxp[2]}]
set_property PACKAGE_PIN P2  [get_ports {qsfp_rxp[3]}]
