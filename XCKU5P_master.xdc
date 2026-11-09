# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# XCKU5P board (xcku5p-ffvb676-2) master constraints
#
# Derived from the vendor schematic (XCKU5P原理图.pdf, 13 sheets) and
# cross-checked against the vendor tutorial projects and the related RK-XCKU5P-F V1.2
# board (github.com/tommythorn/rk-xcku5p-f-v1.2; not pin-compatible). Every line is commented out;
# uncomment the ones your design uses and rename ports as needed.
#
# I/O bank voltages:
#   Bank 0            1.8V  (config, CONFIG_VOLTAGE 1.8)
#   Banks 64, 65      1.2V  HP (DDR4, keys, DIP switches, HDMI TMDS, 100 MHz clock)
#   Banks 66, 67      +ADJ  HP (FMC LA, PMOD3, LEDs, UARTs, 50 MHz clock, fan, PERST#)
#                     +ADJ is 1.8V or 2.5V, chosen by jumper CON3 on the power sheet.
#                     The vendor examples assume 1.8V (LVCMOS18).
#   Banks 84, 86, 87  3.3V  HD (SD card, PMOD0-2, Ethernet GMII, I2C, sensors)
#   GTY 224 PCIe x4 | 225 QSFP28 | 226/227 FMC DP0-7

#set_property CONFIG_VOLTAGE 1.8 [current_design]
#set_property CONFIG_MODE SPIx4 [current_design]
#set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
#set_property BITSTREAM.CONFIG.CONFIGRATE 51.0 [current_design]
#set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
#set_property BITSTREAM.CONFIG.UNUSEDPIN Pullup [current_design]
# Config flash: the schematic says MT25QU256, but the fitted part reads JEDEC ID 20 BB 18 = MT25QU128
# (16 MB, measured); 1.8V QSPI on the dedicated bank-0 pins; use STARTUPE3 for user access.

#------------------------------------------------------------------------------
# Clocks
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN E18  IOSTANDARD LVCMOS18} [get_ports {clk_50m}]          ;# CLK_50M  50 MHz single-ended oscillator U1
#create_clock -period 20.000 -name clk_50m [get_ports clk_50m]
#set_property -dict {PACKAGE_PIN T24  IOSTANDARD DIFF_SSTL12} [get_ports {user_clk_p}]    ;# USER1_CLK_P  100 MHz LVDS osc X1, AC-coupled, external 100R (R114). DDR4 MIG reference clock
#set_property -dict {PACKAGE_PIN U24  IOSTANDARD DIFF_SSTL12} [get_ports {user_clk_n}]    ;# USER1_CLK_N
#create_clock -period 10.000 -name user_clk [get_ports user_clk_p]
#set_property PACKAGE_PIN T7   [get_ports {gt_clk156_p}]                                  ;# GTCLK156P25M_P  156.25 MHz (schematic value reads 100M; MEASURED 156.254 MHz), GTY quad 225 MGTREFCLK1 (QSFP)
#set_property PACKAGE_PIN T6   [get_ports {gt_clk156_n}]                                  ;# GTCLK156P25M_N
#create_clock -period 6.400 -name gt_clk156 [get_ports gt_clk156_p]

#------------------------------------------------------------------------------
# LEDs LD0-LD7 (bank 67, active high via NMOS driver)
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN E16  IOSTANDARD LVCMOS18} [get_ports {led[0]}]           ;# LED0
#set_property -dict {PACKAGE_PIN E17  IOSTANDARD LVCMOS18} [get_ports {led[1]}]           ;# LED1
#set_property -dict {PACKAGE_PIN F15  IOSTANDARD LVCMOS18} [get_ports {led[2]}]           ;# LED2
#set_property -dict {PACKAGE_PIN D15  IOSTANDARD LVCMOS18} [get_ports {led[3]}]           ;# LED3
#set_property -dict {PACKAGE_PIN B16  IOSTANDARD LVCMOS18} [get_ports {led[4]}]           ;# LED4
#set_property -dict {PACKAGE_PIN D18  IOSTANDARD LVCMOS18} [get_ports {led[5]}]           ;# LED5
#set_property -dict {PACKAGE_PIN G15  IOSTANDARD LVCMOS18} [get_ports {led[6]}]           ;# LED6
#set_property -dict {PACKAGE_PIN E22  IOSTANDARD LVCMOS18} [get_ports {led[7]}]           ;# LED7

#------------------------------------------------------------------------------
# Push buttons K1-K4 (bank 65, active high, 20K pull-down)
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN T19  IOSTANDARD LVCMOS12} [get_ports {key[0]}]           ;# KEY_PL0
#set_property -dict {PACKAGE_PIN N22  IOSTANDARD LVCMOS12} [get_ports {key[1]}]           ;# KEY_PL1
#set_property -dict {PACKAGE_PIN N21  IOSTANDARD LVCMOS12} [get_ports {key[2]}]           ;# KEY_PL2
#set_property -dict {PACKAGE_PIN P19  IOSTANDARD LVCMOS12} [get_ports {key[3]}]           ;# KEY_PL3

#------------------------------------------------------------------------------
# DIP switch SW3 (bank 65, active high, 10K pull-down)
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN N19  IOSTANDARD LVCMOS12} [get_ports {sw[0]}]            ;# SW1
#set_property -dict {PACKAGE_PIN N23  IOSTANDARD LVCMOS12} [get_ports {sw[1]}]            ;# SW2
#set_property -dict {PACKAGE_PIN R21  IOSTANDARD LVCMOS12} [get_ports {sw[2]}]            ;# SW3
#set_property -dict {PACKAGE_PIN R20  IOSTANDARD LVCMOS12} [get_ports {sw[3]}]            ;# SW4

#------------------------------------------------------------------------------
# USB-UART, CP2105 dual UART (VIO = 1.8V)
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN H16  IOSTANDARD LVCMOS18} [get_ports {uart1_rxd}]        ;# UART1_PC2FPGA  PC -> FPGA (CP2105 SCI TXD)
#set_property -dict {PACKAGE_PIN G16  IOSTANDARD LVCMOS18} [get_ports {uart1_txd}]        ;# UART1_FPGA2PC  FPGA -> PC
#set_property -dict {PACKAGE_PIN H17  IOSTANDARD LVCMOS18} [get_ports {uart2_rxd}]        ;# UART2_PC2FPGA  PC -> FPGA (CP2105 ECI TXD)
#set_property -dict {PACKAGE_PIN G19  IOSTANDARD LVCMOS18} [get_ports {uart2_txd}]        ;# UART2_FPGA2PC  FPGA -> PC

