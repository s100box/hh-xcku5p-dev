// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_gt_userclk -- one transceiver lane's receive user clocks, from that
// lane's own recovered clock (RXOUTCLK): RXUSRCLK = RXOUTCLK and RXUSRCLK2 =
// RXOUTCLK / 2 (the 64-bit user width over the 32-bit internal one, or 128
// over 64), each through a BUFG_GT, cleared together so their edges line up.
// `active` rises in the RXUSRCLK2 domain once the buffers run, as the
// Wizard's own helper's does.
//
// One per lane, so each lane's receive logic runs on the clock of whatever
// drives that lane, and a lane with nothing plugged in clocks only itself.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_gt_userclk (
    input  wire logic srcclk,   // the lane's RXOUTCLK
    input  wire logic reset,    // held while the lane's PMA is in reset
    output logic      usrclk,
    output logic      usrclk2,
    output logic      active
);
  BUFG_GT #(
      .SIM_DEVICE("ULTRASCALE_PLUS")
  ) u_usrclk (
      .I      (srcclk),
      .CE     (1'b1),
      .CEMASK (1'b0),
      .CLR    (reset),
      .CLRMASK(1'b0),
      .DIV    (3'd0),
      .O      (usrclk)
  );
  BUFG_GT #(
      .SIM_DEVICE("ULTRASCALE_PLUS")
  ) u_usrclk2 (
      .I      (srcclk),
      .CE     (1'b1),
      .CEMASK (1'b0),
      .CLR    (reset),
      .CLRMASK(1'b0),
      .DIV    (3'd1),
      .O      (usrclk2)
  );

  (* ASYNC_REG = "TRUE" *) logic act_m, act_s;
  always_ff @(posedge usrclk2 or posedge reset) begin
    if (reset) begin
      act_m <= 1'b0;
      act_s <= 1'b0;
    end else begin
      act_m <= 1'b1;
      act_s <= act_m;
    end
  end
  assign active = act_s;
endmodule

`default_nettype wire
