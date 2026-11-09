// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// Simulation models of the Xilinx primitives the Ethernet uses (through
// ../hh-emac/rtl/phy/emac_gmii_xilinx.sv): BUFG and ODDRE1. Behavioral only;
// ports and names match the UltraScale+ library.
//
// Each module is guarded by KU5P_PRIM_<NAME>, so a bench that also compiles
// another area's stub file defining the same primitive under the same guard
// gets one copy.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

`ifndef KU5P_PRIM_BUFG
`define KU5P_PRIM_BUFG
module BUFG (
    input  wire I,
    output wire O
);
  assign O = I;
endmodule
`endif

`ifndef KU5P_PRIM_ODDRE1
`define KU5P_PRIM_ODDRE1
// Same-edge output DDR: D1 and D2 are captured on C's rising edge, D1 is
// presented while C is high and D2 while it is low; SR (active high) forces
// Q to SRVAL. IS_C_INVERTED only swaps the output phase here: capture stays
// on the rising edge (emac_gmii_xilinx leaves every IS_* at 0).
module ODDRE1 #(
    parameter [0:0] IS_C_INVERTED  = 1'b0,
    parameter [0:0] IS_D1_INVERTED = 1'b0,
    parameter [0:0] IS_D2_INVERTED = 1'b0,
    parameter       SIM_DEVICE     = "ULTRASCALE_PLUS",
    parameter [0:0] SRVAL          = 1'b0
) (
    output wire Q,
    input  wire C,
    input  wire D1,
    input  wire D2,
    input  wire SR
);
  reg d1_q = 1'b0, d2_q = 1'b0;
  always @(posedge C) begin
    d1_q <= D1 ^ IS_D1_INVERTED;
    d2_q <= D2 ^ IS_D2_INVERTED;
  end
  assign Q = SR ? SRVAL : ((C ^ IS_C_INVERTED) ? d1_q : d2_q);
endmodule
`endif

`default_nettype wire
