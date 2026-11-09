// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_fan_beep -- the 4-pin fan (J10) and the passive buzzer (B1), at
// 0x00_0300 (user guide section 18).
//
// Fan PWM (E15) drives N-MOSFET Q9, which pulls the fan's PWM line low when
// the pin is high: the pin is the inverse of what the fan sees, and a low pin
// (the reset state) means full speed. The tach (G17) is open collector,
// typically 2 pulses per revolution; it is synchronized, then filtered to
// follow the pin only after TACH_FILT_CYCLES (20 us) at a new level. The
// buzzer (W12, N-MOSFET Q1) needs a square wave; the pin rests low so no DC
// flows through it.
//
// Registers (acked one cycle after req; other offsets read 0):
//   0x00 FAN_DUTY     RW [7:0] the fan's PWM line is high for ceil(duty * P /
//                        255) of every P = CLK_HZ/PWM_HZ clocks (4000, 25 kHz),
//                        from the next period. Reset 255: full speed is safe
//   0x04 FAN_CTRL     RW [0] force_off: hold the fan's PWM line low
//   0x08 FAN_TACH     RO [15:0] tach falling edges in the last whole second
//                        (saturating)  [16] filtered tach level  [17] fan PWM
//                        line level (1 = high)
//   0x0C TACH_WINDOWS RO one-second windows completed; FAN_TACH[15:0] changes
//                        only when this does
//   0x10 BEEP_HALF    RW [23:0] half-period in clk cycles, 0 = off: tone =
//                        CLK_HZ / (2 * BEEP_HALF) (113,636 for 440 Hz). A write
//                        restarts the tone and the auto-off timer; auto-off
//                        clears it to 0
//   0x14 BEEP_MS      RW [15:0] auto-off time in ms, taken by the next
//                        BEEP_HALF write; 0 = no auto-off
//   0x18 BEEP_LEFT    RO [15:0] ms before auto-off (0 if not timing)
//                        [16] sounding (BEEP_HALF != 0)
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_fan_beep #(
    parameter int unsigned CLK_HZ           = 100_000_000,
    parameter int unsigned PWM_HZ           = 25_000,
    parameter int unsigned TACH_FILT_CYCLES = CLK_HZ / 50_000
) (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 7:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata,

    output logic      fan_pwm_pin,   // E15: 1 = fan PWM line LOW
    input  wire logic fan_tach_pin,  // G17, asynchronous
    output logic      beep_pin       // W12: square wave, low when off
);

  localparam int unsigned P = CLK_HZ / PWM_HZ;
  localparam int unsigned MS_CYCLES = CLK_HZ / 1000;
  localparam int unsigned PHW = $clog2(P * 255 + 1);
  localparam int unsigned FW = $clog2(TACH_FILT_CYCLES + 1);

  // ---- registers -----------------------------------------------------------
  logic [    7:0] duty;
  logic           force_off;
  logic [   23:0] beep_half;
  logic [   15:0] beep_ms;
  logic           beep_start;  // a BEEP_HALF write this cycle

  // ---- fan PWM -------------------------------------------------------------
  // phase runs 0, 255, 510, ... (P-1)*255 and the line is high while
  // phase < duty*P, i.e. for the first ceil(duty*P/255) clocks: exact for
  // every duty without a divider, and 255 gives a line that never falls.
  logic [PHW-1:0] phase;
  logic [PHW-1:0] thresh;  // duty*P, latched at the start of a period

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      phase       <= '0;
      thresh      <= PHW'(255 * P);
      fan_pwm_pin <= 1'b0;  // line high: full speed
    end else begin
      if (phase == PHW'((P - 1) * 255)) begin
        phase  <= '0;
        thresh <= PHW'(duty) * PHW'(P);
      end else begin
        phase <= phase + PHW'(255);
      end
      fan_pwm_pin <= force_off || !(phase < thresh);
    end
  end

  // ---- tach ----------------------------------------------------------------
  (* ASYNC_REG = "TRUE" *)logic [   1:0] tach_sync;
  logic          tach_filt;
  logic          tach_filt_d;
  logic [FW-1:0] fcnt;

  always_ff @(posedge clk) tach_sync <= {tach_sync[0], fan_tach_pin};

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tach_filt   <= 1'b1;  // idle: pulled up
      tach_filt_d <= 1'b1;
      fcnt        <= '0;
    end else begin
      tach_filt_d <= tach_filt;
      if (tach_sync[1] == tach_filt) begin
        fcnt <= '0;
      end else if (fcnt == FW'(TACH_FILT_CYCLES - 1)) begin
        tach_filt <= tach_sync[1];
        fcnt      <= '0;
      end else begin
        fcnt <= fcnt + 1'b1;
      end
    end
  end

  wire tach_fall = tach_filt_d && !tach_filt;

  logic [31:0] win;
  logic [15:0] tach_cnt;
  logic [15:0] tach_per_sec;
  logic [31:0] windows;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      win          <= 32'd0;
      tach_cnt     <= 16'd0;
      tach_per_sec <= 16'd0;
      windows      <= 32'd0;
    end else if (win == CLK_HZ - 1) begin
      win          <= 32'd0;
      windows      <= windows + 32'd1;
      tach_per_sec <= (tach_fall && tach_cnt != 16'hFFFF) ? tach_cnt + 16'd1 : tach_cnt;
      tach_cnt     <= 16'd0;
    end else begin
      win <= win + 32'd1;
      // Saturate: a wrapped count reads like a slow fan, the one wrong
      // answer that looks plausible.
      if (tach_fall && tach_cnt != 16'hFFFF) tach_cnt <= tach_cnt + 16'd1;
    end
  end

  // ---- buzzer --------------------------------------------------------------
  logic [23:0] bcnt;
  logic [31:0] bms_div;
  logic [15:0] beep_left;
  logic        timing;  // auto-off timer running

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      bcnt      <= 24'd0;
      beep_pin  <= 1'b0;
      bms_div   <= 32'd0;
      beep_left <= 16'd0;
      timing    <= 1'b0;
    end else if (beep_start) begin
      bcnt      <= 24'd0;
      beep_pin  <= 1'b0;
      bms_div   <= 32'd0;
      beep_left <= beep_ms;
      timing    <= (beep_ms != 16'd0) && (wdata[23:0] != 24'd0);
    end else begin
      if (beep_half == 24'd0) begin
        bcnt     <= 24'd0;
        beep_pin <= 1'b0;
      end else if (bcnt == beep_half - 24'd1) begin
        bcnt     <= 24'd0;
        beep_pin <= ~beep_pin;
      end else begin
        bcnt <= bcnt + 24'd1;
      end
      if (timing) begin
        if (bms_div == MS_CYCLES - 1) begin
          bms_div   <= 32'd0;
          beep_left <= beep_left - 16'd1;
          if (beep_left == 16'd1) timing <= 1'b0;
        end else begin
          bms_div <= bms_div + 32'd1;
        end
      end
    end
  end

  // The auto-off: the last millisecond tick of the timer clears BEEP_HALF.
  wire beep_expire = timing && (bms_div == MS_CYCLES - 1) && (beep_left == 16'd1);

  // ---- bus -----------------------------------------------------------------
  assign beep_start = req && we && (addr[7:2] == 6'h04);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack       <= 1'b0;
      rdata     <= 32'd0;
      duty      <= 8'hFF;
      force_off <= 1'b0;
      beep_half <= 24'd0;
      beep_ms   <= 16'd0;
    end else begin
      ack <= req;
      if (beep_expire) beep_half <= 24'd0;
      if (req && we) begin
        case (addr[7:2])
          6'h00:   duty <= wdata[7:0];
          6'h01:   force_off <= wdata[0];
          6'h04:   beep_half <= wdata[23:0];
          6'h05:   beep_ms <= wdata[15:0];
          default: ;
        endcase
      end
      if (req) begin
        case (addr[7:2])
          6'h00:   rdata <= {24'd0, duty};
          6'h01:   rdata <= {31'd0, force_off};
          6'h02:   rdata <= {14'd0, !fan_pwm_pin, tach_filt, tach_per_sec};
          6'h03:   rdata <= windows;
          6'h04:   rdata <= {8'd0, beep_half};
          6'h05:   rdata <= {16'd0, beep_ms};
          6'h06:   rdata <= {15'd0, beep_half != 24'd0, timing ? beep_left : 16'd0};
          default: rdata <= 32'd0;
        endcase
      end
    end
  end

endmodule

`default_nettype wire
