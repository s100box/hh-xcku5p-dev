// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_tone_tb -- the sine-tone source: frequency, amplitude, strobe.
//
// Instance A runs a 20-clock sample period (fast). Every sample it emits is
// compared with a reference computed here from $sin (the documented
// formula, not the RTL's table): s(n) = floor(sine(n*inc) * amp / 65536).
// Checked:
//   - exact per-sample match for several inc / amp pairs, both channels,
//     including a mid-run change of inc and amp;
//   - frequency: inc = 0x0800_0000 repeats every 32 samples and flips sign
//     at 16; inc = 0x0555_5555 (1 kHz at 48 kHz) has 100 rising zero
//     crossings in 4800 samples;
//   - amplitude: the peak over a period is 16383 at amp 0x8000 and 32766
//     at amp 0xFFFF; amp 0 is silence;
//   - mute_l / mute_r zero only their channel; en = 0 zeroes both and
//     restarts the phase at 0;
//   - one sample per strobe (the output changes only on sample_stb).
// Instance B runs the 720p divider (1546 + 224/256) beside hh-hdmi's
// hdmi_audio_src with the same inputs and reset: sample_stb must equal that
// module's internal audio_en on every clock, and 256 samples must take
// exactly 396,000 clocks (1546.875 x 256).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_tone_tb;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic   rst_n = 1'b0;

  integer errors = 0;

  // ---- instance A ------------------------------------------------------------
  logic en = 1'b1, mute_l = 1'b0, mute_r = 1'b0;
  logic [31:0] inc_l = 32'h0800_0000, inc_r = 32'h0555_5555;
  logic [15:0] amp_l = 16'hFFFF, amp_r = 16'h8000;
  wire [15:0] a_l, a_r;
  wire stb;

  ku5p_tone dut (
      .clk       (clk),
      .rst_n     (rst_n),
      .div_max   (13'd20),
      .div_frac  (8'd0),
      .en        (en),
      .mute_l    (mute_l),
      .mute_r    (mute_r),
      .inc_l     (inc_l),
      .inc_r     (inc_r),
      .amp_l     (amp_l),
      .amp_r     (amp_r),
      .audio_l   (a_l),
      .audio_r   (a_r),
      .sample_stb(stb)
  );

  // ---- reference -----------------------------------------------------------------
  function automatic integer q_ref(input integer i);
    return $rtoi($floor(32767.0 * $sin(2.0 * 3.14159265358979323846 * (i + 0.5) / 1024.0) + 0.5));
  endfunction
  function automatic integer sine_ref(input logic [31:0] p);
    integer i, m;
    i = p[29:22];
    if (p[30]) i = 255 - i;
    m = q_ref(i);
    return p[31] ? -m : m;
  endfunction
  function automatic integer samp_ref(input logic [31:0] p, input integer amp);
    longint prod;
    prod = longint'(sine_ref(p)) * longint'(amp);
    return integer'(prod >>> 16);  // floor: arithmetic shift of a signed value
  endfunction

  // Reference phases, advanced on every strobe while en = 1.
  logic [31:0] rph_l = 32'd0, rph_r = 32'd0;
  logic check = 1'b0;
  integer nsamp = 0, mism = 0;
  // The value emitted at a strobe is visible from the next clock.
  logic stb_q = 1'b0;
  integer exp_l, exp_r;
  always @(posedge clk) begin
    stb_q <= stb;
    if (!rst_n || !en) begin
      rph_l <= 32'd0;
      rph_r <= 32'd0;
      if (stb) begin
        exp_l = 0;
        exp_r = 0;
      end
    end else if (stb) begin
      exp_l = mute_l ? 0 : samp_ref(rph_l, amp_l);
      exp_r = mute_r ? 0 : samp_ref(rph_r, amp_r);
      rph_l <= rph_l + inc_l;
      rph_r <= rph_r + inc_r;
    end
  end
  always @(negedge clk) begin
    if (check && stb_q) begin
      nsamp = nsamp + 1;
      if ($signed(a_l) != exp_l || $signed(a_r) != exp_r) begin
        if (mism < 5)
          $display(
              "ku5p_tone_tb: FAIL sample %0d: got %0d/%0d, expected %0d/%0d",
              nsamp,
              $signed(
                  a_l
              ),
              $signed(
                  a_r
              ),
              exp_l,
              exp_r
          );
        mism = mism + 1;
      end
    end
  end

  // Output may change only on the clock after a strobe (or on en/reset).
  logic [15:0] last_l, last_r;
  integer spurious = 0;
  always @(negedge clk) begin
    if (rst_n && en && !stb_q && (a_l !== last_l || a_r !== last_r)) spurious = spurious + 1;
    last_l = a_l;
    last_r = a_r;
  end

  // Collect samples of both channels for the frequency / amplitude checks.
  localparam int NBUF = 4800;
  integer buf_l[NBUF], buf_r[NBUF];
  integer nbuf = 0;
  logic   collect = 1'b0;
  always @(negedge clk) begin
    if (collect && stb_q && nbuf < NBUF) begin
      buf_l[nbuf] = $signed(a_l);
      buf_r[nbuf] = $signed(a_r);
      nbuf        = nbuf + 1;
    end
  end

  task automatic samples(input integer n);
    repeat (n) begin
      @(posedge clk);
      while (!stb) @(posedge clk);
    end
    @(posedge clk);
    @(negedge clk);
  endtask

  task automatic fail(input string msg);
    $display("ku5p_tone_tb: FAIL %s", msg);
    errors = errors + 1;
  endtask

  // ---- instance B: the real divider beside hdmi_audio_src --------------------------
  wire b_stb;
  wire [15:0] b_l, b_r;
  wire [ 23:0] b_hdr;
  wire [223:0] b_subs;
  ku5p_tone u_b (
      .clk       (clk),
      .rst_n     (rst_n),
      .div_max   (13'd1546),
      .div_frac  (8'd224),
      .en        (1'b1),
      .mute_l    (1'b0),
      .mute_r    (1'b0),
      .inc_l     (32'h0555_5555),
      .inc_r     (32'h0800_0000),
      .amp_l     (16'h2000),
      .amp_r     (16'h2000),
      .audio_l   (b_l),
      .audio_r   (b_r),
      .sample_stb(b_stb)
  );
  hdmi_audio_src #(
      .CLK_PIX_HZ(74_250_000)
  ) u_src (
      .clk_pix        (clk),
      .rst_n          (rst_n),
      .audio_l        (b_l),
      .audio_r        (b_r),
      .aud_rate       (2'd0),
      .aud_depth      (2'd0),
      .vic            (8'd4),
      .aud_div_max_i  (13'd1546),
      .aud_div_frac_i (8'd224),
      .packet_enable  (1'b0),
      .counter        (5'd0),
      .video_field_end(1'b0),
      .header         (b_hdr),
      .subs           (b_subs)
  );

  integer b_mismatch = 0, b_strobes = 0;
  longint b_first = -1, b_256th = -1, clocks = 0;
  always @(posedge clk) begin
    if (rst_n) begin
      clocks = clocks + 1;
      if (b_stb !== u_src.audio_en) b_mismatch = b_mismatch + 1;
      if (b_stb) begin
        if (b_strobes == 0) b_first = clocks;
        if (b_strobes == 256) b_256th = clocks;
        b_strobes = b_strobes + 1;
      end
    end
  end

  // ---- sequence ------------------------------------------------------------------
  integer i, peak, zc;
  initial begin
    repeat (4) @(posedge clk);
    rst_n <= 1'b1;
    check = 1'b1;

    // Exact reference match, then frequency/amplitude on collected samples.
    samples(3);
    collect = 1'b1;
    samples(128);
    collect = 1'b0;
    // L: inc 2^27 -> period 32, sign flip at 16 (+/-1 for the floor).
    for (i = 0; i + 32 < nbuf; i++) begin
      if (buf_l[i+32] != buf_l[i]) begin
        fail($sformatf("L not periodic at 32 (sample %0d)", i));
        break;
      end
      if (buf_l[i+16] + buf_l[i] > 0 || buf_l[i+16] + buf_l[i] < -1) begin
        fail($sformatf("L not antisymmetric at 16 (sample %0d: %0d %0d)", i, buf_l[i], buf_l[i+16]
             ));
        break;
      end
    end
    peak = 0;
    for (i = 0; i < nbuf; i++) if (buf_l[i] > peak) peak = buf_l[i];
    if (peak != 32766) fail($sformatf("L peak %0d at amp 0xFFFF, expected 32766", peak));
    peak = 0;
    for (i = 0; i < nbuf; i++) if (buf_r[i] > peak) peak = buf_r[i];
    if (peak < 16300 || peak > 16383)
      fail($sformatf("R peak %0d at amp 0x8000, expected <= 16383", peak));

    // 1 kHz: 4800 samples = 0.1 s = 100 cycles. Restart the phase (en low)
    // so the samples land on multiples of 7.5 degrees, 90 among them.
    inc_l = 32'h0555_5555;
    amp_l = 16'h8000;
    en <= 1'b0;
    repeat (3) @(posedge clk);
    en <= 1'b1;
    nbuf    = 0;
    collect = 1'b1;
    samples(NBUF + 2);
    collect = 1'b0;
    zc      = 0;
    for (i = 1; i < nbuf; i++) if (buf_l[i-1] < 0 && buf_l[i] >= 0) zc = zc + 1;
    if (zc < 99 || zc > 100)
      fail($sformatf("1 kHz: %0d rising zero crossings in 4800 samples, expected 100", zc));
    peak = 0;
    for (i = 0; i < nbuf; i++) if (buf_l[i] > peak) peak = buf_l[i];
    if (peak != 16383) fail($sformatf("L peak %0d at amp 0x8000, expected 16383", peak));

    // Changes mid-run keep matching the reference; odd values.
    inc_l = 32'h1234_5679;
    inc_r = 32'hFEDC_BA98;
    amp_l = 16'h7ABC;
    amp_r = 16'h0001;
    samples(200);

    // Silence: amp 0, then the mutes, then en.
    amp_l   = 16'h0000;
    amp_r   = 16'h4000;
    inc_r   = 32'h0800_0000;  // 1.5 kHz: a whole cycle in 32 samples
    nbuf    = 0;
    collect = 1'b1;
    samples(40);
    collect = 1'b0;
    for (i = 0; i < nbuf; i++)
    if (buf_l[i] != 0) begin
      fail("amp 0 is not silent");
      break;
    end
    amp_l   = 16'hFFFF;
    mute_l  = 1'b1;
    nbuf    = 0;
    collect = 1'b1;
    samples(40);
    collect = 1'b0;
    for (i = 0; i < nbuf; i++)
    if (buf_l[i] != 0) begin
      fail("mute_l is not silent");
      break;
    end
    peak = 0;
    for (i = 0; i < nbuf; i++) if (buf_r[i] > peak) peak = buf_r[i];
    if (peak < 8000) fail("mute_l silenced R too");
    mute_l  = 1'b0;
    mute_r  = 1'b1;
    nbuf    = 0;
    collect = 1'b1;
    samples(40);
    collect = 1'b0;
    for (i = 0; i < nbuf; i++)
    if (buf_r[i] != 0) begin
      fail("mute_r is not silent");
      break;
    end
    mute_r = 1'b0;
    @(posedge clk);
    en <= 1'b0;
    repeat (100) @(posedge clk);
    if (a_l !== 16'd0 || a_r !== 16'd0) fail("en = 0 does not silence");
    if (dut.ph_l !== 32'd0) fail("en = 0 does not reset the phase");
    en <= 1'b1;
    samples(64);  // the reference restarted at phase 0 too

    // Instance B has been running all along; let it reach 300 samples.
    while (b_strobes < 300) @(posedge clk);
    check = 1'b0;

    if (mism != 0) fail($sformatf("%0d of %0d samples differ from the reference", mism, nsamp));
    if (nsamp < 5000) fail($sformatf("only %0d samples checked", nsamp));
    if (spurious != 0) fail($sformatf("output changed %0d times without a strobe", spurious));
    if (b_mismatch != 0)
      fail($sformatf("sample_stb differs from hdmi_audio_src's audio_en on %0d clocks", b_mismatch
           ));
    if (b_256th - b_first != 396000)
      fail($sformatf(
           "256 samples took %0d clocks, expected 396000 (1546.875 each)", b_256th - b_first));

    if (errors == 0)
      $display(
          "ku5p_tone_tb: PASS (%0d samples bit-exact vs $sin reference; ",
          nsamp,
          "1 kHz = 100 cycles/0.1 s; strobe = audio_en, 256 samples = 396000 clocks)"
      );
    else $display("ku5p_tone_tb: FAIL %0d error(s)", errors);
    $finish;
  end

endmodule

`default_nettype wire
