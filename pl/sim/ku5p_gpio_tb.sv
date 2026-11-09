// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_gpio_tb -- LEDs, keys, DIP switch, PMODs, misc pins.
//
// CLK_HZ is 100 kHz, so a millisecond is 100 cycles and the 10 ms debounce
// is 1,000. Checked:
//   - reset values (LED_MODE = auto, OE = 0, outputs 0) and every RW
//     register's read-back; unused offsets read 0;
//   - LED source follows LED_MODE;
//   - PMOD_OUT/PMOD_OE/MISC_OUT reach the pins; PMOD_IN comes through two
//     flops (not visible to the very next request); MISC_IN and the live key
//     and DIP bits read back;
//   - debounce: a bouncing press settles 9-10 ms after the last bounce, not
//     before; a 5 ms glitch never reaches the debounced level or the
//     counters; release is debounced too and is not a press; DIP switches
//     debounce the same way and never latch a press;
//   - press counters count debounced presses per key, wrap at 256, and a
//     write clears exactly the counters whose byte lane is nonzero;
//   - KEY_PRESSED latches, clears on read, and a press in the read cycle
//     survives for the next read; a press in a clearing write counts 1.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_gpio_tb;

  localparam int MS = 100;  // cycles per ms at CLK_HZ = 100 kHz

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_n = 1'b0;

  logic req = 1'b0, we = 1'b0;
  logic [ 7:0] addr = 8'd0;
  logic [31:0] wdata = 32'd0;
  wire         ack;
  wire  [31:0] rdata;

  wire  [ 7:0] led;
  logic [ 7:0] auto_led = 8'h3C;
  logic [ 3:0] key = 4'd0;
  logic [ 3:0] dip = 4'd0;
  wire [31:0] pmod_o, pmod_oe;
  logic [31:0] pmod_i = 32'd0;
  logic [15:0] misc_in = 16'd0;
  wire  [15:0] misc_out;

  ku5p_gpio #(
      .CLK_HZ     (100_000),
      .DEBOUNCE_MS(10)
  ) dut (
      .clk     (clk),
      .rst_n   (rst_n),
      .req     (req),
      .we      (we),
      .addr    (addr),
      .wdata   (wdata),
      .ack     (ack),
      .rdata   (rdata),
      .led     (led),
      .auto_led(auto_led),
      .key_in  (key),
      .dip_in  (dip),
      .pmod_o  (pmod_o),
      .pmod_oe (pmod_oe),
      .pmod_i  (pmod_i),
      .misc_in (misc_in),
      .misc_out(misc_out)
  );

  integer errors = 0;
  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  task automatic bus(input logic w, input logic [7:0] a, input logic [31:0] d,
                     output logic [31:0] rd);
    @(negedge clk);
    req   = 1'b1;
    we    = w;
    addr  = a;
    wdata = d;
    @(negedge clk);
    req = 1'b0;
    if (!ack) fail($sformatf("no ack one cycle after req (addr %02h)", a));
    rd = rdata;
  endtask

  task automatic expect_rd(input logic [7:0] a, input logic [31:0] want, input string what);
    logic [31:0] rd;
    bus(1'b0, a, 0, rd);
    if (rd !== want) fail($sformatf("%s: read %h, want %h", what, rd, want));
  endtask

  task automatic wr(input logic [7:0] a, input logic [31:0] d);
    logic [31:0] rd;
    bus(1'b1, a, d, rd);
  endtask

  task automatic ms_wait(input real ms);
    repeat (int'(ms * MS)) @(negedge clk);
  endtask

  // A clean press and release of key k (each level held 20 ms).
  task automatic press(input int k);
    key[k] = 1'b1;
    ms_wait(20);
    key[k] = 1'b0;
    ms_wait(20);
  endtask

  logic [31:0] rd;
  integer i;

  initial begin
    repeat (3) @(negedge clk);
    rst_n = 1'b1;

    // ---- reset values and read-back ----
    expect_rd(8'h00, 32'h0, "LED_OUT reset");
    expect_rd(8'h04, 32'h1, "LED_MODE reset");
    expect_rd(8'h14, 32'h0, "PMOD_OUT reset");
    expect_rd(8'h18, 32'h0, "PMOD_OE reset");
    expect_rd(8'h24, 32'h0, "MISC_OUT reset");
    expect_rd(8'h0C, 32'h0, "KEY_PRESSED reset");
    expect_rd(8'h10, 32'h0, "KEY_COUNT reset");
    if (pmod_oe !== 32'h0 || pmod_o !== 32'h0 || misc_out !== 16'h0)
      fail("outputs not 0 after reset");
    if (led !== auto_led) fail("LEDs not on auto after reset");
    auto_led = 8'hC5;
    #1;
    if (led !== 8'hC5) fail("LEDs do not follow auto_led");

    wr(8'h00, 32'hFFFF_FF5A);
    expect_rd(8'h00, 32'h5A, "LED_OUT");
    if (led !== 8'hC5) fail("LED_OUT drove the LEDs in auto mode");
    wr(8'h04, 32'h0);
    expect_rd(8'h04, 32'h0, "LED_MODE");
    if (led !== 8'h5A) fail("LEDs do not follow LED_OUT in register mode");
    auto_led = 8'h00;
    #1;
    if (led !== 8'h5A) fail("auto_led leaked into register mode");
    wr(8'h04, 32'h1);
    if (led !== 8'h00) fail("LEDs not back on auto");

    wr(8'h14, 32'hDEAD_BEEF);
    wr(8'h18, 32'h0F0F_1234);
    wr(8'h24, 32'hFFFF_A5C3);
    expect_rd(8'h14, 32'hDEAD_BEEF, "PMOD_OUT");
    expect_rd(8'h18, 32'h0F0F_1234, "PMOD_OE");
    expect_rd(8'h24, 32'h0000_A5C3, "MISC_OUT");
    if (pmod_o !== 32'hDEAD_BEEF || pmod_oe !== 32'h0F0F_1234 || misc_out !== 16'hA5C3)
      fail("output registers do not reach the pins");
    expect_rd(8'h28, 32'h0, "offset 0x28");
    expect_rd(8'hFC, 32'h0, "offset 0xFC");

    // ---- synchronized inputs ----
    pmod_i  = 32'h8421_1248;
    misc_in = 16'hBEEF;
    @(negedge clk);
    req  = 1'b1;
    we   = 1'b0;
    addr = 8'h1C;
    @(negedge clk);
    req = 1'b0;
    if (rdata == 32'h8421_1248) fail("PMOD_IN bypassed its synchronizer");
    repeat (2) @(negedge clk);
    expect_rd(8'h1C, 32'h8421_1248, "PMOD_IN");
    expect_rd(8'h20, 32'h0000_BEEF, "MISC_IN");

    // ---- debounce: bouncing press ----
    for (i = 0; i < 10; i++) begin
      key[1] = ~key[1];
      ms_wait(0.3);
    end
    key[1] = 1'b1;  // settled pressed
    // Live bit follows at once (after the synchronizer).
    ms_wait(0.05);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[1] !== 1'b1) fail("live K2 not 1");
    if (rd[9] !== 1'b0) fail("debounced K2 rose during the bounce");
    ms_wait(8.8);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[9] !== 1'b0) fail("debounced K2 rose before 9 ms");
    ms_wait(1.2);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[9] !== 1'b1) fail("debounced K2 not up 10 ms after the last bounce");
    expect_rd(8'h0C, 32'h2, "KEY_PRESSED after K2");
    expect_rd(8'h0C, 32'h0, "KEY_PRESSED clears on read");
    expect_rd(8'h10, 32'h0000_0100, "KEY_COUNT after one K2 press");
    // Release, debounced too.
    key[1] = 1'b0;
    ms_wait(5);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[9] !== 1'b1) fail("K2 release not debounced");
    ms_wait(6);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[9] !== 1'b0) fail("K2 release never seen");
    expect_rd(8'h0C, 32'h0, "a release is not a press");

    // ---- a 5 ms glitch is not a press ----
    key[2] = 1'b1;
    ms_wait(5);
    key[2] = 1'b0;
    ms_wait(15);
    expect_rd(8'h0C, 32'h0, "a 5 ms glitch latched a press");
    expect_rd(8'h10, 32'h0000_0100, "a 5 ms glitch counted");

    // ---- counting ----
    press(0);
    press(0);
    press(0);
    press(2);
    expect_rd(8'h10, 32'h0001_0103, "KEY_COUNT K1 x3, K2 x1, K3 x1");
    expect_rd(8'h0C, 32'h5, "KEY_PRESSED K1 and K3");
    wr(8'h10, 32'h0000_FF00);  // clear K2 only
    expect_rd(8'h10, 32'h0001_0003, "KEY_COUNT after clearing K2's lane");
    wr(8'h10, 32'h0001_0003);  // write back what was read: clears K1, K3
    expect_rd(8'h10, 32'h0000_0000, "KEY_COUNT after write-back");

    // Wrap: 257 presses of K4 read 1.
    for (i = 0; i < 257; i++) begin
      key[3] = 1'b1;
      ms_wait(11);
      key[3] = 1'b0;
      ms_wait(11);
    end
    expect_rd(8'h10, 32'h0100_0000, "K4 after 257 presses (wraps)");

    // ---- a press in the read cycle survives ----
    expect_rd(8'h0C, 32'h8, "KEY_PRESSED K4");
    key[0] = 1'b1;
    @(posedge dut.deb[0]);
    @(negedge clk);
    // The press strobe is high now, and is sampled at the same edge as this
    // read of KEY_PRESSED.
    req  = 1'b1;
    we   = 1'b0;
    addr = 8'h0C;
    @(negedge clk);
    req = 1'b0;
    if (rdata[0] !== 1'b0) fail("press in the read cycle was returned early");
    expect_rd(8'h0C, 32'h1, "press in the read cycle lost");
    key[0] = 1'b0;
    ms_wait(12);

    // ---- a press in a clearing write counts 1 ----
    key[0] = 1'b1;
    @(posedge dut.deb[0]);
    @(negedge clk);
    req   = 1'b1;
    we    = 1'b1;
    addr  = 8'h10;
    wdata = 32'hFFFF_FFFF;
    @(negedge clk);
    req = 1'b0;
    expect_rd(8'h10, 32'h0000_0001, "press in the clearing cycle");
    expect_rd(8'h0C, 32'h1, "KEY_PRESSED for the press in the clearing cycle");
    key[0] = 1'b0;
    ms_wait(12);

    // ---- DIP switches ----
    dip = 4'b1010;
    ms_wait(0.05);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[7:4] !== 4'b1010) fail("live DIP");
    if (rd[15:12] !== 4'b0000) fail("debounced DIP rose at once");
    ms_wait(10.5);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[15:12] !== 4'b1010) fail($sformatf("debounced DIP %b", rd[15:12]));
    expect_rd(8'h0C, 32'h0, "DIP latched a key press");

    if (errors == 0) $display("ku5p_gpio_tb: PASS");
    else $display("ku5p_gpio_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
