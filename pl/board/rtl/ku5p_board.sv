// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_board -- one bitstream that exercises everything on the XCKU5P
// development board. There is no processor: the host PC reaches a 32-bit
// register bus through a UART bridge on each CP2105 port, and every
// peripheral is a slave on that bus (pl/board/SPEC.md has the protocol and
// the address map, each module's header its registers, and
// doc/hh-xcku5p-design.md what has been measured).
//
// Clocks:
//   clk        100 MHz register clock, MMCM from the 50 MHz oscillator U1
//   dclk       25 MHz from the same MMCM, the QSFP transceivers' DRP clock
//   ui_clk     200 MHz, the DDR4 MIG's user interface (from the 100 MHz X1)
//   HDMI       74.25 / 92.8125 / 371.25 MHz, two cascaded MMCMs from 50 MHz
//   GTY        the QSFP core's user clocks, from the 156.25 MHz X2
//   GMII       the PHY's 125 MHz RX_CLK (the transmitter is loop-timed)
//
// Reset: the register clock's MMCM lock, synchronized. No key is a reset --
// all four keys are inputs under test.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_board #(
    parameter int unsigned QSFP_RATE_KBPS = 25_781_250,
    parameter int unsigned QSFP_USER_W = 128,
    parameter bit QSFP_RX_DC = 1'b0,  // qsfp_gty generated with RX_COUPLING DC
    parameter bit QSFP_MULTI_RATE = 1'b0,  // qsfp_gty has QPLL1 for 6.25 / 3.125 Gb/s
    parameter logic [31:0] VERSION = 32'h0001_0000
) (
    input wire logic sys_clk_50,

    input  wire logic uart1_rxd,
    output logic      uart1_txd,
    input  wire logic uart2_rxd,
    output logic      uart2_txd,

    output logic      [ 7:0] led,
    input  wire logic [ 3:0] key,
    input  wire logic [ 3:0] dip,
    inout  wire       [31:0] pmod,
    input  wire logic        pcie_perst_n,
    inout  wire       [ 2:0] nc84,          // W14, Y13, AA13: unlabeled on the schematic

    output logic      fan_pwm,
    input  wire logic fan_tach,
    output logic      beep,

    output logic      baro_csb,
    output logic      baro_sclk,
    output logic      baro_sdi,
    input  wire logic baro_sdo,
    inout  wire       ow_dq,
    inout  wire       pl_i2c_scl,
    inout  wire       pl_i2c_sda,
    inout  wire       ee_scl,
    inout  wire       ee_sda,
    inout  wire       fmc_scl,
    inout  wire       fmc_sda,
    output logic      fmc_pg_c2m,

    // clocks that are only counted
    input wire logic pcie_refclk_p,
    input wire logic pcie_refclk_n,
    input wire logic fmc_gbtclk0_p,
    input wire logic fmc_gbtclk0_n,
    input wire logic fmc_gbtclk1_p,
    input wire logic fmc_gbtclk1_n,
    input wire logic fmc_clk0_p,
    input wire logic fmc_clk0_n,
    input wire logic fmc_clk1_p,
    input wire logic fmc_clk1_n,

    // micro-SD
    output logic       sd_clk,
    inout  wire        sd_cmd,
    inout  wire  [3:0] sd_dat,

    // HDMI
    output logic            hdmi_clk_p,
    output logic            hdmi_clk_n,
    output logic      [2:0] hdmi_d_p,
    output logic      [2:0] hdmi_d_n,
    output logic            hdmi_out_en,
    input  wire logic       hdmi_hpd,

    // Ethernet (GMII)
    output logic            eth_gtx_clk,
    input  wire logic       eth_tx_clk,
    output logic      [7:0] eth_txd,
    output logic            eth_tx_en,
    output logic            eth_tx_er,
    input  wire logic       eth_rx_clk,
    inout  wire       [7:0] eth_rxd,
    input  wire logic       eth_rx_dv,
    inout  wire             eth_rx_er,
    output logic            eth_rst_n,

    // QSFP28
    input  wire logic       qsfp_refclk_p,
    input  wire logic       qsfp_refclk_n,
    input  wire logic [3:0] qsfp_rxp,
    input  wire logic [3:0] qsfp_rxn,
    output logic      [3:0] qsfp_txp,
    output logic      [3:0] qsfp_txn,

    // DDR4 (owned by the MIG)
    input  wire logic        c0_sys_clk_p,
    input  wire logic        c0_sys_clk_n,
    inout  wire       [31:0] c0_ddr4_dq,
    inout  wire       [ 3:0] c0_ddr4_dqs_t,
    inout  wire       [ 3:0] c0_ddr4_dqs_c,
    inout  wire       [ 3:0] c0_ddr4_dm_dbi_n,
    output wire       [16:0] c0_ddr4_adr,
    output wire       [ 1:0] c0_ddr4_ba,
    output wire       [ 0:0] c0_ddr4_bg,
    output wire       [ 0:0] c0_ddr4_cke,
    output wire       [ 0:0] c0_ddr4_odt,
    output wire       [ 0:0] c0_ddr4_cs_n,
    output wire              c0_ddr4_act_n,
    output wire       [ 0:0] c0_ddr4_ck_t,
    output wire       [ 0:0] c0_ddr4_ck_c,
    output wire              c0_ddr4_reset_n
);

  // ===========================================================================
  // Clocks and reset
  // ===========================================================================
  wire clk50_ibuf, clk50;
  IBUF u_clk50_ibuf (
      .I(sys_clk_50),
      .O(clk50_ibuf)
  );
  BUFG u_clk50_bufg (
      .I(clk50_ibuf),
      .O(clk50)
  );

  // 50 MHz x 20 = 1000 MHz VCO, / 10 = 100 MHz, / 40 = 25 MHz (the QSFP
  // transceivers' DRP and free-running clock).
  wire clk_mmcm, dclk_mmcm, clkfb, clkfb_buf, mmcm_locked, clk, dclk;
  MMCME4_BASE #(
      .CLKIN1_PERIOD   (20.000),
      .DIVCLK_DIVIDE   (1),
      .CLKFBOUT_MULT_F (20.000),
      .CLKOUT0_DIVIDE_F(10.000),
      .CLKOUT1_DIVIDE  (40)
  ) u_mmcm (
      .CLKIN1   (clk50),
      .CLKFBIN  (clkfb_buf),
      .CLKFBOUT (clkfb),
      .CLKFBOUTB(),
      .CLKOUT0  (clk_mmcm),
      .CLKOUT0B (),
      .CLKOUT1  (dclk_mmcm),
      .CLKOUT1B (),
      .CLKOUT2  (),
      .CLKOUT2B (),
      .CLKOUT3  (),
      .CLKOUT3B (),
      .CLKOUT4  (),
      .CLKOUT5  (),
      .CLKOUT6  (),
      .LOCKED   (mmcm_locked),
      .PWRDWN   (1'b0),
      .RST      (1'b0)
  );
  BUFG u_fb_bufg (
      .I(clkfb),
      .O(clkfb_buf)
  );
  BUFG u_clk_bufg (
      .I(clk_mmcm),
      .O(clk)
  );
  BUFG u_dclk_bufg (
      .I(dclk_mmcm),
      .O(dclk)
  );

  // Held in reset for 2^16 clocks after lock.
  (* ASYNC_REG = "TRUE" *)logic [ 1:0] lock_sync = 2'b00;
  logic [15:0] por_cnt = '0;
  logic        rst_n = 1'b0;
  always_ff @(posedge clk) begin
    lock_sync <= {lock_sync[0], mmcm_locked};
    if (!lock_sync[1]) begin
      por_cnt <= '0;
      rst_n   <= 1'b0;
    end else if (por_cnt != 16'hFFFF) begin
      por_cnt <= por_cnt + 1'b1;
    end else begin
      rst_n <= 1'b1;
    end
  end

  // ===========================================================================
  // UART bridges, arbiter, decoder
  // ===========================================================================
  localparam logic [31:0] DESIGN_ID = 32'h4B55_3550;  // "KU5P"

  logic b0_lock, b0_gnt, b0_req, b0_we, b0_ack, b0_to;
  logic [23:0] b0_addr;
  logic [31:0] b0_wdata, b0_rdata;
  logic b1_lock, b1_gnt, b1_req, b1_we, b1_ack, b1_to;
  logic [23:0] b1_addr;
  logic [31:0] b1_wdata, b1_rdata;

  ku5p_uart_bridge u_bridge1 (
      .clk,
      .rst_n,
      .rxd      (uart1_rxd),
      .txd      (uart1_txd),
      .id       (DESIGN_ID),
      .m_lock   (b0_lock),
      .m_gnt    (b0_gnt),
      .m_req    (b0_req),
      .m_we     (b0_we),
      .m_addr   (b0_addr),
      .m_wdata  (b0_wdata),
      .m_ack    (b0_ack),
      .m_rdata  (b0_rdata),
      .m_timeout(b0_to)
  );
  ku5p_uart_bridge u_bridge2 (
      .clk,
      .rst_n,
      .rxd      (uart2_rxd),
      .txd      (uart2_txd),
      .id       (DESIGN_ID),
      .m_lock   (b1_lock),
      .m_gnt    (b1_gnt),
      .m_req    (b1_req),
      .m_we     (b1_we),
      .m_addr   (b1_addr),
      .m_wdata  (b1_wdata),
      .m_ack    (b1_ack),
      .m_rdata  (b1_rdata),
      .m_timeout(b1_to)
  );

  logic m_req, m_we, m_ack, m_to;
  logic [23:0] m_addr;
  logic [31:0] m_wdata, m_rdata;
  ku5p_bus_arb u_arb (
      .clk,
      .rst_n,
      .m0_lock   (b0_lock),
      .m0_gnt    (b0_gnt),
      .m0_req    (b0_req),
      .m0_we     (b0_we),
      .m0_addr   (b0_addr),
      .m0_wdata  (b0_wdata),
      .m0_ack    (b0_ack),
      .m0_rdata  (b0_rdata),
      .m0_timeout(b0_to),
      .m1_lock   (b1_lock),
      .m1_gnt    (b1_gnt),
      .m1_req    (b1_req),
      .m1_we     (b1_we),
      .m1_addr   (b1_addr),
      .m1_wdata  (b1_wdata),
      .m1_ack    (b1_ack),
      .m1_rdata  (b1_rdata),
      .m1_timeout(b1_to),
      .s_req     (m_req),
      .s_we      (m_we),
      .s_addr    (m_addr),
      .s_wdata   (m_wdata),
      .s_ack     (m_ack),
      .s_rdata   (m_rdata),
      .s_timeout (m_to)
  );

  // one set of wires per slave
  `define KU5P_SLAVE(n, w) \
    logic n``_req, n``_we, n``_ack; \
    logic [w-1:0] n``_addr; \
    logic [31:0] n``_wdata, n``_rdata;
  `KU5P_SLAVE(sys, 8)
  `KU5P_SLAVE(gpio, 8)
  `KU5P_SLAVE(freq, 8)
  `KU5P_SLAVE(fanbeep, 8)
  `KU5P_SLAVE(sysmon, 10)
  `KU5P_SLAVE(i2c0, 6)
  `KU5P_SLAVE(i2c1, 6)
  `KU5P_SLAVE(i2c2, 6)
  `KU5P_SLAVE(spi, 6)
  `KU5P_SLAVE(onewire, 6)
  `KU5P_SLAVE(qspi, 6)
  `KU5P_SLAVE(ddr4, 12)
  `KU5P_SLAVE(sd, 12)
  `KU5P_SLAVE(hdmi, 12)
  `KU5P_SLAVE(qsfp, 14)
  `KU5P_SLAVE(eth, 15)
  `KU5P_SLAVE(ethctl, 8)
  `undef KU5P_SLAVE

  logic bus_to_sticky, bus_um_sticky, bus_to_clr, bus_um_clr;

  `define KU5P_PORTS(n) \
    .n``_req(n``_req), .n``_we(n``_we), .n``_addr(n``_addr), .n``_wdata(n``_wdata), \
    .n``_ack(n``_ack), .n``_rdata(n``_rdata)
  ku5p_bus_decode u_decode (
      .clk,
      .rst_n,
      .m_req,
      .m_we,
      .m_addr,
      .m_wdata,
      .m_ack,
      .m_rdata,
      .m_timeout      (m_to),
      .timeout_sticky (bus_to_sticky),
      .unmapped_sticky(bus_um_sticky),
      .timeout_clr    (bus_to_clr),
      .unmapped_clr   (bus_um_clr),
      `KU5P_PORTS(sys),
      `KU5P_PORTS(gpio),
      `KU5P_PORTS(freq),
      `KU5P_PORTS(fanbeep),
      `KU5P_PORTS(sysmon),
      `KU5P_PORTS(i2c0),
      `KU5P_PORTS(i2c1),
      `KU5P_PORTS(i2c2),
      `KU5P_PORTS(spi),
      `KU5P_PORTS(onewire),
      `KU5P_PORTS(qspi),
      `KU5P_PORTS(ddr4),
      `KU5P_PORTS(sd),
      `KU5P_PORTS(hdmi),
      `KU5P_PORTS(qsfp),
      `KU5P_PORTS(eth),
      `KU5P_PORTS(ethctl)
  );
  `define KU5P_BUS(n) .req(n``_req), .we(n``_we), .addr(n``_addr), .wdata(n``_wdata), \
                      .ack(n``_ack), .rdata(n``_rdata)

  // ===========================================================================
  // System registers
  // ===========================================================================
  logic ddr_calib, qsfp_all_locked, sysmon_ot, eth_irq;
  logic [15:0] status_in;
  logic [31:0] status2_in;

  ku5p_sys_regs #(
      .VERSION(VERSION)
  ) u_sys (
      .clk,
      .rst_n,
      `KU5P_BUS(sys),
      .status_in,
      .status2_in,
      .bus_timeout_sticky (bus_to_sticky),
      .bus_unmapped_sticky(bus_um_sticky),
      .bus_timeout_clr    (bus_to_clr),
      .bus_unmapped_clr   (bus_um_clr)
  );

  // ===========================================================================
  // GPIO: LEDs, keys, DIP switch, PMODs, misc pins
  // ===========================================================================
  logic [31:0] pmod_o, pmod_oe, pmod_i;
  logic [15:0] misc_in, misc_out;
  logic [7:0] auto_led;

  for (genvar i = 0; i < 32; i++) begin : g_pmod
    IOBUF u_iobuf (
        .I (pmod_o[i]),
        .T (~pmod_oe[i]),
        .O (pmod_i[i]),
        .IO(pmod[i])
    );
  end

  assign misc_in    = {11'b0, hdmi_hpd, nc84, pcie_perst_n};
  assign fmc_pg_c2m = misc_out[0];

  ku5p_gpio u_gpio (
      .clk,
      .rst_n,
      `KU5P_BUS(gpio),
      .led,
      .auto_led,
      .key_in(key),
      .dip_in(dip),
      .pmod_o,
      .pmod_oe,
      .pmod_i,
      .misc_in,
      .misc_out
  );

  // ===========================================================================
  // Fan and buzzer
  // ===========================================================================
  ku5p_fan_beep u_fanbeep (
      .clk,
      .rst_n,
      `KU5P_BUS(fanbeep),
      .fan_pwm_pin (fan_pwm),
      .fan_tach_pin(fan_tach),
      .beep_pin    (beep)
  );

  // ===========================================================================
  // SYSMON, I2C x3, SPI (barometer, MS5607), 1-Wire (DS18B20), config flash
  // ===========================================================================
  ku5p_sysmon u_sysmon (
      .clk,
      .rst_n,
      `KU5P_BUS(sysmon),
      .ot_o(sysmon_ot)
  );

  // Open-drain pads: pull low or let the board's pull-up win.
  logic i2c0_scl_oe, i2c0_sda_oe, i2c1_scl_oe, i2c1_sda_oe, i2c2_scl_oe, i2c2_sda_oe, ow_oe;
  assign pl_i2c_scl = i2c0_scl_oe ? 1'b0 : 1'bz;
  assign pl_i2c_sda = i2c0_sda_oe ? 1'b0 : 1'bz;
  assign ee_scl     = i2c1_scl_oe ? 1'b0 : 1'bz;
  assign ee_sda     = i2c1_sda_oe ? 1'b0 : 1'bz;
  // The third master normally serves the FMC connector. MISC_OUT[3:1] can
  // instead route it to a pair of the three unlabeled bank-84 pins (W14,
  // Y13, AA13) for diagnostics. These pins do not reach the HDMI DDC nets
  // (user guide section 14). Each output is open-drain: pull low or release;
  // no output drives a logic one.
  //   sel 0: FMC (K9/K10)       1: SCL W14,  SDA Y13    2: SCL Y13,  SDA W14
  //   3: SCL W14,  SDA AA13     4: SCL AA13, SDA W14    5: SCL Y13,  SDA AA13
  //   6: SCL AA13, SDA Y13      7: FMC
  logic [2:0] ddc_sel;
  logic [1:0] ddc_scl_pin, ddc_sda_pin;  // index into nc84
  logic ddc_probe;
  assign ddc_sel = misc_out[3:1];
  always_comb begin
    ddc_probe   = 1'b1;
    ddc_scl_pin = 2'd0;
    ddc_sda_pin = 2'd1;
    case (ddc_sel)
      3'd1: begin
        ddc_scl_pin = 2'd0;
        ddc_sda_pin = 2'd1;
      end
      3'd2: begin
        ddc_scl_pin = 2'd1;
        ddc_sda_pin = 2'd0;
      end
      3'd3: begin
        ddc_scl_pin = 2'd0;
        ddc_sda_pin = 2'd2;
      end
      3'd4: begin
        ddc_scl_pin = 2'd2;
        ddc_sda_pin = 2'd0;
      end
      3'd5: begin
        ddc_scl_pin = 2'd1;
        ddc_sda_pin = 2'd2;
      end
      3'd6: begin
        ddc_scl_pin = 2'd2;
        ddc_sda_pin = 2'd1;
      end
      default: ddc_probe = 1'b0;
    endcase
  end
  logic [2:0] nc84_pull_low;
  always_comb begin
    nc84_pull_low = 3'b000;
    if (ddc_probe) begin
      nc84_pull_low[ddc_scl_pin] = i2c2_scl_oe;
      nc84_pull_low[ddc_sda_pin] = i2c2_sda_oe;
    end
  end
  for (genvar i = 0; i < 3; i++) begin : g_nc84
    assign nc84[i] = nc84_pull_low[i] ? 1'b0 : 1'bz;
  end
  wire i2c2_scl_i = ddc_probe ? nc84[ddc_scl_pin] : fmc_scl;
  wire i2c2_sda_i = ddc_probe ? nc84[ddc_sda_pin] : fmc_sda;
  assign fmc_scl = (i2c2_scl_oe && !ddc_probe) ? 1'b0 : 1'bz;
  assign fmc_sda = (i2c2_sda_oe && !ddc_probe) ? 1'b0 : 1'bz;
  assign ow_dq   = ow_oe ? 1'b0 : 1'bz;

  ku5p_i2c u_i2c0 (
      .clk,
      .rst_n,
      `KU5P_BUS(i2c0),
      .scl_oe(i2c0_scl_oe),
      .sda_oe(i2c0_sda_oe),
      .scl_i (pl_i2c_scl),
      .sda_i (pl_i2c_sda)
  );
  ku5p_i2c u_i2c1 (
      .clk,
      .rst_n,
      `KU5P_BUS(i2c1),
      .scl_oe(i2c1_scl_oe),
      .sda_oe(i2c1_sda_oe),
      .scl_i (ee_scl),
      .sda_i (ee_sda)
  );
  ku5p_i2c u_i2c2 (
      .clk,
      .rst_n,
      `KU5P_BUS(i2c2),
      .scl_oe(i2c2_scl_oe),
      .sda_oe(i2c2_sda_oe),
      .scl_i (i2c2_scl_i),
      .sda_i (i2c2_sda_i)
  );

  ku5p_spi u_spi (
      .clk,
      .rst_n,
      `KU5P_BUS(spi),
      .sclk_o(baro_sclk),
      .csb_o (baro_csb),
      .mosi_o(baro_sdi),
      .miso_i(baro_sdo)
  );

  ku5p_onewire u_onewire (
      .clk,
      .rst_n,
      `KU5P_BUS(onewire),
      .dq_oe(ow_oe),
      .dq_i (ow_dq)
  );

  ku5p_qspi u_qspi (
      .clk,
      .rst_n,
      `KU5P_BUS(qspi)
  );

  // ===========================================================================
  // DDR4
  // ===========================================================================
  wire ui_clk, ui_rst, init_calib;
  wire [27:0] app_addr;
  wire [ 2:0] app_cmd;
  wire app_en, app_rdy, app_wdf_wren, app_wdf_end, app_wdf_rdy;
  wire [255:0] app_wdf_data, app_rd_data;
  wire [31:0] app_wdf_mask;
  wire app_rd_data_end, app_rd_data_valid;

  ddr4_0 u_mig (
      .sys_rst                  (!mmcm_locked),       // ACTIVE HIGH on UltraScale+
      .c0_sys_clk_p,
      .c0_sys_clk_n,
      .c0_ddr4_act_n,
      .c0_ddr4_adr,
      .c0_ddr4_ba,
      .c0_ddr4_bg,
      .c0_ddr4_cke,
      .c0_ddr4_odt,
      .c0_ddr4_cs_n,
      .c0_ddr4_ck_t,
      .c0_ddr4_ck_c,
      .c0_ddr4_reset_n,
      .c0_ddr4_dm_dbi_n,
      .c0_ddr4_dq,
      .c0_ddr4_dqs_t,
      .c0_ddr4_dqs_c,
      .c0_init_calib_complete   (init_calib),
      .c0_ddr4_ui_clk           (ui_clk),
      .c0_ddr4_ui_clk_sync_rst  (ui_rst),
      .dbg_clk                  (),
      .c0_ddr4_app_addr         (app_addr),
      .c0_ddr4_app_cmd          (app_cmd),
      .c0_ddr4_app_en           (app_en),
      .c0_ddr4_app_hi_pri       (1'b0),
      .c0_ddr4_app_wdf_data     (app_wdf_data),
      .c0_ddr4_app_wdf_end      (app_wdf_end),
      .c0_ddr4_app_wdf_mask     (app_wdf_mask),
      .c0_ddr4_app_wdf_wren     (app_wdf_wren),
      .c0_ddr4_app_rd_data      (app_rd_data),
      .c0_ddr4_app_rd_data_end  (app_rd_data_end),
      .c0_ddr4_app_rd_data_valid(app_rd_data_valid),
      .c0_ddr4_app_rdy          (app_rdy),
      .c0_ddr4_app_wdf_rdy      (app_wdf_rdy),
      .dbg_bus                  ()
  );

  ku5p_ddr4 u_ddr4 (
      .clk,
      .rst_n,
      `KU5P_BUS(ddr4),
      .calib_done         (ddr_calib),
      .ui_clk,
      .ui_clk_sync_rst    (ui_rst),
      .init_calib_complete(init_calib),
      .app_addr,
      .app_cmd,
      .app_en,
      .app_rdy,
      .app_wdf_data,
      .app_wdf_mask,
      .app_wdf_wren,
      .app_wdf_end,
      .app_wdf_rdy,
      .app_rd_data,
      .app_rd_data_end,
      .app_rd_data_valid
  );

  // ===========================================================================
  // micro-SD
  // ===========================================================================
  logic sd_cmd_o, sd_cmd_oe;
  logic [3:0] sd_dat_o, sd_dat_oe;
  assign sd_cmd = sd_cmd_oe ? sd_cmd_o : 1'bz;
  for (genvar i = 0; i < 4; i++) begin : g_sd_dat
    assign sd_dat[i] = sd_dat_oe[i] ? sd_dat_o[i] : 1'bz;
  end
  ku5p_sd u_sd (
      .clk,
      .rst_n,
      `KU5P_BUS(sd),
      .sd_clk_o   (sd_clk),
      .sd_cmd_o,
      .sd_cmd_oe_o(sd_cmd_oe),
      .sd_cmd_i   (sd_cmd),
      .sd_dat_o,
      .sd_dat_oe_o(sd_dat_oe),
      .sd_dat_i   (sd_dat)
  );

  // ===========================================================================
  // HDMI
  // ===========================================================================
  logic [3:0] tmds;
  ku5p_hdmi u_hdmi (
      .clk,
      .rst_n,
      `KU5P_BUS(hdmi),
      .clk_50(clk50),
      .hdmi_hpd,
      .hdmi_out_en,
      .tmds
  );
  OBUFDS u_tmds0 (
      .I (tmds[0]),
      .O (hdmi_d_p[0]),
      .OB(hdmi_d_n[0])
  );
  OBUFDS u_tmds1 (
      .I (tmds[1]),
      .O (hdmi_d_p[1]),
      .OB(hdmi_d_n[1])
  );
  OBUFDS u_tmds2 (
      .I (tmds[2]),
      .O (hdmi_d_p[2]),
      .OB(hdmi_d_n[2])
  );
  OBUFDS u_tmdsc (
      .I (tmds[3]),
      .O (hdmi_clk_p),
      .OB(hdmi_clk_n)
  );

  // ===========================================================================
  // Ethernet
  // ===========================================================================
  logic eth_rxd7_o, eth_rxd7_oe, eth_rx_er_o, eth_rx_er_oe;
  assign eth_rxd[7] = eth_rxd7_oe ? eth_rxd7_o : 1'bz;
  assign eth_rx_er  = eth_rx_er_oe ? eth_rx_er_o : 1'bz;

  ku5p_eth u_eth (
      .clk,
      .rst_n,
      .e_req    (eth_req),
      .e_we     (eth_we),
      .e_addr   (eth_addr),
      .e_wdata  (eth_wdata),
      .e_ack    (eth_ack),
      .e_rdata  (eth_rdata),
      .w_req    (ethctl_req),
      .w_we     (ethctl_we),
      .w_addr   (ethctl_addr),
      .w_wdata  (ethctl_wdata),
      .w_ack    (ethctl_ack),
      .w_rdata  (ethctl_rdata),
      .gtx_clk  (eth_gtx_clk),
      .txd      (eth_txd),
      .tx_en    (eth_tx_en),
      .tx_er    (eth_tx_er),
      .rx_clk   (eth_rx_clk),
      .rxd      (eth_rxd),
      .rx_dv    (eth_rx_dv),
      .rx_er    (eth_rx_er),
      .rxd7_o   (eth_rxd7_o),
      .rxd7_oe  (eth_rxd7_oe),
      .rx_er_o  (eth_rx_er_o),
      .rx_er_oe (eth_rx_er_oe),
      .phy_rst_n(eth_rst_n),
      .irq      (eth_irq)
  );

  // ===========================================================================
  // QSFP28
  // ===========================================================================
  wire qsfp_refclk, qsfp_refclk_div, qsfp_refclk_fab;
  IBUFDS_GTE4 #(
      .REFCLK_HROW_CK_SEL(2'b00)
  ) u_qsfp_refclk (
      .I    (qsfp_refclk_p),
      .IB   (qsfp_refclk_n),
      .CEB  (1'b0),
      .O    (qsfp_refclk),
      .ODIV2(qsfp_refclk_div)
  );
  BUFG_GT u_qsfp_refclk_bufg (
      .I      (qsfp_refclk_div),
      .CE     (1'b1),
      .CEMASK (1'b0),
      .CLR    (1'b0),
      .CLRMASK(1'b0),
      .DIV    (3'd0),
      .O      (qsfp_refclk_fab)
  );

  wire       qsfp_txclk;
  wire [3:0] qsfp_rxclk;
  ku5p_qsfp #(
      .RATE_KBPS (QSFP_RATE_KBPS),
      .USER_W    (QSFP_USER_W),
      .RX_DC     (QSFP_RX_DC),
      .MULTI_RATE(QSFP_MULTI_RATE)
  ) u_qsfp (
      .clk,
      .dclk,
      .rst_n,
      `KU5P_BUS(qsfp),
      .gtrefclk  (qsfp_refclk),
      .gt_rxp    (qsfp_rxp),
      .gt_rxn    (qsfp_rxn),
      .gt_txp    (qsfp_txp),
      .gt_txn    (qsfp_txn),
      .tx_usrclk2(qsfp_txclk),
      .rx_usrclk2(qsfp_rxclk),
      .all_locked(qsfp_all_locked)
  );

  // ===========================================================================
  // Clocks that are only counted
  // ===========================================================================
  // A transceiver reference pin reaches the fabric only through its
  // IBUFDS_GTE4's ODIV2 and a BUFG_GT; with REFCLK_HROW_CK_SEL = 00 that is
  // the reference itself, undivided.
  wire pcie_refclk_div, pcie_refclk_fab, gbt0_div, gbt0_fab, gbt1_div, gbt1_fab;
  IBUFDS_GTE4 #(
      .REFCLK_HROW_CK_SEL(2'b00)
  ) u_pcie_refclk (
      .I    (pcie_refclk_p),
      .IB   (pcie_refclk_n),
      .CEB  (1'b0),
      .O    (),
      .ODIV2(pcie_refclk_div)
  );
  BUFG_GT u_pcie_refclk_bufg (
      .I      (pcie_refclk_div),
      .CE     (1'b1),
      .CEMASK (1'b0),
      .CLR    (1'b0),
      .CLRMASK(1'b0),
      .DIV    (3'd0),
      .O      (pcie_refclk_fab)
  );
  IBUFDS_GTE4 #(
      .REFCLK_HROW_CK_SEL(2'b00)
  ) u_gbt0 (
      .I    (fmc_gbtclk0_p),
      .IB   (fmc_gbtclk0_n),
      .CEB  (1'b0),
      .O    (),
      .ODIV2(gbt0_div)
  );
  BUFG_GT u_gbt0_bufg (
      .I      (gbt0_div),
      .CE     (1'b1),
      .CEMASK (1'b0),
      .CLR    (1'b0),
      .CLRMASK(1'b0),
      .DIV    (3'd0),
      .O      (gbt0_fab)
  );
  IBUFDS_GTE4 #(
      .REFCLK_HROW_CK_SEL(2'b00)
  ) u_gbt1 (
      .I    (fmc_gbtclk1_p),
      .IB   (fmc_gbtclk1_n),
      .CEB  (1'b0),
      .O    (),
      .ODIV2(gbt1_div)
  );
  BUFG_GT u_gbt1_bufg (
      .I      (gbt1_div),
      .CE     (1'b1),
      .CEMASK (1'b0),
      .CLR    (1'b0),
      .CLRMASK(1'b0),
      .DIV    (3'd0),
      .O      (gbt1_fab)
  );

  wire fmc_clk0_ib, fmc_clk0_fab, fmc_clk1_ib, fmc_clk1_fab, eth_txclk_fab;
  IBUFDS #(
      .DIFF_TERM("TRUE")
  ) u_fmc_clk0 (
      .I (fmc_clk0_p),
      .IB(fmc_clk0_n),
      .O (fmc_clk0_ib)
  );
  BUFG u_fmc_clk0_bufg (
      .I(fmc_clk0_ib),
      .O(fmc_clk0_fab)
  );
  IBUFDS #(
      .DIFF_TERM("TRUE")
  ) u_fmc_clk1 (
      .I (fmc_clk1_p),
      .IB(fmc_clk1_n),
      .O (fmc_clk1_ib)
  );
  BUFG u_fmc_clk1_bufg (
      .I(fmc_clk1_ib),
      .O(fmc_clk1_fab)
  );
  BUFG u_eth_txclk_bufg (
      .I(eth_tx_clk),
      .O(eth_txclk_fab)
  );

  // Channel map (doc/hh-xcku5p-design.md, section 5.1). Every count is against clk, which is the
  // 50 MHz U1 multiplied up, so each reading is that clock's frequency on
  // U1's timebase: channel 0 compares the two board oscillators X1 and U1.
  ku5p_freq_bank #(
      .NCH(16)
  ) u_freq (
      .clk,
      .rst_n,
      `KU5P_BUS(freq),
      .meas_clk({
        3'b0,  // 15..13 spare
        qsfp_rxclk[3],  // 12 QSFP lane 3 RX user clock, recovered from its far end
        qsfp_rxclk[2],  // 11 lane 2
        qsfp_rxclk[1],  // 10 lane 1
        qsfp_rxclk[0],  // 9  lane 0 (line rate / user width, at the far end's frequency)
        qsfp_txclk,  // 8  QSFP TX user clock
        eth_txclk_fab,  // 7  Ethernet TX_CLK from the PHY (10/100 only)
        fmc_clk1_fab,  // 6  FMC CLK1_M2C
        fmc_clk0_fab,  // 5  FMC CLK0_M2C
        gbt1_fab,  // 4  FMC GBTCLK1_M2C
        gbt0_fab,  // 3  FMC GBTCLK0_M2C
        pcie_refclk_fab,  // 2  PCIe slot reference
        qsfp_refclk_fab,  // 1  156.25 MHz X2 (QSFP reference)
        ui_clk  // 0  DDR4 UI, 200 MHz, from the 100 MHz X1
      })
  );

  // ===========================================================================
  // Status and LEDs
  // ===========================================================================
  assign status_in  = {10'b0, eth_irq, sysmon_ot, qsfp_all_locked, 1'b0, ddr_calib, lock_sync[1]};
  assign status2_in = {misc_in, 16'b0};

  // Auto-mode LEDs: LD0 heartbeat, LD1 DDR4 calibrated, LD2 QSFP lanes all
  // locked, LD3 HDMI hot-plug, LD4 activity on either UART, LD5 over-
  // temperature, LD6 a bus timeout has happened, LD7 any key pressed.
  logic [26:0] hb = '0;
  logic [22:0] act_stretch = '0;
  always_ff @(posedge clk) begin
    hb <= hb + 1'b1;
    if (!uart1_rxd || !uart2_rxd) act_stretch <= '1;
    else if (act_stretch != 0) act_stretch <= act_stretch - 1'b1;
  end
  assign auto_led = {
    |key, bus_to_sticky, sysmon_ot, act_stretch != 0, hdmi_hpd, qsfp_all_locked, ddr_calib, hb[26]
  };

endmodule

`default_nettype wire
