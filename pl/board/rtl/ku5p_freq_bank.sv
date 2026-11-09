// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_freq_bank -- 16 frequency counters at 0x00_0200 (ku5p_freq_chan each).
//
// Each channel counts its own clock, in its own domain, over a gate high for
// exactly GATE_CYCLES of clk: with the default 100,000,000 the count is the
// frequency in Hz, on clk's timebase (clk is made from the 50 MHz oscillator,
// so its error shows in every channel alike). The gate is then low for
// GATE_CYCLES/256 (3.9 ms; at least 16 cycles) while the channels publish; a
// clock too slow to make a few edges in that time (below ~1 kHz) reads as dead.
//
// Registers (RO, acked one cycle after req; other offsets read 0):
//   0x00 + 4n  HZ[n]       edges of channel n in the last gate (+/-1); 0 if
//                          no result arrived during the last whole gate period
//   0x40 + 4n  UPDATES[n]  results delivered; stands still for a dead clock,
//                          so HZ = 0 with UPDATES not moving is dead, not slow
//   0x80       GATE        GATE_CYCLES
//   0x84       WINDOWS     gates completed; after it changes every channel
//                          holds the previous gate's result (or will within a
//                          few of its own clock cycles)
//
// Every meas_clk must be asynchronous to clk in the timing constraints
// (ku5p_board_timing.tcl groups them apart from clk); the latched -> hz
// bus is quasi-static and needs no constraint of its own.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_freq_bank #(
    parameter int unsigned NCH         = 16,
    parameter int unsigned GATE_CYCLES = 100_000_000
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 7:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    input wire logic [NCH-1:0] meas_clk
);

  localparam int unsigned LOW_CYCLES = (GATE_CYCLES / 256) < 16 ? 16 : (GATE_CYCLES / 256);

  // ---- the gate ------------------------------------------------------------
  logic        gate;
  logic        gate_fall;
  logic [31:0] gcnt;
  logic [31:0] windows;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      gate      <= 1'b0;
      gate_fall <= 1'b0;
      gcnt      <= 32'd0;
      windows   <= 32'd0;
    end else begin
      gate_fall <= 1'b0;
      if (gate) begin
        if (gcnt == GATE_CYCLES - 1) begin
          gate      <= 1'b0;
          gate_fall <= 1'b1;
          gcnt      <= 32'd0;
          windows   <= windows + 32'd1;
        end else begin
          gcnt <= gcnt + 32'd1;
        end
      end else begin
        if (gcnt == LOW_CYCLES - 1) begin
          gate <= 1'b1;
          gcnt <= 32'd0;
        end else begin
          gcnt <= gcnt + 32'd1;
        end
      end
    end
  end

  // ---- channels ------------------------------------------------------------
  logic [31:0] hz     [16];
  logic [31:0] updates[16];

  for (genvar n = 0; n < 16; n++) begin : g_ch
    if (n < NCH) begin : g_on
      ku5p_freq_chan u_ch (
          .clk      (clk),
          .rst_n    (rst_n),
          .gate     (gate),
          .gate_fall(gate_fall),
          .meas_clk (meas_clk[n]),
          .hz       (hz[n]),
          .updates  (updates[n])
      );
    end else begin : g_off
      assign hz[n]      = 32'd0;
      assign updates[n] = 32'd0;
    end
  end

  // ---- bus -----------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack   <= 1'b0;
      rdata <= 32'd0;
    end else begin
      ack <= req;
      if (req) begin
        case (addr[7:6])
          2'd0: rdata <= hz[addr[5:2]];
          2'd1: rdata <= updates[addr[5:2]];
          default: begin
            if (addr[7:2] == 6'h20) rdata <= GATE_CYCLES;
            else if (addr[7:2] == 6'h21) rdata <= windows;
            else rdata <= 32'd0;
          end
        endcase
      end
    end
  end

  wire unused_ok = &{1'b0, we, wdata, 1'b0};

endmodule

`default_nettype wire
