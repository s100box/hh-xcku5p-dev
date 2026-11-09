// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// Simulation model of the one Xilinx primitive the infrastructure blocks use:
// USR_ACCESSE2, in ku5p_sys_regs. Behavioral only: ports and names match the
// UltraScale+ library, so the same RTL synthesizes against the real primitive.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

// USR_ACCESSE2: DATA is the 32-bit USR_ACCESS value from the bitstream. The
// model returns KU5P_USR_ACCESS_SIM (default 32'hC9A5_3A1C, an arbitrary
// pattern with no repeated byte, so a byte-lane mistake shows) and holds
// DATAVALID high; CFGCLK is not modeled.
`ifndef KU5P_USR_ACCESS_SIM
`define KU5P_USR_ACCESS_SIM 32'hC9A5_3A1C
`endif

module USR_ACCESSE2 (
    output wire        CFGCLK,
    output wire [31:0] DATA,
    output wire        DATAVALID
);
  assign CFGCLK    = 1'b0;
  assign DATA      = `KU5P_USR_ACCESS_SIM;
  assign DATAVALID = 1'b1;
endmodule

`default_nettype wire
