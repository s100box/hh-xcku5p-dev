// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_sys_regs -- the system block at 0x00_0000: identity, build stamp,
// scratch, uptime, status. Acked one cycle after req; other offsets read 0.
//
//   0x00 ID         RO 32'h4B55_3550 ("KU5P")
//   0x04 VERSION    RO the VERSION parameter
//   0x08 USR_ACCESS RO USR_ACCESSE2 DATA; with BITSTREAM.CONFIG.USR_ACCESS
//                      TIMESTAMP it is the build time, ddddd MMMM yyyyyy hhhhh
//                      mmmmmm ssssss (day in [31:27] ... seconds in [5:0])
//   0x0C SCRATCH    RW
//   0x10 UPTIME_MS  RO milliseconds since rst_n released (wraps)
//   0x14 STATUS        [15:0] RO status_in, two-flop synchronized (the top's
//                      status bits; SPEC.md lists them)
//                      [16] W1C bus timeout sticky  [17] W1C bus unmapped
//                      sticky (both live in ku5p_bus_decode)
//   0x18 STATUS2    RO status2_in, synchronized as above
//   0x1C CYCLES     RO free-running clk cycle count (wraps): two reads time an
//                      operation to 10 ns, or measure clk against the host
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_sys_regs #(
    parameter int unsigned CLK_HZ = 100_000_000,
    parameter logic [31:0] VERSION = 32'h0001_0000
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 7:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    input wire logic [15:0] status_in,  // asynchronous
    input wire logic [31:0] status2_in, // asynchronous

    // the decoder's stickies and their clears
    input  wire logic bus_timeout_sticky,
    input  wire logic bus_unmapped_sticky,
    output logic      bus_timeout_clr,
    output logic      bus_unmapped_clr
);

  localparam logic [31:0] ID = 32'h4B55_3550;
  localparam int unsigned MS_CYCLES = CLK_HZ / 1000;

  // ---- USR_ACCESSE2 ----------------------------------------------------------
  // DATA is constant once the device is configured, so it is registered into
  // clk as a static value, with no synchronizer and no timing constraint.
  logic [31:0] usr_data;
  logic [31:0] usr_q;

  USR_ACCESSE2 u_usr_access (
      .CFGCLK   (),
      .DATA     (usr_data),
      .DATAVALID()
  );

  always_ff @(posedge clk) usr_q <= usr_data;

  // ---- synchronizers -------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [15:0] st_m, st_s;
  (* ASYNC_REG = "TRUE" *) logic [31:0] st2_m, st2_s;

  always_ff @(posedge clk) begin
    st_m  <= status_in;
    st_s  <= st_m;
    st2_m <= status2_in;
    st2_s <= st2_m;
  end

  // ---- counters ------------------------------------------------------------
  logic [31:0] scratch;
  logic [31:0] uptime_ms;
  logic [31:0] ms_div;
  logic [31:0] cycles;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      uptime_ms <= 32'd0;
      ms_div    <= 32'd0;
      cycles    <= 32'd0;
    end else begin
      cycles <= cycles + 32'd1;
      if (ms_div == MS_CYCLES - 1) begin
        ms_div    <= 32'd0;
        uptime_ms <= uptime_ms + 32'd1;
      end else begin
        ms_div <= ms_div + 32'd1;
      end
    end
  end

  // ---- bus -----------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack              <= 1'b0;
      rdata            <= 32'd0;
      scratch          <= 32'd0;
      bus_timeout_clr  <= 1'b0;
      bus_unmapped_clr <= 1'b0;
    end else begin
      ack              <= req;
      bus_timeout_clr  <= 1'b0;
      bus_unmapped_clr <= 1'b0;
      if (req && we) begin
        case (addr[7:2])
          6'h03:   scratch <= wdata;
          6'h05: begin
            bus_timeout_clr  <= wdata[16];
            bus_unmapped_clr <= wdata[17];
          end
          default: ;
        endcase
      end
      if (req) begin
        case (addr[7:2])
          6'h00:   rdata <= ID;
          6'h01:   rdata <= VERSION;
          6'h02:   rdata <= usr_q;
          6'h03:   rdata <= scratch;
          6'h04:   rdata <= uptime_ms;
          6'h05:   rdata <= {14'd0, bus_unmapped_sticky, bus_timeout_sticky, st_s};
          6'h06:   rdata <= st2_s;
          6'h07:   rdata <= cycles;
          default: rdata <= 32'd0;
        endcase
      end
    end
  end

endmodule

`default_nettype wire