#------------------------------------------------------------------------------
# DDR4, 2x MT40A256M16GE-075E = 32-bit, 1 GB (banks 64/65, 1.2V)
#   Let the DDR4 MIG IP set the I/O standards; only the pin locations are listed here.
#   System clock: user_clk_p/n (T24/U24), 100 MHz. Reset in the vendor example: KEY_PL3 (P19).
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN AD24} [get_ports {c0_ddr4_dq[0]}]                        ;# DDR4_DQ0
#set_property -dict {PACKAGE_PIN AF24} [get_ports {c0_ddr4_dq[1]}]                        ;# DDR4_DQ1
#set_property -dict {PACKAGE_PIN AB26} [get_ports {c0_ddr4_dq[2]}]                        ;# DDR4_DQ2
#set_property -dict {PACKAGE_PIN AB24} [get_ports {c0_ddr4_dq[3]}]                        ;# DDR4_DQ3
#set_property -dict {PACKAGE_PIN AC24} [get_ports {c0_ddr4_dq[4]}]                        ;# DDR4_DQ4
#set_property -dict {PACKAGE_PIN AB25} [get_ports {c0_ddr4_dq[5]}]                        ;# DDR4_DQ5
#set_property -dict {PACKAGE_PIN AF25} [get_ports {c0_ddr4_dq[6]}]                        ;# DDR4_DQ6
#set_property -dict {PACKAGE_PIN AD25} [get_ports {c0_ddr4_dq[7]}]                        ;# DDR4_DQ7
#set_property -dict {PACKAGE_PIN AD23} [get_ports {c0_ddr4_dq[8]}]                        ;# DDR4_DQ8
#set_property -dict {PACKAGE_PIN AE23} [get_ports {c0_ddr4_dq[9]}]                        ;# DDR4_DQ9
#set_property -dict {PACKAGE_PIN AD21} [get_ports {c0_ddr4_dq[10]}]                       ;# DDR4_DQ10
#set_property -dict {PACKAGE_PIN AC23} [get_ports {c0_ddr4_dq[11]}]                       ;# DDR4_DQ11
#set_property -dict {PACKAGE_PIN AC22} [get_ports {c0_ddr4_dq[12]}]                       ;# DDR4_DQ12
#set_property -dict {PACKAGE_PIN AE21} [get_ports {c0_ddr4_dq[13]}]                       ;# DDR4_DQ13
#set_property -dict {PACKAGE_PIN AB21} [get_ports {c0_ddr4_dq[14]}]                       ;# DDR4_DQ14
#set_property -dict {PACKAGE_PIN AC21} [get_ports {c0_ddr4_dq[15]}]                       ;# DDR4_DQ15
#set_property -dict {PACKAGE_PIN AF17} [get_ports {c0_ddr4_dq[16]}]                       ;# DDR4_DQ16
#set_property -dict {PACKAGE_PIN AE17} [get_ports {c0_ddr4_dq[17]}]                       ;# DDR4_DQ17
#set_property -dict {PACKAGE_PIN AC19} [get_ports {c0_ddr4_dq[18]}]                       ;# DDR4_DQ18
#set_property -dict {PACKAGE_PIN AF18} [get_ports {c0_ddr4_dq[19]}]                       ;# DDR4_DQ19
#set_property -dict {PACKAGE_PIN AF19} [get_ports {c0_ddr4_dq[20]}]                       ;# DDR4_DQ20
#set_property -dict {PACKAGE_PIN AD19} [get_ports {c0_ddr4_dq[21]}]                       ;# DDR4_DQ21
#set_property -dict {PACKAGE_PIN AE16} [get_ports {c0_ddr4_dq[22]}]                       ;# DDR4_DQ22
#set_property -dict {PACKAGE_PIN AD16} [get_ports {c0_ddr4_dq[23]}]                       ;# DDR4_DQ23
#set_property -dict {PACKAGE_PIN AB20} [get_ports {c0_ddr4_dq[24]}]                       ;# DDR4_DQ24
#set_property -dict {PACKAGE_PIN AB19} [get_ports {c0_ddr4_dq[25]}]                       ;# DDR4_DQ25
#set_property -dict {PACKAGE_PIN AA19} [get_ports {c0_ddr4_dq[26]}]                       ;# DDR4_DQ26
#set_property -dict {PACKAGE_PIN AA20} [get_ports {c0_ddr4_dq[27]}]                       ;# DDR4_DQ27
#set_property -dict {PACKAGE_PIN Y17 } [get_ports {c0_ddr4_dq[28]}]                       ;# DDR4_DQ28
#set_property -dict {PACKAGE_PIN AA17} [get_ports {c0_ddr4_dq[29]}]                       ;# DDR4_DQ29
#set_property -dict {PACKAGE_PIN Y18 } [get_ports {c0_ddr4_dq[30]}]                       ;# DDR4_DQ30
#set_property -dict {PACKAGE_PIN AA18} [get_ports {c0_ddr4_dq[31]}]                       ;# DDR4_DQ31
#set_property -dict {PACKAGE_PIN AC26} [get_ports {c0_ddr4_dqs_t[0]}]                     ;# DDR4_DQS0_P
#set_property -dict {PACKAGE_PIN AD26} [get_ports {c0_ddr4_dqs_c[0]}]                     ;# DDR4_DQS0_N
#set_property -dict {PACKAGE_PIN AA22} [get_ports {c0_ddr4_dqs_t[1]}]                     ;# DDR4_DQS1_P
#set_property -dict {PACKAGE_PIN AB22} [get_ports {c0_ddr4_dqs_c[1]}]                     ;# DDR4_DQS1_N
#set_property -dict {PACKAGE_PIN AC18} [get_ports {c0_ddr4_dqs_t[2]}]                     ;# DDR4_DQS2_P
#set_property -dict {PACKAGE_PIN AD18} [get_ports {c0_ddr4_dqs_c[2]}]                     ;# DDR4_DQS2_N
#set_property -dict {PACKAGE_PIN AB17} [get_ports {c0_ddr4_dqs_t[3]}]                     ;# DDR4_DQS3_P
#set_property -dict {PACKAGE_PIN AC17} [get_ports {c0_ddr4_dqs_c[3]}]                     ;# DDR4_DQS3_N
#set_property -dict {PACKAGE_PIN AE25} [get_ports {c0_ddr4_dm_dbi_n[0]}]                  ;# DDR4_DM0
#set_property -dict {PACKAGE_PIN AE22} [get_ports {c0_ddr4_dm_dbi_n[1]}]                  ;# DDR4_DM1
#set_property -dict {PACKAGE_PIN AD20} [get_ports {c0_ddr4_dm_dbi_n[2]}]                  ;# DDR4_DM2
#set_property -dict {PACKAGE_PIN Y20 } [get_ports {c0_ddr4_dm_dbi_n[3]}]                  ;# DDR4_DM3
#set_property -dict {PACKAGE_PIN P26 } [get_ports {c0_ddr4_adr[0]}]                       ;# DDR4_A0
#set_property -dict {PACKAGE_PIN P25 } [get_ports {c0_ddr4_adr[1]}]                       ;# DDR4_A1
#set_property -dict {PACKAGE_PIN R22 } [get_ports {c0_ddr4_adr[2]}]                       ;# DDR4_A2
#set_property -dict {PACKAGE_PIN AA24} [get_ports {c0_ddr4_adr[3]}]                       ;# DDR4_A3
#set_property -dict {PACKAGE_PIN T23 } [get_ports {c0_ddr4_adr[4]}]                       ;# DDR4_A4
#set_property -dict {PACKAGE_PIN W20 } [get_ports {c0_ddr4_adr[5]}]                       ;# DDR4_A5
#set_property -dict {PACKAGE_PIN T22 } [get_ports {c0_ddr4_adr[6]}]                       ;# DDR4_A6
#set_property -dict {PACKAGE_PIN W19 } [get_ports {c0_ddr4_adr[7]}]                       ;# DDR4_A7
#set_property -dict {PACKAGE_PIN U21 } [get_ports {c0_ddr4_adr[8]}]                       ;# DDR4_A8
#set_property -dict {PACKAGE_PIN P21 } [get_ports {c0_ddr4_adr[9]}]                       ;# DDR4_A9
#set_property -dict {PACKAGE_PIN V22 } [get_ports {c0_ddr4_adr[10]}]                      ;# DDR4_A10
#set_property -dict {PACKAGE_PIN U19 } [get_ports {c0_ddr4_adr[11]}]                      ;# DDR4_A11
#set_property -dict {PACKAGE_PIN Y25 } [get_ports {c0_ddr4_adr[12]}]                      ;# DDR4_A12
#set_property -dict {PACKAGE_PIN P20 } [get_ports {c0_ddr4_adr[13]}]                      ;# DDR4_A13
#set_property -dict {PACKAGE_PIN Y23 } [get_ports {c0_ddr4_adr[14]}]                      ;# DDR4_WE_B  A14 / WE_n
#set_property -dict {PACKAGE_PIN U26 } [get_ports {c0_ddr4_adr[15]}]                      ;# DDR4_CAS_B  A15 / CAS_n
#set_property -dict {PACKAGE_PIN V26 } [get_ports {c0_ddr4_adr[16]}]                      ;# DDR4_RAS_B  A16 / RAS_n
#set_property -dict {PACKAGE_PIN U22 } [get_ports {c0_ddr4_ba[0]}]                        ;# DDR4_BA0
#set_property -dict {PACKAGE_PIN R26 } [get_ports {c0_ddr4_ba[1]}]                        ;# DDR4_BA1
#set_property -dict {PACKAGE_PIN V21 } [get_ports {c0_ddr4_bg[0]}]                        ;# DDR4_BG0
#set_property -dict {PACKAGE_PIN W25 } [get_ports {c0_ddr4_ck_t[0]}]                      ;# DDR4_CLK_P
#set_property -dict {PACKAGE_PIN W26 } [get_ports {c0_ddr4_ck_c[0]}]                      ;# DDR4_CLK_N
#set_property -dict {PACKAGE_PIN Y22 } [get_ports {c0_ddr4_cke[0]}]                       ;# DDR4_CKE
#set_property -dict {PACKAGE_PIN Y26 } [get_ports {c0_ddr4_cs_n[0]}]                      ;# DDR4_CS_B
#set_property -dict {PACKAGE_PIN AA25} [get_ports {c0_ddr4_odt[0]}]                       ;# DDR4_ODT
#set_property -dict {PACKAGE_PIN V19 } [get_ports {c0_ddr4_act_n}]                        ;# DDR4_ACT_B
#set_property -dict {PACKAGE_PIN P23 } [get_ports {c0_ddr4_reset_n}]                      ;# DDR4_RST
#set_property -dict {PACKAGE_PIN U20 } [get_ports {c0_ddr4_par}]                          ;# DDR4_PARITY  optional
#set_property -dict {PACKAGE_PIN R23 } [get_ports {c0_ddr4_alert_n}]                      ;# DDR4_ALERT_B  optional

