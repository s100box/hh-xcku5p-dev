// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_qspi_tb -- ku5p_qspi through the STARTUPE3 model to an MT25QU model
// (pl/sim/stubs/prims_serial.sv, pl/sim/models/spi_flash_model.sv).
// Checked:
//   - start-up: WARM and BUSY while the burst runs, EOS after; the flash sees one
//     all-ones selection of 125 clocks (128 sent, 3 swallowed by STARTUPE3)
//     and nothing else; a transfer asked for during the burst waits for it;
//   - JEDEC ID 20 BB 19 (the model's 256 Mb default, so a 4-byte address
//     above 16 MB has an array behind it; the board's MT25QU128 reads
//     20 BB 18); 03 READ, 0B FAST READ, 13 4-byte READ above 16 MB against
//     the array pattern; READ STATUS with WREN/WRDI toggling WEL;
//   - SCK = 12.5 MHz at reset DIV, 25 MHz at DIV 0 (clamped to 1); the DATA
//     write acknowledges only after the byte;
//   - locked: every opcode on the modifying list (programs, erases, WRSR,
//     config writes, OTP, 4-byte mode, reset, deep power-down, ...) and an
//     unknown one are refused: FCS_B never falls, the flash counts no
//     selection, clock or opcode, bytes read 0xFF, REFUSING holds until CS
//     drops, LOCK_ERR (W1C) and OPCODE report it, the array is unchanged --
//     including after a WREN;
//   - a wrong UNLOCK value leaves it locked; with the magic value (UNLOCK
//     reads 1), WREN + PAGE PROGRAM (WIP seen) and a 4 KB erase work; locking
//     again refuses again;
//   - dummy clocks with CS = 0 select nothing and are not refusals; JEDEC ID
//     still reads right at 25 MHz; the STARTUPE3 pin-control and flash
//     mode-0 / W# / HOLD# checkers stay clean.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_qspi_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic        rst_n = 1'b0;

  logic        req = 1'b0;
  logic        we = 1'b0;
  logic [ 5:0] addr = '0;
  logic [31:0] wdata = '0;
  wire         ack;
  wire  [31:0] rdata;

  ku5p_qspi u_dut (
      .clk  (clk),
      .rst_n(rst_n),
      .req  (req),
      .we   (we),
      .addr (addr),
      .wdata(wdata),
      .ack  (ack),
      .rdata(rdata)
  );

  int errors = 0;
  task automatic fail(input string msg);
    errors++;
    $display("  error at %0t: %s", $realtime, msg);
  endtask

  int lat;
  task automatic bus(input bit w, input logic [5:0] a, input logic [31:0] wd,
                     output logic [31:0] rd);
    @(posedge clk);
    we    <= w;
    addr  <= a;
    wdata <= wd;
    req   <= 1'b1;
    @(posedge clk);
    req <= 1'b0;
    lat = 1;
    while (!ack) begin
      @(posedge clk);
      lat++;
    end
    rd = rdata;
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
  task automatic cmd1(input logic [7:0] op);
    cs(1);
    send(op);
    cs(0);
  endtask
  task automatic rdsr(output logic [7:0] s);
    cs(1);
    send(8'h05);
    xfer(s);
    cs(0);
  endtask

  // flash-side observation
  `define FL u_dut.u_startup.u_flash
  function automatic logic [7:0] pattern(input logic [31:0] a);
    return a[7:0] ^ a[15:8] ^ a[23:16] ^ {7'd0, a[24]} ^ 8'h5A;
  endfunction

  realtime r_last = 0, r_min = 1e9;
  always @(posedge u_dut.u_startup.cclk) begin
    if ($realtime - r_last < r_min) r_min = $realtime - r_last;
    r_last = $realtime;
  end

  logic [31:0] v, st;
  logic [7:0] b0, b1, b2;
  logic [7:0] buf8[16];

  task automatic read_bytes(input logic [7:0] op, input logic [31:0] a, input int abytes,
                            input int dummy, input int n);
    cs(1);
    send(op);
    for (int i = abytes - 1; i >= 0; i--) send(8'(a >> (8 * i)));
    for (int i = 0; i < dummy; i++) send(8'hFF);
    for (int i = 0; i < n; i++) begin
      logic [7:0] t;
      xfer(t);
      buf8[i] = t;
    end
    cs(0);
  endtask

  // a refused command: opcode + 3 address bytes + 2 data bytes
  task automatic try_refused(input logic [7:0] op);
    int sel0, clk0, seen0;
    sel0  = `FL.selections;
    clk0  = `FL.clocks_selected;
    seen0 = `FL.op_seen[op];
    cs(1);
    send(op);
    if (rdata[7:0] != 8'hFF) fail($sformatf("refused %02h did not return FF", op));
    send(8'h03);  // an allowed opcode's value: must not open a selection now
    send(8'hFF);
    send(8'h00);
    xfer(b0);
    send(8'h00);
    rd(6'h0C, st);
    if (st[6] || !st[4]) fail($sformatf("refused %02h: status %08h", op, st));
    if (u_dut.fcsb !== 1'b1) fail($sformatf("FCS_B low during refused %02h", op));
    cs(0);
    rd(6'h0C, st);
    if (!st[1] || st[23:16] != op || st[4])
      fail($sformatf("refused %02h: LOCK_ERR/OPCODE %08h", op, st));
    if (b0 != 8'hFF) fail("refused read-back not FF");
    if (`FL.selections != sel0 || `FL.clocks_selected != clk0 || `FL.op_seen[op] != seen0)
      fail($sformatf("refused %02h reached the flash", op));
    wr(6'h0C, 32'h0000_0002);
    rd(6'h0C, st);
    if (st[1]) fail("LOCK_ERR did not clear");
  endtask

  localparam int NREF = 40;
  localparam logic [NREF*8-1:0] REFUSED_OPS = {
    8'h02,
    8'h12,
    8'h32,
    8'h34,
    8'h38,
    8'h3E,
    8'h20,
    8'h21,
    8'h52,
    8'h5C,
    8'hD8,
    8'hDC,
    8'hC4,
    8'hC7,
    8'h60,
    8'h01,
    8'hB1,
    8'h81,
    8'h61,
    8'h42,
    8'h99,
    8'h66,
    8'hB7,
    8'hE9,
    8'hC5,
    8'hB9,
    8'h75,
    8'h7A,
    8'hE5,
    8'hE3,
    8'hE4,
    8'hA6,
    8'h2C,
    8'h28,
    8'h29,
    8'h9B,
    8'hFF,
    8'h00,
    8'h11,
    8'hAB
  };  // [7:0] is the last

  initial begin
    #(20_000_000);
    $display("ku5p_qspi_tb: FAIL watchdog");
    $finish;
  end

  initial begin
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (20) @(posedge clk);

    // ---- start-up burst
    rd(6'h0C, st);
    if (!st[2] || !st[0]) fail($sformatf("WARM/BUSY not set after reset: %08h", st));
    rd(6'h10, v);
    if (v != 32'd3) fail("DIV reset");
    // a transfer requested during the burst waits for it (CS=0: dummy clocks)
    send(8'hA5);
    if (lat < 3000) fail($sformatf("transfer during the burst acknowledged after %0d", lat));
    rd(6'h0C, st);
    if (st[2] || st[0] || !st[5]) fail($sformatf("burst not finished: %08h", st));
    if (`FL.selections != 1 || `FL.ones_selects != 1 || `FL.clocks_selected != 125)
      fail($sformatf(
           "burst: %0d selections, %0d all-ones, %0d clocks",
           `FL.selections,
           `FL.ones_selects,
           `FL.clocks_selected
           ));
    if (u_dut.u_startup.swallowed != 3) fail("STARTUPE3 did not swallow 3 clocks");

    // ---- JEDEC ID at 12.5 MHz
    r_min = 1e9;
    cs(1);
    send(8'h9F);
    if (lat < 8 * 8) fail($sformatf("DATA write acknowledged after %0d cycles", lat));
    xfer(b0);
    xfer(b1);
    xfer(b2);
    cs(0);
    if ({b0, b1, b2} != 24'h20BB19) fail($sformatf("JEDEC ID %02h %02h %02h", b0, b1, b2));
    if (r_min < 79 || r_min > 81) fail($sformatf("SCK period %0t at DIV 3", r_min));
    $display("  JEDEC ID %02h %02h %02h, SCK period %0t ns", b0, b1, b2, r_min);

    // ---- reads
    read_bytes(8'h03, 32'h0012_3456, 3, 0, 8);
    for (int i = 0; i < 8; i++)
    if (buf8[i] != pattern(32'h0012_3456 + i)) fail($sformatf("READ byte %0d", i));
    read_bytes(8'h0B, 32'h00FF_0010, 3, 1, 4);
    for (int i = 0; i < 4; i++)
    if (buf8[i] != `FL.win[16+i]) fail($sformatf("FAST READ byte %0d", i));
    read_bytes(8'h13, 32'h01AB_CDEF, 4, 0, 4);
    for (int i = 0; i < 4; i++)
    if (buf8[i] != pattern(32'h01AB_CDEF + i)) fail($sformatf("4-byte READ %0d", i));

    // ---- status, WREN/WRDI
    rdsr(b0);
    if (b0 != 8'h00) fail($sformatf("status %02h", b0));
    cmd1(8'h06);
    rdsr(b0);
    if (b0 != 8'h02) fail($sformatf("WEL not set by WREN: %02h", b0));
    cmd1(8'h04);
    rdsr(b0);
    if (b0 != 8'h00) fail("WEL not cleared by WRDI");

    // ---- locked: every modifying opcode is refused
    rd(6'h0C, st);
    if (st[3]) fail("unlocked at reset");
    cmd1(8'h06);  // WREN first: the refusal must still hold
    for (int i = 0; i < NREF; i++) try_refused(REFUSED_OPS[i*8+:8]);
    for (int i = 0; i < 16; i++)
    if (`FL.win[i] != pattern(32'h00FF_0000 + i)) fail("array changed while locked");
    if (`FL.programs != 0 || `FL.erases != 0) fail("program/erase while locked");
    cmd1(8'h04);

    // wrong magic
    wr(6'h14, 32'h464C_5349);
    rd(6'h0C, st);
    if (st[3]) fail("unlocked by a wrong value");
    try_refused(8'h02);

    // ---- unlocked: program and erase in the window
    wr(6'h14, 32'h464C_5348);
    rd(6'h0C, st);
    rd(6'h14, v);
    if (!st[3] || v != 32'd1) fail("magic did not unlock");
    cmd1(8'h06);
    cs(1);
    send(8'h02);
    send(8'hFF);
    send(8'h01);
    send(8'h00);
    send(8'h12);
    send(8'h34);
    send(8'h00);
    send(8'hFF);
    cs(0);
    rdsr(b0);
    if (b0[0] != 1'b1) fail("no WIP after PAGE PROGRAM");
    do rdsr(b0); while (b0[0]);
    read_bytes(8'h03, 32'h00FF_0100, 3, 0, 4);
    if (buf8[0] != (8'h12 & pattern(
            32'h00FF_0100
        )) || buf8[1] != (8'h34 & pattern(
            32'h00FF_0101
        )) || buf8[2] != 8'h00 || buf8[3] != pattern(
            32'h00FF_0103
        ))
      fail($sformatf("programmed %02h %02h %02h %02h", buf8[0], buf8[1], buf8[2], buf8[3]));
    cmd1(8'h06);
    cs(1);
    send(8'h20);
    send(8'hFF);
    send(8'h01);
    send(8'h00);
    cs(0);
    do rdsr(b0); while (b0[0]);
    read_bytes(8'h03, 32'h00FF_0100, 3, 0, 2);
    if (buf8[0] != 8'hFF || buf8[1] != 8'hFF) fail("4 KB erase");
    if (`FL.programs != 1 || `FL.erases != 1) fail("program/erase counts");

    // lock again
    wr(6'h14, 32'h0000_0000);
    try_refused(8'h20);

    // ---- dummy clocks with CS = 0 select nothing; fastest SCK
    wr(6'h10, 32'd0);
    begin
      int sel0;
      sel0  = `FL.selections;
      r_min = 1e9;
      send(8'h02);  // not an opcode: FCS_B is high
      if (`FL.selections != sel0) fail("CS=0 transfer selected the flash");
      if (r_min < 39 || r_min > 41) fail($sformatf("SCK period %0t at DIV 0", r_min));
    end
    rd(6'h0C, st);
    if (st[1]) fail("CS=0 transfer counted as refused");
    // still reads right at 25 MHz
    read_bytes(8'h9F, 32'd0, 0, 0, 3);
    if ({buf8[0], buf8[1], buf8[2]} != 24'h20BB19) fail("JEDEC ID at 25 MHz");

    if (`FL.errs != 0) fail($sformatf("flash model errors %0d", `FL.errs));
    if (u_dut.u_startup.errs != 0) fail("STARTUPE3 pin-control errors");

    if (errors == 0) $display("ku5p_qspi_tb: PASS");
    else $display("ku5p_qspi_tb: FAIL %0d errors", errors);
    $finish;
  end

endmodule : ku5p_qspi_tb

`default_nettype wire
