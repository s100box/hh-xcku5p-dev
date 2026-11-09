// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_qsfp -- the QSFP28 cage's four GTY lanes as a bit-error-rate tester.
//
// The transceivers are the Wizard core qsfp_gty (ip/qsfp_gty.tcl): quad 225,
// X0Y4..X0Y7, QPLL0 from the 156.25 MHz oscillator on MGTREFCLK1_225, RAW
// data, TX user clocking and the reset controller in the core; each lane's
// RX user clock is built here (ku5p_gt_userclk). The traffic is the
// GTYs' own PRBS generators and checkers (TXPRBSSEL/RXPRBSSEL), so no fabric
// sits in the serial path; this block adds control, counting and the DRP.
// The cage's side-band lines are hard-wired or unconnected, so no module can
// be identified. Near-end PMA loopback (LOOPBACK = 2) takes the cage out of
// the path, which splits a failure between the silicon and the channel. The
// QSFP lines have no AC-coupling capacitors, so the channel must be an
// optical or active module.
//
// Line rate. A MULTI_RATE build's core is generated at 10.3125 Gb/s on QPLL0
// with QPLL1 as its secondary PLL at a 12.5 GHz VCO, and a write to RATE_SEL
// moves every lane to 3.125, 6.25 or 10.3125 Gb/s at run time: QPLL1 is reset
// and must lock (for the two lower rates), each lane's rate-dependent
// attributes are rewritten over the DRP (read-modify-write, so the rest of
// each word is kept), the lanes' PLL selects move, and reset_all restarts the
// core. The attributes and their values are the differences between the
// Wizard's own cores at the three rates; the DRP addresses and fields are
// UG578's Table C-2, each checked against the live 10.3125 Gb/s values
// (rate_field below). 25.78125 Gb/s needs fractional QPLL0 and a 128-bit
// datapath, so it stays a build of its own, with MULTI_RATE = 0.
//
// The DRP and the core's free-running clock are dclk (25 MHz): the Wizard
// bounds the free-running clock by the user clock, 48.8 MHz at 3.125 Gb/s.
// Bus DRP transactions and rate requests cross to dclk as toggles, and
// reset requests from the bus are stretched to 16 clk so dclk sees them.
//
// Registers (16 KB window at 0x00_4000; offsets not listed read 0, and every
// offset from 0x1000 up is unused rather than an alias):
//   0x000 CTRL     W  [0] reset_all  [1] tx pll+datapath  [2] tx datapath
//                     [3] rx pll+datapath  [4] rx datapath: one-cycle pulses
//                     into the core's reset controller. reset_all is also
//                     pulsed once, 2^POR_BITS clk after reset
//   0x004 STATUS   RO [0] tx reset done  [1] rx reset done  [2] rx CDR stable
//                     [3] tx userclk active  [4] rx userclk active
//                     [11:8] gtpowergood  [15:12] rxcdrlock  [19:16] rxprbslocked
//                     [23:20] txpmaresetdone  [27:24] rxpmaresetdone (lane 3..0)
//   0x008 PRBS     RW [3:0] TXPRBSSEL, [7:4] RXPRBSSEL, all lanes (0 off, 1-5
//                     PRBS-7/9/15/23/31); reset 0x55
//   0x00C LOOPBACK RW [2:0] all lanes (0 normal, 1 near PCS, 2 near PMA, 4 far
//                     PMA, 6 far PCS)
//   0x010 POLARITY RW [3:0] TXPOLARITY, [7:4] RXPOLARITY
//   0x014 FORCEERR W  bit n: inject one error into lane n's TX PRBS
//   0x018 CNTRST   W  any write: clear every lane's counters and pulse
//                     RXPRBSCNTRESET
//   0x01C RXLPMEN  RW [3:0] 1 = LPM, 0 = DFE (reset)
//   0x020 TXDIFF   RW [19:0] TXDIFFCTRL, 5 bits per lane, reset 0x18 each
//   0x024 TXPOST   RW [19:0] TXPOSTCURSOR, 5 bits per lane
//   0x028 TXPRE    RW [19:0] TXPRECURSOR, 5 bits per lane
//   0x02C RATE     RO line rate in effect, kb/s
//   0x030 USERW    RO bits per lane per rx usrclk2 cycle (128 or 64)
//   0x034 COUPLING RO [0] 1 = the receivers are built for DC coupling
//                     (RX_COUPLING DC, termination floating), 0 = AC
//   0x038 RATE_SEL RW [1:0] the rate to change to: 0 = 3.125, 1 = 6.25,
//                     2 = 10.3125 Gb/s; a write starts the change. Refused
//                     (RATE_STAT failed, reason 0) for code 3, while a rate
//                     change or DRP transaction runs, or in a fixed-rate build
//   0x03C RATE_STAT RO [0] busy  [1] the last request failed  [3:2] why:
//                     0 refused, 1 a DRP access timed out, 2 QPLL1 did not
//                     lock, 3 the core's reset did not complete  [5:4] the
//                     rate in effect (3 = a fixed-rate build's own)
//                     [6] QPLL0 lock  [7] QPLL1 lock  [8] MULTI_RATE build
//   0x040 + 16n    lane n, RO, in rx usrclk2 cycles:
//     +0 ERRCYC    cycles with RXPRBSERR high (saturating): a lower bound on
//                  errors; the exact count is RX_PRBS_ERR_CNT via the DRP
//     +4 LOCKCYC   cycles with RXPRBSLOCKED high, low word; +8 high word
//     +C LOSTLOCK  falls of RXPRBSLOCKED (saturating), ignoring the checker's
//                  own restart for 4096 cycles after a CNTRST
//   0x100 DRP_CTRL  W  [9:0] address, [13:12] lane, [16] write; starts it
//                      (ignored while a transaction or a rate change runs)
//   0x104 DRP_WDATA RW [15:0]
//   0x108 DRP_RDATA RO [15:0] last read data, [31] done (cleared by the next
//                      DRP_CTRL write), [30] timed out (no DRDY in 1024 dclk)
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_qsfp #(
    parameter int unsigned RATE_KBPS      = 25_781_250,
    parameter int unsigned USER_W         = 128,         // per lane: 128 at 25.78 Gb/s, 64 below
    parameter bit          RX_DC          = 1'b0,        // the core was generated for DC coupling
    parameter bit          MULTI_RATE     = 1'b0,        // RATE_SEL works (10.3125 build)
    parameter int unsigned POR_BITS       = 24,          // power-up reset_all after 2^n clk
    parameter int unsigned LOCK_WAIT_LOG2 = 20,          // QPLL1 lock timeout, 2^n dclk (42 ms)
    parameter int unsigned DONE_WAIT_LOG2 = 22           // reset done timeout, 2^n dclk (168 ms)
) (
    input wire logic clk,
    input wire logic dclk,  // DRP and free-running clock, 25 MHz
    input wire logic rst_n,

    // register bus
    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [13:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    // the GTY core's reference, already buffered by the top (IBUFDS_GTE4 O)
    input wire logic gtrefclk,

    // serial pins
    input  wire logic [3:0] gt_rxp,
    input  wire logic [3:0] gt_rxn,
    output logic      [3:0] gt_txp,
    output logic      [3:0] gt_txn,

    // user clocks out, for the frequency counters: the TX one (all lanes
    // share it) and each lane's RX one, recovered from that lane's far end
    output logic       tx_usrclk2,
    output logic [3:0] rx_usrclk2,
    // summary for the LEDs: every lane's PRBS checker locked
    output logic       all_locked
);

  // ---- control registers (clk) ---------------------------------------------
  logic [3:0] tx_prbssel, rx_prbssel;
  logic [2:0] loopback;
  logic [3:0] txpol, rxpol, rxlpmen;
  logic [19:0] txdiff, txpost, txpre;
  logic [         4:0] rst_pulse;  // reset controller requests, one-cycle
  logic [         4:0] rst_lvl;  // ... stretched to 16 clk for dclk
  logic [         3:0] rst_cnt;
  logic [POR_BITS-1:0] por_cnt;  // power-up reset_all (168 ms at the default, 100 MHz)
  logic                por_done;
  logic [         3:0] ferr_tgl;  // force-error toggles, one per lane
  logic                cntrst_tgl;

  // ---- the core ------------------------------------------------------------
  logic tx_done, rx_done, cdr_stable, txclk_act;
  logic [3:0] rx_active, rxoutclk, rxusrclk;
  logic [3:0] powergood, cdrlock, prbslocked, prbserr, txpmadone, rxpmadone;
  logic [39:0] drpaddr;
  logic [3:0] drpen, drpwe, drprdy;
  logic [63:0] drpdi, drpdo;
  logic qpll0lock, qpll1lock;
  logic on_qpll1;  // dclk: the lanes run from QPLL1
  logic q1_reset, seq_reset_all;
  logic [3:0] rx_cntrst_pulse, tx_ferr_pulse;
  logic [15:0] tx_sel_sync, rx_sel_sync;
  logic txusrclk;

  // TXPRBSSEL/TXPOLARITY/TXPRBSFORCEERR belong to TXUSRCLK2, the RX ones to
  // RXUSRCLK2: the quasi-static selects are re-registered there (a two-flop
  // synchronizer per bit; they change only when the host writes them), and
  // the one-shot requests cross as toggles.
  (* ASYNC_REG = "TRUE" *) logic [3:0] txsel_m, txsel_s, txpol_m, txpol_s;
  (* ASYNC_REG = "TRUE" *) logic [3:0] ferr_m = '0, ferr_s = '0;
  logic [3:0] ferr_d = '0;

  always_ff @(posedge tx_usrclk2) begin
    txsel_m <= tx_prbssel;
    txsel_s <= txsel_m;
    txpol_m <= txpol;
    txpol_s <= txpol_m;
    ferr_m  <= ferr_tgl;
    ferr_s  <= ferr_m;
    ferr_d  <= ferr_s;
  end
  assign tx_ferr_pulse = ferr_s ^ ferr_d;

  assign tx_sel_sync   = {4{txsel_s}};

  // Each lane's receive side runs on its own recovered clock (RXOUTCLK,
  // through ku5p_gt_userclk), so every RX-side select and request crosses to
  // each lane separately. rx_sel_sync, rx_pol_sync and rx_cntrst_pulse are
  // assembled lane by lane in g_lane below.
  logic [3:0] rx_pol_sync;

  qsfp_gty u_gty (
      .gtwiz_userclk_tx_reset_in(~&txpmadone),
      .gtwiz_userclk_tx_srcclk_out(),
      .gtwiz_userclk_tx_usrclk_out(txusrclk),
      .gtwiz_userclk_tx_usrclk2_out(tx_usrclk2),
      .gtwiz_userclk_tx_active_out(txclk_act),
      .gtwiz_userclk_rx_active_in(&rx_active),
      .rxusrclk_in(rxusrclk),
      .rxusrclk2_in(rx_usrclk2),
      .rxoutclk_out(rxoutclk),
      .gtwiz_reset_clk_freerun_in(dclk),
      .gtwiz_reset_all_in(rst_lvl[0] | seq_reset_all),
      .gtwiz_reset_tx_pll_and_datapath_in(rst_lvl[1]),
      .gtwiz_reset_tx_datapath_in(rst_lvl[2]),
      .gtwiz_reset_rx_pll_and_datapath_in(rst_lvl[3]),
      .gtwiz_reset_rx_datapath_in(rst_lvl[4]),
      .gtwiz_reset_rx_cdr_stable_out(cdr_stable),
      .gtwiz_reset_tx_done_out(tx_done),
      .gtwiz_reset_rx_done_out(rx_done),
      .gtwiz_userdata_tx_in({(4 * USER_W) {1'b0}}),
      .gtwiz_userdata_rx_out(),
      .gtrefclk00_in(gtrefclk),
      .gtrefclk01_in(gtrefclk),  // QPLL1's reference, the same X2
      .qpll0outclk_out(),
      .qpll0outrefclk_out(),
      .qpll0lock_out(qpll0lock),
      .qpll1lock_out(qpll1lock),
      .qpll1reset_in(q1_reset),
      .rxpllclksel_in({4{on_qpll1 ? 2'b10 : 2'b11}}),
      .rxsysclksel_in({4{on_qpll1 ? 2'b11 : 2'b10}}),
      .txpllclksel_in({4{on_qpll1 ? 2'b10 : 2'b11}}),
      .txsysclksel_in({4{on_qpll1 ? 2'b11 : 2'b10}}),
      .drpaddr_in(drpaddr),
      .drpclk_in({4{dclk}}),
      .drpdi_in(drpdi),
      .drpen_in(drpen),
      .drpwe_in(drpwe),
      .eyescanreset_in(4'b0000),
      .gtyrxn_in(gt_rxn),
      .gtyrxp_in(gt_rxp),
      .loopback_in({4{loopback}}),
      .rxlpmen_in(rxlpmen),
      .rxpolarity_in(rx_pol_sync),
      .rxprbscntreset_in(rx_cntrst_pulse),
      .rxprbssel_in(rx_sel_sync),
      .txdiffctrl_in(txdiff),
      .txpolarity_in(txpol_s),
      .txpostcursor_in(txpost),
      .txprbsforceerr_in(tx_ferr_pulse),
      .txprbssel_in(tx_sel_sync),
      .txprecursor_in(txpre),
      .drpdo_out(drpdo),
      .drprdy_out(drprdy),
      .gtpowergood_out(powergood),
      .gtytxn_out(gt_txn),
      .gtytxp_out(gt_txp),
      .rxcdrlock_out(cdrlock),
      .rxpmaresetdone_out(rxpmadone),
      .rxprbserr_out(prbserr),
      .rxprbslocked_out(prbslocked),
      .txpmaresetdone_out(txpmadone)
  );

  // ---- per-lane receive side (each lane's rx usrclk2) ------------------------
  // Counted in each lane's own receive clock, where its RXPRBSERR lives, and
  // carried to clk as a snapshot: a toggle from clk asks for one, the lane
  // copies its counters into a hold register and toggles back. The hold
  // register is stable from then until the next request, so clk may read it
  // freely. A lane whose clock stops (nothing driving it) holds its last
  // snapshot and stops counting; the others are not affected.
  //
  // RXPRBSCNTRESET resets the checker as well as its counter, so every CNTRST
  // drops RXPRBSLOCKED for a moment (on the board, exactly one "lost lock"
  // per clear on every lane). Lock losses are not counted for 4096 rx usrclk2
  // cycles after a clear (20 us at 25.78 Gb/s, 84 us at 3.125).
  logic [3:0] snap_req_tgl;
  wire  [3:0] snap_ack_tgl;
  wire [127:0] h_err_p, h_lost_p;
  wire [255:0] h_lock_p;

  for (genvar n = 0; n < 4; n++) begin : g_lane
    wire rxc = rx_usrclk2[n];

    ku5p_gt_userclk u_clk (
        .srcclk (rxoutclk[n]),
        .reset  (!rxpmadone[n]),
        .usrclk (rxusrclk[n]),
        .usrclk2(rx_usrclk2[n]),
        .active (rx_active[n])
    );

    // The receive side has no reset of its own -- its clock may not exist
    // while clk's reset is being applied -- so it starts from configuration's
    // zeros (and CNTRST clears the counters on demand).
    (* ASYNC_REG = "TRUE" *) logic [3:0] sel_m = '0, sel_s = '0;
    (* ASYNC_REG = "TRUE" *) logic pol_m = 1'b0, pol_s = 1'b0, cr_m = 1'b0, cr_s = 1'b0;
    (* ASYNC_REG = "TRUE" *) logic sr_m = 1'b0, sr_s = 1'b0;
    logic cr_d = 1'b0, sr_d = 1'b0, ack = 1'b0, locked_d = 1'b0;
    logic [11:0] lost_mask = '0;
    logic [31:0] errcyc = '0, lost = '0, h_err = '0, h_lost = '0;
    logic [63:0] lockcyc = '0, h_lock = '0;

    always_ff @(posedge rxc) begin
      sel_m    <= rx_prbssel;
      sel_s    <= sel_m;
      pol_m    <= rxpol[n];
      pol_s    <= pol_m;
      cr_m     <= cntrst_tgl;
      cr_s     <= cr_m;
      cr_d     <= cr_s;
      sr_m     <= snap_req_tgl[n];
      sr_s     <= sr_m;
      sr_d     <= sr_s;
      locked_d <= prbslocked[n];
      if (cr_s ^ cr_d) lost_mask <= '1;
      else if (lost_mask != 0) lost_mask <= lost_mask - 1'b1;
      if (cr_s ^ cr_d) begin
        errcyc  <= '0;
        lockcyc <= '0;
        lost    <= '0;
      end else begin
        if (prbserr[n] && errcyc != 32'hFFFF_FFFF) errcyc <= errcyc + 1'b1;
        if (prbslocked[n]) lockcyc <= lockcyc + 1'b1;
        if (locked_d && !prbslocked[n] && lost_mask == 0 && lost != 32'hFFFF_FFFF)
          lost <= lost + 1'b1;
      end
      if (sr_s ^ sr_d) begin
        h_err  <= errcyc;
        h_lock <= lockcyc;
        h_lost <= lost;
        ack    <= ~ack;
      end
    end

    assign rx_sel_sync[4*n+:4] = sel_s;
    assign rx_pol_sync[n]      = pol_s;
    assign rx_cntrst_pulse[n]  = cr_s ^ cr_d;
    assign snap_ack_tgl[n]     = ack;
    assign h_err_p[32*n+:32]   = h_err;
    assign h_lost_p[32*n+:32]  = h_lost;
    assign h_lock_p[64*n+:64]  = h_lock;
  end

  // clk side: each lane's snapshot is requested continuously; each completed
  // one is what reads return.
  (* ASYNC_REG = "TRUE" *) logic [3:0] sa_m, sa_s;
  logic [3:0] sa_d, snap_wait;
  logic [31:0] c_err [4];
  logic [63:0] c_lock[4];
  logic [31:0] c_lost[4];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      snap_req_tgl <= '0;
      snap_wait    <= '0;
      sa_m         <= '0;
      sa_s         <= '0;
      sa_d         <= '0;
      for (int n = 0; n < 4; n++) begin
        c_err[n]  <= '0;
        c_lock[n] <= '0;
        c_lost[n] <= '0;
      end
    end else begin
      sa_m <= snap_ack_tgl;
      sa_s <= sa_m;
      sa_d <= sa_s;
      for (int n = 0; n < 4; n++) begin
        if (sa_s[n] ^ sa_d[n]) begin
          c_err[n]     <= h_err_p[32*n+:32];
          c_lock[n]    <= h_lock_p[64*n+:64];
          c_lost[n]    <= h_lost_p[32*n+:32];
          snap_wait[n] <= 1'b0;
        end else if (!snap_wait[n]) begin
          snap_req_tgl[n] <= ~snap_req_tgl[n];
          snap_wait[n]    <= 1'b1;
        end
      end
    end
  end

  // ---- status synchronization -----------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [27:0] st_m, st_s;
  (* ASYNC_REG = "TRUE" *) logic l0_m, l0_s, l1_m, l1_s;  // QPLL0 and QPLL1 lock
  wire [27:0] st_raw = {
    rxpmadone,
    txpmadone,
    prbslocked,
    cdrlock,
    powergood,
    3'b000,
    &rx_active,
    txclk_act,
    cdr_stable,
    rx_done,
    tx_done
  };
  always_ff @(posedge clk) begin
    st_m <= st_raw;
    st_s <= st_m;
    l0_m <= qpll0lock;
    l0_s <= l0_m;
    l1_m <= qpll1lock;
    l1_s <= l1_m;
  end
  assign all_locked = &st_s[19:16];

  // ---- DRP and line rate: the bus side (clk) ----------------------------------
  logic drp_busy, drp_done, drp_to;
  logic [15:0] drp_wd, drp_rd;
  logic dreq_tgl, dreq_we;  // a bus DRP transaction for dclk
  logic [1:0] dreq_lane;
  logic [9:0] dreq_addr;
  logic       rreq_tgl;  // a rate change for dclk
  logic [1:0] rreq_code;
  logic rate_busy, rate_failed;
  logic [1:0] rate_why, rate_eff;
  // dclk's answers, stable from the toggle until the next request
  logic dack_tgl, d_to, rack_tgl, r_failed;
  logic [15:0] d_rd;
  logic [1:0] r_why, r_eff;
  (* ASYNC_REG = "TRUE" *) logic dk_m, dk_s, rk_m, rk_s;
  logic dk_d, rk_d;

  // ---- DRP and line rate: the sequencer (dclk) ----------------------------------
  // The rate table: {DRP address, field mask, value} of attribute f at rate
  // code r (0 = 3.125, 1 = 6.25, 2 = 10.3125 Gb/s).
  localparam int NF = 14;
  function automatic logic [41:0] rate_field(input logic [3:0] f, input logic [1:0] r);
    logic [15:0] v;
    case (f)
      4'd0, 4'd1, 4'd2:
      v = r == 2 ? 16'h0269 : r == 1 ? 16'h0259 : 16'h0249;  // RXCDR_CFG2 (+GEN3, GEN2)
      4'd3: v = r == 2 ? 16'hFB1C : 16'hF81C;  // ADAPT_CFG1
      4'd4: v = r == 2 ? 16'h3500 : 16'h1000;  // PCIE_BUFG_DIV_CTRL
      4'd5: v = r == 2 ? 16'h1000 : 16'h1800;  // PCIE_PLL_SEL_MODE_GEN3
      4'd6: v = r == 2 ? 16'h0003 : 16'h0004;  // RTX_BUF_CML_CTRL
      4'd7: v = r == 2 ? 16'h0004 : 16'h0000;  // RX_WIDEMODE_CDR
      4'd8: v = r == 2 ? 16'h0000 : r == 1 ? 16'h0001 : 16'h0002;  // RXOUT_DIV 1/2/4
      4'd9: v = r == 2 ? 16'h0000 : r == 1 ? 16'h0100 : 16'h0200;  // TXOUT_DIV 1/2/4
      4'd10: v = r == 0 ? 16'h000F : 16'h000E;  // TXPHDLY_CFG1
      4'd11: v = r == 2 ? 16'h0323 : 16'h0723;  // TXPH_CFG
      4'd12: v = r == 2 ? 16'h0300 : 16'h0100;  // TXPI_CFG0
      default: v = r == 2 ? 16'h0400 : 16'h0000;  // PCIE_PLL_SEL_MODE_GEN12
    endcase
    case (f)
      4'd0: rate_field = {10'h010, 16'hFFFF, v};
      4'd1: rate_field = {10'h0A4, 16'hFFFF, v};
      4'd2: rate_field = {10'h135, 16'h03FF, v};
      4'd3: rate_field = {10'h092, 16'hFFFF, v};
      4'd4: rate_field = {10'h0C3, 16'hFFFF, v};
      4'd5: rate_field = {10'h0AD, 16'h1800, v};
      4'd6: rate_field = {10'h0DD, 16'h0007, v};
      4'd7: rate_field = {10'h066, 16'h000C, v};
      4'd8: rate_field = {10'h063, 16'h0007, v};
      4'd9: rate_field = {10'h07C, 16'h0700, v};
      4'd10: rate_field = {10'h06F, 16'hFFFF, v};
      4'd11: rate_field = {10'h08F, 16'hFFFF, v};
      4'd12: rate_field = {10'h0A7, 16'hFFFF, v};
      default: rate_field = {10'h0AD, 16'h0600, v};
    endcase
  endfunction

  typedef enum logic [3:0] {
    D_IDLE,
    D_BUS,
    D_Q1RST,
    D_Q1LOCK,
    D_RD,
    D_RDW,
    D_WR,
    D_WRW,
    D_RST,
    D_DONE,
    D_FIN
  } dstate_t;
  dstate_t dst;
  (* ASYNC_REG = "TRUE" *) logic dr_m, dr_s, dq_m, dq_s, rq_m, rq_s, q1_m, q1_s;
  (* ASYNC_REG = "TRUE" *) logic [1:0] dn_m, dn_s;
  logic dq_d, rq_d;
  logic [1:0] d_lane, code;
  logic [3:0] ent;
  logic [15:0] word;
  logic [DONE_WAIT_LOG2-1:0] wait_cnt;
  logic [9:0] drp_timer;
  wire [41:0] rf = rate_field(ent, code);  // the field being rewritten

  // Start a DRP access on lane ln.
  task automatic drp_go(input logic [1:0] ln, input logic [9:0] a, input logic w,
                        input logic [15:0] di);
    drpaddr[10*ln+:10] <= a;
    drpdi[16*ln+:16]   <= di;
    drpen[ln]          <= 1'b1;
    drpwe[ln]          <= w;
    drp_timer          <= '0;
  endtask

  always_ff @(posedge dclk) begin
    dr_m  <= rst_n;
    dr_s  <= dr_m;
    dq_m  <= dreq_tgl;
    dq_s  <= dq_m;
    rq_m  <= rreq_tgl;
    rq_s  <= rq_m;
    q1_m  <= qpll1lock;
    q1_s  <= q1_m;
    dn_m  <= {rx_done, tx_done};
    dn_s  <= dn_m;
    drpen <= '0;
    drpwe <= '0;
    if (!dr_s) begin
      dst           <= D_IDLE;
      dq_d          <= dq_s;
      rq_d          <= rq_s;
      dack_tgl      <= 1'b0;
      rack_tgl      <= 1'b0;
      d_rd          <= '0;
      d_to          <= 1'b0;
      r_failed      <= 1'b0;
      r_why         <= '0;
      r_eff         <= MULTI_RATE ? 2'd2 : 2'd3;
      on_qpll1      <= 1'b0;
      q1_reset      <= 1'b0;
      seq_reset_all <= 1'b0;
      drpaddr       <= '0;
      drpdi         <= '0;
      d_lane        <= '0;
      code          <= '0;
      ent           <= '0;
      word          <= '0;
      wait_cnt      <= '0;
      drp_timer     <= '0;
    end else begin
      if (dst == D_BUS || dst == D_RDW || dst == D_WRW) drp_timer <= drp_timer + 1'b1;
      case (dst)
        D_IDLE:
        if (rq_s ^ rq_d) begin
          rq_d     <= rq_s;
          code     <= rreq_code;
          d_lane   <= '0;
          ent      <= '0;
          r_failed <= 1'b0;
          r_why    <= '0;
          wait_cnt <= '0;
          if (rreq_code != 2'd2) begin
            q1_reset <= 1'b1;
            dst      <= D_Q1RST;
          end else dst <= D_RD;
        end else if (dq_s ^ dq_d) begin
          dq_d   <= dq_s;
          d_lane <= dreq_lane;
          drp_go(dreq_lane, dreq_addr, dreq_we, drp_wd);
          dst <= D_BUS;
        end
        D_BUS:
        if (drprdy[d_lane] || &drp_timer) begin
          d_rd     <= drpdo[16*d_lane+:16];
          d_to     <= !drprdy[d_lane];
          dack_tgl <= ~dack_tgl;
          dst      <= D_IDLE;
        end
        D_Q1RST: begin  // hold QPLL1's reset for 64 dclk
          wait_cnt <= wait_cnt + 1'b1;
          if (wait_cnt[5:0] == 6'd63) begin
            q1_reset <= 1'b0;
            wait_cnt <= '0;
            dst      <= D_Q1LOCK;
          end
        end
        D_Q1LOCK: begin  // a lock seen past the synchronizer's lag
          wait_cnt <= wait_cnt + 1'b1;
          if (q1_s && wait_cnt > 16) begin
            wait_cnt <= '0;
            dst      <= D_RD;
          end else if (&wait_cnt[LOCK_WAIT_LOG2-1:0]) begin
            r_failed <= 1'b1;
            r_why    <= 2'd2;
            dst      <= D_FIN;
          end
        end
        D_RD: begin
          drp_go(d_lane, rf[41:32], 1'b0, 16'h0);
          dst <= D_RDW;
        end
        D_RDW:
        if (drprdy[d_lane]) begin
          word <= (drpdo[16*d_lane+:16] & ~rf[31:16]) | rf[15:0];
          dst  <= D_WR;
        end else if (&drp_timer) begin
          r_failed <= 1'b1;
          r_why    <= 2'd1;
          dst      <= D_FIN;
        end
        D_WR: begin
          drp_go(d_lane, rf[41:32], 1'b1, word);
          dst <= D_WRW;
        end
        D_WRW:
        if (drprdy[d_lane]) begin
          if (ent == NF - 1) begin
            ent <= '0;
            if (d_lane == 2'd3) begin
              on_qpll1      <= code != 2'd2;
              r_eff         <= code;
              seq_reset_all <= 1'b1;
              wait_cnt      <= '0;
              dst           <= D_RST;
            end else begin
              d_lane <= d_lane + 1'b1;
              dst    <= D_RD;
            end
          end else begin
            ent <= ent + 1'b1;
            dst <= D_RD;
          end
        end else if (&drp_timer) begin
          r_failed <= 1'b1;
          r_why    <= 2'd1;
          dst      <= D_FIN;
        end
        D_RST: begin  // reset_all for 64 dclk, after the selects moved
          wait_cnt <= wait_cnt + 1'b1;
          if (wait_cnt[5:0] == 6'd63) begin
            seq_reset_all <= 1'b0;
            wait_cnt      <= '0;
            dst           <= D_DONE;
          end
        end
        D_DONE: begin  // done seen past the reset's own echo
          wait_cnt <= wait_cnt + 1'b1;
          if (dn_s == 2'b11 && wait_cnt > 64) dst <= D_FIN;
          else if (&wait_cnt) begin
            r_failed <= 1'b1;
            r_why    <= 2'd3;
            dst      <= D_FIN;
          end
        end
        default: begin  // D_FIN
          rack_tgl <= ~rack_tgl;
          dst      <= D_IDLE;
        end
      endcase
    end
  end

  // ---- register file ---------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tx_prbssel  <= 4'd5;
      rx_prbssel  <= 4'd5;
      loopback    <= 3'd0;
      txpol       <= 4'h0;
      rxpol       <= 4'h0;
      rxlpmen     <= 4'h0;
      txdiff      <= {4{5'h18}};
      txpost      <= '0;
      txpre       <= '0;
      rst_pulse   <= '0;
      rst_lvl     <= '0;
      rst_cnt     <= '0;
      por_cnt     <= '0;
      por_done    <= 1'b0;
      ferr_tgl    <= '0;
      cntrst_tgl  <= 1'b0;
      ack         <= 1'b0;
      rdata       <= '0;
      drp_busy    <= 1'b0;
      drp_done    <= 1'b0;
      drp_to      <= 1'b0;
      drp_wd      <= '0;
      drp_rd      <= '0;
      dreq_tgl    <= 1'b0;
      dreq_we     <= 1'b0;
      dreq_lane   <= '0;
      dreq_addr   <= '0;
      rreq_tgl    <= 1'b0;
      rreq_code   <= 2'd2;
      rate_busy   <= 1'b0;
      rate_failed <= 1'b0;
      rate_why    <= '0;
      rate_eff    <= MULTI_RATE ? 2'd2 : 2'd3;
      dk_m        <= 1'b0;
      dk_s        <= 1'b0;
      dk_d        <= 1'b0;
      rk_m        <= 1'b0;
      rk_s        <= 1'b0;
      rk_d        <= 1'b0;
    end else begin
      ack       <= 1'b0;
      rst_pulse <= '0;

      // Reset requests are one clk long; hold them 16 clk so the core's
      // controller, which samples them with dclk, cannot miss one.
      if (rst_pulse != 0) begin
        rst_lvl <= rst_lvl | rst_pulse;
        rst_cnt <= 4'hF;
      end else if (rst_cnt != 0) rst_cnt <= rst_cnt - 1'b1;
      else rst_lvl <= '0;

      // dclk's answers: a toggle each; the data beside it is already stable.
      dk_m <= dack_tgl;
      dk_s <= dk_m;
      dk_d <= dk_s;
      rk_m <= rack_tgl;
      rk_s <= rk_m;
      rk_d <= rk_s;
      if (dk_s ^ dk_d) begin
        drp_busy <= 1'b0;
        drp_done <= 1'b1;
        drp_rd   <= d_rd;
        drp_to   <= d_to;
      end
      if (rk_s ^ rk_d) begin
        rate_busy   <= 1'b0;
        rate_failed <= r_failed;
        rate_why    <= r_why;
        rate_eff    <= r_eff;
      end

      // One reset_all once the board has settled: the reference oscillator
      // and the rails are up long before configuration completes, but the
      // core's own controller is what sequences QPLL lock -> CDR -> buffers.
      if (!por_done) begin
        por_cnt <= por_cnt + 1'b1;
        if (&por_cnt) begin
          por_done     <= 1'b1;
          rst_pulse[0] <= 1'b1;
        end
      end

      if (req) begin
        ack <= 1'b1;
        if (we) begin
          case (addr)
            14'h000: rst_pulse <= wdata[4:0];
            14'h008: begin
              tx_prbssel <= wdata[3:0];
              rx_prbssel <= wdata[7:4];
            end
            14'h00C: loopback <= wdata[2:0];
            14'h010: begin
              txpol <= wdata[3:0];
              rxpol <= wdata[7:4];
            end
            14'h014: ferr_tgl <= ferr_tgl ^ wdata[3:0];
            14'h018: cntrst_tgl <= ~cntrst_tgl;
            14'h01C: rxlpmen <= wdata[3:0];
            14'h020: txdiff <= wdata[19:0];
            14'h024: txpost <= wdata[19:0];
            14'h028: txpre <= wdata[19:0];
            14'h038:
            if (!MULTI_RATE || wdata[1:0] == 2'd3 || rate_busy || drp_busy) begin
              rate_failed <= 1'b1;
              rate_why    <= 2'd0;
            end else begin
              rreq_code   <= wdata[1:0];
              rreq_tgl    <= ~rreq_tgl;
              rate_busy   <= 1'b1;
              rate_failed <= 1'b0;
            end
            14'h100:
            if (!drp_busy && !rate_busy) begin
              dreq_lane <= wdata[13:12];
              dreq_addr <= wdata[9:0];
              dreq_we   <= wdata[16];
              dreq_tgl  <= ~dreq_tgl;
              drp_busy  <= 1'b1;
              drp_done  <= 1'b0;
              drp_to    <= 1'b0;
            end
            14'h104: if (!drp_busy) drp_wd <= wdata[15:0];
            default: ;
          endcase
        end else begin
          case (addr)
            14'h004: rdata <= {4'h0, st_s};
            14'h008: rdata <= {24'h0, rx_prbssel, tx_prbssel};
            14'h00C: rdata <= {29'h0, loopback};
            14'h010: rdata <= {24'h0, rxpol, txpol};
            14'h01C: rdata <= {28'h0, rxlpmen};
            14'h020: rdata <= {12'h0, txdiff};
            14'h024: rdata <= {12'h0, txpost};
            14'h028: rdata <= {12'h0, txpre};
            14'h02C:
            rdata <= !MULTI_RATE ? RATE_KBPS : rate_eff == 2'd0 ? 32'd3_125_000 :
                             rate_eff == 2'd1 ? 32'd6_250_000 : 32'd10_312_500;
            14'h030: rdata <= USER_W;
            14'h034: rdata <= {31'h0, RX_DC};
            14'h038: rdata <= {30'h0, rreq_code};
            14'h03C:
            rdata <= {23'h0, MULTI_RATE, l1_s, l0_s, rate_eff, rate_why, rate_failed, rate_busy};
            14'h040, 14'h050, 14'h060, 14'h070: rdata <= c_err[addr[5:4]];
            14'h044, 14'h054, 14'h064, 14'h074: rdata <= c_lock[addr[5:4]][31:0];
            14'h048, 14'h058, 14'h068, 14'h078: rdata <= c_lock[addr[5:4]][63:32];
            14'h04C, 14'h05C, 14'h06C, 14'h07C: rdata <= c_lost[addr[5:4]];
            14'h104: rdata <= {16'h0, drp_wd};
            14'h108: rdata <= {drp_done, drp_to, 14'h0, drp_rd};
            default: rdata <= 32'h0;
          endcase
        end
      end
    end
  end

endmodule

`default_nettype wire