#------------------------------------------------------------------------------
# PCIe x4 edge connector (GTY quad 224). Lane order is reversed: lane 0 = channel 3.
#   Vendor example: XDMA Gen3 x4, PCIe block X0Y0, with explicit PACKAGE_PIN overrides.
#------------------------------------------------------------------------------
#set_property PACKAGE_PIN AB7  [get_ports {pcie_refclk_p}]                                ;# PCIE_CLK_P  100 MHz from the slot, MGTREFCLK0_224
#set_property PACKAGE_PIN AB6  [get_ports {pcie_refclk_n}]                                ;# PCIE_CLK_N
#create_clock -period 10.000 -name pcie_refclk [get_ports pcie_refclk_p]
#set_property -dict {PACKAGE_PIN F22  IOSTANDARD LVCMOS18} [get_ports {pcie_perst_n}]     ;# PCIE_RESET  PERST#, bank 66 (+ADJ)
#set_property PULLUP true [get_ports pcie_perst_n]
#set_property PACKAGE_PIN AC5  [get_ports {pci_exp_txp[0]}]                               ;# PCIE_TX0_P
#set_property PACKAGE_PIN AC4  [get_ports {pci_exp_txn[0]}]                               ;# PCIE_TX0_N
#set_property PACKAGE_PIN AB2  [get_ports {pci_exp_rxp[0]}]                               ;# PCIE_RX0_P
#set_property PACKAGE_PIN AB1  [get_ports {pci_exp_rxn[0]}]                               ;# PCIE_RX0_N
#set_property PACKAGE_PIN AD7  [get_ports {pci_exp_txp[1]}]                               ;# PCIE_TX1_P
#set_property PACKAGE_PIN AD6  [get_ports {pci_exp_txn[1]}]                               ;# PCIE_TX1_N
#set_property PACKAGE_PIN AD2  [get_ports {pci_exp_rxp[1]}]                               ;# PCIE_RX1_P
#set_property PACKAGE_PIN AD1  [get_ports {pci_exp_rxn[1]}]                               ;# PCIE_RX1_N
#set_property PACKAGE_PIN AE9  [get_ports {pci_exp_txp[2]}]                               ;# PCIE_TX2_P
#set_property PACKAGE_PIN AE8  [get_ports {pci_exp_txn[2]}]                               ;# PCIE_TX2_N
#set_property PACKAGE_PIN AE4  [get_ports {pci_exp_rxp[2]}]                               ;# PCIE_RX2_P
#set_property PACKAGE_PIN AE3  [get_ports {pci_exp_rxn[2]}]                               ;# PCIE_RX2_N
#set_property PACKAGE_PIN AF7  [get_ports {pci_exp_txp[3]}]                               ;# PCIE_TX3_P
#set_property PACKAGE_PIN AF6  [get_ports {pci_exp_txn[3]}]                               ;# PCIE_TX3_N
#set_property PACKAGE_PIN AF2  [get_ports {pci_exp_rxp[3]}]                               ;# PCIE_RX3_P
#set_property PACKAGE_PIN AF1  [get_ports {pci_exp_rxn[3]}]                               ;# PCIE_RX3_N

