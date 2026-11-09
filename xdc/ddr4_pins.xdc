# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# The DDR4 pins, for a design whose MIG uses the IP's default port names
# (c0_ddr4_*, c0_sys_clk_p/n). Read in place by a project's build, so the
# locations live in one file for every design on this board.
#
# LOCATIONS ONLY: the MIG sets the I/O standards for these pins, and a
# standard declared twice is a conflict rather than a confirmation.
#
# DDR4_PARITY (U20) and DDR4_ALERT_B (R23) are wired on the board but the
# shared MIG configuration (ip/ddr4_ku5p.tcl) does not use them, so they are
# deliberately absent: a constraint on a port that does not exist is an error.
#
# Extracted from XCKU5P_master.xdc; see doc/XCKU5P_User_Guide.md section 9.
set_property -dict {PACKAGE_PIN T24 } [get_ports {c0_sys_clk_p}]    ;# USER1_CLK_P  100 MHz LVDS osc X1, AC-coupled, external 100R (R114). DDR4 MIG reference clock
set_property -dict {PACKAGE_PIN U24 } [get_ports {c0_sys_clk_n}]    ;# USER1_CLK_N
set_property -dict {PACKAGE_PIN AD24} [get_ports {c0_ddr4_dq[0]}]                        ;# DDR4_DQ0
set_property -dict {PACKAGE_PIN AF24} [get_ports {c0_ddr4_dq[1]}]                        ;# DDR4_DQ1
set_property -dict {PACKAGE_PIN AB26} [get_ports {c0_ddr4_dq[2]}]                        ;# DDR4_DQ2
set_property -dict {PACKAGE_PIN AB24} [get_ports {c0_ddr4_dq[3]}]                        ;# DDR4_DQ3
set_property -dict {PACKAGE_PIN AC24} [get_ports {c0_ddr4_dq[4]}]                        ;# DDR4_DQ4
set_property -dict {PACKAGE_PIN AB25} [get_ports {c0_ddr4_dq[5]}]                        ;# DDR4_DQ5
set_property -dict {PACKAGE_PIN AF25} [get_ports {c0_ddr4_dq[6]}]                        ;# DDR4_DQ6
set_property -dict {PACKAGE_PIN AD25} [get_ports {c0_ddr4_dq[7]}]                        ;# DDR4_DQ7
set_property -dict {PACKAGE_PIN AD23} [get_ports {c0_ddr4_dq[8]}]                        ;# DDR4_DQ8
set_property -dict {PACKAGE_PIN AE23} [get_ports {c0_ddr4_dq[9]}]                        ;# DDR4_DQ9
set_property -dict {PACKAGE_PIN AD21} [get_ports {c0_ddr4_dq[10]}]                       ;# DDR4_DQ10
set_property -dict {PACKAGE_PIN AC23} [get_ports {c0_ddr4_dq[11]}]                       ;# DDR4_DQ11
set_property -dict {PACKAGE_PIN AC22} [get_ports {c0_ddr4_dq[12]}]                       ;# DDR4_DQ12
set_property -dict {PACKAGE_PIN AE21} [get_ports {c0_ddr4_dq[13]}]                       ;# DDR4_DQ13
set_property -dict {PACKAGE_PIN AB21} [get_ports {c0_ddr4_dq[14]}]                       ;# DDR4_DQ14
set_property -dict {PACKAGE_PIN AC21} [get_ports {c0_ddr4_dq[15]}]                       ;# DDR4_DQ15
set_property -dict {PACKAGE_PIN AF17} [get_ports {c0_ddr4_dq[16]}]                       ;# DDR4_DQ16
set_property -dict {PACKAGE_PIN AE17} [get_ports {c0_ddr4_dq[17]}]                       ;# DDR4_DQ17
set_property -dict {PACKAGE_PIN AC19} [get_ports {c0_ddr4_dq[18]}]                       ;# DDR4_DQ18
set_property -dict {PACKAGE_PIN AF18} [get_ports {c0_ddr4_dq[19]}]                       ;# DDR4_DQ19
set_property -dict {PACKAGE_PIN AF19} [get_ports {c0_ddr4_dq[20]}]                       ;# DDR4_DQ20
set_property -dict {PACKAGE_PIN AD19} [get_ports {c0_ddr4_dq[21]}]                       ;# DDR4_DQ21
set_property -dict {PACKAGE_PIN AE16} [get_ports {c0_ddr4_dq[22]}]                       ;# DDR4_DQ22
set_property -dict {PACKAGE_PIN AD16} [get_ports {c0_ddr4_dq[23]}]                       ;# DDR4_DQ23
set_property -dict {PACKAGE_PIN AB20} [get_ports {c0_ddr4_dq[24]}]                       ;# DDR4_DQ24
set_property -dict {PACKAGE_PIN AB19} [get_ports {c0_ddr4_dq[25]}]                       ;# DDR4_DQ25
set_property -dict {PACKAGE_PIN AA19} [get_ports {c0_ddr4_dq[26]}]                       ;# DDR4_DQ26
set_property -dict {PACKAGE_PIN AA20} [get_ports {c0_ddr4_dq[27]}]                       ;# DDR4_DQ27
set_property -dict {PACKAGE_PIN Y17 } [get_ports {c0_ddr4_dq[28]}]                       ;# DDR4_DQ28
set_property -dict {PACKAGE_PIN AA17} [get_ports {c0_ddr4_dq[29]}]                       ;# DDR4_DQ29
set_property -dict {PACKAGE_PIN Y18 } [get_ports {c0_ddr4_dq[30]}]                       ;# DDR4_DQ30
set_property -dict {PACKAGE_PIN AA18} [get_ports {c0_ddr4_dq[31]}]                       ;# DDR4_DQ31
set_property -dict {PACKAGE_PIN AC26} [get_ports {c0_ddr4_dqs_t[0]}]                     ;# DDR4_DQS0_P
set_property -dict {PACKAGE_PIN AD26} [get_ports {c0_ddr4_dqs_c[0]}]                     ;# DDR4_DQS0_N
set_property -dict {PACKAGE_PIN AA22} [get_ports {c0_ddr4_dqs_t[1]}]                     ;# DDR4_DQS1_P
set_property -dict {PACKAGE_PIN AB22} [get_ports {c0_ddr4_dqs_c[1]}]                     ;# DDR4_DQS1_N
set_property -dict {PACKAGE_PIN AC18} [get_ports {c0_ddr4_dqs_t[2]}]                     ;# DDR4_DQS2_P
set_property -dict {PACKAGE_PIN AD18} [get_ports {c0_ddr4_dqs_c[2]}]                     ;# DDR4_DQS2_N
set_property -dict {PACKAGE_PIN AB17} [get_ports {c0_ddr4_dqs_t[3]}]                     ;# DDR4_DQS3_P
set_property -dict {PACKAGE_PIN AC17} [get_ports {c0_ddr4_dqs_c[3]}]                     ;# DDR4_DQS3_N
set_property -dict {PACKAGE_PIN AE25} [get_ports {c0_ddr4_dm_dbi_n[0]}]                  ;# DDR4_DM0
set_property -dict {PACKAGE_PIN AE22} [get_ports {c0_ddr4_dm_dbi_n[1]}]                  ;# DDR4_DM1
set_property -dict {PACKAGE_PIN AD20} [get_ports {c0_ddr4_dm_dbi_n[2]}]                  ;# DDR4_DM2
set_property -dict {PACKAGE_PIN Y20 } [get_ports {c0_ddr4_dm_dbi_n[3]}]                  ;# DDR4_DM3
set_property -dict {PACKAGE_PIN P26 } [get_ports {c0_ddr4_adr[0]}]                       ;# DDR4_A0
set_property -dict {PACKAGE_PIN P25 } [get_ports {c0_ddr4_adr[1]}]                       ;# DDR4_A1
set_property -dict {PACKAGE_PIN R22 } [get_ports {c0_ddr4_adr[2]}]                       ;# DDR4_A2
set_property -dict {PACKAGE_PIN AA24} [get_ports {c0_ddr4_adr[3]}]                       ;# DDR4_A3
set_property -dict {PACKAGE_PIN T23 } [get_ports {c0_ddr4_adr[4]}]                       ;# DDR4_A4
set_property -dict {PACKAGE_PIN W20 } [get_ports {c0_ddr4_adr[5]}]                       ;# DDR4_A5
set_property -dict {PACKAGE_PIN T22 } [get_ports {c0_ddr4_adr[6]}]                       ;# DDR4_A6
set_property -dict {PACKAGE_PIN W19 } [get_ports {c0_ddr4_adr[7]}]                       ;# DDR4_A7
set_property -dict {PACKAGE_PIN U21 } [get_ports {c0_ddr4_adr[8]}]                       ;# DDR4_A8
set_property -dict {PACKAGE_PIN P21 } [get_ports {c0_ddr4_adr[9]}]                       ;# DDR4_A9
set_property -dict {PACKAGE_PIN V22 } [get_ports {c0_ddr4_adr[10]}]                      ;# DDR4_A10
set_property -dict {PACKAGE_PIN U19 } [get_ports {c0_ddr4_adr[11]}]                      ;# DDR4_A11
set_property -dict {PACKAGE_PIN Y25 } [get_ports {c0_ddr4_adr[12]}]                      ;# DDR4_A12
set_property -dict {PACKAGE_PIN P20 } [get_ports {c0_ddr4_adr[13]}]                      ;# DDR4_A13
set_property -dict {PACKAGE_PIN Y23 } [get_ports {c0_ddr4_adr[14]}]                      ;# DDR4_WE_B  A14 / WE_n
set_property -dict {PACKAGE_PIN U26 } [get_ports {c0_ddr4_adr[15]}]                      ;# DDR4_CAS_B  A15 / CAS_n
set_property -dict {PACKAGE_PIN V26 } [get_ports {c0_ddr4_adr[16]}]                      ;# DDR4_RAS_B  A16 / RAS_n
set_property -dict {PACKAGE_PIN U22 } [get_ports {c0_ddr4_ba[0]}]                        ;# DDR4_BA0
set_property -dict {PACKAGE_PIN R26 } [get_ports {c0_ddr4_ba[1]}]                        ;# DDR4_BA1
set_property -dict {PACKAGE_PIN V21 } [get_ports {c0_ddr4_bg[0]}]                        ;# DDR4_BG0
set_property -dict {PACKAGE_PIN W25 } [get_ports {c0_ddr4_ck_t[0]}]                      ;# DDR4_CLK_P
set_property -dict {PACKAGE_PIN W26 } [get_ports {c0_ddr4_ck_c[0]}]                      ;# DDR4_CLK_N
set_property -dict {PACKAGE_PIN Y22 } [get_ports {c0_ddr4_cke[0]}]                       ;# DDR4_CKE
set_property -dict {PACKAGE_PIN Y26 } [get_ports {c0_ddr4_cs_n[0]}]                      ;# DDR4_CS_B
set_property -dict {PACKAGE_PIN AA25} [get_ports {c0_ddr4_odt[0]}]                       ;# DDR4_ODT
set_property -dict {PACKAGE_PIN V19 } [get_ports {c0_ddr4_act_n}]                        ;# DDR4_ACT_B
set_property -dict {PACKAGE_PIN P23 } [get_ports {c0_ddr4_reset_n}]                      ;# DDR4_RST
