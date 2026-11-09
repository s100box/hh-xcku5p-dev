// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_qspi -- x1 SPI master for the configuration flash (MT25QU128, 1.8 V,
// bank 0) through STARTUPE3, since the flash pins are dedicated configuration
// pins: USRCCLKO -> CCLK, FCSBO -> FCS_B, DO[0] -> D00 (MOSI), DI[1] <- D01
// (MISO), D02 (W#) and D03 (HOLD#/RESET#) driven high. This is the device's
// only STARTUPE3; the rest of the design must not add another.
//
// Start-up: STARTUPE3 ignores the first three USRCCLKO cycles while it hands
// CCLK to the fabric, so after EOS the block sends 128 clocks (6.25 MHz) with
// the flash selected and D00 high -- which also ends any continuous-read mode
// left by configuration -- then 128 deselected (STATUS.WARM meanwhile).
//
// Transfers: chip select is manual (CTRL.CS); writing DATA or reading XFER
// runs one byte and the bus ack waits for its eighth clock (under 4,400 clk
// at DIV 255, including the half period after FCS_B falls), so the host
// never polls. SCK = 100 MHz / (2 * (DIV + 1)); MISO is sampled on the clk
// edge that raises SCK, half a period after launch, which must cover
// USRCCLKO-to-CCLK, tCLQV and the D01 path: ample at the default 12.5 MHz,
// marginal at 25 MHz. A byte with CS = 0 is eight dummy clocks.
//
// Write protection: the flash holds the board's boot bitstream. Unless UNLOCK
// holds 0x464C_5348 ("FLSH"), FCS_B falls only once the selection's first byte
// (the opcode) is on this allow-list:
//   03 0B 13 0C reads, 05 70 status, 9E 9F 5A ID/SFDP, B5 85 65 C8 read config
//   and extended address, 4B E8 E2 A7 read OTP/lock/freeze, 06 WREN, 04 WRDI,
//   50 clear flag status.
// A refused opcode leaves FCS_B high for the rest of that CS assertion, sends
// no clocks, returns 0xFF for every byte, and sets LOCK_ERR and OPCODE. An
// allow-list, so an opcode nobody thought of is refused too. What it keeps
// out: programs and erases (incl. 42 PROGRAM OTP, irreversible); non-volatile
// settings the configuration read depends on (01, B1, E3/E4, A6, 2C/28/29);
// and volatile state that would break a PROGRAM_B reconfiguration (B7/E9,
// C5, 81, 61, E5, B9, 75/7A, 66/99). A lone WREN only sets WEL; WRDI clears it.
//
// Registers (64-byte window; reset values in []):
//   0x00 CTRL    RW [0] CS: select the flash for the next bytes [0]
//   0x04 DATA    W  send wdata[7:0] (acked after the byte)
//                R  [7:0] the byte received by the last transfer
//   0x08 XFER    R  send 0xFF, return the byte received; W acts as DATA
//   0x0C STATUS  [0] BUSY  [1] LOCK_ERR (W1C)  [2] WARM  [3] UNLOCKED
//                [4] REFUSING (this CS assertion)  [5] EOS  [6] SELECTED
//                [8] MISO (live D01)  [23:16] OPCODE (last refused)
//   0x10 DIV     RW [7:0] half-period in clk cycles minus 1 [3]; 0 acts as 1
//   0x14 UNLOCK  RW write the magic to unlock, anything else to lock;
//                   reads [0] = unlocked [0]
//
// JEDEC ID: CTRL=1, DATA=0x9F, XFER x 3 (20 BB 18 = MT25QU128), CTRL=0.
// Read: CTRL=1, DATA=0x03 and a[23:16], a[15:8], a[7:0], XFER x n, CTRL=0.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_qspi (
    input wire logic clk,
    input wire logic rst_n,

    input  wire logic        req,
    input  wire logic        we,
    input  wire logic [ 5:0] addr,
    input  wire logic [31:0] wdata,
    output logic             ack,
    output logic      [31:0] rdata
);

  localparam logic [31:0] UnlockMagic = 32'h464C_5348;

  function automatic logic allowed_opcode(input logic [7:0] op);
    case (op)
      8'h03, 8'h0B, 8'h13, 8'h0C,  // reads
      8'h05, 8'h70,  // status, flag status
      8'h9E, 8'h9F, 8'h5A,  // ID, SFDP
      8'hB5, 8'h85, 8'h65, 8'hC8,  // read configuration / extended address
      8'h4B, 8'hE8, 8'hE2, 8'hA7,  // read OTP, lock bits, freeze bit
      8'h06, 8'h04, 8'h50:  // WREN, WRDI, clear flag status
      allowed_opcode = 1'b1;
      default: allowed_opcode = 1'b0;
    endcase
  endfunction

  // ---- STARTUPE3 ----------------------------------------------------------
  wire usrcclk, fcsb, mosi;
  logic [3:0] di;
  logic eos;

  STARTUPE3 #(
      .PROG_USR     ("FALSE"),
      .SIM_CCLK_FREQ(0.0)
  ) u_startup (
      .CFGCLK   (),
      .CFGMCLK  (),
      .DI       (di),
      .EOS      (eos),
      .PREQ     (),
      .DO       ({1'b1, 1'b1, 1'b0, mosi}),  // D03 HOLD#, D02 W#, D01 (input), D00 MOSI
      .DTS      (4'b0010),                   // drive all but D01
      .FCSBO    (fcsb),
      .FCSBTS   (1'b0),
      .GSR      (1'b0),
      .GTS      (1'b0),
      .KEYCLEARB(1'b1),
      .PACK     (1'b0),
      .USRCCLKO (usrcclk),
      .USRCCLKTS(1'b0),
      .USRDONEO (1'b1),
      .USRDONETS(1'b1)
  );

  logic miso_q, eos_q;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      miso_q <= 1'b1;
      eos_q  <= 1'b0;
    end else begin
      miso_q <= di[1];
      eos_q  <= eos;
    end
  end

  // ---- registers ----------------------------------------------------------
  logic        cs_req;  // CTRL.CS
  logic        sel;  // FCS_B is low
  logic        refused;  // this CS assertion was refused
  logic        lock_err;
  logic [ 7:0] last_refused;
  logic        unlocked;
  logic [ 7:0] div;
  logic [ 7:0] rx_last;
  wire  [ 7:0] div_eff = (div == 8'd0) ? 8'd1 : div;

  // ---- warm-up ------------------------------------------------------------
  logic [12:0] warm_count;
  wire         warm_active = !warm_count[12];
  wire         warm_clk = warm_count[3];  // 16 clk cycles per SCK period
  // selected for the first 128 clocks; FCS_B rises in the middle of the low
  // half after the 128th, not on its falling edge
  wire         warm_sel = (warm_count < 13'd2052);

  // ---- shifter / sequencer ------------------------------------------------
  typedef enum logic [2:0] {
    X_IDLE,
    X_WAIT,   // a byte was asked for; wait for warm-up and the CS guard
    X_SETUP,  // FCS_B just fell; half a period before the first edge
    X_SHIFT
  } xst_e;

  xst_e xst;
  logic [7:0] tx_byte;
  logic [7:0] sh, rx;
  logic [2:0] bitn;
  logic [7:0] cnt;
  logic sck;
  logic [4:0] guard;  // FCS_B high time before the next selection

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack          <= 1'b0;
      rdata        <= 32'd0;
      cs_req       <= 1'b0;
      sel          <= 1'b0;
      refused      <= 1'b0;
      lock_err     <= 1'b0;
      last_refused <= 8'd0;
      unlocked     <= 1'b0;
      div          <= 8'd3;
      rx_last      <= 8'd0;
      warm_count   <= '0;
      xst          <= X_IDLE;
      tx_byte      <= 8'hFF;
      sh           <= 8'hFF;
      rx           <= 8'h00;
      bitn         <= '0;
      cnt          <= '0;
      sck          <= 1'b0;
      guard        <= '0;
    end else begin
      ack <= 1'b0;
      if (warm_active && eos_q) warm_count <= warm_count + 1'b1;
      if (guard != 5'd0) guard <= guard - 1'b1;

      if (req) begin
        case (addr[5:2])
          4'h0: begin
            if (we) begin
              cs_req <= wdata[0];
              if (!wdata[0]) begin
                if (sel) guard <= 5'd16;
                sel     <= 1'b0;
                refused <= 1'b0;
              end
            end
            rdata <= {31'd0, cs_req};
            ack   <= 1'b1;
          end
          4'h1, 4'h2: begin
            if (we || addr[5:2] == 4'h2) begin
              tx_byte <= we ? wdata[7:0] : 8'hFF;
              xst     <= X_WAIT;
            end else begin
              rdata <= {24'd0, rx_last};
              ack   <= 1'b1;
            end
          end
          4'h3: begin
            if (we && wdata[1]) lock_err <= 1'b0;
            rdata <= {
              8'd0,
              last_refused,
              7'd0,
              miso_q,
              1'b0,
              sel,
              eos_q,
              refused,
              unlocked,
              warm_active,
              lock_err,
              (warm_active || xst != X_IDLE)
            };
            ack <= 1'b1;
          end
          4'h4: begin
            if (we) div <= wdata[7:0];
            rdata <= {24'd0, div};
            ack   <= 1'b1;
          end
          4'h5: begin
            if (we) unlocked <= (wdata == UnlockMagic);
            rdata <= {31'd0, unlocked};
            ack   <= 1'b1;
          end
          default: begin
            rdata <= 32'd0;
            ack   <= 1'b1;
          end
        endcase
      end

      case (xst)
        X_IDLE: ;  // a bus request above may start X_WAIT

        X_WAIT: begin
          if (!warm_active && eos_q && guard == 5'd0) begin
            sh   <= tx_byte;
            bitn <= 3'd0;
            sck  <= 1'b0;
            cnt  <= div_eff;
            if (refused) begin
              rx_last <= 8'hFF;
              rdata   <= 32'h0000_00FF;
              ack     <= 1'b1;
              xst     <= X_IDLE;
            end else if (cs_req && !sel) begin
              // the first byte of a selection is the opcode
              if (unlocked || allowed_opcode(tx_byte)) begin
                sel <= 1'b1;
                xst <= X_SETUP;
              end else begin
                refused      <= 1'b1;
                lock_err     <= 1'b1;
                last_refused <= tx_byte;
                rx_last      <= 8'hFF;
                rdata        <= 32'h0000_00FF;
                ack          <= 1'b1;
                xst          <= X_IDLE;
              end
            end else begin
              xst <= X_SHIFT;
            end
          end
        end

        X_SETUP: begin
          if (cnt == 8'd0) begin
            cnt <= div_eff;
            xst <= X_SHIFT;
          end else cnt <= cnt - 1'b1;
        end

        X_SHIFT: begin
          if (cnt != 8'd0) begin
            cnt <= cnt - 1'b1;
          end else begin
            cnt <= div_eff;
            if (!sck) begin
              sck <= 1'b1;
              rx  <= {rx[6:0], di[1]};  // D01 as it is at this rising edge
            end else begin
              sck  <= 1'b0;
              bitn <= bitn + 1'b1;
              if (bitn == 3'd7) begin
                rx_last <= rx;
                rdata   <= {24'd0, rx};
                ack     <= 1'b1;
                xst     <= X_IDLE;
              end else begin
                sh <= {sh[6:0], 1'b1};
              end
            end
          end
        end

        default: xst <= X_IDLE;
      endcase
    end
  end

  // pins: the warm-up burst owns them until it ends
  assign usrcclk = warm_active ? (warm_clk && eos_q) : sck;
  assign fcsb    = warm_active ? !(warm_sel && eos_q) : !sel;
  assign mosi    = warm_active ? 1'b1 : sh[7];

endmodule : ku5p_qspi

`default_nettype wire