#------------------------------------------------------------------------------
# QSFP28 cage J14 (GTY quad 225). Reference clock: gt_clk156 (T7/T6).
#   ModSelL and LPMode are tied low; ResetL is pulled high. IntL and ModPrsL are not connected.
#   The module I2C lines are only pulled up and do not reach the FPGA.
#   On the related RK-XCKU5P-F board the sideband uses W14 (LPMode), Y13 (IntL), AA13 (ModPrsL);
#   here those three pins have unlabeled wires. Measured with pull-ups and a plug in the cage, all
#   read high: AA13 is not ModPrsL and W14 is not LPMode; Y13 may still be IntL.
#------------------------------------------------------------------------------
#set_property PACKAGE_PIN AA5  [get_ports {qsfp_txp[0]}]                                  ;# QSFP_TX1_P
#set_property PACKAGE_PIN AA4  [get_ports {qsfp_txn[0]}]                                  ;# QSFP_TX1_N
#set_property PACKAGE_PIN Y2   [get_ports {qsfp_rxp[0]}]                                  ;# QSFP_RX1_P
#set_property PACKAGE_PIN Y1   [get_ports {qsfp_rxn[0]}]                                  ;# QSFP_RX1_N
#set_property PACKAGE_PIN W5   [get_ports {qsfp_txp[1]}]                                  ;# QSFP_TX2_P
#set_property PACKAGE_PIN W4   [get_ports {qsfp_txn[1]}]                                  ;# QSFP_TX2_N
#set_property PACKAGE_PIN V2   [get_ports {qsfp_rxp[1]}]                                  ;# QSFP_RX2_P
#set_property PACKAGE_PIN V1   [get_ports {qsfp_rxn[1]}]                                  ;# QSFP_RX2_N
#set_property PACKAGE_PIN U5   [get_ports {qsfp_txp[2]}]                                  ;# QSFP_TX3_P
#set_property PACKAGE_PIN U4   [get_ports {qsfp_txn[2]}]                                  ;# QSFP_TX3_N
#set_property PACKAGE_PIN T2   [get_ports {qsfp_rxp[2]}]                                  ;# QSFP_RX3_P
#set_property PACKAGE_PIN T1   [get_ports {qsfp_rxn[2]}]                                  ;# QSFP_RX3_N
#set_property PACKAGE_PIN R5   [get_ports {qsfp_txp[3]}]                                  ;# QSFP_TX4_P
#set_property PACKAGE_PIN R4   [get_ports {qsfp_txn[3]}]                                  ;# QSFP_TX4_N
#set_property PACKAGE_PIN P2   [get_ports {qsfp_rxp[3]}]                                  ;# QSFP_RX4_P
#set_property PACKAGE_PIN P1   [get_ports {qsfp_rxn[3]}]                                  ;# QSFP_RX4_N

#------------------------------------------------------------------------------
# Micro-SD card J8 (bank 84, 3.3V, 4.7K pull-ups). No card-detect or write-protect.
#   SPI mode (vendor example): sclk = SD_CLK, mosi = SD_CMD, miso = SD_DAT0, cs_n = SD_DAT3
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN AE15 IOSTANDARD LVCMOS33} [get_ports {sd_clk}]           ;# SD_CLK
#set_property -dict {PACKAGE_PIN AD15 IOSTANDARD LVCMOS33} [get_ports {sd_cmd}]           ;# SD_CMD
#set_property -dict {PACKAGE_PIN AF13 IOSTANDARD LVCMOS33} [get_ports {sd_dat[0]}]        ;# SD_DAT0
#set_property -dict {PACKAGE_PIN AE13 IOSTANDARD LVCMOS33} [get_ports {sd_dat[1]}]        ;# SD_DAT1
#set_property -dict {PACKAGE_PIN AF15 IOSTANDARD LVCMOS33} [get_ports {sd_dat[2]}]        ;# SD_DAT2
#set_property -dict {PACKAGE_PIN AF14 IOSTANDARD LVCMOS33} [get_ports {sd_dat[3]}]        ;# SD_DAT3

#------------------------------------------------------------------------------
# HDMI output J13 (TMDS on bank 65, 1.2V, AC-coupled with 51R pull-ups to 3.3V)
#   The vendor example uses IOSTANDARD LVDS (OBUFDS). HP-bank LVDS outputs need VCCO = 1.8V but
#   bank 65 is 1.2V, so Vivado only accepts it if nothing else in the bank sets 1.2V (the example
#   sets rst_n on R20 to LVCMOS18). That clash rules out combining it with the DDR4 interface.
#   With the DDR4 in the design, use DIFF_SSTL12 instead (a legal 1.2V output); pl/board does,
#   through OSERDESE3, and builds with the MIG in the same bank.
#   DDC goes through a PCA9306 level shifter to FPGA_I2C_SCL1/SDA1, which do not reach any FPGA pin,
#   and CEC is only pulled up (schematic sheet 5): neither EDID nor CEC is reachable.
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN T25  IOSTANDARD LVDS} [get_ports {hdmi_clk_p}]           ;# HDMI1_CLK_P
#set_property -dict {PACKAGE_PIN U25  IOSTANDARD LVDS} [get_ports {hdmi_clk_n}]           ;# HDMI1_CLK_N
#set_property -dict {PACKAGE_PIN N24  IOSTANDARD LVDS} [get_ports {hdmi_d_p[0]}]          ;# HDMI1_DATA0_P
#set_property -dict {PACKAGE_PIN P24  IOSTANDARD LVDS} [get_ports {hdmi_d_n[0]}]          ;# HDMI1_DATA0_N
#set_property -dict {PACKAGE_PIN V24  IOSTANDARD LVDS} [get_ports {hdmi_d_p[1]}]          ;# HDMI1_DATA1_P
#set_property -dict {PACKAGE_PIN W24  IOSTANDARD LVDS} [get_ports {hdmi_d_n[1]}]          ;# HDMI1_DATA1_N
#set_property -dict {PACKAGE_PIN V23  IOSTANDARD LVDS} [get_ports {hdmi_d_p[2]}]          ;# HDMI1_DATA2_P
#set_property -dict {PACKAGE_PIN W23  IOSTANDARD LVDS} [get_ports {hdmi_d_n[2]}]          ;# HDMI1_DATA2_N
#set_property -dict {PACKAGE_PIN Y16  IOSTANDARD LVCMOS33} [get_ports {hdmi_out_en}]      ;# HDMI1_OUT_EN  enables the 5V supply to the connector (TPS2051) and the HPD buffer
#set_property -dict {PACKAGE_PIN AB16 IOSTANDARD LVCMOS33} [get_ports {hdmi_hpd}]         ;# HDMI1_HPD

