// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_spi_tb -- ku5p_spi against an MS5611 model (SPI mode 0; the board's
// MS5607 has the same commands and PROM layout).
// Checked:
//   - reset values; CSB idles high, SCLK low; SCLK = 2 MHz at reset DIV and
//     16.7 MHz at DIV 0 (clamped to 2), DIV reads back; the model's checker is
//     clean (SCLK low at CSB edges, SDI setup, <= 20 MHz, whole bytes);
//   - RESET, all eight PROM words, and the CRC4 (AN520) over them;
//   - CONVERT D1 (OSR 4096) and D2 (OSR 256): for D1 the end-of-conversion
//     level on MISO (STATUS[8], with STATUS[9] CSB low), the 24-bit results,
//     and a repeated ADC read returning 0; an ADC read before the conversion
//     ends returns 0;
//   - the DATA write is acknowledged only after the eighth clock;
//   - an absent device (SDO floating, pulled up here) reads 0xFF, and DATA
//     reads back the last byte received.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_spi_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic        rst_n = 1'b0;

  logic        req = 1'b0;
  logic        we = 1'b0;
  logic [ 5:0] addr = '0;
  logic [31:0] wdata = '0;
  wire         ack;
  wire  [31:0] rdata;

  wire sclk, csb, mosi;
  tri1 miso;
  wire miso_v;
  assign #(3) miso_v = miso;  // 100R series and the pad
  logic connected = 1'b1;

  ku5p_spi u_dut (
      .clk   (clk),
      .rst_n (rst_n),
      .req   (req),
      .we    (we),
      .addr  (addr),
      .wdata (wdata),
      .ack   (ack),
      .rdata (rdata),
      .sclk_o(sclk),
      .csb_o (csb),
      .mosi_o(mosi),
      .miso_i(miso_v)
  );

  ms56xx_model u_dev (
      .csb      (csb),
      .sclk     (sclk),
      .sdi      (mosi),
      .connected(connected),
      .sdo      (miso)
  );

  int errors = 0;
  task automatic fail(input string msg);
    errors++;
    $display("  error at %0t: %s", $realtime, msg);
  endtask

  int last_lat;
  task automatic bus(input bit w, input logic [5:0] a, input logic [31:0] wd,
                     output logic [31:0] rd);
    int n;
    @(posedge clk);
    we    <= w;
    addr  <= a;
    wdata <= wd;
    req   <= 1'b1;
    @(posedge clk);
    req <= 1'b0;
    n = 1;
    while (!ack) begin
      @(posedge clk);
      n++;
    end
    last_lat = n;
    rd       = rdata;
  endtask
  task automatic wr(input logic [5:0] a, input logic [31:0] wd);
    logic [31:0] dummy;
    bus(1'b1, a, wd, dummy);
  endtask
  task automatic rd(input logic [5:0] a, output logic [31:0] v);
    bus(1'b0, a, 32'd0, v);
  endtask

  task automatic cs(input bit on);
    wr(6'h00, {31'd0, on});
  endtask
  task automatic send(input logic [7:0] b);
    wr(6'h04, {24'd0, b});
  endtask
  task automatic xfer(output logic [7:0] b);
    logic [31:0] v;
    rd(6'h08, v);
    b = v[7:0];
  endtask

  task automatic command(input logic [7:0] c);
    cs(1);
    send(c);
    cs(0);
  endtask

  task automatic read_adc(output logic [23:0] r);
    logic [7:0] b2, b1, b0;
    cs(1);
    send(8'h00);
    xfer(b2);
    xfer(b1);
    xfer(b0);
    cs(0);
    r = {b2, b1, b0};
  endtask

  // SCLK period
  realtime r_last = 0, r_min = 1e9;
  always @(posedge sclk) begin
    if ($realtime - r_last < r_min) r_min = $realtime - r_last;
    r_last = $realtime;
  end

  logic [15:0] prom[8];
  function automatic logic [3:0] crc4();
    logic [15:0] rem;
    logic [15:0] w[8];
    for (int i = 0; i < 8; i++) w[i] = prom[i];
    w[7] = w[7] & 16'hFF00;
    rem  = 0;
    for (int c = 0; c < 16; c++) begin
      if (c % 2 == 1) rem = rem ^ (w[c>>1] & 16'h00FF);
      else rem = rem ^ (w[c>>1] >> 8);
      for (int b = 0; b < 8; b++) rem = rem[15] ? ((rem << 1) ^ 16'h3000) : (rem << 1);
    end
    return rem[15:12];
  endfunction

  logic [31:0] v;
  logic [23:0] adc;
  logic [7:0] hi, lo;

  initial begin
    #(100_000_000);
    $display("ku5p_spi_tb: FAIL watchdog");
    $finish;
  end

  initial begin
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);
    if (csb !== 1'b1 || sclk !== 1'b0) fail("idle pins");
    rd(6'h10, v);
    if (v != 32'd24) fail($sformatf("DIV reset %0d", v));
    rd(6'h00, v);
    if (v != 32'd0) fail("CTRL reset");

    // RESET
    cs(1);
    send(8'h1E);
    if (last_lat < 8 * 50) fail($sformatf("DATA write acknowledged after %0d cycles", last_lat));
    cs(0);
    if (u_dev.resets != 1) fail("RESET not seen");
    #(2_900_000);

    // PROM at 2 MHz
    r_min = 1e9;
    for (int n = 0; n < 8; n++) begin
      cs(1);
      send(8'hA0 + 8'(2 * n));
      xfer(hi);
      xfer(lo);
      cs(0);
      prom[n] = {hi, lo};
      if (prom[n] !== u_dev.prom[n])
        fail($sformatf("PROM %0d %04h != %04h", n, prom[n], u_dev.prom[n]));
    end
    if (crc4() != prom[7][3:0]) fail("PROM CRC4");
    if (r_min < 499 || r_min > 501) fail($sformatf("2 MHz SCLK period %0t", r_min));
    $display("  PROM C1..C6 %0d %0d %0d %0d %0d %0d, CRC %h; SCLK period %0t ns", prom[1], prom[2],
             prom[3], prom[4], prom[5], prom[6], prom[7][3:0], r_min);

    // D1 at OSR 4096, end-of-conversion on MISO
    command(8'h48);
    cs(1);
    repeat (20) @(posedge clk);
    rd(6'h0C, v);
    if (v[8] !== 1'b0 || v[9] !== 1'b1) fail($sformatf("EOC not low while converting: %08h", v));
    cs(0);
    // an early ADC read returns 0 (and spoils this conversion)
    read_adc(adc);
    if (adc != 24'd0) fail("ADC read during conversion was not 0");
    #(9_100_000);  // the spoiled conversion still runs to its end
    command(8'h48);
    #(9_100_000);
    cs(1);
    repeat (20) @(posedge clk);
    rd(6'h0C, v);
    if (v[8] !== 1'b1) fail("EOC not high after the conversion");
    cs(0);
    read_adc(adc);
    if (adc != 24'd9085466) fail($sformatf("D1 %0d", adc));
    read_adc(adc);
    if (adc != 24'd0) fail("a repeated ADC read was not 0");

    // D2 at OSR 256 and the fastest clock
    wr(6'h10, 32'd0);
    rd(6'h10, v);
    if (v != 32'd0) fail("DIV readback");
    command(8'h50);
    #(650_000);
    r_min = 1e9;
    read_adc(adc);
    if (adc != 24'd8569150) fail($sformatf("D2 %0d", adc));
    if (r_min < 59 || r_min > 61) fail($sformatf("fastest SCLK period %0t", r_min));
    $display("  D1 %0d D2 %0d; fastest SCLK period %0t ns", 9085466, adc, r_min);

    if (u_dev.errs != 0) fail($sformatf("model errors %0d", u_dev.errs));

    // absent device
    wr(6'h10, 32'd24);
    connected = 1'b0;
    cs(1);
    send(8'hA2);
    xfer(hi);
    xfer(lo);
    cs(0);
    if ({hi, lo} != 16'hFFFF) fail("absent device did not read 0xFFFF");
    rd(6'h04, v);
    if (v[7:0] != 8'hFF) fail("DATA read-back of the last byte");

    if (errors == 0) $display("ku5p_spi_tb: PASS");
    else $display("ku5p_spi_tb: FAIL %0d errors", errors);
    $finish;
  end

endmodule : ku5p_spi_tb

`default_nettype wire
