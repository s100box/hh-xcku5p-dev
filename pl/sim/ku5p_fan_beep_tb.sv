// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_fan_beep_tb -- fan PWM and tach, buzzer.
//
// The main instance runs at CLK_HZ = 1 MHz with PWM_HZ = 25 kHz (a 40-clock
// PWM period, a 1,000-clock millisecond and a 1,000,000-clock tach window)
// and a 20-clock tach filter. A second instance at 400 kHz with a 1-clock
// filter drives the tach count into saturation. Checked:
//   - reset: duty 255, the pin held LOW (fan line high = full speed) for
//     whole periods, force_off 0;
//   - for duty 0, 1, 64, 128, 254, 255 the pin is the exact inverse of a
//     PWM whose line is high ceil(duty*40/255) clocks per period, in one
//     run per period; FAN_TACH[17] shows the line (at duty 255 and 0);
//   - force_off holds the pin high (line low) whatever the duty, and
//     FAN_TACH[17] shows it;
//   - tach: 137 real pulses inside one window, with 1- and 15-clock glitches
//     (under the filter) between them, read 137; the next quiet window reads
//     0; the live bit follows; TACH_WINDOWS advances; a pulse rate above
//     65,535/s reads 65535;
//   - buzzer: off = pin low; a half period of 7 gives a 14-clock square
//     wave, and BEEP_LEFT reads sounding with no timer; writing 0 silences
//     it at once; BEEP_MS reads back; BEEP_MS = 3 stops it after 3 ms
//     (within 60 clocks) and clears BEEP_HALF and BEEP_LEFT, with BEEP_LEFT
//     counting down meanwhile; BEEP_MS = 0 never stops.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_fan_beep_tb;

  localparam int P = 40;  // PWM period in clocks
  localparam int MS = 1000;  // clocks per ms
  localparam int SEC = 1_000_000;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_n = 1'b0;

  logic req = 1'b0, we = 1'b0;
  logic [ 7:0] addr = 8'd0;
  logic [31:0] wdata = 32'd0;
  wire         ack;
  wire  [31:0] rdata;
  wire fan_pin, beep_pin;
  logic tach = 1'b1;

  ku5p_fan_beep #(
      .CLK_HZ          (1_000_000),
      .PWM_HZ          (25_000),
      .TACH_FILT_CYCLES(20)
  ) dut (
      .clk         (clk),
      .rst_n       (rst_n),
      .req         (req),
      .we          (we),
      .addr        (addr),
      .wdata       (wdata),
      .ack         (ack),
      .rdata       (rdata),
      .fan_pwm_pin (fan_pin),
      .fan_tach_pin(tach),
      .beep_pin    (beep_pin)
  );

  // Saturation instance.
  logic        s_req = 1'b0;
  wire         s_ack;
  wire  [31:0] s_rdata;
  logic        s_tach = 1'b1;
  ku5p_fan_beep #(
      .CLK_HZ          (400_000),
      .PWM_HZ          (25_000),
      .TACH_FILT_CYCLES(1)
  ) u_sat (
      .clk         (clk),
      .rst_n       (rst_n),
      .req         (s_req),
      .we          (1'b0),
      .addr        (8'h08),
      .wdata       (32'd0),
      .ack         (s_ack),
      .rdata       (s_rdata),
      .fan_pwm_pin (),
      .fan_tach_pin(s_tach),
      .beep_pin    ()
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

  task automatic wr(input logic [7:0] a, input logic [31:0] d);
    logic [31:0] rd;
    bus(1'b1, a, d, rd);
  endtask

  // Over `periods` whole PWM periods: clocks with the fan line high (pin
  // low), and the number of line rising edges.
  task automatic measure(input int periods, output int high, output int rises);
    logic prev;
    high  = 0;
    rises = 0;
    @(negedge clk);
    prev = !fan_pin;
    for (int c = 0; c < periods * P; c++) begin
      @(negedge clk);
      if (!fan_pin) high = high + 1;
      if (!fan_pin && !prev) rises = rises + 1;
      prev = !fan_pin;
    end
  endtask

  task automatic check_duty(input int duty);
    int high, rises, want;
    logic [31:0] rd;
    wr(8'h00, duty);
    repeat (2 * P) @(negedge clk);  // takes effect at the next period
    measure(5, high, rises);
    want = (duty * P + 254) / 255;  // ceil(duty*P/255)
    if (high != 5 * want)
      fail($sformatf("duty %0d: line high %0d of %0d clocks, want %0d", duty, high, 5 * P, 5 * want
           ));
    if (want > 0 && want < P && rises != 5)
      fail($sformatf("duty %0d: %0d line pulses in 5 periods", duty, rises));
    if ((want == 0 || want == P) && rises != 0) fail($sformatf("duty %0d: line moved", duty));
    bus(1'b0, 8'h00, 0, rd);
    if (rd != duty) fail($sformatf("FAN_DUTY reads %0d", rd));
  endtask

  // Wait for the start of a tach window (the main instance).
  task automatic window_start();
    while (dut.win != 0) @(negedge clk);
  endtask

  logic [31:0] rd, w0;
  int high, rises, t0, t1;
  int c;

  initial begin
    repeat (3) @(negedge clk);
    rst_n = 1'b1;

    // ---- fan PWM ----
    bus(1'b0, 8'h00, 0, rd);
    if (rd != 255) fail($sformatf("FAN_DUTY reset %0d", rd));
    bus(1'b0, 8'h04, 0, rd);
    if (rd != 0) fail("FAN_CTRL reset not 0");
    measure(5, high, rises);
    if (high != 5 * P) fail("fan not at full speed out of reset");
    bus(1'b0, 8'h08, 0, rd);
    if (rd[17] !== 1'b1) fail("FAN_TACH[17] does not show the line high");

    check_duty(0);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[17] !== 1'b0) fail("FAN_TACH[17] does not show the line low at duty 0");
    check_duty(1);
    check_duty(64);
    check_duty(128);
    check_duty(254);
    check_duty(255);

    wr(8'h00, 128);
    wr(8'h04, 1);
    repeat (P) @(negedge clk);
    measure(5, high, rises);
    if (high != 0) fail("force_off: line still high");
    bus(1'b0, 8'h08, 0, rd);
    if (rd[17] !== 1'b0) fail("FAN_TACH[17] ignores force_off");
    wr(8'h00, 255);
    repeat (2 * P) @(negedge clk);
    measure(5, high, rises);
    if (high != 0) fail("force_off lost to duty 255");
    wr(8'h04, 0);
    repeat (P) @(negedge clk);
    measure(5, high, rises);
    if (high != 5 * P) fail("force_off did not release");

    // ---- tach ----
    bus(1'b0, 8'h0C, 0, w0);
    window_start();
    repeat (1000) @(negedge clk);
    for (int k = 0; k < 137; k++) begin
      tach = 1'b0;
      repeat (1000) @(negedge clk);
      if (k == 40) begin
        bus(1'b0, 8'h08, 0, rd);
        if (rd[16] !== 1'b0) fail("live tach not low during a pulse");
      end
      tach = 1'b1;
      repeat (400) @(negedge clk);
      // Glitches: must not count.
      tach = 1'b0;
      @(negedge clk);
      tach = 1'b1;
      repeat (100) @(negedge clk);
      tach = 1'b0;
      repeat (15) @(negedge clk);
      tach = 1'b1;
      repeat (484) @(negedge clk);
    end
    bus(1'b0, 8'h08, 0, rd);
    if (rd[16] !== 1'b1) fail("live tach not high between pulses");
    window_start();
    repeat (5) @(negedge clk);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[15:0] != 137) fail($sformatf("tach reads %0d, want 137", rd[15:0]));
    bus(1'b0, 8'h0C, 0, rd);
    if (rd == w0) fail("TACH_WINDOWS did not advance");
    // A quiet window.
    repeat (10) @(negedge clk);
    window_start();
    repeat (5) @(negedge clk);
    bus(1'b0, 8'h08, 0, rd);
    if (rd[15:0] != 0) fail($sformatf("quiet window reads %0d", rd[15:0]));

    // Saturation: the 400 kHz instance, tach toggling every 2 clocks = one
    // pulse per 4 clocks = 100,000 pulses in its 400,000-clock window.
    fork
      begin : sat_drive
        forever begin
          repeat (2) @(negedge clk);
          s_tach = ~s_tach;
        end
      end
      begin
        while (u_sat.win != 0) @(negedge clk);
        repeat (400_010) @(negedge clk);
        disable sat_drive;
      end
    join
    @(negedge clk);
    s_req = 1'b1;
    @(negedge clk);
    s_req = 1'b0;
    if (s_rdata[15:0] != 16'hFFFF)
      fail($sformatf("fast tach reads %0d, want 65535 (saturated)", s_rdata[15:0]));

    // ---- buzzer ----
    if (beep_pin !== 1'b0) fail("buzzer pin not low at rest");
    wr(8'h10, 7);
    // Period between rising edges.
    @(posedge beep_pin);
    t0 = $time;
    @(posedge beep_pin);
    t1 = $time;
    if (t1 - t0 != 140) fail($sformatf("buzzer period %0d ns, want 140", t1 - t0));
    @(negedge beep_pin);
    if ($time - t1 != 70) fail("buzzer not a square wave");
    bus(1'b0, 8'h18, 0, rd);
    if (rd != 32'h0001_0000) fail($sformatf("BEEP_LEFT %h while sounding forever", rd));
    wr(8'h10, 0);
    @(negedge clk);
    if (beep_pin !== 1'b0) fail("buzzer did not stop");
    repeat (50) @(negedge clk);
    if (beep_pin !== 1'b0) fail("buzzer pin moved while off");

    // Auto-off after 3 ms.
    wr(8'h14, 3);
    bus(1'b0, 8'h14, 0, rd);
    if (rd != 3) fail("BEEP_MS readback");
    wr(8'h10, 50);
    c  = 0;
    t0 = $time;
    t1 = t0;
    while (($time - t1) < 2000 && ($time - t0) < 100_000) begin
      @(negedge clk);
      if (beep_pin) t1 = $time;  // last time the pin was high
      if ($time - t0 == 15_000) begin
        bus(1'b0, 8'h18, 0, rd);
        if (rd[16] !== 1'b1 || rd[15:0] != 2) fail($sformatf("BEEP_LEFT %h at 1.5 ms", rd));
      end
    end
    // The tone is 100 clocks per cycle, pin high for the second 50; the
    // last high clock is therefore within 51 clocks of the auto-off.
    if (t1 - t0 < (3 * MS - 60) * 10 || t1 - t0 > 3 * MS * 10)
      fail($sformatf("auto-off after %0d ns, want ~3 ms", t1 - t0));
    bus(1'b0, 8'h10, 0, rd);
    if (rd != 0) fail("BEEP_HALF not cleared by the auto-off");
    bus(1'b0, 8'h18, 0, rd);
    if (rd != 0) fail($sformatf("BEEP_LEFT %h after auto-off", rd));

    // BEEP_MS = 0: forever.
    wr(8'h14, 0);
    wr(8'h10, 9);
    repeat (6 * MS) @(negedge clk);
    bus(1'b0, 8'h10, 0, rd);
    if (rd != 9) fail("BEEP_MS = 0 still stopped the tone");
    @(posedge beep_pin);
    wr(8'h10, 0);

    if (errors == 0) $display("ku5p_fan_beep_tb: PASS");
    else $display("ku5p_fan_beep_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
