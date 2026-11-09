// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_hdmi_clocks -- the HDMI pixel, word and bit clocks for 1280x720p60,
// exact, from the board's only single-ended oscillator (50 MHz, E18).
//
// hdmi_serializer_us needs all three clocks phase-locked off one VCO with
// integer dividers, so the VCO must be n x 371.25 MHz: 1113.75 or 1485 in the
// MMCME4's range. From 50 MHz, 1485 needs M = 148.5 (above the 128 maximum)
// and 1113.75 needs a fractional M = 111.375 at a 10 MHz PFD, the floor of
// the range, on a 371 MHz serial clock. So two MMCMs are cascaded through a
// BUFG, every divider an integer:
//
//   u_mmcm_ref   50 MHz  D=1  M=27  VCO 1350     CLKOUT0 /50  ->  27 MHz
//   u_mmcm_tmds  27 MHz  D=1  M=55  VCO 1485     CLKOUT0 /20  ->  74.25 MHz pixel
//                                                CLKOUT1 /16  ->  92.8125 MHz word
//                                                CLKOUT2 /4   -> 371.25 MHz bit
//
// The three outputs share rising edges every 80 VCO periods (4 pixel = 5 word
// = 20 bit). All values are within the UltraScale+ -2 MMCM ranges (DS922);
// the simulation model (pl/sim/stubs/prims_hdmi.sv) checks the parameters the
// instances carry. Feedback is internal (nothing needs deskew). u_mmcm_tmds
// is held in reset until u_mmcm_ref locks; `locked` (both) is asynchronous to
// every clock, so each domain synchronizes it. The top buffers the 50 MHz pin
// once and shares that BUFG with the register clock's MMCM.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_hdmi_clocks (
    input  wire logic clk_50,    // 50 MHz reference (buffered by the top)
    input  wire logic rst,       // asynchronous, active high: reset both MMCMs
    output logic      clk_pix,   // 74.25 MHz
    output logic      clk_word,  // 92.8125 MHz  (pixel x 5/4)
    output logic      clk_bit,   // 371.25 MHz   (pixel x 5)
    output logic      locked     // both MMCMs locked (asynchronous)
);

  // ---- stage 1: 50 -> 27 MHz --------------------------------------------------
  logic fb_ref, clk27_raw, clk27, locked_ref;

  MMCME4_BASE #(
      .BANDWIDTH         ("OPTIMIZED"),
      .CLKIN1_PERIOD     (20.000),
      .DIVCLK_DIVIDE     (1),
      .CLKFBOUT_MULT_F   (27.000),
      .CLKFBOUT_PHASE    (0.000),
      .CLKOUT0_DIVIDE_F  (50.000),
      .CLKOUT0_DUTY_CYCLE(0.500),
      .CLKOUT0_PHASE     (0.000),
      .STARTUP_WAIT      ("FALSE")
  ) u_mmcm_ref (
      .CLKIN1   (clk_50),
      .CLKFBIN  (fb_ref),
      .CLKFBOUT (fb_ref),
      .CLKFBOUTB(),
      .CLKOUT0  (clk27_raw),
      .CLKOUT0B (),
      .CLKOUT1  (),
      .CLKOUT1B (),
      .CLKOUT2  (),
      .CLKOUT2B (),
      .CLKOUT3  (),
      .CLKOUT3B (),
      .CLKOUT4  (),
      .CLKOUT5  (),
      .CLKOUT6  (),
      .LOCKED   (locked_ref),
      .PWRDWN   (1'b0),
      .RST      (rst)
  );

  BUFG u_bufg_27 (
      .I(clk27_raw),
      .O(clk27)
  );

  // ---- stage 2: 27 MHz -> VCO 1485 -> pixel / word / bit --------------------
  logic fb_tmds, pix_raw, word_raw, bit_raw, locked_tmds;

  MMCME4_BASE #(
      .BANDWIDTH         ("OPTIMIZED"),
      .CLKIN1_PERIOD     (37.037),
      .DIVCLK_DIVIDE     (1),
      .CLKFBOUT_MULT_F   (55.000),
      .CLKFBOUT_PHASE    (0.000),
      .CLKOUT0_DIVIDE_F  (20.000),
      .CLKOUT0_DUTY_CYCLE(0.500),
      .CLKOUT0_PHASE     (0.000),
      .CLKOUT1_DIVIDE    (16),
      .CLKOUT1_DUTY_CYCLE(0.500),
      .CLKOUT1_PHASE     (0.000),
      .CLKOUT2_DIVIDE    (4),
      .CLKOUT2_DUTY_CYCLE(0.500),
      .CLKOUT2_PHASE     (0.000),
      .STARTUP_WAIT      ("FALSE")
  ) u_mmcm_tmds (
      .CLKIN1   (clk27),
      .CLKFBIN  (fb_tmds),
      .CLKFBOUT (fb_tmds),
      .CLKFBOUTB(),
      .CLKOUT0  (pix_raw),
      .CLKOUT0B (),
      .CLKOUT1  (word_raw),
      .CLKOUT1B (),
      .CLKOUT2  (bit_raw),
      .CLKOUT2B (),
      .CLKOUT3  (),
      .CLKOUT3B (),
      .CLKOUT4  (),
      .CLKOUT5  (),
      .CLKOUT6  (),
      .LOCKED   (locked_tmds),
      .PWRDWN   (1'b0),
      .RST      (rst | ~locked_ref)
  );

  BUFG u_bufg_pix (
      .I(pix_raw),
      .O(clk_pix)
  );
  BUFG u_bufg_word (
      .I(word_raw),
      .O(clk_word)
  );
  BUFG u_bufg_bit (
      .I(bit_raw),
      .O(clk_bit)
  );

  assign locked = locked_ref & locked_tmds;

endmodule

`default_nettype wire
