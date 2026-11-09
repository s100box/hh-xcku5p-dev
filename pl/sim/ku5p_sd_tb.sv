// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_sd_tb -- ku5p_sd, with its production clock divisors on a 100 MHz
// clk, against the bit-level card model of hh-sdcard (sd_card_unified, native
// 4-bit, SDHC; read from ../hh-sdcard) on a pulled-up socket, driven only
// through the register bus. Compiled with SIM_SPEEDUP, which shortens
// sd_sd4's power-up ramp and poll caps (not its clocks).
//
// The checks, in order:
//   * out of reset the card is untouched: no SD clock edge, CMD/DAT released,
//     STATUS.HELD; CONFIG shows the divisors; READ is refused (OP_REFUSED,
//     which clears on a write of 1); the buffer works with the engine held;
//   * NO CARD (the model held in power-on reset, so nothing answers): INIT
//     ends by itself with ERR, ERR_CODE 1 (command timeout), PRESENT = 0, and
//     CYCLES counted it; READ is then refused -- no hang;
//   * the init clock never exceeds 400 kHz, the data clock is 25 MHz;
//   * with the card: INIT succeeds; CID, CSD, OCR, RCA read back what the
//     model sent; a buffer read during a READ returns 0 and sets
//     BUF_REFUSED; the READ returns the block in the documented byte order;
//   * a WRITE while locked is refused: WR_REFUSED set, no SD clock edge,
//     the card's block unchanged; a wrong magic does not unlock; the magic
//     unlocks exactly one WRITE, which lands on the card; the next WRITE is
//     refused again; WR_REFUSED clears on a write of 1; the block reads back
//     through READ.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_sd_tb;

  localparam int unsigned AW = 12;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic por_n = 1'b0;  // the card model's power: 0 = no card
  always #5 clk = ~clk;

  logic req = 1'b0, we = 1'b0;
  logic [AW-1:0] addr = '0;
  logic [  31:0] wdata = '0;
  wire           ack;
  wire  [  31:0] rdata;

  wire sd_clk, sd_cmd_o, sd_cmd_oe;
  wire [3:0] sd_dat_o, sd_dat_oe;
  tri1       cmd_net;
  tri1 [3:0] dat_net;

  ku5p_sd #(
      .AW(AW)
  ) dut (
      .clk        (clk),
      .rst_n      (rst_n),
      .req        (req),
      .we         (we),
      .addr       (addr),
      .wdata      (wdata),
      .ack        (ack),
      .rdata      (rdata),
      .sd_clk_o   (sd_clk),
      .sd_cmd_o   (sd_cmd_o),
      .sd_cmd_oe_o(sd_cmd_oe),
      .sd_cmd_i   (cmd_net),
      .sd_dat_o   (sd_dat_o),
      .sd_dat_oe_o(sd_dat_oe),
      .sd_dat_i   (dat_net)
  );

  assign cmd_net = sd_cmd_oe ? sd_cmd_o : 1'bz;
  for (genvar g = 0; g < 4; g++) begin : g_pad
    assign dat_net[g] = sd_dat_oe[g] ? sd_dat_o[g] : 1'bz;
  end

  sd_card_unified #(
      .DATA_WIDTH   (4),
      .SDHC         (1),
      .STORAGE_BYTES(64 * 512)
  ) u_card (
      .sd_clk_i (sd_clk),
      .sd_cmd_io(cmd_net),
      .sd_dat_io(dat_net),
      .por_n_i  (por_n)
  );

  // ---- SD clock monitor ---------------------------------------------------
  // Per window: the shortest rise-to-rise, the shortest low and high phases,
  // and the rising edges with the first and last, for the average rate.
  // sd_sd4 parks the clock low between bursts and may do so one fabric cycle
  // after a rising edge, so a burst boundary can carry a 10-20 ns high pulse;
  // the init clock is therefore judged by its low phases and average rate,
  // not by its high phases or shortest period.
  int unsigned sd_edges = 0, win_edges = 0;
  realtime last_rise = 0, last_fall = 0, first_rise = 0, min_period = 1.0e9;
  realtime min_low = 1.0e9, min_high = 1.0e9;
  always @(posedge sd_clk) begin
    sd_edges++;
    win_edges++;
    if (first_rise == 0) first_rise = $realtime;
    if (last_rise > 0 && ($realtime - last_rise) < min_period) min_period = $realtime - last_rise;
    if (last_fall > 0 && ($realtime - last_fall) < min_low) min_low = $realtime - last_fall;
    last_rise = $realtime;
  end
  always @(negedge sd_clk) begin
    if (last_rise > 0 && ($realtime - last_rise) < min_high) min_high = $realtime - last_rise;
    last_fall = $realtime;
  end
  task automatic clk_window_reset();
    last_rise  = 0;
    last_fall  = 0;
    first_rise = 0;
    win_edges  = 0;
    min_period = 1.0e9;
    min_low    = 1.0e9;
    min_high   = 1.0e9;
  endtask
  function automatic real avg_period();
    return (win_edges > 1) ? (last_rise - first_rise) / (win_edges - 1) : 0.0;
  endfunction

  // ---- registers ------------------------------------------------------------
  localparam logic [AW-1:0] CTRL = 'h000, STATUS = 'h004, LBA = 'h008, UNLOCK = 'h00C;
  localparam logic [AW-1:0] CYCLES = 'h010, RCA = 'h014, OCR = 'h018, CID0 = 'h020;
  localparam logic [AW-1:0] CSD0 = 'h030, CONFIG = 'h040, BUF = 'h800;
  localparam logic [31:0] MAGIC = 32'h5344_5752;

  int errors = 0;
  task automatic check(input bit ok, input string what);
    if (!ok) begin
      errors++;
      $display("ku5p_sd_tb: FAIL %s", what);
    end
  endtask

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
      if (n > 100) begin
        $display("ku5p_sd_tb: FAIL bus access to 0x%03h never acknowledged", a);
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

  logic [31:0] v, st;

  // Poll STATUS until BUSY clears, within a bound (the no-hang check).
  task automatic wait_idle(input int max_cycles, input string what);
    int n;
    n = 0;
    do begin
      rd(STATUS, st);
      repeat (50) @(posedge clk);
      n += 55;
      if (n > max_cycles) begin
        $display("ku5p_sd_tb: FAIL %s still BUSY after %0d cycles", what, n);
        $finish;
      end
    end while (st[0]);
  endtask

  function automatic logic [7:0] pat_a(input int k);
    return 8'(k * 7 + 3);
  endfunction
  function automatic logic [7:0] pat_b(input int k);
    return 8'((k ^ 8'hA5) + (k >> 8));
  endfunction

  initial begin
    #500000000;
    $display("ku5p_sd_tb: FAIL global timeout");
    $finish;
  end

  initial begin
    int bad;
    int unsigned e0;
    for (int k = 0; k < 512; k++) begin
      u_card.storage[5*512+k] = pat_a(k);
      u_card.storage[6*512+k] = 8'hEE;
    end

    repeat (10) @(posedge clk);
    rst_n <= 1'b1;
    repeat (1000) @(posedge clk);

    // ---- held: the card is not touched ------------------------------------
    check(sd_edges == 0 && sd_clk == 1'b0, "no SD clock before INIT");
    check(sd_cmd_oe == 1'b0 && sd_dat_oe == 4'b0000, "CMD/DAT released before INIT");
    rd(STATUS, v);
    check(v[11] && !v[3] && !v[0], "STATUS: HELD, not PRESENT, not BUSY");
    rd(CONFIG, v);
    check(v == 32'h0000_017F, $sformatf("CONFIG 0x%08h", v));
    wr(LBA, 5);
    wr(CTRL, 32'h2);
    rd(STATUS, v);
    check(v[17] && !v[0], "READ before INIT is refused");
    wr(STATUS, 32'h2_0000);
    rd(STATUS, v);
    check(!v[17], "OP_REFUSED clears on write 1");
    wr(BUF + 'h1FC, 32'h4433_2211);
    rd(BUF + 'h1FC, v);
    check(v == 32'h4433_2211, "buffer word round trip with the engine held");

    // ---- no card ---------------------------------------------------------------
    clk_window_reset();
    wr(CTRL, 32'h1);
    wait_idle(3_000_000, "INIT with no card");
    rd(STATUS, v);
    $display("  no card: STATUS 0x%08h; init clock: %0d edges, ", v, win_edges,
             "average period %0.1f ns, min low %0.1f ns, min high %0.1f ns", avg_period(), min_low,
             min_high);
    check(v[2] && !v[1] && !v[3], "no card: ERR, not DONE, not PRESENT");
    check(v[7:4] == 4'd1, $sformatf("no card: ERR_CODE 1 (got %0d)", v[7:4]));
    check(v[13:12] == 2'd1 && !v[11], "no card: LAST_OP INIT, no longer HELD");
    check(avg_period() >= 2500.0 && min_low >= 1279.0, "init clock <= 400 kHz");
    rd(CYCLES, v);
    check(v > 0, "CYCLES counted the INIT");
    wr(CTRL, 32'h2);
    rd(STATUS, v);
    check(v[17] && !v[0], "no card: READ refused");
    wr(STATUS, 32'h2_0000);

    // ---- the card -------------------------------------------------------------
    por_n <= 1'b1;
    repeat (20) @(posedge clk);
    clk_window_reset();
    wr(CTRL, 32'h1);
    wait_idle(5_000_000, "INIT");
    rd(STATUS, v);
    $display("  card: STATUS 0x%08h; init clock: %0d edges, ", v, win_edges,
             "average period %0.1f ns, min low %0.1f ns, min high %0.1f ns", avg_period(), min_low,
             min_high);
    check(v[1] && !v[2] && v[3] && v[8] && v[7:4] == 4'd0, "INIT: DONE, PRESENT, SDHC, ERR_CODE 0");
    check(avg_period() >= 2500.0 && min_low >= 1279.0, "init clock <= 400 kHz with a card");
    rd(CID0 + 'hC, v);
    check(v == 32'h1553_444D, $sformatf("CID3 0x%08h", v));
    rd(CID0 + 'h8, v);
    check(v == 32'h4F44_454C, $sformatf("CID2 0x%08h", v));
    rd(CID0 + 'h4, v);
    check(v == 32'h1012_3456, $sformatf("CID1 0x%08h", v));
    rd(CID0, v);
    check(v == 32'h7800_F200, $sformatf("CID0 0x%08h", v));
    rd(CSD0 + 'hC, v);
    check(v == 32'h400E_0032, $sformatf("CSD3 0x%08h", v));
    rd(CSD0 + 'h8, v);
    check(v == 32'h5B59_0000, $sformatf("CSD2 0x%08h", v));
    rd(CSD0 + 'h4, v);
    check(v == 32'h3B37_7F80, $sformatf("CSD1 0x%08h", v));
    rd(CSD0, v);
    check(v == 32'h0A40_0067, $sformatf("CSD0 0x%08h", v));  // CSD CRC7 + end bit
    rd(OCR, v);
    check(v == 32'hC0FF_8000, $sformatf("OCR 0x%08h", v));
    rd(RCA, v);
    check(v == 32'h0000_0001, $sformatf("RCA 0x%08h", v));

    // ---- READ -------------------------------------------------------------------
    clk_window_reset();
    wr(LBA, 5);
    wr(CTRL, 32'h2);
    rd(BUF, v);
    check(v == 32'd0, "buffer read while BUSY returns 0");
    rd(STATUS, v);
    check(v[18], "buffer read while BUSY is refused");
    wait_idle(200_000, "READ");
    rd(STATUS, v);
    check(v[1] && !v[2] && v[13:12] == 2'd2, "READ: DONE, LAST_OP READ");
    $display("  READ: data clock min period %0.1f ns, min low %0.1f ns, min high %0.1f ns",
             min_period, min_low, min_high);
    check(min_period > 39.9 && min_period < 40.1, "data clock 25 MHz");
    rd(CYCLES, v);
    $display("  READ took %0d cycles", v);
    check(v > 4 * 1024 && v < 20000, "READ CYCLES plausible (1024 nibble clocks at 25 MHz)");
    bad = 0;
    for (int w = 0; w < 128; w++) begin
      rd(BUF + 12'(4 * w), v);
      if (v !== {pat_a(4 * w + 3), pat_a(4 * w + 2), pat_a(4 * w + 1), pat_a(4 * w)}) bad++;
    end
    check(bad == 0, $sformatf("READ: buffer holds block 5, little-endian words (%0d bad)", bad));

    // ---- WRITE while locked -----------------------------------------------------
    for (int w = 0; w < 128; w++)
    wr(BUF + 12'(4 * w), {pat_b(4 * w + 3), pat_b(4 * w + 2), pat_b(4 * w + 1), pat_b(4 * w)});
    wr(STATUS, 32'h7_0000);
    wr(LBA, 6);
    e0 = sd_edges;
    wr(CTRL, 32'h4);
    repeat (2000) @(posedge clk);
    rd(STATUS, v);
    check(v[16] && !v[0] && v[13:12] == 2'd2, "locked WRITE: WR_REFUSED, never started");
    check(sd_edges == e0, "locked WRITE: no SD clock edge");
    wr(UNLOCK, 32'h5344_5753);
    rd(UNLOCK, v);
    check(v == 0, "a wrong magic does not unlock");
    wr(CTRL, 32'h4);
    check(sd_edges == e0, "wrong magic WRITE: no SD clock edge");
    bad = 0;
    for (int k = 0; k < 512; k++) if (u_card.storage[6*512+k] !== 8'hEE) bad++;
    check(bad == 0, "locked WRITE: the card's block 6 unchanged");
    wr(STATUS, 32'h1_0000);
    rd(STATUS, v);
    check(!v[16], "WR_REFUSED clears on write 1");

    // ---- WRITE unlocked -----------------------------------------------------
    wr(UNLOCK, MAGIC);
    rd(UNLOCK, v);
    check(v == 1, "the magic arms UNLOCK");
    rd(STATUS, v);
    check(v[10], "STATUS.UNLOCKED");
    wr(CTRL, 32'h4);
    wait_idle(2_000_000, "WRITE");
    rd(STATUS, v);
    check(v[1] && !v[2] && !v[16] && v[13:12] == 2'd3, "unlocked WRITE: DONE");
    check(!v[10], "the unlock is spent");
    bad = 0;
    for (int k = 0; k < 512; k++) if (u_card.storage[6*512+k] !== pat_b(k)) bad++;
    check(bad == 0, $sformatf("WRITE landed on the card's block 6 (%0d bad bytes)", bad));
    e0 = sd_edges;
    wr(CTRL, 32'h4);
    rd(STATUS, v);
    check(v[16] && sd_edges == e0, "a second WRITE without a new unlock is refused");
    wr(STATUS, 32'h1_0000);

    // ---- read it back -----------------------------------------------------------
    for (int w = 0; w < 128; w++) wr(BUF + 12'(4 * w), 32'd0);
    wr(CTRL, 32'h2);
    wait_idle(200_000, "READ back");
    bad = 0;
    for (int w = 0; w < 128; w++) begin
      rd(BUF + 12'(4 * w), v);
      if (v !== {pat_b(4 * w + 3), pat_b(4 * w + 2), pat_b(4 * w + 1), pat_b(4 * w)}) bad++;
    end
    check(bad == 0, $sformatf("block 6 reads back (%0d bad words)", bad));

    if (errors == 0) $display("ku5p_sd_tb: PASS");
    else $display("ku5p_sd_tb: FAIL %0d check(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
