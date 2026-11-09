// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_ddr4_tb -- ku5p_ddr4 against mig_ui_bfm, through the register bus.
//
// clk is 100 MHz and ui_clk an unrelated ~202 MHz, so every register access
// really crosses ku5p_bus_cdc. The checks:
//   * before calibration: STATUS.CALIB = 0, START and a single-word read are
//     refused (REFUSED flags set, nothing reaches the UI);
//   * single-word: a write lands in exactly one lane of the right beat (BFM
//     backdoor: the neighboring lanes keep their values, so app_wdf_mask
//     works), app_addr = (byte address >> 2) & ~7 (the BFM's last_addr),
//     reads return the addressed lane, AUTOINC streams across a beat boundary;
//   * BIST, every pattern: zero errors, the right beat counts, and what
//     landed in the BFM's memory is what the documented formula says for that
//     address (an independent model here, not the RTL's function);
//   * bandwidth counters: with no stalls a write run takes exactly one cycle
//     a beat and a read run one cycle a beat plus the latency, with many
//     reads outstanding; with 25% stalls the counts stay within bounds;
//   * a write-only run reads nothing and a read-only run writes nothing;
//   * faults: a poked lane gives exactly one error with the right address,
//     lane, expected and actual; a stuck DQ bit gives an error in every beat
//     it touches and shows in ERR_BITS; a dead address line (BFM alias_mask)
//     is caught, first error at the base with the aliased data as actual;
//   * ABORT ends a run cleanly and the next run passes; LEN = 0 ends at once;
//     single-word access during a run is refused;
//   * the BFM saw no protocol violation in the whole run (hold rules, BL8
//     alignment, write data and commands within one beat of each other).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_ddr4_tb;

  localparam int unsigned AW = 12;

  logic clk = 1'b0, ui_clk = 1'b0;
  logic rst_n = 1'b0, sys_rst = 1'b1;
  always #5 clk = ~clk;
  always #2.47 ui_clk = ~ui_clk;

  logic req = 1'b0, we = 1'b0;
  logic [AW-1:0] addr = '0;
  logic [  31:0] wdata = '0;
  wire           ack;
  wire  [  31:0] rdata;
  wire           calib_done;

  wire ui_clk_sync_rst, init_calib_complete;
  wire [27:0] app_addr;
  wire [ 2:0] app_cmd;
  wire app_en, app_rdy;
  wire [255:0] app_wdf_data, app_rd_data;
  wire [31:0] app_wdf_mask;
  wire app_wdf_wren, app_wdf_end, app_wdf_rdy;
  wire app_rd_data_end, app_rd_data_valid;

  ku5p_ddr4 #(
      .AW(AW)
  ) dut (
      .clk                (clk),
      .rst_n              (rst_n),
      .req                (req),
      .we                 (we),
      .addr               (addr),
      .wdata              (wdata),
      .ack                (ack),
      .rdata              (rdata),
      .calib_done         (calib_done),
      .ui_clk             (ui_clk),
      .ui_clk_sync_rst    (ui_clk_sync_rst),
      .init_calib_complete(init_calib_complete),
      .app_addr           (app_addr),
      .app_cmd            (app_cmd),
      .app_en             (app_en),
      .app_rdy            (app_rdy),
      .app_wdf_data       (app_wdf_data),
      .app_wdf_mask       (app_wdf_mask),
      .app_wdf_wren       (app_wdf_wren),
      .app_wdf_end        (app_wdf_end),
      .app_wdf_rdy        (app_wdf_rdy),
      .app_rd_data        (app_rd_data),
      .app_rd_data_end    (app_rd_data_end),
      .app_rd_data_valid  (app_rd_data_valid)
  );

  mig_ui_bfm #(
      .MEM_BEATS   (16384),
      .CALIB_CYCLES(400)
  ) bfm (
      .ui_clk             (ui_clk),
      .sys_rst            (sys_rst),
      .ui_clk_sync_rst    (ui_clk_sync_rst),
      .init_calib_complete(init_calib_complete),
      .app_addr           (app_addr),
      .app_cmd            (app_cmd),
      .app_en             (app_en),
      .app_rdy            (app_rdy),
      .app_wdf_data       (app_wdf_data),
      .app_wdf_mask       (app_wdf_mask),
      .app_wdf_wren       (app_wdf_wren),
      .app_wdf_end        (app_wdf_end),
      .app_wdf_rdy        (app_wdf_rdy),
      .app_rd_data        (app_rd_data),
      .app_rd_data_end    (app_rd_data_end),
      .app_rd_data_valid  (app_rd_data_valid)
  );

  // ---- register offsets --------------------------------------------------
  localparam logic [AW-1:0] STATUS = 'h000, INFO = 'h004, CTRL = 'h010, BASE = 'h014;
  localparam logic [AW-1:0] LEN = 'h018, SEED = 'h01C, BSTAT = 'h020, ERRS = 'h024;
  localparam logic [AW-1:0] EADDR = 'h028, EEXP = 'h02C, EACT = 'h030, ELANE = 'h034;
  localparam logic [AW-1:0] EBITS = 'h038, WRCYC = 'h03C, RDCYC = 'h040, WRBEATS = 'h044;
  localparam logic [AW-1:0] RDBEATS = 'h048, MAXOUT = 'h04C;
  localparam logic [AW-1:0] SWADDR = 'h080, SWDATA = 'h084, SWCTRL = 'h088;

  int errors = 0;
  task automatic check(input bit ok, input string what);
    if (!ok) begin
      errors++;
      $display("ku5p_ddr4_tb: FAIL %s", what);
    end
  endtask

  // ---- bus master (the contract in pl/board/SPEC.md) ---------------------
  task automatic bus(input bit w, input logic [AW-1:0] a, input logic [31:0] d,
                     output logic [31:0] q);
    int n;
    @(posedge clk);
    req   <= 1'b1;
    we    <= w;
    addr  <= a;
    wdata <= d;
    @(posedge clk);
    req <= 1'b0;
    n = 0;
    while (!ack) begin
      @(posedge clk);
      n++;
      if (n > 70000) begin
        $display("ku5p_ddr4_tb: FAIL bus access to 0x%03h never acknowledged", a);
        $finish;
      end
    end
    q = rdata;
  endtask
  task automatic wr(input logic [AW-1:0] a, input logic [31:0] d);
    logic [31:0] q;
    bus(1'b1, a, d, q);
  endtask
  task automatic rd(input logic [AW-1:0] a, output logic [31:0] q);
    bus(1'b0, a, 32'd0, q);
  endtask

  // ---- the documented patterns, independently -----------------------------
  function automatic logic [31:0] xs(input logic [31:0] x);
    logic [31:0] v;
    v = x ^ 32'h9E37_79B9;
    v = v ^ (v << 13);
    v = v ^ (v >> 17);
    v = v ^ (v << 5);
    return v;
  endfunction
  function automatic logic [31:0] expect_lane(input int pat, input logic [31:0] a,
                                              input logic [31:0] seed);
    int unsigned b, lane;
    b    = (a >> 5) & 255;
    lane = (a >> 2) & 7;
    case (pat)
      1: return ~a;
      2: return xs(a ^ seed);
      3: return (b / 32 == lane) ? (32'd1 << (b % 32)) : 32'd0;
      4: return (b / 32 == lane) ? ~(32'd1 << (b % 32)) : 32'hFFFF_FFFF;
      default: return a;
    endcase
  endfunction

  logic [31:0] v;

  task automatic run_bist(input logic [31:0] base, input logic [31:0] len, input int mode,
                          input int pat, input logic [31:0] seed);
    int n;
    wr(BASE, base);
    wr(LEN, len);
    wr(SEED, seed);
    wr(CTRL, 32'h1 | (32'(mode) << 4) | (32'(pat) << 8));
    n = 0;
    do begin
      rd(BSTAT, v);
      n++;
      if (n > 20000) begin
        $display("ku5p_ddr4_tb: FAIL BIST run never finished");
        $finish;
      end
    end while (v[0]);
    check(v[1], "BIST DONE after a run");
  endtask

  // Compare every seventh beat of the BFM's memory against the documented formula.
  task automatic check_mem(input logic [31:0] base, input int nbeats, input int pat,
                           input logic [31:0] seed, input string what);
    int bad = 0;
    for (int b = 0; b < nbeats; b += 7)
      for (int l = 0; l < 8; l++) begin
        logic [31:0] a;
        a = base + 32 * b + 4 * l;
        if (bfm.peek(a >> 5, l) !== expect_lane(pat, a, seed)) begin
          if (bad < 3)
            $display(
                "  %s: mem @0x%08h = 0x%08h, formula 0x%08h",
                what,
                a,
                bfm.peek(
                    a >> 5, l
                ),
                expect_lane(
                    pat, a, seed
                )
            );
          bad++;
        end
      end
    check(bad == 0, {what, ": memory holds the documented pattern"});
  endtask

  logic [31:0] wc, rc, wb, rb, mo, e0, e1, e2, e3, e4;

  initial begin
    #200000000;
    $display("ku5p_ddr4_tb: FAIL global timeout");
    $finish;
  end

  initial begin
    repeat (10) @(posedge clk);
    rst_n   <= 1'b1;
    sys_rst <= 1'b0;
    repeat (20) @(posedge clk);

    // ---- before calibration ------------------------------------------------
    rd(STATUS, v);
    check(v[0] == 1'b0, "STATUS.CALIB is 0 before calibration");
    wr(CTRL, 32'h1);
    rd(BSTAT, v);
    check(v[5] == 1'b1 && v[0] == 1'b0, "START before calibration is refused");
    rd(SWDATA, v);
    check(v == 32'd0, "single-word read before calibration returns 0");
    rd(SWCTRL, v);
    check(v[8] == 1'b1, "single-word read before calibration sets REFUSED");
    check(bfm.n_wr == 0 && bfm.n_rd == 0, "nothing reached the UI before calibration");

    do rd(STATUS, v); while (!v[0]);
    check(v[1] == 1'b1, "STATUS.UI_CLK_OK with ui_clk running");
    check(calib_done == 1'b1, "calib_done output follows");
    rd(INFO, v);
    check(v == 32'h0108_1C20, "INFO");
    wr(SWCTRL, 32'h100);  // clear REFUSED
    rd(SWCTRL, v);
    check(v[8] == 1'b0, "SW_CTRL.REFUSED clears on write 1");

    // ---- single word ---------------------------------------------------------
    for (int l = 0; l < 8; l++) bfm.poke(32'h1000 >> 5, l, 32'hA0A0_0000 + l);
    wr(SWADDR, 32'h1004);
    wr(SWDATA, 32'h1122_3344);
    check(bfm.last_addr == 28'h400 && bfm.last_cmd == 3'b000,
          "single-word write: app_addr = 0x1004 >> 2 & ~7, a write");
    for (int l = 0; l < 8; l++)
    check(bfm.peek(32'h1000 >> 5, l) == ((l == 1) ? 32'h1122_3344 : 32'hA0A0_0000 + l), $sformatf(
          "single-word write touched lane %0d correctly", l));
    rd(SWDATA, v);
    check(v == 32'h1122_3344, "single-word read back");
    check(bfm.last_cmd == 3'b001, "single-word read is a read command");
    wr(SWADDR, 32'h101C);
    rd(SWDATA, v);
    check(v == 32'hA0A0_0007, "single-word read of lane 7");
    wr(SWADDR, 32'h3FFF_FFFC);
    wr(SWDATA, 32'hCAFE_F00D);
    check(bfm.last_addr == 28'hFFF_FFF8, "top of 1 GB: app_addr 0xFFFFFF8");
    check(bfm.peek(32'h3FFF_FFFC >> 5, 7) == 32'hCAFE_F00D, "top of 1 GB lands in lane 7");
    rd(SWDATA, v);
    check(v == 32'hCAFE_F00D, "top of 1 GB reads back");

    wr(SWCTRL, 32'h1);  // AUTOINC
    wr(SWADDR, 32'h2010);
    for (int i = 0; i < 12; i++) wr(SWDATA, 32'h5A00_0000 + i);
    rd(SWADDR, v);
    check(v == 32'h2040, "AUTOINC advanced SW_ADDR by 4 per access");
    wr(SWADDR, 32'h2010);
    for (int i = 0; i < 12; i++) begin
      rd(SWDATA, v);
      check(v == 32'h5A00_0000 + i, $sformatf("AUTOINC read %0d", i));
    end
    check(bfm.peek(32'h2020 >> 5, 0) == 32'h5A00_0004, "AUTOINC crossed into the next beat");
    wr(SWCTRL, 32'h0);

    // ---- BIST, full rate: exact cycle counts --------------------------------
    bfm.stall_pct = 0;
    run_bist(32'h1_0000, 32'h1_0000, 0, 0, 0);  // 64 KB = 2048 beats
    rd(ERRS, v);
    check(v == 0, "ADDR W+R: zero errors");
    rd(WRBEATS, wb);
    rd(RDBEATS, rb);
    rd(WRCYC, wc);
    rd(RDCYC, rc);
    rd(MAXOUT, mo);
    $display("  full rate: %0d beats written in %0d cycles, read in %0d, %0d reads outstanding",
             wb, wc, rc, mo);
    check(wb == 2048 && rb == 2048, "ADDR W+R: 2048 beats each way");
    check(wc == 2048, "no stalls: one write beat a cycle");
    check(rc >= 2048 + 12 && rc <= 2048 + 60 + 4, "no stalls: one read beat a cycle plus latency");
    // The BFM counts a read returned at the edge that raises app_rd_data_valid,
    // a cycle before the DUT counts it, so the DUT's figure may be one higher.
    check(mo >= 12 && mo >= bfm.max_rd_out && mo <= bfm.max_rd_out + 1, $sformatf(
          "reads pipelined: %0d outstanding, BFM saw %0d", mo, bfm.max_rd_out));
    check_mem(32'h1_0000, 2048, 0, 0, "ADDR");

    // ---- every pattern, with stalls -------------------------------------------
    bfm.stall_pct = 25;
    for (int p = 0; p < 5; p++) begin
      logic [31:0] seed;
      seed = (p == 2) ? 32'hC0FF_EE11 : 32'h0;
      run_bist(32'h2_0000, 32'h4000, 0, p, seed);  // 512 beats
      rd(ERRS, v);
      check(v == 0, $sformatf("pattern %0d W+R: zero errors", p));
      rd(WRBEATS, wb);
      rd(RDBEATS, rb);
      rd(WRCYC, wc);
      rd(RDCYC, rc);
      $display("  pattern %0d, 25%% stalls: 512 beats written in %0d cycles, read in %0d", p, wc,
               rc);
      check(wb == 512 && rb == 512, $sformatf("pattern %0d: 512 beats each way", p));
      check(wc >= 512 && wc <= 512 * 4, $sformatf("pattern %0d: write cycles %0d plausible", p, wc
            ));
      check(rc >= 512 && rc <= 512 * 3 + 100, $sformatf(
            "pattern %0d: read cycles %0d plausible", p, rc));
      check_mem(32'h2_0000, 512, p, seed, $sformatf("pattern %0d", p));
    end

    // ---- a poked lane: exactly one error, reported exactly ------------------
    run_bist(32'h3_0000, 32'h2000, 1, 0, 0);  // write only, 256 beats
    rd(RDBEATS, rb);
    check(rb == 0, "write-only run reads nothing");
    bfm.poke((32'h3_0000 >> 5) + 100, 5, (32'h3_0000 + 100 * 32 + 20) ^ 32'h100);
    run_bist(32'h3_0000, 32'h2000, 2, 0, 0);  // read only
    rd(ERRS, e0);
    rd(EADDR, e1);
    rd(EEXP, e2);
    rd(EACT, e3);
    rd(ELANE, e4);
    rd(WRBEATS, wb);
    check(wb == 0, "read-only run writes nothing");
    check(e0 == 1, $sformatf("poked lane: one error (got %0d)", e0));
    check(e1 == 32'h3_0C94, $sformatf("poked lane: address 0x%08h", e1));
    check(e2 == 32'h3_0C94 && e3 == 32'h3_0D94, "poked lane: expected and actual");
    check(e4 == 32'h0000_2005, $sformatf("poked lane: lane 5, mask 0x20 (got 0x%08h)", e4));
    rd(EBITS, v);
    check(v == 32'h100, "poked lane: ERR_BITS");
    rd(BSTAT, v);
    check(v[2] && v[16], "BIST_STATUS.ERROR and FIRST_VALID");

    // ---- a stuck DQ bit: bit 77 = lane 2 bit 13 stuck at 1 ------------------
    bfm.stuck_en  = 1'b1;
    bfm.stuck_bit = 77;
    bfm.stuck_val = 1'b1;
    run_bist(32'h3_0000, 32'h2000, 2, 0, 0);
    bfm.stuck_en = 1'b0;
    rd(ERRS, e0);
    rd(EADDR, e1);
    rd(EEXP, e2);
    rd(EACT, e3);
    rd(ELANE, e4);
    rd(EBITS, v);
    check(e0 == 257, $sformatf("stuck bit: 256 beats + the poked lane = 257 errors (got %0d)", e0));
    check(e1 == 32'h3_0008 && e2 == 32'h3_0008 && e3 == 32'h3_2008, $sformatf(
          "stuck bit: first error 0x%08h exp 0x%08h act 0x%08h", e1, e2, e3));
    check(e4[2:0] == 3'd2, "stuck bit: lane 2");
    check(v == 32'h2100, $sformatf("stuck bit: ERR_BITS 0x%08h", v));

    // ---- a dead address line: beat-index bit 9 ignored ------------------------
    bfm.alias_mask = 25'(1 << 9);
    run_bist(32'h4_0000, 32'h8000, 0, 0, 0);  // 1024 beats, halves alias
    bfm.alias_mask = '0;
    rd(ERRS, e0);
    rd(EADDR, e1);
    rd(EEXP, e2);
    rd(EACT, e3);
    rd(EBITS, v);
    check(e0 == 4096, $sformatf("alias: every lane of the lower half wrong (got %0d)", e0));
    check(e1 == 32'h4_0000 && e2 == 32'h4_0000 && e3 == 32'h4_4000, $sformatf(
          "alias: first error 0x%08h exp 0x%08h act 0x%08h", e1, e2, e3));
    check(v == 32'h4000, "alias: ERR_BITS names the address bit");

    // ---- abort, and a clean run after it ---------------------------------------
    bfm.stall_pct = 90;
    wr(BASE, 32'h0);
    wr(LEN, 32'h4_0000);  // 8192 beats
    wr(CTRL, 32'h1);
    repeat (300) @(posedge clk);
    rd(SWDATA, v);
    check(v == 0, "single-word read during a run returns 0");
    rd(SWCTRL, v);
    check(v[8], "single-word read during a run is refused");
    wr(CTRL, 32'h2);
    do rd(BSTAT, v); while (v[0]);
    check(v[1] && v[3], "ABORT: DONE and ABORTED");
    rd(WRBEATS, wb);
    check(wb > 0 && wb < 8192, $sformatf("ABORT stopped the write phase (%0d beats)", wb));
    bfm.stall_pct = 25;
    run_bist(32'h5_0000, 32'h1000, 0, 2, 32'h1357_9BDF);
    rd(ERRS, v);
    rd(BSTAT, e0);
    check(v == 0 && !e0[3], "a run after ABORT passes and is not marked aborted");

    // ---- LEN = 0 --------------------------------------------------------------
    run_bist(32'h5_0000, 32'h0, 0, 0, 0);
    rd(WRBEATS, wb);
    rd(RDBEATS, rb);
    check(wb == 0 && rb == 0, "LEN 0 moves nothing");

    // ---- the whole run obeyed the UI contract --------------------------------
    check(bfm.proto_errors == 0, $sformatf("BFM protocol errors: %0d", bfm.proto_errors));

    if (errors == 0) $display("ku5p_ddr4_tb: PASS");
    else $display("ku5p_ddr4_tb: FAIL %0d check(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
