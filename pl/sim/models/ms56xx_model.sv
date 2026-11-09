// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ms56xx_model -- behavioral MS5611-01BA03 in SPI mode (mode 0 checked).
// The board's fitted barometer is an MS5607, which has the same SPI command
// set and PROM layout; only its compensation formulas (host side) differ.
//
//   * Commands, one per CSB-low window: 0x1E RESET (PROM reload, 2.8 ms),
//     0xA0..0xAE PROM read (16 bits, MSB first), 0x40..0x48 CONVERT D1 and
//     0x50..0x58 CONVERT D2 (OSR 256..4096, conversion 0.60/1.17/2.28/4.54/
//     9.04 ms), 0x00 ADC read (24 bits, MSB first).
//   * The ADC read returns 0 if no conversion has finished since the last
//     read, or if a conversion is still running (the datasheet's rules).
//   * While CSB is low and no data is being shifted out, SDO shows the
//     conversion state: 0 converting (or reloading after RESET), 1 done
//     (end-of-conversion indicator).
//   * PROM: word 0 factory data, C1..C6 the MS5611 datasheet's example values,
//     word 7 low nibble the CRC4 of application note AN520.
//   * D1/D2 results: the datasheet example 9085466 / 8569150.
//   * connected = 0: SDO floats and nothing answers.
//   * Checker (errs): SCLK period < 50 ns (20 MHz), SCLK high at a CSB edge
//     (the master is mode 0), SDI changing less than 5 ns before a rising
//     SCLK edge, a CSB-low window that is not a whole number of bytes, an
//     unknown command or OSR, a command other than RESET or ADC read during
//     reset or conversion.
//
// SDI is sampled on the rising SCLK edge; SDO changes on the falling edge.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ms56xx_model #(
    parameter logic  [23:0] D1_VALUE = 24'd9085466,
    parameter logic  [23:0] D2_VALUE = 24'd8569150,
    parameter string        NAME     = "MS5611"
) (
    input  wire csb,
    input  wire sclk,
    input  wire sdi,
    input  wire connected,
    output wire sdo
);

  logic        [15:0] prom                                                     [8];
  int unsigned        errs;
  int unsigned        resets;
  int unsigned        conversions;
  int unsigned        adc_reads;

  realtime            busy_until;  // reset or conversion in progress
  logic        [23:0] conv_value;
  bit                 converting;  // a conversion was started and not yet read

  logic               sdo_q;
  bit                 sdo_en;  // data being shifted out
  assign sdo = (connected === 1'b1 && csb === 1'b0) ?
      (sdo_en ? sdo_q : (($realtime >= busy_until) ? 1'b1 : 1'b0)) : 1'bz;

  function automatic logic [3:0] crc4();
    logic [15:0] rem;
    logic [15:0] w[8];
    for (int i = 0; i < 8; i++) w[i] = prom[i];
    w[7] = w[7] & 16'hFF00;
    rem  = 16'h0000;
    for (int cnt = 0; cnt < 16; cnt++) begin
      if (cnt % 2 == 1) rem = rem ^ (w[cnt>>1] & 16'h00FF);
      else rem = rem ^ (w[cnt>>1] >> 8);
      for (int b = 8; b > 0; b--) begin
        if (rem[15]) rem = (rem << 1) ^ 16'h3000;
        else rem = rem << 1;
      end
    end
    return rem[15:12];
  endfunction

  initial begin
    prom[0]      = 16'h00A5;
    prom[1]      = 16'd40127;
    prom[2]      = 16'd36924;
    prom[3]      = 16'd23317;
    prom[4]      = 16'd23282;
    prom[5]      = 16'd33464;
    prom[6]      = 16'd28312;
    prom[7]      = 16'h0000;
    prom[7][3:0] = crc4();
    errs         = 0;
    resets       = 0;
    conversions  = 0;
    adc_reads    = 0;
    busy_until   = 0;
    converting   = 0;
    sdo_en       = 0;
    sdo_q        = 1'b1;
  end

  task automatic err(input string msg);
    errs++;
    $display("%s: %s at %0t", NAME, msg, $realtime);
  endtask

  realtime t_rise = -1e9, t_sdi = -1e9;
  int unsigned nbits;
  logic [7:0] cmd;
  logic [23:0] out_sh;
  int unsigned out_bits;

  always @(sdi) t_sdi = $realtime;

  always @(negedge csb) begin
    if (connected === 1'b1) begin
      if (sclk !== 1'b0) err("SCLK not low at CSB fall");
      nbits    = 0;
      out_bits = 0;
      sdo_en   = 0;
    end
  end

  always @(posedge csb) begin
    if (connected === 1'b1) begin
      if (sclk !== 1'b0) err("SCLK not low at CSB rise");
      if (nbits % 8 != 0) err($sformatf("CSB rose after %0d bits", nbits));
      sdo_en = 0;
    end
  end

  always @(posedge sclk) begin
    if (connected === 1'b1 && csb === 1'b0) begin
      if ($realtime - t_rise < 50) err($sformatf("SCLK period %0t ns", $realtime - t_rise));
      if ($realtime - t_sdi < 5) err("SDI setup < 5 ns");
      t_rise = $realtime;
      if (nbits < 8) cmd = {cmd[6:0], sdi};
      nbits++;
      if (nbits == 8) begin
        if ($realtime < busy_until && cmd != 8'h00 && cmd != 8'h1E)
          err($sformatf("command %02h while busy", cmd));
        casez (cmd)
          8'h1E: begin
            resets++;
            converting = 0;
            busy_until = $realtime + 2_800_000;
          end
          8'b1010_???0: begin
            out_sh   = {prom[cmd[3:1]], 8'h00};
            out_bits = 16;
          end
          8'b0100_???0, 8'b0101_???0: begin
            if (cmd[3:1] > 3'd4) err($sformatf("bad OSR in %02h", cmd));
            conversions++;
            conv_value = cmd[4] ? D2_VALUE : D1_VALUE;
            converting = 1;
            case (cmd[3:1])
              3'd0: busy_until = $realtime + 600_000;
              3'd1: busy_until = $realtime + 1_170_000;
              3'd2: busy_until = $realtime + 2_280_000;
              3'd3: busy_until = $realtime + 4_540_000;
              default: busy_until = $realtime + 9_040_000;
            endcase
          end
          8'h00: begin
            adc_reads++;
            out_sh     = (converting && $realtime >= busy_until) ? conv_value : 24'd0;
            converting = 0;
            out_bits   = 24;
          end
          default: err($sformatf("unknown command %02h", cmd));
        endcase
      end
    end
  end

  always @(negedge sclk) begin
    if (connected === 1'b1 && csb === 1'b0) begin
      if (out_bits != 0) begin
        sdo_en = 1;
        sdo_q  = out_sh[23];
        out_sh = out_sh << 1;
        out_bits--;
      end else if (nbits > 8 && nbits % 8 == 0) begin
        sdo_en = 0;
      end
    end
  end

endmodule : ms56xx_model

`default_nettype wire
