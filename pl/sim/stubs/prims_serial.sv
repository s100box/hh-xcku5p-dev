// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// Simulation models of the Xilinx primitives the serial-peripheral blocks use
// (ku5p_qspi, ku5p_sysmon). Behavioral only: ports and parameters match the
// UltraScale+ library, so the same RTL synthesizes against the real ones;
// SYSMONE4's DRP_LATENCY is the one model-only parameter (the RTL leaves it
// at its default).
//
// STARTUPE3  the configuration interface AND the flash behind it: an
//            spi_flash_model (pl/sim/models/spi_flash_model.sv, which must be
//            in the file list) on CCLK = USRCCLKO, FCS_B = FCSBO, D00..D03
//            = DO/DTS, with DI reading the pins (pulled up). The first three
//            USRCCLKO cycles do not reach CCLK, as on the silicon after
//            configuration. EOS rises at 100 ns. CCLK and D01 each have 2 ns
//            of path delay. Checker (errs): while FCS_B is low, DTS must be
//            4'b0010 (D01 an input, the rest driven) with W#/HOLD# high, and
//            USRCCLKTS/FCSBTS low. Reach the flash as <inst>.u_flash.
// SYSMONE4   the DRP as a 256 x 16 register file. Status registers 00h-3Fh
//            are read-only and preloaded with measurements (below); a write
//            to 03h is the soft reset (min/max restart from the current
//            values). 40h-63h, 68h-6Bh and 7Ah-7Ch load from their INIT_
//            parameters (53h takes a 125 degC OT default unless INIT_53[3:0]
//            is 0011); the rest read 0 until written. DRDY comes
//            DRP_LATENCY DCLK cycles after DEN. A DEN while a request is
//            outstanding counts in drp_errs. Measurements (override with
//            defines): KU5P_SYSMON_TEMP 16'hA379 (45.0 degC), KU5P_SYSMON_VCCINT
//            16'h4889 (0.850 V), KU5P_SYSMON_VCCAUX 16'h999A (1.800 V),
//            KU5P_SYSMON_VCCBRAM 16'h4889 (0.850 V).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module STARTUPE3 #(
    parameter      PROG_USR      = "FALSE",
    parameter real SIM_CCLK_FREQ = 0.0
) (
    output wire       CFGCLK,
    output wire       CFGMCLK,
    output wire [3:0] DI,
    output wire       EOS,
    output wire       PREQ,
    input  wire [3:0] DO,
    input  wire [3:0] DTS,
    input  wire       FCSBO,
    input  wire       FCSBTS,
    input  wire       GSR,
    input  wire       GTS,
    input  wire       KEYCLEARB,
    input  wire       PACK,
    input  wire       USRCCLKO,
    input  wire       USRCCLKTS,
    input  wire       USRDONEO,
    input  wire       USRDONETS
);

  logic eos_r = 1'b0;
  initial #100 eos_r = 1'b1;
  assign EOS     = eos_r;
  assign CFGCLK  = 1'b0;
  assign CFGMCLK = 1'b0;
  assign PREQ    = 1'b0;

  // the first three user clock cycles are swallowed
  int unsigned swallowed = 0;
  logic usrcclk_q = 1'bx;
  always @(USRCCLKO) begin
    if (usrcclk_q === 1'b1 && USRCCLKO === 1'b0 && swallowed < 3) swallowed++;
    usrcclk_q = USRCCLKO;
  end
  wire cclk_int = (swallowed >= 3) ? USRCCLKO : 1'b0;

  wire cclk;
  assign #2 cclk = USRCCLKTS ? 1'b0 : cclk_int;
  tri1 fcs_b;
  assign fcs_b = FCSBTS ? 1'bz : FCSBO;
  tri1 d0, d1, d2, d3;
  assign d0 = DTS[0] ? 1'bz : DO[0];
  assign d1 = DTS[1] ? 1'bz : DO[1];
  assign d2 = DTS[2] ? 1'bz : DO[2];
  assign d3 = DTS[3] ? 1'bz : DO[3];
  wire d1_ret;
  assign #2 d1_ret = d1;
  assign    DI     = {d3, d2, d1_ret, d0};

  int unsigned errs = 0;
  always @(FCSBO or DTS or DO or USRCCLKTS or FCSBTS) begin
    if (eos_r && FCSBO === 1'b0 &&
        (DTS !== 4'b0010 || DO[3:2] !== 2'b11 || USRCCLKTS !== 1'b0 || FCSBTS !== 1'b0)) begin
      errs++;
      $display("STARTUPE3: bad pin control while the flash is selected at %0t", $realtime);
    end
  end

  spi_flash_model #(
      .NAME("MT25QU")
  ) u_flash (
      .c     (cclk),
      .s_n   (fcs_b),
      .dq0   (d0),
      .dq1   (d1),
      .w_n   (d2),
      .hold_n(d3)
  );

  wire _unused = &{1'b0, GSR, GTS, KEYCLEARB, PACK, USRDONEO, USRDONETS, 1'b0};

