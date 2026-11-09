// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ds18b20_model -- behavioral DS18B20 (externally powered) on a 1-Wire line.
//
//   * Reset: the line held low for 470 us or more; 30 us after it rises the
//     part answers with a 120 us presence pulse.
//   * Slots start at a falling edge. The part samples a written bit 30 us
//     after the edge; a 0 it sends is held low for 30 us from the edge.
//   * ROM commands: 0x33 READ ROM, 0x55 MATCH ROM, 0xCC SKIP ROM, 0xF0 SEARCH
//     ROM (0xEC ALARM SEARCH: no alarm, so the part drops out).
//   * Function commands: 0x44 CONVERT T (read slots return 0 until the
//     conversion ends, CONV_NS at 12 bits, halved per resolution step; the
//     scratchpad takes TEMP_RAW when it starts),
//     0xBE READ SCRATCHPAD (9 bytes, byte 8 = CRC8), 0x4E WRITE SCRATCHPAD
//     (TH, TL, config), 0x48 COPY (a no-op: TH/TL/config are one copy here),
//     0xB8 RECALL, 0xB4 READ POWER SUPPLY (1 = external supply).
//   * present = 0 disconnects the part (no presence pulse, no answer).
//   * Timing checker: a reset low for 470 us up to 480 us, write-1 low outside
//     1..15 us, write-0 low outside 60..120 us, a read slot the part answers
//     with 1 low outside 1..15 us, falling edges less than 61 us apart (a
//     60 us slot plus 1 us recovery); each is counted in timing_errs and
//     printed.
//
// dq is the line level; dq_pull = 1 pulls it low.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ds18b20_model #(
    parameter logic        [47:0] SERIAL   = 48'h0000_0B2E_61A7,
    parameter logic        [15:0] TEMP_RAW = 16'h0191,            // +25.0625 degC
    parameter int unsigned        CONV_NS  = 750_000_000,
    parameter string              NAME     = "ds18b20"
) (
    input  wire  dq,
    input  wire  present,
    output logic dq_pull
);

  localparam realtime US = 1000.0;

  function automatic logic [7:0] crc8_byte(input logic [7:0] crc, input logic [7:0] d);
    logic [7:0] c;
    c = crc;
    for (int i = 0; i < 8; i++) begin
      if ((c[0] ^ d[i]) == 1'b1) c = (c >> 1) ^ 8'h8C;
      else c = c >> 1;
    end
    return c;
  endfunction

  logic [63:0] rom;
  logic [ 7:0] scratch[9];
  logic [7:0] th_ee, tl_ee, cfg_ee;

  typedef enum int {
    D_IDLE,     // ignore slots until reset
    D_ROMCMD,
    D_READROM,
    D_MATCH,
    D_SEARCH,
    D_FUNC,
    D_TXBYTES,
    D_WRSCR,
    D_CONV,
    D_POWER
  } dstate_e;

  dstate_e           ds;
  int unsigned       nbit;  // bit counter inside the current state
  logic        [7:0] rxb;  // byte being received (LSB first)
  logic        [7:0] txbuf                                                      [9];
  int unsigned       ntx;  // bytes to send in D_TXBYTES
  int unsigned       srch_ph;  // search: 0 bit, 1 complement, 2 master's choice
  realtime           conv_done;
  bit                conv_ever;

  int unsigned       timing_errs;
  int unsigned       resets;
  int unsigned       presences;
  int unsigned       conversions;
  realtime           last_fall;
  realtime           last_reset_low;

  task automatic terr(input string msg);
    timing_errs++;
    $display("%s: timing %s at %0t", NAME, msg, $realtime);
  endtask

  function automatic logic [7:0] crc8_buf(input int n);
    logic [7:0] c;
    c = 8'h00;
    for (int i = 0; i < n; i++) c = crc8_byte(c, scratch[i]);
    return c;
  endfunction

  task automatic fill_scratch();
    scratch[0] = conv_ever ? TEMP_RAW[7:0] : 8'h50;  // power-up value 85 degC
    scratch[1] = conv_ever ? TEMP_RAW[15:8] : 8'h05;
    scratch[2] = th_ee;
    scratch[3] = tl_ee;
    scratch[4] = cfg_ee;
    scratch[5] = 8'hFF;
    scratch[6] = 8'h0C;
    scratch[7] = 8'h10;
    scratch[8] = crc8_buf(8);
  endtask

  initial begin
    logic [7:0] c;
    rom[7:0]  = 8'h28;
    rom[55:8] = SERIAL;
    c         = 8'h00;
    for (int i = 0; i < 7; i++) c = crc8_byte(c, rom[i*8+:8]);
    rom[63:56] = c;
    th_ee      = 8'h4B;
    tl_ee      = 8'h46;
    cfg_ee     = 8'h7F;
    conv_ever  = 0;
    fill_scratch();
    dq_pull     = 1'b0;
    ds          = D_IDLE;
    nbit        = 0;
    conv_done   = 0;
    timing_errs = 0;
    resets      = 0;
    presences   = 0;
    conversions = 0;
    last_fall   = -1e9;
  end

  // the bit this part puts on the line in the current slot (1 = release)
  function automatic bit tx_bit();
    case (ds)
      D_READROM: return rom[nbit];
      D_SEARCH: begin
        if (srch_ph == 0) return rom[nbit];
        else if (srch_ph == 1) return !rom[nbit];
        else return 1'b1;
      end
      D_TXBYTES: return (nbit < ntx * 8) ? txbuf[nbit/8][nbit%8] : 1'b1;
      D_CONV: return ($realtime >= conv_done);
      D_POWER: return 1'b1;
      default: return 1'b1;
    endcase
  endfunction

  function automatic bit is_tx();
    return (ds == D_READROM) || (ds == D_TXBYTES) || (ds == D_CONV) || (ds == D_POWER) ||
           (ds == D_SEARCH && srch_ph != 2);
  endfunction

  task automatic func_cmd(input logic [7:0] c);
    nbit = 0;
    case (c)
      8'h44: begin
        conversions++;
        conv_done = $realtime + (CONV_NS >> (3 - cfg_ee[6:5]));
        conv_ever = 1;
        fill_scratch();
        ds = D_CONV;
      end
      8'hBE: begin
        fill_scratch();
        for (int i = 0; i < 9; i++) txbuf[i] = scratch[i];
        ntx = 9;
        ds  = D_TXBYTES;
      end
      8'h4E:   ds = D_WRSCR;
      8'h48: begin  // copy scratchpad to EEPROM: instant here
        ds = D_IDLE;
      end
      8'hB8: begin
        fill_scratch();
        ds = D_POWER;  // recall done: read slots return 1
      end
      8'hB4:   ds = D_POWER;
      default: ds = D_IDLE;
    endcase
  endtask

  task automatic got_bit(input bit b);
    case (ds)
      D_ROMCMD: begin
        rxb[nbit] = b;
        nbit++;
        if (nbit == 8) begin
          nbit = 0;
          case (rxb)
            8'h33:   ds = D_READROM;
            8'h55:   ds = D_MATCH;
            8'hCC:   ds = D_FUNC;
            8'hF0: begin
              ds      = D_SEARCH;
              srch_ph = 0;
            end
            default: ds = D_IDLE;  // 0xEC with no alarm, or unknown
          endcase
        end
      end
      D_MATCH: begin
        if (b != rom[nbit]) ds = D_IDLE;
        else begin
          nbit++;
          if (nbit == 64) begin
            nbit = 0;
            ds   = D_FUNC;
          end
        end
      end
      D_SEARCH: begin
        if (srch_ph == 2) begin
          if (b != rom[nbit]) ds = D_IDLE;
          else begin
            nbit++;
            srch_ph = 0;
            if (nbit == 64) begin
              nbit = 0;
              ds   = D_FUNC;
            end
          end
        end
      end
      D_FUNC: begin
        rxb[nbit] = b;
        nbit++;
        if (nbit == 8) func_cmd(rxb);
      end
      D_WRSCR: begin
        rxb[nbit%8] = b;
        nbit++;
        if (nbit % 8 == 0) begin
          // Every item is a block: Verible's formatter does not converge on this
          // case when single-statement items sit beside a block item.
          case (nbit / 8)
            1: begin
              th_ee = rxb;
            end
            2: begin
              tl_ee = rxb;
            end
            3: begin
              cfg_ee = {1'b0, rxb[6:5], 5'b11111};
              ds     = D_IDLE;
            end
            default: ;
          endcase
          fill_scratch();
        end
      end
      default: ;
    endcase
  endtask

  task automatic sent_bit();
    case (ds)
      D_READROM: begin
        nbit++;
        if (nbit == 64) ds = D_IDLE;
      end
      D_SEARCH:  srch_ph = srch_ph + 1;
      D_TXBYTES: nbit++;
      default:   ;
    endcase
  endtask

  // ---- slot engine ----------------------------------------------------------
  realtime t_rise = 0;
  always @(posedge dq) t_rise = $realtime;

  initial begin
    realtime t0, low;
    bit txing, txb, rxv;
    forever begin
      @(negedge dq);
      if (present !== 1'b1) continue;
      t0 = $realtime;
      if (t0 - last_fall < 61 * US) terr($sformatf("slot %0t ns < 61 us", t0 - last_fall));
      last_fall = t0;
      txing     = is_tx();
      txb       = tx_bit();
      rxv       = 1'b1;
      if (txing && !txb) begin
        dq_pull = 1'b1;
        #(30 * US);
        dq_pull = 1'b0;
      end else begin
        #(30 * US);
        rxv = dq;
      end
      if (dq !== 1'b1) begin
        @(posedge dq);
        low = $realtime - t0;
      end else begin
        low = t_rise - t0;  // rose while this process slept
      end
      if (low >= 470 * US) begin
        // reset pulse
        if (low < 480 * US) terr($sformatf("reset low %0t ns < 480 us", low));
        resets++;
        last_reset_low = low;
        #(30 * US);
        if (present === 1'b1) begin
          presences++;
          dq_pull = 1'b1;
          #(120 * US);
          dq_pull = 1'b0;
        end
        ds        = D_ROMCMD;
        nbit      = 0;
        last_fall = -1e9;
      end else if (txing) begin
        if (txb && (low < 1 * US || low > 15 * US)) terr($sformatf("read slot low %0t ns", low));
        sent_bit();
      end else begin
        if (rxv && (low < 1 * US || low > 15 * US)) terr($sformatf("write-1 low %0t ns", low));
        if (!rxv && (low < 60 * US || low > 120 * US)) terr($sformatf("write-0 low %0t ns", low));
        if (ds != D_IDLE) got_bit(rxv);
      end
    end
  end

endmodule : ds18b20_model

`default_nettype wire
