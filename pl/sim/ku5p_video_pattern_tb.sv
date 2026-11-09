// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_video_pattern_tb -- every pixel of every pattern, and the documented
// edge pixels as literals.
//
// The bench drives (cx, cy) itself and reads the pixel one clock later.
// Checked:
//   - every active pixel of all five patterns (and black for sel 5) against
//     a reference written here from the RTL header's text with / and mod, at
//     frame 0, and patterns 0 and 4 again at frames 7 and 2433 (moving bar,
//     box, strip moved);
//   - a list of edge pixels as literal colors (x = 0 border, x = 159 black,
//     x = 160 blue, ... the ramp's first and last levels, checker corners,
//     the strip's cells, the box's corners);
//   - blanking is black for every sel 0-7 (samples along one line at
//     cx >= 1280, and one pixel on each of 30 rows at cy >= 720);
//   - the frame tick advances only at (0, 720); the moving bar wraps from
//     1216 to 0 (1217 ticks), the box from 1216 to 0 (305 ticks);
//   - the pixel for (cx, cy) is on r/g/b one clock after they are
//     presented (a longer lag fails every compare; a combinational output
//     would not).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_video_pattern_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_n = 1'b0;
  logic [11:0] cx = 12'd0, cy = 12'd0;
  logic [ 2:0] sel = 3'd0;
  logic [23:0] solid = 24'h123456;
  wire [7:0] r, g, b;
  wire [31:0] frames;

  ku5p_video_pattern dut (
      .clk   (clk),
      .rst_n (rst_n),
      .cx    (cx),
      .cy    (cy),
      .sel   (sel),
      .solid (solid),
      .r     (r),
      .g     (g),
      .b     (b),
      .frames(frames)
  );

  integer errors = 0;

  // ---- reference, from ku5p_video_pattern's header --------------------------
  function automatic logic [23:0] ref_px(input integer s, input integer x, input integer y,
                                         input integer f, input logic [23:0] sol);
    integer bar, bx, by, gray, c;
    if (x >= 1280 || y >= 720) return 24'h000000;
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

  // ---- drive a position; the pixel is on r/g/b after the next edge -------------------
  task automatic px(input integer x, input integer y, output logic [23:0] got);
    cx <= 12'(x);
    cy <= 12'(y);
    @(posedge clk);
    #1;
    // cx/cy were sampled at this edge; the registered pixel appears now.
    got = {r, g, b};
  endtask

  // Stream a whole active frame; compare with the reference.
  task automatic check_frame(input integer s, input integer f);
    integer x, y, bad, px_n;
    logic [23:0] want;
    bad  = 0;
    px_n = 0;
    sel <= 3'(s);
    @(posedge clk);
    for (y = 0; y < 720; y++) begin
      for (x = 0; x < 1280; x++) begin
        // Present (x, y); the edge samples it and the pixel is out 1 ns later.
        cx <= 12'(x);
        cy <= 12'(y);
        @(posedge clk);
        #1;
        want = ref_px(s, x, y, f, solid);
        if ({r, g, b} !== want) begin
          if (bad < 4)
            $display(
                "ku5p_video_pattern_tb: FAIL sel %0d frame %0d (%0d,%0d) = %06h, expected %06h",
                s,
                f,
                x,
                y,
                {
                  r, g, b
                },
                want
            );
          bad = bad + 1;
        end
        px_n = px_n + 1;
      end
    end
    if (bad != 0) errors = errors + 1;
    if (px_n != 1280 * 720) begin
      $display("ku5p_video_pattern_tb: FAIL sel %0d checked %0d pixels", s, px_n);
      errors = errors + 1;
    end
  endtask

  task automatic expect_px(input integer s, input integer x, input integer y,
                           input logic [23:0] want, input string what);
    logic [23:0] got;
    sel <= 3'(s);
    px(x, y, got);
    if (got !== want) begin
      $display("ku5p_video_pattern_tb: FAIL sel %0d (%0d,%0d) %s = %06h, expected %06h", s, x, y,
               what, got, want);
      errors = errors + 1;
    end
  endtask

  task automatic ticks(input integer n);
    repeat (n) begin
      cx <= 12'd0;
      cy <= 12'd720;
      @(posedge clk);
    end
    cx <= 12'd5;
    cy <= 12'd5;
    @(posedge clk);
  endtask

  integer s, f0, x, y, bad;
  logic [23:0] got;
  initial begin
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    @(posedge clk);

    // ---- literal edge pixels, frame 0 ----------------------------------------------
    expect_px(0, 0, 0, 24'hFFFFFF, "border corner");
    expect_px(0, 1, 1, 24'h000000, "bar 0 black");
    expect_px(0, 159, 1, 24'h000000, "last black");
    expect_px(0, 160, 1, 24'h0000FF, "first blue");
    expect_px(0, 319, 240, 24'h0000FF, "last blue");
    expect_px(0, 320, 240, 24'h00FF00, "first green");
    expect_px(0, 480, 240, 24'h00FFFF, "first cyan");
    expect_px(0, 640, 240, 24'hFF0000, "first red");
    expect_px(0, 800, 240, 24'hFF00FF, "first magenta");
    expect_px(0, 960, 240, 24'hFFFF00, "first yellow");
    expect_px(0, 1119, 240, 24'hFFFF00, "last yellow");
    expect_px(0, 1120, 240, 24'hFFFFFF, "first white");
    expect_px(0, 1278, 479, 24'hFFFFFF, "white bar");
    expect_px(0, 1279, 300, 24'hFFFFFF, "right border");
    expect_px(0, 500, 0, 24'hFFFFFF, "top border");
    expect_px(0, 500, 719, 24'hFFFFFF, "bottom border");
    expect_px(0, 1, 480, 24'hFFC000, "moving bar at bx=0");
    expect_px(0, 63, 599, 24'hFFC000, "moving bar last");
    expect_px(0, 64, 480, 24'h101010, "after the moving bar");
    expect_px(0, 0, 480, 24'hFFFFFF, "border over the bar");
    expect_px(0, 1, 600, 24'h000000, "ramp start");
    expect_px(0, 640, 650, 24'h7F7F7F, "ramp middle");
    expect_px(0, 1275, 650, 24'hFEFEFE, "ramp end");
    expect_px(0, 1280, 100, 24'h000000, "h blank");
    expect_px(1, 4, 10, 24'h000000, "ramp5 0");
    expect_px(1, 5, 10, 24'h010101, "ramp5 1");
    expect_px(1, 1274, 719, 24'hFEFEFE, "ramp5 254");
    expect_px(1, 1275, 0, 24'hFFFFFF, "ramp5 255");
    expect_px(1, 1279, 300, 24'hFFFFFF, "ramp5 last");
    expect_px(2, 0, 0, 24'h000000, "checker origin");
    expect_px(2, 15, 15, 24'h000000, "checker 15,15");
    expect_px(2, 16, 0, 24'hFFFFFF, "checker 16,0");
    expect_px(2, 0, 16, 24'hFFFFFF, "checker 0,16");
    expect_px(2, 16, 16, 24'h000000, "checker 16,16");
    expect_px(2, 1279, 719, 24'hFFFFFF, "checker far corner");
    expect_px(3, 0, 0, 24'h123456, "solid");
    expect_px(3, 1279, 719, 24'h123456, "solid far corner");
    expect_px(3, 1280, 719, 24'h000000, "solid h blank");
    expect_px(3, 100, 720, 24'h000000, "solid v blank");
    expect_px(4, 0, 0, 24'h404040, "strip bit 31 = 0");
    expect_px(4, 255, 7, 24'h404040, "strip bit 0 = 0");
    expect_px(4, 0, 8, 24'hFFFFFF, "box at 0,0 below strip");
    expect_px(4, 63, 63, 24'hFFFFFF, "box corner");
    expect_px(4, 64, 63, 24'h000000, "right of box");
    expect_px(4, 63, 64, 24'h000000, "below box");
    expect_px(4, 256, 0, 24'h000000, "right of the strip, above nothing");
    expect_px(5, 100, 100, 24'h000000, "sel 5 black");

    // ---- whole frames at frame 0 ------------------------------------------------------
    for (s = 0; s <= 5; s++) check_frame(s, 0);
    if (frames !== 32'd0) begin
      $display("ku5p_video_pattern_tb: FAIL frames = %0d after drawing, ", frames,
               "expected 0 (tick only at (0,720))");
      errors = errors + 1;
    end

    // ---- 7 frames later ------------------------------------------------------------------
    ticks(7);
    if (frames !== 32'd7) begin
      $display("ku5p_video_pattern_tb: FAIL frames = %0d after 7 ticks", frames);
      errors = errors + 1;
    end
    expect_px(0, 7, 480, 24'hFFC000, "moving bar at bx=7");
    expect_px(0, 6, 480, 24'h101010, "left of the bar at bx=7");
    expect_px(0, 70, 480, 24'hFFC000, "bar end at bx=7");
    expect_px(0, 71, 480, 24'h101010, "after the bar at bx=7");
    expect_px(4, 255, 0, 24'hFFFFFF, "strip bit 0 = 1");
    expect_px(4, 247, 0, 24'hFFFFFF, "strip bit 1 = 1");
    expect_px(4, 239, 7, 24'hFFFFFF, "strip bit 2 = 1");
    expect_px(4, 231, 0, 24'h404040, "strip bit 3 = 0");
    expect_px(4, 232, 0, 24'hFFFFFF, "strip bit 2 starts at x=232");
    expect_px(4, 28, 14, 24'hFFFFFF, "box at (28,14)");
    expect_px(4, 27, 14, 24'h000000, "left of the box");
    expect_px(4, 28, 13, 24'h000000, "above the box");
    check_frame(0, 7);
    check_frame(4, 7);

    // ---- wraps -------------------------------------------------------------------------
    ticks(305 - 7);  // frames = 305: box back at (0, 2*305 mod 329)
    expect_px(4, 0, 610, 24'hFFFFFF, "box wrapped to x=0 (y=610)");
    expect_px(4, 1216, 606, 24'h000000, "box not at x=1216");
    ticks(1217 - 305);  // frames = 1217: moving bar back at 0
    expect_px(0, 1, 500, 24'hFFC000, "moving bar wrapped to 0");
    ticks(1216);  // frames = 2433 = 2*1217 - 1: bar at 1216
    expect_px(0, 1216, 500, 24'hFFC000, "moving bar at 1216");
    expect_px(0, 1215, 500, 24'h101010, "left of the bar at 1216");
    expect_px(0, 1278, 500, 24'hFFC000, "the bar's last visible column");
    check_frame(0, 2433);
    check_frame(4, 2433);

    // ---- blanking on every pattern -------------------------------------------------------
    for (s = 0; s < 8; s++) begin
      sel <= 3'(s);
      bad = 0;
      for (x = 1280; x < 1650; x += 7) begin
        px(x, 300, got);
        if (got !== 24'h000000) bad = bad + 1;
      end
      for (y = 720; y < 750; y++) begin
        px(y * 17 % 1650, y, got);
        if (got !== 24'h000000) bad = bad + 1;
      end
      if (bad != 0) begin
        $display("ku5p_video_pattern_tb: FAIL sel %0d: %0d blanking pixels not black", s, bad);
        errors = errors + 1;
      end
    end

    if (errors == 0)
      $display(
          "ku5p_video_pattern_tb: PASS (10 whole frames pixel-exact, edge pixels as documented, bar/box wrap, blanking black)"
      );
    else $display("ku5p_video_pattern_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
