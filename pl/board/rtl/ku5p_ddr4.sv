// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_ddr4 -- the DDR4 window (0x00_1000, 4 KB): a pattern BIST that measures
// bandwidth, single-word access, and status, on the MIG's native UI (ddr4_0,
// ip/ddr4_ku5p.tcl). The UI side runs in ui_clk (200 MHz) behind ku5p_bus_cdc;
// STATUS alone is answered in clk, so calibration and a dead ui_clk stay
// visible when a request into that domain cannot complete.
//
// Address mapping (UI_AW 28 / UI_DW 256): app_addr counts 4-byte device
// words, app_addr = byte_address >> 2 with [2:0] = 0, so each command moves
// one 32-byte BL8 beat; 1 GB wraps.
// Lane j of the beat (data[32j+31:32j]) is the word at beat_address + 4j,
// little-endian. app_wdf_mask is active-high suppress, one bit per byte.
//
// Write pairing: a write command and its data beat are presented together and
// each retires on its own ready; neither stream may run more than one beat
// ahead. A data beat pushed ahead of its command can mispair the whole stream
// by one burst.
//
// Registers (byte offsets; anything else reads 0 and ignores writes):
//   0x000 STATUS       RO [0] CALIB  [1] UI_CLK_OK (ui_clk toggled in the last
//                         ~1.3 us)  [2] UI_RST  [3] BIST_BUSY  [4] BIST_DONE
//                         (each bit synchronized alone; see BIST_STATUS)
//   0x004 INFO         RO [7:0] bytes/beat 32  [15:8] app_addr width 28
//                         [23:16] lanes/beat 8  [31:24] version 1
//   0x010 BIST_CTRL    RW [0] START (W1)  [1] ABORT (W1: stop issuing, drain,
//                         end)  [5:4] MODE 0/3 write+read, 1 write, 2 read
//                         [10:8] PATTERN, lane at byte address a, beat b = a[29:5]:
//                         0 ADDR a  1 INV ~a  2 HASH xorshift32 (<<13 >>17 <<5)
//                         of (a ^ SEED ^ 0x9E3779B9), a bijection  3 WALK1 beat
//                         = 1 << b[7:0]  4 WALK0 its inverse  5-7 as ADDR.
//                         MODE/PATTERN are taken with START; while a run is
//                         busy only ABORT has an effect
//   0x014 BIST_BASE    RW byte address [29:5]
//   0x018 BIST_LEN     RW bytes, multiple of 32 (0 ends at once)
//   0x01C BIST_SEED    RW HASH seed
//   0x020 BIST_STATUS  RO [0] BUSY  [1] DONE (cleared by START)  [2] ERROR
//                         [3] ABORTED  [4] WDOG (no UI handshake for
//                         2^WDOG_LOG2 ui_clk)  [5] REFUSED (START while busy or
//                         uncalibrated)  [6] CALIB  [9:8] ENGINE 0 idle,
//                         1 write, 2 read, 3 single-word  [16] ERR_* valid
//   0x024 BIST_ERRORS  RO mismatching 32-bit lanes, saturating
//   0x028 ERR_ADDR, 0x02C ERR_EXP, 0x030 ERR_ACT: RO, the first mismatching lane
//   0x034 ERR_LANE     RO [2:0] its lane  [15:8] mask of bad lanes in that beat
//   0x038 ERR_BITS     RO OR of (expected ^ actual) folded onto 32 bits
//   0x03C WR_CYCLES, 0x040 RD_CYCLES: RO ui_clk cycles of each phase
//   0x044 WR_BEATS, 0x048 RD_BEATS, 0x04C RD_MAXOUT (most reads outstanding)
//   0x080 SW_ADDR      RW byte address [29:2]
//   0x084 SW_DATA      RW one DDR4 word; a write is masked to its four bytes and
//                         acked when the MIG takes command and data. Refused
//                         (reads 0, write dropped) uncalibrated or during a run
//   0x088 SW_CTRL      RW [0] AUTOINC (+4 per SW_DATA access)  [8] REFUSED
//                         [9] TIMEOUT (no completion in 2^SW_TIMEOUT_LOG2 ui_clk;
//                         acked with 0); [9:8] sticky, write 1 to clear
//
// MB/s = WR_BEATS * 32 * 200 / WR_CYCLES (likewise for reads).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_ddr4 #(
    parameter int unsigned AW              = 12,
    parameter int unsigned WDOG_LOG2       = 24,  // 84 ms of no progress at 200 MHz
    parameter int unsigned SW_TIMEOUT_LOG2 = 16
) (
    // register clock side
    input  wire logic          clk,
    input  wire logic          rst_n,
    input  wire logic          req,
    input  wire logic          we,
    input  wire logic [AW-1:0] addr,
    input  wire logic [  31:0] wdata,
    output logic               ack,
    output logic      [  31:0] rdata,
    output logic               calib_done, // init_calib_complete in clk, for SYS status

    // MIG native user interface (ui_clk domain; c0_ddr4_* ports of ddr4_0)
    input  wire logic         ui_clk,
    input  wire logic         ui_clk_sync_rst,
    input  wire logic         init_calib_complete,
    output logic      [ 27:0] app_addr,
    output logic      [  2:0] app_cmd,              // 3'b000 write, 3'b001 read
    output logic              app_en,
    input  wire logic         app_rdy,
    output logic      [255:0] app_wdf_data,
    output logic      [ 31:0] app_wdf_mask,         // 1 = byte NOT written
    output logic              app_wdf_wren,
    output logic              app_wdf_end,
    input  wire logic         app_wdf_rdy,
    input  wire logic [255:0] app_rd_data,
    input  wire logic         app_rd_data_end,
    input  wire logic         app_rd_data_valid
);

  // ---- word indices -------------------------------------------------------
  localparam int unsigned RStatus = 0, RInfo = 1;
  localparam int unsigned RCtrl = 4, RBase = 5, RLen = 6, RSeed = 7, RBStat = 8;
  localparam int unsigned RErrs = 9, RErrAddr = 10, RErrExp = 11, RErrAct = 12;
  localparam int unsigned RErrLane = 13, RErrBits = 14, RWrCyc = 15, RRdCyc = 16;
  localparam int unsigned RWrBeats = 17, RRdBeats = 18, RMaxOut = 19;
  localparam int unsigned RSwAddr = 32, RSwData = 33, RSwCtrl = 34;

  localparam logic [2:0] PatAddr = 3'd0, PatInv = 3'd1, PatHash = 3'd2;
  localparam logic [2:0] PatWalk1 = 3'd3, PatWalk0 = 3'd4;
  localparam logic [1:0] ModeWrite = 2'd1, ModeRead = 2'd2;

  // ==========================================================================
  // clk side: STATUS locally, everything else through the CDC
  // ==========================================================================
  (* ASYNC_REG = "TRUE" *) logic [1:0] calib_sync, uirst_sync, busy_sync, done_sync;
  (* ASYNC_REG = "TRUE" *)logic [2:0] hb_sync;
  logic [7:0] hb_quiet;
  logic eng_busy_flag, eng_done_flag;  // ui_clk registers, crossed bitwise
  logic [3:0] hb_cnt = 4'd0;  // ui_clk heartbeat, free-running

  always_ff @(posedge ui_clk) hb_cnt <= hb_cnt + 4'd1;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      calib_sync <= 2'b00;
      uirst_sync <= 2'b00;
      busy_sync  <= 2'b00;
      done_sync  <= 2'b00;
      hb_sync    <= 3'b000;
      hb_quiet   <= 8'hFF;
    end else begin
      calib_sync <= {calib_sync[0], init_calib_complete};
      uirst_sync <= {uirst_sync[0], ui_clk_sync_rst};
      busy_sync  <= {busy_sync[0], eng_busy_flag};
      done_sync  <= {done_sync[0], eng_done_flag};
      hb_sync    <= {hb_sync[1:0], hb_cnt[3]};
      // hb_cnt[3] toggles every 8 ui_clk cycles (40 ns); 128 clk cycles
      // with no edge on it means ui_clk is not running.
      if (hb_sync[2] != hb_sync[1]) hb_quiet <= 8'd0;
      else if (!hb_quiet[7]) hb_quiet <= hb_quiet + 8'd1;
    end
  end
  assign calib_done = calib_sync[1];

  wire [31:0] status_word = {
    27'd0, done_sync[1], busy_sync[1], uirst_sync[1], !hb_quiet[7], calib_sync[1]
  };
  wire local_hit = (addr[AW-1:2] == (AW - 2)'(RStatus));
  logic loc_ack;
  logic [31:0] loc_rdata;
  logic cdc_ack;
  logic [31:0] cdc_rdata;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      loc_ack   <= 1'b0;
      loc_rdata <= '0;
    end else begin
      loc_ack   <= req & local_hit;
      loc_rdata <= status_word;
    end
  end
  assign ack   = loc_ack | cdc_ack;
  assign rdata = loc_ack ? loc_rdata : cdc_rdata;

  // ui_clk reset: the MIG's own, and the register clock's crossed over.
  (* ASYNC_REG = "TRUE" *) logic [1:0] rst_ui_sync;
  always_ff @(posedge ui_clk) rst_ui_sync <= {rst_ui_sync[0], rst_n};
  wire ui_rst_n = rst_ui_sync[1] & !ui_clk_sync_rst;

  logic m_req, m_we, m_ack;
  logic [AW-1:0] m_addr;
  logic [31:0] m_wdata, m_rdata;

  ku5p_bus_cdc #(
      .AW(AW)
  ) u_cdc (
      .s_clk  (clk),
      .s_rst_n(rst_n),
      .s_req  (req & !local_hit),
      .s_we   (we),
      .s_addr (addr),
      .s_wdata(wdata),
      .s_ack  (cdc_ack),
      .s_rdata(cdc_rdata),
      .m_clk  (ui_clk),
      .m_rst_n(ui_rst_n),
      .m_req  (m_req),
      .m_we   (m_we),
      .m_addr (m_addr),
      .m_wdata(m_wdata),
      .m_ack  (m_ack),
      .m_rdata(m_rdata)
  );

  // ==========================================================================
  // ui_clk side
  // ==========================================================================
  function automatic logic [31:0] xs32(input logic [31:0] x);
    logic [31:0] v;
    v = x ^ 32'h9E37_79B9;
    v = v ^ (v << 13);
    v = v ^ (v >> 17);
    v = v ^ (v << 5);
    return v;
  endfunction

  // The beat at byte address ba (32-byte aligned). Every lane is a function of
  // its OWN address, so data that lands anywhere but where it was aimed reads
  // back wrong.
  function automatic logic [255:0] beat_pattern(input logic [2:0] pat, input logic [29:0] ba,
                                                input logic [31:0] seed);
    logic [255:0] p;
    logic [ 31:0] la;
    for (int j = 0; j < 8; j++) begin
      la = {2'b00, ba[29:5], 3'(j), 2'b00};
      case (pat)
        PatInv:  p[32*j+:32] = ~la;
        PatHash: p[32*j+:32] = xs32(la ^ seed);
        default: p[32*j+:32] = la;
      endcase
    end
    if (pat == PatWalk1) p = 256'd1 << ba[12:5];
    else if (pat == PatWalk0) p = ~(256'd1 << ba[12:5]);
    return p;
  endfunction

  typedef enum logic [2:0] {
    E_IDLE  = 3'd0,
    E_ARM   = 3'd1,
    E_WRITE = 3'd2,
    E_READ  = 3'd3,
    E_SW    = 3'd4
  } estate_e;
  estate_e estate;

  logic [1:0] cfg_mode;
  logic [2:0] cfg_pat;
  logic [29:0] cfg_base;
  logic [31:0] cfg_len, cfg_seed;
  logic [31:0] n_beats;
  logic st_done, st_aborted, st_wdog, st_refused, stop_req;

  logic [31:0] w_cmd_cnt, w_dat_cnt, r_cmd_cnt, r_ret_cnt;
  logic [29:0] w_dat_nx, e_addr;

  logic s1_v, s2_v;
  logic [255:0] s1_act, s1_exp, s2_act, s2_exp;
  logic [29:0] s1_addr, s2_addr;
  logic [7:0] s2_mask;

  logic [31:0] err_count, err_addr, err_exp, err_act, err_bits;
  logic [2:0] err_lane;
  logic [7:0] err_lmask;
  logic       err_seen;
  logic [31:0] wr_cycles, rd_cycles, rd_maxout;
  logic [WDOG_LOG2:0] wdog;

  logic [29:0] sw_addr;
  logic sw_autoinc, sw_refused, sw_timeout, sw_is_wr;
  logic [SW_TIMEOUT_LOG2:0] sw_tmo;

  // ---- handshakes ----------------------------------------------------------
  wire c_acc = app_en & app_rdy;
  wire d_acc = app_wdf_wren & app_wdf_rdy;
  wire rv = app_rd_data_valid;

  // write phase: next counts and the pairing rule (see the header)
  wire [31:0] cmd_n = w_cmd_cnt + 32'(c_acc);
  wire [31:0] dat_n = w_dat_cnt + 32'(d_acc);
  wire w_en_nx = (app_en & !app_rdy) |
                 ((cmd_n < n_beats) & (cmd_n <= dat_n) & !(stop_req & (cmd_n == dat_n)));
  wire w_wr_nx = (app_wdf_wren & !app_wdf_rdy) |
                 ((dat_n < n_beats) & (dat_n <= cmd_n) & !(stop_req & (dat_n == cmd_n)));

  // read phase
  wire [31:0] rc_n = r_cmd_cnt + 32'(c_acc);
  wire [31:0] rr_n = r_ret_cnt + 32'((estate == E_READ) & rv);
  wire r_en_nx = (app_en & !app_rdy) | ((rc_n < n_beats) & !stop_req);
  wire [31:0] outstanding = r_cmd_cnt - r_ret_cnt;

  // ---- register decode -------------------------------------------------------
  wire [AW-3:0] widx = m_addr[AW-1:2];
  wire is_ctrl = (widx == (AW - 2)'(RCtrl));
  wire start_rq = m_req & m_we & is_ctrl & m_wdata[0];
  wire abort_rq = m_req & m_we & is_ctrl & m_wdata[1];
  wire sw_go = m_req & (widx == (AW - 2)'(RSwData));
  wire engine_idle = (estate == E_IDLE);
  wire [2:0] sw_lane = sw_addr[4:2];

  logic [31:0] rd_mux;
  always_comb begin
    rd_mux = 32'd0;
    case (widx)
      (AW - 2)'(RInfo): rd_mux = {8'd1, 8'd8, 8'd28, 8'd32};
      (AW - 2)'(RCtrl): rd_mux = {21'd0, cfg_pat, 2'b00, cfg_mode, 4'd0};
      (AW - 2)'(RBase): rd_mux = {2'b00, cfg_base};
      (AW - 2)'(RLen): rd_mux = cfg_len;
      (AW - 2)'(RSeed): rd_mux = cfg_seed;
      (AW - 2)'(RBStat):
      rd_mux = {
        15'd0,
        err_seen,
        6'd0,
        (estate == E_WRITE) ? 2'd1 : (estate == E_READ) ? 2'd2 : (estate == E_SW) ? 2'd3 : 2'd0,
        1'b0,
        init_calib_complete,
        st_refused,
        st_wdog,
        st_aborted,
        (err_count != 0),
        st_done,
        !engine_idle && (estate != E_SW)
      };
      (AW - 2)'(RErrs): rd_mux = err_count;
      (AW - 2)'(RErrAddr): rd_mux = err_addr;
      (AW - 2)'(RErrExp): rd_mux = err_exp;
      (AW - 2)'(RErrAct): rd_mux = err_act;
      (AW - 2)'(RErrLane): rd_mux = {16'd0, err_lmask, 5'd0, err_lane};
      (AW - 2)'(RErrBits): rd_mux = err_bits;
      (AW - 2)'(RWrCyc): rd_mux = wr_cycles;
      (AW - 2)'(RRdCyc): rd_mux = rd_cycles;
      (AW - 2)'(RWrBeats): rd_mux = w_dat_cnt;
      (AW - 2)'(RRdBeats): rd_mux = r_ret_cnt;
      (AW - 2)'(RMaxOut): rd_mux = rd_maxout;
      (AW - 2)'(RSwAddr): rd_mux = {2'b00, sw_addr};
      (AW - 2)'(RSwCtrl): rd_mux = {22'd0, sw_timeout, sw_refused, 7'd0, sw_autoinc};
      default: rd_mux = 32'd0;
    endcase
  end

  // ---- checker, stage 2 combinational: lanes that differ, folded diff -----
  logic [ 7:0] s1_mask;
  logic [31:0] s1_fold;
  always_comb begin
    s1_fold = 32'd0;
    for (int j = 0; j < 8; j++) begin
      s1_mask[j] = (s1_act[32*j+:32] != s1_exp[32*j+:32]);
      s1_fold    = s1_fold | (s1_act[32*j+:32] ^ s1_exp[32*j+:32]);
    end
  end

  // ---- checker, stage 3 combinational: first lane, count --------------------
  logic [2:0] s2_first;
  logic [3:0] s2_pop;
  always_comb begin
    s2_first = 3'd0;
    s2_pop   = 4'd0;
    for (int j = 7; j >= 0; j--) if (s2_mask[j]) s2_first = 3'(j);
    for (int j = 0; j < 8; j++) s2_pop = s2_pop + 4'(s2_mask[j]);
  end
  wire [32:0] err_sum = {1'b0, err_count} + 33'(s2_pop);

  // ---- the ui_clk engine ------------------------------------------------------
  task automatic finish_run();
    estate       <= E_IDLE;
    st_done      <= 1'b1;
    app_en       <= 1'b0;
    app_wdf_wren <= 1'b0;
    app_wdf_end  <= 1'b0;
  endtask

  task automatic begin_read();
    estate       <= E_READ;
    app_addr     <= {cfg_base[29:5], 3'b000};
    app_cmd      <= 3'b001;
    app_en       <= 1'b1;
    app_wdf_wren <= 1'b0;
    app_wdf_end  <= 1'b0;
    r_cmd_cnt    <= '0;
    r_ret_cnt    <= '0;
    e_addr       <= cfg_base;
  endtask

  always_ff @(posedge ui_clk) begin
    if (!ui_rst_n) begin
      estate        <= E_IDLE;
      cfg_mode      <= '0;
      cfg_pat       <= '0;
      cfg_base      <= '0;
      cfg_len       <= '0;
      cfg_seed      <= '0;
      n_beats       <= '0;
      st_done       <= 1'b0;
      st_aborted    <= 1'b0;
      st_wdog       <= 1'b0;
      st_refused    <= 1'b0;
      stop_req      <= 1'b0;
      w_cmd_cnt     <= '0;
      w_dat_cnt     <= '0;
      r_cmd_cnt     <= '0;
      r_ret_cnt     <= '0;
      w_dat_nx      <= '0;
      e_addr        <= '0;
      s1_v          <= 1'b0;
      s2_v          <= 1'b0;
      s1_act        <= '0;
      s1_exp        <= '0;
      s1_addr       <= '0;
      s2_act        <= '0;
      s2_exp        <= '0;
      s2_addr       <= '0;
      s2_mask       <= '0;
      err_count     <= '0;
      err_addr      <= '0;
      err_exp       <= '0;
      err_act       <= '0;
      err_bits      <= '0;
      err_lane      <= '0;
      err_lmask     <= '0;
      err_seen      <= 1'b0;
      wr_cycles     <= '0;
      rd_cycles     <= '0;
      rd_maxout     <= '0;
      wdog          <= '0;
      sw_addr       <= '0;
      sw_autoinc    <= 1'b0;
      sw_refused    <= 1'b0;
      sw_timeout    <= 1'b0;
      sw_is_wr      <= 1'b0;
      sw_tmo        <= '0;
      app_addr      <= '0;
      app_cmd       <= 3'b001;
      app_en        <= 1'b0;
      app_wdf_data  <= '0;
      app_wdf_mask  <= '0;
      app_wdf_wren  <= 1'b0;
      app_wdf_end   <= 1'b0;
      m_ack         <= 1'b0;
      m_rdata       <= '0;
      eng_busy_flag <= 1'b0;
      eng_done_flag <= 1'b0;
    end else begin
      m_ack         <= 1'b0;
      eng_busy_flag <= (estate == E_ARM) || (estate == E_WRITE) || (estate == E_READ);
      eng_done_flag <= st_done;

      // ---- register access (all but SW_DATA answer in one cycle) --------
      if (m_req && !sw_go) begin
        m_ack   <= 1'b1;
        m_rdata <= rd_mux;
        if (m_we) begin
          case (widx)
            (AW - 2)'(RBase): if (engine_idle) cfg_base <= {m_wdata[29:5], 5'd0};
            (AW - 2)'(RLen): if (engine_idle) cfg_len <= {m_wdata[31:5], 5'd0};
            (AW - 2)'(RSeed): if (engine_idle) cfg_seed <= m_wdata;
            (AW - 2)'(RSwAddr): sw_addr <= {m_wdata[29:2], 2'b00};
            (AW - 2)'(RSwCtrl): begin
              sw_autoinc <= m_wdata[0];
              if (m_wdata[8]) sw_refused <= 1'b0;
              if (m_wdata[9]) sw_timeout <= 1'b0;
            end
            default: ;
          endcase
        end
      end

      // ---- the checker pipeline (runs every cycle; fed only in E_READ) ---
      s1_v <= (estate == E_READ) & rv;
      if ((estate == E_READ) && rv) begin
        s1_act  <= app_rd_data;
        s1_exp  <= beat_pattern(cfg_pat, e_addr, cfg_seed);
        s1_addr <= e_addr;
        e_addr  <= e_addr + 30'd32;
      end
      s2_v <= s1_v;
      if (s1_v) begin
        s2_act   <= s1_act;
        s2_exp   <= s1_exp;
        s2_addr  <= s1_addr;
        s2_mask  <= s1_mask;
        err_bits <= err_bits | s1_fold;
      end
      if (s2_v && (s2_mask != 8'd0)) begin
        err_count <= err_sum[32] ? 32'hFFFF_FFFF : err_sum[31:0];
        if (!err_seen) begin
          err_seen  <= 1'b1;
          err_addr  <= {2'b00, s2_addr[29:5], s2_first, 2'b00};
          err_exp   <= s2_exp[32*s2_first+:32];
          err_act   <= s2_act[32*s2_first+:32];
          err_lane  <= s2_first;
          err_lmask <= s2_mask;
        end
      end

      // ---- watchdog on a run ---------------------------------------------
      if ((estate != E_WRITE && estate != E_READ) || c_acc || d_acc || rv) wdog <= '0;
      else wdog <= wdog + 1'b1;

      if (abort_rq && (estate == E_ARM || estate == E_WRITE || estate == E_READ)) begin
        stop_req   <= 1'b1;
        st_aborted <= 1'b1;
      end

      case (estate)
        // ------------------------------------------------------------------
        E_IDLE: begin
          if (start_rq) begin
            if (!init_calib_complete) begin
              st_refused <= 1'b1;
            end else begin
              cfg_mode   <= m_wdata[5:4];
              cfg_pat    <= m_wdata[10:8];
              n_beats    <= {5'd0, cfg_len[31:5]};
              st_done    <= 1'b0;
              st_aborted <= 1'b0;
              st_wdog    <= 1'b0;
              st_refused <= 1'b0;
              stop_req   <= 1'b0;
              w_cmd_cnt  <= '0;
              w_dat_cnt  <= '0;
              r_cmd_cnt  <= '0;
              r_ret_cnt  <= '0;
              err_count  <= '0;
              err_addr   <= '0;
              err_exp    <= '0;
              err_act    <= '0;
              err_bits   <= '0;
              err_lane   <= '0;
              err_lmask  <= '0;
              err_seen   <= 1'b0;
              wr_cycles  <= '0;
              rd_cycles  <= '0;
              rd_maxout  <= '0;
              estate     <= E_ARM;
            end
          end else if (sw_go) begin
            if (!init_calib_complete) begin
              sw_refused <= 1'b1;
              m_ack      <= 1'b1;
              m_rdata    <= 32'd0;
            end else begin
              // One beat, one lane: the word replicated across the beat and
              // every byte suppressed but the addressed lane's four.
              app_addr <= {sw_addr[29:5], 3'b000};
              sw_is_wr <= m_we;
              sw_tmo   <= '0;
              app_en   <= 1'b1;
              if (m_we) begin
                app_cmd      <= 3'b000;
                app_wdf_data <= {8{m_wdata}};
                app_wdf_mask <= ~(32'h0000_000F << {sw_lane, 2'b00});
                app_wdf_wren <= 1'b1;
                app_wdf_end  <= 1'b1;
              end else begin
                app_cmd <= 3'b001;
              end
              estate <= E_SW;
            end
          end
        end

        // ------------------------------------------------------------------
        E_ARM: begin
          if (n_beats == 0 || stop_req) begin
            finish_run();
          end else if (cfg_mode == ModeRead) begin
            begin_read();
          end else begin
            estate       <= E_WRITE;
            app_addr     <= {cfg_base[29:5], 3'b000};
            app_cmd      <= 3'b000;
            app_en       <= 1'b1;
            app_wdf_data <= beat_pattern(cfg_pat, cfg_base, cfg_seed);
            app_wdf_mask <= '0;
            app_wdf_wren <= 1'b1;
            app_wdf_end  <= 1'b1;
            w_dat_nx     <= cfg_base + 30'd32;
          end
        end

        // ------------------------------------------------------------------
        E_WRITE: begin
          wr_cycles <= wr_cycles + 32'd1;
          w_cmd_cnt <= cmd_n;
          w_dat_cnt <= dat_n;
          if (c_acc) app_addr <= app_addr + 28'd8;
          if (d_acc) begin
            app_wdf_data <= beat_pattern(cfg_pat, w_dat_nx, cfg_seed);
            w_dat_nx     <= w_dat_nx + 30'd32;
          end
          app_en       <= w_en_nx;
          app_wdf_wren <= w_wr_nx;
          app_wdf_end  <= w_wr_nx;
          if (wdog[WDOG_LOG2]) begin
            st_wdog <= 1'b1;
            finish_run();
          end else if (!w_en_nx && !w_wr_nx) begin
            if (cfg_mode != ModeWrite && !stop_req) begin
              begin_read();
            end else begin
              finish_run();
            end
          end
        end

        // ------------------------------------------------------------------
        E_READ: begin
          if (app_en || (r_ret_cnt != r_cmd_cnt)) rd_cycles <= rd_cycles + 32'd1;
          if (outstanding > rd_maxout) rd_maxout <= outstanding;
          r_cmd_cnt <= rc_n;
          r_ret_cnt <= rr_n;
          if (c_acc) app_addr <= app_addr + 28'd8;
          app_en <= r_en_nx;
          if (wdog[WDOG_LOG2]) begin
            st_wdog <= 1'b1;
            finish_run();
          end else if (!r_en_nx && (rr_n == rc_n) && !rv && !s1_v && !s2_v) begin
            finish_run();
          end
        end

        // ------------------------------------------------------------------
        E_SW: begin
          sw_tmo <= sw_tmo + 1'b1;
          if (c_acc) app_en <= 1'b0;
          if (d_acc) begin
            app_wdf_wren <= 1'b0;
            app_wdf_end  <= 1'b0;
          end
          if (sw_tmo[SW_TIMEOUT_LOG2]) begin
            sw_timeout   <= 1'b1;
            app_en       <= 1'b0;
            app_wdf_wren <= 1'b0;
            app_wdf_end  <= 1'b0;
            app_wdf_mask <= '0;
            m_ack        <= 1'b1;
            m_rdata      <= 32'd0;
            estate       <= E_IDLE;
          end else if (sw_is_wr) begin
            if ((!app_en || c_acc) && (!app_wdf_wren || d_acc)) begin
              app_wdf_mask <= '0;
              m_ack        <= 1'b1;
              m_rdata      <= 32'd0;
              if (sw_autoinc) sw_addr <= sw_addr + 30'd4;
              estate <= E_IDLE;
            end
          end else if (rv) begin
            m_ack   <= 1'b1;
            m_rdata <= app_rd_data[32*sw_lane+:32];
            if (sw_autoinc) sw_addr <= sw_addr + 30'd4;
            estate <= E_IDLE;
          end
        end

        default: estate <= E_IDLE;
      endcase

      // SW_DATA while a run owns the port: refused at once.
      if (sw_go && !engine_idle && estate != E_SW) begin
        sw_refused <= 1'b1;
        m_ack      <= 1'b1;
        m_rdata    <= 32'd0;
      end
      if (start_rq && !engine_idle) st_refused <= 1'b1;
    end
  end

  wire _unused = &{1'b0, app_rd_data_end};

endmodule

`default_nettype wire
