// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_bus_decode -- the register bus's address decoder: one master (the
// arbiter) to the slaves of SPEC.md's address map.
//
//   0x00_0000  256 B  sys        0x00_0900  64 B  spi
//   0x00_0100  256 B  gpio       0x00_0A00  64 B  onewire
//   0x00_0200  256 B  freq       0x00_0B00  64 B  qspi
//   0x00_0300  256 B  fanbeep    0x00_1000  4 KB  ddr4
//   0x00_0400  1 KB   sysmon     0x00_2000  4 KB  sd
//   0x00_0800  64 B   i2c0       0x00_3000  4 KB  hdmi
//   0x00_0840  64 B   i2c1       0x00_4000 16 KB  qsfp
//   0x00_0880  64 B   i2c2       0x01_0000 32 KB  eth
//                                0x01_8000 256 B  ethctl
//
// Each slave gets its own req/we/addr/wdata/ack/rdata; addr is the byte
// offset inside the slave's window, as wide as the window. we/addr/wdata
// are the same registers for every slave (valid with that slave's req and
// held until its ack).
//
// Timing: the master's request is registered here, so a slave's req comes
// one cycle after m_req, and the master's ack (with rdata) one cycle after
// the slave's. A slave ack is accepted from the cycle after its req.
//
// Anything else:
//   - An address in no window is acknowledged in the next cycle with
//     rdata 0 (a write is dropped), and sets unmapped_sticky.
//   - A slave that has not acked TIMEOUT_CYCLES (65,536) cycles after its
//     req is abandoned: the master gets ack with rdata 32'hDEAD_BEEF and
//     m_timeout high in the same cycle, and timeout_sticky sets. The
//     master sees that ack 65,537 cycles after its m_req. A slave ack in
//     the last of those cycles still wins.
//   - An ack from a slave not currently being waited on (a late ack after
//     a timeout, or a misbehaving block) is ignored.
//   - The stickies clear on a one-cycle *_clr pulse (ku5p_sys_regs'
//     STATUS W1C); a new event in the same cycle wins over the clear.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_bus_decode #(
    parameter int unsigned TIMEOUT_CYCLES = 65_536
) (
    input wire logic clk,
    input wire logic rst_n,

    // master (the arbiter)
    input  wire logic        m_req,
    input  wire logic        m_we,
    input  wire logic [23:0] m_addr,
    input  wire logic [31:0] m_wdata,
    output logic             m_ack,
    output logic      [31:0] m_rdata,
    output logic             m_timeout,

    // stickies, for ku5p_sys_regs STATUS
    output logic      timeout_sticky,
    output logic      unmapped_sticky,
    input  wire logic timeout_clr,
    input  wire logic unmapped_clr,

    // sys: 0x00_0000, 256 B
    output logic             sys_req,
    output logic             sys_we,
    output logic      [ 7:0] sys_addr,
    output logic      [31:0] sys_wdata,
    input  wire logic        sys_ack,
    input  wire logic [31:0] sys_rdata,
    // gpio: 0x00_0100, 256 B
    output logic             gpio_req,
    output logic             gpio_we,
    output logic      [ 7:0] gpio_addr,
    output logic      [31:0] gpio_wdata,
    input  wire logic        gpio_ack,
    input  wire logic [31:0] gpio_rdata,
    // freq: 0x00_0200, 256 B
    output logic             freq_req,
    output logic             freq_we,
    output logic      [ 7:0] freq_addr,
    output logic      [31:0] freq_wdata,
    input  wire logic        freq_ack,
    input  wire logic [31:0] freq_rdata,
    // fanbeep: 0x00_0300, 256 B
    output logic             fanbeep_req,
    output logic             fanbeep_we,
    output logic      [ 7:0] fanbeep_addr,
    output logic      [31:0] fanbeep_wdata,
    input  wire logic        fanbeep_ack,
    input  wire logic [31:0] fanbeep_rdata,
    // sysmon: 0x00_0400, 1 KB
    output logic             sysmon_req,
    output logic             sysmon_we,
    output logic      [ 9:0] sysmon_addr,
    output logic      [31:0] sysmon_wdata,
    input  wire logic        sysmon_ack,
    input  wire logic [31:0] sysmon_rdata,
    // i2c0: 0x00_0800, 64 B
    output logic             i2c0_req,
    output logic             i2c0_we,
    output logic      [ 5:0] i2c0_addr,
    output logic      [31:0] i2c0_wdata,
    input  wire logic        i2c0_ack,
    input  wire logic [31:0] i2c0_rdata,
    // i2c1: 0x00_0840, 64 B
    output logic             i2c1_req,
    output logic             i2c1_we,
    output logic      [ 5:0] i2c1_addr,
    output logic      [31:0] i2c1_wdata,
    input  wire logic        i2c1_ack,
    input  wire logic [31:0] i2c1_rdata,
    // i2c2: 0x00_0880, 64 B
    output logic             i2c2_req,
    output logic             i2c2_we,
    output logic      [ 5:0] i2c2_addr,
    output logic      [31:0] i2c2_wdata,
    input  wire logic        i2c2_ack,
    input  wire logic [31:0] i2c2_rdata,
    // spi: 0x00_0900, 64 B
    output logic             spi_req,
    output logic             spi_we,
    output logic      [ 5:0] spi_addr,
    output logic      [31:0] spi_wdata,
    input  wire logic        spi_ack,
    input  wire logic [31:0] spi_rdata,
    // onewire: 0x00_0A00, 64 B
    output logic             onewire_req,
    output logic             onewire_we,
    output logic      [ 5:0] onewire_addr,
    output logic      [31:0] onewire_wdata,
    input  wire logic        onewire_ack,
    input  wire logic [31:0] onewire_rdata,
    // qspi: 0x00_0B00, 64 B
    output logic             qspi_req,
    output logic             qspi_we,
    output logic      [ 5:0] qspi_addr,
    output logic      [31:0] qspi_wdata,
    input  wire logic        qspi_ack,
    input  wire logic [31:0] qspi_rdata,
    // ddr4: 0x00_1000, 4 KB
    output logic             ddr4_req,
    output logic             ddr4_we,
    output logic      [11:0] ddr4_addr,
    output logic      [31:0] ddr4_wdata,
    input  wire logic        ddr4_ack,
    input  wire logic [31:0] ddr4_rdata,
    // sd: 0x00_2000, 4 KB
    output logic             sd_req,
    output logic             sd_we,
    output logic      [11:0] sd_addr,
    output logic      [31:0] sd_wdata,
    input  wire logic        sd_ack,
    input  wire logic [31:0] sd_rdata,
    // hdmi: 0x00_3000, 4 KB
    output logic             hdmi_req,
    output logic             hdmi_we,
    output logic      [11:0] hdmi_addr,
    output logic      [31:0] hdmi_wdata,
    input  wire logic        hdmi_ack,
    input  wire logic [31:0] hdmi_rdata,
    // qsfp: 0x00_4000, 16 KB
    output logic             qsfp_req,
    output logic             qsfp_we,
    output logic      [13:0] qsfp_addr,
    output logic      [31:0] qsfp_wdata,
    input  wire logic        qsfp_ack,
    input  wire logic [31:0] qsfp_rdata,
    // eth: 0x01_0000, 32 KB
    output logic             eth_req,
    output logic             eth_we,
    output logic      [14:0] eth_addr,
    output logic      [31:0] eth_wdata,
    input  wire logic        eth_ack,
    input  wire logic [31:0] eth_rdata,
    // ethctl: 0x01_8000, 256 B
    output logic             ethctl_req,
    output logic             ethctl_we,
    output logic      [ 7:0] ethctl_addr,
    output logic      [31:0] ethctl_wdata,
    input  wire logic        ethctl_ack,
    input  wire logic [31:0] ethctl_rdata
);

  localparam int unsigned NS = 17;
  localparam int unsigned CW = $clog2(TIMEOUT_CYCLES);
  localparam int unsigned SELW = 5;

  // ---- window decode -------------------------------------------------------
  // Returns the slave index, or NS for "unmapped".
  function automatic logic [SELW-1:0] decode(input logic [23:0] a);
    if (a[23:8] == 16'h0000) decode = 5'd0;  // sys
    else if (a[23:8] == 16'h0001) decode = 5'd1;  // gpio
    else if (a[23:8] == 16'h0002) decode = 5'd2;  // freq
    else if (a[23:8] == 16'h0003) decode = 5'd3;  // fanbeep
    else if (a[23:10] == 14'h0001) decode = 5'd4;  // sysmon 0x400-0x7FF
    else if (a[23:6] == 18'h00020) decode = 5'd5;  // i2c0   0x800
    else if (a[23:6] == 18'h00021) decode = 5'd6;  // i2c1   0x840
    else if (a[23:6] == 18'h00022) decode = 5'd7;  // i2c2   0x880
    else if (a[23:6] == 18'h00024) decode = 5'd8;  // spi    0x900
    else if (a[23:6] == 18'h00028) decode = 5'd9;  // onewire 0xA00
    else if (a[23:6] == 18'h0002C) decode = 5'd10;  // qspi   0xB00
    else if (a[23:12] == 12'h001) decode = 5'd11;  // ddr4   0x1000
    else if (a[23:12] == 12'h002) decode = 5'd12;  // sd     0x2000
    else if (a[23:12] == 12'h003) decode = 5'd13;  // hdmi   0x3000
    else if (a[23:14] == 10'h001) decode = 5'd14;  // qsfp   0x4000-0x7FFF
    else if (a[23:15] == 9'h002) decode = 5'd15;  // eth    0x1_0000-0x1_7FFF
    else if (a[23:8] == 16'h0180) decode = 5'd16;  // ethctl 0x1_8000
    else decode = 5'(NS);
  endfunction

  logic [  NS-1:0] req_q;
  logic            we_q;
  logic [    23:0] addr_q;
  logic [    31:0] wdata_q;
  logic [  NS-1:0] ack_v;
  logic [    31:0] rdata_v                                     [NS];

  logic [SELW-1:0] sel;
  logic            busy;
  logic [  CW-1:0] cnt;

  wire  [SELW-1:0] hit = decode(m_addr);
  // The selected slave's ack, from the cycle after its req.
  wire             sel_ack = busy && !req_q[sel] && ack_v[sel];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      req_q           <= '0;
      we_q            <= 1'b0;
      addr_q          <= 24'd0;
      wdata_q         <= 32'd0;
      sel             <= 5'd0;
      busy            <= 1'b0;
      cnt             <= '0;
      m_ack           <= 1'b0;
      m_rdata         <= 32'd0;
      m_timeout       <= 1'b0;
      timeout_sticky  <= 1'b0;
      unmapped_sticky <= 1'b0;
    end else begin
      req_q     <= '0;
      m_ack     <= 1'b0;
      m_timeout <= 1'b0;

      if (timeout_clr) timeout_sticky <= 1'b0;
      if (unmapped_clr) unmapped_sticky <= 1'b0;

      if (!busy) begin
        if (m_req) begin
          we_q    <= m_we;
          addr_q  <= m_addr;
          wdata_q <= m_wdata;
          if (hit == 5'(NS)) begin
            m_ack           <= 1'b1;
            m_rdata         <= 32'd0;
            unmapped_sticky <= 1'b1;
          end else begin
            req_q[hit] <= 1'b1;
            sel        <= hit;
            busy       <= 1'b1;
            cnt        <= '0;
          end
        end
      end else begin
        cnt <= cnt + 1'b1;
        if (sel_ack) begin
          m_ack   <= 1'b1;
          m_rdata <= rdata_v[sel];
          busy    <= 1'b0;
        end else if (cnt == CW'(TIMEOUT_CYCLES - 1)) begin
          m_ack          <= 1'b1;
          m_rdata        <= 32'hDEAD_BEEF;
          m_timeout      <= 1'b1;
          timeout_sticky <= 1'b1;
          busy           <= 1'b0;
        end
      end
    end
  end

  assign sys_req       = req_q[0];
  assign sys_we        = we_q;
  assign sys_addr      = addr_q[7:0];
  assign sys_wdata     = wdata_q;
  assign ack_v[0]      = sys_ack;
  assign rdata_v[0]    = sys_rdata;

  assign gpio_req      = req_q[1];
  assign gpio_we       = we_q;
  assign gpio_addr     = addr_q[7:0];
  assign gpio_wdata    = wdata_q;
  assign ack_v[1]      = gpio_ack;
  assign rdata_v[1]    = gpio_rdata;

  assign freq_req      = req_q[2];
  assign freq_we       = we_q;
  assign freq_addr     = addr_q[7:0];
  assign freq_wdata    = wdata_q;
  assign ack_v[2]      = freq_ack;
  assign rdata_v[2]    = freq_rdata;

  assign fanbeep_req   = req_q[3];
  assign fanbeep_we    = we_q;
  assign fanbeep_addr  = addr_q[7:0];
  assign fanbeep_wdata = wdata_q;
  assign ack_v[3]      = fanbeep_ack;
  assign rdata_v[3]    = fanbeep_rdata;

  assign sysmon_req    = req_q[4];
  assign sysmon_we     = we_q;
  assign sysmon_addr   = addr_q[9:0];
  assign sysmon_wdata  = wdata_q;
  assign ack_v[4]      = sysmon_ack;
  assign rdata_v[4]    = sysmon_rdata;

  assign i2c0_req      = req_q[5];
  assign i2c0_we       = we_q;
  assign i2c0_addr     = addr_q[5:0];
  assign i2c0_wdata    = wdata_q;
  assign ack_v[5]      = i2c0_ack;
  assign rdata_v[5]    = i2c0_rdata;

  assign i2c1_req      = req_q[6];
  assign i2c1_we       = we_q;
  assign i2c1_addr     = addr_q[5:0];
  assign i2c1_wdata    = wdata_q;
  assign ack_v[6]      = i2c1_ack;
  assign rdata_v[6]    = i2c1_rdata;

  assign i2c2_req      = req_q[7];
  assign i2c2_we       = we_q;
  assign i2c2_addr     = addr_q[5:0];
  assign i2c2_wdata    = wdata_q;
  assign ack_v[7]      = i2c2_ack;
  assign rdata_v[7]    = i2c2_rdata;

  assign spi_req       = req_q[8];
  assign spi_we        = we_q;
  assign spi_addr      = addr_q[5:0];
  assign spi_wdata     = wdata_q;
  assign ack_v[8]      = spi_ack;
  assign rdata_v[8]    = spi_rdata;

  assign onewire_req   = req_q[9];
  assign onewire_we    = we_q;
  assign onewire_addr  = addr_q[5:0];
  assign onewire_wdata = wdata_q;
  assign ack_v[9]      = onewire_ack;
  assign rdata_v[9]    = onewire_rdata;

  assign qspi_req      = req_q[10];
  assign qspi_we       = we_q;
  assign qspi_addr     = addr_q[5:0];
  assign qspi_wdata    = wdata_q;
  assign ack_v[10]     = qspi_ack;
  assign rdata_v[10]   = qspi_rdata;

  assign ddr4_req      = req_q[11];
  assign ddr4_we       = we_q;
  assign ddr4_addr     = addr_q[11:0];
  assign ddr4_wdata    = wdata_q;
  assign ack_v[11]     = ddr4_ack;
  assign rdata_v[11]   = ddr4_rdata;

  assign sd_req        = req_q[12];
  assign sd_we         = we_q;
  assign sd_addr       = addr_q[11:0];
  assign sd_wdata      = wdata_q;
  assign ack_v[12]     = sd_ack;
  assign rdata_v[12]   = sd_rdata;

  assign hdmi_req      = req_q[13];
  assign hdmi_we       = we_q;
  assign hdmi_addr     = addr_q[11:0];
  assign hdmi_wdata    = wdata_q;
  assign ack_v[13]     = hdmi_ack;
  assign rdata_v[13]   = hdmi_rdata;

  assign qsfp_req      = req_q[14];
  assign qsfp_we       = we_q;
  assign qsfp_addr     = addr_q[13:0];
  assign qsfp_wdata    = wdata_q;
  assign ack_v[14]     = qsfp_ack;
  assign rdata_v[14]   = qsfp_rdata;

  assign eth_req       = req_q[15];
  assign eth_we        = we_q;
  assign eth_addr      = addr_q[14:0];
  assign eth_wdata     = wdata_q;
  assign ack_v[15]     = eth_ack;
  assign rdata_v[15]   = eth_rdata;

  assign ethctl_req    = req_q[16];
  assign ethctl_we     = we_q;
  assign ethctl_addr   = addr_q[7:0];
  assign ethctl_wdata  = wdata_q;
  assign ack_v[16]     = ethctl_ack;
  assign rdata_v[16]   = ethctl_rdata;

endmodule

`default_nettype wire
