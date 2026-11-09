// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_video_pattern -- 1280x720 test patterns with documented pixels, so a
// capture (e.g. from an ADV7611 receiver) can be checked exactly.
//
// Input is the raster position (cx, cy), blanking included; output is that
// pixel's RGB one clock later, the one-pixel lag hh-hdmi's hdmi_encoder
// expects. Outside the active area (cx >= 1280 or cy >= 720) it is black.
// x = cx, y = cy below; colors are {R, G, B} in hex.
//
// Frame tick: the clock with (cx, cy) = (0, 720), the first blanking line,
// so a frame never changes under the raster. `frames` counts ticks since
// reset: 0 while the first frame is drawn.
//
// sel 0  BARS, the same layout as the hh-rk-zynq7100-dev design's pattern.
//        First match wins:
//          border  x = 0, x = 1279, y = 0 or y = 719:        FFFFFF
//          bars    y < 480: bar = x / 160 (0..7), color
//                  {bar[2], bar[1], bar[0]} ? FF : 00 per channel:
//                  0 black  x 0..159      4 red      x 640..799
//                  1 blue   x 160..319    5 magenta  x 800..959
//                  2 green  x 320..479    6 yellow   x 960..1119
//                  3 cyan   x 480..639    7 white    x 1120..1279
//          moving  480 <= y < 600, bx <= x < bx + 64:          FFC000
//                  bx = frames mod 1217 (one pixel per frame, 0..1216)
//          ramp    y >= 600: gray floor(x * 255 / 1280)  (0 at x = 0,
//                  254 at x = 1275..1279)
//          else    (480 <= y < 600 outside the bar):           101010
// sel 1  RAMP: gray floor(x / 5), every row: 00 at x = 0..4, 01 at x = 5,
//        FF at x = 1275..1279; each level exactly 5 pixels wide.
// sel 2  CHECKER: 16x16 squares, FFFFFF where (x/16 + y/16) is odd, else
//        000000; (0,0) is black, (16,0) and (0,16) white.
// sel 3  SOLID: every active pixel = `solid` ({R, G, B}).
// sel 4  MOVING BOX, black background, first match wins:
//          strip   y < 8, x < 256: 32 cells of 8 pixels showing `frames`,
//                  MSB first: cell c = x / 8 is FFFFFF if frames[31 - c]
//                  is 1, else 404040
//          box     64x64 of FFFFFF at bx <= x < bx + 64, by <= y < by + 64,
//                  bx = 4 * (frames mod 305) (0..1216), by = 2 * (frames
//                  mod 329) (0..656)
// sel 5-7 black.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_video_pattern (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic [11:0] cx,
    input  wire logic [11:0] cy,
    input  wire logic [ 2:0] sel,
    input  wire logic [23:0] solid,  // {R, G, B}
    output logic      [ 7:0] r,
    output logic      [ 7:0] g,
    output logic      [ 7:0] b,
    output logic      [31:0] frames
);

  localparam logic [11:0] H_ACT = 12'd1280;
  localparam logic [11:0] V_ACT = 12'd720;

  // ---- per-frame state -----------------------------------------------------
  logic [11:0] bar_x;     // sel 0: 0..1216, +1 per frame
  logic [11:0] box_x;     // sel 4: 0..1216, +4 per frame
  logic [11:0] box_y;     // sel 4: 0..656,  +2 per frame
  wire tick = (cx == 12'd0) && (cy == V_ACT);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      frames <= 32'd0;
      bar_x  <= 12'd0;
      box_x  <= 12'd0;
      box_y  <= 12'd0;
    end else if (tick) begin
      frames <= frames + 32'd1;
      bar_x  <= (bar_x >= 12'd1216) ? 12'd0 : bar_x + 12'd1;
      box_x  <= (box_x >= 12'd1216) ? 12'd0 : box_x + 12'd4;
      box_y  <= (box_y >= 12'd656) ? 12'd0 : box_y + 12'd2;
    end
  end

  // ---- pixel functions (constants folded: no dividers) ----------------------
  wire  [11:0] x = cx;
  wire  [11:0] y = cy;
  wire         active = (x < H_ACT) && (y < V_ACT);

  // floor(x * 255 / 1280) = (x * 13056) >> 16 exactly (255 * 65536 / 1280 is
  // the integer 13056). floor(x / 5) = (x * 13108) >> 16 for x < 1280: the
  // error 1279 * (13108/65536 - 1/5) < 0.016 never crosses an integer, as
  // frac(x/5) <= 0.8.
  wire  [25:0] ramp_rk_w = x * 26'd13056;
  wire  [25:0] ramp5_w = x * 26'd13108;
  wire  [ 7:0] ramp_rk = ramp_rk_w[23:16];
  wire  [ 7:0] ramp5 = ramp5_w[23:16];

  logic [ 2:0] bar;
  always_comb begin
    if (x >= 12'd1120) bar = 3'd7;
    else if (x >= 12'd960) bar = 3'd6;
    else if (x >= 12'd800) bar = 3'd5;
    else if (x >= 12'd640) bar = 3'd4;
    else if (x >= 12'd480) bar = 3'd3;
    else if (x >= 12'd320) bar = 3'd2;
    else if (x >= 12'd160) bar = 3'd1;
    else bar = 3'd0;
  end

  wire border = (x == 12'd0) || (x == H_ACT - 12'd1) || (y == 12'd0) || (y == V_ACT - 12'd1);
  wire in_move = (y >= 12'd480) && (y < 12'd600) && (x >= bar_x) && (x < bar_x + 12'd64);
  wire in_box = (x >= box_x) && (x < box_x + 12'd64) && (y >= box_y) && (y < box_y + 12'd64);
  wire in_strip = (y < 12'd8) && (x < 12'd256);
  wire strip_bit = frames[5'd31-x[7:3]];
  wire [23:0] bar_rgb = {{8{bar[2]}}, {8{bar[1]}}, {8{bar[0]}}};
  wire chk_white = x[4] ^ y[4];

  logic [23:0] rgb;
  always_comb begin
    rgb = 24'h000000;
    if (active) begin
      case (sel)
        3'd0: begin
          if (border) rgb = 24'hFFFFFF;
          else if (y < 12'd480) rgb = bar_rgb;
          else if (in_move) rgb = 24'hFFC000;
          else if (y >= 12'd600) rgb = {3{ramp_rk}};
          else rgb = 24'h101010;
        end
        3'd1:    rgb = {3{ramp5}};
        3'd2:    rgb = chk_white ? 24'hFFFFFF : 24'h000000;
        3'd3:    rgb = solid;
        3'd4: begin
          if (in_strip) rgb = strip_bit ? 24'hFFFFFF : 24'h404040;
          else if (in_box) rgb = 24'hFFFFFF;
          else rgb = 24'h000000;
        end
        default: rgb = 24'h000000;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) {r, g, b} <= 24'h000000;
    else {r, g, b} <= rgb;
  end

endmodule

`default_nettype wire
