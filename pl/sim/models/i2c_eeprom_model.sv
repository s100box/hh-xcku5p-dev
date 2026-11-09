// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// i2c_eeprom_model -- behavioral 24Cxx serial EEPROM (BL24C02 / BL24C256).
//
//   * 7-bit device address DEV_ADDR; ADDR_BYTES word-address bytes (1 for
//     the 24C02, 2 for the 24C256), SIZE bytes, PAGE-byte write pages.
//   * Byte and page write: data goes to a page buffer (the page offset wraps
//     inside the page) and is committed at STOP; the part then runs a write
//     cycle of TWR_NS and does not acknowledge its address until it ends
//     (what ACK polling waits for).
//   * WP high: data bytes are acknowledged but nothing is written and no
//     write cycle starts (the Microchip/Atmel behavior; WP_NAKS_DATA = 1
//     models parts that NAK the data instead).
//   * Current-address, random and sequential reads; the address counter
//     rolls over at SIZE. A master NACK ends the read (the model waits for
//     STOP or START).
//   * SDA is driven open-drain (sda_pull = 1 pulls low), TAA_NS after SCL
//     falls.
//   * Timing checker (standard or fast mode by FAST): tLOW, tHIGH, tHD;STA,
//     tSU;STA, tSU;STO, tBUF. Each violation increments timing_errs and is
//     printed.
//
// scl/sda are the line levels (the bench's wired-AND with pull-ups).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module i2c_eeprom_model #(
    parameter logic        [6:0] DEV_ADDR     = 7'h50,
    parameter int unsigned       ADDR_BYTES   = 1,
    parameter int unsigned       SIZE         = 256,
    parameter int unsigned       PAGE         = 8,
    parameter int unsigned       TWR_NS       = 5_000_000,
    parameter int unsigned       TAA_NS       = 300,
    parameter bit                WP_NAKS_DATA = 1'b0,
    parameter bit                FAST         = 1'b0,
    parameter logic        [7:0] SEED         = 8'h00,
    parameter string             NAME         = "eeprom"
) (
    input  wire  scl,
    input  wire  sda,
    input  wire  wp,
    output logic sda_pull
);

  localparam int unsigned AMASK = SIZE - 1;

  // timing limits (ns), UM10204 table 10
  localparam realtime T_LOW = FAST ? 1300 : 4700;
  localparam realtime T_HIGH = FAST ? 600 : 4000;
  localparam realtime T_HDSTA = FAST ? 600 : 4000;
  localparam realtime T_SUSTA = FAST ? 600 : 4700;
  localparam realtime T_SUSTO = FAST ? 600 : 4000;
  localparam realtime T_BUF = FAST ? 1300 : 4700;

  logic [7:0] mem       [SIZE];
  logic [7:0] pend_data [PAGE];
  logic       pend_valid[PAGE];

  typedef enum int {
    M_IDLE,
    M_DEV,
    M_AHI,
    M_ALO,
    M_WDATA,
    M_RDATA
  } mstate_e;

  mstate_e           mst;
  bit                active;
  bit                tx_mode;
  int unsigned       bitpos;
  logic        [7:0] shreg;
  logic        [7:0] txbyte;
  bit                do_ack;
  bit                master_nack;
  bit                after_start;
  int unsigned       ptr;
  int unsigned       page_base;
  int unsigned       ndata;
  realtime           busy_until;

  // statistics the bench reads
  int unsigned       timing_errs;
  int unsigned       commits;
  int unsigned       wp_blocked;
  int unsigned       addr_acks;
  int unsigned       addr_naks_busy;

  realtime t_scl_rise, t_scl_fall, t_start, t_stop;
  bit seen_stop;

  initial begin
    for (int i = 0; i < SIZE; i++) mem[i] = 8'(i) ^ SEED ^ 8'(i >> 8);
    for (int i = 0; i < PAGE; i++) pend_valid[i] = 1'b0;
    sda_pull       = 1'b0;
    mst            = M_IDLE;
    active         = 0;
    tx_mode        = 0;
    bitpos         = 0;
    ptr            = 0;
    busy_until     = 0;
    timing_errs    = 0;
    commits        = 0;
    wp_blocked     = 0;
    addr_acks      = 0;
    addr_naks_busy = 0;
    t_scl_rise     = 0;
    t_scl_fall     = 0;
    t_start        = 0;
    t_stop         = 0;
    seen_stop      = 0;
  end

  task automatic terr(input string what, input realtime got, input realtime need);
    timing_errs++;
    $display("%s: timing %s = %0t ns < %0t ns at %0t", NAME, what, got, need, $realtime);
  endtask

  task automatic drive(input bit low);
    sda_pull <= #(TAA_NS) low;
  endtask

  // ---- conditions -----------------------------------------------------------
  // Only clean 1->0 / 0->1 transitions count, and only once the bus has
  // been idle (both lines high): the power-up edges are not bus events,
  // whether the lines come up from X or, in a two-state simulator, from 0.
  logic sda_q = 1'bx, scl_q = 1'bx;
  bit idle_seen = 1'b0;

  always @(sda or scl) if (sda === 1'b1 && scl === 1'b1) idle_seen <= 1'b1;

  always @(sda) begin
    // START (or repeated START)
    if (idle_seen && sda_q === 1'b1 && sda === 1'b0 && scl === 1'b1) begin
      if (seen_stop && ($realtime - t_stop) < T_BUF) terr("tBUF", $realtime - t_stop, T_BUF);
      if (t_scl_rise > t_scl_fall && ($realtime - t_scl_rise) < T_SUSTA && t_scl_rise > t_stop)
        terr("tSU;STA", $realtime - t_scl_rise, T_SUSTA);
      t_start     = $realtime;
      after_start = 1;  // the SCL fall that completes START is not a bit
      active      = 1;
      tx_mode     = 0;
      bitpos      = 0;
      mst         = M_DEV;
      ndata       = 0;
      for (int i = 0; i < PAGE; i++) pend_valid[i] = 1'b0;
      sda_pull <= 1'b0;
    end
    if (idle_seen && sda_q === 1'b0 && sda === 1'b1 && scl === 1'b1) begin  // STOP
      if (($realtime - t_scl_rise) < T_SUSTO) terr("tSU;STO", $realtime - t_scl_rise, T_SUSTO);
      t_stop    = $realtime;
      seen_stop = 1;
      if (active && mst == M_WDATA && ndata != 0) begin
        if (wp) begin
          wp_blocked++;
        end else begin
          for (int i = 0; i < PAGE; i++) if (pend_valid[i]) mem[page_base+i] = pend_data[i];
          commits++;
          busy_until = $realtime + TWR_NS;
        end
      end
      for (int i = 0; i < PAGE; i++) pend_valid[i] = 1'b0;
      active  = 0;
      tx_mode = 0;
      mst     = M_IDLE;
      sda_pull <= 1'b0;
    end
    sda_q = sda;
  end

  // ---- clock edges ----------------------------------------------------------
  always @(scl) begin
    if (idle_seen && scl_q === 1'b0 && scl === 1'b1) scl_rise();
    if (idle_seen && scl_q === 1'b1 && scl === 1'b0) scl_fall();
    scl_q = scl;
  end

  task automatic scl_rise();
    if (($realtime - t_scl_fall) < T_LOW && t_scl_fall > 0)
      terr("tLOW", $realtime - t_scl_fall, T_LOW);
    t_scl_rise = $realtime;
    if (active && !after_start) begin
      if (bitpos < 8) begin
        if (!tx_mode) shreg = {shreg[6:0], sda};
      end else begin
        if (tx_mode) master_nack = sda;
      end
    end
  endtask

  function automatic bit accept_byte(input logic [7:0] b);
    bit ackit;
    ackit = 1'b1;
`ifdef I2C_MODEL_DEBUG
    $display("%s: byte %02h in state %0d at %0t", NAME, b, mst, $realtime);
`endif
    case (mst)
      M_DEV: begin
        if (b[7:1] != DEV_ADDR) begin
          ackit  = 1'b0;
          active = 0;
        end else if ($realtime < busy_until) begin
          ackit  = 1'b0;
          active = 0;
          addr_naks_busy++;
        end else begin
          addr_acks++;
          if (b[0]) mst = M_RDATA;
          else mst = (ADDR_BYTES == 2) ? M_AHI : M_ALO;
        end
      end
      M_AHI: begin
        ptr = {b, 8'h00} & AMASK;
        mst = M_ALO;
      end
      M_ALO: begin
        ptr       = ((ADDR_BYTES == 2) ? (ptr | b) : b) & AMASK;
        page_base = ptr - (ptr % PAGE);
        mst       = M_WDATA;
      end
      M_WDATA: begin
        pend_data[ptr%PAGE]  = b;
        pend_valid[ptr%PAGE] = 1'b1;
        ndata++;
        ptr = page_base + ((ptr + 1) % PAGE);
        if (wp && WP_NAKS_DATA) ackit = 1'b0;
      end
      default: ackit = 1'b0;
    endcase
    return ackit;
  endfunction

  task automatic scl_fall();
    if (t_scl_rise > 0 && ($realtime - t_scl_rise) < T_HIGH && t_scl_rise > t_start &&
        t_scl_rise > t_stop)
      terr("tHIGH", $realtime - t_scl_rise, T_HIGH);
    if (t_start > t_scl_rise && ($realtime - t_start) < T_HDSTA)
      terr("tHD;STA", $realtime - t_start, T_HDSTA);
    t_scl_fall = $realtime;
    if (after_start) after_start = 0;
    else if (active) begin
      if (bitpos < 7) begin
        bitpos++;
        if (tx_mode) drive(!txbyte[7-bitpos]);
      end else if (bitpos == 7) begin
        bitpos = 8;
        if (!tx_mode) begin
          do_ack = accept_byte(shreg);
          drive(do_ack);
        end else begin
          drive(1'b0);  // master drives ACK/NACK
        end
      end else begin  // end of the ACK slot
        bitpos = 0;
        if (!tx_mode) begin
          if (!do_ack) begin
            drive(1'b0);
            if (mst != M_WDATA) active = 0;
          end else if (mst == M_RDATA) begin
            tx_mode = 1;
            txbyte  = mem[ptr];
            ptr     = (ptr + 1) & AMASK;
            drive(!txbyte[7]);
          end else begin
            drive(1'b0);
          end
        end else begin
          if (master_nack) begin
            drive(1'b0);
            active = 0;
          end else begin
            txbyte = mem[ptr];
            ptr    = (ptr + 1) & AMASK;
            drive(!txbyte[7]);
          end
        end
      end
    end
  endtask

endmodule : i2c_eeprom_model

`default_nettype wire
