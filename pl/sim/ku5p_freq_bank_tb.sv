// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_freq_bank_tb -- 16 frequency counters.
//
// The gate is shortened to 10,000 cycles of the 100 MHz clk (100 us), so a
// channel reads (its frequency x 100 us). Checked:
//   - fourteen running clocks from 25 MHz to 420 MHz (the fastest a KU5P
//     input here is asked to count), several with periods that do not
//     divide the gate, each read within +/-1 of (gate time / period);
//   - a clock that never runs reads 0 and its UPDATES stays 0;
//   - a clock that stops reads 0 within two gates and its UPDATES stops;
//   - a clock that starts late begins updating and reads correctly;
//   - UPDATES advances once per gate for a live clock (tracks WINDOWS);
//   - GATE reads GATE_CYCLES, unused offsets read 0, acks in one cycle;
//   - a reset in the middle of a gate publishes no partial result, and
//     UPDATES restarts from 0.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_freq_bank_tb;

  localparam int GATE = 10_000;
  localparam real GATE_NS = GATE * 10.0;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_n = 1'b0;

  logic req = 1'b0, we = 1'b0;
  logic [ 7:0] addr = 8'd0;
  logic [31:0] wdata = 32'd0;
  wire         ack;
  wire  [31:0] rdata;
  logic [15:0] mclk = 16'd0;

  ku5p_freq_bank #(
      .NCH        (16),
      .GATE_CYCLES(GATE)
  ) dut (
      .clk     (clk),
      .rst_n   (rst_n),
      .req     (req),
      .we      (we),
      .addr    (addr),
      .wdata   (wdata),
      .ack     (ack),
      .rdata   (rdata),
      .meas_clk(mclk)
  );

  // Half periods in ns; 0 = never runs. Channel 3 is dead, 4 stops, 5
  // starts late. Channel 15 (25.6 MHz) reads 2560, a multiple of 256, so
  // the split counter's carry into its high part lands exactly at the
  // latch. Delays round to the 1 ps time precision; expected() does too.
  real half[16] = '{
      13.333,
      1.190,
      3.2,
      0.0,
      5.0,
      7.777,
      20.0,
      2.5,
      1.5,
      4.0,
      10.101,
      1.7,
      3.003,
      6.4,
      1.25,
      19.531
  };
  logic [15:0] run = 16'hFFFF & ~16'h0028;  // 3 dead, 5 not yet

  for (genvar n = 0; n < 16; n++) begin : g_clk
    initial begin
      if (half[n] > 0.0) begin
        // A small per-channel phase so no two clocks share edges with clk.
        #(0.137 * (n + 1));
        forever begin
          #(half[n]);
          mclk[n] = run[n] ? ~mclk[n] : 1'b0;
        end
      end
    end
  end

  integer errors = 0;
  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  task automatic rd(input logic [7:0] a, output logic [31:0] d);
    @(negedge clk);
    req  = 1'b1;
    we   = 1'b0;
    addr = a;
    @(negedge clk);
    req = 1'b0;
    if (!ack) fail("no ack one cycle after req");
    d = rdata;
  endtask

  // Wait for WINDOWS to advance, plus a margin for the slowest channel's
  // toggle to cross.
  task automatic next_window();
    logic [31:0] w0, w;
    rd(8'h84, w0);
    w = w0;
    while (w == w0) begin
      repeat (50) @(negedge clk);
      rd(8'h84, w);
    end
    repeat (20) @(negedge clk);
  endtask

  function automatic real expected(input int n);
    return GATE_NS / (2.0 * ($floor(half[n] * 1000.0 + 0.5) / 1000.0));
  endfunction

  task automatic check_hz(input int n);
    logic [31:0] hz;
    real e;
    rd(8'(4 * n), hz);
    e = expected(n);
    if (real'(hz) < e - 1.0 || real'(hz) > e + 1.0)
      fail($sformatf("ch%0d reads %0d, want %.2f +/-1", n, hz, e));
  endtask

  logic [31:0] d, w1, w2, u1[16], u2[16];
  integer n;

  initial begin
    repeat (3) @(negedge clk);
    rst_n = 1'b1;

    rd(8'h80, d);
    if (d != GATE) fail($sformatf("GATE reads %0d", d));
    rd(8'h88, d);
    if (d != 0) fail("offset 0x88 not 0");
    rd(8'hFC, d);
    if (d != 0) fail("offset 0xFC not 0");

    // Before any gate completes, everything reads 0.
    for (n = 0; n < 16; n++) begin
      rd(8'(4 * n), d);
      if (d != 0) fail($sformatf("ch%0d reads %0d before the first gate", n, d));
    end

    next_window();
    next_window();
    for (n = 0; n < 16; n++) if (n != 3 && n != 5) check_hz(n);
    rd(8'h0C, d);
    if (d != 0) fail($sformatf("dead ch3 reads %0d", d));
    rd(8'h4C, d);
    if (d != 0) fail($sformatf("dead ch3 UPDATES %0d", d));
    rd(8'h54, d);
    if (d != 0) fail($sformatf("not-yet-started ch5 UPDATES %0d", d));

    // UPDATES tracks WINDOWS for a live clock.
    rd(8'h84, w1);
    for (n = 0; n < 16; n++) rd(8'h40 + 8'(4 * n), u1[n]);
    next_window();
    next_window();
    next_window();
    rd(8'h84, w2);
    for (n = 0; n < 16; n++) rd(8'h40 + 8'(4 * n), u2[n]);
    for (n = 0; n < 16; n++) begin
      if (n == 3 || n == 5) begin
        if (u2[n] != 0) fail($sformatf("ch%0d UPDATES moved while dead", n));
      end else if (u2[n] - u1[n] != w2 - w1) begin
        fail($sformatf("ch%0d UPDATES +%0d over %0d windows", n, u2[n] - u1[n], w2 - w1));
      end
    end
    for (n = 0; n < 16; n++) if (n != 3 && n != 5) check_hz(n);

    // Stop ch4, start ch5.
    run[4] = 1'b0;
    run[5] = 1'b1;
    next_window();
    next_window();
    rd(8'h10, d);
    if (d != 0) fail($sformatf("stopped ch4 reads %0d two gates later", d));
    rd(8'h50, u1[4]);
    next_window();
    next_window();
    rd(8'h10, d);
    if (d != 0) fail($sformatf("stopped ch4 reads %0d", d));
    rd(8'h50, u2[4]);
    if (u2[4] != u1[4]) fail("stopped ch4 UPDATES still moving");
    check_hz(5);
    rd(8'h54, d);
    if (d < 2) fail($sformatf("late ch5 UPDATES %0d", d));

    // Reset in the middle of a gate: no partial result may be published
    // afterwards. Wait until the gate is half done.
    while (!(dut.gate && dut.gcnt == GATE / 2)) @(negedge clk);
    rst_n = 1'b0;
    repeat (3) @(negedge clk);
    rst_n = 1'b1;
    // One gate after the reset: every live channel has UPDATES 1 and a full
    // reading, the stopped and dead ones stay at 0.
    next_window();
    for (n = 0; n < 16; n++) begin
      rd(8'h40 + 8'(4 * n), d);
      if (n == 3 || n == 4) begin
        if (d != 0) fail($sformatf("ch%0d UPDATES %0d after reset", n, d));
      end else if (d != 1) begin
        fail($sformatf("ch%0d UPDATES %0d one gate after reset, want 1", n, d));
      end
    end
    for (n = 0; n < 16; n++) if (n != 3 && n != 4) check_hz(n);

    if (errors == 0) $display("ku5p_freq_bank_tb: PASS");
    else $display("ku5p_freq_bank_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
