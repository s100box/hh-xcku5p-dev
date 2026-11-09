// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
// Reset must discard pending MIG model commands, write data and read replies.
`timescale 1ns / 1ps
`default_nettype none
module ku5p_mig_reset_tb;
  logic clk = 0;
  always #5 clk = ~clk;
  logic reset = 1;
  wire ui_reset, calibrated, ready, data_ready, read_valid;
  logic [27:0] address = 0;
  logic [ 2:0] command = 0;
  logic enable = 0, write_enable = 0;
  wire [255:0] read_data;
  logic watch_replies = 0;
  integer stale_replies = 0;
  mig_ui_bfm #(
      .MEM_BEATS   (8),
      .CALIB_CYCLES(4)
  ) dut (
      .ui_clk             (clk),
      .sys_rst            (reset),
      .ui_clk_sync_rst    (ui_reset),
      .init_calib_complete(calibrated),
      .app_addr           (address),
      .app_cmd            (command),
      .app_en             (enable),
      .app_rdy            (ready),
      .app_wdf_data       ({8{32'h1234ABCD}}),
      .app_wdf_mask       (32'd0),
      .app_wdf_wren       (write_enable),
      .app_wdf_end        (write_enable),
      .app_wdf_rdy        (data_ready),
      .app_rd_data        (read_data),
      .app_rd_data_end    (),
      .app_rd_data_valid  (read_valid)
  );
  always @(negedge clk) if (watch_replies && read_valid) stale_replies++;

  task automatic send_command(input logic [2:0] op, input logic [27:0] addr);
    @(negedge clk);
    command = op;
    address = addr;
    enable  = 1;
    do @(posedge clk); while (ready !== 1'b1);
    @(negedge clk);
    enable = 0;
  endtask
  task automatic send_data;
    @(negedge clk);
    write_enable = 1;
    do @(posedge clk); while (data_ready !== 1'b1);
    @(negedge clk);
    write_enable = 0;
  endtask
  task automatic restart;
    @(negedge clk);
    reset = 1;
    repeat (3) @(negedge clk);
    reset = 0;
    wait (calibrated);
    repeat (2) @(negedge clk);
  endtask

  initial begin
    logic [31:0] original;
    dut.stall_pct = 0;
    dut.lat_min   = 200;
    dut.lat_max   = 200;
    repeat (3) @(negedge clk);
    reset = 0;
    wait (calibrated);
    original = dut.peek(0, 0);
    send_command(3'b001, 28'd16);  // a delayed read reply
    send_command(3'b000, 28'd0);  // a write command with no data
    repeat (3) @(negedge clk);
    restart();
    watch_replies = 1;
    send_command(3'b000, 28'd8);  // fresh write must target beat 1
    send_data();
    repeat (220) @(negedge clk);
    if (stale_replies != 0) $fatal(1, "read reply survived reset");
    if (dut.peek(0, 0) !== original || dut.peek(1, 0) !== 32'h1234ABCD)
      $fatal(1, "stale write command consumed the fresh write data");

    // Reset must discard an unpaired write-data beat independently too.
    send_data();
    restart();
    send_command(3'b000, 28'd16);
    repeat (8) @(negedge clk);
    if (dut.n_wr != 1) $fatal(1, "write data survived reset");
    send_data();
    repeat (8) @(negedge clk);
    if (dut.peek(2, 0) !== 32'h1234ABCD || dut.n_wr != 2 || dut.proto_errors != 0)
      $fatal(1, "fresh model traffic failed after reset");
    $display("ku5p_mig_reset_tb: PASS");
    $finish;
  end
  initial begin
    #100_000;
    $fatal(1, "MIG reset regression timed out");
  end
endmodule
`default_nettype wire
