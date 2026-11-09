// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_bus_cdc_tb -- the register bus's clock-domain crossing.
//
// Two instances, both with a 100 MHz register clock:
//   u_direct  driven straight from the bench, so requests can be issued back
//             to back (the next req in the cycle after ack); far side a
//             memory at 237.1 MHz.
//   u_cdc     behind the real ku5p_bus_decode on its qsfp port, so the
//             decoder's 65,536-cycle timeout is the one in play; far side a
//             memory whose clock the bench can stop, restart and re-period.
// Each far memory acks 1-4 of its own cycles after m_req, flags a second
// m_req while one is pending, and counts requests. Checked:
//   - reads return what was written, over far clocks of 33.3 MHz (slower),
//     100.3 MHz (nearly equal) and 237.1 MHz (faster), and back to back;
//   - one far request per near request, every one acknowledged;
//   - far clock dead: the decoder times the request out (DEAD_BEEF); a
//     second request while the first is still in flight also times out and
//     is never delivered; when the clock starts, the late ack of the first
//     is swallowed (the decoder sees no stray ack), and the next access
//     returns correct data;
//   - the late ack arriving in the very cycle a new request reaches the
//     crossing: the new request must get its own answer (or a timeout),
//     never the abandoned request's data;
//   - u_direct's far side reset on its own, idle and with a request in
//     flight, with either toggle state: no request is replayed, no stray
//     ack reaches the near side, and the next accesses return correct data.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_bus_cdc_tb;

  localparam int NS = 17;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic   rst_n = 1'b0;

  integer errors = 0;
  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  // ---- far clocks ----------------------------------------------------------
  real  fhalf = 15.0;  // u_cdc far half period (ns); 0 = stopped
  logic fclk = 1'b0;
  always begin
    if (fhalf > 0.0) begin
      #(fhalf);
      fclk = ~fclk;
    end else begin
      #1;
    end
  end
  logic dclk = 1'b0;
  always #(2.109) dclk = ~dclk;  // 237.1 MHz
  logic drst_n = 1'b1;  // u_direct's far reset, on its own

  // ---- far memory model (one per instance) ---------------------------------

  // ==== u_direct ============================================================
  logic d_req = 1'b0, d_we = 1'b0;
  logic [ 7:0] d_addr = 8'd0;
  logic [31:0] d_wdata = 32'd0;
  wire         d_ack;
  wire  [31:0] d_rdata;
  wire dm_req, dm_we;
  wire  [ 7:0] dm_addr;
  wire  [31:0] dm_wdata;
  logic        dm_ack = 1'b0;
  logic [31:0] dm_rdata = 32'd0;

  ku5p_bus_cdc #(
      .AW(8)
  ) u_direct (
      .s_clk  (clk),
      .s_rst_n(rst_n),
      .s_req  (d_req),
      .s_we   (d_we),
      .s_addr (d_addr),
      .s_wdata(d_wdata),
      .s_ack  (d_ack),
      .s_rdata(d_rdata),
      .m_clk  (dclk),
      .m_rst_n(rst_n && drst_n),
      .m_req  (dm_req),
      .m_we   (dm_we),
      .m_addr (dm_addr),
      .m_wdata(dm_wdata),
      .m_ack  (dm_ack),
      .m_rdata(dm_rdata)
  );

  logic [31:0] dmem[64];
  integer d_cd = 0, d_nreq = 0;
  logic d_pend = 1'b0;
  logic [7:0] d_hold;
  always @(posedge dclk) begin
    dm_ack <= 1'b0;
    if (dm_req) begin
      if (d_pend) fail("direct: far request while one is pending");
      d_nreq = d_nreq + 1;
      d_pend = 1'b1;
      d_hold = dm_addr;
      if (dm_we) dmem[dm_addr[7:2]] = dm_wdata;
      d_cd = $urandom_range(1, 4);
    end
    if (d_pend) begin
      if (d_cd == 1) begin
        dm_ack   <= 1'b1;
        dm_rdata <= dmem[d_hold[7:2]];
        d_pend = 1'b0;
      end
      d_cd = d_cd - 1;
    end
  end

  // ==== u_cdc behind the decoder ============================================
  logic m_req = 1'b0, m_we = 1'b0;
  logic [23:0] m_addr = 24'd0;
  logic [31:0] m_wdata = 32'd0;
  wire         m_ack;
  wire  [31:0] m_rdata;
  wire         m_timeout;
  wire to_sticky, um_sticky;

  wire  [NS-1:0] s_req;
  wire  [NS-1:0] s_we;
  wire    [31:0] s_wdata [NS];
  wire  [NS-1:0] s_ack;
  wire    [31:0] s_rdata [NS];
  wire    [15:0] s_off   [NS];

  wire [7:0] s_addr_sys;
  assign s_off[0] = {8'd0, s_addr_sys};
  wire [7:0] s_addr_gpio;
  assign s_off[1] = {8'd0, s_addr_gpio};
  wire [7:0] s_addr_freq;
  assign s_off[2] = {8'd0, s_addr_freq};
  wire [7:0] s_addr_fanbeep;
  assign s_off[3] = {8'd0, s_addr_fanbeep};
  wire [9:0] s_addr_sysmon;
  assign s_off[4] = {6'd0, s_addr_sysmon};
  wire [5:0] s_addr_i2c0;
  assign s_off[5] = {10'd0, s_addr_i2c0};
  wire [5:0] s_addr_i2c1;
  assign s_off[6] = {10'd0, s_addr_i2c1};
  wire [5:0] s_addr_i2c2;
  assign s_off[7] = {10'd0, s_addr_i2c2};
  wire [5:0] s_addr_spi;
  assign s_off[8] = {10'd0, s_addr_spi};
  wire [5:0] s_addr_onewire;
  assign s_off[9] = {10'd0, s_addr_onewire};
  wire [5:0] s_addr_qspi;
  assign s_off[10] = {10'd0, s_addr_qspi};
  wire [11:0] s_addr_ddr4;
  assign s_off[11] = {4'd0, s_addr_ddr4};
  wire [11:0] s_addr_sd;
  assign s_off[12] = {4'd0, s_addr_sd};
  wire [11:0] s_addr_hdmi;
  assign s_off[13] = {4'd0, s_addr_hdmi};
  wire [13:0] s_addr_qsfp;
  assign s_off[14] = {2'd0, s_addr_qsfp};
  wire [14:0] s_addr_eth;
  assign s_off[15] = {1'd0, s_addr_eth};
  wire [7:0] s_addr_ethctl;
  assign s_off[16] = {8'd0, s_addr_ethctl};

  ku5p_bus_decode u_dec (
      .clk            (clk),
      .rst_n          (rst_n),
      .m_req          (m_req),
      .m_we           (m_we),
      .m_addr         (m_addr),
      .m_wdata        (m_wdata),
      .m_ack          (m_ack),
      .m_rdata        (m_rdata),
      .m_timeout      (m_timeout),
      .timeout_sticky (to_sticky),
      .unmapped_sticky(um_sticky),
      .timeout_clr    (1'b0),
      .unmapped_clr   (1'b0),
      .sys_req        (s_req[0]),
      .sys_we         (s_we[0]),
      .sys_addr       (s_addr_sys),
      .sys_wdata      (s_wdata[0]),
      .sys_ack        (s_ack[0]),
      .sys_rdata      (s_rdata[0]),
      .gpio_req       (s_req[1]),
      .gpio_we        (s_we[1]),
      .gpio_addr      (s_addr_gpio),
      .gpio_wdata     (s_wdata[1]),
      .gpio_ack       (s_ack[1]),
      .gpio_rdata     (s_rdata[1]),
      .freq_req       (s_req[2]),
      .freq_we        (s_we[2]),
      .freq_addr      (s_addr_freq),
      .freq_wdata     (s_wdata[2]),
      .freq_ack       (s_ack[2]),
      .freq_rdata     (s_rdata[2]),
      .fanbeep_req    (s_req[3]),
      .fanbeep_we     (s_we[3]),
      .fanbeep_addr   (s_addr_fanbeep),
      .fanbeep_wdata  (s_wdata[3]),
      .fanbeep_ack    (s_ack[3]),
      .fanbeep_rdata  (s_rdata[3]),
      .sysmon_req     (s_req[4]),
      .sysmon_we      (s_we[4]),
      .sysmon_addr    (s_addr_sysmon),
      .sysmon_wdata   (s_wdata[4]),
      .sysmon_ack     (s_ack[4]),
      .sysmon_rdata   (s_rdata[4]),
      .i2c0_req       (s_req[5]),
      .i2c0_we        (s_we[5]),
      .i2c0_addr      (s_addr_i2c0),
      .i2c0_wdata     (s_wdata[5]),
      .i2c0_ack       (s_ack[5]),
      .i2c0_rdata     (s_rdata[5]),
      .i2c1_req       (s_req[6]),
      .i2c1_we        (s_we[6]),
      .i2c1_addr      (s_addr_i2c1),
      .i2c1_wdata     (s_wdata[6]),
      .i2c1_ack       (s_ack[6]),
      .i2c1_rdata     (s_rdata[6]),
      .i2c2_req       (s_req[7]),
      .i2c2_we        (s_we[7]),
      .i2c2_addr      (s_addr_i2c2),
      .i2c2_wdata     (s_wdata[7]),
      .i2c2_ack       (s_ack[7]),
      .i2c2_rdata     (s_rdata[7]),
      .spi_req        (s_req[8]),
      .spi_we         (s_we[8]),
      .spi_addr       (s_addr_spi),
      .spi_wdata      (s_wdata[8]),
      .spi_ack        (s_ack[8]),
      .spi_rdata      (s_rdata[8]),
      .onewire_req    (s_req[9]),
      .onewire_we     (s_we[9]),
      .onewire_addr   (s_addr_onewire),
      .onewire_wdata  (s_wdata[9]),
      .onewire_ack    (s_ack[9]),
      .onewire_rdata  (s_rdata[9]),
      .qspi_req       (s_req[10]),
      .qspi_we        (s_we[10]),
      .qspi_addr      (s_addr_qspi),
      .qspi_wdata     (s_wdata[10]),
      .qspi_ack       (s_ack[10]),
      .qspi_rdata     (s_rdata[10]),
      .ddr4_req       (s_req[11]),
      .ddr4_we        (s_we[11]),
      .ddr4_addr      (s_addr_ddr4),
      .ddr4_wdata     (s_wdata[11]),
      .ddr4_ack       (s_ack[11]),
      .ddr4_rdata     (s_rdata[11]),
      .sd_req         (s_req[12]),
      .sd_we          (s_we[12]),
      .sd_addr        (s_addr_sd),
      .sd_wdata       (s_wdata[12]),
      .sd_ack         (s_ack[12]),
      .sd_rdata       (s_rdata[12]),
      .hdmi_req       (s_req[13]),
      .hdmi_we        (s_we[13]),
      .hdmi_addr      (s_addr_hdmi),
      .hdmi_wdata     (s_wdata[13]),
      .hdmi_ack       (s_ack[13]),
      .hdmi_rdata     (s_rdata[13]),
      .qsfp_req       (s_req[14]),
      .qsfp_we        (s_we[14]),
      .qsfp_addr      (s_addr_qsfp),
      .qsfp_wdata     (s_wdata[14]),
      .qsfp_ack       (s_ack[14]),
      .qsfp_rdata     (s_rdata[14]),
      .eth_req        (s_req[15]),
      .eth_we         (s_we[15]),
      .eth_addr       (s_addr_eth),
      .eth_wdata      (s_wdata[15]),
      .eth_ack        (s_ack[15]),
      .eth_rdata      (s_rdata[15]),
      .ethctl_req     (s_req[16]),
      .ethctl_we      (s_we[16]),
      .ethctl_addr    (s_addr_ethctl),
      .ethctl_wdata   (s_wdata[16]),
      .ethctl_ack     (s_ack[16]),
      .ethctl_rdata   (s_rdata[16])
  );

  // Every slave but qsfp (14) acks the cycle after req with 0.
  logic [NS-1:0] other_ack = '0;
  always @(posedge clk) other_ack <= s_req & ~(NS'(1) << 14);
  for (genvar i = 0; i < NS; i++) begin : g_s
    if (i != 14) begin : g_other
      assign s_ack[i]   = other_ack[i];
      assign s_rdata[i] = 32'd0;
    end
  end

  wire fm_req, fm_we;
  wire  [13:0] fm_addr;
  wire  [31:0] fm_wdata;
  logic        fm_ack = 1'b0;
  logic [31:0] fm_rdata = 32'd0;
  // The crossing's near side, watched for a stray ack.
  wire         c_ack;

  ku5p_bus_cdc #(
      .AW(14)
  ) u_cdc (
      .s_clk  (clk),
      .s_rst_n(rst_n),
      .s_req  (s_req[14]),
      .s_we   (s_we[14]),
      .s_addr (s_addr_qsfp),
      .s_wdata(s_wdata[14]),
      .s_ack  (c_ack),
      .s_rdata(s_rdata[14]),
      .m_clk  (fclk),
      .m_rst_n(rst_n),
      .m_req  (fm_req),
      .m_we   (fm_we),
      .m_addr (fm_addr),
      .m_wdata(fm_wdata),
      .m_ack  (fm_ack),
      .m_rdata(fm_rdata)
  );
  assign s_ack[14] = c_ack;

  logic [31:0] fmem[64];
  integer f_cd = 0, f_nreq = 0;
  logic f_pend = 1'b0;
  logic [13:0] f_hold;
  always @(posedge fclk) begin
    fm_ack <= 1'b0;
    if (fm_req) begin
      if (f_pend) fail("far request while one is pending");
      f_nreq = f_nreq + 1;
      f_pend = 1'b1;
      f_hold = fm_addr;
      if (fm_we) fmem[fm_addr[7:2]] = fm_wdata;
      f_cd = $urandom_range(1, 4);
    end
    if (f_pend) begin
      if (f_cd == 1) begin
        fm_ack   <= 1'b1;
        fm_rdata <= fmem[f_hold[7:2]];
        f_pend = 1'b0;
      end
      f_cd = f_cd - 1;
    end
  end

  // Acks from u_direct while the bench is not waiting for one. direct()
  // clears d_wait at the negedge where it sees ack, one edge before ack
  // falls, hence the delayed copy.
  logic d_wait = 1'b0, d_wait_q = 1'b0;
  integer d_stray = 0, d_acks = 0;
  always @(posedge clk) begin
    if (d_ack) d_acks = d_acks + 1;
    if (d_ack && !d_wait && !d_wait_q) d_stray = d_stray + 1;
    d_wait_q = d_wait;
  end

  // ---- near-side helpers ---------------------------------------------------
  task automatic direct(input logic w, input logic [7:0] a, input logic [31:0] d,
                        output logic [31:0] rd);
    // Called at a negedge; presents req for one cycle and returns at the
    // negedge where ack is seen, so the next call's req follows at once.
    d_wait = 1'b1;
    req_d(w, a, d);
    while (!d_ack) @(negedge clk);
    rd     = d_rdata;
    d_wait = 1'b0;
  endtask

  // Reset u_direct's far side alone for a few of its clocks, then let both
  // sides settle.
  task automatic far_reset();
    @(negedge dclk);
    drst_n = 1'b0;
    repeat (6) @(negedge dclk);
    drst_n = 1'b1;
    repeat (10) @(negedge clk);
  endtask

  // Far reset with the toggles in the state an even or odd number of
  // completed requests leaves them, idle or with one request in flight.
  task automatic far_reset_case(input string what, input int n, input bit in_flight);
    logic [31:0] rd, v;
    integer n0, s0, a0;
    for (int k = 0; k < n; k++) direct(1'b1, 8'(4 * k), 32'hF00D_0000 + k, rd);
    @(negedge clk);  // past the last ack
    n0     = d_nreq;
    s0     = d_stray;
    a0     = d_acks;
    // An in-flight request may still complete before the reset lands: at
    // most one ack is its own.
    d_wait = in_flight;
    if (in_flight) begin
      req_d(1'b1, 8'h40, 32'hBAD0_0000);
      repeat (2) @(negedge dclk);  // reached the far side's synchronizer
    end
    far_reset();
    d_wait = 1'b0;
    repeat (50) @(negedge clk);
    if (d_stray != s0 || d_acks - a0 > (in_flight ? 1 : 0))
      fail($sformatf("%s: %0d acks after a far reset", what, d_acks - a0));
    if (d_nreq - n0 > (in_flight ? 1 : 0))
      fail($sformatf("%s: %0d far requests replayed after a far reset", what, d_nreq - n0));
    for (int k = 0; k < 4; k++) begin
      v = $urandom;
      direct(1'b1, 8'(4 * k), v, rd);
      direct(1'b0, 8'(4 * k), 0, rd);
      if (rd != v) fail($sformatf("%s: read %h after a far reset, want %h", what, rd, v));
    end
  endtask

  task automatic req_d(input logic w, input logic [7:0] a, input logic [31:0] d);
    d_req   = 1'b1;
    d_we    = w;
    d_addr  = a;
    d_wdata = d;
    @(negedge clk);
    d_req = 1'b0;
  endtask

  task automatic access (input logic w, input logic [23:0] a, input logic [31:0] d,
                         output logic [31:0] rd, output logic to);
    @(negedge clk);
    m_req   = 1'b1;
    m_we    = w;
    m_addr  = a;
    m_wdata = d;
    @(negedge clk);
    m_req = 1'b0;
    while (!m_ack) @(negedge clk);
    rd = m_rdata;
    to = m_timeout;
  endtask

  // Count acks reaching the decoder from the crossing while it is not
  // waiting on it: the decoder would ignore them, but the crossing is
  // supposed to swallow a late ack itself.
  integer stray = 0;
  always @(posedge clk) if (c_ack && !(u_dec.busy && u_dec.sel == 5'd14)) stray = stray + 1;

  task automatic soak(input string what, input int n);
    logic [31:0] rd, v;
    logic   to;
    integer f0;
    f0 = f_nreq;
    for (int k = 0; k < n; k++) begin
      v = $urandom;
      access (1'b1, 24'h4000 + 24'(4 * (k % 64)), v, rd, to);
      if (to) fail($sformatf("%s: write timed out", what));
      access (1'b0, 24'h4000 + 24'(4 * (k % 64)), 0, rd, to);
      if (to || rd != v) fail($sformatf("%s: read %h (to %b), want %h", what, rd, to, v));
    end
    if (f_nreq - f0 != 2 * n)
      fail($sformatf("%s: %0d far requests for %0d", what, f_nreq - f0, 2 * n));
  endtask

  logic [31:0] rd, v;
  logic to;
  integer n0, st0;

  // Watchdog: the u_direct waits have no timeout of their own.
  initial begin
    #20_000_000;
    $display("ku5p_bus_cdc_tb: FAIL watchdog (%0d errors before)", errors);
    $finish;
  end

  initial begin
    for (int i = 0; i < 64; i++) begin
      dmem[i] = 32'h0;
      fmem[i] = 32'h0;
    end
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    repeat (5) @(negedge clk);

    // ---- u_direct: back to back ----
    for (int k = 0; k < 64; k++) direct(1'b1, 8'(4 * k), 32'hC0DE_0000 + k, rd);
    for (int k = 0; k < 64; k++) begin
      direct(1'b0, 8'(4 * k), 0, rd);
      if (rd != 32'hC0DE_0000 + k) fail($sformatf("direct read %0d: %h", k, rd));
    end
    for (int k = 0; k < 200; k++) begin
      v = $urandom;
      direct(1'b1, 8'(4 * (k % 64)), v, rd);
      direct(1'b0, 8'(4 * (k % 64)), 0, rd);
      if (rd != v) fail($sformatf("direct soak %0d: %h, want %h", k, rd, v));
    end
    if (d_nreq != 128 + 400) fail($sformatf("direct: %0d far requests for 528", d_nreq));
    if (d_stray != 0) fail($sformatf("direct: %0d stray acks", d_stray));

    // ---- u_direct: far side reset on its own ----
    far_reset_case("far reset, idle, even", 2, 1'b0);
    far_reset_case("far reset, idle, odd", 1, 1'b0);
    far_reset_case("far reset, in flight, even", 2, 1'b1);
    far_reset_case("far reset, in flight, odd", 1, 1'b1);

    // ---- u_cdc through the decoder at three far clocks ----
    fhalf = 15.0;  // 33.3 MHz
    soak("33.3 MHz", 100);
    fhalf = 4.987;  // 100.26 MHz
    soak("100.3 MHz", 100);
    fhalf = 2.109;  // 237.1 MHz
    soak("237.1 MHz", 100);
    if (stray != 0) fail($sformatf("%0d stray acks with a live clock", stray));

    // ---- dead far clock ----
    access (1'b1, 24'h4010, 32'h1111_1111, rd, to);
    access (1'b1, 24'h4020, 32'h2222_2222, rd, to);
    access (1'b1, 24'h4030, 32'h3333_3333, rd, to);
    @(negedge fclk);
    fhalf = 0.0;
    n0    = f_nreq;
    access (1'b1, 24'h4010, 32'hAAAA_AAAA, rd, to);  // W1: in flight, abandoned
    if (!to || rd != 32'hDEAD_BEEF) fail("dead clock: write did not time out");
    access (1'b0, 24'h4020, 0, rd, to);  // R2: never launched
    if (!to || rd != 32'hDEAD_BEEF) fail("dead clock: read did not time out");
    repeat (100) @(negedge clk);
    fhalf = 6.0;  // the clock starts late
    repeat (200) @(negedge clk);
    if (stray != 0) fail($sformatf("late ack not swallowed (%0d stray acks)", stray));
    if (f_nreq - n0 != 1)
      fail($sformatf("%0d far requests after the restart, want 1 (W1 only)", f_nreq - n0));
    access (1'b0, 24'h4020, 0, rd, to);
    if (to || rd != 32'h2222_2222)
      fail($sformatf("first access after restart: %h (to %b)", rd, to));
    access (1'b0, 24'h4030, 0, rd, to);
    if (to || rd != 32'h3333_3333)
      fail($sformatf("second access after restart: %h (to %b)", rd, to));
    // W1 was delivered late: the memory has its data. This is what the
    // crossing does (a request, once launched, completes); the host saw a
    // timeout for it and must treat its outcome as unknown.
    access (1'b0, 24'h4010, 0, rd, to);
    if (to || rd != 32'hAAAA_AAAA) fail($sformatf("late write not delivered: %h", rd));
    soak("after restart", 20);

    // ---- the late ack in the very cycle a new request arrives ----
    // R1 times out on a dead clock, nothing else is sent, then the clock
    // starts. When the returning ack is one s_clk edge from being seen, a
    // new request R2 is issued so that its req reaches the crossing in the
    // same cycle the ack does.
    access (1'b1, 24'h4040, 32'h4444_4444, rd, to);
    access (1'b1, 24'h4050, 32'h5555_5555, rd, to);
    @(negedge fclk);
    fhalf = 0.0;
    access (1'b0, 24'h4040, 0, rd, to);  // R1
    if (!to) fail("race setup: R1 did not time out");
    fhalf = 3.3;
    st0   = stray;
    while (!(u_cdc.ack_sync[0] != u_cdc.ack_seen && u_cdc.ack_sync[1] == u_cdc.ack_seen))
    @(negedge clk);
    // m_req set now is sampled at the next posedge; the decoder's qsfp_req
    // is high the cycle after it, the same cycle the crossing sees the ack.
    m_req  = 1'b1;
    m_we   = 1'b0;
    m_addr = 24'h4050;  // R2
    @(negedge clk);
    m_req = 1'b0;
    if (!(u_cdc.s_req && u_cdc.ack_sync[1] != u_cdc.ack_seen))
      fail("race setup: R2 did not meet the returning ack");
    while (!m_ack) @(negedge clk);
    rd = m_rdata;
    to = m_timeout;
    if (!to && rd != 32'h5555_5555)
      fail($sformatf("R2 answered with %h: the abandoned R1's data (want 55555555 or a timeout)", rd
           ));
    // Whatever happened, the crossing must recover.
    soak("after the race", 20);

    if (errors == 0) $display("ku5p_bus_cdc_tb: PASS");
    else $display("ku5p_bus_cdc_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
