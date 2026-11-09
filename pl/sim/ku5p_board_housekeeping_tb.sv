// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
// Four-state test of the actual top's free-running heartbeat/activity state.
// The Python runner omits unrelated IP; only the fabric clock is supplied here.
`timescale 1ns / 1ps
`default_nettype none
module ku5p_board_housekeeping_tb;
  logic clk = 0;
  always #5 clk = ~clk;
  logic rx = 1;
  ku5p_board dut (
      .sys_clk_50(clk),
      .uart1_rxd (rx),
      .uart2_rxd (1'b1)
  );
  initial begin
    force dut.clk = clk;
    repeat (3) @(negedge clk);
    if (dut.auto_led[0] !== 1'b0 || dut.auto_led[4] !== 1'b0)
      $fatal(1, "heartbeat/activity startup is unknown");
    // Skip the long divider intervals while retaining the actual incrementer.
    force dut.hb = 27'h3FFFFFF;
    @(negedge clk);
    release dut.hb;
    @(negedge clk);
    if (dut.auto_led[0] !== 1'b1) $fatal(1, "heartbeat did not rise");
    force dut.hb = 27'h7FFFFFF;
    @(negedge clk);
    release dut.hb;
    @(negedge clk);
    if (dut.auto_led[0] !== 1'b0) $fatal(1, "heartbeat did not wrap");
    rx = 0;
    @(negedge clk);
    if (dut.auto_led[4] !== 1'b1) $fatal(1, "UART activity was not latched");
    rx = 1;
    force dut.act_stretch = 23'd1;
    @(negedge clk);
    release dut.act_stretch;
    @(negedge clk);
    if (dut.auto_led[4] !== 1'b0) $fatal(1, "UART activity did not expire");
    $display("ku5p_board_housekeeping_tb: PASS");
    $finish;
  end
  initial begin
    #1000;
    $fatal(1, "housekeeping regression timed out");
  end
endmodule
`default_nettype wire