#------------------------------------------------------------------------------
# Gigabit Ethernet, RTL8211EG in GMII mode (bank 87, 3.3V)
#   ETHPL_MDC, ETHPL_MDIO and ETHPL_COL are drawn on the PHY sheet but are not connected to any
#   FPGA pin. The PHY runs on its strap defaults, so there is no MDIO management access.
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN E13  IOSTANDARD LVCMOS33} [get_ports {eth_gtx_clk}]      ;# ETHPL_GTX_CLK  125 MHz TX clock, FPGA -> PHY
#set_property -dict {PACKAGE_PIN C13  IOSTANDARD LVCMOS33} [get_ports {eth_tx_clk}]       ;# ETHPL_TXCLK  10/100 TX clock, PHY -> FPGA
#set_property -dict {PACKAGE_PIN D14  IOSTANDARD LVCMOS33} [get_ports {eth_rx_clk}]       ;# ETHPL_RXCLK
#create_clock -period 8.000 -name eth_rx_clk [get_ports eth_rx_clk]
#set_property -dict {PACKAGE_PIN E12  IOSTANDARD LVCMOS33} [get_ports {eth_txd[0]}]       ;# ETHPL_TXD0
#set_property -dict {PACKAGE_PIN F13  IOSTANDARD LVCMOS33} [get_ports {eth_txd[1]}]       ;# ETHPL_TXD1
#set_property -dict {PACKAGE_PIN C14  IOSTANDARD LVCMOS33} [get_ports {eth_txd[2]}]       ;# ETHPL_TXD2
#set_property -dict {PACKAGE_PIN C12  IOSTANDARD LVCMOS33} [get_ports {eth_txd[3]}]       ;# ETHPL_TXD3
#set_property -dict {PACKAGE_PIN B12  IOSTANDARD LVCMOS33} [get_ports {eth_txd[4]}]       ;# ETHPL_TXD4
#set_property -dict {PACKAGE_PIN A12  IOSTANDARD LVCMOS33} [get_ports {eth_txd[5]}]       ;# ETHPL_TXD5
#set_property -dict {PACKAGE_PIN A13  IOSTANDARD LVCMOS33} [get_ports {eth_txd[6]}]       ;# ETHPL_TXD6
#set_property -dict {PACKAGE_PIN B14  IOSTANDARD LVCMOS33} [get_ports {eth_txd[7]}]       ;# ETHPL_TXD7
#set_property -dict {PACKAGE_PIN F14  IOSTANDARD LVCMOS33} [get_ports {eth_tx_en}]        ;# ETHPL_TXEN
#set_property -dict {PACKAGE_PIN A14  IOSTANDARD LVCMOS33} [get_ports {eth_tx_er}]        ;# ETHPL_TXER
#set_property -dict {PACKAGE_PIN F12  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[0]}]       ;# ETHPL_RXD0
#set_property -dict {PACKAGE_PIN G14  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[1]}]       ;# ETHPL_RXD1
#set_property -dict {PACKAGE_PIN G12  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[2]}]       ;# ETHPL_RXD2
#set_property -dict {PACKAGE_PIN H14  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[3]}]       ;# ETHPL_RXD3
#set_property -dict {PACKAGE_PIN J15  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[4]}]       ;# ETHPL_RXD4
#set_property -dict {PACKAGE_PIN J14  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[5]}]       ;# ETHPL_RXD5
#set_property -dict {PACKAGE_PIN H13  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[6]}]       ;# ETHPL_RXD6
#set_property -dict {PACKAGE_PIN J13  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[7]}]       ;# ETHPL_RXD7
#set_property -dict {PACKAGE_PIN H12  IOSTANDARD LVCMOS33} [get_ports {eth_rx_dv}]        ;# ETHPL_RXDV
#set_property -dict {PACKAGE_PIN J12  IOSTANDARD LVCMOS33} [get_ports {eth_rx_er}]        ;# ETHPL_RXER
#set_property -dict {PACKAGE_PIN D13  IOSTANDARD LVCMOS33} [get_ports {eth_rst_n}]        ;# ETHPL_RSTB

#------------------------------------------------------------------------------
# I2C
#------------------------------------------------------------------------------
# ⚠ The schematic's PL_I2C net names are CROSSED at U4 (sheet 1): net
# PL_I2C_SDA reaches U4's SCL pin and PL_I2C_SCL its SDA pin. The ports below
# follow the EEPROM's pins, not the net names.
#set_property -dict {PACKAGE_PIN W16  IOSTANDARD LVCMOS33} [get_ports {pl_i2c_scl}]       ;# net PL_I2C_SDA -> U4 SCL (pin 6)  BL24C02 EEPROM U4 (bank 84)
#set_property -dict {PACKAGE_PIN AB14 IOSTANDARD LVCMOS33} [get_ports {pl_i2c_sda}]       ;# net PL_I2C_SCL -> U4 SDA (pin 5)
# U16 answers at 0x50 (WP high) and U25 at 0x51, each with an identification
# page at 0x58 / 0x59 -- measured; never write 0x58-0x5F (user guide section 17).
#set_property -dict {PACKAGE_PIN A9   IOSTANDARD LVCMOS33} [get_ports {i2c_scl}]          ;# SCL  2x BL24C256 EEPROM U16/U25 (bank 86)
#set_property -dict {PACKAGE_PIN B9   IOSTANDARD LVCMOS33} [get_ports {i2c_sda}]          ;# SDA

#------------------------------------------------------------------------------
# On-board sensors and actuators
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN B10  IOSTANDARD LVCMOS33} [get_ports {ms5611_csb}]       ;# MS5611_CSB  barometer, SPI (MS5611 on the schematic; the fitted part behaves as an MS5607)
#set_property -dict {PACKAGE_PIN B11  IOSTANDARD LVCMOS33} [get_ports {ms5611_sclk}]      ;# MS5611_SCLK
#set_property -dict {PACKAGE_PIN C11  IOSTANDARD LVCMOS33} [get_ports {ms5611_sdi}]       ;# MS5611_SDI  FPGA -> sensor (MOSI)
#set_property -dict {PACKAGE_PIN A10  IOSTANDARD LVCMOS33} [get_ports {ms5611_sdo}]       ;# MS5611_SDO  sensor -> FPGA (MISO)
#set_property -dict {PACKAGE_PIN W13  IOSTANDARD LVCMOS33} [get_ports {ds18b20_io}]       ;# DS18B20_IO  1-Wire temperature sensor header J11
#set_property -dict {PACKAGE_PIN W12  IOSTANDARD LVCMOS33} [get_ports {beep}]             ;# BEEP  buzzer, active high
#set_property -dict {PACKAGE_PIN E15  IOSTANDARD LVCMOS18} [get_ports {fan_pwm}]          ;# FAN_PWM  4-pin fan J10, via NMOS
#set_property -dict {PACKAGE_PIN G17  IOSTANDARD LVCMOS18} [get_ports {fan_tach}]         ;# FAN_FB

