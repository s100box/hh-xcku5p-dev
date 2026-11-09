// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_freq_chan -- one channel of ku5p_freq_bank: counts meas_clk edges
// while the gate is high, and hands the count to clk.
//
// meas_clk domain (no reset: its clock may not exist, and a reset release
// would need that clock; every flop has an initial value, and the first gate
// edge starts a clean window):
//   - the gate crosses in through a two-flop synchronizer (plus one more flop
//     to see its falling edge);
//   - while it is high the counter counts; when it falls, the count is copied
//     to `latched` and `tog` flips; while it is low the counter is held at 0.
//   - The counter is split so it runs at the top of the ~420 MHz range: an
//     8-bit low part, and a 24-bit high part whose enable is a flop
//     (lo == 8'hFE registered, i.e. "lo wraps at the next edge"). The long
//     carry chain therefore never sits behind a comparator in one cycle.
//
// clk domain:
//   - `tog` crosses through a two-flop synchronizer; each change of it
//     publishes `latched` into `hz` and advances `updates`. `latched` changes
//     on the same meas_clk edge as `tog`, so it has settled for at least the
//     two synchronizer cycles when it is sampled, and it does not change
//     again for a whole gate period: a quasi-static bus with no synchronizer
//     (the clock groups in ku5p_board_timing.tcl leave the path untimed).
//   - At every gate_fall the channel checks whether a result arrived since
//     the previous gate_fall. If not, the clock is dead (or slower than the
//     gate's low time can catch): hz is set to 0 and updates stands still.
//     A clock that stops therefore reads 0 within two gate periods.
//
// The measurement is (meas edges in GATE clk cycles), +/-1 for the
// synchronizer's uncertainty at each gate edge.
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
