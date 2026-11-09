// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_uart_bridge -- one CP2105 UART port to one register-bus master.
//
// Protocol (SPEC.md, "The UART bridge protocol"), 8N1 at BAUD, big-endian:
//   host -> board   A5 CMD A23..16 A15..8 A7..0 N [ (N+1) x 4 data, writes ]
//   board -> host   5A STATUS [ (N+1) x 4 data for reads, 4 ID bytes for ping ]
//   CMD 00 ping (STATUS then the 4-byte design ID), 01/02 read/write N+1 words
//   at incrementing addresses, 03/04 read/write N+1 words at one address;
//   any other CMD replies 5A 02 after its header. STATUS [0] a word timed out on the
//   bus (it reads 32'hDEAD_BEEF)  [1] unknown CMD. Address bits 1:0 are
//   ignored and the address wraps within 24 bits.
//
// Framing: bytes before an A5, and bytes arriving while a command executes or
// replies, are discarded. More than TIMEOUT_MS between two bytes of a frame,
// or a byte with a framing error, abandons the frame.
//
// The whole command goes through a 256 x 32 buffer (one RAMB18). Write data is
// collected before the bus is requested, so an abandoned frame writes nothing
// and the bus is never held for the ~11 ms a 256-word frame takes to arrive.
// Reads gather every word before the reply starts, because STATUS precedes
// the data and must say whether any word timed out.
//
// Bus side: m_lock holds the arbiter's grant (ku5p_bus_arb) from before the
// first request through the last ack; one request is outstanding at a time.
//
// Baud: uart_baud_dds synthesizes 16 x BAUD exactly on average, each edge
// within one clk of ideal, without accumulating. An integer divider from
// 100 MHz would give 892,857 baud, 3.1 % slow.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_uart_bridge #(
    parameter int unsigned CLK_HZ     = 100_000_000,
    parameter int unsigned BAUD       = 921_600,
    parameter int unsigned TIMEOUT_MS = 20
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        rxd,  // from the CP2105 (idle high)
    output logic             txd,  // to the CP2105 (idle high)
    input  wire logic [31:0] id,   // design ID returned by ping

    // register-bus master, through ku5p_bus_arb
    output logic             m_lock,
    input  wire logic        m_gnt,
    output logic             m_req,
    output logic             m_we,
    output logic      [23:0] m_addr,
    output logic      [31:0] m_wdata,
    input  wire logic        m_ack,
    input  wire logic [31:0] m_rdata,
    input  wire logic        m_timeout
);

  localparam int unsigned REF_HZ = 16 * BAUD;
  localparam int unsigned IBT_CYCLES = (CLK_HZ / 1000) * TIMEOUT_MS;
  localparam int unsigned IBT_W = $clog2(IBT_CYCLES + 1);

  // ---- UART ----------------------------------------------------------------
  logic       samp16_tick;
  logic       bit_tick;
  logic [7:0] rx_byte;
  logic [2:0] rx_err;
  logic       rx_stb;
  logic       tx_we;
  logic [7:0] tx_byte;
  logic       tx_ready;

  uart_baud_dds #(
      .CLK_HZ(CLK_HZ),
      .REF_HZ(REF_HZ)
  ) u_baud (
      .clk_i        (clk),
      .nrst_i       (rst_n),
      .divisor_i    (16'd1),
      .resync_i     (1'b0),
      .samp16_tick_o(samp16_tick),
      .bit_tick_o   (bit_tick)
  );

  uart_rx_core u_rx (
      .clk_i         (clk),
      .nrst_i        (rst_n),
      .samp16_tick_i (samp16_tick),
      .rxd_i         (rxd),
      .word_len_i    (2'd3),
      .parity_en_i   (1'b0),
      .parity_even_i (1'b0),
      .parity_stick_i(1'b0),
      .data_o        (rx_byte),
      .err_o         (rx_err),
      .parity_bit_o  (),
      .stb_o         (rx_stb)
  );

  uart_tx_core u_tx (
      .clk_i         (clk),
      .nrst_i        (rst_n),
      .baud_tick_i   (bit_tick),
      .data_i        (tx_byte),
      .we_i          (tx_we),
      .word_len_i    (2'd3),
      .parity_en_i   (1'b0),
      .parity_even_i (1'b0),
      .parity_stick_i(1'b0),
      .stop2_i       (1'b0),
      .break_i       (1'b0),
      .ready_o       (tx_ready),
      .tx_idle_o     (),
      .txd_o         (txd)
  );

  // ---- command buffer: 256 x 32, one write port, one registered read -------
  logic [31:0] buf_mem   [256];
  logic        buf_we;
  logic [ 7:0] buf_waddr;
  logic [31:0] buf_wdata;
  logic [ 7:0] buf_raddr;
  logic [31:0] buf_rdata;

  always_ff @(posedge clk) begin
    if (buf_we) buf_mem[buf_waddr] <= buf_wdata;
    buf_rdata <= buf_mem[buf_raddr];
  end

  // ---- command sequencer ---------------------------------------------------
  localparam logic [3:0] StIdle = 4'd0;  // hunting for A5
  localparam logic [3:0] StHdr = 4'd1;  // CMD, 3 address bytes, N
  localparam logic [3:0] StWdata = 4'd2;  // (N+1) x 4 write data bytes
  localparam logic [3:0] StLock = 4'd3;  // asking the arbiter
  localparam logic [3:0] StFetch = 4'd4;  // buffer read of the next write word
  localparam logic [3:0] StIssue = 4'd5;  // present the request
  localparam logic [3:0] StWait = 4'd6;  // wait for the ack
  localparam logic [3:0] StTx = 4'd7;  // reply bytes out
  localparam logic [3:0] StTxGap = 4'd8;  // one cycle for the next buffer word

  localparam logic [7:0] CmdPing = 8'h00;
  localparam logic [7:0] CmdRdInc = 8'h01;
  localparam logic [7:0] CmdWrInc = 8'h02;
  localparam logic [7:0] CmdRdFix = 8'h03;
  localparam logic [7:0] CmdWrFix = 8'h04;

  logic [      3:0] state;
  logic [      2:0] hdr_cnt;  // header byte index 0..4
  logic [      7:0] cmd;
  logic [     23:0] base_addr;
  logic [      7:0] nwords_m1;  // N
  logic [      1:0] byte_cnt;  // byte within a data word
  logic [     23:0] wacc;  // write word being assembled (first 3 bytes)
  logic [      7:0] word_idx;  // bus word index / write buffer index
  logic [     23:0] cur_addr;
  logic             is_write;
  logic             incr;
  logic             st_timeout;
  logic             st_badcmd;
  logic             rep_data;  // reply carries buffer data (a read)
  logic             rep_ping;  // reply carries the ID
  logic [     10:0] tx_pos;  // 0 = 5A, 1 = STATUS, 2.. = data bytes
  logic [     10:0] tx_last;  // tx_pos of the reply's final byte (<= 1025)
  logic [IBT_W-1:0] ibt;  // cycles since the last byte of this frame

  wire              rx_ok = rx_stb && !rx_err[1];
  wire              rx_bad = rx_stb && rx_err[1];
  wire              in_frame = (state == StHdr) || (state == StWdata);

  assign m_lock = (state == StLock) || (state == StFetch) ||
                  (state == StIssue) || (state == StWait);

  // Reply byte for tx_pos. Data bytes are big-endian, so byte k of a word
  // is bits 31-8k..24-8k; the buffer's read address is the word index.
  logic [10:0] dbyte;  // data byte index = tx_pos - 2
  logic [31:0] src_word;
  logic [ 7:0] data_byte;
  assign dbyte = tx_pos - 11'd2;
  assign src_word = rep_ping ? id : buf_rdata;
  assign data_byte = (dbyte[1:0] == 2'd0) ? src_word[31:24] :
                     (dbyte[1:0] == 2'd1) ? src_word[23:16] :
                     (dbyte[1:0] == 2'd2) ? src_word[15:8]  : src_word[7:0];
  assign tx_byte   = (tx_pos == 11'd0) ? 8'h5A :
                     (tx_pos == 11'd1) ? {6'd0, st_badcmd, st_timeout} : data_byte;
  assign tx_we = (state == StTx) && tx_ready;

  // Buffer ports: writes come from the receiver (StWdata) or the bus
  // (StWait, reads); reads go to the bus (StFetch) or the transmitter.
  assign buf_we    = (state == StWdata) ? (rx_ok && byte_cnt == 2'd3) :
                     (state == StWait)  ? (m_ack && !is_write) : 1'b0;
  assign buf_waddr = word_idx;
  assign buf_wdata = (state == StWdata) ? {wacc, rx_byte} : m_rdata;
  assign buf_raddr = (state == StTx || state == StTxGap) ? dbyte[9:2] : word_idx;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state      <= StIdle;
      hdr_cnt    <= 3'd0;
      cmd        <= 8'd0;
      base_addr  <= 24'd0;
      nwords_m1  <= 8'd0;
      byte_cnt   <= 2'd0;
      wacc       <= 24'd0;
      word_idx   <= 8'd0;
      cur_addr   <= 24'd0;
      is_write   <= 1'b0;
      incr       <= 1'b0;
      st_timeout <= 1'b0;
      st_badcmd  <= 1'b0;
      rep_data   <= 1'b0;
      rep_ping   <= 1'b0;
      tx_pos     <= 11'd0;
      tx_last    <= 11'd0;
      ibt        <= '0;
      m_req      <= 1'b0;
      m_we       <= 1'b0;
      m_addr     <= 24'd0;
      m_wdata    <= 32'd0;
    end else begin
      m_req <= 1'b0;

      // Inter-byte timer: runs only inside a frame, restarts on every byte.
      if (!in_frame || rx_stb) ibt <= '0;
      else if (ibt != IBT_W'(IBT_CYCLES)) ibt <= ibt + 1'b1;

      case (state)
        StIdle: begin
          hdr_cnt  <= 3'd0;
          byte_cnt <= 2'd0;
          word_idx <= 8'd0;
          if (rx_ok && rx_byte == 8'hA5) state <= StHdr;
        end

        StHdr: begin
          if (rx_bad || ibt == IBT_W'(IBT_CYCLES)) begin
            state <= StIdle;
          end else if (rx_ok) begin
            hdr_cnt <= hdr_cnt + 3'd1;
            case (hdr_cnt)
              3'd0: cmd <= rx_byte;
              3'd1: base_addr[23:16] <= rx_byte;
              3'd2: base_addr[15:8] <= rx_byte;
              3'd3: base_addr[7:0] <= rx_byte;
              default: begin
                nwords_m1  <= rx_byte;
                st_timeout <= 1'b0;
                st_badcmd  <= 1'b0;
                rep_data   <= 1'b0;
                rep_ping   <= 1'b0;
                tx_pos     <= 11'd0;
                cur_addr   <= {base_addr[23:2], 2'b00};
                word_idx   <= 8'd0;
                byte_cnt   <= 2'd0;
                is_write   <= (cmd == CmdWrInc) || (cmd == CmdWrFix);
                incr       <= (cmd == CmdRdInc) || (cmd == CmdWrInc);
                case (cmd)
                  CmdPing: begin
                    rep_ping <= 1'b1;
                    tx_last  <= 11'd5;
                    state    <= StTx;
                  end
                  CmdRdInc, CmdRdFix: begin
                    rep_data <= 1'b1;
                    tx_last  <= {1'b0, rx_byte, 2'b11} + 11'd2;
                    state    <= StLock;
                  end
                  CmdWrInc, CmdWrFix: begin
                    tx_last <= 11'd1;
                    state   <= StWdata;
                  end
                  default: begin
                    st_badcmd <= 1'b1;
                    tx_last   <= 11'd1;
                    state     <= StTx;
                  end
                endcase
              end
            endcase
          end
        end

        StWdata: begin
          if (rx_bad || ibt == IBT_W'(IBT_CYCLES)) begin
            state <= StIdle;
          end else if (rx_ok) begin
            byte_cnt <= byte_cnt + 2'd1;
            case (byte_cnt)
              2'd0: wacc[23:16] <= rx_byte;
              2'd1: wacc[15:8] <= rx_byte;
              2'd2: wacc[7:0] <= rx_byte;
              default: begin  // buffer write happens combinationally above
                if (word_idx == nwords_m1) begin
                  word_idx <= 8'd0;
                  state    <= StLock;
                end else begin
                  word_idx <= word_idx + 8'd1;
                end
              end
            endcase
          end
        end

        StLock: begin
          if (m_gnt) state <= StFetch;
        end

        StFetch: begin
          state <= StIssue;  // buf_rdata = buffer[word_idx] next cycle
        end

        StIssue: begin
          m_req   <= 1'b1;
          m_we    <= is_write;
          m_addr  <= cur_addr;
          m_wdata <= buf_rdata;
          state   <= StWait;
        end

        StWait: begin
          if (m_ack) begin
            if (m_timeout) st_timeout <= 1'b1;
            if (word_idx == nwords_m1) begin
              state <= StTxGap;
            end else begin
              word_idx <= word_idx + 8'd1;
              if (incr) cur_addr <= cur_addr + 24'd4;
              state <= StFetch;
            end
          end
        end

        // One idle cycle before each data word so the buffer's registered
        // read of the new word index has landed before its first byte.
        StTxGap: begin
          state <= StTx;
        end

        StTx: begin
          if (tx_ready) begin
            if (tx_pos == tx_last) begin
              state <= StIdle;
            end else begin
              tx_pos <= tx_pos + 11'd1;
              // Crossing into a new data word of a read: refetch.
              if (rep_data && tx_pos >= 11'd1 && tx_pos[1:0] == 2'b01) state <= StTxGap;
            end
          end
        end

        default: state <= StIdle;
      endcase
    end
  end

endmodule

`default_nettype wire
