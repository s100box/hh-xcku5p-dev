// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_sys_regs_tb -- the system register block.
//
// CLK_HZ is set to 100 kHz so a millisecond is 100 cycles. Checked: ID,
// VERSION (a non-default parameter), USR_ACCESS (the stub's value), SCRATCH
// read-back and reset to 0, writes to ID/VERSION ignored, unused offsets
// read 0, every ack exactly one cycle after req; UPTIME_MS and CYCLES
// against the bench's own count of cycles; STATUS and STATUS2 follow their
// asynchronous inputs (STATUS not before its two-flop synchronizer) and
// STATUS[17:16] the decoder's stickies; the W1C bits give exactly one clear
// pulse per 1 written, none for 0 or for a read or a STATUS2 write, and each
// clears only its own sticky.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_sys_regs_tb;

  localparam logic [31:0] VER = 32'h0102_0304;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_n = 1'b0;

  logic req = 1'b0, we = 1'b0;
  logic [ 7:0] addr = 8'd0;
  logic [31:0] wdata = 32'd0;
  wire         ack;
  wire  [31:0] rdata;
  logic [15:0] st_in = 16'd0;
  logic [31:0] st2_in = 32'd0;
  logic to_sticky = 1'b0, um_sticky = 1'b0;
  wire to_clr, um_clr;

  ku5p_sys_regs #(
      .CLK_HZ (100_000),
      .VERSION(VER)
  ) dut (
      .clk                (clk),
      .rst_n              (rst_n),
      .req                (req),
      .we                 (we),
      .addr               (addr),
      .wdata              (wdata),
      .ack                (ack),
      .rdata              (rdata),
      .status_in          (st_in),
      .status2_in         (st2_in),
      .bus_timeout_sticky (to_sticky),
      .bus_unmapped_sticky(um_sticky),
      .bus_timeout_clr    (to_clr),
      .bus_unmapped_clr   (um_clr)
  );

  integer errors = 0;
  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  // Count the cycles each clear line is high.
  integer n_to_clr = 0, n_um_clr = 0;
  always @(posedge clk) begin
    if (to_clr) n_to_clr = n_to_clr + 1;
    if (um_clr) n_um_clr = n_um_clr + 1;
  end

  integer cyc = 0;  // posedges since reset released
  always @(posedge clk) if (rst_n) cyc = cyc + 1;

  task automatic bus(input logic w, input logic [7:0] a, input logic [31:0] d,
                     output logic [31:0] rd);
    @(negedge clk);
    req   = 1'b1;
    we    = w;
    addr  = a;
    wdata = d;
    @(negedge clk);
    req = 1'b0;
    if (!ack) fail($sformatf("no ack one cycle after req (addr %02h)", a));
    rd = rdata;
    @(negedge clk);
    if (ack) fail("ack longer than one cycle");
  endtask

  task automatic expect_rd(input logic [7:0] a, input logic [31:0] want, input string what);
    logic [31:0] rd;
    bus(1'b0, a, 0, rd);
    if (rd !== want) fail($sformatf("%s: read %h, want %h", what, rd, want));
  endtask

  logic [31:0] rd, rd2;
  integer c1, c2;

  initial begin
    repeat (3) @(negedge clk);
    rst_n = 1'b1;

    expect_rd(8'h00, 32'h4B55_3550, "ID");
    expect_rd(8'h04, VER, "VERSION");
    expect_rd(8'h08, `KU5P_USR_ACCESS_SIM, "USR_ACCESS");
    expect_rd(8'h0C, 32'd0, "SCRATCH reset");
    bus(1'b1, 8'h0C, 32'hDEAD_C0DE, rd);
    expect_rd(8'h0C, 32'hDEAD_C0DE, "SCRATCH");
    bus(1'b1, 8'h0C, 32'h1357_9BDF, rd);
    expect_rd(8'h0C, 32'h1357_9BDF, "SCRATCH rewrite");
    bus(1'b1, 8'h00, 32'h0, rd);
    bus(1'b1, 8'h04, 32'h0, rd);
    bus(1'b1, 8'h10, 32'h0, rd);
    expect_rd(8'h00, 32'h4B55_3550, "ID after a write");
    expect_rd(8'h04, VER, "VERSION after a write");
    expect_rd(8'h20, 32'd0, "offset 0x20");
    expect_rd(8'hFC, 32'd0, "offset 0xFC");
    expect_rd(8'h0C, 32'h1357_9BDF, "SCRATCH after other writes");

    // CYCLES: two reads a known number of cycles apart. The register is
    // sampled at the req edge, so the difference is exactly the spacing.
    bus(1'b0, 8'h1C, 0, rd);
    c1 = cyc;
    repeat (37) @(negedge clk);
    bus(1'b0, 8'h1C, 0, rd2);
    c2 = cyc;
    if (rd2 - rd != c2 - c1)
      fail($sformatf("CYCLES advanced %0d over %0d cycles", rd2 - rd, c2 - c1));

    // UPTIME_MS: 100 cycles per ms at CLK_HZ = 100 kHz. The counter starts
    // with rst_n; compare with the bench's count, allowing the sample edge.
    repeat (20_034) @(negedge clk);
    bus(1'b0, 8'h10, 0, rd);
    if (rd != (cyc - 1) / 100 && rd != cyc / 100)
      fail($sformatf("UPTIME_MS %0d after %0d cycles", rd, cyc));
    if (rd < 200) fail("UPTIME_MS not counting");

    // STATUS / STATUS2 through the synchronizer.
    st_in  = 16'hA55A;
    st2_in = 32'h8765_4321;
    // The value must not be visible to a request presented in the very next
    // cycle (two flops), and must be there after that.
    @(negedge clk);
    req  = 1'b1;
    we   = 1'b0;
    addr = 8'h14;
    @(negedge clk);
    req = 1'b0;
    if (rdata[15:0] == 16'hA55A) fail("STATUS bypassed its synchronizer");
    repeat (2) @(negedge clk);
    expect_rd(8'h14, 32'h0000_A55A, "STATUS");
    expect_rd(8'h18, 32'h8765_4321, "STATUS2");
    to_sticky = 1'b1;
    expect_rd(8'h14, 32'h0001_A55A, "STATUS timeout sticky");
    um_sticky = 1'b1;
    expect_rd(8'h14, 32'h0003_A55A, "STATUS both stickies");
    to_sticky = 1'b0;
    expect_rd(8'h14, 32'h0002_A55A, "STATUS unmapped sticky");

    // W1C: pulses.
    n_to_clr = 0;
    n_um_clr = 0;
    bus(1'b1, 8'h14, 32'h0000_FFFF, rd);
    repeat (3) @(negedge clk);
    if (n_to_clr != 0 || n_um_clr != 0) fail("writing 0 to the sticky bits cleared something");
    bus(1'b1, 8'h14, 32'h0001_0000, rd);
    repeat (3) @(negedge clk);
    if (n_to_clr != 1 || n_um_clr != 0)
      fail($sformatf("W1C bit 16: %0d/%0d pulse cycles", n_to_clr, n_um_clr));
    bus(1'b1, 8'h14, 32'h0002_0000, rd);
    repeat (3) @(negedge clk);
    if (n_to_clr != 1 || n_um_clr != 1)
      fail($sformatf("W1C bit 17: %0d/%0d pulse cycles", n_to_clr, n_um_clr));
    bus(1'b1, 8'h14, 32'hFFFF_FFFF, rd);
    repeat (3) @(negedge clk);
    if (n_to_clr != 2 || n_um_clr != 2)
      fail($sformatf("W1C both: %0d/%0d pulse cycles", n_to_clr, n_um_clr));
    // A read of STATUS is not a write.
    expect_rd(8'h14, 32'h0002_A55A, "STATUS after W1C (sticky is the decoder's)");
    if (n_to_clr != 2 || n_um_clr != 2) fail("a read produced a clear pulse");
    // Writing a W1C pattern elsewhere does nothing.
    bus(1'b1, 8'h18, 32'hFFFF_FFFF, rd);
    repeat (3) @(negedge clk);
    if (n_to_clr != 2 || n_um_clr != 2) fail("a write to STATUS2 produced a clear pulse");

    // Reset puts SCRATCH back to 0.
    @(negedge clk);
    rst_n = 1'b0;
    repeat (2) @(negedge clk);
    rst_n = 1'b1;
    expect_rd(8'h0C, 32'd0, "SCRATCH after reset");

    if (errors == 0) $display("ku5p_sys_regs_tb: PASS");
    else $display("ku5p_sys_regs_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
