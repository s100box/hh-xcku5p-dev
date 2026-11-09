// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// mig_ui_bfm -- SIMULATION ONLY. The UltraScale+ DDR4 MIG's native user
// interface as ip/ddr4_ku5p.tcl builds it (4:1, app_addr 28 bits, 256-bit
// beats, BL8 so one command = one beat), for benches of the blocks that drive
// it. It models the interface contract, not DDR4 timing.
//
// Behavior
//   * ui_clk_sync_rst for 17 rising edges after sys_rst falls, init_calib_complete
//     CALIB_CYCLES later.
//   * UI reset discards queued commands, write data and scheduled read replies.
//     Memory and cumulative statistics are retained; this models interface
//     reset, without asserting a physical DRAM retention guarantee.
//   * Commands enter an in-order queue (CMD_QDEPTH); write data enters its own
//     FIFO (WDF_DEPTH). app_rdy / app_wdf_rdy drop when those are full, and
//     also at random on stall_pct percent of cycles (a runtime knob).
//   * The queue retires one command a cycle, in order. A write retires when
//     its data beat is present (masked, app_wdf_mask 1 = byte NOT written); a
//     read snapshots memory then -- so it sees every write ahead of it and
//     none behind it -- and is returned after a random latency in
//     [lat_min, lat_max], never before the read ahead of it (in order).
//   * Memory is MEM_BEATS beats. The beat index is app_addr >> 3 with the
//     bits in alias_mask cleared, modulo MEM_BEATS -- a bench keeps its
//     traffic inside the window, or sets alias_mask to model an address line
//     that does not work. Never-written beats read a fill value derived from
//     the index that no BIST pattern produces.
//   * stuck_en forces read-data bit stuck_bit to stuck_val (a stuck DQ line).
//
// Protocol checks (each counts in proto_errors and prints the first few):
//   app_en before calibration; app_cmd other than 000/001; app_addr[2:0] != 0;
//   app_wdf_end != app_wdf_wren; a command or data beat presented and not
//   accepted that is withdrawn or changed next cycle; the write data stream
//   and the write command stream more than PAIR_SLACK beats apart.
//
// Statistics: n_wr, n_rd (commands retired), max_rd_out (the most read
// commands accepted and not yet returned at once), last_addr/last_cmd (the
// last accepted).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module mig_ui_bfm #(
    parameter int unsigned        MEM_BEATS    = 16384,
    parameter int unsigned        CALIB_CYCLES = 200,
    parameter int unsigned        CMD_QDEPTH   = 16,
    parameter int unsigned        WDF_DEPTH    = 8,
    parameter int unsigned        RDQ_DEPTH    = 128,
    parameter int unsigned        PAIR_SLACK   = 1,
    parameter logic        [31:0] SEED         = 32'h1234_5678
) (
    input  wire logic         ui_clk,
    input  wire logic         sys_rst,
    output logic              ui_clk_sync_rst,
    output logic              init_calib_complete,
    input  wire logic [ 27:0] app_addr,
    input  wire logic [  2:0] app_cmd,
    input  wire logic         app_en,
    output logic              app_rdy,
    input  wire logic [255:0] app_wdf_data,
    input  wire logic [ 31:0] app_wdf_mask,
    input  wire logic         app_wdf_wren,
    input  wire logic         app_wdf_end,
    output logic              app_wdf_rdy,
    output logic      [255:0] app_rd_data,
    output logic              app_rd_data_end,
    output logic              app_rd_data_valid
);

  // ---- runtime knobs (a bench sets these hierarchically) --------------------
  int unsigned        stall_pct = 25;
  int unsigned        lat_min = 12;
  int unsigned        lat_max = 60;
  bit                 stuck_en = 1'b0;
  int unsigned        stuck_bit = 0;
  bit                 stuck_val = 1'b0;
  logic        [24:0] alias_mask = '0;

  // ---- statistics ---------------------------------------------------------
  int unsigned        proto_errors = 0;
  longint unsigned n_wr = 0, n_rd = 0;
  int unsigned max_rd_out = 0;
  logic [27:0] last_addr = '0;
  logic [2:0] last_cmd = '0;

  logic [255:0] mem[MEM_BEATS];
  initial for (int i = 0; i < MEM_BEATS; i++) mem[i] = fill(i);

  function automatic logic [255:0] fill(input int unsigned i);
    return {8{32'hF1A5_0000 ^ i}} ^ {32'h0101_0101, 224'd0};
  endfunction

  function automatic int unsigned beat_of(input logic [27:0] a);
    return (32'(a[27:3] & ~alias_mask)) % MEM_BEATS;
  endfunction

  // Backdoor for benches.
  function automatic logic [31:0] peek(input int unsigned beat, input int unsigned lane);
    return mem[beat%MEM_BEATS][32*lane+:32];
  endfunction
  task automatic poke(input int unsigned beat, input int unsigned lane, input logic [31:0] v);
    mem[beat%MEM_BEATS][32*lane+:32] = v;
  endtask

  // ---- rng ----------------------------------------------------------------
  logic [31:0] rng = (SEED == 0) ? 32'h1 : SEED;
  function automatic logic [31:0] draw();
    rng = rng ^ (rng << 13);
    rng = rng ^ (rng >> 17);
    rng = rng ^ (rng << 5);
    return rng;
  endfunction

  // ---- reset and calibration ------------------------------------------------
  int unsigned rcnt;
  always @(posedge ui_clk or posedge sys_rst) begin
    if (sys_rst) begin
      ui_clk_sync_rst     <= 1'b1;
      init_calib_complete <= 1'b0;
      rcnt                <= 0;
    end else begin
      rcnt <= rcnt + 1;
      if (rcnt == 16) ui_clk_sync_rst <= 1'b0;
      if (rcnt == 16 + CALIB_CYCLES) init_calib_complete <= 1'b1;
    end
  end

  // ---- queues ----------------------------------------------------------------
  logic        cq_we  [CMD_QDEPTH];
  logic [27:0] cq_addr[CMD_QDEPTH];
  int unsigned cq_n = 0, cq_h = 0;
  logic [255:0] wq_data[WDF_DEPTH];
  logic [ 31:0] wq_mask[WDF_DEPTH];
  int unsigned wq_n = 0, wq_h = 0;
  logic [255:0] rq_data[RDQ_DEPTH];
  longint unsigned rq_due[RDQ_DEPTH];
  int unsigned rq_n = 0, rq_h = 0;
  longint unsigned now = 0, last_due = 0;
  longint unsigned wr_cmd_acc = 0, wdf_acc = 0;
  int unsigned rd_out = 0;
  bit stall_c = 0, stall_w = 0;

  // The readies are registered: each is decided at one edge for the next
  // cycle, from the queue space left after that edge, so master and model
  // sample the same value at every edge (no race on blocking updates).

  // previous-cycle view for the hold rule
  logic p_en = 0, p_rdy = 0, p_wren = 0, p_wrdy = 0;
  logic [ 27:0] p_addr;
  logic [  2:0] p_cmd;
  logic [255:0] p_wdata;
  logic [ 31:0] p_wmask;

  task automatic perr(input string what);
    proto_errors++;
    if (proto_errors <= 8) $display("mig_ui_bfm: PROTOCOL %s at %0t", what, $time);
  endtask

  always @(posedge ui_clk) begin
    if (ui_clk_sync_rst) begin
      cq_n       = 0;
      cq_h       = 0;
      wq_n       = 0;
      wq_h       = 0;
      rq_n       = 0;
      rq_h       = 0;
      rd_out     = 0;
      last_due   = 0;
      wr_cmd_acc = 0;
      wdf_acc    = 0;
      app_rd_data_valid <= 1'b0;
      app_rd_data_end   <= 1'b0;
      app_rd_data       <= '0;
      app_rdy           <= 1'b0;
      app_wdf_rdy       <= 1'b0;
      p_en              <= 1'b0;
      p_wren            <= 1'b0;
    end else begin
      now++;
      app_rd_data_valid <= 1'b0;
      app_rd_data_end   <= 1'b0;

      // ---- checks on what the master presents this cycle ----------------
      if (app_en && !init_calib_complete) perr("app_en before init_calib_complete");
      if (app_en && app_cmd != 3'b000 && app_cmd != 3'b001) perr("app_cmd not read/write");
      if (app_en && app_addr[2:0] != 3'b000) perr("app_addr not BL8 aligned");
      if (app_wdf_wren !== app_wdf_end) perr("app_wdf_end differs from app_wdf_wren");
      if (p_en && !p_rdy && (!app_en || app_addr !== p_addr || app_cmd !== p_cmd))
        perr("command withdrawn or changed before app_rdy");
      if (p_wren && !p_wrdy && (!app_wdf_wren || app_wdf_data !== p_wdata ||
                                app_wdf_mask !== p_wmask))
        perr("write data withdrawn or changed before app_wdf_rdy");
      p_en    <= app_en;
      p_rdy   <= app_rdy;
      p_addr  <= app_addr;
      p_cmd   <= app_cmd;
      p_wren  <= app_wdf_wren;
      p_wrdy  <= app_wdf_rdy;
      p_wdata <= app_wdf_data;
      p_wmask <= app_wdf_mask;

      // ---- retire: return the head read if due ------------------------------
      if (rq_n != 0 && rq_due[rq_h] <= now) begin
        app_rd_data       <= rq_data[rq_h];
        app_rd_data_valid <= 1'b1;
        app_rd_data_end   <= 1'b1;
        rq_h = (rq_h + 1) % RDQ_DEPTH;
        rq_n--;
        rd_out--;
      end

      // ---- retire one command, in order -----------------------------------
      if (cq_n != 0) begin
        if (cq_we[cq_h]) begin
          if (wq_n != 0) begin
            for (int b = 0; b < 32; b++)
            if (!wq_mask[wq_h][b]) mem[beat_of(cq_addr[cq_h])][8*b+:8] = wq_data[wq_h][8*b+:8];
            wq_h = (wq_h + 1) % WDF_DEPTH;
            wq_n--;
            cq_h = (cq_h + 1) % CMD_QDEPTH;
            cq_n--;
            n_wr++;
          end
        end else if (rq_n < RDQ_DEPTH) begin
          longint unsigned due;
          logic [255:0] d;
          due = now + lat_min + ((lat_max > lat_min) ? (draw() % (lat_max - lat_min + 1)) : 0);
          if (due <= last_due) due = last_due + 1;
          last_due = due;
          d        = mem[beat_of(cq_addr[cq_h])];
          if (stuck_en) d[stuck_bit] = stuck_val;
          rq_data[(rq_h+rq_n)%RDQ_DEPTH] = d;
          rq_due[(rq_h+rq_n)%RDQ_DEPTH]  = due;
          rq_n++;
          cq_h = (cq_h + 1) % CMD_QDEPTH;
          cq_n--;
          n_rd++;
        end
      end

      // ---- accept what the master presented --------------------------------
      if (app_en && app_rdy) begin
        cq_we[(cq_h+cq_n)%CMD_QDEPTH]   = (app_cmd == 3'b000);
        cq_addr[(cq_h+cq_n)%CMD_QDEPTH] = app_addr;
        cq_n++;
        last_addr = app_addr;
        last_cmd  = app_cmd;
        if (app_cmd == 3'b000) wr_cmd_acc++;
        else begin
          rd_out++;
          if (rd_out > max_rd_out) max_rd_out = rd_out;
        end
      end
      if (app_wdf_wren && app_wdf_rdy) begin
        wq_data[(wq_h+wq_n)%WDF_DEPTH] = app_wdf_data;
        wq_mask[(wq_h+wq_n)%WDF_DEPTH] = app_wdf_mask;
        wq_n++;
        wdf_acc++;
      end
      if (wdf_acc > wr_cmd_acc + PAIR_SLACK) perr("write data ran ahead of its commands");
      if (wr_cmd_acc > wdf_acc + PAIR_SLACK) perr("write commands ran ahead of their data");

      stall_c = ((draw() % 100) < stall_pct);
      stall_w = ((draw() % 100) < stall_pct);
      app_rdy     <= init_calib_complete && (cq_n < CMD_QDEPTH) && !stall_c;
      app_wdf_rdy <= init_calib_complete && (wq_n < WDF_DEPTH) && !stall_w;
    end
  end

endmodule

`default_nettype wire