endmodule : STARTUPE3

`ifndef KU5P_SYSMON_TEMP
`define KU5P_SYSMON_TEMP 16'hA379
`endif
`ifndef KU5P_SYSMON_VCCINT
`define KU5P_SYSMON_VCCINT 16'h4889
`endif
`ifndef KU5P_SYSMON_VCCAUX
`define KU5P_SYSMON_VCCAUX 16'h999A
`endif
`ifndef KU5P_SYSMON_VCCBRAM
`define KU5P_SYSMON_VCCBRAM 16'h4889
`endif

module SYSMONE4 #(
    parameter [15:0] COMMON_N_SOURCE = 16'hFFFF,
    parameter [15:0] INIT_40 = 16'h0000,
    parameter [15:0] INIT_41 = 16'h0000,
    parameter [15:0] INIT_42 = 16'h0000,
    parameter [15:0] INIT_43 = 16'h0000,
    parameter [15:0] INIT_44 = 16'h0000,
    parameter [15:0] INIT_45 = 16'h0000,
    parameter [15:0] INIT_46 = 16'h0000,
    parameter [15:0] INIT_47 = 16'h0000,
    parameter [15:0] INIT_48 = 16'h0000,
    parameter [15:0] INIT_49 = 16'h0000,
    parameter [15:0] INIT_4A = 16'h0000,
    parameter [15:0] INIT_4B = 16'h0000,
    parameter [15:0] INIT_4C = 16'h0000,
    parameter [15:0] INIT_4D = 16'h0000,
    parameter [15:0] INIT_4E = 16'h0000,
    parameter [15:0] INIT_4F = 16'h0000,
    parameter [15:0] INIT_50 = 16'h0000,
    parameter [15:0] INIT_51 = 16'h0000,
    parameter [15:0] INIT_52 = 16'h0000,
    parameter [15:0] INIT_53 = 16'h0000,
    parameter [15:0] INIT_54 = 16'h0000,
    parameter [15:0] INIT_55 = 16'h0000,
    parameter [15:0] INIT_56 = 16'h0000,
    parameter [15:0] INIT_57 = 16'h0000,
    parameter [15:0] INIT_58 = 16'h0000,
    parameter [15:0] INIT_59 = 16'h0000,
    parameter [15:0] INIT_5A = 16'h0000,
    parameter [15:0] INIT_5B = 16'h0000,
    parameter [15:0] INIT_5C = 16'h0000,
    parameter [15:0] INIT_5D = 16'h0000,
    parameter [15:0] INIT_5E = 16'h0000,
    parameter [15:0] INIT_5F = 16'h0000,
    parameter [15:0] INIT_60 = 16'h0000,
    parameter [15:0] INIT_61 = 16'h0000,
    parameter [15:0] INIT_62 = 16'h0000,
    parameter [15:0] INIT_63 = 16'h0000,
    parameter [15:0] INIT_64 = 16'h0000,
    parameter [15:0] INIT_65 = 16'h0000,
    parameter [15:0] INIT_66 = 16'h0000,
    parameter [15:0] INIT_67 = 16'h0000,
    parameter [15:0] INIT_68 = 16'h0000,
    parameter [15:0] INIT_69 = 16'h0000,
    parameter [15:0] INIT_6A = 16'h0000,
    parameter [15:0] INIT_6B = 16'h0000,
    parameter [15:0] INIT_6C = 16'h0000,
    parameter [15:0] INIT_6D = 16'h0000,
    parameter [15:0] INIT_6E = 16'h0000,
    parameter [15:0] INIT_6F = 16'h0000,
    parameter [15:0] INIT_70 = 16'h0000,
    parameter [15:0] INIT_71 = 16'h0000,
    parameter [15:0] INIT_72 = 16'h0000,
    parameter [15:0] INIT_73 = 16'h0000,
    parameter [15:0] INIT_74 = 16'h0000,
    parameter [15:0] INIT_75 = 16'h0000,
    parameter [15:0] INIT_76 = 16'h0000,
    parameter [15:0] INIT_77 = 16'h0000,
    parameter [15:0] INIT_78 = 16'h0000,
    parameter [15:0] INIT_79 = 16'h0000,
    parameter [15:0] INIT_7A = 16'h0000,
    parameter [15:0] INIT_7B = 16'h0000,
    parameter [15:0] INIT_7C = 16'h0000,
    parameter [15:0] INIT_7D = 16'h0000,
    parameter [15:0] INIT_7E = 16'h0000,
    parameter [15:0] INIT_7F = 16'h0000,
    parameter [0:0] IS_CONVSTCLK_INVERTED = 1'b0,
    parameter [0:0] IS_DCLK_INVERTED = 1'b0,
    parameter SIM_DEVICE = "ULTRASCALE_PLUS",
    parameter SIM_MONITOR_FILE = "design.txt",
    parameter integer SYSMON_VUSER0_BANK = 0,
    parameter SYSMON_VUSER0_MONITOR = "NONE",
    parameter integer SYSMON_VUSER1_BANK = 0,
    parameter SYSMON_VUSER1_MONITOR = "NONE",
    parameter integer SYSMON_VUSER2_BANK = 0,
    parameter SYSMON_VUSER2_MONITOR = "NONE",
    parameter integer SYSMON_VUSER3_BANK = 0,
    parameter SYSMON_VUSER3_MONITOR = "NONE",
    parameter integer DRP_LATENCY = 4
) (
    output wire [15:0] ADC_DATA,
    output wire [15:0] ALM,
    output wire        BUSY,
    output wire [ 5:0] CHANNEL,
    output reg  [15:0] DO,
    output reg         DRDY,
    output wire        EOC,
    output wire        EOS,
    output wire        I2C_SCLK_TS,
    output wire        I2C_SDA_TS,
    output wire        JTAGBUSY,
    output wire        JTAGLOCKED,
    output wire        JTAGMODIFIED,
    output wire [ 4:0] MUXADDR,
    output wire        OT,
    output wire        SMBALERT_TS,
    input  wire        CONVST,
    input  wire        CONVSTCLK,
    input  wire [ 7:0] DADDR,
    input  wire        DCLK,
    input  wire        DEN,
    input  wire [15:0] DI,
    input  wire        DWE,
    input  wire        I2C_SCLK,
    input  wire        I2C_SDA,
    input  wire        RESET,
    input  wire [15:0] VAUXN,
    input  wire [15:0] VAUXP,
    input  wire        VN,
    input  wire        VP
);

  reg [15:0] drp[256];
  int unsigned drp_errs = 0;
  int unsigned drp_writes = 0;
  int unsigned soft_resets = 0;

  task automatic restart_minmax();
    drp[8'h20] = drp[8'h00];
    drp[8'h21] = drp[8'h01];
    drp[8'h22] = drp[8'h02];
    drp[8'h23] = drp[8'h06];
    drp[8'h24] = drp[8'h00];
    drp[8'h25] = drp[8'h01];
    drp[8'h26] = drp[8'h02];
    drp[8'h27] = drp[8'h06];
  endtask

  initial begin
    for (int i = 0; i < 256; i++) drp[i] = 16'h0000;
    drp[8'h00] = `KU5P_SYSMON_TEMP;
    drp[8'h01] = `KU5P_SYSMON_VCCINT;
    drp[8'h02] = `KU5P_SYSMON_VCCAUX;
    drp[8'h06] = `KU5P_SYSMON_VCCBRAM;
    restart_minmax();
    // max/min temperature (20h/24h): a few codes either side of the current
    drp[8'h20] = drp[8'h00] + 16'h0040;
    drp[8'h24] = drp[8'h00] - 16'h0040;
    drp[8'h40] = INIT_40;
    drp[8'h41] = INIT_41;
    drp[8'h42] = INIT_42;
    drp[8'h43] = INIT_43;
    drp[8'h44] = INIT_44;
    drp[8'h45] = INIT_45;
    drp[8'h46] = INIT_46;
    drp[8'h47] = INIT_47;
    drp[8'h48] = INIT_48;
    drp[8'h49] = INIT_49;
    drp[8'h4A] = INIT_4A;
    drp[8'h4B] = INIT_4B;
    drp[8'h4C] = INIT_4C;
    drp[8'h4D] = INIT_4D;
    drp[8'h4E] = INIT_4E;
    drp[8'h4F] = INIT_4F;
    drp[8'h50] = INIT_50;
    drp[8'h51] = INIT_51;
    drp[8'h52] = INIT_52;
    drp[8'h53] = (INIT_53[3:0] == 4'b0011) ? INIT_53 : 16'hCB00;  // OT default 125 degC
    drp[8'h54] = INIT_54;
    drp[8'h55] = INIT_55;
    drp[8'h56] = INIT_56;
    drp[8'h57] = INIT_57;
    drp[8'h58] = INIT_58;
    drp[8'h59] = INIT_59;
    drp[8'h5A] = INIT_5A;
    drp[8'h5B] = INIT_5B;
    drp[8'h5C] = INIT_5C;
    drp[8'h5D] = INIT_5D;
    drp[8'h5E] = INIT_5E;
    drp[8'h5F] = INIT_5F;
    drp[8'h60] = INIT_60;
    drp[8'h61] = INIT_61;
    drp[8'h62] = INIT_62;
    drp[8'h63] = INIT_63;
    drp[8'h68] = INIT_68;
    drp[8'h69] = INIT_69;
    drp[8'h6A] = INIT_6A;
    drp[8'h6B] = INIT_6B;
    drp[8'h7A] = INIT_7A;
    drp[8'h7B] = INIT_7B;
    drp[8'h7C] = INIT_7C;
    DO         = 16'h0000;
    DRDY       = 1'b0;
  end

  int pending = 0;
  reg [7:0] p_addr;
  reg p_we;
  reg [15:0] p_di;
  always @(posedge DCLK) begin
    DRDY <= 1'b0;
    if (DEN) begin
      if (pending != 0) begin
        drp_errs++;
        $display("SYSMONE4: DEN while a DRP request is outstanding at %0t", $realtime);
      end
      pending = DRP_LATENCY;
      p_addr  = DADDR;
      p_we    = DWE;
      p_di    = DI;
    end else if (pending != 0) begin
      pending--;
      if (pending == 0) begin
        if (p_we) begin
          drp_writes++;
          if (p_addr == 8'h03) begin
            soft_resets++;
            restart_minmax();
          end else if (p_addr >= 8'h40) begin
            drp[p_addr] = p_di;
          end
        end
        DO   <= drp[p_addr];
        DRDY <= 1'b1;
      end
    end
  end

  assign ADC_DATA     = 16'h0000;
  assign ALM          = 16'h0000;
  assign BUSY         = 1'b0;
  assign CHANNEL      = 6'd0;
  assign EOC          = 1'b0;
  assign EOS          = 1'b0;
  assign I2C_SCLK_TS  = 1'b1;
  assign I2C_SDA_TS   = 1'b1;
  assign JTAGBUSY     = 1'b0;
  assign JTAGLOCKED   = 1'b0;
  assign JTAGMODIFIED = 1'b0;
  assign MUXADDR      = 5'd0;
  assign OT           = 1'b0;
  assign SMBALERT_TS  = 1'b1;

  wire _unused = &{1'b0, CONVST, CONVSTCLK, I2C_SCLK, I2C_SDA, RESET, VAUXN, VAUXP, VN, VP, 1'b0};

endmodule : SYSMONE4

`default_nettype wire
