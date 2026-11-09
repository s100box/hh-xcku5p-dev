// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_eth -- gigabit Ethernet: hh-emac's emac_core on the RTL8211EG (GMII,
// bank 87, strapped; no MDC/MDIO), plus the PHY reset, strap and link-detect
// wrapper the PHY needs because nothing can manage it. Two slaves in clk;
// the host-side guide with full bit descriptions is pl/board/ETH_HOST.md.
//
// Window 0x01_0000: emac_core byte n is the word at 0x1_0000 + 4n (data in
// [7:0]). TX buffer n 0x000-0x7FF, RX window 0x800-0xFFF, registers 0x1000+r
// (see hh-emac's rtl/emac_core.sv). MDIO registers are unconnected; the
// wrapper writes PHY_STATE (r 0x16) = 0x05 once after reset, so emac STATUS[4]
// follows the wrapper's LINK. emac_core's packet-RAM reads are registered, so
// every access is strobed for one cycle and captured on the next.
//
// Window 0x01_8000: wrapper registers
//   0x00 ID          RO 0x4554_4801 ("ETH", version 1)
//   0x04 CTRL        RW [0] PHY_RESET (W1, reads 0)  [1] PHY_HOLD (PHYRST_n low)
//                       [2] STRAP_EN  [4:3] STRAP_AN = AN[1:0] (AN0 on RXD7,
//                       AN1 on RX_ER)  [9:8] LINK_MODE 00/11 auto, 01 up, 10 down
//   0x08 STATUS      RO [0] PHYRST_n  [1] PHY_BUSY  [2] STRAP_DRIVE
//                       [3] RXCLK_PRESENT (>= 1 MHz)  [4] RXCLK_GIGABIT (two
//                       windows at 120..130 MHz)  [5] LINK  [6] TXCLK_OK (RX_CLK
//                       present, packet domain out of reset)  [7] EMAC_IRQ
//                       [9:8] PHASE 0 low, 1 strap, 2 settle, 3 run
//   0x0C RXCLK_KHZ   RO RX_CLK cycles per 1 ms window
//   0x10 STRAP_HOLD  RW [15:0] clk cycles the strap drive persists after
//                       PHYRST_n rises (default 1000)
//   0x14 CNT_CLEAR   WO [0] zero the counters below
//   0x20 TX_FRAMES, 0x24 RX_BURSTS, 0x28 RX_FRAMES (preamble + SFD, before the
//   address filter), 0x2C RX_FCS_ERR, 0x30 RX_PHY_ERR: RO, 32-bit, wrapping
//
// In LINK_MODE auto, LINK is a clock test, not a carrier test: RX_CLK in
// band at 125 MHz (the only rate this gigabit-only MAC can use) with PHYRST_n
// high. RX_BURSTS climbing is the proof of a live link.
//
// The AN straps are latched when PHYRST_n rises (RTL8211E datasheet 7.16:
// reset low >= 10 ms, 30 ms before use; here 20 ms and 40 ms), and the board
// pulls RXD7/RX_ER up, so the strap drive must still be on at the rising edge.
// STRAP_EN defaults off: a driven 1 could fight the PHY, and the pull-ups
// already give 11.
//
// The packet path runs on the PHY's RX_CLK (GTX_CLK is forwarded from it by
// an ODDRE1), so there is no transmit without a link clock. The counters are
// kept in that domain as Gray codes, so a stopped clock freezes them.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_eth #(
    parameter int unsigned        CLK_HZ             = 100_000_000,
    parameter logic        [47:0] RESET_MAC          = 48'h0200_005C_0504,
    parameter logic        [ 7:0] BOARD_ID           = 8'h04,
    parameter int unsigned        PHY_RST_CYC        = CLK_HZ / 50,         // 20 ms
    parameter int unsigned        PHY_SETTLE_CYC     = CLK_HZ / 25,         // 40 ms
    parameter int unsigned        FREQ_WIN_CYC       = CLK_HZ / 1000,       // 1 ms
    parameter logic        [15:0] STRAP_HOLD_DEFAULT = 16'd1000,            // 10 us
    parameter logic               STRAP_EN_DEFAULT   = 1'b0,
    parameter logic        [ 1:0] AN_DEFAULT         = 2'b11
) (
    input wire logic clk,
    input wire logic rst_n,

    // window 0x01_0000: emac_core byte n at byte offset 4n
    input  wire logic        e_req,
    input  wire logic        e_we,
    input  wire logic [14:0] e_addr,
    input  wire logic [31:0] e_wdata,
    output logic             e_ack,
    output logic      [31:0] e_rdata,

    // window 0x01_8000: wrapper registers
    input  wire logic        w_req,
    input  wire logic        w_we,
    input  wire logic [ 7:0] w_addr,
    input  wire logic [31:0] w_wdata,
    output logic             w_ack,
    output logic      [31:0] w_rdata,

    // GMII, to the RTL8211EG (bank 87). rxd[7] and rx_er are the AN straps:
    // the top drives each pin with *_o while *_oe is high and reads it back
    // on rxd[7]/rx_er.
    output logic            gtx_clk,
    output logic      [7:0] txd,
    output logic            tx_en,
    output logic            tx_er,
    input  wire logic       rx_clk,
    input  wire logic [7:0] rxd,
    input  wire logic       rx_dv,
    input  wire logic       rx_er,
    output logic            rxd7_o,
    output logic            rxd7_oe,
    output logic            rx_er_o,
    output logic            rx_er_oe,
    output logic            phy_rst_n = 1'b0,

    output logic irq
);
  import emac_pkg::*;

  localparam logic [31:0] ID_VALUE = 32'h4554_4801;
  // Frequency thresholds, in RX_CLK cycles per window.
  localparam longint unsigned WIN = FREQ_WIN_CYC;
  localparam logic [31:0] PRESENT_MIN = 32'(WIN * 1_000_000 / CLK_HZ);
  localparam logic [31:0] GIG_MIN = 32'(WIN * 120_000_000 / CLK_HZ);
  localparam logic [31:0] GIG_MAX = 32'(WIN * 130_000_000 / CLK_HZ);

  localparam int NCNT = 6;  // 0 tx frames, 1 bursts, 2 frames, 3 fcs, 4 phy, 5 rx_clk cycles

  // ---- the packet domain's clock and reset --------------------------------
  wire        pkt_clk;
  // Configuration initializes the chain even without a packet clock. Later
  // synchronous resets require packet-clock edges, as in emac_core's contract.
  (* ASYNC_REG = "TRUE" *)logic [1:0] pkt_rst_sync = 2'b00;
  wire        pkt_rst_n = pkt_rst_sync[1];
  always_ff @(posedge pkt_clk) pkt_rst_sync <= {pkt_rst_sync[0], rst_n};

  // ---- emac_core and the GMII adapter --------------------------------------
  logic bus_cs, bus_rd, bus_wr;
  logic [12:0] bus_addr;
  logic [7:0] bus_wdata, bus_rdata;
  logic link_up;
  logic [7:0] mac_tx_data, mac_rx_data;
  logic mac_tx_valid, mac_tx_last, mac_tx_ready;
  logic mac_rx_valid, mac_rx_last, mac_rx_error;
  logic [1:0] mac_speed;
  logic mdc_unused, mdio_out_unused, mdio_oe_unused;

  emac_core #(
      .SYS_CLK_HZ(CLK_HZ),
      .BOARD_ID  (BOARD_ID),
      .RESET_MAC (RESET_MAC)
  ) u_emac (
      .sys_clk      (clk),
      .sys_rst_n    (rst_n),
      .bus_cs       (bus_cs),
      .bus_rd       (bus_rd),
      .bus_wr       (bus_wr),
      .bus_addr     (bus_addr),
      .bus_wdata    (bus_wdata),
      .bus_rdata    (bus_rdata),
      .irq          (irq),
      .link_up_async(link_up),
      .tx_clk       (pkt_clk),
      .tx_data      (mac_tx_data),
      .tx_valid     (mac_tx_valid),
      .tx_last      (mac_tx_last),
      .tx_ready     (mac_tx_ready),
      .rx_clk       (pkt_clk),
      .rx_data      (mac_rx_data),
      .rx_valid     (mac_rx_valid),
      .rx_last      (mac_rx_last),
      .rx_error     (mac_rx_error),
      .mdc          (mdc_unused),
      .mdio_out     (mdio_out_unused),
      .mdio_oe      (mdio_oe_unused),
      .mdio_in      (1'b1),
      .phy_speed    (mac_speed)
  );

  emac_gmii_xilinx u_gmii (
      .rst_n       (pkt_rst_n),
      .speed       (2'd2),
      .tx_data     (mac_tx_data),
      .tx_valid    (mac_tx_valid),
      .tx_last     (mac_tx_last),
      .tx_ready    (mac_tx_ready),
      .gmii_gtx_clk(gtx_clk),
      .gmii_txd    (txd),
      .gmii_tx_en  (tx_en),
      .gmii_tx_er  (tx_er),
      .gmii_rx_clk (rx_clk),
      .gmii_rxd    (rxd),
      .gmii_rx_dv  (rx_dv),
      .gmii_rx_er  (rx_er),
      .rx_clk      (pkt_clk),
      .rx_data     (mac_rx_data),
      .rx_valid    (mac_rx_valid),
      .rx_last     (mac_rx_last),
      .rx_error    (mac_rx_error)
  );

  // ---- emac window: req/ack onto emac_core's strobes ----------------------
  typedef enum logic [1:0] {
    E_IDLE,
    E_STROBE,
    E_CAPTURE
  } e_state_t;
  e_state_t e_state;
  logic e_pend, e_pend_we, init_pend;
  logic [12:0] e_pend_addr;
  logic [ 7:0] e_pend_wdata;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      e_state      <= E_IDLE;
      e_pend       <= 1'b0;
      e_pend_we    <= 1'b0;
      e_pend_addr  <= '0;
      e_pend_wdata <= '0;
      init_pend    <= 1'b1;
      bus_cs       <= 1'b0;
      bus_rd       <= 1'b0;
      bus_wr       <= 1'b0;
      bus_addr     <= '0;
      bus_wdata    <= '0;
      e_ack        <= 1'b0;
      e_rdata      <= '0;
    end else begin
      e_ack  <= 1'b0;
      bus_cs <= 1'b0;
      bus_rd <= 1'b0;
      bus_wr <= 1'b0;
      if (e_req) begin
        e_pend       <= 1'b1;
        e_pend_we    <= e_we;
        e_pend_addr  <= e_addr[14:2];
        e_pend_wdata <= e_wdata[7:0];
      end
      case (e_state)
        E_IDLE:
        if (init_pend) begin
          // PHY_STATE = link | gigabit, so STATUS[4] is the wrapper's link.
          init_pend <= 1'b0;
          bus_cs    <= 1'b1;
          bus_wr    <= 1'b1;
          bus_addr  <= 13'h1016;
          bus_wdata <= 8'h05;
        end else if (e_pend) begin
          bus_cs    <= 1'b1;
          bus_wr    <= e_pend_we;
          bus_rd    <= !e_pend_we;
          bus_addr  <= e_pend_addr;
          bus_wdata <= e_pend_wdata;
          e_state   <= E_STROBE;
        end
        E_STROBE: e_state <= E_CAPTURE;  // emac_core samples the strobe
        E_CAPTURE: begin  // registered read data is valid
          e_rdata <= {24'h0, bus_rdata};
          e_ack   <= 1'b1;
          e_pend  <= 1'b0;
          e_state <= E_IDLE;
        end
        default:  e_state <= E_IDLE;
      endcase
    end
  end

  // ---- packet-domain instruments -------------------------------------------
  // Five event counters and a free-running cycle counter, each kept binary
  // and published as a registered Gray code (one bit changes per count).
  logic [NCNT-1:0][31:0] pc_bin = '0, pc_gray = '0;
  logic [NCNT-1:0] pc_inc;
  logic rx_pre, rx_in_frame, rx_burst_err;
  logic [31:0] rx_crc;
  wire  [31:0] rx_crc_next = crc32_byte(rx_crc, mac_rx_data);

  always_comb begin
    pc_inc    = '0;
    pc_inc[0] = mac_tx_valid && mac_tx_last && mac_tx_ready;
    pc_inc[5] = 1'b1;
    if (mac_rx_valid && mac_rx_last) begin
      pc_inc[1] = 1'b1;
      pc_inc[2] = rx_in_frame;
      pc_inc[3] = rx_in_frame && (rx_crc_next != CRC32_GOOD_RESIDUE);
      pc_inc[4] = rx_burst_err || mac_rx_error;
    end
  end

  always_ff @(posedge pkt_clk) begin
    if (!pkt_rst_n) begin
      pc_bin       <= '0;
      pc_gray      <= '0;
      rx_pre       <= 1'b0;
      rx_in_frame  <= 1'b0;
      rx_burst_err <= 1'b0;
      rx_crc       <= 32'hFFFF_FFFF;
    end else begin
      for (int i = 0; i < NCNT; i++) begin
        if (pc_inc[i]) begin
          pc_bin[i]  <= pc_bin[i] + 32'd1;
          pc_gray[i] <= (pc_bin[i] + 32'd1) ^ ((pc_bin[i] + 32'd1) >> 1);
        end
      end
      if (mac_rx_valid) begin
        // The receive engine's own delimiter rule: >= 1 0x55, then 0xD5.
        if (!rx_in_frame) begin
          if (mac_rx_data == 8'h55) rx_pre <= 1'b1;
          else if (mac_rx_data == 8'hD5 && rx_pre) begin
            rx_in_frame <= 1'b1;
            rx_crc      <= 32'hFFFF_FFFF;
          end else rx_pre <= 1'b0;
        end else rx_crc <= rx_crc_next;
        rx_burst_err <= rx_burst_err | mac_rx_error;
        if (mac_rx_last) begin
          rx_pre       <= 1'b0;
          rx_in_frame  <= 1'b0;
          rx_burst_err <= 1'b0;
        end
      end
    end
  end

  // The adapter (and so the ODDRE1's SR) is out of reset in its own domain.
  logic pkt_run = 1'b0;
  always_ff @(posedge pkt_clk) pkt_run <= pkt_rst_n;

  // ---- back into clk -------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [NCNT-1:0][31:0] pc_meta, pc_sync;
  (* ASYNC_REG = "TRUE" *) logic [1:0] run_sync;
  logic [NCNT-1:0][31:0] pc_now, pc_base;

  function automatic logic [31:0] gray_to_bin(input logic [31:0] g);
    logic [31:0] b;
    b[31] = g[31];
    for (int k = 30; k >= 0; k--) b[k] = b[k+1] ^ g[k];
    return b;
  endfunction

  always_comb for (int i = 0; i < NCNT; i++) pc_now[i] = gray_to_bin(pc_sync[i]);

  always_ff @(posedge clk) begin
    pc_meta  <= pc_gray;
    pc_sync  <= pc_meta;
    run_sync <= {run_sync[0], pkt_run};
  end

  // ---- wrapper state -------------------------------------------------------
  typedef enum logic [1:0] {
    P_LOW = 2'd0,
    P_STRAP = 2'd1,
    P_SETTLE = 2'd2,
    P_RUN = 2'd3
  } p_state_t;
  p_state_t    p_state;
  logic [31:0] p_cnt;
  logic phy_hold, strap_en;
  logic [ 1:0] strap_an;
  logic [ 1:0] link_mode;
  logic [15:0] strap_hold;
  logic        strap_oe = 1'b0;  // power-up values: the pins are live
  logic        restart;

  logic [31:0] win_cnt, freq_prev, rx_khz;
  logic win_valid, clk_present, gig_last, gig_ok;
  logic [2:0] base_settle;
  logic       cnt_clear;

  wire        w_wr = w_req && w_we;
  assign restart   = w_wr && (w_addr == 8'h04) && w_wdata[0];
  assign cnt_clear = w_wr && (w_addr == 8'h14) && w_wdata[0];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      p_state   <= P_LOW;
      p_cnt     <= '0;
      phy_rst_n <= 1'b0;
      strap_oe  <= 1'b0;
    end else if (restart || (phy_hold && p_state != P_LOW)) begin
      // The drive starts next cycle, from the CTRL value this write sets.
      p_state   <= P_LOW;
      p_cnt     <= '0;
      phy_rst_n <= 1'b0;
      strap_oe  <= 1'b0;
    end else begin
      case (p_state)
        P_LOW: begin
          phy_rst_n <= 1'b0;
          strap_oe  <= strap_en;
          if (phy_hold) p_cnt <= '0;
          else if (p_cnt >= PHY_RST_CYC - 1) begin
            // Released with the strap still driven: the PHY latches here.
            phy_rst_n <= 1'b1;
            p_cnt     <= '0;
            p_state   <= P_STRAP;
          end else p_cnt <= p_cnt + 32'd1;
        end
        P_STRAP:
        if (p_cnt >= {16'h0, strap_hold}) begin
          strap_oe <= 1'b0;
          p_cnt    <= '0;
          p_state  <= P_SETTLE;
        end else p_cnt <= p_cnt + 32'd1;
        P_SETTLE:
        if (p_cnt >= PHY_SETTLE_CYC - 1) begin
          p_cnt   <= '0;
          p_state <= P_RUN;
        end else p_cnt <= p_cnt + 32'd1;
        default: begin
          phy_rst_n <= 1'b1;
          strap_oe  <= 1'b0;
        end
      endcase
    end
  end

  assign rxd7_o   = strap_an[0];
  assign rx_er_o  = strap_an[1];
  assign rxd7_oe  = strap_oe;
  assign rx_er_oe = strap_oe;

  // RX_CLK against clk: one window, one difference of the cycle counter.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      win_cnt     <= '0;
      freq_prev   <= '0;
      rx_khz      <= '0;
      win_valid   <= 1'b0;
      clk_present <= 1'b0;
      gig_last    <= 1'b0;
      gig_ok      <= 1'b0;
    end else if (win_cnt >= FREQ_WIN_CYC - 1) begin
      win_cnt   <= '0;
      freq_prev <= pc_now[5];
      win_valid <= 1'b1;
      if (win_valid) begin
        rx_khz <= pc_now[5] - freq_prev;
        clk_present <= (pc_now[5] - freq_prev) >= PRESENT_MIN;
        gig_last <= ((pc_now[5] - freq_prev) >= GIG_MIN) && ((pc_now[5] - freq_prev) <= GIG_MAX);
        gig_ok      <= gig_last && ((pc_now[5] - freq_prev) >= GIG_MIN)
                       && ((pc_now[5] - freq_prev) <= GIG_MAX);
      end
    end else win_cnt <= win_cnt + 32'd1;
  end

  always_comb begin
    case (link_mode)
      2'b01:   link_up = 1'b1;
      2'b10:   link_up = 1'b0;
      default: link_up = gig_ok && phy_rst_n;
    endcase
  end

  // Counter bases: a counter reads (now - base). Reset and CNT_CLEAR move
  // the base; reset waits a few clocks first so a packet domain that did
  // reset has already published its zeros.
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pc_base     <= '0;
      base_settle <= 3'd7;
    end else if (base_settle != 0) begin
      base_settle <= base_settle - 3'd1;
      pc_base     <= pc_now;
    end else if (cnt_clear) pc_base <= pc_now;
  end

  // ---- wrapper register file ----------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      phy_hold   <= 1'b0;
      strap_en   <= STRAP_EN_DEFAULT;
      strap_an   <= AN_DEFAULT;
      link_mode  <= 2'b00;
      strap_hold <= STRAP_HOLD_DEFAULT;
      w_ack      <= 1'b0;
      w_rdata    <= '0;
    end else begin
      w_ack <= w_req;
      if (w_wr) begin
        case (w_addr)
          8'h04: begin
            phy_hold  <= w_wdata[1];
            strap_en  <= w_wdata[2];
            strap_an  <= w_wdata[4:3];
            link_mode <= w_wdata[9:8];
          end
          8'h10:   strap_hold <= w_wdata[15:0];
          default: ;
        endcase
      end
      if (w_req) begin
        case (w_addr)
          8'h00: w_rdata <= ID_VALUE;
          8'h04: w_rdata <= {22'h0, link_mode, 3'b000, strap_an, strap_en, phy_hold, 1'b0};
          8'h08:
          w_rdata <= {
            22'h0,
            p_state,
            irq,
            clk_present && run_sync[1],
            link_up,
            gig_ok,
            clk_present,
            strap_oe,
            p_state != P_RUN,
            phy_rst_n
          };
          8'h0C: w_rdata <= rx_khz;
          8'h10: w_rdata <= {16'h0, strap_hold};
          8'h20: w_rdata <= pc_now[0] - pc_base[0];
          8'h24: w_rdata <= pc_now[1] - pc_base[1];
          8'h28: w_rdata <= pc_now[2] - pc_base[2];
          8'h2C: w_rdata <= pc_now[3] - pc_base[3];
          8'h30: w_rdata <= pc_now[4] - pc_base[4];
          default: w_rdata <= '0;
        endcase
      end
    end
  end

  wire _unused = &{1'b0, e_addr[1:0], e_wdata[31:8], mac_speed, mdc_unused,
                   mdio_out_unused, mdio_oe_unused, pc_base[5], 1'b0};

endmodule

`default_nettype wire
