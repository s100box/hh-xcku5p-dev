// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// spi_flash_model -- behavioral MT25QU serial NOR flash, x1 (extended SPI)
// protocol only, mode 0.
//
// It models the 256 Mb MT25QU256 the schematic lists (32 MB address space,
// ID 20 BB 19) so benches reach the 4-byte-address commands above 16 MB; the
// board's fitted MT25QU128 (20 BB 18) has the same command set.
//
//   * Reads: 03 READ and 0B FAST READ (3-byte address; 4-byte after B7),
//     13 / 0C (4-byte address), 9F/9E READ ID (JEDEC_ID then 0x10 0x44 and
//     zeros), 05 READ STATUS (bit 1 WEL, bit 0 WIP), 70 READ FLAG STATUS
//     (bit 7 = ready), 5A READ SFDP ("SFDP" at 0), B5/85/65/C8 read
//     configuration registers (erased/default values).
//   * Writes (need WEL, cleared after each): 02 PAGE PROGRAM (bits only go
//     1 -> 0, 256-byte page wrap), 20 4 KB and D8 64 KB erase, their 4-byte
//     address forms 12 / 21 / DC, C7/60 bulk erase (window only). WIP stays
//     set for WIP_NS after each. 06 WREN, 04 WRDI, B7/E9 4-byte address mode.
//   * The array reads back a fixed pattern (pattern(a)) except in a 64 KB
//     writable window at WIN_BASE, which starts with the same pattern.
//   * A selection whose first byte is 0xFF is the start-up all-ones burst
//     and is ignored (counted in ones_selects).
//   * Every opcode that selects the part is counted in op_seen[opcode];
//     selections counts the S# falls.
//   * Checker (errs): C high at an S# edge, W#/HOLD# not high while
//     selected, a program ending mid-byte, an erase of the wrong length, a
//     program or erase outside the window.
//
// DQ1 (the part's output) is driven TCLQV_NS after the falling C edge and
// floats while S# is high.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module spi_flash_model #(
    parameter logic        [23:0] JEDEC_ID = 24'h20BB19,     // Micron, 1.8V MT25QU, 256 Mb
    parameter logic        [31:0] WIN_BASE = 32'h00FF_0000,
    parameter int unsigned        WIP_NS   = 20_000,
    parameter int unsigned        TCLQV_NS = 6,
    parameter string              NAME     = "flash"
) (
    input  wire c,
    input  wire s_n,
    input  wire dq0,
    output wire dq1,
    input  wire w_n,
    input  wire hold_n
);

  localparam int unsigned WIN = 65536;

  logic [7:0] win[WIN];
  int unsigned op_seen[256];
  int unsigned selections;
  int unsigned ones_selects;
  int unsigned programs;
  int unsigned erases;
  int unsigned errs;
  int unsigned clocks_selected;  // C rising edges while selected, all time

  bit wel;
  realtime wip_until;
  bit addr4;

  function automatic logic [7:0] pattern(input logic [31:0] a);
    return a[7:0] ^ a[15:8] ^ a[23:16] ^ {7'd0, a[24]} ^ 8'h5A;
  endfunction

  function automatic logic [7:0] rd_byte(input logic [31:0] a);
    logic [31:0] m;
    logic [ 7:0] r;
    m = a & 32'h01FF_FFFF;
    if (m >= WIN_BASE && m < WIN_BASE + WIN) r = win[m-WIN_BASE];
    else r = pattern(m);
    return r;
  endfunction

  initial begin
    for (int i = 0; i < WIN; i++) win[i] = pattern(WIN_BASE + i);
    for (int i = 0; i < 256; i++) op_seen[i] = 0;
    selections      = 0;
    ones_selects    = 0;
    programs        = 0;
    erases          = 0;
    errs            = 0;
    clocks_selected = 0;
    wel             = 0;
    wip_until       = 0;
    addr4           = 0;
  end

  task automatic err(input string msg);
    errs++;
    $display("%s: %s at %0t", NAME, msg, $realtime);
  endtask

  // ---- per-selection state ------------------------------------------------
  int unsigned nbits;
  logic [7:0] op;
  logic [7:0] inb;
  logic [31:0] adr;
  int unsigned abytes;
  int unsigned hdr_bits;  // input bits before output (or data) starts
  bit outputs;
  logic [7:0] pp_buf[256];
  int unsigned pp_n;
  logic dq1_q;
  bit dq1_en;

  assign dq1 = (s_n === 1'b0 && dq1_en) ? dq1_q : 1'bz;

  always @(negedge s_n) begin
    if (c !== 1'b0) err("C not low at S# fall");
    selections++;
    nbits   = 0;
    outputs = 0;
    dq1_en  = 0;
    pp_n    = 0;
    adr     = 0;
  end

  always @(posedge s_n) begin
    if (c !== 1'b0) err("C not low at S# rise");
    dq1_en = 0;
    if (nbits >= 8 && op != 8'hFF) finish_cmd();
  end

  function automatic bit busy();
    return $realtime < wip_until;
  endfunction

  task automatic finish_cmd();
    case (op)
      8'h06:   if (nbits == 8) wel = 1;
      8'h04:   if (nbits == 8) wel = 0;
      8'hB7:   if (nbits == 8) addr4 = 1;
      8'hE9:   if (nbits == 8) addr4 = 0;
      8'h02, 8'h12: begin
        if (nbits % 8 != 0) err("program ended mid-byte");
        else if (wel && !busy() && nbits > 8 * (1 + abytes)) begin
          logic [31:0] m;
          m = adr & 32'h01FF_FFFF;
          if (m < WIN_BASE || m >= WIN_BASE + WIN)
            err($sformatf("program outside the window at %08h", m));
          else begin
            for (int i = 0; i < pp_n; i++) begin
              logic [31:0] a;
              a               = {m[31:8], 8'(m[7:0] + i)};
              win[a-WIN_BASE] = win[a-WIN_BASE] & pp_buf[i];
            end
            programs++;
            wip_until = $realtime + WIP_NS;
          end
        end
        wel = 0;
      end
      8'h20, 8'hD8, 8'h21, 8'hDC: begin
        if (nbits != 8 * (1 + abytes)) err("erase with a wrong length");
        else if (wel && !busy()) begin
          logic [31:0] m, sz;
          m  = adr & 32'h01FF_FFFF;
          sz = (op == 8'h20 || op == 8'h21) ? 4096 : 65536;
          m  = m & ~(sz - 1);
          if (m < WIN_BASE || m >= WIN_BASE + WIN)
            err($sformatf("erase outside the window at %08h", m));
          else begin
            for (int i = 0; i < sz; i++) win[m-WIN_BASE+i] = 8'hFF;
            erases++;
            wip_until = $realtime + WIP_NS;
          end
        end
        wel = 0;
      end
      8'hC7, 8'h60: begin
        if (wel && !busy()) begin
          for (int i = 0; i < WIN; i++) win[i] = 8'hFF;
          erases++;
          wip_until = $realtime + WIP_NS;
        end
        wel = 0;
      end
      default: ;
    endcase
  endtask

  task automatic decode_op();
    op_seen[op]++;
    abytes  = addr4 ? 4 : 3;
    outputs = 1;
    case (op)
      8'h03: hdr_bits = 8 + 8 * abytes;
      8'h0B: hdr_bits = 16 + 8 * abytes;
      8'h13: begin
        abytes   = 4;
        hdr_bits = 40;
      end
      8'h0C: begin
        abytes   = 4;
        hdr_bits = 48;
      end
      8'h5A: begin
        abytes   = 3;
        hdr_bits = 40;
      end
      8'h9F, 8'h9E, 8'h05, 8'h70, 8'hB5, 8'h85, 8'h65, 8'hC8: hdr_bits = 8;
      8'h12, 8'h21, 8'hDC: begin
        abytes  = 4;
        outputs = 0;
      end
      default: outputs = 0;
    endcase
  endtask

  function automatic logic [7:0] out_byte(input int unsigned k);
    case (op)
      8'h03, 8'h0B, 8'h13, 8'h0C: return rd_byte(adr + k);
      8'h9F, 8'h9E: begin
        case (k)
          0: return JEDEC_ID[23:16];
          1: return JEDEC_ID[15:8];
          2: return JEDEC_ID[7:0];
          3: return 8'h10;
          4: return 8'h44;
          default: return 8'h00;
        endcase
      end
      8'h05: return {6'd0, wel, busy()};
      8'h70: return {!busy(), 7'd0};
      8'hB5: return 8'hFF;
      8'h85: return 8'hFB;
      8'h65: return 8'hDF;
      8'hC8: return 8'h00;
      8'h5A: begin
        case (adr + k)
          0: return 8'h53;
          1: return 8'h46;
          2: return 8'h44;
          3: return 8'h50;
          default: return 8'hFF;
        endcase
      end
      default: return 8'hFF;
    endcase
  endfunction

  always @(posedge c) begin
    if (s_n === 1'b0) begin
      clocks_selected++;
      if (w_n !== 1'b1 || hold_n !== 1'b1) err("W# or HOLD# not high while selected");
      inb = {inb[6:0], dq0};
      nbits++;
      if (nbits == 8) begin
        op = inb;
        if (op == 8'hFF) ones_selects++;
        else decode_op();
      end else if (nbits > 8 && op != 8'hFF && nbits % 8 == 0) begin
        int unsigned k;
        k = nbits / 8 - 2;  // byte index after the opcode
        if (k < abytes) adr = {adr[23:0], inb};
        else if ((op == 8'h02 || op == 8'h12) && pp_n < 256) begin
          pp_buf[pp_n] = inb;
          pp_n++;
        end
      end
    end
  end

  always @(negedge c) begin
    if (s_n === 1'b0 && outputs && nbits >= hdr_bits) begin
      int unsigned bp;
      logic [7:0] ob;
      bp = nbits - hdr_bits;
      ob = out_byte(bp / 8);
      dq1_q  <= #(TCLQV_NS) ob[7-(bp%8)];
      dq1_en <= #(TCLQV_NS) 1'b1;
    end
  end

endmodule : spi_flash_model

`default_nettype wire
