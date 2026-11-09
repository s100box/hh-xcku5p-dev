// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_i2c_tb -- two ku5p_i2c masters against the board's EEPROMs.
//
// Bus A (PL_I2C): a BL24C02 model at 0x50 (1 address byte, 8-byte pages).
// Bus B (EEPROM bus): BL24C256 models at 0x50 with WP high (U16) and at 0x57
// (U25; the fitted part answers at 0x51, but any address other than 0x50
// serves here), 2 address bytes, 64-byte pages. Both buses are wired-AND with
// pull-ups and a 200 ns rise time, and the bench can hold either line low.
// Checked:
//   - reset values; SCL period at PRESCALE 249 (100 kHz) and 64 (384.6 kHz);
//     the models' tLOW/tHIGH/tHD;STA/tSU;STA/tSU;STO/tBUF checks stay clean;
//   - random read (1- and 2-byte addressing), sequential read across a
//     page and over the end of the array, RXFIFO order and its EMPTY flag;
//   - page write, page-offset wrap, ACK polling (NAK during tWR, then ACK),
//     read-back; the write-protected part ACKs but stays unchanged;
//   - absent device: NAK and NAK_SEEN, then STOP leaves the bus free;
//     NAK_SEEN clears by W1C;
//   - clock stretching by a slave is honored (data still right, no
//     TIMEOUT); SCL held low forever -> TIMEOUT, lines released, queue
//     discarded, BUSY clears, then STUCK while it stays low and not after;
//   - arbitration: another master pulling SDA low during a WRITE -> ARB_LOST
//     at that bit and the queue discarded; START on a busy bus -> ARB_LOST;
//   - stuck slave: the master is reset in the middle of a read while the
//     EEPROM drives a 0; STUCK rises after TIMEOUT, a START is refused with
//     ARB_LOST; BUS_CLEAR frees SDA and a read then works;
//   - OVR on a full command queue, FLUSH, W1C of each sticky bit, LEVELS.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_i2c_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_a_n = 1'b0;
  logic rst_b_n = 1'b0;

  // ---- bus master ---------------------------------------------------------
  logic req_a = 1'b0, req_b = 1'b0;
  logic        we = 1'b0;
  logic [ 5:0] addr = '0;
  logic [31:0] wdata = '0;
  wire ack_a, ack_b;
  wire [31:0] rdata_a, rdata_b;

  // ---- lines ----------------------------------------------------------------
  wire scl_a_oe, sda_a_oe, scl_b_oe, sda_b_oe;
  wire scl_a, sda_a, scl_b, sda_b;  // open drain with pull-ups: wired-AND
  wire scl_a_v, sda_a_v, scl_b_v, sda_b_v;  // with a 200 ns rise time
`ifdef VERILATOR
  // The coverage build (pl/sim/cov.sh): that simulator never raises a net
  // behind a rise/fall delay pair, so the lines get sharp edges there.
  assign #5 scl_a_v = scl_a;
  assign #5 sda_a_v = sda_a;
  assign #5 scl_b_v = scl_b;
  assign #5 sda_b_v = sda_b;
`else
  assign #(200, 5) scl_a_v = scl_a;
  assign #(200, 5) sda_a_v = sda_a;
  assign #(200, 5) scl_b_v = scl_b;
  assign #(200, 5) sda_b_v = sda_b;
