// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_hdmi -- the HDMI output at 0x00_3000: 1280x720p60 (CEA VIC 4) with
// 48 kHz stereo audio, test patterns, a sine tone, HPD and the 5V switch.
//
// Board (user guide section 14): TMDS on bank 65 through OBUFDS in the top
// (this module ends at the serial bits); OUT_EN (Y16) switches 5V to the
// connector; HPD (AB16) via an SN74LVC2G07, wired as a sink's would be, so
// on this board it reads 0 with or without a monitor. DDC and CEC reach no
// FPGA pin, so no EDID is read: the mode is fixed at 720p60 RGB with 48 kHz
// 16-bit L-PCM. The sink must support this fixed format; the board cannot
// discover its supported modes.
//
// Clocks: clk_pix 74.25, clk_word 92.8125 and clk_bit 371.25 MHz come from
// ku5p_hdmi_clocks. The registers stay in clk rather than behind ku5p_bus_cdc,
// so STATUS (which reports the MMCM lock) reads even with no pixel clock.
// Crossings: the configuration bundle goes clk -> clk_pix by toggle handshake
// and is held while a copy is in flight, so it is never torn; VID_EN is a
// synchronized level; a frame toggle comes back and is counted in clk; lock,
// gearbox status and HPD are two-flop synchronized. Hence the HDMI clocks are
// one clock group asynchronous to clk (ku5p_board_timing.tcl), inside which
// the pixel-to-word gearbox stays timed (see hdmi_serializer_us). A write
// reaches the pixel domain within a few clocks, so a pattern change may split
// one frame.
//
// Video: raster -> ku5p_video_pattern -> hdmi_encoder (hh-hdmi; 1650 x 750,
// H 1280/110/40/220, V 720/5/5/20, sync +/+, 10 data-island packets per line)
// -> four hdmi_serializer_us (D0 blue, D1 green, D2 red, clock 10'b1111100000).
// Audio: ku5p_tone, on the encoder's sample divider (1546 + 224/256 pixel
// clocks = 48 kHz exactly).
//
// Registers (acked one cycle after req; unmapped offsets read 0):
//   0x00 CTRL        RW reset 0x0000_0003
//                       [0] VID_EN: 0 holds raster, encoder and tone in reset
//                       (control-period symbols, clock lane running)
//                       [1] OUT_EN (Y16)  [2] AUD_EN (0 sends zero samples)
//                       [4] MUTE_L  [5] MUTE_R  [10:8] PATTERN 0 bars, 1 gray
//                       ramp, 2 checker, 3 SOLID, 4 moving box, 5-7 black
//                       (see ku5p_video_pattern)  [31] MMCM_RST
//   0x04 STATUS      RO [0] LOCKED  [1] HPD_LIVE  [2] HPD (debounced over
//                       HPD_DEBOUNCE clocks, 10 ms)  [3] ALIGNED (all four
//                       gearboxes, and LOCKED)  [4] SLIP (sticky gearbox
//                       cadence fault; cleared by relocking, e.g. MMCM_RST)
//   0x08 FRAMES      RO frames started while VID_EN = 1; wraps
//   0x0C HPD_CHANGES RO debounced HPD edges; any write clears it
//   0x10 SOLID       RW [23:0] {R, G, B} for PATTERN 3, reset 0x0080_8080
//   0x14 TONE_INC_L  RW phase increment, f = 48000 * inc / 2^32 Hz
//                       (reset 0x0555_5555, 1 kHz)
//   0x18 TONE_INC_R  RW likewise (reset 0x0800_0000, 1.5 kHz)
//   0x1C TONE_AMP    RW [15:0] left, [31:16] right: peak ~ 32767 * amp / 65536
//                       (reset 0x2000_2000, -18 dBFS)
//   0x20 INFO        RO 0x042D_0500: [11:0] 1280 columns, [23:12] 720 rows,
//                       [31:24] VIC 4
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_hdmi #(
    parameter int unsigned HPD_DEBOUNCE = 1_000_000  // clk cycles (10 ms)
) (
    input wire logic clk,   // 100 MHz register clock
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [11:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    input  wire logic       clk_50,       // 50 MHz reference, buffered by the top
    input  wire logic       hdmi_hpd,     // AB16, asynchronous
    output logic            hdmi_out_en,  // Y16
    output logic      [3:0] tmds          // serial: [0] D0, [1] D1, [2] D2, [3] CLK
);

  // =========================================================================
  // Registers (clk)
  // =========================================================================
  localparam logic [31:0] CTRL_RST = 32'h0000_0003;
  localparam logic [23:0] SOLID_RST = 24'h80_8080;
  localparam logic [31:0] INCL_RST = 32'h0555_5555;
  localparam logic [31:0] INCR_RST = 32'h0800_0000;
  localparam logic [31:0] AMP_RST = 32'h2000_2000;
  localparam logic [31:0] INFO = {8'd4, 12'd720, 12'd1280};

  logic [31:0] ctrl;
  logic [23:0] solid;
  logic [31:0] inc_l, inc_r, amp;
  logic [31:0] frames, hpd_changes;

  // Synchronized status (clk).
  (* ASYNC_REG = "TRUE" *) logic [1:0] lock_sync, algn_sync, slip_sync, hpd_sync;
  logic locked;  // from ku5p_hdmi_clocks
  logic aligned_w, slip_w;  // from the gearboxes (clk_word)
  wire  locked_s = lock_sync[1];
  wire  aligned_s = algn_sync[1];
  wire  slip_s = slip_sync[1];
  wire  hpd_live = hpd_sync[1];
  logic hpd_db;

  always_ff @(posedge clk) begin
    lock_sync <= {lock_sync[0], locked};
    algn_sync <= {algn_sync[0], aligned_w};
    slip_sync <= {slip_sync[0], slip_w};
    hpd_sync  <= {hpd_sync[0], hdmi_hpd};
  end

  // lock_ok: locked for 16 clk cycles. The crossings below re-arm while it
  // is low, so a relock never counts a stray frame or strands a handshake.
  logic [4:0] lock_cnt;
  wire        lock_ok = lock_cnt[4];
  always_ff @(posedge clk) begin
    if (!rst_n || !locked_s) lock_cnt <= 5'd0;
    else if (!lock_ok) lock_cnt <= lock_cnt + 5'd1;
  end

  wire [9:0] word_addr = addr[11:2];
  wire wr = req && we;
  wire       cfg_write = wr && (word_addr == 10'h000 || word_addr == 10'h004 ||
                                word_addr == 10'h005 || word_addr == 10'h006 ||
                                word_addr == 10'h007);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ctrl  <= CTRL_RST;
      solid <= SOLID_RST;
      inc_l <= INCL_RST;
      inc_r <= INCR_RST;
      amp   <= AMP_RST;
    end else if (wr) begin
      case (word_addr)
        10'h000: ctrl <= wdata & 32'h8000_0737;
        10'h004: solid <= wdata[23:0];
        10'h005: inc_l <= wdata;
        10'h006: inc_r <= wdata;
        10'h007: amp <= wdata;
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    ack <= req;
    if (req && !we) begin
      case (word_addr)
        10'h000: rdata <= ctrl;
        10'h001: rdata <= {27'd0, slip_s, aligned_s & locked_s, hpd_db, hpd_live, locked_s};
        10'h002: rdata <= frames;
        10'h003: rdata <= hpd_changes;
        10'h004: rdata <= {8'd0, solid};
        10'h005: rdata <= inc_l;
        10'h006: rdata <= inc_r;
        10'h007: rdata <= amp;
        10'h008: rdata <= INFO;
        default: rdata <= 32'd0;
      endcase
    end else begin
      rdata <= 32'd0;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) hdmi_out_en <= 1'b0;
    else hdmi_out_en <= ctrl[1];
  end

  // ---- HPD debounce and change counter --------------------------------------
  localparam int HW = $clog2(HPD_DEBOUNCE + 1);
  logic [HW-1:0] hpd_cnt;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      hpd_db      <= 1'b0;
      hpd_cnt     <= '0;
      hpd_changes <= 32'd0;
    end else begin
      if (hpd_live == hpd_db) begin
        hpd_cnt <= '0;
      end else if (hpd_cnt == HW'(HPD_DEBOUNCE - 1)) begin
        hpd_cnt     <= '0;
        hpd_db      <= hpd_live;
        hpd_changes <= hpd_changes + 32'd1;
      end else begin
        hpd_cnt <= hpd_cnt + 1'b1;
      end
      if (wr && word_addr == 10'h003) hpd_changes <= 32'd0;
    end
  end

  // =========================================================================
  // Clocks and per-domain resets
  // =========================================================================
  logic clk_pix, clk_word, clk_bit;

  ku5p_hdmi_clocks u_clocks (
      .clk_50  (clk_50),
      .rst     (!rst_n || ctrl[31]),
      .clk_pix (clk_pix),
      .clk_word(clk_word),
      .clk_bit (clk_bit),
      .locked  (locked)
  );

  // Asserted at once when the lock drops, released synchronously 4 clocks
  // after it returns; the logic in each domain sees a synchronous reset.
  // The power-up value (GSR) covers the first lock, which has no falling
  // edge of `locked` before it.
  logic [3:0] pix_rst_sr = 4'd0, word_rst_sr = 4'd0;
  always_ff @(posedge clk_pix or negedge locked) begin
    if (!locked) pix_rst_sr <= 4'd0;
    else pix_rst_sr <= {pix_rst_sr[2:0], 1'b1};
  end
  always_ff @(posedge clk_word or negedge locked) begin
    if (!locked) word_rst_sr <= 4'd0;
    else word_rst_sr <= {word_rst_sr[2:0], 1'b1};
  end
  wire pix_rst_n = pix_rst_sr[3];
  wire word_rst_n = word_rst_sr[3];

  // =========================================================================
  // Configuration: clk -> clk_pix
  // =========================================================================
  // Bundle: {mute_r, mute_l, aud_en, pattern[2:0], solid[23:0], inc_l, inc_r, amp}
  localparam int CW = 3 + 3 + 24 + 32 + 32 + 32;
  wire [CW-1:0] cfg_live = {ctrl[5], ctrl[4], ctrl[2], ctrl[10:8], solid, inc_l, inc_r, amp};
  wire [CW-1:0] cfg_rst = {
    1'b0, 1'b0, CTRL_RST[2], CTRL_RST[10:8], SOLID_RST, INCL_RST, INCR_RST, AMP_RST
  };

  logic [CW-1:0] cfg_hold;
  logic cfg_req, cfg_dirty;
  (* ASYNC_REG = "TRUE" *)logic [1:0] cfg_ack_sync;
  logic       cfg_ack;  // clk_pix

  always_ff @(posedge clk) begin
    cfg_ack_sync <= {cfg_ack_sync[0], cfg_ack};
    if (!rst_n || !lock_ok) begin
      cfg_req   <= 1'b0;
      cfg_dirty <= 1'b1;
      if (!rst_n) cfg_hold <= cfg_rst;
    end else begin
      if (cfg_dirty && cfg_ack_sync[1] == cfg_req) begin
        cfg_hold  <= cfg_live;
        cfg_req   <= ~cfg_req;
        cfg_dirty <= 1'b0;
      end
      if (cfg_write) cfg_dirty <= 1'b1;  // a write during a launch goes next
    end
  end

  (* ASYNC_REG = "TRUE" *)logic [   1:0] cfg_req_sync;
  logic          cfg_seen;
  logic [CW-1:0] cfg;  // clk_pix copy
  always_ff @(posedge clk_pix) begin
    if (!pix_rst_n) begin
      cfg_req_sync <= 2'b00;
      cfg_seen     <= 1'b0;
      cfg_ack      <= 1'b0;
      cfg          <= cfg_rst;
    end else begin
      cfg_req_sync <= {cfg_req_sync[0], cfg_req};
      if (cfg_req_sync[1] != cfg_seen) begin
        cfg      <= cfg_hold;  // stable: launched >= 2 clocks ago
        cfg_seen <= cfg_req_sync[1];
        cfg_ack  <= cfg_req_sync[1];
      end
    end
  end

  wire         c_mute_r = cfg[CW-1];
  wire         c_mute_l = cfg[CW-2];
  wire         c_aud_en = cfg[CW-3];
  wire  [ 2:0] c_pattern = cfg[CW-4-:3];
  wire  [23:0] c_solid = cfg[96+:24];
  wire  [31:0] c_inc_l = cfg[64+:32];
  wire  [31:0] c_inc_r = cfg[32+:32];
  wire  [31:0] c_amp = cfg[0+:32];

  (* ASYNC_REG = "TRUE" *)logic [ 1:0] vid_en_sync;
  logic        vid_rst_n;
  always_ff @(posedge clk_pix) begin
    if (!pix_rst_n) begin
      vid_en_sync <= 2'b00;
      vid_rst_n   <= 1'b0;
    end else begin
      vid_en_sync <= {vid_en_sync[0], ctrl[0]};
      vid_rst_n   <= vid_en_sync[1];
    end
  end

  // =========================================================================
  // Video and audio (clk_pix)
  // =========================================================================
  localparam logic [11:0] H_ACTIVE = 12'd1280, H_TOTAL = 12'd1650;
  localparam logic [11:0] V_ACTIVE = 12'd720, V_TOTAL = 12'd750;

  logic [11:0] cx, cy;
  always_ff @(posedge clk_pix) begin
    if (!vid_rst_n) begin
      cx <= 12'd0;
      cy <= 12'd0;
    end else if (cx == H_TOTAL - 12'd1) begin
      cx <= 12'd0;
      cy <= (cy == V_TOTAL - 12'd1) ? 12'd0 : cy + 12'd1;
    end else begin
      cx <= cx + 12'd1;
    end
  end

  // One flip per frame started; counted in clk.
  logic frame_tgl;
  always_ff @(posedge clk_pix) begin
    if (!pix_rst_n) frame_tgl <= 1'b0;
    else if (vid_rst_n && cx == 12'd0 && cy == 12'd0) frame_tgl <= ~frame_tgl;
  end

  (* ASYNC_REG = "TRUE" *) logic [1:0] frame_sync;
  logic frame_seen;
  always_ff @(posedge clk) begin
    frame_sync <= {frame_sync[0], frame_tgl};
    if (!rst_n) begin
      frames     <= 32'd0;
      frame_seen <= 1'b0;
    end else begin
      frame_seen <= frame_sync[1];
      if (lock_ok && frame_sync[1] != frame_seen) frames <= frames + 32'd1;
    end
  end

  logic [7:0] pat_r, pat_g, pat_b;
  logic [31:0] pat_frames;
  ku5p_video_pattern u_pattern (
      .clk   (clk_pix),
      .rst_n (vid_rst_n),
      .cx    (cx),
      .cy    (cy),
      .sel   (c_pattern),
      .solid (c_solid),
      .r     (pat_r),
      .g     (pat_g),
      .b     (pat_b),
      .frames(pat_frames)
  );

  localparam logic [12:0] AUD_DIV = 13'd1546;  // 74.25 MHz / 48 kHz =
  localparam logic [7:0] AUD_FRAC = 8'd224;  // 1546 + 224/256

  logic [15:0] audio_l, audio_r;
  logic sample_stb;
  ku5p_tone u_tone (
      .clk       (clk_pix),
      .rst_n     (vid_rst_n),
      .div_max   (AUD_DIV),
      .div_frac  (AUD_FRAC),
      .en        (c_aud_en),
      .mute_l    (c_mute_l),
      .mute_r    (c_mute_r),
      .inc_l     (c_inc_l),
      .inc_r     (c_inc_r),
      .amp_l     (c_amp[15:0]),
      .amp_r     (c_amp[31:16]),
      .audio_l   (audio_l),
      .audio_r   (audio_r),
      .sample_stb(sample_stb)
  );

  // CEA-861 VIC 4 timing: the encoder puts HSYNC at pixel h_active +
  // h_sync_off (1390) and VSYNC with it; ku5p_hdmi_tb checks this on the
  // decoded lanes.
  logic [9:0] tmds_r, tmds_g, tmds_b;
  // The SPD InfoFrame: a sink lists this source as "hh ku5p_board".
  hdmi_encoder #(
      .SPD_VENDOR ("hh"),
      .SPD_PRODUCT("ku5p_board")
  ) u_enc (
      .clk_pix     (clk_pix),
      .rst_n       (vid_rst_n),
      .h_active    (H_ACTIVE),
      .v_active    (V_ACTIVE),
      .h_total     (H_TOTAL),
      .v_total     (V_TOTAL),
      .h_sync_off  (12'd110),
      .h_sync_wid  (12'd40),
      .v_sync_off  (12'd5),
      .v_sync_wid  (12'd5),
      .h_pol       (1'b1),
      .v_pol       (1'b1),
      .di_npackets (5'd10),
      .vic         (8'd4),
      .aud_div_max (AUD_DIV),
      .aud_div_frac(AUD_FRAC),
      .cx          (cx),
      .cy          (cy),
      .rgb_r       (pat_r),
      .rgb_g       (pat_g),
      .rgb_b       (pat_b),
      .audio_l     (audio_l),
      .audio_r     (audio_r),
      .aud_rate    (2'd0),
      .aud_depth   (2'd0),
      .tmds_r      (tmds_r),
      .tmds_g      (tmds_g),
      .tmds_b      (tmds_b)
  );

  // =========================================================================
  // Serializers: D0 blue, D1 green, D2 red, then the clock lane
  // =========================================================================
  wire [9:0] lane_sym[4];
  assign lane_sym[0] = tmds_b;
  assign lane_sym[1] = tmds_g;
  assign lane_sym[2] = tmds_r;
  assign lane_sym[3] = 10'b1111100000;

  logic [3:0] lane_aligned, lane_slip;
  genvar gl;
  for (gl = 0; gl < 4; gl++) begin : g_lane
    hdmi_serializer_us u_ser (
        .clk_pix   (clk_pix),
        .rst_pix_n (pix_rst_n),
        .parallel  (lane_sym[gl]),
        .clk_word  (clk_word),
        .rst_word_n(word_rst_n),
        .clk_bit   (clk_bit),
        .serial    (tmds[gl]),
        .aligned   (lane_aligned[gl]),
        .slip      (lane_slip[gl])
    );
  end

  always_ff @(posedge clk_word) begin
    aligned_w <= &lane_aligned;
    slip_w    <= |lane_slip;
  end

  logic _unused;
  assign _unused = ^{pat_frames, sample_stb};

endmodule

`default_nettype wire
