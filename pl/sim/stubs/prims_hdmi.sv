// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// Simulation models of the Xilinx primitives the HDMI output uses
// (ku5p_hdmi_clocks, ../hh-hdmi/rtl/hdmi_serializer_us.sv under
// VENDOR_XILINX_US, and the top's OBUFDS): MMCME4_BASE, BUFG, OSERDESE3,
// OBUFDS. Behavioral only; ports and parameter names match the
// UltraScale+ library (MMCME4_BASE adds the model-only LOCK_EDGES).
//
// Each module is guarded by KU5P_PRIM_<NAME>, so a bench that also compiles
// another area's stub file defining the same primitive under the same guard
// gets one copy.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

`ifndef KU5P_PRIM_MMCME4_BASE
`define KU5P_PRIM_MMCME4_BASE
// MMCME4_BASE: the outputs run at CLKIN1_PERIOD x DIVCLK_DIVIDE /
// CLKFBOUT_MULT_F x divide, all from one timebase whose edges are computed
// as absolute times (VCO half-period ticks x divide), so integer-related
// outputs stay exactly phase-aligned however long the run. Duty is 50%;
// phase and bandwidth are not modeled (a nonzero phase is flagged).
// LOCKED rises LOCK_EDGES reference edges after RST falls, and every output
// starts then, low, from that one instant. RST (or a reference stopped for
// four periods) drops LOCKED; each output stops low at what would have been
// its next edge. An illegal setting never locks.
//
// Legality, UltraScale+ -2 (DS922): F_IN 10-800 MHz, F_PFD 10-500 MHz,
// F_VCO 800-1600 MHz, MULT 2-128 in steps of 0.125, DIVCLK 1-106, CLKOUT0
// 1-128 in steps of 0.125 (fraction only from 2.0), CLKOUT1-6 1-128. A
// violation, or a measured CLKIN1 period more than 0.5% off CLKIN1_PERIOD,
// is reported with $error and sets `illegal` / `clkin_bad`, which a bench
// can read hierarchically.
module MMCME4_BASE #(
    parameter            BANDWIDTH           = "OPTIMIZED",
    parameter real       CLKFBOUT_MULT_F     = 5.000,
    parameter real       CLKFBOUT_PHASE      = 0.000,
    parameter real       CLKIN1_PERIOD       = 0.000,
    parameter real       CLKOUT0_DIVIDE_F    = 1.000,
    parameter real       CLKOUT0_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT0_PHASE       = 0.000,
    parameter int        CLKOUT1_DIVIDE      = 1,
    parameter real       CLKOUT1_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT1_PHASE       = 0.000,
    parameter int        CLKOUT2_DIVIDE      = 1,
    parameter real       CLKOUT2_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT2_PHASE       = 0.000,
    parameter int        CLKOUT3_DIVIDE      = 1,
    parameter real       CLKOUT3_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT3_PHASE       = 0.000,
    parameter int        CLKOUT4_DIVIDE      = 1,
    parameter real       CLKOUT4_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT4_PHASE       = 0.000,
    parameter            CLKOUT4_CASCADE     = "FALSE",
    parameter int        CLKOUT5_DIVIDE      = 1,
    parameter real       CLKOUT5_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT5_PHASE       = 0.000,
    parameter int        CLKOUT6_DIVIDE      = 1,
    parameter real       CLKOUT6_DUTY_CYCLE  = 0.500,
    parameter real       CLKOUT6_PHASE       = 0.000,
    parameter int        DIVCLK_DIVIDE       = 1,
    parameter      [0:0] IS_CLKFBIN_INVERTED = 1'b0,
    parameter      [0:0] IS_CLKIN1_INVERTED  = 1'b0,
    parameter      [0:0] IS_PWRDWN_INVERTED  = 1'b0,
    parameter      [0:0] IS_RST_INVERTED     = 1'b0,
    parameter real       REF_JITTER1         = 0.010,
    parameter            STARTUP_WAIT        = "FALSE",
    parameter int        LOCK_EDGES          = 16            // model only
) (
    output logic CLKFBOUT,
    output logic CLKFBOUTB,
    output logic CLKOUT0,
    output logic CLKOUT0B,
    output logic CLKOUT1,
    output logic CLKOUT1B,
    output logic CLKOUT2,
    output logic CLKOUT2B,
    output logic CLKOUT3,
    output logic CLKOUT3B,
    output logic CLKOUT4,
    output logic CLKOUT5,
    output logic CLKOUT6,
    output logic LOCKED,
    input  wire  CLKFBIN,
    input  wire  CLKIN1,
    input  wire  PWRDWN,
    input  wire  RST
);
  localparam real F_IN = 1000.0 / CLKIN1_PERIOD;  // MHz
  localparam real F_PFD = F_IN / DIVCLK_DIVIDE;
  localparam real F_VCO = F_PFD * CLKFBOUT_MULT_F;
  localparam real VCO_HALF = CLKIN1_PERIOD * DIVCLK_DIVIDE / CLKFBOUT_MULT_F / 2.0;  // ns

  bit illegal = 1'b0;
  bit clkin_bad = 1'b0;

  function automatic bit eighths(input real v);
    return (v * 8.0) == $floor(v * 8.0);
  endfunction

  initial begin
    if (CLKIN1_PERIOD <= 0.0 || F_IN < 10.0 || F_IN > 800.0) begin
      $error("MMCME4_BASE %m: F_IN %0.3f MHz outside 10-800", F_IN);
      illegal = 1'b1;
    end
    if (DIVCLK_DIVIDE < 1 || DIVCLK_DIVIDE > 106) begin
      $error("MMCME4_BASE %m: DIVCLK_DIVIDE %0d outside 1-106", DIVCLK_DIVIDE);
      illegal = 1'b1;
    end
    if (F_PFD < 10.0 || F_PFD > 500.0) begin
      $error("MMCME4_BASE %m: F_PFD %0.3f MHz outside 10-500", F_PFD);
      illegal = 1'b1;
    end
    if (CLKFBOUT_MULT_F < 2.0 || CLKFBOUT_MULT_F > 128.0 || !eighths(CLKFBOUT_MULT_F)) begin
      $error("MMCME4_BASE %m: CLKFBOUT_MULT_F %0.3f not 2-128 in 0.125 steps", CLKFBOUT_MULT_F);
      illegal = 1'b1;
    end
    if (F_VCO < 800.0 || F_VCO > 1600.0) begin
      $error("MMCME4_BASE %m: F_VCO %0.3f MHz outside 800-1600", F_VCO);
      illegal = 1'b1;
    end
    if (CLKOUT0_DIVIDE_F < 1.0 || CLKOUT0_DIVIDE_F > 128.0 || !eighths(
            CLKOUT0_DIVIDE_F
        ) || (CLKOUT0_DIVIDE_F < 2.0 && CLKOUT0_DIVIDE_F != 1.0)) begin
      $error("MMCME4_BASE %m: CLKOUT0_DIVIDE_F %0.3f illegal", CLKOUT0_DIVIDE_F);
      illegal = 1'b1;
    end
    if (CLKOUT1_DIVIDE < 1 || CLKOUT1_DIVIDE > 128 ||
        CLKOUT2_DIVIDE < 1 || CLKOUT2_DIVIDE > 128 ||
        CLKOUT3_DIVIDE < 1 || CLKOUT3_DIVIDE > 128 ||
        CLKOUT4_DIVIDE < 1 || CLKOUT4_DIVIDE > 128 ||
        CLKOUT5_DIVIDE < 1 || CLKOUT5_DIVIDE > 128 ||
        CLKOUT6_DIVIDE < 1 || CLKOUT6_DIVIDE > 128) begin
      $error("MMCME4_BASE %m: a CLKOUT1-6 divide is outside 1-128");
      illegal = 1'b1;
    end
    if (CLKFBOUT_PHASE != 0.0 || CLKOUT0_PHASE != 0.0 || CLKOUT1_PHASE != 0.0 ||
        CLKOUT2_PHASE != 0.0 || CLKOUT3_PHASE != 0.0 || CLKOUT4_PHASE != 0.0 ||
        CLKOUT5_PHASE != 0.0 || CLKOUT6_PHASE != 0.0) begin
      $error("MMCME4_BASE %m: phase shifts are not modeled");
      illegal = 1'b1;
    end
  end

  // ---- reference supervision: count edges after RST, measure the period ----
  integer  edges = 0;
  realtime last_edge = 0.0;
  logic    running = 1'b0;
  integer  gen = 0;  // bumps on every start/stop: stale timers die
  realtime t0 = 0.0;

  always @(posedge CLKIN1 or posedge RST) begin
    if (RST) begin
      edges = 0;
      if (running) begin
        running = 1'b0;
        gen     = gen + 1;
      end
    end else begin
      if (edges > 0 && CLKIN1_PERIOD > 0.0) begin
        if ($realtime - last_edge > CLKIN1_PERIOD * 1.005 ||
            $realtime - last_edge < CLKIN1_PERIOD * 0.995) begin
          if (!clkin_bad && edges > 2)
            $error(
                "MMCME4_BASE %m: CLKIN1 period %0.4f ns, CLKIN1_PERIOD says %0.4f",
                $realtime - last_edge,
                CLKIN1_PERIOD
            );
          if (edges > 2) clkin_bad = 1'b1;
        end
      end
      last_edge = $realtime;
      if (edges < LOCK_EDGES) edges = edges + 1;
      if (edges == LOCK_EDGES && !running && !illegal) begin
        t0      = $realtime;
        gen     = gen + 1;
        running = 1'b1;
      end
    end
  end

  // A reference that stops for 4 periods drops lock too.
  always begin
    #(CLKIN1_PERIOD > 0.0 ? CLKIN1_PERIOD : 10.0);
    if (running && ($realtime - last_edge) > 4.0 * CLKIN1_PERIOD) begin
      running = 1'b0;
      gen     = gen + 1;
      edges   = 0;
    end
  end

  assign LOCKED = running;

  // ---- outputs: output k toggles every div_k VCO half-periods from t0 -----
  logic [7:0] co = 8'd0;  // 0-6 = CLKOUT0-6, 7 = CLKFBOUT

  function automatic real div_of(input int k);
    case (k)
      0:       return CLKOUT0_DIVIDE_F;
      1:       return real'(CLKOUT1_DIVIDE);
      2:       return real'(CLKOUT2_DIVIDE);
      3:       return real'(CLKOUT3_DIVIDE);
      4:       return real'(CLKOUT4_DIVIDE);
      5:       return real'(CLKOUT5_DIVIDE);
      6:       return real'(CLKOUT6_DIVIDE);
      default: return CLKFBOUT_MULT_F;
    endcase
  endfunction

  genvar gk;
  for (gk = 0; gk < 8; gk++) begin : g_out
    always begin : run
      integer n, my_gen;
      realtime target;
      co[gk] = 1'b0;
      wait (running);
      my_gen = gen;
      n      = 0;
      while (running && gen == my_gen) begin
        n      = n + 1;
        target = t0 + n * div_of(gk) * VCO_HALF;
        #(target - $realtime);
        if (running && gen == my_gen) co[gk] = ~co[gk];
      end
    end
  end

  assign CLKOUT0   = co[0];
  assign CLKOUT0B  = ~co[0];
  assign CLKOUT1   = co[1];
  assign CLKOUT1B  = ~co[1];
  assign CLKOUT2   = co[2];
  assign CLKOUT2B  = ~co[2];
  assign CLKOUT3   = co[3];
  assign CLKOUT3B  = ~co[3];
  assign CLKOUT4   = co[4];
  assign CLKOUT5   = co[5];
  assign CLKOUT6   = co[6];
  assign CLKFBOUT  = co[7];
  assign CLKFBOUTB = ~co[7];

  logic _unused;
  assign _unused = CLKFBIN ^ PWRDWN;
