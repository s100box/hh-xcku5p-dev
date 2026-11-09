// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_bus_arb_tb -- two masters through the arbiter to a bench slave.
//
// Each request's address carries who issued it, which command it belongs
// to, whether it is the command's last word, and whether the slave should
// flag a timeout for it. The slave acks after a random 1-6 cycles with data
// derived from the address. Checked:
//   - the grant rises the cycle after lock and falls the cycle after lock
//     drops; only one grant is ever high;
//   - every request reaches the slave with its own address and write data,
//     and the ack (with the right data) goes back to the issuing master only;
//   - the timeout flag reaches only the owner, only with its ack;
//   - a command is never interleaved with the other master's requests;
//   - with both masters re-locking at once, the grants strictly alternate;
//   - a master that drops lock with its request outstanding keeps the bus
//     until the ack, and the other master is not granted before it;
//   - a random soak of both masters with random gaps and lengths; the slave
//     never sees a second request before its ack, and sees exactly as many
//     requests as the masters get acks.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_bus_arb_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst_n = 1'b0;

  logic [1:0] lock = 2'b00;
  wire [1:0] gnt;
  logic [1:0] req = 2'b00;
  logic [1:0] we = 2'b00;
  logic [23:0] addr[2];
  logic [31:0] wdata[2];
  wire [1:0] ack;
  wire [31:0] rdata[2];
  wire [1:0] tout;

  wire s_req, s_we, s_ack_w, s_to_w;
  wire  [23:0] s_addr;
  wire  [31:0] s_wdata;
  logic        s_ack = 1'b0;
  logic [31:0] s_rdata = 32'd0;
  logic        s_to = 1'b0;

  ku5p_bus_arb dut (
      .clk       (clk),
      .rst_n     (rst_n),
      .m0_lock   (lock[0]),
      .m0_gnt    (gnt[0]),
      .m0_req    (req[0]),
      .m0_we     (we[0]),
      .m0_addr   (addr[0]),
      .m0_wdata  (wdata[0]),
      .m0_ack    (ack[0]),
      .m0_rdata  (rdata[0]),
      .m0_timeout(tout[0]),
      .m1_lock   (lock[1]),
      .m1_gnt    (gnt[1]),
      .m1_req    (req[1]),
      .m1_we     (we[1]),
      .m1_addr   (addr[1]),
      .m1_wdata  (wdata[1]),
      .m1_ack    (ack[1]),
      .m1_rdata  (rdata[1]),
      .m1_timeout(tout[1]),
      .s_req     (s_req),
      .s_we      (s_we),
      .s_addr    (s_addr),
      .s_wdata   (s_wdata),
      .s_ack     (s_ack),
      .s_rdata   (s_rdata),
      .s_timeout (s_to)
  );

  integer errors = 0;
  task automatic fail(input string msg);
    errors = errors + 1;
    $display("  ERROR @%0t: %s", $time, msg);
  endtask

  // ---- address encoding ----------------------------------------------------
  // [23] master, [22] last word, [21] flag a timeout, [20:12] command seq,
  // [11:2] word index
  function automatic logic [23:0] mkaddr(input int m, input int last, input int to, input int seq,
                                         input int w);
    return {1'(m), 1'(last), 1'(to), 9'(seq), 10'(w), 2'b00};
  endfunction

  // ---- slave ---------------------------------------------------------------
  integer        slave_lat = -1;  // -1 = random 1..6
  logic          open = 1'b0;  // a command is in progress at the slave
  logic          open_m = 1'b0;
  integer        s_cd = 0;
  integer        nslave = 0;
  logic          s_pend = 1'b0;
  logic   [23:0] s_hold_addr;
  // command order at the slave, for the alternation check
  integer        order                                                 [256];
  integer        norder = 0;

  always @(posedge clk) begin
    s_ack <= 1'b0;
    s_to  <= 1'b0;
    if (s_req) begin
      nslave = nslave + 1;
      if (s_pend) fail("second request before ack");
      if (open && s_addr[23] != open_m) fail("commands interleaved");
      if (!open) begin
        order[norder] = s_addr[23];
        norder        = norder + 1;
      end
      open   = !s_addr[22];
      open_m = s_addr[23];
      if (s_we && s_wdata != {8'hEE, s_addr}) fail("write data does not match its address");
      s_pend      = 1'b1;
      s_hold_addr = s_addr;
      s_cd        = (slave_lat < 0) ? 1 + $urandom_range(0, 5) : slave_lat;
    end
    if (s_pend) begin
      if (s_cd == 1) begin
        s_ack   <= 1'b1;
        s_to    <= s_hold_addr[21];
        s_rdata <= {8'h5A, s_hold_addr};
        s_pend = 1'b0;
        s_cd   = 0;
      end else begin
        s_cd = s_cd - 1;
      end
    end
  end

  // Never two grants; timeout only with ack.
  always @(negedge clk) begin
    if (gnt == 2'b11) fail("both granted");
    if (tout[0] && !ack[0]) fail("m0 timeout without ack");
    if (tout[1] && !ack[1]) fail("m1 timeout without ack");
  end

  // ---- master BFM ----------------------------------------------------------
  integer nack[2];
  integer seqn[2];

  // Acks must only come to a master with a request outstanding. Sampled at
  // the posedge, i.e. the values of the cycle just ending.
  logic [1:0] mpend = 2'b00;
  always @(posedge clk) begin
    for (int m = 0; m < 2; m++) begin
      if (ack[m]) begin
        if (!mpend[m]) fail($sformatf("m%0d got an ack it did not ask for", m));
        mpend[m] = 1'b0;
      end
      if (req[m]) mpend[m] = 1'b1;
    end
  end

  task automatic command(input int m, input int nw, input int to_word, input bit drop_early);
    logic [23:0] a;
    int w;
    seqn[m] = seqn[m] + 1;
    @(negedge clk);
    lock[m] = 1'b1;
    @(negedge clk);
    while (!gnt[m]) @(negedge clk);
    for (w = 0; w < nw; w++) begin
      a        = mkaddr(m, w == nw - 1, w == to_word, seqn[m], w);
      req[m]   = 1'b1;
      we[m]    = w[0];
      addr[m]  = a;
      wdata[m] = {8'hEE, a};
      @(negedge clk);
      req[m] = 1'b0;
      if (drop_early && w == nw - 1) lock[m] = 1'b0;
      while (!ack[m]) begin
        @(negedge clk);
      end
      nack[m] = nack[m] + 1;
      if (rdata[m] != {8'h5A, a}) fail($sformatf("m%0d rdata %h for %h", m, rdata[m], a));
      if (tout[m] != (w == to_word))
        fail($sformatf("m%0d timeout flag %b on word %0d", m, tout[m], w));
      @(negedge clk);
    end
    lock[m] = 1'b0;
  endtask

  integer i;
  integer t_ack0, t_gnt1;

  // A master waiting for a grant or an ack that never comes would hang.
  initial begin
    #5_000_000;
    $display("ku5p_bus_arb_tb: FAIL watchdog: the bench hung (%0d errors before)", errors);
    $finish;
  end

  initial begin
    addr[0]  = 0;
    addr[1]  = 0;
    wdata[0] = 0;
    wdata[1] = 0;
    nack[0]  = 0;
    nack[1]  = 0;
    seqn[0]  = 0;
    seqn[1]  = 0;
    repeat (3) @(negedge clk);
    rst_n = 1'b1;
    @(negedge clk);

    // Grant timing.
    lock[1] = 1'b1;
    @(negedge clk);
    if (gnt != 2'b10) fail("grant not the cycle after lock");
    lock[1] = 1'b0;
    @(negedge clk);
    if (gnt != 2'b00) fail("grant not released the cycle after lock fell");

    // One master alone, with a timeout on word 2.
    command(0, 5, 2, 1'b0);
    command(1, 3, -1, 1'b0);

    // Both at once, back to back: strict alternation.
    norder = 0;
    fork
      begin
        for (int k = 0; k < 8; k++) command(0, 3, k % 3, 1'b0);
      end
      begin
        for (int k = 0; k < 8; k++) command(1, 2, -1, 1'b0);
      end
    join
    for (i = 0; i < norder; i++)
    if (order[i] != (i % 2))
      fail($sformatf("grant order %0d at %0d: not alternating", order[i], i));
    if (norder != 16) fail($sformatf("%0d commands, want 16", norder));

    // Lock dropped with the request outstanding: the bus stays with m0 until
    // its ack, and m1 (waiting) is granted only after.
    slave_lat = 20;
    t_ack0    = -1;
    t_gnt1    = -1;
    fork
      command(0, 1, -1, 1'b1);
      begin
        repeat (3) @(negedge clk);
        lock[1] = 1'b1;
        for (int c = 0; c < 60; c++) begin
          @(negedge clk);
          if (ack[0] && t_ack0 < 0) t_ack0 = c;
          if (gnt[1] && t_gnt1 < 0) t_gnt1 = c;
        end
        lock[1] = 1'b0;
      end
    join
    if (t_ack0 < 0 || t_gnt1 < 0 || t_gnt1 <= t_ack0)
      fail($sformatf("early lock drop: m0 ack at %0d, m1 grant at %0d", t_ack0, t_gnt1));
    slave_lat = -1;
    repeat (3) @(negedge clk);

    // Random soak.
    fork
      begin
        for (int k = 0; k < 150; k++) begin
          repeat ($urandom_range(0, 7)) @(negedge clk);
          command(0, $urandom_range(1, 9), $urandom_range(0, 12), 1'b0);
        end
      end
      begin
        for (int k = 0; k < 150; k++) begin
          repeat ($urandom_range(0, 7)) @(negedge clk);
          command(1, $urandom_range(1, 9), $urandom_range(0, 12), 1'b0);
        end
      end
    join

    repeat (10) @(negedge clk);
    if (nslave != nack[0] + nack[1])
      fail($sformatf("slave saw %0d, masters acked %0d", nslave, nack[0] + nack[1]));

    if (errors == 0) $display("ku5p_bus_arb_tb: PASS");
    else $display("ku5p_bus_arb_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
