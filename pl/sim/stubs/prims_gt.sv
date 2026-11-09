// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
// Behavioral BUFG_GT for the benches: O follows I divided by DIV + 1, for
// DIV = 0, 1, 3 or 7 only (other values divide by DIV + 1 rounded down to
// even), held low while CLR is high; CE is ignored. Enough for
// ku5p_gt_userclk.
`timescale 1ns / 1ps
`default_nettype none

module BUFG_GT #(
    parameter SIM_DEVICE = "ULTRASCALE_PLUS"
) (
    input  wire       I,
    input  wire       CE,
    input  wire       CEMASK,
    input  wire       CLR,
    input  wire       CLRMASK,
    input  wire [2:0] DIV,
    output reg        O
);
  integer n = 0;
  initial O = 1'b0;
  always @(I or CLR) begin
    if (CLR && !CLRMASK) begin
      O = 1'b0;
      n = 0;
    end else if (DIV == 3'd0) O = I;
    else if (I) begin
      // one output edge every (DIV + 1) / 2 input rising edges
      n = n + 1;
      if (n >= (DIV + 1) / 2) begin
        O = ~O;
        n = 0;
      end
    end
  end
endmodule

`default_nettype wire
