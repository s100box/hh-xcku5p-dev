// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_i2c -- byte-level I2C master, three instances: 0x800 PL_I2C (U4
// BL24C02 at 0x50; SCL W16, SDA AB14, 2.2K pull-ups), 0x840 the EEPROM bus (U16
// BL24C256 at 0x50, write-protected; U25 BL24C256 at 0x51; A9/B9, 4.7K),
// 0x880 the FMC bus (K9/K10), or a pair of the unlabeled bank-84 pins when
// GPIO MISC_OUT[3:1] selects one (see ku5p_board).
//
// The fabric makes bus conditions and moves bytes; the host does the device
// protocol. Commands are queued, so a whole transaction is one bridge frame
// (CMD 0x04 to CMD), and the bytes read pop from RXFIFO in another (CMD 0x03).
// Pins are open-drain (oe = 1 pulls low); the inputs are two-flop
// synchronized here.
//
// Timing: a bit is four phases of PRESCALE+1 clk cycles, SCL low for two (SDA
// changes after the first) and high for two (SDA sampled after the first), so
// SCL = 100 MHz / (4 * (PRESCALE+1)): 249 gives 100 kHz, 64 the fastest that
// meets Fast-mode tLOW >= 1.3 us. START hold, repeated-START setup, STOP setup
// and bus-free time are two phases. High phases count from SCL seen high (and
// bus-free from SDA seen high), so clock stretching or a slow rise lengthens
// the period instead of shortening tHIGH.
//
// Registers (64-byte window; reset values in []):
//   0x00 CMD      W  push a command (64-deep queue; a push when full is dropped
//                    and sets OVR). [3:0] op: 1 START (repeated if owned),
//                    2 STOP, 3 WRITE byte [15:8], 4 READ + ACK, 5 READ + NACK,
//                    6 BUS_CLEAR (9 clocks with SDA released, then STOP),
//                    others no-op
//   0x04 STATUS   [0] BUSY (running or queue not empty)  [2] NAK (last WRITE)
//                 W1C [3] NAK_SEEN  [4] ARB_LOST (SDA low while released during
//                    a WRITE bit, SDA not rising after STOP, or START found the
//                    bus not free)  [5] TIMEOUT (SCL held low past TIMEOUT)
//                    [6] OVR (CMD or RXFIFO full)
//                 RO [7] OWNED (START..STOP)  [8] SCL  [9] SDA  [10] STUCK (idle
//                    and not owned, yet a line low for TIMEOUT; use BUS_CLEAR)
//                 W  [16] FLUSH: empty the queue and RXFIFO (a running command
//                    finishes)
//                 ARB_LOST and TIMEOUT also release both lines, drop OWNED and
//                 discard the queue, so a transaction never runs on past a
//                 broken bus.
//   0x08 RXDATA   RO [7:0] the last byte READ
//   0x0C PRESCALE RW [15:0] phase length - 1 [249]; below 4 acts as 4; change
//                    only while idle
//   0x10 TIMEOUT  RW [15:0] stretch and STUCK limit in 1024-clk units [977 =
//                    10.0 ms]; 0 acts as 1
//   0x14 RXFIFO   RO pop: [7:0] oldest byte, [31] EMPTY. 64 deep
//   0x18 LEVELS   RO [7:0] command-queue level, [23:16] RXFIFO level
//
// Random read: START, WRITE 0xA0, WRITE a, START, WRITE 0xA1, READ+ACK x
// (n-1), READ+NACK, STOP; wait for BUSY = 0; check NAK_SEEN, ARB_LOST and
// TIMEOUT; pop n bytes. After a page write, ACK-poll (START, WRITE 0xA0, STOP)
// until NAK = 0.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_i2c #(
    parameter int unsigned CMDQ_AW = 6,  // command queue: 2^CMDQ_AW entries
    parameter int unsigned RXQ_AW  = 6   // RXFIFO: 2^RXQ_AW entries
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 5:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    output logic      scl_oe,
    output logic      sda_oe,
    input  wire logic scl_i,
    input  wire logic sda_i
);

  localparam logic [3:0] OpStart = 4'd1;
  localparam logic [3:0] OpStop = 4'd2;
  localparam logic [3:0] OpWrite = 4'd3;
  localparam logic [3:0] OpReadAck = 4'd4;
  localparam logic [3:0] OpReadNack = 4'd5;
  localparam logic [3:0] OpClear = 4'd6;

  localparam int unsigned CQ = 1 << CMDQ_AW;
  localparam int unsigned RQ = 1 << RXQ_AW;

  // ---- input synchronizers ------------------------------------------------
  logic [1:0] scl_sync, sda_sync;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      scl_sync <= 2'b11;
      sda_sync <= 2'b11;
    end else begin
      scl_sync <= {scl_sync[0], scl_i};
      sda_sync <= {sda_sync[0], sda_i};
    end
  end
  wire scl_s = scl_sync[1];
  wire sda_s = sda_sync[1];

  // ---- registers ----------------------------------------------------------
  logic [15:0] prescale, timeout;
  logic nak, nak_seen, arb_lost, tmo_err, ovr, owned;
  logic [7:0] rxdata;

  wire [15:0] pre_eff = (prescale < 16'd4) ? 16'd4 : prescale;
  wire [15:0] tmo_eff = (timeout == 16'd0) ? 16'd1 : timeout;
  wire [17:0] ph1 = {2'b00, pre_eff} - 18'd1;  // one phase  = pre_eff+1 cycles
  wire [17:0] ph2 = {1'b0, pre_eff, 1'b0};     // two phases = 2*(pre_eff+1)

  // ---- queues -------------------------------------------------------------
  logic [11:0] cq_mem[CQ];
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
  typedef enum logic [4:0] {
    S_IDLE,
    S_DELAY,
    S_SCLHI,
    S_STA_A,
    S_STA_B,
    S_RS_A,
    S_RS_B,
    S_RS_C,
    S_BIT_A,
    S_BIT_B,
    S_BIT_C,
    S_BIT_D,
    S_BIT_E,
    S_BIT_F,
    S_STO_A,
    S_STO_B,
    S_STO_C,
    S_STO_D,
    S_STO_E,
    S_STO_F,
    S_CLR_A,
    S_CLR_B,
    S_CLR_C,
    S_DONE
  } st_e;

  st_e st, ret;
  logic [17:0] tmr;
  logic [25:0] stretch_cnt;
  logic [25:0] idle_low_cnt;
  logic [8:0] sh, rxsh;
  logic [3:0] bitn;
  logic is_write;

  wire stretch_over = (stretch_cnt[25:10] >= tmo_eff);
  wire stuck = (idle_low_cnt[25:10] >= tmo_eff);
  wire busy = (st != S_IDLE) || !cq_empty;

  // bus decode strobes
  wire wr_cmd = req && we && (addr[5:2] == 4'h0);
  wire wr_status = req && we && (addr[5:2] == 4'h1);
  wire rd_rxfifo = req && !we && (addr[5:2] == 4'h5);
  wire flush = wr_status && wdata[16];

  logic [31:0] status;
  always_comb begin
    status     = 32'd0;
    status[0]  = busy;
    status[2]  = nak;
    status[3]  = nak_seen;
    status[4]  = arb_lost;
    status[5]  = tmo_err;
    status[6]  = ovr;
    status[7]  = owned;
    status[8]  = scl_s;
    status[9]  = sda_s;
    status[10] = stuck;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack          <= 1'b0;
      rdata        <= 32'd0;
      prescale     <= 16'd249;
      timeout      <= 16'd977;
      nak          <= 1'b0;
      nak_seen     <= 1'b0;
      arb_lost     <= 1'b0;
      tmo_err      <= 1'b0;
      ovr          <= 1'b0;
      owned        <= 1'b0;
      rxdata       <= 8'd0;
      cq_wr        <= '0;
      cq_rd        <= '0;
      rq_wr        <= '0;
      rq_rd        <= '0;
      st           <= S_IDLE;
      ret          <= S_IDLE;
      tmr          <= '0;
      stretch_cnt  <= '0;
      idle_low_cnt <= '0;
      sh           <= '1;
      rxsh         <= '0;
      bitn         <= '0;
      is_write     <= 1'b0;
      scl_oe       <= 1'b0;
      sda_oe       <= 1'b0;
    end else begin
      // ------------------------------------------------------------ bus
      ack <= req;
      if (req && !we) begin
        case (addr[5:2])
          4'h1: rdata <= status;
          4'h2: rdata <= {24'd0, rxdata};
          4'h3: rdata <= {16'd0, prescale};
          4'h4: rdata <= {16'd0, timeout};
          4'h5: rdata <= rq_empty ? 32'h8000_0000 : {24'd0, rq_mem[rq_rd[RXQ_AW-1:0]]};
          4'h6: rdata <= {8'd0, 8'(rq_level), 8'd0, 8'(cq_level)};
          default: rdata <= 32'd0;
        endcase
      end else if (req) begin
        rdata <= 32'd0;
      end
      if (rd_rxfifo && !rq_empty) rq_rd <= rq_rd + 1'b1;
      if (req && we) begin
        case (addr[5:2])
          4'h3: prescale <= wdata[15:0];
          4'h4: timeout <= wdata[15:0];
          default: ;
        endcase
      end
      if (wr_status) begin
        if (wdata[3]) nak_seen <= 1'b0;
        if (wdata[4]) arb_lost <= 1'b0;
        if (wdata[5]) tmo_err <= 1'b0;
        if (wdata[6]) ovr <= 1'b0;
      end
      if (wr_cmd) begin
        if (cq_full) ovr <= 1'b1;
        else begin
          cq_mem[cq_wr[CMDQ_AW-1:0]] <= {wdata[3:0], wdata[15:8]};
          cq_wr                      <= cq_wr + 1'b1;
        end
      end
      if (flush) begin
        cq_rd <= cq_wr;
        rq_rd <= rq_wr;
      end

      // ------------------------------------------------------ stuck watch
      if (st == S_IDLE && !owned && (!scl_s || !sda_s)) begin
        if (!stuck) idle_low_cnt <= idle_low_cnt + 1'b1;
      end else begin
        idle_low_cnt <= '0;
      end

      // ----------------------------------------------------------- engine
      case (st)
        S_IDLE: begin
          if (!cq_empty && !flush) begin
            cq_rd <= cq_rd + 1'b1;
            bitn  <= 4'd0;
            case (cq_mem[cq_rd[CMDQ_AW-1:0]][11:8])
              OpStart: begin
                if (owned) st <= S_RS_A;
                else st <= S_STA_A;
              end
              OpStop:  st <= S_STO_A;
              OpWrite: begin
                sh       <= {cq_mem[cq_rd[CMDQ_AW-1:0]][7:0], 1'b1};
                is_write <= 1'b1;
                st       <= S_BIT_A;
              end
              OpReadAck: begin
                sh       <= {8'hFF, 1'b0};
                is_write <= 1'b0;
                st       <= S_BIT_A;
              end
              OpReadNack: begin
                sh       <= {8'hFF, 1'b1};
                is_write <= 1'b0;
                st       <= S_BIT_A;
              end
              OpClear: begin
                owned <= 1'b0;
                st    <= S_CLR_A;
              end
              default: st <= S_IDLE;
            endcase
          end
        end

        S_DELAY: begin
          if (tmr == 18'd0) st <= ret;
          else tmr <= tmr - 1'b1;
        end

        // SCL has just been released: wait until it is seen high.
        S_SCLHI: begin
          if (scl_s) begin
            stretch_cnt <= '0;
            st          <= ret;
          end else if (stretch_over) begin
            tmo_err     <= 1'b1;
            scl_oe      <= 1'b0;
            sda_oe      <= 1'b0;
            owned       <= 1'b0;
            cq_rd       <= cq_wr;
            stretch_cnt <= '0;
            st          <= S_IDLE;
          end else begin
            stretch_cnt <= stretch_cnt + 1'b1;
          end
        end

        // START from a free bus: SDA falls with SCL high, then SCL falls.
        S_STA_A: begin
          if (!scl_s || !sda_s) begin
            arb_lost <= 1'b1;
            scl_oe   <= 1'b0;
            sda_oe   <= 1'b0;
            owned    <= 1'b0;
            cq_rd    <= cq_wr;
            st       <= S_IDLE;
          end else begin
            sda_oe <= 1'b1;
            tmr    <= ph2;
            ret    <= S_STA_B;
            st     <= S_DELAY;
          end
        end
        S_STA_B: begin
          scl_oe <= 1'b1;
          owned  <= 1'b1;
          tmr    <= ph1;
          ret    <= S_DONE;
          st     <= S_DELAY;
        end

        // repeated START: release SDA with SCL low, raise SCL, then START.
        S_RS_A: begin
          sda_oe <= 1'b0;
          tmr    <= ph1;
          ret    <= S_RS_B;
          st     <= S_DELAY;
        end
        S_RS_B: begin
          scl_oe <= 1'b0;
          ret    <= S_RS_C;
          st     <= S_SCLHI;
        end
        S_RS_C: begin
          tmr <= ph2;
          ret <= S_STA_A;
          st  <= S_DELAY;
        end

        // one bit of a byte: sh[8] goes out, SDA is sampled mid-high.
        S_BIT_A: begin
          sda_oe <= !sh[8];
          tmr    <= ph1;
          ret    <= S_BIT_B;
          st     <= S_DELAY;
        end
        S_BIT_B: begin
          scl_oe <= 1'b0;
          ret    <= S_BIT_C;
          st     <= S_SCLHI;
        end
        S_BIT_C: begin
          tmr <= ph1;
          ret <= S_BIT_D;
          st  <= S_DELAY;
        end
        S_BIT_D: begin
          rxsh <= {rxsh[7:0], sda_s};
          if (is_write && (bitn < 4'd8) && sh[8] && !sda_s) begin
            arb_lost <= 1'b1;
            scl_oe   <= 1'b0;
            sda_oe   <= 1'b0;
            owned    <= 1'b0;
            cq_rd    <= cq_wr;
            st       <= S_IDLE;
          end else begin
            tmr <= ph1;
            ret <= S_BIT_E;
            st  <= S_DELAY;
          end
        end
        S_BIT_E: begin
          scl_oe <= 1'b1;
          tmr    <= ph1;
          ret    <= S_BIT_F;
          st     <= S_DELAY;
        end
        S_BIT_F: begin
          sh   <= {sh[7:0], 1'b1};
          bitn <= bitn + 1'b1;
          if (bitn == 4'd8) begin
            sda_oe <= 1'b0;  // SCL is low: let the slave drive its next bit
            if (is_write) begin
              nak <= rxsh[0];
              if (rxsh[0]) nak_seen <= 1'b1;
            end else begin
              rxdata <= rxsh[8:1];
              if (rq_full) ovr <= 1'b1;
              else begin
                rq_mem[rq_wr[RXQ_AW-1:0]] <= rxsh[8:1];
                rq_wr                     <= rq_wr + 1'b1;
              end
            end
            st <= S_DONE;
          end else begin
            st <= S_BIT_A;
          end
        end

        // STOP: SCL low, SDA low, SCL high, SDA high (from any state).
        S_STO_A: begin
          scl_oe <= 1'b1;
          tmr    <= ph1;
          ret    <= S_STO_B;
          st     <= S_DELAY;
        end
        S_STO_B: begin
          sda_oe <= 1'b1;
          tmr    <= ph1;
          ret    <= S_STO_C;
          st     <= S_DELAY;
        end
        S_STO_C: begin
          scl_oe <= 1'b0;
          ret    <= S_STO_D;
          st     <= S_SCLHI;
        end
        S_STO_D: begin
          tmr <= ph2;
          ret <= S_STO_E;
          st  <= S_DELAY;
        end
        S_STO_E: begin
          sda_oe <= 1'b0;
          st     <= S_STO_F;
        end
        // bus-free time counts from SDA seen high; SDA that never rises is
        // someone else holding the bus
        S_STO_F: begin
          owned <= 1'b0;
          if (sda_s) begin
            stretch_cnt <= '0;
            tmr         <= ph2;
            ret         <= S_DONE;
            st          <= S_DELAY;
          end else if (stretch_over) begin
            arb_lost    <= 1'b1;
            cq_rd       <= cq_wr;
            stretch_cnt <= '0;
            st          <= S_IDLE;
          end else begin
            stretch_cnt <= stretch_cnt + 1'b1;
          end
        end

        // BUS_CLEAR: nine clocks with SDA released, then STOP.
        S_CLR_A: begin
          sda_oe <= 1'b0;
          scl_oe <= 1'b1;
          tmr    <= ph2;
          ret    <= S_CLR_B;
          st     <= S_DELAY;
        end
        S_CLR_B: begin
          scl_oe <= 1'b0;
          ret    <= S_CLR_C;
          st     <= S_SCLHI;
        end
        S_CLR_C: begin
          bitn <= bitn + 1'b1;
          tmr  <= ph2;
          if (bitn == 4'd8) ret <= S_STO_A;
          else ret <= S_CLR_A;
          st <= S_DELAY;
        end

        S_DONE: st <= S_IDLE;

        default: st <= S_IDLE;
      endcase
    end
  end

endmodule : ku5p_i2c

`default_nettype wire