#------------------------------------------------------------------------------
# PMOD headers (2x6). Odd pins 1/3/5/7 = _0.._3, even pins 2/4/6/8 = _4.._7, 9/10 GND, 11/12 +3.3V.
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN D10  IOSTANDARD LVCMOS33} [get_ports {pmod0[0]}]         ;# PMOD0_0  J1, bank 86
#set_property -dict {PACKAGE_PIN D9   IOSTANDARD LVCMOS33} [get_ports {pmod0[1]}]         ;# PMOD0_1
#set_property -dict {PACKAGE_PIN C9   IOSTANDARD LVCMOS33} [get_ports {pmod0[2]}]         ;# PMOD0_2
#set_property -dict {PACKAGE_PIN E11  IOSTANDARD LVCMOS33} [get_ports {pmod0[3]}]         ;# PMOD0_3
#set_property -dict {PACKAGE_PIN D11  IOSTANDARD LVCMOS33} [get_ports {pmod0[4]}]         ;# PMOD0_4
#set_property -dict {PACKAGE_PIN E10  IOSTANDARD LVCMOS33} [get_ports {pmod0[5]}]         ;# PMOD0_5
#set_property -dict {PACKAGE_PIN F9   IOSTANDARD LVCMOS33} [get_ports {pmod0[6]}]         ;# PMOD0_6
#set_property -dict {PACKAGE_PIN F10  IOSTANDARD LVCMOS33} [get_ports {pmod0[7]}]         ;# PMOD0_7
#set_property -dict {PACKAGE_PIN J10  IOSTANDARD LVCMOS33} [get_ports {pmod1[0]}]         ;# PMOD1_0  J2, bank 86
#set_property -dict {PACKAGE_PIN J9   IOSTANDARD LVCMOS33} [get_ports {pmod1[1]}]         ;# PMOD1_1
#set_property -dict {PACKAGE_PIN H9   IOSTANDARD LVCMOS33} [get_ports {pmod1[2]}]         ;# PMOD1_2
#set_property -dict {PACKAGE_PIN G11  IOSTANDARD LVCMOS33} [get_ports {pmod1[3]}]         ;# PMOD1_3
#set_property -dict {PACKAGE_PIN J11  IOSTANDARD LVCMOS33} [get_ports {pmod1[4]}]         ;# PMOD1_4
#set_property -dict {PACKAGE_PIN H11  IOSTANDARD LVCMOS33} [get_ports {pmod1[5]}]         ;# PMOD1_5
#set_property -dict {PACKAGE_PIN G10  IOSTANDARD LVCMOS33} [get_ports {pmod1[6]}]         ;# PMOD1_6
#set_property -dict {PACKAGE_PIN G9   IOSTANDARD LVCMOS33} [get_ports {pmod1[7]}]         ;# PMOD1_7
#set_property -dict {PACKAGE_PIN AA14 IOSTANDARD LVCMOS33} [get_ports {pmod2[0]}]         ;# PMOD2_0  J3, bank 84
#set_property -dict {PACKAGE_PIN Y15  IOSTANDARD LVCMOS33} [get_ports {pmod2[1]}]         ;# PMOD2_1
#set_property -dict {PACKAGE_PIN AC13 IOSTANDARD LVCMOS33} [get_ports {pmod2[2]}]         ;# PMOD2_2
#set_property -dict {PACKAGE_PIN AD13 IOSTANDARD LVCMOS33} [get_ports {pmod2[3]}]         ;# PMOD2_3
#set_property -dict {PACKAGE_PIN AB15 IOSTANDARD LVCMOS33} [get_ports {pmod2[4]}]         ;# PMOD2_4
#set_property -dict {PACKAGE_PIN AA15 IOSTANDARD LVCMOS33} [get_ports {pmod2[5]}]         ;# PMOD2_5
#set_property -dict {PACKAGE_PIN AD14 IOSTANDARD LVCMOS33} [get_ports {pmod2[6]}]         ;# PMOD2_6
#set_property -dict {PACKAGE_PIN AC14 IOSTANDARD LVCMOS33} [get_ports {pmod2[7]}]         ;# PMOD2_7
#set_property -dict {PACKAGE_PIN K22  IOSTANDARD LVCMOS18} [get_ports {pmod3[0]}]         ;# PMOD3_0_LS  J12, bank 66 through a TXS0108E level shifter (+ADJ to 3.3V)
#set_property -dict {PACKAGE_PIN K23  IOSTANDARD LVCMOS18} [get_ports {pmod3[1]}]         ;# PMOD3_1_LS
#set_property -dict {PACKAGE_PIN M26  IOSTANDARD LVCMOS18} [get_ports {pmod3[2]}]         ;# PMOD3_2_LS
#set_property -dict {PACKAGE_PIN K25  IOSTANDARD LVCMOS18} [get_ports {pmod3[3]}]         ;# PMOD3_3_LS
#set_property -dict {PACKAGE_PIN M25  IOSTANDARD LVCMOS18} [get_ports {pmod3[4]}]         ;# PMOD3_4_LS
#set_property -dict {PACKAGE_PIN K26  IOSTANDARD LVCMOS18} [get_ports {pmod3[5]}]         ;# PMOD3_5_LS
#set_property -dict {PACKAGE_PIN L25  IOSTANDARD LVCMOS18} [get_ports {pmod3[6]}]         ;# PMOD3_6_LS
#set_property -dict {PACKAGE_PIN L24  IOSTANDARD LVCMOS18} [get_ports {pmod3[7]}]         ;# PMOD3_7_LS

