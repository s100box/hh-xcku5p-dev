// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
// ku5p_qsfp against the behavioral qsfp_gty model: the power-up reset brings
// the core up, PRBS-31 locks over the "cable", an error injected on one lane
// is counted on that lane only, CNTRST clears, polarity mismatch loses lock,
// near-end loopback keeps lock with the cable pulled, and the DRP reads,
// writes and times out. The 16 KB window decodes all 14 address bits: its
// upper 12 KB reads 0 and ignores writes rather than aliasing the registers.
//
// A multi-rate instance (dut_mr) changes line rate: to 3.125, 6.25 and back
// to 10.3125 Gb/s. Each change must reset QPLL1 and wait for its lock (for
// the lower rates), rewrite exactly the rate table's fields on every lane
// and leave every other DRP bit alone, select the PLL, and pulse reset_all
// once, after the last DRP write; back at 10.3125 every DRP word must equal
// its power-up value.
// A QPLL1 that never locks, a DRP lane that never answers, a bad rate code
// and a fixed-rate build each fail the request and say why.
//
// Each lane's receive side runs on that lane's own recovered clock: its
// counters advance at its own rate (the model's lanes 1-3 run within 0.8 %
// of lane 0), and with lane 0's recovered clock stopped -- no leg plugged in
// there -- lanes 1-3 still lock, count and see an injected error.
`timescale 1ns / 1ps
`default_nettype none

