// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_sysmon -- the SYSMONE4 system monitor with its DRP on the register bus.
//
// DRP register n (UG580) is the bus word at 4n of the 1 KB window (0x400 + 4n
// in the board map): [15:0] the register, written from wdata[15:0]. The ack
// waits for DRDY, or 1,024 cycles at most. Upper read bits: [16] OT
// [17] ALM[7] (any alarm)  [18] BUSY  [19] JTAGLOCKED (live)  [31] DRP did not
// complete. After a timeout, new accesses return bit 31 without issuing DEN
// until the original DRDY arrives. A late answer is discarded, never reused.
//
// Configuration (the board grounds VP/VN and DXP/DXN, so only the on-die
// sensors and the internal reference are used):
//   40h = 1000h  16-sample averaging for the channels in 4Ah
//   41h = 2FFEh  continuous sequence, alarms 0-6 off, calibration on, OT on
//   42h = 2000h  ADCCLK = DCLK / 32 = 3.125 MHz (limit 5.2 MHz)
//   43h = 000Fh  user-supply alarms off
//   48h = 4701h  sequence: calibration, temperature, VCCINT, VCCAUX, VCCBRAM
//   4Ah = 4700h  average all four
//
// Results (16-bit codes, top 10 bits significant): 00h temperature, 01h VCCINT,
// 02h VCCAUX, 06h VCCBRAM; 20h-23h their maxima and 24h-27h minima, since
// configuration or a write to 03h (soft reset); 3Fh flags.
// T degC = code * 509.3140064 / 65536 - 280.23087870 (internal reference);
// V = code * 3.0 / 65536.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_sysmon (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 9:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    output logic ot_o
);

  logic den, dwe;
  logic [ 7:0] daddr;
  logic [15:0] di;
  wire  [15:0] dout;
  wire         drdy;
  wire  [15:0] alm;
  wire ot, busy, jtaglocked;

  SYSMONE4 #(
      .INIT_40   (16'h1000),
      .INIT_41   (16'h2FFE),
      .INIT_42   (16'h2000),
      .INIT_43   (16'h000F),
      .INIT_48   (16'h4701),
      .INIT_4A   (16'h4700),
      .SIM_DEVICE("ULTRASCALE_PLUS")
  ) u_sysmon (
      .ADC_DATA    (),
      .ALM         (alm),
      .BUSY        (busy),
      .CHANNEL     (),
      .DO          (dout),
      .DRDY        (drdy),
      .EOC         (),
      .EOS         (),
      .I2C_SCLK_TS (),
      .I2C_SDA_TS  (),
      .JTAGBUSY    (),
      .JTAGLOCKED  (jtaglocked),
      .JTAGMODIFIED(),
      .MUXADDR     (),
      .OT          (ot),
      .SMBALERT_TS (),
      .CONVST      (1'b0),
      .CONVSTCLK   (1'b0),
      .DADDR       (daddr),
      .DCLK        (clk),
      .DEN         (den),
      .DI          (di),
      .DWE         (dwe),
      .I2C_SCLK    (1'b1),
      .I2C_SDA     (1'b1),
      .RESET       (1'b0),
      .VAUXN       (16'h0000),
      .VAUXP       (16'h0000),
      .VN          (1'b0),
      .VP          (1'b0)
  );

  logic waiting;
  logic [9:0] tmo;
  // UG580 forbids another DEN until the preceding transaction's DRDY. A bus
  // timeout or wrapper reset cannot cancel work queued in the primitive (its
  // RESET pin is tied low), so this hardware history survives rst_n. Device
  // configuration initializes it; only an actual DRDY retires a launched DEN.
  logic drp_pending = 1'b0;
  always_ff @(posedge clk) begin
    if (den) drp_pending <= 1'b1;
    if (drdy) drp_pending <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack     <= 1'b0;
      rdata   <= 32'd0;
      den     <= 1'b0;
      dwe     <= 1'b0;
      daddr   <= 8'd0;
      di      <= 16'd0;
      waiting <= 1'b0;
      tmo     <= '0;
      ot_o    <= 1'b0;
    end else begin
      ack  <= 1'b0;
      den  <= 1'b0;
      dwe  <= 1'b0;
      ot_o <= ot;
      if (req && !waiting) begin
        if (drp_pending) begin
          ack   <= 1'b1;
          rdata <= {1'b1, 11'd0, jtaglocked, busy, alm[7], ot, 16'd0};
        end else begin
          den     <= 1'b1;
          dwe     <= we;
          daddr   <= addr[9:2];
          di      <= wdata[15:0];
          waiting <= 1'b1;
          tmo     <= '0;
        end
      end else if (waiting) begin
        tmo <= tmo + 1'b1;
        if (drdy || tmo == 10'h3FF) begin
          waiting <= 1'b0;
          ack     <= 1'b1;
          rdata   <= {!drdy, 11'd0, jtaglocked, busy, alm[7], ot, drdy ? dout : 16'h0000};
        end
      end
    end
  end

endmodule : ku5p_sysmon

`default_nettype wire
