// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_onewire_tb -- ku5p_onewire against a DS18B20 model on a pulled-up line
// (1 us rise time).
// Checked:
//   - reset values; RESET finds the presence pulse; the master's reset low
//     time is 480 us; the model's slot-timing checker stays clean (write-1,
//     write-0 and read-slot low times, slot length, reset length);
//   - READ ROM: family 0x28, the serial, and a valid CRC8;
//   - SKIP ROM + CONVERT T: READ_BIT returns 0 while converting, then 1;
//   - READ SCRATCHPAD: the temperature, TH/TL/config, and CRC8 = 0 over 9;
//     RXDATA holds the last byte;
//   - WRITE SCRATCHPAD (MATCH ROM addressing) and read-back;
//   - MATCH ROM with a wrong code: the part drops out and reads 0xFF;
//   - SEARCH ROM driven bit by bit with READ_BIT/WRITE_BIT finds the code;
//   - no device: PRESENCE = 0, no STUCK, the queue still completes and reads
//     0xFF;
//   - line stuck low before a reset, and low again at the end of a reset:
//     STUCK, PRESENCE = 0, the queue discarded; W1C of STUCK; recovery;
//   - OVR, RXFIFO EMPTY, FLUSH, W1C.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_onewire_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic        rst_n = 1'b0;

  logic        req = 1'b0;
  logic        we = 1'b0;
  logic [ 5:0] addr = '0;
  logic [31:0] wdata = '0;
  wire         ack;
  wire  [31:0] rdata;

  wire dq_oe, dev_pull;
  logic hold_low = 1'b0;
  logic present = 1'b1;
  wire  dq = !(dq_oe || dev_pull || hold_low);  // open drain with a pull-up: wired-AND
  wire  dq_v;
`ifdef VERILATOR
  // The coverage build (pl/sim/cov.sh): that simulator never raises a net
  // behind a rise/fall delay pair, so the line gets sharp edges there.
  assign #5 dq_v = dq;
`else
  assign #(1000, 5) dq_v = dq;  // 4.7K into the cable: ~1 us to rise
