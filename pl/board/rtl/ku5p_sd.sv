// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_sd -- the micro-SD window (0x00_2000, 4 KB): hh_sdcard (hh-sdcard)
// in native 4-bit mode, run every clk cycle (tick = 1), behind registers.
// SD clock = 100 MHz / (2 * (CLKDIV + 1)): 390.6 kHz for init, 25 MHz for
// data, and 50 MHz only if the HS_ENABLE parameter is set and the card grants
// CMD6. High speed is a build parameter, not a register bit, because
// hh_sdcard ties sd_sd4's run-time hs_enable_i high.
//
// Init is explicit: out of reset the engine is held (SD_CLK low, CMD/DAT
// released) until the host writes CTRL.INIT, which may be written at any time
// and aborts whatever is running. There is no card-detect pin; STATUS.PRESENT
// after an INIT is the only presence signal. With no card, INIT ends with
// ERR_CODE 1 within milliseconds; INIT_TIMEOUT_CYCLES (3 s) is the backstop.
//
// Write safety: the card may hold disk images other designs boot from. A
// block WRITE is refused (the card sees nothing, WR_REFUSED sets) unless
// UNLOCK holds 0x5344_5752 ("SDWR"). The unlock is spent by the next WRITE
// request, performed or not, and by INIT.
//
// Registers (byte offsets; anything else reads 0 and ignores writes):
//   0x000 CTRL    W  [0] INIT  [1] READ (block LBA -> buffer)  [2] WRITE
//                    (buffer -> block LBA); one per write, INIT first.
//                    READ/WRITE are refused while BUSY or with no card
//   0x004 STATUS  RO [0] BUSY  [1] DONE (last op succeeded)  [2] ERR
//                    [3] PRESENT  [7:4] ERR_CODE (sd_sd4: 1 timeout, 2 CMD8,
//                    3 R1 status, 4 read CRC, 5 write CRC token, 6 write busy
//                    timeout, 7 init timeout, 8 read-start timeout, 15 the
//                    engine never took the request, or an INIT ended with no
//                    card and no engine error)  [8] CARD_HC (LBA is a
//                    block number)  [9] HS_ACTIVE  [10] UNLOCKED  [11] HELD
//                    (never initialized; resets 1)  [13:12] LAST_OP 0 none,
//                    1 INIT, 2 READ, 3 WRITE
//                W1C [16] WR_REFUSED (WRITE while locked)  [17] OP_REFUSED
//                    [18] BUF_REFUSED (buffer access while BUSY)
//   0x008 LBA     RW block number
//   0x00C UNLOCK  RW write the magic to arm one WRITE, anything else to
//                    disarm; reads [0] = armed
//   0x010 CYCLES  RO clk cycles of the last operation (saturating);
//                    MB/s = 512 * 100 / CYCLES
//   0x014 RCA     RO [15:0]
//   0x018 OCR     RO from ACMD41 (bit 31 ready, bit 30 CCS)
//   0x01C DEBUG   RO [13:0] sd_sd4's {fsm_state, init_phase, err_code}
//   0x020-0x02C CID0..3 RO word n = CID[32n+31:32n]; CID[7:0] reads 0
//   0x030-0x03C CSD0..3 RO word n = CSD[32n+31:32n], as received
//   0x040 CONFIG  RO [6:0] CLKDIV_INIT  [14:8] CLKDIV_FAST  [22:16] CLKDIV_HS
//                    [24] HS_ENABLE
//   0x800-0x9FF BUF RW the 512-byte block, word k = bytes 4k..4k+3
//                    little-endian (byte 4k in [7:0]). Refused (reads 0,
//                    write dropped, BUF_REFUSED) while BUSY
//
// The top forms the pads with sd_*_i straight from the pin: sd_sd4 samples
// them on its own SD-clock edge.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_sd #(
    parameter int unsigned        AW                  = 12,
    parameter logic        [ 6:0] CLKDIV_INIT         = 7'd127,           // 390.6 kHz
    parameter logic        [ 6:0] CLKDIV_FAST         = 7'd1,             // 25 MHz
    parameter bit                 HS_ENABLE           = 1'b0,
    parameter logic        [ 6:0] CLKDIV_HS           = 7'd0,             // 50 MHz
    parameter logic        [31:0] INIT_TIMEOUT_CYCLES = 32'd300_000_000,  // 3 s
    parameter logic        [31:0] READ_TIMEOUT_CYCLES = 32'd10_000_000    // 100 ms
) (
    input  wire logic          clk,
    input  wire logic          rst_n,
    input  wire logic          req,
    input  wire logic          we,
    input  wire logic [AW-1:0] addr,
    input  wire logic [  31:0] wdata,
    output logic               ack,
    output logic      [  31:0] rdata,

    output logic            sd_clk_o,
    output logic            sd_cmd_o,
    output logic            sd_cmd_oe_o,
    input  wire logic       sd_cmd_i,
    output logic      [3:0] sd_dat_o,
    output logic      [3:0] sd_dat_oe_o,
    input  wire logic [3:0] sd_dat_i
);

  localparam logic [31:0] UnlockMagic = 32'h5344_5752;
  localparam int unsigned RCtrl = 0, RStatus = 1, RLba = 2, RUnlock = 3, RCycles = 4;
  localparam int unsigned RRca = 5, ROcr = 6, RDebug = 7, RCid0 = 8, RCsd0 = 12, RConfig = 16;

  // ---- the engine ------------------------------------------------------------
  logic eng_rst_n;
  logic kick, kick_we;
  logic [31:0] lba;
  logic e_busy, e_done, e_err, e_present, e_hc, e_hs;
  logic [  3:0] e_code;
  logic [ 13:0] e_debug;
  logic [119:0] e_cid;
  logic [127:0] e_csd;
  logic [ 15:0] e_rca;
  logic [ 31:0] e_ocr;
  logic [  8:0] buf_adr;
  logic [7:0] buf_rd, buf_wr;
  logic buf_we;

  hh_sdcard #(
      .MODE               (hh_sdcard_pkg::SDMODE_SD4),
      .CRC_ENABLE         (1'b1),
      .SD_CLKDIV_INIT     (CLKDIV_INIT),
      .SD_CLKDIV_FAST     (CLKDIV_FAST),
      .HS_ENABLE          (HS_ENABLE),
      .SD_CLKDIV_HS       (CLKDIV_HS),
      .INIT_TIMEOUT_CYCLES(INIT_TIMEOUT_CYCLES),
      .READ_TIMEOUT_CYCLES(READ_TIMEOUT_CYCLES)
  ) u_sdcard (
      .clk_i       (clk),
      .nrst_i      (eng_rst_n),
      .tick_i      (1'b1),
      .req_kick_i  (kick),
      .req_we_i    (kick_we),
      .req_lba_i   (lba),
      .busy_o      (e_busy),
      .done_o      (e_done),
      .err_o       (e_err),
      .err_code_o  (e_code),
      .debug_o     (e_debug),
      .buf_adr_i   (buf_adr),
      .buf_rd_o    (buf_rd),
      .buf_we_i    (buf_we),
      .buf_wr_i    (buf_wr),
      .sd_present_o(e_present),
      .card_is_hc_o(e_hc),
      .cid_o       (e_cid),
      .csd_o       (e_csd),
      .rca_o       (e_rca),
      .ocr_o       (e_ocr),
      .hs_active_o (e_hs),
      .sd_clk_o    (sd_clk_o),
      .sd_cmd_o    (sd_cmd_o),
      .sd_cmd_i    (sd_cmd_i),
      .sd_cmd_oe_o (sd_cmd_oe_o),
      .sd_dat_o    (sd_dat_o),
      .sd_dat_i    (sd_dat_i),
      .sd_dat_oe_o (sd_dat_oe_o)
  );

  // ---- operation sequencer ---------------------------------------------------
  typedef enum logic [1:0] {
    O_IDLE,
    O_RESET,      // engine held in reset for a few cycles (INIT)
    O_WAIT_BUSY,  // the engine has not yet taken the request
    O_WAIT_END
  } ostate_e;
  ostate_e       ostate;

  logic    [1:0] last_op;  // 0 none, 1 INIT, 2 READ, 3 WRITE
  logic last_ok, last_err, held, unlocked;
  logic wr_refused, op_refused, buf_refused;
  logic [   3:0] err_code_q;
  logic [   9:0] wait_cnt;
  logic [  31:0] cycles;

  wire           busy = (ostate != O_IDLE);

  // ---- bus decode --------------------------------------------------------------
  wire  [AW-3:0] widx = addr[AW-1:2];
  wire           buf_hit = addr[11] && (addr[10:9] == 2'b00);
  wire           ctrl_wr = req && we && !buf_hit && (widx == (AW - 2)'(RCtrl));
  wire           do_init = ctrl_wr && wdata[0];
  wire           do_read = ctrl_wr && !wdata[0] && wdata[1];
  wire           do_write = ctrl_wr && !wdata[0] && !wdata[1] && wdata[2];

  wire  [ 127:0] cid_full = {e_cid, 8'h00};
  wire  [  31:0] cid_w0 = cid_full[31:0], cid_w1 = cid_full[63:32];
  wire  [  31:0] cid_w2 = cid_full[95:64], cid_w3 = cid_full[127:96];
  wire  [  31:0] csd_w0 = e_csd[31:0], csd_w1 = e_csd[63:32];
  wire  [  31:0] csd_w2 = e_csd[95:64], csd_w3 = e_csd[127:96];
  logic [  31:0] rd_mux;
  always_comb begin
    rd_mux = 32'd0;
    case (widx)
      (AW - 2)'(RStatus):
      rd_mux = {
        13'd0,
        buf_refused,
        op_refused,
        wr_refused,
        2'b00,
        last_op,
        held,
        unlocked,
        e_hs,
        e_hc,
        err_code_q,
        e_present,
        last_err,
        last_ok,
        busy
      };
      (AW - 2)'(RLba): rd_mux = lba;
      (AW - 2)'(RUnlock): rd_mux = {31'd0, unlocked};
      (AW - 2)'(RCycles): rd_mux = cycles;
      (AW - 2)'(RRca): rd_mux = {16'd0, e_rca};
      (AW - 2)'(ROcr): rd_mux = e_ocr;
      (AW - 2)'(RDebug): rd_mux = {18'd0, e_debug};
      (AW - 2)'(RCid0 + 0): rd_mux = cid_w0;
      (AW - 2)'(RCid0 + 1): rd_mux = cid_w1;
      (AW - 2)'(RCid0 + 2): rd_mux = cid_w2;
      (AW - 2)'(RCid0 + 3): rd_mux = cid_w3;
      (AW - 2)'(RCsd0 + 0): rd_mux = csd_w0;
      (AW - 2)'(RCsd0 + 1): rd_mux = csd_w1;
      (AW - 2)'(RCsd0 + 2): rd_mux = csd_w2;
      (AW - 2)'(RCsd0 + 3): rd_mux = csd_w3;
      (AW - 2)'(RConfig):
      rd_mux = {7'd0, HS_ENABLE, 1'b0, CLKDIV_HS, 1'b0, CLKDIV_FAST, 1'b0, CLKDIV_INIT};
      default: rd_mux = 32'd0;
    endcase
  end

  // ---- buffer access: four byte cycles per word -------------------------------
  // The buffer is sd_sd4's 512 x 8 single-port RAM, one-cycle read latency.
  logic        b_act;
  logic [ 2:0] b_step;
  logic [23:0] b_word;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack         <= 1'b0;
      rdata       <= '0;
      eng_rst_n   <= 1'b0;
      kick        <= 1'b0;
      kick_we     <= 1'b0;
      lba         <= '0;
      ostate      <= O_IDLE;
      last_op     <= 2'd0;
      last_ok     <= 1'b0;
      last_err    <= 1'b0;
      held        <= 1'b1;
      unlocked    <= 1'b0;
      wr_refused  <= 1'b0;
      op_refused  <= 1'b0;
      buf_refused <= 1'b0;
      err_code_q  <= '0;
      wait_cnt    <= '0;
      cycles      <= '0;
      buf_adr     <= '0;
      buf_we      <= 1'b0;
      buf_wr      <= '0;
      b_act       <= 1'b0;
      b_step      <= '0;
      b_word      <= '0;
    end else begin
      ack    <= 1'b0;
      kick   <= 1'b0;
      buf_we <= 1'b0;

      // ---- register access ------------------------------------------------
      if (req && !buf_hit) begin
        ack   <= 1'b1;
        rdata <= rd_mux;
        if (we) begin
          case (widx)
            (AW - 2)'(RStatus): begin
              if (wdata[16]) wr_refused <= 1'b0;
              if (wdata[17]) op_refused <= 1'b0;
              if (wdata[18]) buf_refused <= 1'b0;
            end
            (AW - 2)'(RLba):    lba <= wdata;
            (AW - 2)'(RUnlock): unlocked <= (wdata == UnlockMagic);
            default: ;
          endcase
        end
      end else if (req && buf_hit) begin
        if (busy) begin
          buf_refused <= 1'b1;
          ack         <= 1'b1;
          rdata       <= 32'd0;
        end else begin
          b_act   <= 1'b1;
          b_step  <= 3'd0;
          buf_adr <= {addr[8:2], 2'b00};
          if (we) begin
            buf_we <= 1'b1;
            buf_wr <= wdata[7:0];
          end
        end
      end

      if (b_act) begin
        b_step <= b_step + 3'd1;
        if (we) begin
          // bytes 1..3 follow byte 0, one a cycle
          if (b_step < 3'd3) begin
            buf_adr <= buf_adr + 9'd1;
            buf_we  <= 1'b1;
            buf_wr  <= wdata[8*(b_step+3'd1)+:8];
          end else begin
            b_act <= 1'b0;
            ack   <= 1'b1;
            rdata <= 32'd0;
          end
        end else begin
          // address k presented in step k, its byte arrives in step k+1
          if (b_step < 3'd3) buf_adr <= buf_adr + 9'd1;
          if (b_step >= 3'd1) b_word <= {buf_rd, b_word[23:8]};
          if (b_step == 3'd4) begin
            b_act <= 1'b0;
            ack   <= 1'b1;
            rdata <= {buf_rd, b_word};
          end
        end
      end

      // ---- operations -----------------------------------------------------------
      if (busy && cycles != 32'hFFFF_FFFF) cycles <= cycles + 32'd1;

      if (do_init) begin
        // Always accepted: resets the engine, abandoning anything in flight.
        eng_rst_n  <= 1'b0;
        held       <= 1'b0;
        unlocked   <= 1'b0;
        last_op    <= 2'd1;
        last_ok    <= 1'b0;
        last_err   <= 1'b0;
        err_code_q <= '0;
        cycles     <= '0;
        wait_cnt   <= '0;
        ostate     <= O_RESET;
      end else if (do_read || do_write) begin
        if (do_write) unlocked <= 1'b0;  // spent, performed or not
        if (do_write && !unlocked) begin
          wr_refused <= 1'b1;
        end else if (busy || !e_present) begin
          op_refused <= 1'b1;
        end else begin
          kick       <= 1'b1;
          kick_we    <= do_write;
          last_op    <= do_write ? 2'd3 : 2'd2;
          last_ok    <= 1'b0;
          last_err   <= 1'b0;
          err_code_q <= '0;
          cycles     <= '0;
          wait_cnt   <= '0;
          ostate     <= O_WAIT_BUSY;
        end
      end else begin
        case (ostate)
          O_RESET: begin
            wait_cnt <= wait_cnt + 10'd1;
            if (wait_cnt == 10'd3) begin
              eng_rst_n <= 1'b1;
              wait_cnt  <= '0;
              ostate    <= O_WAIT_BUSY;
            end
          end
          O_WAIT_BUSY: begin
            wait_cnt <= wait_cnt + 10'd1;
            if (e_busy) begin
              ostate <= O_WAIT_END;
            end else if (wait_cnt == 10'h3FF) begin
              last_err   <= 1'b1;
              err_code_q <= 4'hF;
              ostate     <= O_IDLE;
            end
          end
          O_WAIT_END: begin
            // A transfer ends with done_o, or with err_o once busy_o falls.
            // busy_o may also fall between a re-init and the transfer it was
            // re-initializing for (a kick after an earlier error), so a low
            // busy_o alone ends only an INIT.
            if (e_done) begin
              last_ok <= 1'b1;
              ostate  <= O_IDLE;
            end else if (!e_busy && e_err) begin
              last_err   <= 1'b1;
              err_code_q <= e_code;
              ostate     <= O_IDLE;
            end else if (!e_busy && last_op == 2'd1) begin
              last_ok  <= e_present;
              last_err <= !e_present;
              if (!e_present) err_code_q <= 4'hF;
              ostate <= O_IDLE;
            end
          end
          default: ostate <= O_IDLE;
        endcase
      end
    end
  end

endmodule

`default_nettype wire
