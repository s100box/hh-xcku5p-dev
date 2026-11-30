// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_freq_chan -- one channel of ku5p_freq_bank: counts meas_clk edges
// while the gate is high, and hands the count to clk.
//
// The meas_clk side has no reset (its clock may not exist): every flop has an
// initial value and the first gate edge starts a clean window. The counter is
// split (an 8-bit low part, a 24-bit high part enabled by a registered
// lo == 8'hFE) to run near 420 MHz. A toggle publishes `latched`, quasi-static
// for a whole gate period, into clk; a gate period with no result reads 0. The
// count is +/-1. See doc/hh-xcku5p-design.md section 3.1.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_freq_chan (
    input wire logic clk,
    input wire logic rst_n,
    input wire logic gate,       // clk domain, from ku5p_freq_bank
    input wire logic gate_fall,  // clk domain, one-cycle pulse
    input wire logic meas_clk,

    output logic [31:0] hz,
    output logic [31:0] updates
);

  // ---- meas_clk domain -----------------------------------------------------
  (* ASYNC_REG = "TRUE" *)logic [ 1:0] gsync = 2'b00;
  logic        g_prev = 1'b0;
  logic [ 7:0] lo = 8'd0;
  logic [23:0] hi = 24'd0;
  logic        wrap_q = 1'b0;
  logic [31:0] latched = 32'd0;
  logic        tog = 1'b0;

  always_ff @(posedge meas_clk) begin
    gsync  <= {gsync[0], gate};
    g_prev <= gsync[1];
    if (gsync[1]) begin
      lo     <= lo + 8'd1;
      wrap_q <= (lo == 8'hFE);
      if (wrap_q) hi <= hi + 24'd1;
    end else begin
      if (g_prev) begin
        latched <= {hi, lo};
        tog     <= ~tog;
      end
      lo     <= 8'd0;
      hi     <= 24'd0;
      wrap_q <= 1'b0;
    end
  end

  // ---- clk domain ----------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [1:0] tsync = 2'b00;
  logic tseen;
  logic got;     // a result arrived since the last gate_fall
  logic armed;   // a gate has risen since reset

  wire tog_evt = tsync[1] != tseen;

  // The synchronizer runs through reset and reset takes its current value
  // as "seen": the meas_clk side is not reset, so a toggle left over from
  // before the reset must not publish an old count as a new result. Nor may
  // the result of the window the reset cut short (the gate dropped with
  // rst_n): that one arrives before the first gate after reset rises, and
  // `armed` discards it.
  always_ff @(posedge clk) tsync <= {tsync[0], tog};

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tseen   <= tsync[1];
      got     <= 1'b0;
      armed   <= 1'b0;
      hz      <= 32'd0;
      updates <= 32'd0;
    end else begin
      if (gate) armed <= 1'b1;
      if (tog_evt) tseen <= tsync[1];
      if (tog_evt && armed) begin
        hz      <= latched;
        updates <= updates + 32'd1;
      end else if (gate_fall && !got) begin
        hz <= 32'd0;
      end
      // A result in the gate_fall cycle itself belongs to the window before,
      // so it satisfies this check and the flag starts clear for the next.
      if (gate_fall) got <= 1'b0;
      else if (tog_evt && armed) got <= 1'b1;
    end
  end

endmodule

`default_nettype wire
