// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_spi -- SPI master (mode 0, MSB first, a byte at a time) for the
// barometer: CSB B10, SCLK B11, SDI/MOSI C11, SDO/MISO A10 (bank 86; PS is
// tied low on the board, selecting SPI). The schematic says MS5611; the
// fitted part computes as an MS5607, and the SPI commands are the same.
//
// Chip select is manual (CTRL.CS). Writing DATA or reading XFER runs one byte
// and the bus ack waits for its eighth clock (at most 4,096 clk at DIV 255,
// inside the decoder's timeout), so the host never polls. SCLK = 100 MHz /
// (2 * (DIV + 1)): 2 MHz at reset; DIV below 2 acts as 2 (16.7 MHz, the part
// allows 20). MOSI changes while SCLK is low; MISO is sampled at the rising
// edge.
//
// Registers (64-byte window; reset values in []):
//   0x00 CTRL    RW [0] CS: 1 = drive CSB low [0]
//   0x04 DATA    W  send wdata[7:0] (acked after the byte)
//                R  [7:0] the byte received by the last transfer
//   0x08 XFER    R  send 0x00, return the byte received; W acts as DATA
//   0x0C STATUS  RO [0] BUSY  [8] live MISO  [9] CSB driven low
//   0x10 DIV     RW [7:0] half-period in clk cycles minus 1 [24]
//
// Commands (CS = 1 around each): RESET 0x1E, then wait 2.8 ms. PROM word n:
// 0xA0 + 2n, XFER x 2 (word 7's low nibble is the CRC4, AN520). Convert D1
// 0x40 + 2 * osr or D2 0x50 + 2 * osr (osr 0..4), wait up to 9.1 ms, then
// 0x00 and XFER x 3; a result of 0 means the conversion had not finished.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_spi (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 5:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    output logic      sclk_o,
    output logic      csb_o,
    output logic      mosi_o,
    input  wire logic miso_i
);

  logic cs;
  logic [7:0] div;
  logic [7:0] rx_last;
  wire [7:0] div_eff = (div < 8'd2) ? 8'd2 : div;

  logic miso_q;
  always_ff @(posedge clk) begin
    if (!rst_n) miso_q <= 1'b1;
    else miso_q <= miso_i;
  end

  logic busy;
  logic [7:0] cnt;
  logic [7:0] sh;
  logic [7:0] rx;
  logic [2:0] bitn;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack     <= 1'b0;
      rdata   <= 32'd0;
      cs      <= 1'b0;
      div     <= 8'd24;
      rx_last <= 8'd0;
      busy    <= 1'b0;
      cnt     <= '0;
      sh      <= '0;
      rx      <= '0;
      bitn    <= '0;
      sclk_o  <= 1'b0;
      csb_o   <= 1'b1;
      mosi_o  <= 1'b0;
    end else begin
      ack   <= 1'b0;
      csb_o <= !cs;

      if (req) begin
        case (addr[5:2])
          4'h0: begin
            if (we) cs <= wdata[0];
            rdata <= {31'd0, cs};
            ack   <= 1'b1;
          end
          4'h1, 4'h2: begin
            if (we || addr[5:2] == 4'h2) begin
              // start a byte; acknowledged when it is done
              busy   <= 1'b1;
              sh     <= (we ? wdata[7:0] : 8'h00);
              mosi_o <= (we ? wdata[7] : 1'b0);
              sclk_o <= 1'b0;
              bitn   <= 3'd0;
              cnt    <= div_eff;
            end else begin
              rdata <= {24'd0, rx_last};
              ack   <= 1'b1;
            end
          end
          4'h3: begin
            rdata <= {22'd0, !csb_o, miso_q, 7'd0, busy};
            ack   <= 1'b1;
          end
          4'h4: begin
            if (we) div <= wdata[7:0];
            rdata <= {24'd0, div};
            ack   <= 1'b1;
          end
          default: begin
            rdata <= 32'd0;
            ack   <= 1'b1;
          end
        endcase
      end

      if (busy) begin
        if (cnt != 8'd0) begin
          cnt <= cnt - 1'b1;
        end else begin
          cnt <= div_eff;
          if (!sclk_o) begin
            sclk_o <= 1'b1;
            rx     <= {rx[6:0], miso_q};
          end else begin
            sclk_o <= 1'b0;
            bitn   <= bitn + 1'b1;
            if (bitn == 3'd7) begin
              busy    <= 1'b0;
              rx_last <= rx;
              rdata   <= {24'd0, rx};
              ack     <= 1'b1;
            end else begin
              sh     <= {sh[6:0], 1'b0};
              mosi_o <= sh[6];
            end
          end
        end
      end
    end
  end

endmodule : ku5p_spi

`default_nettype wire
