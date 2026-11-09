// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_hdmi_tb -- the HDMI block from the register bus to the serial lanes,
// read back through a TMDS decoder in the bench.
//
// Built with VENDOR_XILINX_US, so the lanes go through the OSERDESE3 path of
// hdmi_serializer_us and the MMCM / OSERDESE3 models of
// pl/sim/stubs/prims_hdmi.sv (which check the MMCM settings' legality and
// input period).
//
// The decoder samples the four lanes mid-bit, finds the symbol boundary on
// the clock lane (1111100000, LSB first) like a sink, and then:
//   - STRUCTURE: once it has seen a vsync rise (with its hsync rise, inside a
//     data island) it tracks (x, y) from CEA-861 VIC 4 constants written
//     here, and checks every symbol of every line: video 1280 wide on rows
//     0-719, the video preamble (CTL 01/00) x8 and guard x2 before each
//     video line (and only then), the island preamble (01/01) x8, guard x2,
//     320 TERC4 characters (10 packets), guard x2 on every line, control
//     symbols elsewhere, and hsync / vsync on channel 0 (control codes and
//     TERC4 bits) at exactly x 1390-1429 and lines 724/1390 .. 729/1390;
//   - PIXELS: on the lines the sequence names, all 1280 decoded pixels
//     against the pattern reference (the documented layout, written here);
//   - ISLANDS (self-synchronizing, always on): BCH on every packet; audio
//     sample packets (layout 0, 4 samples), ACR (N = 6144, CTS 74250), AVI
//     (VIC 4, no active format), and the SPD naming the design ("hh",
//     "ku5p_board"); audio InfoFrames are counted only; the audio sample
//     rate from AUD_EN to frame 2 against 74.25 MHz / 48 kHz; and the tone:
//     left repeats every 32 samples (inc 2^27), right every 64 (2^26), peak
//     8191 at amp 0x4000 -- so a dropped or repeated sample anywhere fails.
// The raster is moved forward with a force on the DUT's cy (the decoder
// re-synchronizes on the next vsync), so frames 1 and 2 are reached in a
// few dozen lines each. The sequence covers clock legality and periods,
// register reset values, patterns 0-4 each written mid-frame, the frame
// counter, HPD debounce and HPD_CHANGES, OUT_EN, VID_EN = 0 and an MMCM
// reset and relock. Every pixel clock it also checks ku5p_tone's sample_stb
// == the encoder's audio_en.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_hdmi_tb;

  logic clk = 1'b0, clk_50 = 1'b0;
  always #5 clk = ~clk;  // 100 MHz register clock
  always #10 clk_50 = ~clk_50;  // 50 MHz reference
  logic rst_n = 1'b0;

  logic req = 1'b0, we = 1'b0;
  logic [11:0] addr = 12'd0;
  logic [31:0] wdata = 32'd0;
  wire         ack;
  wire  [31:0] rdata;
  logic        hpd = 1'b0;
  wire         out_en;
  wire  [ 3:0] tmds;

  ku5p_hdmi #(
      .HPD_DEBOUNCE(50)
  ) dut (
      .clk        (clk),
      .rst_n      (rst_n),
      .req        (req),
      .we         (we),
      .addr       (addr),
      .wdata      (wdata),
      .ack        (ack),
      .rdata      (rdata),
      .clk_50     (clk_50),
      .hdmi_hpd   (hpd),
      .hdmi_out_en(out_en),
      .tmds       (tmds)
  );

  integer errors = 0;
  task automatic fail(input string msg);
    if (errors < 30) $display("ku5p_hdmi_tb: FAIL %s", msg);
    errors = errors + 1;
  endtask

  // ---- bus ------------------------------------------------------------------------
  task automatic bus_wr(input logic [11:0] a, input logic [31:0] d);
    @(posedge clk);
    req   <= 1'b1;
    we    <= 1'b1;
    addr  <= a;
    wdata <= d;
    @(posedge clk);
    req <= 1'b0;
    while (!ack) @(posedge clk);
  endtask
  task automatic bus_rd(input logic [11:0] a, output logic [31:0] d);
    @(posedge clk);
    req  <= 1'b1;
    we   <= 1'b0;
    addr <= a;
    @(posedge clk);
    req <= 1'b0;
    while (!ack) @(posedge clk);
    d = rdata;
  endtask

  // =================================================================================
  // TMDS symbol recovery
  // =================================================================================
  localparam logic [9:0] CLK_SYM = 10'b1111100000;
  localparam logic [9:0] CTL00 = 10'b1101010100, CTL01 = 10'b0010101011,
                         CTL10 = 10'b0101010100, CTL11 = 10'b1010101011;
  localparam logic [9:0] VG_02 = 10'b1011001100, VG_1 = 10'b0100110011;  // video guard
  localparam logic [9:0] DG_12 = 10'b0100110011;  // island guard ch1/2

  logic [9:0] w0 = '0, w1 = '0, w2 = '0, w3 = '0;
  logic   sym_lock = 1'b0;
  integer bitc = 0;
  integer sidx = 0;  // symbols delivered
  integer clk_lane_bad = 0;
  logic   steady = 1'b0;  // set while a lost symbol lock is an error

  always @(dut.clk_bit) begin
    #0.6;
    w0 = {tmds[0], w0[9:1]};
    w1 = {tmds[1], w1[9:1]};
    w2 = {tmds[2], w2[9:1]};
    w3 = {tmds[3], w3[9:1]};
    if (!sym_lock) begin
      if (w3 == CLK_SYM) begin
        sym_lock = 1'b1;
        bitc     = 0;
        symbol(w0, w1, w2);
      end
    end else begin
      bitc = bitc + 1;
      if (bitc == 10) begin
        bitc = 0;
        if (w3 != CLK_SYM) begin
          sym_lock = 1'b0;
          if (steady) clk_lane_bad = clk_lane_bad + 1;
        end else begin
          symbol(w0, w1, w2);
        end
      end
    end
  end

  // ---- code tables ----------------------------------------------------------------
  function automatic logic [2:0] ctl_dec(input logic [9:0] s);  // {valid, c1, c0}
    case (s)
      CTL00:   return 3'b100;
      CTL01:   return 3'b101;
      CTL10:   return 3'b110;
      CTL11:   return 3'b111;
      default: return 3'b000;
    endcase
  endfunction

  function automatic logic [4:0] terc4_dec(input logic [9:0] s);  // {valid, d[3:0]}
    case (s)
      10'b1010011100: return 5'h10;
      10'b1001100011: return 5'h11;
      10'b1011100100: return 5'h12;
      10'b1011100010: return 5'h13;
      10'b0101110001: return 5'h14;
      10'b0100011110: return 5'h15;
      10'b0110001110: return 5'h16;
      10'b0100111100: return 5'h17;
      10'b1011001100: return 5'h18;
      10'b0100111001: return 5'h19;
      10'b0110011100: return 5'h1A;
      10'b1011000110: return 5'h1B;
      10'b1010001110: return 5'h1C;
      10'b1001110001: return 5'h1D;
      10'b0101100011: return 5'h1E;
      10'b1011000011: return 5'h1F;
      default:        return 5'h00;
    endcase
  endfunction

  function automatic logic [7:0] tmds_dec(input logic [9:0] s);
    logic [7:0] q, d;
    q    = s[9] ? ~s[7:0] : s[7:0];
    d[0] = q[0];
    for (int i = 1; i < 8; i++) d[i] = s[8] ? (q[i] ^ q[i-1]) : ~(q[i] ^ q[i-1]);
    return d;
  endfunction

  function automatic logic [7:0] next_ecc(input logic [7:0] ecc, input logic b);
    return (ecc >> 1) ^ ((ecc[0] ^ b) ? 8'h83 : 8'h00);
  endfunction

  // ---- pattern reference (from ku5p_video_pattern's header) -------------------------
  function automatic logic [23:0] ref_px(input integer s, input integer x, input integer y,
                                         input integer f, input logic [23:0] sol);
    integer bar, bx, by, gray, c;
    case (s)
      0: begin
        if (x == 0 || x == 1279 || y == 0 || y == 719) return 24'hFFFFFF;
        if (y < 480) begin
          bar = x / 160;
          return {
            ((bar / 4) % 2) ? 8'hFF : 8'h00,
            ((bar / 2) % 2) ? 8'hFF : 8'h00,
            (bar % 2) ? 8'hFF : 8'h00
          };
        end
        bx = f % 1217;
        if (y < 600 && x >= bx && x < bx + 64) return 24'hFFC000;
        if (y >= 600) begin
          gray = (x * 255) / 1280;
          return {gray[7:0], gray[7:0], gray[7:0]};
        end
        return 24'h101010;
      end
      1: begin
        gray = x / 5;
        return {gray[7:0], gray[7:0], gray[7:0]};
      end
      2: return (((x / 16) + (y / 16)) % 2) ? 24'hFFFFFF : 24'h000000;
      3: return sol;
      4: begin
        if (y < 8 && x < 256) begin
          c = x / 8;
          return ((f >> (31 - c)) & 1) ? 24'hFFFFFF : 24'h404040;
        end
        bx = 4 * (f % 305);
        by = 2 * (f % 329);
        if (x >= bx && x < bx + 64 && y >= by && y < by + 64) return 24'hFFFFFF;
        return 24'h000000;
      end
      default: return 24'h000000;
    endcase
  endfunction

  // =================================================================================
  // Per-symbol processing
  // =================================================================================
  // Structure tracking.
  logic synced = 1'b0;
  integer ex_x = 0, ex_y = 0;
  integer struct_bad = 0, struct_syms = 0, lines_seen = 0, video_lines = 0;
  integer vs_rises = 0;
  logic prev_hs = 1'b0, prev_vs = 1'b0, prev_isl = 1'b0;
  // Pixel checks: lines chk_from..chk_to of the frame, pattern chk_sel, frame chk_f.
  integer chk_from = -1, chk_to = -1, chk_sel = 0, chk_f = 0;
  logic [23:0] chk_solid = 24'h000000;
  integer pix_bad = 0, pix_checked = 0, lines_checked = 0;
  // Video-disable check.
  logic ctl_only = 1'b0;
  integer ctl_only_bad = 0, ctl_only_n = 0;

  task automatic sbad(input string what);
    if (struct_bad < 10)
      $display("ku5p_hdmi_tb: FAIL structure at (%0d,%0d): %s", ex_x, ex_y, what);
    struct_bad = struct_bad + 1;
  endtask

  task automatic symbol(input logic [9:0] s0, input logic [9:0] s1, input logic [9:0] s2);
    logic [2:0] c0, c1, c2;
    logic [4:0] t0, t1, t2;
    logic hs, vs, isl, exp_hs, exp_vs, pre_line;
    logic [23:0] px, want;
    sidx = sidx + 1;
    c0   = ctl_dec(s0);
    c1   = ctl_dec(s1);
    c2   = ctl_dec(s2);
    t0   = terc4_dec(s0);
    t1   = terc4_dec(s1);
    t2   = terc4_dec(s2);

    island_step(s0, s1, s2, t0, t1, t2);

    if (ctl_only) begin
      ctl_only_n = ctl_only_n + 1;
      if (s0 != CTL00 || s1 != CTL00 || s2 != CTL00) ctl_only_bad = ctl_only_bad + 1;
    end

    // Sync on channel 0, from a control code or a TERC4 character.
    isl = t0[4] && t1[4] && t2[4];
    hs  = c0[2] ? c0[0] : (t0[4] ? t0[0] : 1'b0);
    vs  = c0[2] ? c0[1] : (t0[4] ? t0[1] : 1'b0);
    // A vsync rise: hsync and vsync rise together, inside an island.
    if (isl && prev_isl && hs && vs && !prev_hs && !prev_vs) begin
      vs_rises = vs_rises + 1;
      if (!synced) begin
        synced = 1'b1;
        ex_x   = 1390;
        ex_y   = 724;
      end
    end
    prev_hs  = hs;
    prev_vs  = vs;
    prev_isl = isl;

    if (!synced) return;
    struct_syms = struct_syms + 1;
    exp_hs = (ex_x >= 1390 && ex_x < 1430);
    exp_vs = (ex_y == 724 && ex_x >= 1390) || (ex_y > 724 && ex_y < 729) ||
             (ex_y == 729 && ex_x < 1390);
    pre_line = (ex_y == 749) || (ex_y < 719);

    if (ex_y < 720 && ex_x < 1280) begin
      // Video: never a control code; decode and (maybe) compare.
      if (c0[2] || c1[2] || c2[2]) sbad("control code inside the video period");
      px = {tmds_dec(s2), tmds_dec(s1), tmds_dec(s0)};
      if (ex_y >= chk_from && ex_y <= chk_to) begin
        want        = ref_px(chk_sel, ex_x, ex_y, chk_f, chk_solid);
        pix_checked = pix_checked + 1;
        if (px !== want) begin
          if (pix_bad < 6)
            $display(
                "ku5p_hdmi_tb: FAIL pixel (%0d,%0d) sel %0d = %06h, expected %06h",
                ex_x,
                ex_y,
                chk_sel,
                px,
                want
            );
          pix_bad = pix_bad + 1;
        end
      end
    end else if (ex_x >= 1284 && ex_x < 1292) begin
      if (s0 != (exp_vs ? (exp_hs ? CTL11 : CTL10) : (exp_hs ? CTL01 : CTL00)) ||
          s1 != CTL01 || s2 != CTL01)
        sbad("island preamble");
    end else if ((ex_x >= 1292 && ex_x < 1294) || (ex_x >= 1614 && ex_x < 1616)) begin
      if (s1 != DG_12 || s2 != DG_12 || !t0[4] || t0[3:2] != 2'b11 || t0[1:0] != {exp_vs, exp_hs})
        sbad("island guard");
    end else if (ex_x >= 1294 && ex_x < 1614) begin
      if (!isl) sbad("non-TERC4 character inside the island");
      else if (t0[1:0] != {exp_vs, exp_hs}) sbad("sync bits inside the island");
    end else if (pre_line && ex_x >= 1640 && ex_x < 1648) begin
      if (s0 != (exp_vs ? (exp_hs ? CTL11 : CTL10) : (exp_hs ? CTL01 : CTL00)) ||
          s1 != CTL01 || s2 != CTL00)
        sbad("video preamble");
    end else if (pre_line && ex_x >= 1648) begin
      if (s0 != VG_02 || s1 != VG_1 || s2 != VG_02) sbad("video guard");
    end else begin
      if (s0 != (exp_vs ? (exp_hs ? CTL11 : CTL10) : (exp_hs ? CTL01 : CTL00)) ||
          s1 != CTL00 || s2 != CTL00)
        sbad($sformatf("control period (%03h %03h %03h)", s0, s1, s2));
    end

    // Advance the raster model.
    if (ex_x == 1649) begin
      ex_x       = 0;
      lines_seen = lines_seen + 1;
      if (ex_y < 720) video_lines = video_lines + 1;
      if (ex_y >= chk_from && ex_y <= chk_to && ex_y < 720) lines_checked = lines_checked + 1;
      ex_y = (ex_y == 749) ? 0 : ex_y + 1;
    end else begin
      ex_x = ex_x + 1;
    end
  endtask

  // =================================================================================
  // Data islands (self-synchronizing, like a sink; independent of `synced`)
  // =================================================================================
  integer inbody = 0, bidx = 0, pre_run = 0, grd_run = 0;
  logic hbuf[512];
  logic [3:0] ebuf[512], obuf[512];
  integer islands = 0, isl_len_bad = 0, bch_bad = 0;
  integer n_aud = 0, n_acr = 0, n_avi = 0, n_aif = 0, n_null = 0, n_gcp = 0, n_spd = 0, n_other = 0;
  integer acr_bad = 0, acr_cts_ok = 0, avi_bad = 0, aud_hdr_bad = 0, spd_bad = 0;
  // Audio samples in arrival order, and when their packets came.
  localparam int MAXA = 8192;
  integer aud_l[MAXA], aud_r[MAXA];
  integer na = 0;
  integer first_aud_sidx = -1, last_aud_sidx = -1, aud_in_window = 0;
  integer na_window = 0;  // samples collected before the window closed
  logic   rate_window = 1'b0;

  task automatic island_step(input logic [9:0] s0, input logic [9:0] s1, input logic [9:0] s2,
                             input logic [4:0] t0, input logic [4:0] t1, input logic [4:0] t2);
    if (inbody == 0) begin
      if (s1 == DG_12 && s2 == DG_12) grd_run = grd_run + 1;
      else begin
        if (s1 == CTL01 && s2 == CTL01) pre_run = pre_run + 1;
        else pre_run = 0;
        grd_run = 0;
      end
      if (grd_run == 2 && pre_run >= 8) begin
        inbody  = 1;
        bidx    = 0;
        grd_run = 0;
        pre_run = 0;
      end
    end else begin
      if (s1 == DG_12 && s2 == DG_12) begin
        inbody = 0;
        island_done();
      end else if (!t0[4] || !t1[4] || !t2[4] || bidx >= 512) begin
        inbody      = 0;
        isl_len_bad = isl_len_bad + 1;
      end else begin
        hbuf[bidx] = t0[2];
        ebuf[bidx] = t1[3:0];
        obuf[bidx] = t2[3:0];
        bidx       = bidx + 1;
      end
    end
  endtask

  task automatic island_done();
    logic [31:0] hw;
    logic [63:0] sub [4];
    logic [63:0] sw;
    logic [ 7:0] ecc;
    logic        ok;
    integer p, t, i;
    islands = islands + 1;
    if (bidx != 320) begin
      isl_len_bad = isl_len_bad + 1;
      return;
    end
    for (p = 0; p < 10; p++) begin
      ok = 1'b1;
      for (t = 0; t < 32; t++) hw[t] = hbuf[p*32+t];
      ecc = 8'd0;
      for (t = 0; t < 24; t++) ecc = next_ecc(ecc, hw[t]);
      if (hw[31:24] != ecc) ok = 1'b0;
      for (i = 0; i < 4; i++) begin
        for (t = 0; t < 32; t++) begin
          sw[2*t]   = ebuf[p*32+t][i];
          sw[2*t+1] = obuf[p*32+t][i];
        end
        ecc = 8'd0;
        for (t = 0; t < 56; t++) ecc = next_ecc(ecc, sw[t]);
        if (sw[63:56] != ecc) ok = 1'b0;
        sub[i] = sw;
      end
      if (!ok) begin
        bch_bad = bch_bad + 1;
        continue;
      end
      case (hw[7:0])
        8'h02: begin
          n_aud = n_aud + 1;
          if (hw[15:8] != 8'h0F) aud_hdr_bad = aud_hdr_bad + 1;  // layout 0, 4 present
          for (i = 0; i < 4; i++) begin
            if (na < MAXA) begin
              aud_l[na] = $signed(sub[i][23:8]);
              aud_r[na] = $signed(sub[i][47:32]);
              na        = na + 1;
            end
          end
          if (rate_window) begin
            if (first_aud_sidx < 0) first_aud_sidx = sidx;
            else aud_in_window = aud_in_window + 4;
            last_aud_sidx = sidx;
          end
        end
        8'h01: begin
          n_acr = n_acr + 1;
          for (i = 0; i < 4; i++) begin
            if ({sub[i][39:32], sub[i][47:40], sub[i][55:48]} != 24'd6144) acr_bad = acr_bad + 1;
            if ({sub[i][15:8], sub[i][23:16], sub[i][31:24]} == 24'd74250)
              acr_cts_ok = acr_cts_ok + 1;
          end
        end
        8'h82: begin
          n_avi = n_avi + 1;
          if (sub[0][39:32] != 8'd4) avi_bad = avi_bad + 1;  // PB4 = VIC
          // no active format: PB1 A0 = 0, PB2 16:9 frame with R = 1000
          if (sub[0][15:8] != 8'h00 || sub[0][23:16] != 8'h28) avi_bad = avi_bad + 1;
        end
        8'h84:   n_aif = n_aif + 1;
        8'h83: begin
          n_spd = n_spd + 1;
          // PB1-8 vendor, PB9-24 product (left-aligned, zero-padded), PB25 SDI 0
          for (i = 1; i < 28; i++) begin
            logic [7:0] want, got;
            got = sub[i/7][8*(i%7)+:8];
            if (i >= 1 && i <= 2) want = "hh" >> (8 * (2 - i));
            else if (i >= 9 && i <= 18) want = "ku5p_board" >> (8 * (18 - i));
            else want = 8'h00;
            if (got != want) spd_bad = spd_bad + 1;
          end
        end
        8'h03:   n_gcp = n_gcp + 1;
        8'h00:   n_null = n_null + 1;
        default: n_other = n_other + 1;
      endcase
    end
  endtask

  // ---- ku5p_tone's strobe is the encoder's audio_en ----------------------------------
  integer stb_mismatch = 0, stb_checked = 0;
  always @(posedge dut.clk_pix) begin
    if (dut.vid_rst_n) begin
      stb_checked = stb_checked + 1;
      if (dut.u_tone.sample_stb !== dut.u_enc.u_audio.audio_en) stb_mismatch = stb_mismatch + 1;
    end
  end

  // =================================================================================
  // Sequence helpers
  // =================================================================================
  // Move the raster to line `ln` mid-line; the decoder re-syncs on the next vsync.
  logic [11:0] jump_to = 12'd0;  // static: a force cannot name an automatic
  task automatic jump(input integer ln);
    synced  = 1'b0;
    jump_to = 12'(ln);
    @(posedge dut.clk_pix);
    while (dut.cx != 12'd600) @(posedge dut.clk_pix);
    #0.1;
    force dut.cy = jump_to;
    @(posedge dut.clk_pix);
    #0.1;
    release dut.cy;
  endtask

  task automatic wait_sync();
    while (!synced) @(posedge clk);
  endtask

  // Wait until the decoder is at the start of line `ln` (after at least one symbol).
  task automatic wait_line(input integer ln);
    while (!(synced && ex_y == ln && ex_x < 100)) @(posedge clk);
  endtask

  // Call before line `from` begins (the decoder is on an earlier line).
  task automatic check_lines(input integer from, input integer to, input integer s, input integer f,
                             input logic [23:0] sol);
    integer n_before;
    n_before  = lines_checked;
    chk_sel   = s;
    chk_f     = f;
    chk_solid = sol;
    chk_from  = from;
    chk_to    = to;
    wait_line(to + 1);
    chk_from = -1;
    chk_to   = -1;
    if (lines_checked - n_before != to - from + 1)
      fail($sformatf(
           "checked %0d lines of pattern %0d, expected %0d",
           lines_checked - n_before,
           s,
           to - from + 1
           ));
  endtask

  task automatic expect_rd(input logic [11:0] a, input logic [31:0] mask, input logic [31:0] want,
                           input string what);
    logic [31:0] d;
    bus_rd(a, d);
    if ((d & mask) !== want)
      fail($sformatf("%s: read %08h (mask %08h), expected %08h", what, d, mask, want));
  endtask

  // =================================================================================
  // The run
  // =================================================================================
  logic [31:0] d, fr0, fr1;
  integer vs0, i, peak, per_bad, start;
  real expect_samples;
  initial begin
    repeat (10) @(posedge clk);
    rst_n <= 1'b1;

    // ---- clocks: legal settings, lock, alignment -----------------------------------
    repeat (4) @(posedge clk);
    if (dut.u_clocks.u_mmcm_ref.illegal || dut.u_clocks.u_mmcm_tmds.illegal)
      fail("an MMCM setting is outside the UltraScale+ -2 ranges");
    do bus_rd(12'h004, d); while (!d[0]);
    do bus_rd(12'h004, d); while (!d[3]);
    begin : periods
      realtime t0, t1;
      @(posedge dut.clk_pix);
      t0 = $realtime;
      repeat (100) @(posedge dut.clk_pix);
      t1 = $realtime;
      if ((t1 - t0) / 100.0 < 13.466 || (t1 - t0) / 100.0 > 13.470)
        fail($sformatf("pixel clock period %0.4f ns, expected 13.468 (74.25 MHz)", (t1 - t0) / 100.0
             ));
      @(posedge dut.clk_word);
      t0 = $realtime;
      repeat (100) @(posedge dut.clk_word);
      t1 = $realtime;
      if ((t1 - t0) / 100.0 < 10.773 || (t1 - t0) / 100.0 > 10.776)
        fail($sformatf("word clock period %0.4f ns, expected 10.774", (t1 - t0) / 100.0));
      @(posedge dut.clk_bit);
      t0 = $realtime;
      repeat (100) @(posedge dut.clk_bit);
      t1 = $realtime;
      if ((t1 - t0) / 100.0 < 2.693 || (t1 - t0) / 100.0 > 2.695)
        fail($sformatf("bit clock period %0.4f ns, expected 2.694", (t1 - t0) / 100.0));
    end
    if (dut.u_clocks.u_mmcm_ref.clkin_bad || dut.u_clocks.u_mmcm_tmds.clkin_bad)
      fail("an MMCM's input period disagrees with its CLKIN1_PERIOD");

    // ---- reset values --------------------------------------------------------------
    expect_rd(12'h000, 32'hFFFF_FFFF, 32'h0000_0003, "CTRL reset");
    expect_rd(12'h010, 32'hFFFF_FFFF, 32'h0080_8080, "SOLID reset");
    expect_rd(12'h014, 32'hFFFF_FFFF, 32'h0555_5555, "TONE_INC_L reset");
    expect_rd(12'h018, 32'hFFFF_FFFF, 32'h0800_0000, "TONE_INC_R reset");
    expect_rd(12'h01C, 32'hFFFF_FFFF, 32'h2000_2000, "TONE_AMP reset");
    expect_rd(12'h020, 32'hFFFF_FFFF, 32'h042D_0500, "INFO");
    expect_rd(12'h024, 32'hFFFF_FFFF, 32'h0000_0000, "unmapped");
    expect_rd(12'h004, 32'h0000_001F, 32'h0000_0009, "STATUS locked+aligned, no HPD, no slip");
    if (out_en !== 1'b1) fail("hdmi_out_en is not driven by CTRL[1] = 1 at reset");

    // ---- tone, audio on ---------------------------------------------------------------
    bus_wr(12'h014, 32'h0800_0000);  // L: 1.5 kHz, 32-sample period
    bus_wr(12'h018, 32'h0400_0000);  // R: 750 Hz, 64-sample period
    bus_wr(12'h01C, 32'h4000_4000);  // peak 8191
    bus_wr(12'h000, 32'h0000_0007);  // VID_EN, OUT_EN, AUD_EN, bars
    expect_rd(12'h000, 32'hFFFF_FFFF, 32'h0000_0007, "CTRL readback");
    steady      = 1'b1;
    rate_window = 1'b1;

    // ---- frame 1 -----------------------------------------------------------------------
    bus_rd(12'h008, fr0);
    vs0 = vs_rises;
    jump(717);
    wait_sync();  // at line 724: line 0 is ahead
    check_lines(0, 9, 0, 1, 24'h0);  // bars and border, frame 1
    bus_wr(12'h010, 32'h0012_3456);
    bus_wr(12'h000, 32'h0000_0307);  // SOLID
    wait_line(12);
    check_lines(13, 15, 3, 1, 24'h123456);
    bus_wr(12'h000, 32'h0000_0207);  // CHECKER
    wait_line(18);
    check_lines(19, 21, 2, 1, 24'h0);
    bus_wr(12'h000, 32'h0000_0107);  // RAMP
    wait_line(24);
    check_lines(25, 27, 1, 1, 24'h0);
    bus_wr(12'h000, 32'h0000_0407);  // MOVING BOX (frames = 1: box at 4,2)
    wait_line(30);
    check_lines(31, 34, 4, 1, 24'h0);

    // ---- frame 2 -----------------------------------------------------------------------
    jump(717);
    wait_sync();  // at line 724: line 0 is ahead
    check_lines(0, 9, 4, 2, 24'h0);  // strip = 2, box at (8,4)
    bus_rd(12'h008, fr1);
    if (fr1 - fr0 < 2 || (fr1 - fr0) - (vs_rises - vs0) > 1 || (vs_rises - vs0) - (fr1 - fr0) > 1)
      fail($sformatf("FRAMES advanced %0d while %0d vsyncs went by", fr1 - fr0, vs_rises - vs0));
    rate_window = 1'b0;
    na_window   = na;

    // ---- HPD (bus only; the debounce is 50 clocks here) --------------------------------
    hpd         = 1'b1;
    repeat (5) @(posedge clk);
    expect_rd(12'h004, 32'h0000_0006, 32'h0000_0002, "HPD live, not yet debounced");
    repeat (60) @(posedge clk);
    expect_rd(12'h004, 32'h0000_0006, 32'h0000_0006, "HPD debounced high");
    expect_rd(12'h00C, 32'hFFFF_FFFF, 32'd1, "HPD_CHANGES after plug-in");
    hpd = 1'b0;
    repeat (20) @(posedge clk);
    hpd = 1'b1;  // a 20-clock glitch: ignored
    repeat (80) @(posedge clk);
    expect_rd(12'h004, 32'h0000_0006, 32'h0000_0006, "HPD after a glitch");
    expect_rd(12'h00C, 32'hFFFF_FFFF, 32'd1, "HPD_CHANGES after a glitch");
    hpd = 1'b0;
    repeat (80) @(posedge clk);
    expect_rd(12'h004, 32'h0000_0006, 32'h0000_0000, "HPD debounced low");
    expect_rd(12'h00C, 32'hFFFF_FFFF, 32'd2, "HPD_CHANGES after unplug");
    bus_wr(12'h00C, 32'd0);
    expect_rd(12'h00C, 32'hFFFF_FFFF, 32'd0, "HPD_CHANGES cleared");

    // ---- OUT_EN -------------------------------------------------------------------------
    bus_wr(12'h000, 32'h0000_0405);
    repeat (2) @(posedge clk);
    if (out_en !== 1'b0) fail("hdmi_out_en did not follow CTRL[1] = 0");
    bus_wr(12'h000, 32'h0000_0407);
    repeat (2) @(posedge clk);
    if (out_en !== 1'b1) fail("hdmi_out_en did not follow CTRL[1] = 1");

    // ---- VID_EN = 0: control symbols only ---------------------------------------------------
    synced = 1'b0;
    bus_wr(12'h000, 32'h0000_0406);
    repeat (40) @(posedge dut.clk_pix);  // pipeline drains
    ctl_only = 1'b1;
    repeat (3300) @(posedge dut.clk_pix);  // two line times
    ctl_only = 1'b0;
    if (ctl_only_n < 3000 || ctl_only_bad != 0)
      fail($sformatf(
           "VID_EN = 0: %0d of %0d symbols were not the control symbol", ctl_only_bad, ctl_only_n));
    bus_wr(12'h000, 32'h0000_0007);  // back on: bars again
    repeat (20) @(posedge dut.clk_pix);
    jump(717);
    wait_sync();  // at line 724: line 0 is ahead
    check_lines(0, 3, 0, 1, 24'h0);

    // ---- MMCM reset and relock ---------------------------------------------------------------
    steady = 1'b0;
    synced = 1'b0;
    bus_wr(12'h000, 32'h8000_0007);
    repeat (20) @(posedge clk);
    expect_rd(12'h004, 32'h0000_0019, 32'h0000_0000, "STATUS with the MMCMs held in reset");
    bus_wr(12'h000, 32'h0000_0007);
    do bus_rd(12'h004, d); while (!d[0]);
    do bus_rd(12'h004, d); while (!d[3]);
    expect_rd(12'h004, 32'h0000_0019, 32'h0000_0009, "STATUS after relock");
    repeat (20) @(posedge dut.clk_pix);
    jump(717);
    wait_sync();
    steady = 1'b1;
    check_lines(0, 2, 0, 1, 24'h0);
    expect_rd(12'h004, 32'h0000_0019, 32'h0000_0009, "STATUS at the end: aligned, no slip");

    // =================================================================================
    // Verdict
    // =================================================================================
    if (struct_bad != 0)
      fail($sformatf("%0d structure errors in %0d symbols", struct_bad, struct_syms));
    if (lines_seen < 150) fail($sformatf("only %0d whole lines tracked", lines_seen));
    if (pix_bad != 0) fail($sformatf("%0d of %0d pixels wrong", pix_bad, pix_checked));
    if (pix_checked != 1280 * lines_checked || lines_checked < 40)
      fail($sformatf("%0d pixels on %0d lines checked", pix_checked, lines_checked));
    if (clk_lane_bad != 0)
      fail($sformatf("the clock lane lost its symbol %0d times", clk_lane_bad));
    if (stb_mismatch != 0 || stb_checked < 100000)
      fail($sformatf("tone strobe != audio_en on %0d of %0d clocks", stb_mismatch, stb_checked));
    // Islands: one 10-packet island per line, every packet BCH-clean.
    if (isl_len_bad != 0 || bch_bad != 0)
      fail($sformatf("islands: %0d bad length, %0d packets failed BCH", isl_len_bad, bch_bad));
    if (islands < lines_seen) fail($sformatf("%0d islands for %0d lines", islands, lines_seen));
    if (acr_bad != 0 || n_acr < 2 || acr_cts_ok < 4)
      fail($sformatf("ACR: %0d packets, %0d bad N, %0d CTS=74250", n_acr, acr_bad, acr_cts_ok));
    if (avi_bad != 0 || n_avi < 3)
      fail($sformatf("AVI: %0d packets, %0d without VIC 4 and no active format", n_avi, avi_bad));
    if (n_aif < 3) fail($sformatf("only %0d audio InfoFrames", n_aif));
    if (spd_bad != 0 || n_spd < 3)
      fail($sformatf(
           "SPD: %0d packets, %0d wrong bytes (want \"hh\", \"ku5p_board\")", n_spd, spd_bad));
    if (aud_hdr_bad != 0) fail($sformatf("%0d audio packets with a wrong HB1", aud_hdr_bad));
    // Sample rate over the continuous window (lock to frame 2).
    expect_samples = (last_aud_sidx - first_aud_sidx) / 1546.875;
    if (aud_in_window < 80 || aud_in_window > expect_samples + 8.0 ||
        aud_in_window < expect_samples - 8.0)
      fail($sformatf(
           "%0d samples in %0d symbols, expected %0.1f (48 kHz at 74.25 MHz)",
           aud_in_window,
           last_aud_sidx - first_aud_sidx,
           expect_samples
           ));
    // The tone: from the first nonzero sample to the end of the audio window.
    start = -1;
    for (i = 0; i < na && start < 0; i++) if (aud_l[i] != 0) start = i;
    per_bad = 0;
    peak    = 0;
    if (start < 0) fail("no tone in the audio samples");
    else begin
      for (i = start; i + 64 < na_window; i++) begin
        if (aud_l[i+32] != aud_l[i]) per_bad = per_bad + 1;
        if (aud_r[i+64] != aud_r[i]) per_bad = per_bad + 1;
        if (aud_l[i] > peak) peak = aud_l[i];
      end
      if (na_window - start < 80)
        fail($sformatf("only %0d tone samples in the window", na_window - start));
      if (per_bad != 0)
        fail($sformatf("tone not periodic (a sample dropped or repeated): %0d", per_bad));
      if (peak != 8191) fail($sformatf("tone peak %0d, expected 8191", peak));
    end

    $display("ku5p_hdmi_tb: %0d lines (%0d video) tracked, ", lines_seen, video_lines,
             "%0d pixels on %0d lines checked, %0d islands, ", pix_checked, lines_checked, islands,
             "%0d audio / %0d ACR / %0d AVI / %0d AIF packets, ", n_aud, n_acr, n_avi, n_aif,
             "%0d samples, %0d vsyncs", na, vs_rises);
    if (errors == 0)
      $display(
          "ku5p_hdmi_tb: PASS (720p60 structure, pixels, islands, audio rate and tone, registers, HPD, relock)"
      );
    else $display("ku5p_hdmi_tb: FAIL %0d error(s)", errors);
    $finish;
  end

  // A run that wedges fails instead of hanging.
  initial begin
    #8_000_000;  // a passing run ends near 4.2 ms
    $display("ku5p_hdmi_tb: FAIL timeout (synced=%0d ex_y=%0d, sym_lock=%0d)", synced, ex_y,
             sym_lock);
    $finish;
  end

endmodule

`default_nettype wire
