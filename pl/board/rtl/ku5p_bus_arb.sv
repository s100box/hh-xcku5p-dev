// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_bus_arb -- two register-bus masters (the two UART bridges) onto one
// bus (ku5p_bus_decode).
//
// A master raises mN_lock to ask for the bus and keeps it high for a whole
// command; mN_gnt says it owns the bus, and it issues requests only while
// granted. The grant is held until the owner drops its lock AND its last
// request has been acknowledged, so a multi-word command is never
// interleaved with the other master's, and a master that drops lock early
// cannot hand the other one an ack that is not its own.
//
// When both masters are waiting, the one that did NOT have the previous
// grant wins (round robin), so neither can starve the other by re-locking
// the cycle after it releases.
//
// Requests, acknowledges and the decoder's timeout flag pass straight
// through (no added latency): s_req is the owner's mN_req, and s_ack /
// s_timeout go back only to the owner. The grant appears the cycle after
// lock rises and falls the cycle after the release condition.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_bus_arb #(
    parameter int unsigned AW = 24
) (
    input wire logic clk,
    input wire logic rst_n,

    // master 0 (UART1 bridge)
    input  wire logic          m0_lock,
    output logic               m0_gnt,
    input  wire logic          m0_req,
    input  wire logic          m0_we,
    input  wire logic [AW-1:0] m0_addr,
    input  wire logic [  31:0] m0_wdata,
    output logic               m0_ack,
    output logic      [  31:0] m0_rdata,
    output logic               m0_timeout,

    // master 1 (UART2 bridge)
    input  wire logic          m1_lock,
    output logic               m1_gnt,
    input  wire logic          m1_req,
    input  wire logic          m1_we,
    input  wire logic [AW-1:0] m1_addr,
    input  wire logic [  31:0] m1_wdata,
    output logic               m1_ack,
    output logic      [  31:0] m1_rdata,
    output logic               m1_timeout,

    // to the decoder
    output logic               s_req,
    output logic               s_we,
    output logic      [AW-1:0] s_addr,
    output logic      [  31:0] s_wdata,
    input  wire logic          s_ack,
    input  wire logic [  31:0] s_rdata,
    input  wire logic          s_timeout
);

  logic busy;  // a master owns the bus
  logic owner;  // which one
  logic last;  // which one had the previous grant
  logic pend;  // the owner has a request outstanding

  wire  owner_lock = owner ? m1_lock : m0_lock;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      busy  <= 1'b0;
      owner <= 1'b0;
      last  <= 1'b1;  // so master 0 wins the first tie
      pend  <= 1'b0;
    end else begin
      if (s_req) pend <= 1'b1;
      else if (s_ack) pend <= 1'b0;

      if (!busy) begin
        if (m0_lock && m1_lock) begin
          owner <= ~last;
          last  <= ~last;
          busy  <= 1'b1;
        end else if (m0_lock) begin
          owner <= 1'b0;
          last  <= 1'b0;
          busy  <= 1'b1;
        end else if (m1_lock) begin
          owner <= 1'b1;
          last  <= 1'b1;
          busy  <= 1'b1;
        end
      end else if (!owner_lock && !pend && !s_req) begin
        busy <= 1'b0;
      end
    end
  end

  assign m0_gnt     = busy && !owner;
  assign m1_gnt     = busy && owner;

  assign s_req      = owner ? (m1_gnt && m1_req) : (m0_gnt && m0_req);
  assign s_we       = owner ? m1_we : m0_we;
  assign s_addr     = owner ? m1_addr : m0_addr;
  assign s_wdata    = owner ? m1_wdata : m0_wdata;

  assign m0_ack     = busy && !owner && s_ack;
  assign m1_ack     = busy && owner && s_ack;
  assign m0_timeout = m0_ack && s_timeout;
  assign m1_timeout = m1_ack && s_timeout;
  assign m0_rdata   = s_rdata;
  assign m1_rdata   = s_rdata;

endmodule

`default_nettype wire
