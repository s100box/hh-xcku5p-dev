// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_uart_bridge_tb -- both UART bridges, the arbiter and the decoder,
// driven by real serial bits from a bench-side host UART at 921,600 baud.
//
// Slaves on the decoder's ports:
//   ddr4 (0x1000, 1,024 words)  memory, acks 1-6 cycles after req
//   eth  (0x1_0000, 8,192 words) memory, acks 1-2 cycles after req
//   sd   (0x2000)               never acks: every access times out
//   qsfp (0x4000)               a FIFO-like register: each read returns the
//                               next value of a counter, each write is logged
//   the rest                    ack next cycle with a tag naming the slave
//
// Host port 0 runs at exactly 921,600 baud; host port 1 runs 0.4 % fast, as
// a real CP2105's divider may. Every reply byte is checked, with its stop
// bit, and no byte may arrive that was not expected. Checked:
//   - ping on both ports (N ignored) -> 5A 00 4B 55 35 50;
//   - write/read 1 word (CMD 02/01), bursts of 256 words both ways, data
//     containing A5 and 5A bytes, address bits 1:0 ignored;
//   - fixed-address CMD 03/04: four distinct bus reads / writes to one
//     address, in order;
//   - an unknown CMD -> 5A 02, nothing else, and the port still works;
//   - garbage before A5 is ignored;
//   - reads and writes to the never-acking slave -> status 01, DEAD_BEEF
//     for the words that timed out and real data for the ones that did not;
//   - unmapped reads -> status 00, data 0;
//   - a frame abandoned by a 25 ms pause in its data, one abandoned by a
//     25 ms pause in its header, and one abandoned by a framing error, all
//     leave no trace (the partial write never happens) and the next command
//     is answered; a 15 ms pause does NOT abandon a frame;
//   - both ports issuing 256-word bursts and pings at once: every reply intact.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_uart_bridge_tb;

  localparam int NS = 17;
  localparam logic [31:0] ID = 32'h4B55_3550;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic   rst_n = 1'b0;

  integer errors = 0;
  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  // ---- bridges, arbiter, decoder -------------------------------------------
  logic [1:0] rxd = 2'b11;
  // One net per port, not a packed [1:0] with a bit from each bridge. Built
  // by MSVC /O2 with VL_TIME_CONTEXT (Verilator's --main), the packed form
  // gives the TXD monitor stale values after its delays;
  // pl/sim/time_context/check.ps1 builds this bench that way.
  wire        txd         [2];
  wire [1:0] lock, gnt, breq, bwe, back, bto;
  wire [23:0] baddr [2];
  wire [31:0] bwdata[2];
  wire [31:0] brdata[2];

  for (genvar p = 0; p < 2; p++) begin : g_br
    ku5p_uart_bridge u_br (
        .clk      (clk),
        .rst_n    (rst_n),
        .rxd      (rxd[p]),
        .txd      (txd[p]),
        .id       (ID),
        .m_lock   (lock[p]),
        .m_gnt    (gnt[p]),
        .m_req    (breq[p]),
        .m_we     (bwe[p]),
        .m_addr   (baddr[p]),
        .m_wdata  (bwdata[p]),
        .m_ack    (back[p]),
        .m_rdata  (brdata[p]),
        .m_timeout(bto[p])
    );
  end

  wire m_req, m_we, m_ack, m_timeout;
  wire [23:0] m_addr;
  wire [31:0] m_wdata, m_rdata;

  ku5p_bus_arb u_arb (
      .clk       (clk),
      .rst_n     (rst_n),
      .m0_lock   (lock[0]),
      .m0_gnt    (gnt[0]),
      .m0_req    (breq[0]),
      .m0_we     (bwe[0]),
      .m0_addr   (baddr[0]),
      .m0_wdata  (bwdata[0]),
      .m0_ack    (back[0]),
      .m0_rdata  (brdata[0]),
      .m0_timeout(bto[0]),
      .m1_lock   (lock[1]),
      .m1_gnt    (gnt[1]),
      .m1_req    (breq[1]),
      .m1_we     (bwe[1]),
      .m1_addr   (baddr[1]),
      .m1_wdata  (bwdata[1]),
      .m1_ack    (back[1]),
      .m1_rdata  (brdata[1]),
      .m1_timeout(bto[1]),
      .s_req     (m_req),
      .s_we      (m_we),
      .s_addr    (m_addr),
      .s_wdata   (m_wdata),
      .s_ack     (m_ack),
      .s_rdata   (m_rdata),
      .s_timeout (m_timeout)
  );

  wire  [NS-1:0] s_req;
  wire  [NS-1:0] s_we;
  wire  [  31:0] s_wdata[NS];
  logic [NS-1:0] s_ack;
  logic [  31:0] s_rdata[NS];
  wire  [  15:0] s_off  [NS];
  wire to_sticky, um_sticky;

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

  // ---- slaves --------------------------------------------------------------
  localparam int DDR = 11, SD = 12, QSFP = 14, ETH = 15;

  logic   [31:0] ddr_mem                         [1024];
  logic   [31:0] eth_mem                         [8192];
  integer        q_rd = 0;  // qsfp read counter
  integer        q_nw = 0;  // qsfp writes logged
  logic   [31:0] q_wlog                          [  16];
  logic   [15:0] q_woff                          [  16];

  integer        cd                              [  NS];
  logic   [31:0] pend_rd                         [  NS];

  // The slave loop runs only while a request is new or pending, which keeps
  // the long idle stretches of this bench cheap.
  integer        nact = 0;
  always @(posedge clk) begin
    if (s_ack != '0) s_ack <= '0;
    if (s_req != '0 || nact != 0) begin
      nact = 0;
      for (int i = 0; i < NS; i++) begin
        if (s_req[i]) begin
          case (i)
            DDR: begin
              if (s_we[i]) ddr_mem[s_off[i][11:2]] = s_wdata[i];
              pend_rd[i] = ddr_mem[s_off[i][11:2]];
              cd[i]      = $urandom_range(1, 6);
            end
            ETH: begin
              if (s_we[i]) eth_mem[s_off[i][14:2]] = s_wdata[i];
              pend_rd[i] = eth_mem[s_off[i][14:2]];
              cd[i]      = $urandom_range(1, 2);
            end
            SD: cd[i] = 0;
            QSFP: begin
              if (s_we[i]) begin
                if (q_nw < 16) begin
                  q_wlog[q_nw] = s_wdata[i];
                  q_woff[q_nw] = s_off[i];
                end
                q_nw = q_nw + 1;
              end else begin
                pend_rd[i] = 32'h7100_0000 + q_rd;
                q_rd       = q_rd + 1;
              end
              cd[i] = 1;
            end
            default: begin
              pend_rd[i] = {8'(i + 1), 8'hC3, s_off[i]};
              cd[i]      = 1;
            end
          endcase
        end
        if (cd[i] == 1) begin
          s_ack[i]   <= 1'b1;
          s_rdata[i] <= pend_rd[i];
        end
        if (cd[i] > 0) cd[i] = cd[i] - 1;
        if (cd[i] > 0) nact = nact + 1;
      end
    end
  end

  // ---- host UARTs ----------------------------------------------------------
  real bt[2];  // host bit time (ns), per port
  localparam real BT = 1.0e9 / 921_600.0;

  task automatic host_tx(input int p, input logic [7:0] b, input bit bad_stop = 1'b0);
    rxd[p] = 1'b0;
    #(bt[p]);
    for (int i = 0; i < 8; i++) begin
      rxd[p] = b[i];
      #(bt[p]);
    end
    rxd[p] = bad_stop ? 1'b0 : 1'b1;
    #(bt[p]);
    rxd[p] = 1'b1;
    if (bad_stop) #(bt[p]);
  endtask

  // Receive side: every byte the board sends, with its stop bit checked, at
  // the nominal rate (the board's transmitter is exact).
  logic   [7:0] rxq[2] [4096];
  integer       wrp[2];
  integer       rdp[2];

  for (genvar p = 0; p < 2; p++) begin : g_mon
    initial begin : mon
      logic [7:0] b;
      wrp[p] = 0;
      forever begin
        @(negedge txd[p]);
        #(BT * 0.5);
        if (txd[p] !== 1'b0) begin
          fail($sformatf("port %0d: glitch on TXD", p));
        end else begin
          for (int i = 0; i < 8; i++) begin
            #(BT);
            b[i] = txd[p];
          end
          #(BT);
          if (txd[p] !== 1'b1) fail($sformatf("port %0d: framing error on TXD", p));
          rxq[p][wrp[p]%4096] = b;
          wrp[p]              = wrp[p] + 1;
        end
      end
    end
  end

  task automatic get_byte(input int p, output logic [7:0] b);
    while (rdp[p] == wrp[p]) #200;
    b      = rxq[p][rdp[p]%4096];
    rdp[p] = rdp[p] + 1;
  endtask

  task automatic expect_byte(input int p, input logic [7:0] want, input string what);
    logic [7:0] b;
    get_byte(p, b);
    if (b !== want) fail($sformatf("port %0d %s: got %02h, want %02h", p, what, b, want));
  endtask

  // No stray bytes: wait a few byte times and require the queue empty.
  task automatic expect_quiet(input int p, input string what);
    #(BT * 30);
    if (rdp[p] != wrp[p]) begin
      fail($sformatf(
           "port %0d %s: %0d unexpected byte(s), first %02h",
           p,
           what,
           wrp[p] - rdp[p],
           rxq[p][rdp[p]%4096]
           ));
      rdp[p] = wrp[p];
    end
  endtask

  // ---- host commands -------------------------------------------------------
  logic [31:0] wdat[2][256];  // data for a write
  logic [31:0] edat[2][256];  // expected data for a read

  task automatic send_hdr(input int p, input logic [7:0] cmd, input logic [23:0] a,
                          input logic [7:0] n);
    host_tx(p, 8'hA5);
    host_tx(p, cmd);
    host_tx(p, a[23:16]);
    host_tx(p, a[15:8]);
    host_tx(p, a[7:0]);
    host_tx(p, n);
  endtask

  task automatic send_data(input int p, input int n);
    for (int i = 0; i <= n; i++) begin
      host_tx(p, wdat[p][i][31:24]);
      host_tx(p, wdat[p][i][23:16]);
      host_tx(p, wdat[p][i][15:8]);
      host_tx(p, wdat[p][i][7:0]);
    end
  endtask

  task automatic ping(input int p, input logic [7:0] n = 8'h00);
    send_hdr(p, 8'h00, 24'h00_0000, n);
    expect_byte(p, 8'h5A, "ping sync");
    expect_byte(p, 8'h00, "ping status");
    expect_byte(p, ID[31:24], "ID[31:24]");
    expect_byte(p, ID[23:16], "ID[23:16]");
    expect_byte(p, ID[15:8], "ID[15:8]");
    expect_byte(p, ID[7:0], "ID[7:0]");
  endtask

  // Write N+1 words from wdat[p] and check the reply.
  task automatic write_cmd(input int p, input logic [7:0] cmd, input logic [23:0] a, input int n,
                           input logic [7:0] status);
    send_hdr(p, cmd, a, 8'(n));
    send_data(p, n);
    expect_byte(p, 8'h5A, "write sync");
    expect_byte(p, status, "write status");
  endtask

  // Read N+1 words and compare with edat[p].
  task automatic read_cmd(input int p, input logic [7:0] cmd, input logic [23:0] a, input int n,
                          input logic [7:0] status);
    logic [7:0] b0, b1, b2, b3;
    logic [31:0] w;
    send_hdr(p, cmd, a, 8'(n));
    expect_byte(p, 8'h5A, "read sync");
    expect_byte(p, status, "read status");
    for (int i = 0; i <= n; i++) begin
      get_byte(p, b0);
      get_byte(p, b1);
      get_byte(p, b2);
      get_byte(p, b3);
      w = {b0, b1, b2, b3};
      if (w !== edat[p][i])
        fail($sformatf("port %0d read %06h word %0d: %h, want %h", p, a, i, w, edat[p][i]));
    end
  endtask

  // Fill wdat[p] with a pattern that includes A5 and 5A bytes.
  task automatic pattern(input int p, input int n, input int seed);
    for (int i = 0; i <= n; i++) begin
      case (i % 4)
        0:       wdat[p][i] = 32'hA5A5_A5A5 ^ (seed << 8) ^ i;
        1:       wdat[p][i] = 32'h5A00_A500 + seed + i;
        default: wdat[p][i] = $urandom;
      endcase
    end
  endtask

  task automatic expect_mem(input int p, input logic [23:0] a, input int n, input bit fixed);
    for (int i = 0; i <= n; i++) edat[p][i] = wdat[p][fixed?n : i];
  endtask

  // ---- test ----------------------------------------------------------------
  logic [23:0] a0;

  initial begin
    #300_000_000;
    $display("ku5p_uart_bridge_tb: FAIL watchdog: the bench hung (%0d errors before)", errors);
    $finish;
  end

  initial begin
    bt[0]  = BT;
    bt[1]  = BT / 1.004;
    rdp[0] = 0;
    rdp[1] = 0;
    for (int i = 0; i < NS; i++) cd[i] = 0;
    for (int i = 0; i < 1024; i++) ddr_mem[i] = 32'h0D0D_0000 + i;
    for (int i = 0; i < 8192; i++) eth_mem[i] = 32'hE7E7_0000 + i;
    repeat (10) @(negedge clk);
    rst_n = 1'b1;
    #(BT * 5);

    // ---- ping ----
    ping(0);
    ping(1, 8'h37);
    expect_quiet(0, "after ping");
    expect_quiet(1, "after ping");

    // ---- single word, and address bits 1:0 ignored ----
    wdat[0][0] = 32'hA55A_5AA5;
    write_cmd(0, 8'h02, 24'h00_1010, 0, 8'h00);
    if (ddr_mem[4] !== 32'hA55A_5AA5) fail("single write did not land at 0x1010");
    edat[0][0] = 32'hA55A_5AA5;
    read_cmd(0, 8'h01, 24'h00_1013, 0, 8'h00);
    edat[0][0] = 32'h0D0D_0005;
    read_cmd(0, 8'h01, 24'h00_1014, 0, 8'h00);

    // ---- bursts of 256 words, incrementing ----
    pattern(1, 255, 1);
    write_cmd(1, 8'h02, 24'h01_0400, 255, 8'h00);
    for (int i = 0; i < 256; i++)
    if (eth_mem[256+i] !== wdat[1][i]) fail($sformatf("burst write word %0d did not land", i));
    if (eth_mem[255] !== 32'hE7E7_00FF || eth_mem[512] !== 32'hE7E7_0200)
      fail("burst write spilled outside its range");
    expect_mem(1, 24'h01_0400, 255, 1'b0);
    read_cmd(1, 8'h01, 24'h01_0400, 255, 8'h00);
    expect_quiet(1, "after the 256-word read");

    // ---- fixed address: FIFO register ----
    wdat[0][0] = 32'h1111_0001;
    wdat[0][1] = 32'h1111_0002;
    wdat[0][2] = 32'hA5A5_0003;
    wdat[0][3] = 32'h1111_0004;
    write_cmd(0, 8'h04, 24'h00_4020, 3, 8'h00);
    if (q_nw != 4) fail($sformatf("CMD 04: %0d bus writes, want 4", q_nw));
    for (int i = 0; i < 4; i++)
    if (q_wlog[i] !== wdat[0][i] || q_woff[i] != 16'h0020)
      fail($sformatf("CMD 04 write %0d: %h at %h", i, q_wlog[i], q_woff[i]));
    for (int i = 0; i < 4; i++) edat[0][i] = 32'h7100_0000 + i;
    read_cmd(0, 8'h03, 24'h00_4020, 3, 8'h00);
    if (q_rd != 4) fail($sformatf("CMD 03: %0d bus reads, want 4", q_rd));

    // ---- incrementing reads of registers that tag themselves ----
    for (int i = 0; i < 4; i++) edat[1][i] = {8'd1, 8'hC3, 16'(4 * i)};
    read_cmd(1, 8'h01, 24'h00_0000, 3, 8'h00);

    // ---- unknown CMD ----
    send_hdr(0, 8'h07, 24'h00_1000, 8'h00);
    expect_byte(0, 8'h5A, "bad CMD sync");
    expect_byte(0, 8'h02, "bad CMD status");
    expect_quiet(0, "after bad CMD");
    send_hdr(0, 8'hFF, 24'h00_1000, 8'h03);
    expect_byte(0, 8'h5A, "bad CMD FF sync");
    expect_byte(0, 8'h02, "bad CMD FF status");
    expect_quiet(0, "after bad CMD FF");
    ping(0);

    // ---- garbage before A5 ----
    host_tx(1, 8'h00);
    host_tx(1, 8'hFF);
    host_tx(1, 8'h5A);
    host_tx(1, 8'h12);
    host_tx(1, 8'h01);
    expect_quiet(1, "after garbage");
    ping(1);

    // ---- timeouts ----
    edat[0][0] = 32'hDEAD_BEEF;
    edat[0][1] = 32'hDEAD_BEEF;
    read_cmd(0, 8'h01, 24'h00_2000, 1, 8'h01);
    // Word 0 from ddr4 (last word), word 1 from sd (times out).
    edat[0][0] = ddr_mem[1023];
    edat[0][1] = 32'hDEAD_BEEF;
    read_cmd(0, 8'h01, 24'h00_1FFC, 1, 8'h01);
    wdat[0][0] = 32'h1234_5678;
    write_cmd(0, 8'h02, 24'h00_2010, 0, 8'h01);
    // The status is per command: the next one is clean.
    edat[0][0] = ddr_mem[0];
    read_cmd(0, 8'h01, 24'h00_1000, 0, 8'h00);

    // ---- unmapped ----
    edat[1][0] = 32'h0;
    edat[1][1] = 32'h0;
    read_cmd(1, 8'h01, 24'h00_8000, 1, 8'h00);
    expect_quiet(1, "after unmapped");

    // ---- frames abandoned ----
    // 25 ms inside the data: the partial write must never happen.
    send_hdr(0, 8'h02, 24'h00_1020, 8'h00);
    host_tx(0, 8'h99);
    host_tx(0, 8'h98);
    #25_000_000;
    host_tx(0, 8'h97);  // with the frame abandoned, these two are garbage
    host_tx(0, 8'h96);
    expect_quiet(0, "abandoned in data");
    if (ddr_mem[8] !== 32'h0D0D_0008) fail("abandoned frame wrote");
    ping(0);
    edat[0][0] = 32'h0D0D_0008;
    read_cmd(0, 8'h01, 24'h00_1020, 0, 8'h00);
    // 25 ms inside the header.
    host_tx(1, 8'hA5);
    host_tx(1, 8'h02);
    #25_000_000;
    host_tx(1, 8'h01);
    host_tx(1, 8'h04);
    host_tx(1, 8'h00);
    host_tx(1, 8'h00);
    host_tx(1, 8'h11);
    host_tx(1, 8'h22);
    host_tx(1, 8'h33);
    host_tx(1, 8'h44);
    expect_quiet(1, "abandoned in header");
    if (eth_mem[256] !== wdat[1][0]) fail("header-abandoned frame wrote");
    ping(1);
    // A framing error in the header.
    host_tx(0, 8'hA5);
    host_tx(0, 8'h01);
    host_tx(0, 8'h00, 1'b1);
    host_tx(0, 8'h10);
    host_tx(0, 8'h00);
    host_tx(0, 8'h00);
    expect_quiet(0, "abandoned by a framing error");
    ping(0);
    // 15 ms inside the data is fine.
    wdat[0][0] = 32'hC0FF_EE15;
    send_hdr(0, 8'h02, 24'h00_1024, 8'h00);
    host_tx(0, 8'hC0);
    host_tx(0, 8'hFF);
    #15_000_000;
    host_tx(0, 8'hEE);
    host_tx(0, 8'h15);
    expect_byte(0, 8'h5A, "15 ms gap sync");
    expect_byte(0, 8'h00, "15 ms gap status");
    if (ddr_mem[9] !== 32'hC0FF_EE15) fail("15 ms gap write did not land");

    // ---- both ports at once ----
    pattern(0, 255, 7);
    pattern(1, 255, 9);
    fork
      begin
        write_cmd(0, 8'h02, 24'h00_1400, 255, 8'h00);
        expect_mem(0, 24'h00_1400, 255, 1'b0);
        read_cmd(0, 8'h01, 24'h00_1400, 255, 8'h00);
        ping(0);
        edat[0][0] = 32'hDEAD_BEEF;
        read_cmd(0, 8'h01, 24'h00_2000, 0, 8'h01);
      end
      begin
        ping(1);
        write_cmd(1, 8'h02, 24'h01_7C00, 255, 8'h00);
        expect_mem(1, 24'h01_7C00, 255, 1'b0);
        read_cmd(1, 8'h01, 24'h01_7C00, 255, 8'h00);
        for (int i = 0; i < 4; i++) edat[1][i] = 32'h7100_0000 + q_rd + i;
        read_cmd(1, 8'h03, 24'h00_4000, 3, 8'h00);
      end
    join
    // The 256-word read also races a bus timeout on the other port: port 1
    // reads while port 0's sd access holds the bus for 655 us.
    pattern(1, 255, 11);
    for (int i = 0; i < 256; i++) eth_mem[1024+i] = wdat[1][i];
    fork
      begin
        edat[0][0] = 32'hDEAD_BEEF;
        edat[0][1] = 32'hDEAD_BEEF;
        read_cmd(0, 8'h03, 24'h00_2004, 1, 8'h01);
      end
      begin
        expect_mem(1, 24'h01_1000, 255, 1'b0);
        read_cmd(1, 8'h01, 24'h01_1000, 255, 8'h00);
      end
    join
    expect_quiet(0, "at the end");
    expect_quiet(1, "at the end");

    if (errors == 0) $display("ku5p_uart_bridge_tb: PASS");
    else $display("ku5p_uart_bridge_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