module ku5p_qsfp_tb;
  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;
  logic dclk = 0;  // the DRP and free-running clock, 25 MHz
  always #20 dclk = ~dclk;
  logic refclk = 0;  // X2, 156.25 MHz
  always #3.2 refclk = ~refclk;

  logic req = 0, we = 0, ack;
  logic [13:0] addr = 0;
  logic [31:0] wdata = 0, rdata;
  logic [3:0] txp, txn;
  logic txu, all_locked;
  logic [3:0] rxu;
  int fails = 0;

  ku5p_qsfp #(
      .POR_BITS(8)
  ) dut (
      .clk,
      .dclk,
      .rst_n,
      .req,
      .we,
      .addr,
      .wdata,
      .ack,
      .rdata,
      .gtrefclk  (refclk),
      .gt_rxp    (4'h0),
      .gt_rxn    (4'hF),
      .gt_txp    (txp),
      .gt_txn    (txn),
      .tx_usrclk2(txu),
      .rx_usrclk2(rxu),
      .all_locked
  );

  // A second instance built for DC coupling, answering the same bus cycles:
  // only its COUPLING register differs.
  logic ack_dc;
  logic [31:0] rdata_dc;
  logic [3:0] txp_dc, txn_dc;
  logic txu_dc, locked_dc;
  logic [3:0] rxu_dc;
  ku5p_qsfp #(
      .POR_BITS(8),
      .RX_DC   (1'b1)
  ) dut_dc (
      .clk,
      .dclk,
      .rst_n,
      .req,
      .we,
      .addr,
      .wdata,
      .ack       (ack_dc),
      .rdata     (rdata_dc),
      .gtrefclk  (refclk),
      .gt_rxp    (4'h0),
      .gt_rxn    (4'hF),
      .gt_txp    (txp_dc),
      .gt_txn    (txn_dc),
      .tx_usrclk2(txu_dc),
      .rx_usrclk2(rxu_dc),
      .all_locked(locked_dc)
  );

  // The multi-rate instance, also on the same bus cycles, with short timeouts.
  logic ack_mr;
  logic [31:0] rdata_mr;
  logic [3:0] txp_mr, txn_mr;
  logic txu_mr, locked_mr;
  logic [3:0] rxu_mr;
  ku5p_qsfp #(
      .POR_BITS      (8),
      .MULTI_RATE    (1'b1),
      .RATE_KBPS     (10_312_500),
      .LOCK_WAIT_LOG2(12),
      .DONE_WAIT_LOG2(14)
  ) dut_mr (
      .clk,
      .dclk,
      .rst_n,
      .req,
      .we,
      .addr,
      .wdata,
      .ack       (ack_mr),
      .rdata     (rdata_mr),
      .gtrefclk  (refclk),
      .gt_rxp    (4'h0),
      .gt_rxn    (4'hF),
      .gt_txp    (txp_mr),
      .gt_txn    (txn_mr),
      .tx_usrclk2(txu_mr),
      .rx_usrclk2(rxu_mr),
      .all_locked(locked_mr)
  );

  // The rate table, written out here independently of the RTL's:
  // {address, mask, value} of field f at rate code r (0 = 3.125, 1 = 6.25,
  // 2 = 10.3125 Gb/s).
  localparam int NF = 14;
  function automatic logic [41:0] rate_field(input int r, input int f);
    logic [15:0] v;
    case (f)
      0, 1, 2: v = r == 2 ? 16'h0269 : r == 1 ? 16'h0259 : 16'h0249;
      3:       v = r == 2 ? 16'hFB1C : 16'hF81C;
      4:       v = r == 2 ? 16'h3500 : 16'h1000;
      5:       v = r == 2 ? 16'h1000 : 16'h1800;  // PCIE_PLL_SEL_MODE_GEN3 [12:11]
      6:       v = r == 2 ? 16'h0003 : 16'h0004;
      7:       v = r == 2 ? 16'h0004 : 16'h0000;
      8:       v = r == 2 ? 16'h0000 : r == 1 ? 16'h0001 : 16'h0002;
      9:       v = r == 2 ? 16'h0000 : r == 1 ? 16'h0100 : 16'h0200;
      10:      v = r == 0 ? 16'h000F : 16'h000E;
      11:      v = r == 2 ? 16'h0323 : 16'h0723;
      12:      v = r == 2 ? 16'h0300 : 16'h0100;
      default: v = r == 2 ? 16'h0400 : 16'h0000;  // PCIE_PLL_SEL_MODE_GEN12 [10:9]
    endcase
    case (f)
      0: rate_field = {10'h010, 16'hFFFF, v};
      1: rate_field = {10'h0A4, 16'hFFFF, v};
      2: rate_field = {10'h135, 16'h03FF, v};
      3: rate_field = {10'h092, 16'hFFFF, v};
      4: rate_field = {10'h0C3, 16'hFFFF, v};
      5: rate_field = {10'h0AD, 16'h1800, v};
      6: rate_field = {10'h0DD, 16'h0007, v};
      7: rate_field = {10'h066, 16'h000C, v};
      8: rate_field = {10'h063, 16'h0007, v};
      9: rate_field = {10'h07C, 16'h0700, v};
      10: rate_field = {10'h06F, 16'hFFFF, v};
      11: rate_field = {10'h08F, 16'hFFFF, v};
      12: rate_field = {10'h0A7, 16'hFFFF, v};
      default: rate_field = {10'h0AD, 16'h0600, v};
    endcase
  endfunction

  // dut_mr's DRP space before the first rate change (after the DRP tests,
  // whose bus writes reach it too)
  logic [15:0] drp0[4][1024];
  task automatic snapshot;
    for (int n = 0; n < 4; n++)
      for (int a = 0; a < 1024; a++) drp0[n][a] = dut_mr.u_gty.drpmem[n][a];
  endtask

  // Every rate-table field on every lane holds rate r's value, and every
  // other DRP bit its power-up value.
  task automatic check_drp(input int r, input string tag);
    logic [15:0] want[1024];
    int bad;
    bad = 0;
    for (int n = 0; n < 4; n++) begin
      for (int a = 0; a < 1024; a++) want[a] = drp0[n][a];
      for (int f = 0; f < NF; f++) begin
        logic [41:0] fv;
        fv              = rate_field(r, f);
        want[fv[41:32]] = (want[fv[41:32]] & ~fv[31:16]) | fv[15:0];
      end
      for (int a = 0; a < 1024; a++)
      if (dut_mr.u_gty.drpmem[n][a] !== want[a]) begin
        if (bad < 4)
          $display(
              "ku5p_qsfp_tb: FAIL %s: lane %0d DRP %h = %h, expected %h",
              tag,
              n,
              a,
              dut_mr.u_gty.drpmem[n][a],
              want[a]
          );
        bad++;
      end
    end
    if (bad) fails++;
  endtask

  // Request rate code r on dut_mr and wait for RATE_STAT.busy to clear.
  task automatic set_rate(input logic [31:0] r, output logic [31:0] st);
    logic [31:0] q;
    int n;
    wr(12'h038, r);
    n = 0;
    do begin
      repeat (100) @(posedge clk);
      rd(12'h03C, q);
      st = rdata_mr;
      n++;
    end while (st[0] && n < 2000);
  endtask

  task automatic bus(input logic w, input logic [13:0] a, input logic [31:0] d,
                     output logic [31:0] q);
    @(posedge clk);
    req   <= 1;
    we    <= w;
    addr  <= a;
    wdata <= d;
    @(posedge clk);
    req <= 0;
    while (!ack) @(posedge clk);
    q = rdata;
  endtask
  task automatic wr(input logic [13:0] a, input logic [31:0] d);
    logic [31:0] q;
    bus(1, a, d, q);
  endtask
  task automatic rd(input logic [13:0] a, output logic [31:0] q);
    bus(0, a, 0, q);
  endtask
  task automatic check(input string what, input logic [31:0] got, input logic [31:0] exp);
    if (got !== exp) begin
      $display("ku5p_qsfp_tb: FAIL %s: got %h expected %h", what, got, exp);
      fails++;
    end
  endtask
  // counters are snapshots; give one a few round trips to land
  task automatic settle;
    repeat (200) @(posedge clk);
  endtask

  // wait for the DRP transaction started last to finish
  task automatic drp_wait(output logic [31:0] q);
    int n;
    n = 0;
    do begin
      repeat (10) @(posedge clk);
      rd(12'h108, q);
      n++;
    end while (!q[31] && n < 10000);
  endtask

  logic [31:0] q, st;
  initial begin
    repeat (10) @(posedge clk);
    rst_n = 1;
    // power-up reset_all fires after 2^8 clocks; the model finishes 200
    // freerun clocks (8 us) later
    repeat (1500) @(posedge clk);
    rd(12'h004, q);
    check("status done bits", q[4:0], 5'b11111);
    check("prbs locked", q[19:16], 4'hF);
    check("all_locked", {31'b0, all_locked}, 1);
    rd(12'h008, q);
    check("reset PRBS-31", q, 32'h55);
    rd(12'h02C, q);
    check("rate", q, 25_781_250);
    rd(12'h030, q);
    check("user width", q, 128);
    rd(12'h034, q);
    check("coupling (AC build)", q, 0);
    check("coupling (DC build)", rdata_dc, 1);
    rd(12'h020, q);
    check("txdiff reset", q, {4{5'h18}});

    wr(12'h018, 1);
    settle();
    for (int n = 0; n < 4; n++) begin
      rd(12'h040 + 16 * n, q);
      check($sformatf("lane %0d errcyc after clear", n), q, 0);
      // the checker restart a clear causes is not a lost lock
      rd(12'h04C + 16 * n, q);
      check($sformatf("lane %0d lost-lock after clear", n), q, 0);
    end
    // inject two errors on lane 2 only
    wr(12'h014, 32'h4);
    repeat (50) @(posedge clk);
    wr(12'h014, 32'h4);
    settle();
    for (int n = 0; n < 4; n++) begin
      rd(12'h040 + 16 * n, q);
      check($sformatf("lane %0d errcyc after inject", n), q, (n == 2) ? 2 : 0);
    end
    rd(12'h044 + 16 * 2, q);
    if (q == 0) begin
      $display("ku5p_qsfp_tb: FAIL lane 2 lock cycles did not count");
      fails++;
    end
    // above 0x1000 nothing is decoded: no alias of lane 2's counter or of LOOPBACK
    for (int k = 1; k < 4; k++) begin
      rd(14'h060 + 14'h1000 * k, q);
      check($sformatf("%h reads 0", 14'h060 + 14'h1000 * k), q, 0);
    end
    wr(14'h100C, 2);
    rd(12'h00C, q);
    check("write at 0x100C leaves LOOPBACK", q, 0);
    wr(12'h018, 1);
    settle();
    rd(12'h060, q);
    check("lane 2 errcyc cleared", q, 0);

    // rx polarity flipped on lane 1: lock lost and counted -- after the
    // ~20 us in which a counter clear's own checker restart is not counted
    repeat (5000) @(posedge clk);
    wr(12'h010, 32'h20);
    settle();
    rd(12'h004, q);
    check("lane 1 unlocked", q[19:16], 4'b1101);
    rd(12'h05C, q);
    check("lane 1 lost-lock count", q, 1);
    wr(12'h010, 32'h00);
    settle();

    // pull the cable: no lock; near-end PMA loopback restores it
    ku5p_qsfp_tb.dut.u_gty.cable = 1'b0;
    settle();
    rd(12'h004, q);
    check("no lock without the cable", q[19:16], 4'h0);
    wr(12'h00C, 2);
    settle();
    rd(12'h004, q);
    check("lock in PMA loopback", q[19:16], 4'hF);
    ku5p_qsfp_tb.dut.u_gty.cable = 1'b1;
    wr(12'h00C, 0);

    // DRP: write then read lane 1 address 0x25E; lane 3 never answers
    wr(12'h104, 32'hBEEF);
    wr(12'h100, (1 << 16) | (1 << 12) | 12'h25E);
    drp_wait(q);
    check("drp write done", q[31:30], 2'b10);
    wr(12'h100, (1 << 12) | 12'h25E);
    drp_wait(q);
    check("drp read back", q, 32'h8000_BEEF);
    wr(12'h100, (0 << 12) | 12'h012);
    drp_wait(q);
    check("drp lane 0 preset", q, {16'h8000, 16'h0012 ^ 16'hA5C3});
    dut.u_gty.dead_lane = 3'd3;
    wr(12'h100, (3 << 12) | 12'h012);
    drp_wait(q);
    check("drp dead lane times out", q[31:30], 2'b11);
    dut.u_gty.dead_lane = 3'd4;

    // ---- line rate ---------------------------------------------------------
    rd(12'h02C, q);
    check("fixed build: rate", q, 25_781_250);
    rd(12'h03C, q);
    check("fixed build: RATE_STAT", q & 32'h13F, 32'h030);
    rd(12'h02C, q);
    check("multi-rate: power-up rate", rdata_mr, 10_312_500);
    rd(12'h03C, q);
    check("multi-rate: power-up RATE_STAT", rdata_mr & 32'h1FF, 32'h1E0);
    snapshot();
    check_drp(2, "power-up");
    for (int r = 0; r < 3; r++) begin
      int q1r, ra;
      realtime t0;
      q1r = dut_mr.u_gty.q1_resets;
      ra  = dut_mr.u_gty.resets_all;
      t0  = $realtime;
      set_rate(r, st);
      check($sformatf("rate %0d: RATE_STAT", r), st & 32'h13F, 32'h100 | r << 4);
      rd(12'h02C, q);
      check($sformatf("rate %0d: RATE", r), rdata_mr,
            r == 0 ? 3_125_000 : r == 1 ? 6_250_000 : 10_312_500);
      check_drp(r, $sformatf("rate %0d", r));
      check($sformatf("rate %0d: PLL selects", r), {
            dut_mr.u_gty.txpllclksel_in,
            dut_mr.u_gty.rxpllclksel_in,
            dut_mr.u_gty.txsysclksel_in,
            dut_mr.u_gty.rxsysclksel_in
            },
            r == 2 ? {{4{2'b11}}, {4{2'b11}}, {4{2'b10}}, {4{2'b10}}}
                   : {{4{2'b10}}, {4{2'b10}}, {4{2'b11}}, {4{2'b11}}});
      check($sformatf("rate %0d: QPLL1 resets", r), dut_mr.u_gty.q1_resets - q1r, r == 2 ? 0 : 1);
      check($sformatf("rate %0d: one reset_all", r), dut_mr.u_gty.resets_all - ra, 1);
      if (!(dut_mr.u_gty.t_last_reset_all > dut_mr.u_gty.t_last_drp_wr &&
            dut_mr.u_gty.t_last_drp_wr > t0)) begin
        $display("ku5p_qsfp_tb: FAIL rate %0d: reset_all did not follow the DRP writes", r);
        fails++;
      end
      rd(12'h004, q);
      check($sformatf("rate %0d: core back up", r), rdata_mr[1:0], 2'b11);
    end
    // back at 10.3125, every DRP word is its power-up value again
    begin
      int bad;
      bad = 0;
      for (int n = 0; n < 4; n++)
      for (int a = 0; a < 1024; a++) if (dut_mr.u_gty.drpmem[n][a] !== drp0[n][a]) bad++;
      check("restore: DRP words changed", bad, 0);
    end

    // failures: each leaves the rate in effect and says why
    dut_mr.u_gty.q1_dead = 1'b1;
    set_rate(0, st);
    check("QPLL1 never locks: RATE_STAT", st & 32'h13F, 32'h100 | 2 << 4 | 2 << 2 | 2);
    dut_mr.u_gty.q1_dead = 1'b0;
    repeat (200) @(posedge dclk);
    dut_mr.u_gty.dead_lane = 3'd2;
    set_rate(1, st);
    check("dead DRP lane: failed, DRP timeout", st[3:0], 4'b0110);
    dut_mr.u_gty.dead_lane = 3'd4;
    set_rate(3, st);
    check("rate code 3 refused", st[3:0], 4'b0010);
    rd(12'h03C, q);
    check("fixed build refuses too", q & 32'h3F, 32'h032);
    set_rate(2, st);
    check("recovers at 10.3125", st & 32'h13F, 32'h100 | 2 << 4);
    check_drp(2, "recovered");

    // ---- per-lane receive clocks ---------------------------------------------
    // The model's recovered clocks give RXUSRCLK2 periods of 5.00, 5.04, 4.96
    // and 5.02 ns on lanes 0-3; each lane's LOCKCYC must follow its own.
    begin
      logic [31:0] lk[4];
      real per[4];
      per[0] = 5.00;
      per[1] = 5.04;
      per[2] = 4.96;
      per[3] = 5.02;
      wr(12'h018, 1);
      settle();
      repeat (20000) @(posedge clk);
      for (int n = 0; n < 4; n++) begin
        rd(12'h044 + 16 * n, q);
        lk[n] = q;
      end
      for (int n = 1; n < 4; n++) begin
        real r;
        r = (lk[n] * per[n]) / (lk[0] * per[0]);
        if (r < 0.998 || r > 1.002) begin
          $display("ku5p_qsfp_tb: FAIL lane %0d counts at its own clock: ", n,
                   "%0d cycles vs lane 0's %0d (ratio %f)", lk[n], lk[0], r);
          fails++;
        end
      end
    end

    // Lane 0 with nothing plugged in: its recovered clock stops. The other
    // lanes must not care.
    dut.u_gty.rx_dead[0] = 1'b1;
    settle();
    wr(12'h018, 1);
    settle();
    begin
      logic [31:0] a[4], b[4];
      for (int n = 1; n < 4; n++) begin
        rd(12'h044 + 16 * n, q);
        a[n] = q;
      end
      repeat (5000) @(posedge clk);
      for (int n = 1; n < 4; n++) begin
        rd(12'h044 + 16 * n, q);
        b[n] = q;
        if (b[n] - a[n] < 4000) begin
          $display(
              "ku5p_qsfp_tb: FAIL lane %0d stopped counting with lane 0's clock dead (%0d -> %0d)",
              n, a[n], b[n]);
          fails++;
        end
      end
      rd(12'h004, q);
      check("lanes 1-3 still locked with lane 0 dead", q[19:17], 3'b111);
      wr(12'h014, 32'h4);
      settle();
      rd(12'h060, q);
      check("an error injected on lane 2 is still counted", q, 1);
    end
    dut.u_gty.rx_dead[0] = 1'b0;

    if (fails == 0) $display("ku5p_qsfp_tb: PASS");
    else $display("ku5p_qsfp_tb: FAIL (%0d check(s))", fails);
    $finish;
  end
endmodule

`default_nettype wire
