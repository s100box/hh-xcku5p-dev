// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_bus_decode_tb -- the address decoder against SPEC.md's map.
//
// Every slave port has a bench responder whose read data names the slave
// and echoes the offset it was given, and which counts the requests it saw.
// Checked:
//   - the first and last word of every window reach that slave (and no
//     other) with the right offset, direction and write data;
//   - addresses in the gaps between windows and above the map ack in one
//     cycle with 0, reach no slave, and set the unmapped sticky only;
//   - latency: slave ack L cycles after its req -> master ack L+2 cycles
//     after m_req;
//   - a slave that never acks: ack at exactly 65,537 cycles, DEAD_BEEF,
//     m_timeout for that one cycle only, timeout sticky;
//   - an ack at the 65,535th cycle after the slave req still wins; one at
//     the 65,536th is too late and is ignored when it comes;
//   - an ack from a slave not being waited on is ignored, including the
//     late ack of a timed-out request arriving during a later request;
//   - sticky clears, and an event in the clearing cycle wins.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_bus_decode_tb;

  localparam int NS = 17;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic        rst_n = 1'b0;

  logic        m_req = 1'b0;
  logic        m_we = 1'b0;
  logic [23:0] m_addr = 24'd0;
  logic [31:0] m_wdata = 32'd0;
  wire         m_ack;
  wire  [31:0] m_rdata;
  wire         m_timeout;
  wire timeout_sticky, unmapped_sticky;
  logic timeout_clr = 1'b0, unmapped_clr = 1'b0;

  wire  [NS-1:0] s_req;
  wire  [NS-1:0] s_we;
  wire    [31:0] s_wdata [NS];
  logic [NS-1:0] s_ack;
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

  ku5p_bus_decode dut (
      .clk            (clk),
      .rst_n          (rst_n),
      .m_req          (m_req),
      .m_we           (m_we),
      .m_addr         (m_addr),
      .m_wdata        (m_wdata),
      .m_ack          (m_ack),
      .m_rdata        (m_rdata),
      .m_timeout      (m_timeout),
      .timeout_sticky (timeout_sticky),
      .unmapped_sticky(unmapped_sticky),
      .timeout_clr    (timeout_clr),
      .unmapped_clr   (unmapped_clr),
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

  // ---- slave responders ----------------------------------------------------
  integer          lat            [NS];  // ack this many cycles after req; 0 = never
  integer          cd             [NS];
  integer          nreq           [NS];
  logic   [  15:0] l_off          [NS];
  logic            l_we           [NS];
  logic   [  31:0] l_wd           [NS];
  logic   [NS-1:0] ack_q = '0;
  logic   [NS-1:0] force_ack = '0;

  assign s_ack = ack_q | force_ack;

  for (genvar i = 0; i < NS; i++) begin : g_s
    assign s_rdata[i] = {8'(i + 1), 8'hC3, s_off[i]};
    always @(posedge clk) begin
      ack_q[i] <= 1'b0;
      if (s_req[i]) begin
        nreq[i] = nreq[i] + 1;
        l_off[i] <= s_off[i];
        l_we[i]  <= s_we[i];
        l_wd[i]  <= s_wdata[i];
        if (lat[i] == 1) ack_q[i] <= 1'b1;
        else if (lat[i] > 1) cd[i] = lat[i] - 1;
      end else if (cd[i] == 1) begin
        ack_q[i] <= 1'b1;
        cd[i] = 0;
      end else if (cd[i] > 1) begin
        cd[i] = cd[i] - 1;
      end
    end
  end

  // ---- helpers -------------------------------------------------------------
  integer errors = 0;
  integer to_seen = 0;  // cycles m_timeout was high
  always @(posedge clk) if (m_timeout) to_seen = to_seen + 1;

  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  function automatic integer total_reqs();
    integer s;
    s = 0;
    for (int i = 0; i < NS; i++) s = s + nreq[i];
    return s;
  endfunction

  // One access; returns read data, the timeout flag seen with ack, and the
  // number of cycles from m_req to m_ack.
  task automatic access (input logic [23:0] a, input logic w, input logic [31:0] d,
                         output logic [31:0] rd, output logic to, output integer cyc);
    @(negedge clk);
    m_req   = 1'b1;
    m_we    = w;
    m_addr  = a;
    m_wdata = d;
    @(negedge clk);
    m_req = 1'b0;
    cyc   = 1;
    while (!m_ack) begin
      @(negedge clk);
      cyc = cyc + 1;
      if (cyc > 70000) begin
        fail($sformatf("no ack for %06h", a));
        rd = 'x;
        to = 1'bx;
        return;
      end
    end
    rd = m_rdata;
    to = m_timeout;
    @(negedge clk);
    if (m_ack) fail("ack longer than one cycle");
  endtask

  // window table: base, size, slave index
  integer wbase[NS] = '{
      'h000000,
      'h000100,
      'h000200,
      'h000300,
      'h000400,
      'h000800,
      'h000840,
      'h000880,
      'h000900,
      'h000A00,
      'h000B00,
      'h001000,
      'h002000,
      'h003000,
      'h004000,
      'h010000,
      'h018000
  };
  integer wsize[NS] = '{
      256,
      256,
      256,
      256,
      1024,
      64,
      64,
      64,
      64,
      64,
      64,
      4096,
      4096,
      4096,
      16384,
      32768,
      256
  };

  task automatic check_hit(input integer s, input logic [23:0] a, input logic w,
                           input logic [31:0] d);
    logic [31:0] rd;
    logic to;
    integer cyc, nb4, mine;
    logic [15:0] off;
    nb4  = total_reqs();
    mine = nreq[s];
    off  = 16'(a - wbase[s]);
    access (a, w, d, rd, to, cyc);
    if (nreq[s] != mine + 1) fail($sformatf("%06h did not reach slave %0d", a, s));
    if (total_reqs() != nb4 + 1) fail($sformatf("%06h reached %0d slaves", a, total_reqs() - nb4));
    if (l_off[s] != off) fail($sformatf("%06h: slave %0d offset %h, want %h", a, s, l_off[s], off));
    if (l_we[s] != w) fail($sformatf("%06h: we %b", a, l_we[s]));
    if (w && l_wd[s] != d) fail($sformatf("%06h: wdata %h", a, l_wd[s]));
    if (rd != {8'(s + 1), 8'hC3, off}) fail($sformatf("%06h: rdata %h", a, rd));
    if (to) fail($sformatf("%06h: timeout flag on a normal ack", a));
    if (cyc != lat[s] + 2) fail($sformatf("%06h: %0d cycles, want %0d", a, cyc, lat[s] + 2));
  endtask

  task automatic check_unmapped(input logic [23:0] a, input logic w);
    logic [31:0] rd;
    logic to;
    integer cyc, nb4;
    nb4          = total_reqs();
    unmapped_clr = 1'b1;
    @(negedge clk);
    unmapped_clr = 1'b0;
    if (unmapped_sticky) fail("unmapped sticky did not clear");
    access (a, w, 32'h1234_5678, rd, to, cyc);
    if (total_reqs() != nb4) fail($sformatf("unmapped %06h reached a slave", a));
    if (cyc != 1) fail($sformatf("unmapped %06h: %0d cycles, want 1", a, cyc));
    if (rd != 32'd0) fail($sformatf("unmapped %06h: rdata %h", a, rd));
    if (to) fail("unmapped: timeout flag");
    if (!unmapped_sticky) fail($sformatf("unmapped %06h: sticky not set", a));
    if (timeout_sticky) fail("unmapped set the timeout sticky");
  endtask

  // ---- test ----------------------------------------------------------------
  logic   [31:0] rd;
  logic          to;
  integer        cyc;

  initial begin
    for (int i = 0; i < NS; i++) begin
      lat[i]  = 1 + (i % 4);
      cd[i]   = 0;
      nreq[i] = 0;
    end
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    repeat (2) @(negedge clk);

    // Every window, first and last word, read and write.
    for (int s = 0; s < NS; s++) begin
      check_hit(s, 24'(wbase[s]), 1'b0, 32'h0);
      check_hit(s, 24'(wbase[s] + wsize[s] - 4), 1'b0, 32'h0);
      check_hit(s, 24'(wbase[s] + 4), 1'b1, 32'hA5C3_0000 + s);
      check_hit(s, 24'(wbase[s] + wsize[s] - 4), 1'b1, 32'h5A3C_FFFF - s);
    end

    // Gaps and the space above the map.
    check_unmapped(24'h0008C0, 1'b0);
    check_unmapped(24'h0008FC, 1'b1);
    check_unmapped(24'h000940, 1'b0);
    check_unmapped(24'h0009FC, 1'b0);
    check_unmapped(24'h000A40, 1'b1);
    check_unmapped(24'h000AFC, 1'b0);
    check_unmapped(24'h000B40, 1'b0);
    check_unmapped(24'h000C00, 1'b0);
    check_unmapped(24'h000FFC, 1'b1);
    check_unmapped(24'h008000, 1'b0);
    check_unmapped(24'h00FFFC, 1'b0);
    check_unmapped(24'h018100, 1'b0);
    check_unmapped(24'h01FFFC, 1'b1);
    check_unmapped(24'h020000, 1'b0);
    check_unmapped(24'h400000, 1'b0);
    check_unmapped(24'hFFFFFC, 1'b1);

    // Clear racing an unmapped event: the event wins.
    @(negedge clk);
    m_req        = 1'b1;
    m_addr       = 24'h000C00;
    m_we         = 1'b0;
    unmapped_clr = 1'b1;
    @(negedge clk);
    m_req        = 1'b0;
    unmapped_clr = 1'b0;
    if (!unmapped_sticky) fail("clear in the event cycle beat the event");
    repeat (2) @(negedge clk);

    // Longer latencies.
    lat[11] = 37;
    check_hit(11, 24'h001234, 1'b0, 0);
    lat[11] = 1;

    // Stray ack from a slave nobody is waiting on.
    lat[0]  = 20;
    fork
      access (24'h000010, 1'b0, 0, rd, to, cyc);
      begin
        repeat (5) @(negedge clk);
        force_ack[1] = 1'b1;  // gpio
        @(negedge clk);
        force_ack[1] = 1'b0;
      end
    join
    if (cyc != 22 || rd != {8'd1, 8'hC3, 16'h0010})
      fail($sformatf("stray ack accepted: %0d cycles, rdata %h", cyc, rd));
    lat[0] = 1;

    // A slave that never acks.
    if (timeout_sticky) fail("timeout sticky set before any timeout");
    lat[12] = 0;
    to_seen = 0;
    access (24'h002040, 1'b0, 0, rd, to, cyc);
    if (cyc != 65537) fail($sformatf("timeout after %0d cycles, want 65537", cyc));
    if (rd != 32'hDEAD_BEEF) fail($sformatf("timeout rdata %h", rd));
    if (!to) fail("m_timeout not high with the timeout ack");
    if (to_seen != 1) fail($sformatf("m_timeout high %0d cycles", to_seen));
    if (!timeout_sticky) fail("timeout sticky not set");
    if (unmapped_sticky !== 1'b1) fail("unmapped sticky lost");

    // The next access is normal and does not flag.
    check_hit(3, 24'h000304, 1'b0, 0);

    // Clear the timeout sticky.
    timeout_clr = 1'b1;
    @(negedge clk);
    timeout_clr = 1'b0;
    if (timeout_sticky) fail("timeout sticky did not clear");

    // The edge: ack 65,535 cycles after the slave req still wins...
    lat[13] = 65535;
    check_hit(13, 24'h003008, 1'b0, 0);
    if (timeout_sticky) fail("edge ack flagged a timeout");
    // ...and 65,536 is a timeout. The late ack arrives in the same cycle as
    // the timeout ack, before the next request can reach the slave, and must
    // not be taken as that request's answer.
    lat[13] = 65536;
    access (24'h00300C, 1'b0, 0, rd, to, cyc);
    if (cyc != 65537 || rd != 32'hDEAD_BEEF || !to)
      fail($sformatf("late edge ack: %0d cycles, rdata %h, to %b", cyc, rd, to));
    lat[13] = 5;
    check_hit(13, 24'h003010, 1'b0, 0);

    // A timed-out slave's late ack arriving while ANOTHER slave is awaited.
    lat[14] = 65540;  // acks 4 cycles after the timeout
    access (24'h004000, 1'b0, 0, rd, to, cyc);
    if (!to) fail("qsfp did not time out");
    lat[15] = 10;
    check_hit(15, 24'h010100, 1'b0, 0);  // eth, waited on while qsfp acks
    lat[15] = 1;

    // Timeout on a write too.
    lat[12] = 0;
    access (24'h002000, 1'b1, 32'hFEED_F00D, rd, to, cyc);
    if (!to || cyc != 65537) fail("write did not time out");
    if (l_wd[12] != 32'hFEED_F00D || !l_we[12]) fail("write data did not reach sd");

    // Sticky clear racing a timeout: the timeout wins.
    lat[12] = 0;
    fork
      access (24'h002000, 1'b0, 0, rd, to, cyc);
      begin
        // The timeout ack is seen 65,537 negedges after the req; the sticky
        // sets at the posedge before it. Pulse clr across that posedge.
        repeat (65537) @(negedge clk);
        timeout_clr = 1'b1;
        @(negedge clk);
        timeout_clr = 1'b0;
      end
    join
    if (!timeout_sticky) fail("clear in the timeout cycle beat the timeout");

    if (errors == 0) $display("ku5p_bus_decode_tb: PASS");
    else $display("ku5p_bus_decode_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