`endif

  logic hold_scl_a = 1'b0, hold_sda_a = 1'b0, hold_scl_b = 1'b0, hold_sda_b = 1'b0;
  logic stretch_a = 1'b0;  // a slave stretching every clock low phase on bus A
  logic stretch_hold = 1'b0;

  wire u4_pull, u16_pull, u25_pull;
  assign scl_a = !(scl_a_oe || hold_scl_a || stretch_hold);
  assign sda_a = !(sda_a_oe || hold_sda_a || u4_pull);
  assign scl_b = !(scl_b_oe || hold_scl_b);
  assign sda_b = !(sda_b_oe || hold_sda_b || u16_pull || u25_pull);

  always @(negedge scl_a) begin
    if (stretch_a) begin
      stretch_hold = 1'b1;
      #(15_000);
      stretch_hold = 1'b0;
    end
  end

  // ---- DUTs -----------------------------------------------------------------
  ku5p_i2c u_a (
      .clk   (clk),
      .rst_n (rst_a_n),
      .req   (req_a),
      .we    (we),
      .addr  (addr),
      .wdata (wdata),
      .ack   (ack_a),
      .rdata (rdata_a),
      .scl_oe(scl_a_oe),
      .sda_oe(sda_a_oe),
      .scl_i (scl_a_v),
      .sda_i (sda_a_v)
  );
  ku5p_i2c u_b (
      .clk   (clk),
      .rst_n (rst_b_n),
      .req   (req_b),
      .we    (we),
      .addr  (addr),
      .wdata (wdata),
      .ack   (ack_b),
      .rdata (rdata_b),
      .scl_oe(scl_b_oe),
      .sda_oe(sda_b_oe),
      .scl_i (scl_b_v),
      .sda_i (sda_b_v)
  );

  // ---- devices --------------------------------------------------------------
  i2c_eeprom_model #(
      .DEV_ADDR  (7'h50),
      .ADDR_BYTES(1),
      .SIZE      (256),
      .PAGE      (8),
      .TWR_NS    (200_000),
      .SEED      (8'h3C),
      .NAME      ("U4")
  ) u4 (
      .scl     (scl_a_v),
      .sda     (sda_a_v),
      .wp      (1'b0),
      .sda_pull(u4_pull)
  );

  logic fast_b = 1'b0;
  i2c_eeprom_model #(
      .DEV_ADDR  (7'h50),
      .ADDR_BYTES(2),
      .SIZE      (32768),
      .PAGE      (64),
      .TWR_NS    (200_000),
      .SEED      (8'h96),
      .FAST      (1'b1),
      .NAME      ("U16")
  ) u16 (
      .scl     (scl_b_v),
      .sda     (sda_b_v),
      .wp      (1'b1),
      .sda_pull(u16_pull)
  );
  i2c_eeprom_model #(
      .DEV_ADDR  (7'h57),
      .ADDR_BYTES(2),
      .SIZE      (32768),
      .PAGE      (64),
      .TWR_NS    (200_000),
      .SEED      (8'h5A),
      .FAST      (1'b1),
      .NAME      ("U25")
  ) u25 (
      .scl     (scl_b_v),
      .sda     (sda_b_v),
      .wp      (1'b0),
      .sda_pull(u25_pull)
  );

  // ---- helpers --------------------------------------------------------------
  int errors = 0;
  logic [7:0] b[64];     // bytes read by eep_read
  logic [7:0] wbuf[64];  // bytes written by eep_write

  task automatic fail(input string msg);
    errors++;
    $display("  error at %0t: %s", $realtime, msg);
  endtask

  task automatic bus(input int d, input bit w, input logic [5:0] a, input logic [31:0] wd,
                     output logic [31:0] rd);
    @(posedge clk);
    we    <= w;
    addr  <= a;
    wdata <= wd;
    if (d == 0) req_a <= 1'b1;
    else req_b <= 1'b1;
    @(posedge clk);
    req_a <= 1'b0;
    req_b <= 1'b0;
    while (!((d == 0) ? ack_a : ack_b)) @(posedge clk);
    rd = (d == 0) ? rdata_a : rdata_b;
  endtask

  task automatic wr(input int d, input logic [5:0] a, input logic [31:0] wd);
    logic [31:0] dummy;
    bus(d, 1'b1, a, wd, dummy);
  endtask

  task automatic rd(input int d, input logic [5:0] a, output logic [31:0] v);
    bus(d, 1'b0, a, 32'd0, v);
  endtask

  localparam int START = 1, STOP = 2, WRITE = 3, RDACK = 4, RDNACK = 5, CLEAR = 6;

  task automatic cmd(input int d, input int op, input logic [7:0] b = 8'h00);
    wr(d, 6'h00, {16'd0, b, 4'd0, 4'(op)});
  endtask

  task automatic wait_idle(input int d, output logic [31:0] st);
    int n;
    n = 0;
    do begin
      rd(d, 6'h04, st);
      n++;
      if (n > 200_000) begin
        fail("BUSY never cleared");
        return;
      end
    end while (st[0]);
  endtask

  task automatic clear_sticky(input int d);
    wr(d, 6'h04, 32'h0000_0078);
  endtask

  task automatic pop(input int d, output logic [31:0] v);
    rd(d, 6'h14, v);
  endtask

  // random read of n bytes; st is STATUS, whose bits [6:2] are 0 if it was clean
  task automatic eep_read(input int d, input logic [6:0] dev, input int abytes, input int a,
                          input int n, output logic [31:0] st);
    logic [31:0] v;
    cmd(d, START);
    cmd(d, WRITE, {dev, 1'b0});
    if (abytes == 2) cmd(d, WRITE, 8'(a >> 8));
    cmd(d, WRITE, 8'(a));
    cmd(d, START);
    cmd(d, WRITE, {dev, 1'b1});
    for (int i = 0; i < n; i++) cmd(d, (i == n - 1) ? RDNACK : RDACK);
    cmd(d, STOP);
    wait_idle(d, st);
    for (int i = 0; i < n; i++) begin
      pop(d, v);
      if (v[31]) fail($sformatf("RXFIFO empty at byte %0d", i));
      b[i] = v[7:0];
    end
  endtask

  task automatic eep_write(input int d, input logic [6:0] dev, input int abytes, input int a,
                           input int n, output logic [31:0] st);
    cmd(d, START);
    cmd(d, WRITE, {dev, 1'b0});
    if (abytes == 2) cmd(d, WRITE, 8'(a >> 8));
    cmd(d, WRITE, 8'(a));
    for (int i = 0; i < n; i++) cmd(d, WRITE, wbuf[i]);
    cmd(d, STOP);
    wait_idle(d, st);
  endtask

  // ACK poll: returns the number of NAKed polls before the part answered
  task automatic ack_poll(input int d, input logic [6:0] dev, output int naks);
    logic [31:0] st;
    naks = 0;
    forever begin
      cmd(d, START);
      cmd(d, WRITE, {dev, 1'b0});
      cmd(d, STOP);
      wait_idle(d, st);
      if (!st[2]) break;
      naks++;
      if (naks > 1000) begin
        fail("ACK polling never ended");
        break;
      end
    end
    clear_sticky(d);
  endtask

  // SCL period measurement on bus A or B
  realtime r_last, r_min, r_max;
  int r_count;
  bit r_on = 0;
  bit r_bus = 0;
  always @(posedge scl_a_v) if (r_on && !r_bus) meas();
  always @(posedge scl_b_v) if (r_on && r_bus) meas();
  task automatic meas();
    if (r_count > 0) begin
      if ($realtime - r_last < r_min) r_min = $realtime - r_last;
      if ($realtime - r_last > r_max) r_max = $realtime - r_last;
    end
    r_last = $realtime;
    r_count++;
  endtask

  // ---- test -----------------------------------------------------------------
  logic [31:0] v, st;
  int naks;
  int t_errs_before;

  initial begin
    #(200_000_000);
    $display("ku5p_i2c_tb: FAIL watchdog");
    $finish;
  end

  initial begin
    repeat (10) @(posedge clk);
    rst_a_n = 1'b1;
    rst_b_n = 1'b1;
    repeat (10) @(posedge clk);

    // reset values
    rd(0, 6'h0C, v);
    if (v != 32'd249) fail($sformatf("PRESCALE reset %0d", v));
    rd(0, 6'h10, v);
    if (v != 32'd977) fail($sformatf("TIMEOUT reset %0d", v));
    rd(0, 6'h04, v);
    if (v != 32'h0000_0300) fail($sformatf("STATUS reset %08h", v));
    pop(0, v);
    if (v != 32'h8000_0000) fail($sformatf("empty RXFIFO read %08h", v));

    // ---- U4, 100 kHz: random read, period
    r_on    = 1;
    r_bus   = 0;
    r_count = 0;
    r_min   = 1e9;
    r_max   = 0;
    eep_read(0, 7'h50, 1, 8'h10, 4, st);
    r_on = 0;
    if (st[6:2] != 0) fail($sformatf("U4 read status %08h", st));
    for (int i = 0; i < 4; i++)
    if (b[i] !== u4.mem[8'h10+i])
      fail($sformatf("U4 byte %0d %02h != %02h", i, b[i], u4.mem[8'h10+i]));
    // bits inside a byte: 4 phases of 250 cycles + the synchronizer/rise
    if (r_min < 9_990 || r_min > 10_400)
      fail($sformatf("100 kHz SCL period min %0t max %0t", r_min, r_max));
    $display("  100 kHz: SCL period %0t..%0t ns over %0d clocks", r_min, r_max, r_count);

    // ---- U4 page write with wrap, ACK polling, read-back
    for (int i = 0; i < 64; i++) wbuf[i] = 8'hC0 + 8'(i);
    eep_write(0, 7'h50, 1, 8'h0D, 5, st);  // 0D,0E,0F then wraps to 08,09
    if (st[6:2] != 0) fail($sformatf("U4 write status %08h", st));
    ack_poll(0, 7'h50, naks);
    if (naks == 0) fail("no NAK during the write cycle");
    $display("  U4 write cycle: %0d NAKed polls", naks);
    if (u4.commits != 1) fail($sformatf("U4 commits %0d", u4.commits));
    eep_read(0, 7'h50, 1, 8'h08, 8, st);
    begin
      logic [7:0] expv[8];
      for (int i = 0; i < 8; i++) expv[i] = u4.mem[8+i];
      expv[5] = 8'hC0;
      expv[6] = 8'hC1;
      expv[7] = 8'hC2;
      expv[0] = 8'hC3;
      expv[1] = 8'hC4;
      for (int i = 0; i < 8; i++)
      if (b[i] !== expv[i]) fail($sformatf("U4 wrap byte %0d %02h != %02h", i, b[i], expv[i]));
    end

    // ---- absent device 0x51: NAK, NAK_SEEN, STOP frees the bus
    cmd(0, START);
    cmd(0, WRITE, 8'hA2);
    cmd(0, STOP);
    wait_idle(0, st);
    if (!st[2] || !st[3]) fail($sformatf("absent device not NAKed: %08h", st));
    if (st[7] || !st[8] || !st[9]) fail($sformatf("bus not free after STOP: %08h", st));
    clear_sticky(0);
    rd(0, 6'h04, st);
    if (st[3]) fail("NAK_SEEN did not clear");

    // ---- clock stretching on bus A
    stretch_a = 1;
    eep_read(0, 7'h50, 1, 8'h20, 3, st);
    stretch_a = 0;
    if (st[6:2] != 0) fail($sformatf("stretched read status %08h", st));
    for (int i = 0; i < 3; i++)
    if (b[i] !== u4.mem[8'h20+i]) fail($sformatf("stretched byte %0d", i));
    if (u4.timing_errs != 0) fail($sformatf("U4 timing errors %0d", u4.timing_errs));

    // ---- bus B at PRESCALE 64 (384.6 kHz, the fastest that meets Fast-mode tLOW)
    wr(1, 6'h0C, 32'd64);
    r_on    = 1;
    r_bus   = 1;
    r_count = 0;
    r_min   = 1e9;
    r_max   = 0;
    eep_read(1, 7'h57, 2, 16'h1234, 16, st);
    r_on = 0;
    if (st[6:2] != 0) fail($sformatf("U25 read status %08h", st));
    for (int i = 0; i < 16; i++)
    if (b[i] !== u25.mem[16'h1234+i]) fail($sformatf("U25 byte %0d", i));
    if (r_min < 2_600 || r_min > 2_900) fail($sformatf("400 kHz SCL period min %0t", r_min));
    $display("  PRESCALE 64: SCL period %0t..%0t ns", r_min, r_max);

    // U25 page write: 20 bytes from the start of the array's last 64-byte page
    for (int i = 0; i < 64; i++) wbuf[i] = 8'h11 * 8'(i);
    eep_write(1, 7'h57, 2, 16'h7FC0, 20, st);
    if (st[6:2] != 0) fail($sformatf("U25 write status %08h", st));
    ack_poll(1, 7'h57, naks);
    eep_read(1, 7'h57, 2, 16'h7FC0, 20, st);
    for (int i = 0; i < 20; i++) if (b[i] !== wbuf[i]) fail($sformatf("U25 read-back %0d", i));
    // sequential read rolls over the end of the array
    eep_read(1, 7'h57, 2, 16'h7FFE, 4, st);
    if (b[2] !== u25.mem[0] || b[3] !== u25.mem[1]) fail("U25 roll-over");

    // U16 write-protected: ACKed, unchanged, no write cycle
    begin
      logic [7:0] prev_b[4];
      for (int i = 0; i < 4; i++) prev_b[i] = u16.mem[16'h0100+i];
      eep_write(1, 7'h50, 2, 16'h0100, 4, st);
      if (st[6:2] != 0) fail($sformatf("U16 write status %08h", st));
      ack_poll(1, 7'h50, naks);
      if (naks != 0) fail("U16 ran a write cycle while protected");
      eep_read(1, 7'h50, 2, 16'h0100, 4, st);
      for (int i = 0; i < 4; i++) if (b[i] !== prev_b[i]) fail("U16 changed under WP");
      if (u16.wp_blocked != 1 || u16.commits != 0) fail("U16 WP accounting");
    end
    if (u16.timing_errs != 0 || u25.timing_errs != 0)
      fail($sformatf("fast-mode timing errors U16 %0d U25 %0d", u16.timing_errs, u25.timing_errs));

    $display("  fault injection on bus B from here: model timing complaints are expected");
    // ---- SCL held low: TIMEOUT, queue discarded
    wr(1, 6'h10, 32'd3);  // ~30 us
    cmd(1, START);
    cmd(1, WRITE, 8'hAE);
    wait (u_b.st == 5'd8);  // S_BIT_A
    hold_scl_b = 1;
    cmd(1, WRITE, 8'h00);
    cmd(1, WRITE, 8'h00);
    cmd(1, STOP);
    wait_idle(1, st);
    if (!st[5]) fail($sformatf("no TIMEOUT: %08h", st));
    if (st[7] || scl_b_oe || sda_b_oe) fail("lines not released after TIMEOUT");
    rd(1, 6'h18, v);
    if (v[7:0] != 0) fail("queue not discarded after TIMEOUT");
    // STUCK with SCL still held
    repeat (4000) @(posedge clk);
    rd(1, 6'h04, st);
    if (!st[10] || st[8]) fail($sformatf("SCL held low not STUCK: %08h", st));
    hold_scl_b = 0;
    repeat (50) @(posedge clk);
    rd(1, 6'h04, st);
    if (st[10]) fail("STUCK did not fall");
    clear_sticky(1);
    rd(1, 6'h04, st);
    if (st[5]) fail("TIMEOUT did not clear");
    // the part saw a truncated transfer; STOP it and prove the bus works
    cmd(1, STOP);
    wait_idle(1, st);
    clear_sticky(1);
    eep_read(1, 7'h57, 2, 16'h0040, 2, st);
    if (st[6:2] != 0 || b[0] !== u25.mem[16'h40]) fail("bus B after TIMEOUT");

    // ---- arbitration: another master pulls SDA low during a 1 bit
    cmd(1, START);
    cmd(1, WRITE, 8'hFF);
    wait (u_b.st == 5'd10);  // S_BIT_C
    hold_sda_b = 1;
    cmd(1, WRITE, 8'h00);
    cmd(1, STOP);
    // lost at the sample of this very bit: idle again within one bit time
    // (not after running on through the queue and a STOP)
    repeat (300) @(posedge clk);
    rd(1, 6'h04, st);
    if (!st[4] || st[0]) fail($sformatf("ARB_LOST not immediate: %08h", st));
    wait_idle(1, st);
    hold_sda_b = 0;
    if (!st[4] || st[7]) fail($sformatf("no ARB_LOST: %08h", st));
    rd(1, 6'h18, v);
    if (v[7:0] != 0) fail("queue not discarded after ARB_LOST");
    clear_sticky(1);
    // START on a busy bus
    hold_sda_b = 1;
    repeat (100) @(posedge clk);
    cmd(1, START);
    wait_idle(1, st);
    hold_sda_b = 0;
    if (!st[4] || st[7] || sda_b_oe || scl_b_oe) fail($sformatf("START on busy bus: %08h", st));
    clear_sticky(1);
    cmd(1, STOP);
    wait_idle(1, st);
    if (st[6:2] != 0) fail($sformatf("STOP after arbitration: %08h", st));

    // ---- stuck slave and BUS_CLEAR on bus A
    t_errs_before = u4.timing_errs;
    u4.mem[8'h40] = 8'h00;  // the part will drive zeros
    wr(0, 6'h10, 32'd3);
    cmd(0, START);
    cmd(0, WRITE, 8'hA0);
    cmd(0, WRITE, 8'h40);
    cmd(0, START);
    cmd(0, WRITE, 8'hA1);
    cmd(0, RDACK);
    wait (u4.tx_mode && u4.sda_pull && u_a.st == 5'd9);  // S_BIT_B
    rst_a_n = 1'b0;
    repeat (2) @(posedge clk);
    rst_a_n = 1'b1;
    wr(0, 6'h10, 32'd3);
    repeat (3500) @(posedge clk);
    rd(0, 6'h04, st);
    if (!st[10] || st[9] || !st[8]) fail($sformatf("stuck SDA not reported: %08h", st));
    cmd(0, START);  // a START now must refuse
    wait_idle(0, st);
    if (!st[4]) fail("START with SDA stuck did not report ARB_LOST");
    clear_sticky(0);
    cmd(0, CLEAR);
    wait_idle(0, st);
    if (st[10] || !st[9] || st[6:2] != 0) fail($sformatf("BUS_CLEAR did not free SDA: %08h", st));
    wr(0, 6'h04, 32'h0001_0000);  // FLUSH: drop the stale RX byte, if any
    eep_read(0, 7'h50, 1, 8'h41, 2, st);
    if (st[6:2] != 0 || b[0] !== u4.mem[8'h41] || b[1] !== u4.mem[8'h42])
      fail("read after BUS_CLEAR");
    $display("  U4 timing checks: %0d before the forced reset, %0d after", t_errs_before,
             u4.timing_errs);
    if (t_errs_before != 0) fail("U4 timing errors");

    // ---- OVR, FLUSH, LEVELS
    cmd(0, STOP);
    for (int i = 0; i < 65; i++) cmd(0, 0);
    rd(0, 6'h18, v);
    rd(0, 6'h04, st);
    if (!st[6]) fail("no OVR on a full queue");
    if (v[7:0] != 8'd64) fail($sformatf("queue level %0d", v[7:0]));
    wr(0, 6'h04, 32'h0001_0040);
    rd(0, 6'h18, v);
    rd(0, 6'h04, st);
    if (v[7:0] > 8'd1 || st[6]) fail($sformatf("FLUSH/OVR clear: level %0d st %08h", v[7:0], st));
    wait_idle(0, st);

    if (errors == 0) $display("ku5p_i2c_tb: PASS");
    else $display("ku5p_i2c_tb: FAIL %0d errors", errors);
    $finish;
  end

endmodule : ku5p_i2c_tb

`default_nettype wire