#------------------------------------------------------------------------------
# FMC J5 (HPC footprint). Only the LPC signal set is wired: LA00-LA33, CLK0/1_M2C, DP0-DP7.
#   LA pairs are on banks 66/67 at +ADJ (VADJ). HA and HB are not connected.
#------------------------------------------------------------------------------
#set_property -dict {PACKAGE_PIN J23  IOSTANDARD LVDS} [get_ports {fmc_clk0_m2c_p}]       ;# FMC_CLK0_P
#set_property -dict {PACKAGE_PIN J24  IOSTANDARD LVDS} [get_ports {fmc_clk0_m2c_n}]       ;# FMC_CLK0_N
#set_property -dict {PACKAGE_PIN H23  IOSTANDARD LVDS} [get_ports {fmc_clk1_m2c_p}]       ;# FMC_CLK1_P
#set_property -dict {PACKAGE_PIN H24  IOSTANDARD LVDS} [get_ports {fmc_clk1_m2c_n}]       ;# FMC_CLK1_N
#set_property -dict {PACKAGE_PIN G24  IOSTANDARD LVCMOS18} [get_ports {fmc_la00_p}]       ;# FMC_L00_P
#set_property -dict {PACKAGE_PIN G25  IOSTANDARD LVCMOS18} [get_ports {fmc_la00_n}]       ;# FMC_L00_N
#set_property -dict {PACKAGE_PIN D19  IOSTANDARD LVCMOS18} [get_ports {fmc_la01_p}]       ;# FMC_LP01_P
#set_property -dict {PACKAGE_PIN D20  IOSTANDARD LVCMOS18} [get_ports {fmc_la01_n}]       ;# FMC_LP01_N
#set_property -dict {PACKAGE_PIN E25  IOSTANDARD LVCMOS18} [get_ports {fmc_la02_p}]       ;# FMC_L02_P
#set_property -dict {PACKAGE_PIN E26  IOSTANDARD LVCMOS18} [get_ports {fmc_la02_n}]       ;# FMC_L02_N
#set_property -dict {PACKAGE_PIN E21  IOSTANDARD LVCMOS18} [get_ports {fmc_la03_p}]       ;# FMC_L03_P
#set_property -dict {PACKAGE_PIN D21  IOSTANDARD LVCMOS18} [get_ports {fmc_la03_n}]       ;# FMC_L03_N
#set_property -dict {PACKAGE_PIN H26  IOSTANDARD LVCMOS18} [get_ports {fmc_la04_p}]       ;# FMC_L04_P
#set_property -dict {PACKAGE_PIN G26  IOSTANDARD LVCMOS18} [get_ports {fmc_la04_n}]       ;# FMC_L04_N
#set_property -dict {PACKAGE_PIN A22  IOSTANDARD LVCMOS18} [get_ports {fmc_la05_p}]       ;# FMC_L05_P
#set_property -dict {PACKAGE_PIN A23  IOSTANDARD LVCMOS18} [get_ports {fmc_la05_n}]       ;# FMC_L05_N
#set_property -dict {PACKAGE_PIN C21  IOSTANDARD LVCMOS18} [get_ports {fmc_la06_p}]       ;# FMC_L06_P
#set_property -dict {PACKAGE_PIN B21  IOSTANDARD LVCMOS18} [get_ports {fmc_la06_n}]       ;# FMC_L06_N
#set_property -dict {PACKAGE_PIN D23  IOSTANDARD LVCMOS18} [get_ports {fmc_la07_p}]       ;# FMC_L07_P
#set_property -dict {PACKAGE_PIN C24  IOSTANDARD LVCMOS18} [get_ports {fmc_la07_n}]       ;# FMC_L07_N
#set_property -dict {PACKAGE_PIN A19  IOSTANDARD LVCMOS18} [get_ports {fmc_la08_p}]       ;# FMC_L08_P
#set_property -dict {PACKAGE_PIN A20  IOSTANDARD LVCMOS18} [get_ports {fmc_la08_n}]       ;# FMC_L08_N
#set_property -dict {PACKAGE_PIN D24  IOSTANDARD LVCMOS18} [get_ports {fmc_la09_p}]       ;# FMC_L09_P
#set_property -dict {PACKAGE_PIN D25  IOSTANDARD LVCMOS18} [get_ports {fmc_la09_n}]       ;# FMC_L09_N
#set_property -dict {PACKAGE_PIN D26  IOSTANDARD LVCMOS18} [get_ports {fmc_la10_p}]       ;# FMC_L10_P
#set_property -dict {PACKAGE_PIN C26  IOSTANDARD LVCMOS18} [get_ports {fmc_la10_n}]       ;# FMC_L10_N
#set_property -dict {PACKAGE_PIN F24  IOSTANDARD LVCMOS18} [get_ports {fmc_la11_p}]       ;# FMC_L11_P
#set_property -dict {PACKAGE_PIN F25  IOSTANDARD LVCMOS18} [get_ports {fmc_la11_n}]       ;# FMC_L11_N
#set_property -dict {PACKAGE_PIN A17  IOSTANDARD LVCMOS18} [get_ports {fmc_la12_p}]       ;# FMC_L12_P
#set_property -dict {PACKAGE_PIN A18  IOSTANDARD LVCMOS18} [get_ports {fmc_la12_n}]       ;# FMC_L12_N
#set_property -dict {PACKAGE_PIN B15  IOSTANDARD LVCMOS18} [get_ports {fmc_la13_p}]       ;# FMC_L13_P
#set_property -dict {PACKAGE_PIN A15  IOSTANDARD LVCMOS18} [get_ports {fmc_la13_n}]       ;# FMC_L13_N
#set_property -dict {PACKAGE_PIN J19  IOSTANDARD LVCMOS18} [get_ports {fmc_la14_p}]       ;# FMC_L14_P
#set_property -dict {PACKAGE_PIN J20  IOSTANDARD LVCMOS18} [get_ports {fmc_la14_n}]       ;# FMC_L14_N
#set_property -dict {PACKAGE_PIN J25  IOSTANDARD LVCMOS18} [get_ports {fmc_la15_p}]       ;# FMC_L15_P
#set_property -dict {PACKAGE_PIN J26  IOSTANDARD LVCMOS18} [get_ports {fmc_la15_n}]       ;# FMC_L15_N
#set_property -dict {PACKAGE_PIN C17  IOSTANDARD LVCMOS18} [get_ports {fmc_la16_p}]       ;# FMC_L16_P
#set_property -dict {PACKAGE_PIN B17  IOSTANDARD LVCMOS18} [get_ports {fmc_la16_n}]       ;# FMC_L16_N
#set_property -dict {PACKAGE_PIN C18  IOSTANDARD LVCMOS18} [get_ports {fmc_la17_p}]       ;# FMC_L17_P
#set_property -dict {PACKAGE_PIN C19  IOSTANDARD LVCMOS18} [get_ports {fmc_la17_n}]       ;# FMC_L17_N
#set_property -dict {PACKAGE_PIN B19  IOSTANDARD LVCMOS18} [get_ports {fmc_la18_p}]       ;# FMC_L18_P
#set_property -dict {PACKAGE_PIN B20  IOSTANDARD LVCMOS18} [get_ports {fmc_la18_n}]       ;# FMC_L18_N
#set_property -dict {PACKAGE_PIN A24  IOSTANDARD LVCMOS18} [get_ports {fmc_la19_p}]       ;# FMC_L19_P
#set_property -dict {PACKAGE_PIN A25  IOSTANDARD LVCMOS18} [get_ports {fmc_la19_n}]       ;# FMC_L19_N
#set_property -dict {PACKAGE_PIN L18  IOSTANDARD LVCMOS18} [get_ports {fmc_la20_p}]       ;# FMC_L20_P
#set_property -dict {PACKAGE_PIN K18  IOSTANDARD LVCMOS18} [get_ports {fmc_la20_n}]       ;# FMC_L20_N
#set_property -dict {PACKAGE_PIN B25  IOSTANDARD LVCMOS18} [get_ports {fmc_la21_p}]       ;# FMC_L21_P
#set_property -dict {PACKAGE_PIN B26  IOSTANDARD LVCMOS18} [get_ports {fmc_la21_n}]       ;# FMC_L21_N
#set_property -dict {PACKAGE_PIN C22  IOSTANDARD LVCMOS18} [get_ports {fmc_la22_p}]       ;# FMC_L22_P
#set_property -dict {PACKAGE_PIN B22  IOSTANDARD LVCMOS18} [get_ports {fmc_la22_n}]       ;# FMC_L22_N
#set_property -dict {PACKAGE_PIN F23  IOSTANDARD LVCMOS18} [get_ports {fmc_la23_p}]       ;# FMC_L23_P
#set_property -dict {PACKAGE_PIN E23  IOSTANDARD LVCMOS18} [get_ports {fmc_la23_n}]       ;# FMC_L23_N
#set_property -dict {PACKAGE_PIN C23  IOSTANDARD LVCMOS18} [get_ports {fmc_la24_p}]       ;# FMC_L24_P
#set_property -dict {PACKAGE_PIN B24  IOSTANDARD LVCMOS18} [get_ports {fmc_la24_n}]       ;# FMC_L24_N
#set_property -dict {PACKAGE_PIN F20  IOSTANDARD LVCMOS18} [get_ports {fmc_la25_p}]       ;# FMC_L25_P
#set_property -dict {PACKAGE_PIN E20  IOSTANDARD LVCMOS18} [get_ports {fmc_la25_n}]       ;# FMC_L25_N
#set_property -dict {PACKAGE_PIN M19  IOSTANDARD LVCMOS18} [get_ports {fmc_la26_p}]       ;# FMC_L26_P
#set_property -dict {PACKAGE_PIN L19  IOSTANDARD LVCMOS18} [get_ports {fmc_la26_n}]       ;# FMC_L26_N
#set_property -dict {PACKAGE_PIN F18  IOSTANDARD LVCMOS18} [get_ports {fmc_la27_p}]       ;# FMC_L27_P
#set_property -dict {PACKAGE_PIN F19  IOSTANDARD LVCMOS18} [get_ports {fmc_la27_n}]       ;# FMC_L27_N
#set_property -dict {PACKAGE_PIN H21  IOSTANDARD LVCMOS18} [get_ports {fmc_la28_p}]       ;# FMC_L28_P
#set_property -dict {PACKAGE_PIN H22  IOSTANDARD LVCMOS18} [get_ports {fmc_la28_n}]       ;# FMC_L28_N
#set_property -dict {PACKAGE_PIN M20  IOSTANDARD LVCMOS18} [get_ports {fmc_la29_p}]       ;# FMC_L29_P
#set_property -dict {PACKAGE_PIN M21  IOSTANDARD LVCMOS18} [get_ports {fmc_la29_n}]       ;# FMC_L29_N
#set_property -dict {PACKAGE_PIN D16  IOSTANDARD LVCMOS18} [get_ports {fmc_la30_p}]       ;# FMC_L30_P
#set_property -dict {PACKAGE_PIN C16  IOSTANDARD LVCMOS18} [get_ports {fmc_la30_n}]       ;# FMC_L30_N
#set_property -dict {PACKAGE_PIN K21  IOSTANDARD LVCMOS18} [get_ports {fmc_la31_p}]       ;# FMC_L31_P
#set_property -dict {PACKAGE_PIN J21  IOSTANDARD LVCMOS18} [get_ports {fmc_la31_n}]       ;# FMC_L31_N
#set_property -dict {PACKAGE_PIN G20  IOSTANDARD LVCMOS18} [get_ports {fmc_la32_p}]       ;# FMC_L32_P
#set_property -dict {PACKAGE_PIN G21  IOSTANDARD LVCMOS18} [get_ports {fmc_la32_n}]       ;# FMC_L32_N
#set_property -dict {PACKAGE_PIN H18  IOSTANDARD LVCMOS18} [get_ports {fmc_la33_p}]       ;# FMC_L33_P
#set_property -dict {PACKAGE_PIN H19  IOSTANDARD LVCMOS18} [get_ports {fmc_la33_n}]       ;# FMC_L33_N
#set_property -dict {PACKAGE_PIN K9   IOSTANDARD LVCMOS33} [get_ports {fmc_scl}]          ;# FMC_SCL  bank 86
#set_property -dict {PACKAGE_PIN K10  IOSTANDARD LVCMOS33} [get_ports {fmc_sda}]          ;# FMC_SDA
#set_property -dict {PACKAGE_PIN W15  IOSTANDARD LVCMOS33} [get_ports {fmc_pg_c2m}]       ;# FMC_PWRGD  PG_C2M, bank 84. FMC_PRSNT is not routed to the FPGA
#set_property PACKAGE_PIN M7   [get_ports {fmc_gbtclk0_m2c_p}]                            ;# FMC_GTY_CLK_0_P  GBTCLK0_M2C, MGTREFCLK1_226
#set_property PACKAGE_PIN M6   [get_ports {fmc_gbtclk0_m2c_n}]                            ;# FMC_GTY_CLK_0_N
#set_property PACKAGE_PIN K7   [get_ports {fmc_gbtclk1_m2c_p}]                            ;# FMC_GTY_CLK_1_P  GBTCLK1_M2C, MGTREFCLK0_227
#set_property PACKAGE_PIN K6   [get_ports {fmc_gbtclk1_m2c_n}]                            ;# FMC_GTY_CLK_1_N
#set_property PACKAGE_PIN B7   [get_ports {fmc_dp_c2m_p[0]}]                              ;# FMC_GTY_TX0_P  DP0_C2M, quad 227
#set_property PACKAGE_PIN B6   [get_ports {fmc_dp_c2m_n[0]}]                              ;# FMC_GTY_TX0_N
#set_property PACKAGE_PIN A4   [get_ports {fmc_dp_m2c_p[0]}]                              ;# FMC_GTY_RX0_P  DP0_M2C
#set_property PACKAGE_PIN A3   [get_ports {fmc_dp_m2c_n[0]}]                              ;# FMC_GTY_RX0_N
#set_property PACKAGE_PIN D7   [get_ports {fmc_dp_c2m_p[1]}]                              ;# FMC_GTY_TX1_P  DP1_C2M, quad 227
#set_property PACKAGE_PIN D6   [get_ports {fmc_dp_c2m_n[1]}]                              ;# FMC_GTY_TX1_N
#set_property PACKAGE_PIN B2   [get_ports {fmc_dp_m2c_p[1]}]                              ;# FMC_GTY_RX1_P  DP1_M2C
#set_property PACKAGE_PIN B1   [get_ports {fmc_dp_m2c_n[1]}]                              ;# FMC_GTY_RX1_N
#set_property PACKAGE_PIN E5   [get_ports {fmc_dp_c2m_p[2]}]                              ;# FMC_GTY_TX2_P  DP2_C2M, quad 227
#set_property PACKAGE_PIN E4   [get_ports {fmc_dp_c2m_n[2]}]                              ;# FMC_GTY_TX2_N
#set_property PACKAGE_PIN C4   [get_ports {fmc_dp_m2c_p[2]}]                              ;# FMC_GTY_RX2_P  DP2_M2C
#set_property PACKAGE_PIN C3   [get_ports {fmc_dp_m2c_n[2]}]                              ;# FMC_GTY_RX2_N
#set_property PACKAGE_PIN F7   [get_ports {fmc_dp_c2m_p[3]}]                              ;# FMC_GTY_TX3_P  DP3_C2M, quad 227
#set_property PACKAGE_PIN F6   [get_ports {fmc_dp_c2m_n[3]}]                              ;# FMC_GTY_TX3_N
#set_property PACKAGE_PIN D2   [get_ports {fmc_dp_m2c_p[3]}]                              ;# FMC_GTY_RX3_P  DP3_M2C
#set_property PACKAGE_PIN D1   [get_ports {fmc_dp_m2c_n[3]}]                              ;# FMC_GTY_RX3_N
#set_property PACKAGE_PIN G5   [get_ports {fmc_dp_c2m_p[4]}]                              ;# FMC_GTY_TX4_P  DP4_C2M, quad 226
#set_property PACKAGE_PIN G4   [get_ports {fmc_dp_c2m_n[4]}]                              ;# FMC_GTY_TX4_N
#set_property PACKAGE_PIN F2   [get_ports {fmc_dp_m2c_p[4]}]                              ;# FMC_GTY_RX4_P  DP4_M2C
#set_property PACKAGE_PIN F1   [get_ports {fmc_dp_m2c_n[4]}]                              ;# FMC_GTY_RX4_N
#set_property PACKAGE_PIN J5   [get_ports {fmc_dp_c2m_p[5]}]                              ;# FMC_GTY_TX5_P  DP5_C2M, quad 226
#set_property PACKAGE_PIN J4   [get_ports {fmc_dp_c2m_n[5]}]                              ;# FMC_GTY_TX5_N
#set_property PACKAGE_PIN H2   [get_ports {fmc_dp_m2c_p[5]}]                              ;# FMC_GTY_RX5_P  DP5_M2C
#set_property PACKAGE_PIN H1   [get_ports {fmc_dp_m2c_n[5]}]                              ;# FMC_GTY_RX5_N
#set_property PACKAGE_PIN L5   [get_ports {fmc_dp_c2m_p[6]}]                              ;# FMC_GTY_TX6_P  DP6_C2M, quad 226
#set_property PACKAGE_PIN L4   [get_ports {fmc_dp_c2m_n[6]}]                              ;# FMC_GTY_TX6_N
#set_property PACKAGE_PIN K2   [get_ports {fmc_dp_m2c_p[6]}]                              ;# FMC_GTY_RX6_P  DP6_M2C
#set_property PACKAGE_PIN K1   [get_ports {fmc_dp_m2c_n[6]}]                              ;# FMC_GTY_RX6_N
#set_property PACKAGE_PIN N5   [get_ports {fmc_dp_c2m_p[7]}]                              ;# FMC_GTY_TX7_P  DP7_C2M, quad 226
#set_property PACKAGE_PIN N4   [get_ports {fmc_dp_c2m_n[7]}]                              ;# FMC_GTY_TX7_N
#set_property PACKAGE_PIN M2   [get_ports {fmc_dp_m2c_p[7]}]                              ;# FMC_GTY_RX7_P  DP7_M2C
#set_property PACKAGE_PIN M1   [get_ports {fmc_dp_m2c_n[7]}]                              ;# FMC_GTY_RX7_N
