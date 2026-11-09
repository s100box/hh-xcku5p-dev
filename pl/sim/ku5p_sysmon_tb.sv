// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_sysmon_tb -- ku5p_sysmon against the SYSMONE4 model in
// pl/sim/stubs/prims_serial.sv.
// Checked:
//   - bus offset 4n reaches DRP address n: the preloaded temperature,
//     VCCINT, VCCAUX, VCCBRAM and the eight min/max registers, and the
//     documented conversions give 45 degC, VCCINT 0.85 V and VCCAUX 1.8 V;
//   - the INIT attributes land in 40h-43h, 48h and 4Ah as documented, and
//     53h holds the 125 degC OT default;
//   - a write to a configuration register reads back; a write to a result
//     register does not change it; a write to 03h is the soft reset (min/max
//     restart);
//   - the acknowledge waits for DRDY, and a DRP that never answers is
//     acknowledged after 1,024 cycles with bit 31 set;
//   - a late DRDY cannot complete a newer request, including across a wrapper
//     reset: accesses fail promptly until the old response has drained;
//   - no DEN is issued while a request is outstanding.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_sysmon_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic        rst_n = 1'b0;

  logic        req = 1'b0;
  logic        we = 1'b0;
  logic [ 9:0] addr = '0;
  logic [31:0] wdata = '0;
  wire         ack;
  wire  [31:0] rdata;
  wire         ot;

  ku5p_sysmon u_dut (
      .clk  (clk),
      .rst_n(rst_n),
      .req  (req),
      .we   (we),
      .addr (addr),
      .wdata(wdata),
      .ack  (ack),
      .rdata(rdata),
      .ot_o (ot)
  );

  int errors = 0;
  task automatic fail(input string msg);
    errors++;
    $display("  error at %0t: %s", $realtime, msg);
  endtask

  int lat;
  task automatic bus(input bit w, input logic [9:0] a, input logic [31:0] wd,
                     output logic [31:0] rd);
    @(posedge clk);
    we    <= w;
    addr  <= a;
    wdata <= wd;
    req   <= 1'b1;
    @(posedge clk);
    req <= 1'b0;
    lat = 1;
    while (!ack) begin
      @(posedge clk);
      lat++;
    end
    rd = rdata;
  endtask
  task automatic drp_rd(input logic [7:0] n, output logic [31:0] v);
    bus(1'b0, {n, 2'b00}, 32'd0, v);
  endtask
  task automatic drp_wr(input logic [7:0] n, input logic [15:0] d);
    logic [31:0] dummy;
    bus(1'b1, {n, 2'b00}, {16'd0, d}, dummy);
  endtask

  task automatic expect_reg(input logic [7:0] n, input logic [15:0] e);
    logic [31:0] v;
    drp_rd(n, v);
    if (v !== {16'd0, e}) fail($sformatf("DRP %02h = %08h, expected %04h", n, v, e));
  endtask

  real t, vint, vaux, vbram;
  logic [31:0] v;

  initial begin
    #(1_000_000);
    $display("ku5p_sysmon_tb: FAIL watchdog");
    $finish;
  end

  initial begin
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    // results
    expect_reg(8'h00, 16'hA379);
    if (lat < 5) fail($sformatf("acknowledged %0d cycles after req, before DRDY", lat));
    expect_reg(8'h01, 16'h4889);
    expect_reg(8'h02, 16'h999A);
    expect_reg(8'h06, 16'h4889);
    expect_reg(8'h20, 16'hA3B9);
    expect_reg(8'h24, 16'hA339);
    expect_reg(8'h21, 16'h4889);
    expect_reg(8'h22, 16'h999A);
    expect_reg(8'h23, 16'h4889);
    expect_reg(8'h25, 16'h4889);
    expect_reg(8'h26, 16'h999A);
    expect_reg(8'h27, 16'h4889);

    drp_rd(8'h00, v);
    t = real'(v[15:0]) * 509.3140064 / 65536.0 - 280.23087870;
    drp_rd(8'h01, v);
    vint = real'(v[15:0]) * 3.0 / 65536.0;
    drp_rd(8'h02, v);
    vaux = real'(v[15:0]) * 3.0 / 65536.0;
    drp_rd(8'h06, v);
    vbram = real'(v[15:0]) * 3.0 / 65536.0;
    $display("  T %0.2f degC, VCCINT %0.3f V, VCCAUX %0.3f V, VCCBRAM %0.3f V", t, vint, vaux,
             vbram);
    if (t < 44.9 || t > 45.1 || vint < 0.849 || vint > 0.851 || vaux < 1.799 || vaux > 1.801)
      fail("conversion formulas");

    // configuration
    expect_reg(8'h40, 16'h1000);
    expect_reg(8'h41, 16'h2FFE);
    expect_reg(8'h42, 16'h2000);
    expect_reg(8'h43, 16'h000F);
    expect_reg(8'h48, 16'h4701);
    expect_reg(8'h4A, 16'h4700);
    expect_reg(8'h53, 16'hCB00);

    // writes
    drp_wr(8'h50, 16'hB5ED);
    expect_reg(8'h50, 16'hB5ED);
    drp_wr(8'h00, 16'h1234);
    expect_reg(8'h00, 16'hA379);
    drp_wr(8'h03, 16'h0000);
    if (u_dut.u_sysmon.soft_resets != 1) fail("write to 03h was not a soft reset");
    expect_reg(8'h20, 16'hA379);
    expect_reg(8'h24, 16'hA379);

    // Delay a real transaction beyond the wrapper's timeout. The model keeps
    // the original address/data pending and detects a second DEN before DRDY.
    fork
      bus(1'b0, 10'h000, 32'd0, v);
      begin
        wait (u_dut.u_sysmon.pending != 0);
        @(negedge clk);
        u_dut.u_sysmon.pending = 1200;
      end
    join
    if (v[31] !== 1'b1 || lat < 1024 || lat > 1030)
      fail($sformatf("DRP timeout: %08h after %0d", v, lat));
    // The wrapper reset does not reset the primitive, so it must not erase
    // the outstanding hardware transaction's history.
    @(negedge clk);
    rst_n = 0;
    repeat (3) @(negedge clk);
    rst_n = 1;
    repeat (3) @(negedge clk);
    drp_rd(8'h01, v);
    if (v[31] !== 1'b1 || lat > 5)
      fail("new access was not refused promptly while the old DRP response was pending");
    repeat (220) @(negedge clk);
    expect_reg(8'h01, 16'h4889);

    if (u_dut.u_sysmon.drp_errs != 0) fail("DEN while a request was outstanding");

    if (errors == 0) $display("ku5p_sysmon_tb: PASS");
    else $display("ku5p_sysmon_tb: FAIL %0d errors", errors);
    $finish;
  end

endmodule : ku5p_sysmon_tb

`default_nettype wire
