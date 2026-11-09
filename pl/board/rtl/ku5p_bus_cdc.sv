// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_bus_cdc -- carries one register-bus request from the register clock
// (s_clk) to a slave in another clock (m_clk), and its acknowledge back.
//
// Toggle handshake: s_req flips req_tgl; the far side sees the flip through a
// two-flop synchronizer and issues a one-cycle m_req. The slave's m_ack
// captures m_rdata and flips ack_tgl, which comes back the same way. The
// address, write data and direction are held in s_clk registers for the whole
// exchange (the bus contract already holds them until ack), so the far side
// samples them only after the synchronized toggle says they are stable -- no
// multi-bit value crosses unguarded. Read data likewise is held in an m_clk
// register until the next request.
//
// The register-bus decoder times a request out after 65,536 s_clk cycles, so
// a far domain whose clock is dead (no Ethernet link, GTY in reset) cannot
// hang the host. A request abandoned that way is still in flight here, so
// while it is, a new request is NOT launched (the decoder times it out too),
// and the late acknowledge of the abandoned one is swallowed rather than
// being taken as the answer to a later request.
//
// Either reset clears both sides asynchronously, with release synchronized
// separately to each clock. This also captures a reset pulse while a clock
// is stopped, so the two toggle pairs always restart together. Resetting one side alone would
// otherwise leave the toggles out of step, replaying the last request or
// producing an acknowledge nobody asked for. A request abandoned by the reset
// is never acknowledged; the decoder times it out. A stopped domain remains
// in reset until its clock resumes and its two-stage release has completed.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_bus_cdc #(
    parameter int unsigned AW = 12
) (
    // register-clock side (slave port of the bus)
    input  wire logic          s_clk,
    input  wire logic          s_rst_n,
    input  wire logic          s_req,
    input  wire logic          s_we,
    input  wire logic [AW-1:0] s_addr,
    input  wire logic [  31:0] s_wdata,
    output logic               s_ack,
    output logic      [  31:0] s_rdata,

    // far side (master port toward the slave)
    input  wire logic          m_clk,
    input  wire logic          m_rst_n,
    output logic               m_req,
    output logic               m_we,
    output logic      [AW-1:0] m_addr,
    output logic      [  31:0] m_wdata,
    input  wire logic          m_ack,
    input  wire logic [  31:0] m_rdata
);

  // ---- s_clk: launch ------------------------------------------------------
  logic          req_tgl;
  logic          hold_we;
  logic [AW-1:0] hold_addr;
  logic [  31:0] hold_wdata;
  (* ASYNC_REG = "TRUE" *)logic [   1:0] ack_sync;
  logic          ack_seen;
  logic          ack_tgl;  // m_clk: flips once per completed request
  logic          busy;  // a request is in flight
  logic          stale;  // ...and the decoder has since given up on it

  // Common asynchronous assertion retires both toggle histories even without
  // clock edges. Independent two-flop release chains keep reset deassertion
  // synchronous in each domain. Retain ASYNC_REG on these reset synchronizers.
  wire           reset_pair_n = s_rst_n && m_rst_n;
  (* ASYNC_REG = "TRUE" *)logic [   1:0] m_rst_s = 2'b00;
  (* ASYNC_REG = "TRUE" *)logic [   1:0] s_rst_m = 2'b00;
  always_ff @(posedge s_clk or negedge reset_pair_n) begin
    if (!reset_pair_n) m_rst_s <= 2'b00;
    else m_rst_s <= {m_rst_s[0], 1'b1};
  end
  always_ff @(posedge m_clk or negedge reset_pair_n) begin
    if (!reset_pair_n) s_rst_m <= 2'b00;
    else s_rst_m <= {s_rst_m[0], 1'b1};
  end
  wire s_run_n = m_rst_s[1];
  wire m_run_n = s_rst_m[1];

  always_ff @(posedge s_clk or negedge s_run_n) begin
    if (!s_run_n) begin
      busy       <= 1'b0;
      stale      <= 1'b0;
      req_tgl    <= 1'b0;
      hold_we    <= 1'b0;
      hold_addr  <= '0;
      hold_wdata <= '0;
      ack_sync   <= 2'b00;
      ack_seen   <= 1'b0;
      s_ack      <= 1'b0;
    end else begin
      ack_sync <= {ack_sync[0], ack_tgl};
      s_ack    <= 1'b0;
      // The acknowledge is handled first, and a request in the same cycle
      // wins over it: an ack arriving while the decoder presents a new
      // request can only be the late answer to an abandoned one (the
      // decoder never overlaps requests), so it is swallowed and the new
      // request is launched in its place.
      if (ack_sync[1] != ack_seen) begin
        ack_seen <= ack_sync[1];
        busy     <= 1'b0;
        stale    <= 1'b0;
        s_ack    <= !stale && !s_req;
      end
      if (s_req) begin
        if (busy && ack_sync[1] == ack_seen) begin
          stale <= 1'b1;
        end else begin
          hold_we    <= s_we;
          hold_addr  <= s_addr;
          hold_wdata <= s_wdata;
          req_tgl    <= ~req_tgl;
          busy       <= 1'b1;
          stale      <= 1'b0;
        end
      end
    end
  end

  // The read data register is stable from before ack_tgl flips until the
  // next request, so s_rdata is sampled only when the synchronized toggle
  // says so -- the same cycle s_ack rises.
  (* ASYNC_REG = "TRUE" *)logic [ 1:0] req_sync;
  logic        req_seen;
  logic [31:0] rdata_hold;

  always_ff @(posedge s_clk or negedge s_run_n) begin
    if (!s_run_n) s_rdata <= '0;
    else if (ack_sync[1] != ack_seen) s_rdata <= rdata_hold;
  end

  // ---- m_clk: issue and acknowledge ---------------------------------------
  logic pending;

  always_ff @(posedge m_clk or negedge m_run_n) begin
    if (!m_run_n) begin
      req_sync   <= 2'b00;
      req_seen   <= 1'b0;
      ack_tgl    <= 1'b0;
      rdata_hold <= '0;
      m_req      <= 1'b0;
      m_we       <= 1'b0;
      m_addr     <= '0;
      m_wdata    <= '0;
      pending    <= 1'b0;
    end else begin
      req_sync <= {req_sync[0], req_tgl};
      m_req    <= 1'b0;
      if (req_sync[1] != req_seen && !pending) begin
        req_seen <= req_sync[1];
        m_we     <= hold_we;
        m_addr   <= hold_addr;
        m_wdata  <= hold_wdata;
        m_req    <= 1'b1;
        pending  <= 1'b1;
      end
      if (pending && m_ack) begin
        rdata_hold <= m_rdata;
        ack_tgl    <= ~ack_tgl;
        pending    <= 1'b0;
      end
    end
  end

endmodule

`default_nettype wire
