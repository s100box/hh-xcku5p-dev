// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_eth_phy_tb -- the PHY reset and AN-strap sequence of ku5p_eth, on the
// pins.
//
// The bench builds what the board and the top build: RXD7 and RX_ER are
// pads with the board's 10K pull-ups (R157, R148), the FPGA's IOBUF drives
// them when *_oe, and a PHY model latches AN[1:0] = {RX_ER, RXD7} at the
// rising edge of PHYRST_n and starts driving its receive bus (idle, low)
// PHY_DRV_DLY clocks later. A pad that ever resolves to X is two drivers
// fighting. It checks:
//   * power-on: PHYRST_n low from reset for >= PHY_RST_CYC clocks, no strap
//     drive (STRAP_EN defaults off), AN latched 11 from the resistors;
//     STATUS shows the settle phase with PHY_BUSY set, RUN comes no sooner
//     than PHY_SETTLE_CYC after the rise, and PHY_BUSY clears in RUN;
//     STRAP_HOLD resets to its default
//   * a host reset with STRAP_EN and AN = 00, 01, 10: PHYRST_n falls at
//     once, the pins are driven for the whole low time, the drive is still
//     on at the rising edge, the PHY latches the value asked for, the drive
//     ends STRAP_HOLD clocks after the rise, and nothing ever contends
//   * STRAP_HOLD is programmable
//   * PHY_HOLD keeps PHYRST_n low (phase 0, PHY_BUSY) until it is cleared,
//     then one full low period follows
//   * a reset with STRAP_EN off latches 11 and never drives
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_eth_phy_tb;
  localparam int RST_CYC = 300;
  localparam int SETTLE_CYC = 150;
  localparam int HOLD_DEF = 20;
  localparam int PHY_DRV_DLY = 100;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic e_req = 1'b0, e_we = 1'b0;
  logic [14:0] e_addr = '0;
  logic [31:0] e_wdata = '0;
  logic        e_ack;
  logic [31:0] e_rdata;
  logic w_req = 1'b0, w_we = 1'b0;
  logic [ 7:0] w_addr = '0;
  logic [31:0] w_wdata = '0;
  logic        w_ack;
  logic [31:0] w_rdata;
  logic gtx_clk, tx_en, tx_er, phy_rst_n, irq;
  logic [7:0] txd;
  logic       rx_clk = 1'b0;
  logic rxd7_o, rxd7_oe, rx_er_o, rx_er_oe;

  always #5 clk = ~clk;
  always #4 rx_clk = ~rx_clk;

  // ---- the two strap pads ---------------------------------------------------
  wire pad_rxd7, pad_rxer;
  logic phy_drv = 1'b0;
  assign pad_rxd7 = rxd7_oe ? rxd7_o : 1'bz;  // the FPGA's IOBUF
  assign pad_rxer = rx_er_oe ? rx_er_o : 1'bz;
  assign pad_rxd7 = phy_drv ? 1'b0 : 1'bz;  // the PHY, idle
  assign pad_rxer = phy_drv ? 1'b0 : 1'bz;
  pullup (pad_rxd7);  // R157
  pullup (pad_rxer);  // R148

  ku5p_eth #(
      .CLK_HZ            (100_000_000),
      .PHY_RST_CYC       (RST_CYC),
      .PHY_SETTLE_CYC    (SETTLE_CYC),
      .FREQ_WIN_CYC      (400),
      .STRAP_HOLD_DEFAULT(16'(HOLD_DEF))
  ) dut (
      .clk      (clk),
      .rst_n    (rst_n),
      .e_req    (e_req),
      .e_we     (e_we),
      .e_addr   (e_addr),
      .e_wdata  (e_wdata),
      .e_ack    (e_ack),
      .e_rdata  (e_rdata),
      .w_req    (w_req),
      .w_we     (w_we),
      .w_addr   (w_addr),
      .w_wdata  (w_wdata),
      .w_ack    (w_ack),
      .w_rdata  (w_rdata),
      .gtx_clk  (gtx_clk),
      .txd      (txd),
      .tx_en    (tx_en),
      .tx_er    (tx_er),
      .rx_clk   (rx_clk),
      .rxd      ({pad_rxd7, 7'h00}),
      .rx_dv    (1'b0),
      .rx_er    (pad_rxer),
      .rxd7_o   (rxd7_o),
      .rxd7_oe  (rxd7_oe),
      .rx_er_o  (rx_er_o),
      .rx_er_oe (rx_er_oe),
      .phy_rst_n(phy_rst_n),
      .irq      (irq)
  );

  integer errors = 0;
  task automatic fail(input string msg);
    errors++;
    $display("ku5p_eth_phy_tb: FAIL %s", msg);
  endtask

  initial begin
    #5ms;
    $display("ku5p_eth_phy_tb: FAIL watchdog");
    $finish;
  end

  // ---- the PHY model and the pin monitor ------------------------------------
  logic   [1:0] an_latched = 2'bxx;
  integer       latches = 0;
  bit           oe_at_rise = 1'b0;
  integer       clk_n = 0;  // clk cycles since time zero
  integer fall_at = 0, rise_at = 0, oe_off_at = 0;
  integer low_oe_gaps = 0;  // clocks of the low phase with no drive while STRAP_EN
  bit     expect_drive = 1'b0;
  bit     saw_drive = 1'b0;

  always @(posedge clk) clk_n++;

  always @(negedge phy_rst_n) begin
    fall_at = clk_n;
    phy_drv = 1'b0;  // in reset the PHY's pins are inputs
  end

  always @(posedge phy_rst_n) begin
    an_latched = {pad_rxer, pad_rxd7};
    oe_at_rise = rxd7_oe && rx_er_oe;
    rise_at    = clk_n;
    latches++;
    fork
      begin
        repeat (PHY_DRV_DLY) @(posedge clk);
        if (phy_rst_n) phy_drv = 1'b1;
      end
    join_none
  end

  always @(negedge rxd7_oe) oe_off_at = clk_n;

  always @(posedge clk) begin
    if (pad_rxd7 === 1'bx || pad_rxer === 1'bx)
      fail($sformatf("strap pad contention at clk %0d", clk_n));
    if (rxd7_oe !== rx_er_oe) fail("RXD7 and RX_ER drive enables differ");
    if (rxd7_oe) saw_drive = 1'b1;
    if (!phy_rst_n && expect_drive && !rxd7_oe && (clk_n - fall_at) > 2) low_oe_gaps++;
  end

  // ---- bus -------------------------------------------------------------------
  task automatic wbus(input bit we, input logic [7:0] a, input logic [31:0] wd,
                      output logic [31:0] rd);
    integer n;
    @(posedge clk);
    #1;
    w_req   = 1'b1;
    w_we    = we;
    w_addr  = a;
    w_wdata = wd;
    @(posedge clk);
    #1;
    w_req = 1'b0;
    n     = 0;
    while (!w_ack) begin
      @(posedge clk);
      #1;
      if (++n > 100) begin
        fail("bus: no ack");
        break;
      end
    end
    rd = w_rdata;
  endtask

  task automatic wwr(input logic [7:0] a, input logic [31:0] v);
    logic [31:0] d;
    wbus(1'b1, a, v, d);
  endtask

  task automatic wrd(input logic [7:0] a, output logic [31:0] v);
    wbus(1'b0, a, 32'h0, v);
  endtask

  // Wait until the sequence reaches RUN; check the phases in passing.
  task automatic wait_run(input string what);
    logic [31:0] s;
    integer n;
    bit saw1, saw2;
    saw1 = 0;
    saw2 = 0;
    n    = 0;
    do begin
      wrd(8'h08, s);
      if (s[9:8] == 2'd1) begin
        saw1 = 1;
        if (saw2) fail($sformatf("%s: back in the reset phase after settling", what));
      end
      if (s[9:8] == 2'd2) begin
        saw2 = 1;
        if (!s[1]) fail($sformatf("%s: PHY_BUSY clear while settling", what));
        if (!s[0]) fail($sformatf("%s: PHYRST_n bit low while settling", what));
      end
      if (++n > 5000) begin
        fail($sformatf("%s: never reached RUN (STATUS %h)", what, s));
        return;
      end
    end while (s[9:8] != 2'd3);
    if (s[1]) fail($sformatf("%s: PHY_BUSY set in RUN", what));
    if (!saw2) fail($sformatf("%s: no settle phase seen", what));
    if ((clk_n - rise_at) < SETTLE_CYC)
      fail($sformatf(
           "%s: RUN %0d clocks after the rise, settle is %0d", what, clk_n - rise_at, SETTLE_CYC));
  endtask

  // One host-driven reset with the given strap setting; check the pins.
  task automatic strap_reset(input bit en, input logic [1:0] an, input integer hold,
                             input string what);
    integer l0;
    logic [31:0] s;
    l0           = latches;
    expect_drive = en;
    saw_drive    = 1'b0;
    low_oe_gaps  = 0;
    wwr(8'h04, {27'h0, an, en, 1'b0, 1'b1});
    // PHYRST_n must fall within a couple of clocks of the write.
    repeat (3) @(posedge clk);
    if (phy_rst_n !== 1'b0) fail($sformatf("%s: PHYRST_n did not fall", what));
    wrd(8'h08, s);
    if (s[2] !== en) fail($sformatf("%s: STATUS STRAP_DRIVE %0d while low", what, s[2]));
    if (en && (rxd7_o !== an[0] || rx_er_o !== an[1]))
      fail($sformatf("%s: driving RXD7=%b RX_ER=%b", what, rxd7_o, rx_er_o));
    wait (latches != l0);
    if ((rise_at - fall_at) < RST_CYC)
      fail($sformatf("%s: PHYRST_n low %0d clocks, want >= %0d", what, rise_at - fall_at, RST_CYC));
    if (an_latched !== (en ? an : 2'b11))
      fail($sformatf("%s: PHY latched AN=%b, want %b", what, an_latched, en ? an : 2'b11));
    if (oe_at_rise !== en) fail($sformatf("%s: strap drive at the rise = %b", what, oe_at_rise));
    if (low_oe_gaps != 0)
      fail($sformatf("%s: drive missing %0d clocks of the low phase", what, low_oe_gaps));
    wait_run(what);
    if (en) begin
      if ((oe_off_at - rise_at) < hold || (oe_off_at - rise_at) > hold + 2)
        fail($sformatf(
             "%s: drive released %0d clocks after the rise, want %0d",
             what,
             oe_off_at - rise_at,
             hold
             ));
    end else if (saw_drive) fail($sformatf("%s: drove the straps with STRAP_EN off", what));
    if (rxd7_oe || rx_er_oe) fail($sformatf("%s: still driving in RUN", what));
    expect_drive = 1'b0;
  endtask

  // ---- the test ------------------------------------------------------------
  logic [31:0] s;
  integer t0;

  initial begin
    #1;
    if (phy_rst_n !== 1'b0) begin
      // In reset the pin must already be low (after the first clock).
      @(posedge clk);
      #1;
      if (phy_rst_n !== 1'b0) fail("PHYRST_n not low during rst_n");
    end
    repeat (5) @(posedge clk);
    #1 rst_n = 1'b1;
    fall_at = 0;
    wait (latches == 1);
    if (rise_at < RST_CYC) fail($sformatf("power-on: PHYRST_n low %0d clocks", rise_at));
    if (an_latched !== 2'b11) fail($sformatf("power-on: AN latched %b, want 11", an_latched));
    if (saw_drive) fail("power-on: straps driven with STRAP_EN off");
    wait_run("power-on");
    wrd(8'h10, s);
    if (s != HOLD_DEF) fail($sformatf("STRAP_HOLD resets to %0d", s));

    strap_reset(1'b1, 2'b00, HOLD_DEF, "AN=00");
    strap_reset(1'b1, 2'b01, HOLD_DEF, "AN=01");
    strap_reset(1'b1, 2'b10, HOLD_DEF, "AN=10");
    wwr(8'h10, 32'd57);
    strap_reset(1'b1, 2'b00, 57, "AN=00 hold 57");
    strap_reset(1'b0, 2'b00, 57, "STRAP_EN off");

    // PHY_HOLD: low until cleared, then one full low period.
    wwr(8'h04, 32'h0000_001B);  // reset + hold, straps not driven
    t0 = latches;
    repeat (3 * RST_CYC) @(posedge clk);
    if (phy_rst_n !== 1'b0 || latches != t0)
      fail($sformatf("PHY_HOLD: PHYRST_n rose %0d time(s) while held", latches - t0));
    wrd(8'h08, s);
    if (s[9:8] != 2'd0 || !s[1]) fail($sformatf("PHY_HOLD: STATUS %h", s));
    t0 = clk_n;
    wwr(8'h04, 32'h0000_0018);  // release the hold
    wait (phy_rst_n === 1'b1);
    if ((clk_n - t0) < RST_CYC - 5)
      fail($sformatf("PHY_HOLD: rose %0d clocks after release", clk_n - t0));
    wait_run("after hold");

    if (errors == 0) $display("ku5p_eth_phy_tb: PASS");
    else $display("ku5p_eth_phy_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