`endif

  ku5p_onewire u_dut (
      .clk  (clk),
      .rst_n(rst_n),
      .req  (req),
      .we   (we),
      .addr (addr),
      .wdata(wdata),
      .ack  (ack),
      .rdata(rdata),
      .dq_oe(dq_oe),
      .dq_i (dq_v)
  );

  ds18b20_model #(
      .SERIAL  (48'h0000_0B2E_61A7),
      .TEMP_RAW(16'hFE6F),
      .CONV_NS (2_000_000),
      .NAME    ("DS18B20")
  ) u_dev (
      .dq     (dq_v),
      .present(present),
      .dq_pull(dev_pull)
  );

  // ---- helpers --------------------------------------------------------------
  int errors = 0;
  task automatic fail(input string msg);
    errors++;
    $display("  error at %0t: %s", $realtime, msg);
  endtask

  task automatic bus(input bit w, input logic [5:0] a, input logic [31:0] wd,
                     output logic [31:0] rd);
    @(posedge clk);
    we    <= w;
    addr  <= a;
    wdata <= wd;
    req   <= 1'b1;
    @(posedge clk);
    req <= 1'b0;
    while (!ack) @(posedge clk);
    rd = rdata;
  endtask
  task automatic wr(input logic [5:0] a, input logic [31:0] wd);
    logic [31:0] dummy;
    bus(1'b1, a, wd, dummy);
  endtask
  task automatic rd(input logic [5:0] a, output logic [31:0] v);
    bus(1'b0, a, 32'd0, v);
  endtask

  localparam int RESET = 1, WBIT = 2, RBIT = 3, WBYTE = 4, RBYTE = 5;
  task automatic cmd(input int op, input logic [7:0] b = 8'h00);
    wr(6'h00, {16'd0, b, 5'd0, 3'(op)});
  endtask
  task automatic wait_idle(output logic [31:0] st);
    int n;
    n = 0;
    do begin
      repeat (200) @(posedge clk);
      rd(6'h04, st);
      n++;
      if (n > 100_000) begin
        fail("BUSY never cleared");
        return;
      end
    end while (st[0]);
  endtask
  task automatic pop(output logic [31:0] v);
    rd(6'h0C, v);
  endtask

  logic [7:0] rb[16];
  task automatic pop_n(input int n);
    logic [31:0] v;
    for (int i = 0; i < n; i++) begin
      pop(v);
      if (v[31]) fail($sformatf("RXFIFO empty at %0d", i));
      rb[i] = v[7:0];
    end
  endtask

  function automatic logic [7:0] crc8(input int n);
    logic [7:0] c;
    c = 8'h00;
    for (int i = 0; i < n; i++)
    for (int j = 0; j < 8; j++)
    if ((c[0] ^ rb[i][j]) == 1'b1) c = (c >> 1) ^ 8'h8C;
    else c = c >> 1;
    return c;
  endfunction

  // master reset low-time measurement
  realtime t_fall, rst_low;
  always @(negedge dq_oe) rst_low = $realtime - t_fall;
  always @(posedge dq_oe) t_fall = $realtime;

  logic [31:0] v, st;
  logic [63:0] rom;

  initial begin
    #(100_000_000);
    $display("ku5p_onewire_tb: FAIL watchdog");
    $finish;
  end

  initial begin
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    rd(6'h04, v);
    if (v != 32'h0000_0100) fail($sformatf("STATUS reset %08h", v));
    pop(v);
    if (v != 32'h8000_0000) fail("RXFIFO not empty after reset");

    // ---- RESET + READ ROM
    cmd(RESET);
    wait_idle(st);
    if (!st[1] || st[3]) fail($sformatf("no presence: %08h", st));
    if (rst_low < 479_990 || rst_low > 480_100) fail($sformatf("reset low %0t", rst_low));
    cmd(RESET);
    cmd(WBYTE, 8'h33);
    for (int i = 0; i < 8; i++) cmd(RBYTE);
    wait_idle(st);
    pop_n(8);
    for (int i = 0; i < 8; i++) rom[i*8+:8] = rb[i];
    if (rom !== u_dev.rom) fail($sformatf("ROM %016h != %016h", rom, u_dev.rom));
    if (rb[0] != 8'h28 || crc8(8) != 8'h00) fail("ROM family/CRC");
    $display("  ROM %016h", rom);

    // ---- CONVERT T, poll with READ_BIT
    cmd(RESET);
    cmd(WBYTE, 8'hCC);
    cmd(WBYTE, 8'h44);
    wait_idle(st);
    if (!st[1]) fail("no presence before CONVERT");
    begin
      int polls, zeros;
      polls = 0;
      zeros = 0;
      do begin
        cmd(RBIT);
        wait_idle(st);
        pop(v);
        polls++;
        if (v[0] == 1'b0) zeros++;
      end while (v[7:0] == 8'd0 && polls < 200);
      if (v[7:0] != 8'd1) fail($sformatf("conversion poll read %08h", v));
      if (zeros == 0) fail("READ_BIT never saw the conversion busy");
      $display("  CONVERT T: %0d busy polls", zeros);
    end

    // ---- READ SCRATCHPAD
    cmd(RESET);
    cmd(WBYTE, 8'hCC);
    cmd(WBYTE, 8'hBE);
    for (int i = 0; i < 9; i++) cmd(RBYTE);
    wait_idle(st);
    pop_n(9);
    if ({rb[1], rb[0]} != 16'hFE6F) fail($sformatf("temperature %02h%02h", rb[1], rb[0]));
    if (rb[2] != 8'h4B || rb[3] != 8'h46 || rb[4] != 8'h7F) fail("TH/TL/config");
    if (crc8(9) != 8'h00) fail("scratchpad CRC");
    rd(6'h08, v);
    if (v[7:0] != rb[8]) fail("RXDATA is not the last byte");
    $display("  scratchpad temperature %0d/16 degC", $signed({rb[1], rb[0]}));

    // ---- WRITE SCRATCHPAD via MATCH ROM, then read back
    cmd(RESET);
    cmd(WBYTE, 8'h55);
    for (int i = 0; i < 8; i++) cmd(WBYTE, rom[i*8+:8]);
    cmd(WBYTE, 8'h4E);
    cmd(WBYTE, 8'h19);
    cmd(WBYTE, 8'hE7);
    cmd(WBYTE, 8'h3F);  // 10-bit
    cmd(RESET);
    cmd(WBYTE, 8'hCC);
    cmd(WBYTE, 8'hBE);
    for (int i = 0; i < 9; i++) cmd(RBYTE);
    wait_idle(st);
    pop_n(9);
    if (rb[2] != 8'h19 || rb[3] != 8'hE7 || rb[4] != 8'h3F || crc8(9) != 0)
      fail($sformatf("scratchpad write-back %02h %02h %02h", rb[2], rb[3], rb[4]));

    // ---- MATCH ROM with the wrong code: the part drops out
    cmd(RESET);
    cmd(WBYTE, 8'h55);
    for (int i = 0; i < 8; i++) cmd(WBYTE, rom[i*8+:8] ^ ((i == 3) ? 8'h04 : 8'h00));
    cmd(WBYTE, 8'hBE);
    cmd(RBYTE);
    cmd(RBYTE);
    wait_idle(st);
    pop_n(2);
    if (rb[0] != 8'hFF || rb[1] != 8'hFF) fail("a wrong MATCH ROM still answered");

    // ---- SEARCH ROM bit by bit
    begin
      logic [63:0] found;
      logic [31:0] b0, b1;
      cmd(RESET);
      cmd(WBYTE, 8'hF0);
      wait_idle(st);
      for (int i = 0; i < 64; i++) begin
        cmd(RBIT);
        cmd(RBIT);
        wait_idle(st);
        pop(b0);
        pop(b1);
        if (b0[0] == b1[0]) fail($sformatf("search bit %0d: %0d/%0d", i, b0[0], b1[0]));
        found[i] = b0[0];
        cmd(WBIT, {7'd0, b0[0]});
      end
      wait_idle(st);
      if (found !== rom) fail($sformatf("SEARCH found %016h", found));
    end

    if (u_dev.timing_errs != 0) fail($sformatf("model timing errors %0d", u_dev.timing_errs));

    $display("  fault injection from here: model timing complaints are expected");
    // ---- no device on the line
    present = 1'b0;
    cmd(RESET);
    cmd(WBYTE, 8'hCC);
    cmd(WBYTE, 8'hBE);
    cmd(RBYTE);
    wait_idle(st);
    pop(v);
    if (st[1] || st[3]) fail($sformatf("absent device: %08h", st));
    if (v[7:0] != 8'hFF) fail("absent device read not 0xFF");
    present  = 1'b1;

    // ---- line stuck low
    hold_low = 1'b1;
    cmd(RESET);
    cmd(WBYTE, 8'hCC);
    cmd(RBYTE);
    wait_idle(st);
    if (!st[3] || st[1] || st[8]) fail($sformatf("stuck line: %08h", st));
    rd(6'h10, v);
    if (v[7:0] != 0 || v[23:16] != 0) fail($sformatf("queue not discarded: %08h", v));
    hold_low = 1'b0;
    wr(6'h04, 32'h0000_0008);
    rd(6'h04, st);
    if (st[3]) fail("STUCK did not clear");
    // stuck in the middle of a reset: held after the presence window
    fork
      begin
        wait (u_dut.st == 4'd3);  // S_RST_REL
        #(200_000);
        hold_low = 1'b1;
      end
      begin
        cmd(RESET);
        wait_idle(st);
      end
    join
    hold_low = 1'b0;
    if (!st[3] || st[1]) fail($sformatf("line held low at the end of reset: %08h", st));
    wr(6'h04, 32'h0000_0008);
    #(2_000_000);
    cmd(RESET);
    wait_idle(st);
    if (!st[1] || st[3]) fail($sformatf("no recovery after stuck line: %08h", st));

    // ---- OVR, FLUSH
    for (int i = 0; i < 34; i++) cmd(WBYTE, 8'hFF);
    rd(6'h04, st);
    rd(6'h10, v);
    if (!st[4] || v[7:0] != 8'd32) fail($sformatf("OVR/level: %08h %08h", st, v));
    wr(6'h04, 32'h0001_0010);
    rd(6'h04, st);
    rd(6'h10, v);
    if (st[4] || v[7:0] != 0) fail($sformatf("FLUSH: %08h %08h", st, v));
    wait_idle(st);

    if (errors == 0) $display("ku5p_onewire_tb: PASS");
    else $display("ku5p_onewire_tb: FAIL %0d errors", errors);
    $finish;
  end

endmodule : ku5p_onewire_tb

`default_nettype wire
