// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
// Either reset must retire both toggle histories even when a clock is stopped.
`timescale 1ns / 1ps
`default_nettype none
module ku5p_bus_cdc_reset_tb;
  logic s_clk = 0, m_clk = 0;
  logic s_run = 1, m_run = 1;
  always #5 if (s_run) s_clk = ~s_clk;
  always #3 if (m_run) m_clk = ~m_clk;
  logic s_rst_n = 0, m_rst_n = 0;
  logic request = 0;
  wire ack, far_request;
  wire [31:0] data;
  logic far_ack = 0;
  integer requests = 0, acknowledgments = 0;

  ku5p_bus_cdc dut (
      .s_clk  (s_clk),
      .s_rst_n(s_rst_n),
      .s_req  (request),
      .s_we   (1'b0),
      .s_addr (12'h234),
      .s_wdata(32'd0),
      .s_ack  (ack),
      .s_rdata(data),
      .m_clk  (m_clk),
      .m_rst_n(m_rst_n),
      .m_req  (far_request),
      .m_we   (),
      .m_addr (),
      .m_wdata(),
      .m_ack  (far_ack),
      .m_rdata(32'h1234ABCD)
  );
  always @(posedge m_clk) begin
    far_ack <= m_rst_n && far_request;
    if (far_request) requests++;
  end
  always @(posedge s_clk) if (ack) acknowledgments++;

  task automatic transfer;
    integer before_req, before_ack, timer;
    before_req = requests;
    before_ack = acknowledgments;
    @(negedge s_clk);
    request = 1;
    @(negedge s_clk);
    request = 0;
    timer   = 0;
    while (ack !== 1'b1 && timer < 100) begin
      @(negedge s_clk);
      timer++;
    end
    if (ack !== 1'b1 || data !== 32'h1234ABCD) $fatal(1, "transfer failed after reset");
    repeat (8) @(negedge s_clk);
    if (requests != before_req + 1 || acknowledgments != before_ack + 1)
      $fatal(1, "transfer replayed or lost");
  endtask

  task automatic quiet(input integer before_req, input integer before_ack);
    repeat (20) @(negedge s_clk);
    if (requests != before_req || acknowledgments != before_ack)
      $fatal(
          1,
          "reset replayed a request or emitted a stale ack: requests %0d/%0d acks %0d/%0d",
          requests,
          before_req,
          acknowledgments,
          before_ack
      );
  endtask

  initial begin
    integer before_req, before_ack;
    repeat (6) @(negedge s_clk);
    s_rst_n = 1;
    m_rst_n = 1;
    repeat (8) @(negedge s_clk);
    transfer();  // leave both toggle histories set to one
    before_req = requests;
    before_ack = acknowledgments;
    @(negedge m_clk);
    m_run = 0;
    // Pulse only the source reset; the far domain sees no clock during it.
    @(negedge s_clk);
    s_rst_n = 0;
    repeat (4) @(negedge s_clk);
    s_rst_n = 1;
    repeat (4) @(negedge s_clk);
    m_run = 1;
    quiet(before_req, before_ack);
    transfer();

    before_req = requests;
    before_ack = acknowledgments;
    @(negedge s_clk);
    s_run = 0;
    // Mirror the test: a far-only reset while the source clock is stopped.
    @(negedge m_clk);
    m_rst_n = 0;
    repeat (4) @(negedge m_clk);
    m_rst_n = 1;
    repeat (8) @(negedge m_clk);
    s_run = 1;
    quiet(before_req, before_ack);
    transfer();
    $display("ku5p_bus_cdc_reset_tb: PASS");
    $finish;
  end
  initial begin
    #100_000;
    $fatal(1, "reset regression timed out");
  end
endmodule
`default_nettype wire