endmodule
`endif

`ifndef KU5P_PRIM_BUFG
`define KU5P_PRIM_BUFG
module BUFG (
    input  wire I,
    output wire O
);
  assign O = I;
endmodule
`endif

`ifndef KU5P_PRIM_OSERDESE3
`define KU5P_PRIM_OSERDESE3
// OSERDESE3, DATA_WIDTH 8 with CLK = CLKDIV x 4 (DDR) only (the ratio is
// assumed, not checked): D is captured on CLKDIV, and the first rising CLK
// edge after that starts shifting it out, D[0] first, one bit per CLK edge
// (the rising edge carries the even bit). RST (active high) holds OQ at
// INIT. T / T_OUT: T_OUT = T.
module OSERDESE3 #(
    parameter int        DATA_WIDTH         = 8,
    parameter      [0:0] INIT               = 1'b0,
    parameter      [0:0] IS_CLKDIV_INVERTED = 1'b0,
    parameter      [0:0] IS_CLK_INVERTED    = 1'b0,
    parameter      [0:0] IS_RST_INVERTED    = 1'b0,
    parameter            ODDR_MODE          = "FALSE",
    parameter            OSERDES_D_BYPASS   = "FALSE",
    parameter            OSERDES_T_BYPASS   = "FALSE",
    parameter            SIM_DEVICE         = "ULTRASCALE_PLUS",
    parameter real       SIM_VERSION        = 2.0
) (
    output logic       OQ,
    output logic       T_OUT,
    input  wire        CLK,
    input  wire        CLKDIV,
    input  wire  [7:0] D,
    input  wire        RST,
    input  wire        T
);
  initial begin
    if (DATA_WIDTH != 8) $error("OSERDESE3 %m: only DATA_WIDTH 8 is modeled");
  end

  logic [7:0] hold, cur;
  logic dtg = 1'b0, dtg_c = 1'b0;
  logic [1:0] k;
  logic q_p, q_n, nxt_n;

  always @(posedge CLKDIV) begin
    hold <= D;
    dtg  <= ~dtg;
  end

  always @(posedge CLK or posedge RST) begin
    if (RST) begin
      k     <= 2'd0;
      cur   <= {8{INIT}};
      q_p   <= INIT;
      nxt_n <= INIT;
      dtg_c <= dtg;
    end else begin
      dtg_c <= dtg;
      if (dtg != dtg_c) begin
        cur   <= hold;
        k     <= 2'd1;
        q_p   <= hold[0];
        nxt_n <= hold[1];
      end else begin
        k     <= k + 2'd1;
        q_p   <= cur[{k, 1'b0}];
        nxt_n <= cur[{k, 1'b1}];
      end
    end
  end

  always @(negedge CLK or posedge RST)
    if (RST) q_n <= INIT;
    else q_n <= nxt_n;

  assign OQ    = CLK ? q_p : q_n;
  assign T_OUT = T;
endmodule
`endif

`ifndef KU5P_PRIM_OBUFDS
`define KU5P_PRIM_OBUFDS
module OBUFDS #(
    parameter IOSTANDARD = "DEFAULT",
    parameter SLEW       = "SLOW"
) (
    input  wire I,
    output wire O,
    output wire OB
);
  assign O  = I;
  assign OB = ~I;
endmodule
`endif

`default_nettype wire
