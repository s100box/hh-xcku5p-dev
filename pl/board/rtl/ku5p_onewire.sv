// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_onewire -- 1-Wire master for the DS18B20 on header J11 (DQ = W13,
// 4.7K pull-up; the probe is powered from 3.3V, so no strong pull-up).
//
// The fabric makes the reset/presence sequence and the time slots; the host
// does ROM commands, CONVERT T, READ SCRATCHPAD and the CRC8. Commands and
// results are queued (32 deep each), so a transaction is one bridge write
// frame plus one read frame. dq_oe = 1 pulls the line low; dq_i is
// synchronized here.
//
// Standard-speed timing, Maxim AN126 (us): A 6, B 64, C 60, D 10, E 9, F 55,
// G 0, H 480, I 70, J 410. Write 1: low A, release B. Write 0: low C, release
// D. Read: low A, release E, sample, wait F. Reset: low H, release I, sample
// presence, wait J. The line must be high before every slot and reset; if it
// stays low for 1 ms, or is still low at the end of J, STUCK sets, PRESENCE
// clears and the rest of the queue is discarded.
//
// Registers (64-byte window; reset values in []):
//   0x00 CMD     W  push a command (a push when full is dropped and sets OVR).
//                   [2:0] op: 1 RESET, 2 WRITE_BIT ([8]), 3 READ_BIT,
//                   4 WRITE_BYTE ([15:8], LSB first), 5 READ_BYTE, others no-op
//   0x04 STATUS  [0] BUSY (running or queue not empty)  [1] PRESENCE (last
//                   RESET; cleared when one starts)  [8] LINE (live DQ)
//                W1C [3] STUCK  [4] OVR (CMD or RXFIFO full)
//                W  [16] FLUSH: empty the queue and RXFIFO
//   0x08 RXDATA  RO [7:0] last READ_BYTE, or the last READ_BIT in [0] [0]
//   0x0C RXFIFO  RO pop: [7:0] oldest result, [31] EMPTY
//   0x10 LEVELS  RO [7:0] command-queue level, [23:16] RXFIFO level
//
// Temperature: RESET, WRITE_BYTE 0xCC, 0x44; READ_BIT until 1 (<= 750 ms);
// RESET, 0xCC, 0xBE, READ_BYTE x 9; the CRC8 over all 9 is 0 and
// T = (int16)(b1:b0) / 16 degC.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_onewire #(
    parameter int unsigned CLK_HZ  = 100_000_000,
    parameter int unsigned CMDQ_AW = 5,
    parameter int unsigned RXQ_AW  = 5
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 5:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    output logic      dq_oe,
    input  wire logic dq_i
);

  localparam int unsigned US = CLK_HZ / 1_000_000;
  localparam logic [19:0] T_A = 20'(6 * US - 1);
  localparam logic [19:0] T_B = 20'(64 * US - 1);
  localparam logic [19:0] T_C = 20'(60 * US - 1);
  localparam logic [19:0] T_D = 20'(10 * US - 1);
  localparam logic [19:0] T_E = 20'(9 * US - 1);
  localparam logic [19:0] T_F = 20'(55 * US - 1);
  localparam logic [19:0] T_H = 20'(480 * US - 1);
  localparam logic [19:0] T_I = 20'(70 * US - 1);
  localparam logic [19:0] T_J = 20'(410 * US - 1);
  localparam logic [19:0] T_STUCK = 20'(1000 * US - 1);

  localparam logic [2:0] OpReset = 3'd1;
  localparam logic [2:0] OpWrBit = 3'd2;
  localparam logic [2:0] OpRdBit = 3'd3;
  localparam logic [2:0] OpWrByte = 3'd4;
  localparam logic [2:0] OpRdByte = 3'd5;

  localparam int unsigned CQ = 1 << CMDQ_AW;
  localparam int unsigned RQ = 1 << RXQ_AW;

  logic [1:0] dq_sync;
  always_ff @(posedge clk) begin
    if (!rst_n) dq_sync <= 2'b11;
    else dq_sync <= {dq_sync[0], dq_i};
  end
  wire dq_s = dq_sync[1];

  // ---- queues -------------------------------------------------------------
  logic [10:0] cq_mem[CQ];  // {op[2:0], byte[7:0]}
  logic [CMDQ_AW:0] cq_wr, cq_rd;
  wire [CMDQ_AW:0] cq_level = cq_wr - cq_rd;
  wire cq_empty = (cq_wr == cq_rd);
  wire cq_full = (cq_level == CQ[CMDQ_AW:0]);

  logic [7:0] rq_mem[RQ];
  logic [RXQ_AW:0] rq_wr, rq_rd;
  wire [RXQ_AW:0] rq_level = rq_wr - rq_rd;
  wire rq_empty = (rq_wr == rq_rd);
  wire rq_full = (rq_level == RQ[RXQ_AW:0]);

  // ---- engine -------------------------------------------------------------
  typedef enum logic [3:0] {
    S_IDLE,
    S_CHK,
    S_RST_LOW,
    S_RST_REL,
    S_RST_END,
    S_SLOT_LOW,
    S_SLOT_REL,
    S_SLOT_SMP,
    S_SLOT_END,
    S_DONE
  } st_e;

  st_e         st;
  logic [19:0] tmr;
  logic [ 2:0] op;
  logic [ 7:0] sh;  // bits to send (LSB first) / bits received (into [7])
  logic [ 2:0] bitn;
  logic        nbits8;  // byte operation (8 slots) vs bit operation (1 slot)
  logic        wr_slot;  // this slot writes sh[0]; else it reads
  logic presence, stuck, ovr;
  logic [7:0] rxdata;

  wire busy = (st != S_IDLE) || !cq_empty;

  wire wr_cmd = req && we && (addr[5:2] == 4'h0);
  wire wr_status = req && we && (addr[5:2] == 4'h1);
  wire rd_rxfifo = req && !we && (addr[5:2] == 4'h3);
  wire flush = wr_status && wdata[16];

  logic [31:0] status;
  always_comb begin
    status    = 32'd0;
    status[0] = busy;
    status[1] = presence;
    status[3] = stuck;
    status[4] = ovr;
    status[8] = dq_s;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack      <= 1'b0;
      rdata    <= 32'd0;
      cq_wr    <= '0;
      cq_rd    <= '0;
      rq_wr    <= '0;
      rq_rd    <= '0;
      st       <= S_IDLE;
      tmr      <= '0;
      op       <= '0;
      sh       <= '0;
      bitn     <= '0;
      nbits8   <= 1'b0;
      wr_slot  <= 1'b0;
      presence <= 1'b0;
      stuck    <= 1'b0;
      ovr      <= 1'b0;
      rxdata   <= 8'd0;
      dq_oe    <= 1'b0;
    end else begin
      // ------------------------------------------------------------ bus
      ack <= req;
      if (req && !we) begin
        case (addr[5:2])
          4'h1: rdata <= status;
          4'h2: rdata <= {24'd0, rxdata};
          4'h3: rdata <= rq_empty ? 32'h8000_0000 : {24'd0, rq_mem[rq_rd[RXQ_AW-1:0]]};
          4'h4: rdata <= {8'd0, 8'(rq_level), 8'd0, 8'(cq_level)};
          default: rdata <= 32'd0;
        endcase
      end else if (req) begin
        rdata <= 32'd0;
      end
      if (rd_rxfifo && !rq_empty) rq_rd <= rq_rd + 1'b1;
      if (wr_status) begin
        if (wdata[3]) stuck <= 1'b0;
        if (wdata[4]) ovr <= 1'b0;
      end
      if (wr_cmd) begin
        if (cq_full) ovr <= 1'b1;
        else begin
          cq_mem[cq_wr[CMDQ_AW-1:0]] <= {wdata[2:0], wdata[15:8]};
          cq_wr                      <= cq_wr + 1'b1;
        end
      end
      if (flush) begin
        cq_rd <= cq_wr;
        rq_rd <= rq_wr;
      end

      // ----------------------------------------------------------- engine
      case (st)
        S_IDLE: begin
          dq_oe <= 1'b0;
          if (!cq_empty && !flush) begin
            cq_rd <= cq_rd + 1'b1;
            op    <= cq_mem[cq_rd[CMDQ_AW-1:0]][10:8];
            sh    <= cq_mem[cq_rd[CMDQ_AW-1:0]][7:0];
            bitn  <= 3'd0;
            tmr   <= T_STUCK;
            case (cq_mem[cq_rd[CMDQ_AW-1:0]][10:8])
              OpReset: begin
                presence <= 1'b0;
                st       <= S_CHK;
              end
              OpWrBit, OpRdBit, OpWrByte, OpRdByte: st <= S_CHK;
              default: st <= S_IDLE;
            endcase
          end
        end

        // the line must be high before a reset or a slot
        S_CHK: begin
          if (dq_s) begin
            nbits8  <= (op == OpWrByte) || (op == OpRdByte);
            wr_slot <= (op == OpWrByte) || (op == OpWrBit);
            if (op == OpReset) begin
              dq_oe <= 1'b1;
              tmr   <= T_H;
              st    <= S_RST_LOW;
            end else begin
              dq_oe <= 1'b1;
              // write 1 and read: A; write 0: C
              if (((op == OpWrByte) || (op == OpWrBit)) && !sh[0]) tmr <= T_C;
              else tmr <= T_A;
              st <= S_SLOT_LOW;
            end
          end else if (tmr == 20'd0) begin
            stuck    <= 1'b1;
            presence <= 1'b0;
            cq_rd    <= cq_wr;
            st       <= S_IDLE;
          end else begin
            tmr <= tmr - 1'b1;
          end
        end

        S_RST_LOW: begin
          if (tmr == 20'd0) begin
            dq_oe <= 1'b0;
            tmr   <= T_I;
            st    <= S_RST_REL;
          end else tmr <= tmr - 1'b1;
        end
        S_RST_REL: begin
          if (tmr == 20'd0) begin
            presence <= !dq_s;
            tmr      <= T_J;
            st       <= S_RST_END;
          end else tmr <= tmr - 1'b1;
        end
        S_RST_END: begin
          if (tmr == 20'd0) begin
            if (!dq_s) begin
              stuck    <= 1'b1;
              presence <= 1'b0;
              cq_rd    <= cq_wr;
              st       <= S_IDLE;
            end else begin
              st <= S_DONE;
            end
          end else tmr <= tmr - 1'b1;
        end

        S_SLOT_LOW: begin
          if (tmr == 20'd0) begin
            dq_oe <= 1'b0;
            if (!wr_slot) tmr <= T_E;
            else if (sh[0]) tmr <= T_B;
            else tmr <= T_D;
            if (wr_slot) st <= S_SLOT_END;
            else st <= S_SLOT_SMP;
          end else tmr <= tmr - 1'b1;
        end
        S_SLOT_SMP: begin
          if (tmr == 20'd0) begin
            sh  <= {dq_s, sh[7:1]};
            tmr <= T_F;
            st  <= S_SLOT_END;
          end else tmr <= tmr - 1'b1;
        end
        S_SLOT_END: begin
          if (tmr == 20'd0) begin
            if (wr_slot) sh <= {1'b1, sh[7:1]};
            bitn <= bitn + 1'b1;
            if (nbits8 && bitn != 3'd7) begin
              tmr <= T_STUCK;
              st  <= S_CHK;
            end else begin
              st <= S_DONE;
            end
          end else tmr <= tmr - 1'b1;
        end

        S_DONE: begin
          if (op == OpRdByte || op == OpRdBit) begin
            // a bit read lands in sh[7]; move it to bit 0
            if (rq_full) ovr <= 1'b1;
            else begin
              rq_mem[rq_wr[RXQ_AW-1:0]] <= (op == OpRdBit) ? {7'd0, sh[7]} : sh;
              rq_wr                     <= rq_wr + 1'b1;
            end
            rxdata <= (op == OpRdBit) ? {7'd0, sh[7]} : sh;
          end
          st <= S_IDLE;
        end

        default: st <= S_IDLE;
      endcase
    end
  end

endmodule : ku5p_onewire

`default_nettype wire
