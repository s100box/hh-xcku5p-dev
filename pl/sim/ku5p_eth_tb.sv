// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_eth_tb -- ku5p_eth driven over its two bus windows exactly as the host
// tool does, against a GMII link-partner model.
//
// The model runs RX_CLK (125 MHz, or 25 MHz, or stopped), captures what the
// MAC puts on TXD/TX_EN (sampled on GTX_CLK's falling edge, mid-eye, since
// the adapter launches data on the same rising edge it forwards), can echo a
// captured frame back, and injects frames with a good FCS, a bad FCS or
// RX_ER. It checks:
//   * wrapper ID; emac BOARD_ID 0x04; the reset MAC 02:00:00:5C:05:04 (bytes
//     0 and 3-5); PHYRST_n low at power-on then released; LINK and TXCLK_OK
//     come up with a 125 MHz RX_CLK, emac STATUS[4] follows, RXCLK_KHZ in band
//   * set the MAC and read it back
//   * transmit a 42-byte frame: 7 x 0x55, 0xD5, the 42 bytes, 18 pad zeros,
//     FCS over 60 bytes (LSB first), TX_EN exactly 72 clocks; IRQ_STATUS[1]
//     sets; TX_FRAMES counts it; the echo arrives back as a 60-byte frame
//     whose bytes (and retained FCS) are read out of the RX window
//   * inject a 100-byte frame to our MAC; RX_LEN, bytes, FCS in the window;
//     release empties STATUS[0]; RX_FRAMES and RX_BURSTS count it
//   * a frame to another unicast MAC is counted but not queued
//   * a bad-FCS frame to our MAC: queued with STATUS[2], RX_FCS_ERR = 1
//   * a frame with RX_ER: RX_PHY_ERR = 1, STATUS[2]
//   * two frames back to back: RX_DEPTH 2, read out in order
//   * CNT_CLEAR zeroes the counters
//   * RX_CLK at 25 MHz: present, not gigabit, no link, RXCLK_KHZ in band;
//     stopped: nothing present, RXCLK_KHZ 0, TXCLK_OK 0; LINK_MODE force up
//     and force down, then auto again
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_eth_tb;
  localparam int unsigned WIN = 400;  // 4 us windows: 500 counts at 125 MHz

  // ---- DUT ----------------------------------------------------------------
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
  logic [7:0] rxd = '0;
  logic rx_dv = 1'b0, rx_er = 1'b0;
  logic rxd7_o, rxd7_oe, rx_er_o, rx_er_oe;

  always #5 clk = ~clk;

  ku5p_eth #(
      .CLK_HZ            (100_000_000),
      .PHY_RST_CYC       (200),
      .PHY_SETTLE_CYC    (100),
      .FREQ_WIN_CYC      (WIN),
      .STRAP_HOLD_DEFAULT(16'd20)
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
      .rxd      (rxd),
      .rx_dv    (rx_dv),
      .rx_er    (rx_er),
      .rxd7_o   (rxd7_o),
      .rxd7_oe  (rxd7_oe),
      .rx_er_o  (rx_er_o),
      .rx_er_oe (rx_er_oe),
      .phy_rst_n(phy_rst_n),
      .irq      (irq)
  );

  // ---- bookkeeping ----------------------------------------------------------
  integer errors = 0;
  task automatic fail(input string msg);
    errors++;
    $display("ku5p_eth_tb: FAIL %s", msg);
  endtask

  initial begin
    #20ms;
    $display("ku5p_eth_tb: FAIL watchdog");
    $finish;
  end

  // ---- link partner: RX_CLK --------------------------------------------------
  real rx_half = 4.0;
  bit  rx_run = 1'b1;
  always begin
    if (rx_run) begin
      #(rx_half) rx_clk = ~rx_clk;
    end else begin
      rx_clk = 1'b0;
      #1;
    end
  end

  // ---- link partner: the transmit capture ----------------------------------
  logic [7:0] cap[2048];
  integer cap_len = 0, cap_frames = 0, cap_run = 0;
  bit           cap_er = 1'b0;
  bit           echo_en = 1'b0;
  logic   [7:0] echo_buf       [2048];
  integer       echo_len = 0;
  event         cap_done;

  always @(negedge gtx_clk) begin
    if (tx_en) begin
      cap[cap_run] = txd;
      cap_run++;
      if (tx_er) cap_er = 1'b1;
    end else if (cap_run != 0) begin
      cap_len = cap_run;
      cap_run = 0;
      cap_frames++;
      ->cap_done;
    end
  end

  // ---- helpers -------------------------------------------------------------
  function automatic logic [31:0] crc_step(input logic [31:0] c, input logic [7:0] b);
    logic [31:0] x;
    x = c ^ {24'h0, b};
    for (int k = 0; k < 8; k++) x = x[0] ? ((x >> 1) ^ 32'hEDB8_8320) : (x >> 1);
    return x;
  endfunction

  // The frame the injector sends: pkt[0..len-1], then its FCS.
  logic [7:0] pkt[2048];

  // Put pkt on RXD. fcs_mode 0 good, 1 corrupted. er_at >= 0 raises RX_ER
  // on that frame byte. Driven 1 ns after RX_CLK rises (the PHY's clock-to-out).
  task automatic inject(input integer len, input integer fcs_mode, input integer er_at);
    logic [31:0] c;
    logic [ 7:0] fcs[4];
    c = 32'hFFFF_FFFF;
    for (int i = 0; i < len; i++) c = crc_step(c, pkt[i]);
    c      = ~c;
    fcs[0] = c[7:0];
    fcs[1] = c[15:8];
    fcs[2] = c[23:16];
    fcs[3] = c[31:24];
    if (fcs_mode == 1) fcs[1] = fcs[1] ^ 8'h40;
    for (int i = 0; i < 8; i++) begin
      @(posedge rx_clk);
      #1;
      rx_dv = 1'b1;
      rx_er = 1'b0;
      rxd   = (i == 7) ? 8'hD5 : 8'h55;
    end
    for (int i = 0; i < len + 4; i++) begin
      @(posedge rx_clk);
      #1;
      rxd   = (i < len) ? pkt[i] : fcs[i-len];
      rx_er = (i == er_at);
    end
    @(posedge rx_clk);
    #1;
    rx_dv = 1'b0;
    rx_er = 1'b0;
    rxd   = 8'h00;
    repeat (12) @(posedge rx_clk);
  endtask

  // Re-send exactly what was captured (preamble, SFD, body, FCS).
  task automatic echo_back;
    for (int i = 0; i < echo_len; i++) begin
      @(posedge rx_clk);
      #1;
      rx_dv = 1'b1;
      rxd   = echo_buf[i];
    end
    @(posedge rx_clk);
    #1;
    rx_dv = 1'b0;
    rxd   = 8'h00;
    repeat (12) @(posedge rx_clk);
  endtask

  // ---- the register bus, as the UART bridge drives it -----------------------
  task automatic bus_wait(input bit emac, output logic [31:0] data);
    integer n;
    n = 0;
    @(posedge clk);
    #1;
    e_req = 1'b0;
    w_req = 1'b0;
    while (!(emac ? e_ack : w_ack)) begin
      @(posedge clk);
      #1;
      if (++n > 1000) begin
        fail("bus: no ack");
        data = 32'hDEAD_BEEF;
        return;
      end
    end
    data = emac ? e_rdata : w_rdata;
  endtask

  task automatic ewr(input integer n, input logic [7:0] v);
    logic [31:0] d;
    @(posedge clk);
    #1;
    e_req   = 1'b1;
    e_we    = 1'b1;
    e_addr  = 15'(4 * n);
    e_wdata = {24'hABCDEF, v};
    bus_wait(1'b1, d);
  endtask

  task automatic erd(input integer n, output logic [7:0] v);
    logic [31:0] d;
    @(posedge clk);
    #1;
    e_req  = 1'b1;
    e_we   = 1'b0;
    e_addr = 15'(4 * n);
    bus_wait(1'b1, d);
    if (d[31:8] != 0) fail($sformatf("emac read n=%0h upper bits %h", n, d));
    v = d[7:0];
  endtask

  task automatic wwr(input logic [7:0] a, input logic [31:0] v);
    logic [31:0] d;
    @(posedge clk);
    #1;
    w_req   = 1'b1;
    w_we    = 1'b1;
    w_addr  = a;
    w_wdata = v;
    bus_wait(1'b0, d);
  endtask

  task automatic wrd(input logic [7:0] a, output logic [31:0] v);
    @(posedge clk);
    #1;
    w_req  = 1'b1;
    w_we   = 1'b0;
    w_addr = a;
    bus_wait(1'b0, v);
  endtask

  localparam int R = 32'h1000;  // emac register r is byte n = 0x1000 + r
  localparam int RXW = 32'h0800;

  task automatic expect_reg(input integer r, input logic [7:0] want, input logic [7:0] mask,
                            input string what);
    logic [7:0] v;
    erd(R + r, v);
    if ((v & mask) != (want & mask))
      fail($sformatf("%s: reg %02h = %02h, want %02h mask %02h", what, r, v, want, mask));
  endtask

  task automatic expect_cnt(input logic [7:0] a, input logic [31:0] want, input string what);
    logic [31:0] v;
    wrd(a, v);
    if (v != want) fail($sformatf("%s: counter %02h = %0d, want %0d", what, a, v, want));
  endtask

  task automatic wait_status(input integer bit_n, input bit want, input string what);
    logic [31:0] v;
    integer n;
    n = 0;
    do begin
      wrd(8'h08, v);
      if (++n > 3000) begin
        fail($sformatf("%s: wrapper STATUS[%0d] never %0d (STATUS=%h)", what, bit_n, want, v));
        return;
      end
    end while (v[bit_n] != want);
  endtask

  // Wait for a frame at the head of the receive queue.
  task automatic wait_rx(input string what);
    logic [7:0] v;
    integer n;
    n = 0;
    do begin
      erd(R + 0, v);
      if (++n > 2000) begin
        fail($sformatf("%s: STATUS[0] never set", what));
        return;
      end
    end while (!v[0]);
  endtask

  // Read the head frame and compare it with pkt[0..len-1] plus its FCS.
  task automatic check_head(input integer len, input string what);
    logic [7:0] v, lo, hi;
    logic [31:0] c;
    erd(R + 4, lo);
    erd(R + 5, hi);
    if ({hi, lo} != 16'(len)) fail($sformatf("%s: RX_LEN %0d, want %0d", what, {hi, lo}, len));
    for (int i = 0; i < len; i++) begin
      erd(RXW + i, v);
      if (v !== pkt[i]) begin
        fail($sformatf("%s: rx byte %0d = %02h, want %02h", what, i, v, pkt[i]));
        break;
      end
    end
    c = 32'hFFFF_FFFF;
    for (int i = 0; i < len; i++) c = crc_step(c, pkt[i]);
    c = ~c;
    for (int i = 0; i < 4; i++) begin
      erd(RXW + len + i, v);
      if (v !== c[8*i+:8])
        fail($sformatf("%s: rx FCS byte %0d = %02h, want %02h", what, i, v, c[8*i+:8]));
    end
  endtask

  // Our MAC after the test sets it.
  localparam logic [47:0] MYMAC = 48'h02_12_34_56_78_9A;

  task automatic build_pkt(input logic [47:0] dst, input integer len, input integer seed);
    for (int i = 0; i < 6; i++) pkt[i] = dst[47-8*i-:8];
    for (int i = 0; i < 6; i++) pkt[6+i] = 8'hA0 + 8'(i);
    pkt[12] = 8'h08;
    pkt[13] = 8'h00;
    for (int i = 14; i < len; i++) pkt[i] = 8'(i * 7 + seed);
  endtask

  // ---- the test ------------------------------------------------------------
  logic   [31:0] v32;
  logic   [ 7:0] v8;
  logic   [31:0] c;
  integer        rst_low_clks;

  initial begin
    // Power-on: PHYRST_n must already be low, and stay low a while.
    repeat (4) @(posedge clk);
    #1 rst_n = 1'b1;
    rst_low_clks = 0;
    while (phy_rst_n !== 1'b1 && rst_low_clks < 10000) begin
      @(posedge clk);
      rst_low_clks++;
    end
    if (rst_low_clks < 200) fail($sformatf("PHYRST_n low only %0d clocks", rst_low_clks));

    wrd(8'h00, v32);
    if (v32 != 32'h4554_4801) fail($sformatf("wrapper ID %h", v32));
    wait_status(1, 1'b0, "reset sequence");
    wait_status(5, 1'b1, "link at 125 MHz");
    wait_status(6, 1'b1, "tx clock at 125 MHz");
    wrd(8'h08, v32);
    if (v32[4:3] != 2'b11 || v32[9:8] != 2'd3 || v32[0] != 1'b1 || v32[2] != 1'b0)
      fail($sformatf("wrapper STATUS %h after bring-up", v32));
    wrd(8'h0C, v32);
    if (v32 < 495 || v32 > 505) fail($sformatf("RXCLK_KHZ %0d at 125 MHz, want ~500", v32));

    expect_reg('h15, 8'h04, 8'hFF, "BOARD_ID");
    expect_reg('h00, 8'h10, 8'h1F, "emac STATUS after link");
    expect_reg('h08, 8'h02, 8'hFF, "reset MAC 0");
    expect_reg('h0B, 8'h5C, 8'hFF, "reset MAC 3");
    expect_reg('h0C, 8'h05, 8'hFF, "reset MAC 4");
    expect_reg('h0D, 8'h04, 8'hFF, "reset MAC 5");

    // Set the station address and read it back.
    for (int i = 0; i < 6; i++) ewr(R + 8 + i, MYMAC[47-8*i-:8]);
    for (int i = 0; i < 6; i++) expect_reg(8 + i, MYMAC[47-8*i-:8], 8'hFF, "MAC readback");

    // ---- transmit ----
    build_pkt(48'hFFFF_FFFF_FFFF, 42, 3);
    for (int i = 0; i < 6; i++) pkt[6+i] = MYMAC[47-8*i-:8];
    for (int i = 0; i < 42; i++) ewr(i, pkt[i]);
    for (int i = 42; i < 60; i++) pkt[i] = 8'h00;  // the pad the MAC must add
    ewr(R + 2, 8'd42);
    ewr(R + 3, 8'd0);
    ewr(R + 6, 8'hFF);  // clear IRQ_STATUS
    ewr(R + 1, 8'h01);  // start
    fork
      begin
        @(cap_done);
      end
      begin
        repeat (5000) @(posedge clk);
        fail("transmit: no frame on TXD");
      end
    join_any
    disable fork;
    if (cap_len != 72) fail($sformatf("transmit: TX_EN for %0d clocks, want 72", cap_len));
    if (cap_er) fail("transmit: TX_ER asserted");
    for (int i = 0; i < 7; i++)
    if (cap[i] !== 8'h55) fail($sformatf("transmit: preamble byte %0d = %02h", i, cap[i]));
    if (cap[7] !== 8'hD5) fail($sformatf("transmit: SFD = %02h", cap[7]));
    for (int i = 0; i < 60; i++)
    if (cap[8+i] !== pkt[i]) begin
      fail($sformatf("transmit: byte %0d = %02h, want %02h", i, cap[8+i], pkt[i]));
      break;
    end
    c = 32'hFFFF_FFFF;
    for (int i = 0; i < 60; i++) c = crc_step(c, pkt[i]);
    c = ~c;
    for (int i = 0; i < 4; i++)
    if (cap[68+i] !== c[8*i+:8])
      fail($sformatf("transmit: FCS byte %0d = %02h, want %02h", i, cap[68+i], c[8*i+:8]));
    repeat (40) @(posedge clk);
    expect_reg('h06, 8'h02, 8'h02, "transmit: IRQ_STATUS tx done");
    expect_reg('h00, 8'h00, 8'h02, "transmit: not busy after");
    expect_cnt(8'h20, 1, "TX_FRAMES");

    // The partner echoes it: a broadcast, so it is queued, 60 bytes long.
    for (int i = 0; i < cap_len; i++) echo_buf[i] = cap[i];
    echo_len = cap_len;
    echo_back;
    wait_rx("echo");
    check_head(60, "echo");
    ewr(R + 1, 8'h02);  // release
    expect_reg('h00, 8'h00, 8'h01, "echo released");
    expect_cnt(8'h28, 1, "RX_FRAMES after echo");

    // ---- receive a frame addressed to us ----
    build_pkt(MYMAC, 100, 11);
    inject(100, 0, -1);
    wait_rx("unicast");
    expect_reg('h00, 8'h01, 8'h05, "unicast: ready, no error");
    check_head(100, "unicast");
    ewr(R + 1, 8'h02);
    expect_reg('h00, 8'h00, 8'h01, "unicast released");
    expect_cnt(8'h28, 2, "RX_FRAMES after unicast");
    expect_cnt(8'h24, 2, "RX_BURSTS after unicast");

    // ---- another station's frame: counted, not queued ----
    build_pkt(48'h02_99_99_99_99_99, 64, 5);
    inject(64, 0, -1);
    repeat (100) @(posedge clk);
    expect_reg('h00, 8'h00, 8'h01, "foreign unicast not queued");
    expect_cnt(8'h28, 3, "RX_FRAMES after foreign");
    expect_cnt(8'h2C, 0, "RX_FCS_ERR after foreign");

    // ---- bad FCS ----
    build_pkt(MYMAC, 80, 21);
    inject(80, 1, -1);
    wait_rx("bad fcs");
    expect_reg('h00, 8'h05, 8'h05, "bad fcs: ready with error");
    expect_cnt(8'h2C, 1, "RX_FCS_ERR");
    expect_cnt(8'h30, 0, "RX_PHY_ERR after bad fcs");
    ewr(R + 1, 8'h06);  // release + clear flags
    expect_reg('h00, 8'h00, 8'h05, "bad fcs released");

    // ---- RX_ER inside a frame ----
    build_pkt(MYMAC, 70, 33);
    inject(70, 0, 30);
    wait_rx("rx_er");
    expect_reg('h00, 8'h05, 8'h05, "rx_er: ready with error");
    expect_cnt(8'h30, 1, "RX_PHY_ERR");
    expect_cnt(8'h2C, 1, "RX_FCS_ERR after rx_er");
    ewr(R + 1, 8'h06);

    // ---- two frames back to back, read in order ----
    build_pkt(MYMAC, 64, 40);
    inject(64, 0, -1);
    build_pkt(MYMAC, 90, 50);
    inject(90, 0, -1);
    repeat (20) @(posedge clk);
    expect_reg('h17, 8'h02, 8'hFF, "RX_DEPTH two queued");
    build_pkt(MYMAC, 64, 40);
    check_head(64, "first of two");
    ewr(R + 1, 8'h02);
    build_pkt(MYMAC, 90, 50);
    wait_rx("second of two");
    check_head(90, "second of two");
    ewr(R + 1, 8'h02);
    expect_reg('h00, 8'h00, 8'h01, "both released");
    expect_cnt(8'h28, 7, "RX_FRAMES total");

    // ---- counter clear ----
    wwr(8'h14, 32'h1);
    expect_cnt(8'h20, 0, "TX_FRAMES cleared");
    expect_cnt(8'h24, 0, "RX_BURSTS cleared");
    expect_cnt(8'h28, 0, "RX_FRAMES cleared");
    expect_cnt(8'h2C, 0, "RX_FCS_ERR cleared");
    expect_cnt(8'h30, 0, "RX_PHY_ERR cleared");

    // ---- link detect ----
    rx_half = 20.0;  // 25 MHz: a 100 Mb/s link
    wait_status(5, 1'b0, "25 MHz drops link");
    repeat (3 * WIN) @(posedge clk);
    wrd(8'h08, v32);
    if (v32[3] != 1'b1 || v32[4] != 1'b0 || v32[5] != 1'b0)
      fail($sformatf("25 MHz: STATUS %h, want present, not gigabit, no link", v32));
    wrd(8'h0C, v32);
    if (v32 < 98 || v32 > 102) fail($sformatf("RXCLK_KHZ %0d at 25 MHz, want ~100", v32));
    expect_reg('h00, 8'h00, 8'h10, "emac STATUS link down at 25 MHz");

    rx_run = 1'b0;  // no clock at all
    wait_status(3, 1'b0, "stopped clock not present");
    repeat (3 * WIN) @(posedge clk);
    wrd(8'h08, v32);
    if (v32[6:3] != 4'b0000) fail($sformatf("stopped: STATUS %h", v32));
    wrd(8'h0C, v32);
    if (v32 != 0) fail($sformatf("RXCLK_KHZ %0d with no clock", v32));

    wwr(8'h04, 32'h0000_0118);  // force up (straps as reset)
    wrd(8'h08, v32);
    if (v32[5] != 1'b1) fail($sformatf("force up: STATUS %h", v32));
    repeat (4) @(posedge clk);
    expect_reg('h00, 8'h10, 8'h10, "emac STATUS forced link");

    rx_half = 4.0;
    rx_run  = 1'b1;
    wwr(8'h04, 32'h0000_0218);  // force down with a clock
    repeat (4 * WIN) @(posedge clk);
    wrd(8'h08, v32);
    if (v32[5] != 1'b0 || v32[4] != 1'b1) fail($sformatf("force down: STATUS %h", v32));
    wwr(8'h04, 32'h0000_0018);  // auto again
    wait_status(5, 1'b1, "auto link returns");

    if (errors == 0) $display("ku5p_eth_tb: PASS");
    else $display("ku5p_eth_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
