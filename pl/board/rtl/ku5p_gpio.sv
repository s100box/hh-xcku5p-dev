// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_gpio -- LEDs, push buttons, DIP switch, PMOD headers and spare pins,
// at 0x00_0100 (user guide sections 7, 16, 21). LEDs are lit by 1, a pressed
// key and an ON switch read 1. PMOD3 sits behind a TXS0108E auto-direction
// shifter (weak drive, not for open-drain buses). The top owns the pads,
// including one IOBUF per PMOD pin.
//
// Registers (acked one cycle after req; other offsets read 0):
//   0x00 LED_OUT     RW [7:0] LED k = bit k when LED_MODE = 0
//   0x04 LED_MODE    RW [0] 1 = the top's auto_led vector drives the LEDs,
//                       0 = LED_OUT. Reset 1
//   0x08 INPUTS      RO [3:0] K1-K4 live (synchronized)  [7:4] DIP 1-4 live
//                       [11:8] K1-K4 debounced  [15:12] DIP 1-4 debounced
//   0x0C KEY_PRESSED RC [3:0] debounced presses since the last read; a read
//                       clears exactly the bits it returned
//   0x10 KEY_COUNT   RW [8n+7:8n] presses of key n+1, wrapping; a write clears
//                       each counter whose byte lane is nonzero
//   0x14 PMOD_OUT    RW [31:0] output value per pin
//   0x18 PMOD_OE     RW [31:0] 1 = drive the pin (reset: all inputs)
//   0x1C PMOD_IN     RO [31:0] pin levels, synchronized
//   0x20 MISC_IN     RO [15:0] the top's spare inputs, synchronized
//   0x24 MISC_OUT    RW [15:0] the top's spare outputs (see ku5p_board.sv)
// PMOD bits: PMODx_k is bit 8x+k.
//
// Debounce: the debounced level follows the input once it has disagreed at
// DEBOUNCE_MS consecutive 1 ms ticks, i.e. after 9-10 ms by default.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_gpio #(
    parameter int unsigned CLK_HZ      = 100_000_000,
    parameter int unsigned DEBOUNCE_MS = 10
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 7:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    output logic      [7:0] led,
    input  wire logic [7:0] auto_led,
    input  wire logic [3:0] key_in,    // K1-K4, asynchronous, pressed = 1
    input  wire logic [3:0] dip_in,    // DIP 1-4, asynchronous, ON = 1

    output logic      [31:0] pmod_o,
    output logic      [31:0] pmod_oe,
    input  wire logic [31:0] pmod_i,   // asynchronous

    input  wire logic [15:0] misc_in,  // asynchronous
    output logic      [15:0] misc_out
);

  localparam int unsigned MS_CYCLES = CLK_HZ / 1000;
  localparam int unsigned DBW = $clog2(DEBOUNCE_MS + 1);

  // ---- synchronizers -------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic [7:0] sw_m, sw_s;  // {dip, key}
  (* ASYNC_REG = "TRUE" *) logic [31:0] pm_m, pm_s;
  (* ASYNC_REG = "TRUE" *) logic [15:0] mi_m, mi_s;

  always_ff @(posedge clk) begin
    sw_m <= {dip_in, key_in};
    sw_s <= sw_m;
    pm_m <= pmod_i;
    pm_s <= pm_m;
    mi_m <= misc_in;
    mi_s <= mi_m;
  end

  // ---- 1 ms tick and debounce ----------------------------------------------
  logic [31:0] ms_div;
  logic        ms_tick;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ms_div  <= 32'd0;
      ms_tick <= 1'b0;
    end else begin
      ms_tick <= 1'b0;
      if (ms_div == MS_CYCLES - 1) begin
        ms_div  <= 32'd0;
        ms_tick <= 1'b1;
      end else begin
        ms_div <= ms_div + 32'd1;
      end
    end
  end

  logic [    7:0] deb;  // debounced {dip, key}
  logic [    7:0] deb_d;
  logic [DBW-1:0] dcnt                         [8];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      deb   <= 8'd0;
      deb_d <= 8'd0;
      for (int i = 0; i < 8; i++) dcnt[i] <= '0;
    end else begin
      deb_d <= deb;
      for (int i = 0; i < 8; i++) begin
        if (sw_s[i] == deb[i]) begin
          dcnt[i] <= '0;
        end else if (ms_tick) begin
          if (dcnt[i] == DBW'(DEBOUNCE_MS - 1)) begin
            deb[i]  <= sw_s[i];
            dcnt[i] <= '0;
          end else begin
            dcnt[i] <= dcnt[i] + 1'b1;
          end
        end
      end
    end
  end

  wire  [3:0] press = deb[3:0] & ~deb_d[3:0];

  // ---- registers -----------------------------------------------------------
  logic [7:0] led_out;
  logic       led_mode;
  logic [3:0] pressed;
  logic [7:0] kcount                                          [4];

  wire        rd_pressed = req && !we && (addr[7:2] == 6'h03);
  wire        wr_count = req && we && (addr[7:2] == 6'h04);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack      <= 1'b0;
      rdata    <= 32'd0;
      led_out  <= 8'd0;
      led_mode <= 1'b1;
      pressed  <= 4'd0;
      pmod_o   <= 32'd0;
      pmod_oe  <= 32'd0;
      misc_out <= 16'd0;
      for (int i = 0; i < 4; i++) kcount[i] <= 8'd0;
    end else begin
      ack     <= req;

      // Press latch: clear what a read returns, then set new presses.
      pressed <= (pressed & ~(rd_pressed ? pressed : 4'd0)) | press;

      for (int i = 0; i < 4; i++) begin
        if (wr_count && wdata[8*i+:8] != 8'd0) kcount[i] <= {7'd0, press[i]};
        else if (press[i]) kcount[i] <= kcount[i] + 8'd1;
      end

      if (req && we) begin
        case (addr[7:2])
          6'h00:   led_out <= wdata[7:0];
          6'h01:   led_mode <= wdata[0];
          6'h05:   pmod_o <= wdata;
          6'h06:   pmod_oe <= wdata;
          6'h09:   misc_out <= wdata[15:0];
          default: ;
        endcase
      end

      if (req) begin
        case (addr[7:2])
          6'h00:   rdata <= {24'd0, led_out};
          6'h01:   rdata <= {31'd0, led_mode};
          6'h02:   rdata <= {16'd0, deb[7:4], deb[3:0], sw_s[7:4], sw_s[3:0]};
          6'h03:   rdata <= {28'd0, pressed};
          6'h04:   rdata <= {kcount[3], kcount[2], kcount[1], kcount[0]};
          6'h05:   rdata <= pmod_o;
          6'h06:   rdata <= pmod_oe;
          6'h07:   rdata <= pm_s;
          6'h08:   rdata <= {16'd0, mi_s};
          6'h09:   rdata <= {16'd0, misc_out};
          default: rdata <= 32'd0;
        endcase
      end
    end
  end

  assign led = led_mode ? auto_led : led_out;

endmodule

`default_nettype wire
