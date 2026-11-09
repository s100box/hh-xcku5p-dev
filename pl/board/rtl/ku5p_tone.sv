// SPDX-License-Identifier: MIT OR Apache-2.0
// SPDX-FileCopyrightText: 2026 Howard M. Harte
//-----------------------------------------------------------------------------
// ku5p_tone -- a stereo 16-bit sine-tone source for the HDMI audio islands.
//
// Runs in the pixel clock beside hh-hdmi's hdmi_encoder. The encoder's audio
// source (hdmi_audio_src) samples audio_l/audio_r on an internal clock
// enable, audio_en, made by a fractional divider: the period alternates
// between div_max and div_max + 1 pixel clocks under an 8-bit accumulator of
// div_frac, averaging div_max + div_frac/256 (1546 + 224/256 = 1546.875 =
// 74.25 MHz / 48 kHz). audio_en is not a port, so this module repeats that
// divider register for register. Given the same clock, the same reset and
// the same div_max/div_frac, sample_stb is high in exactly the cycles
// audio_en is. On that edge the encoder latches the sample already on
// audio_l/audio_r and this module replaces it with the next one, so every
// sample is sent exactly once, one sample period after it was made.
//
// Sample n (n = 0 at the first sample_stb after reset or after en rises)
// is, per channel,
//     s(n)      = floor( sine(phase(n)) * amp / 65536 )
//     phase(n)  = n * inc  (mod 2^32)
//     sine(p)   = +/- Q[i], quarter-wave table of 256 entries,
//                 Q[i] = round(32767 * sin(2*pi*(i + 0.5) / 1024)),
//                 i = p[29:22] (mirrored, ~p[29:22], when p[30] = 1),
//                 negative when p[31] = 1.
// So the tone is 48 kHz * inc / 2^32 (0x0555_5555 = 1 kHz to 11 uHz;
// 0x0800_0000 = exactly 1.5 kHz), the peak is Q[255] * amp / 65536
// (amp 0xFFFF gives +32766 / -32767), and 0x8000_0000 of phase is an exact
// sign flip. inc and amp may change at any time; a change reaches the next
// sample.
//
//   en = 0      phase held at 0, both outputs 0 (silence)
//   mute_l/_r   that output 0; its phase keeps running
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ku5p_tone (
    input wire logic        clk,      // the encoder's pixel clock
    input wire logic        rst_n,    // the encoder's reset
    input wire logic [12:0] div_max,  // = the encoder's aud_div_max
    input wire logic [ 7:0] div_frac, // = the encoder's aud_div_frac

    input wire logic        en,
    input wire logic        mute_l,
    input wire logic        mute_r,
    input wire logic [31:0] inc_l,
    input wire logic [31:0] inc_r,
    input wire logic [15:0] amp_l,
    input wire logic [15:0] amp_r,

    output logic [15:0] audio_l,
    output logic [15:0] audio_r,
    output logic        sample_stb
);

  // ---- the 48 kHz strobe: hdmi_audio_src's divider, register for register --
  logic [12:0] div_cnt, div_thr_m1;
  logic [8:0] frac_acc;
  always_ff @(posedge clk) begin
    if (!rst_n) frac_acc <= 9'd0;
    else if (sample_stb) frac_acc <= {1'b0, frac_acc[7:0]} + {1'b0, div_frac};
  end
  always_ff @(posedge clk) div_thr_m1 <= div_max - 13'd2 + {12'd0, frac_acc[8]};
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      div_cnt    <= 13'd0;
      sample_stb <= 1'b0;
    end else begin
      div_cnt    <= sample_stb ? 13'd0 : div_cnt + 13'd1;
      sample_stb <= ~sample_stb && (div_cnt == div_thr_m1);
    end
  end

  // ---- quarter-wave sine ----------------------------------------------------
  function automatic logic [14:0] qsin(input logic [7:0] i);
    logic [14:0] q;
    case (i)
      8'd0: q = 15'd101;
      8'd1: q = 15'd302;
      8'd2: q = 15'd503;
      8'd3: q = 15'd704;
      8'd4: q = 15'd905;
      8'd5: q = 15'd1106;
      8'd6: q = 15'd1307;
      8'd7: q = 15'd1507;
      8'd8: q = 15'd1708;
      8'd9: q = 15'd1909;
      8'd10: q = 15'd2110;
      8'd11: q = 15'd2310;
      8'd12: q = 15'd2511;
      8'd13: q = 15'd2711;
      8'd14: q = 15'd2911;
      8'd15: q = 15'd3112;
      8'd16: q = 15'd3312;
      8'd17: q = 15'd3512;
      8'd18: q = 15'd3712;
      8'd19: q = 15'd3911;
      8'd20: q = 15'd4111;
      8'd21: q = 15'd4310;
      8'd22: q = 15'd4509;
      8'd23: q = 15'd4708;
      8'd24: q = 15'd4907;
      8'd25: q = 15'd5106;
      8'd26: q = 15'd5305;
      8'd27: q = 15'd5503;
      8'd28: q = 15'd5701;
      8'd29: q = 15'd5899;
      8'd30: q = 15'd6096;
      8'd31: q = 15'd6294;
      8'd32: q = 15'd6491;
      8'd33: q = 15'd6688;
      8'd34: q = 15'd6885;
      8'd35: q = 15'd7081;
      8'd36: q = 15'd7277;
      8'd37: q = 15'd7473;
      8'd38: q = 15'd7669;
      8'd39: q = 15'd7864;
      8'd40: q = 15'd8059;
      8'd41: q = 15'd8254;
      8'd42: q = 15'd8448;
      8'd43: q = 15'd8642;
      8'd44: q = 15'd8836;
      8'd45: q = 15'd9030;
      8'd46: q = 15'd9223;
      8'd47: q = 15'd9416;
      8'd48: q = 15'd9608;
      8'd49: q = 15'd9800;
      8'd50: q = 15'd9992;
      8'd51: q = 15'd10183;
      8'd52: q = 15'd10374;
      8'd53: q = 15'd10564;
      8'd54: q = 15'd10754;
      8'd55: q = 15'd10944;
      8'd56: q = 15'd11133;
      8'd57: q = 15'd11322;
      8'd58: q = 15'd11511;
      8'd59: q = 15'd11699;
      8'd60: q = 15'd11886;
      8'd61: q = 15'd12074;
      8'd62: q = 15'd12260;
      8'd63: q = 15'd12446;
      8'd64: q = 15'd12632;
      8'd65: q = 15'd12817;
      8'd66: q = 15'd13002;
      8'd67: q = 15'd13187;
      8'd68: q = 15'd13370;
      8'd69: q = 15'd13554;
      8'd70: q = 15'd13736;
      8'd71: q = 15'd13919;
      8'd72: q = 15'd14101;
      8'd73: q = 15'd14282;
      8'd74: q = 15'd14462;
      8'd75: q = 15'd14643;
      8'd76: q = 15'd14822;
      8'd77: q = 15'd15001;
      8'd78: q = 15'd15180;
      8'd79: q = 15'd15358;
      8'd80: q = 15'd15535;
      8'd81: q = 15'd15712;
      8'd82: q = 15'd15888;
      8'd83: q = 15'd16063;
      8'd84: q = 15'd16238;
      8'd85: q = 15'd16413;
      8'd86: q = 15'd16586;
      8'd87: q = 15'd16759;
      8'd88: q = 15'd16932;
      8'd89: q = 15'd17104;
      8'd90: q = 15'd17275;
      8'd91: q = 15'd17445;
      8'd92: q = 15'd17615;
      8'd93: q = 15'd17784;
      8'd94: q = 15'd17953;
      8'd95: q = 15'd18121;
      8'd96: q = 15'd18288;
      8'd97: q = 15'd18454;
      8'd98: q = 15'd18620;
      8'd99: q = 15'd18785;
      8'd100: q = 15'd18950;
      8'd101: q = 15'd19113;
      8'd102: q = 15'd19276;
      8'd103: q = 15'd19438;
      8'd104: q = 15'd19600;
      8'd105: q = 15'd19761;
      8'd106: q = 15'd19921;
      8'd107: q = 15'd20080;
      8'd108: q = 15'd20238;
      8'd109: q = 15'd20396;
      8'd110: q = 15'd20553;
      8'd111: q = 15'd20709;
      8'd112: q = 15'd20865;
      8'd113: q = 15'd21019;
      8'd114: q = 15'd21173;
      8'd115: q = 15'd21326;
      8'd116: q = 15'd21479;
      8'd117: q = 15'd21630;
      8'd118: q = 15'd21781;
      8'd119: q = 15'd21930;
      8'd120: q = 15'd22079;
      8'd121: q = 15'd22227;
      8'd122: q = 15'd22375;
      8'd123: q = 15'd22521;
      8'd124: q = 15'd22667;
      8'd125: q = 15'd22812;
      8'd126: q = 15'd22956;
      8'd127: q = 15'd23099;
      8'd128: q = 15'd23241;
      8'd129: q = 15'd23382;
      8'd130: q = 15'd23522;
      8'd131: q = 15'd23662;
      8'd132: q = 15'd23801;
      8'd133: q = 15'd23938;
      8'd134: q = 15'd24075;
      8'd135: q = 15'd24211;
      8'd136: q = 15'd24346;
      8'd137: q = 15'd24480;
      8'd138: q = 15'd24613;
      8'd139: q = 15'd24746;
      8'd140: q = 15'd24877;
      8'd141: q = 15'd25007;
      8'd142: q = 15'd25137;
      8'd143: q = 15'd25265;
      8'd144: q = 15'd25393;
      8'd145: q = 15'd25519;
      8'd146: q = 15'd25645;
      8'd147: q = 15'd25770;
      8'd148: q = 15'd25893;
      8'd149: q = 15'd26016;
      8'd150: q = 15'd26138;
      8'd151: q = 15'd26259;
      8'd152: q = 15'd26378;
      8'd153: q = 15'd26497;
      8'd154: q = 15'd26615;
      8'd155: q = 15'd26732;
      8'd156: q = 15'd26848;
      8'd157: q = 15'd26962;
      8'd158: q = 15'd27076;
      8'd159: q = 15'd27189;
      8'd160: q = 15'd27300;
      8'd161: q = 15'd27411;
      8'd162: q = 15'd27521;
      8'd163: q = 15'd27629;
      8'd164: q = 15'd27737;
      8'd165: q = 15'd27843;
      8'd166: q = 15'd27949;
      8'd167: q = 15'd28053;
      8'd168: q = 15'd28157;
      8'd169: q = 15'd28259;
      8'd170: q = 15'd28360;
      8'd171: q = 15'd28460;
      8'd172: q = 15'd28560;
      8'd173: q = 15'd28658;
      8'd174: q = 15'd28755;
      8'd175: q = 15'd28850;
      8'd176: q = 15'd28945;
      8'd177: q = 15'd29039;
      8'd178: q = 15'd29131;
      8'd179: q = 15'd29223;
      8'd180: q = 15'd29313;
      8'd181: q = 15'd29403;
      8'd182: q = 15'd29491;
      8'd183: q = 15'd29578;
      8'd184: q = 15'd29664;
      8'd185: q = 15'd29749;
      8'd186: q = 15'd29832;
      8'd187: q = 15'd29915;
      8'd188: q = 15'd29997;
      8'd189: q = 15'd30077;
      8'd190: q = 15'd30156;
      8'd191: q = 15'd30234;
      8'd192: q = 15'd30311;
      8'd193: q = 15'd30387;
      8'd194: q = 15'd30462;
      8'd195: q = 15'd30535;
      8'd196: q = 15'd30607;
      8'd197: q = 15'd30679;
      8'd198: q = 15'd30749;
      8'd199: q = 15'd30818;
      8'd200: q = 15'd30885;
      8'd201: q = 15'd30952;
      8'd202: q = 15'd31017;
      8'd203: q = 15'd31082;
      8'd204: q = 15'd31145;
      8'd205: q = 15'd31206;
      8'd206: q = 15'd31267;
      8'd207: q = 15'd31327;
      8'd208: q = 15'd31385;
      8'd209: q = 15'd31442;
      8'd210: q = 15'd31498;
      8'd211: q = 15'd31553;
      8'd212: q = 15'd31607;
      8'd213: q = 15'd31659;
      8'd214: q = 15'd31710;
      8'd215: q = 15'd31760;
      8'd216: q = 15'd31809;
      8'd217: q = 15'd31857;
      8'd218: q = 15'd31903;
      8'd219: q = 15'd31949;
      8'd220: q = 15'd31993;
      8'd221: q = 15'd32036;
      8'd222: q = 15'd32077;
      8'd223: q = 15'd32118;
      8'd224: q = 15'd32157;
      8'd225: q = 15'd32195;
      8'd226: q = 15'd32232;
      8'd227: q = 15'd32267;
      8'd228: q = 15'd32302;
      8'd229: q = 15'd32335;
      8'd230: q = 15'd32367;
      8'd231: q = 15'd32397;
      8'd232: q = 15'd32427;
      8'd233: q = 15'd32455;
      8'd234: q = 15'd32482;
      8'd235: q = 15'd32508;
      8'd236: q = 15'd32533;
      8'd237: q = 15'd32556;
      8'd238: q = 15'd32578;
      8'd239: q = 15'd32599;
      8'd240: q = 15'd32619;
      8'd241: q = 15'd32637;
      8'd242: q = 15'd32655;
      8'd243: q = 15'd32671;
      8'd244: q = 15'd32685;
      8'd245: q = 15'd32699;
      8'd246: q = 15'd32711;
      8'd247: q = 15'd32722;
      8'd248: q = 15'd32732;
      8'd249: q = 15'd32741;
      8'd250: q = 15'd32748;
      8'd251: q = 15'd32755;
      8'd252: q = 15'd32759;
      8'd253: q = 15'd32763;
      8'd254: q = 15'd32766;
      8'd255: q = 15'd32767;
      default: q = 15'd0;
    endcase
    return q;
  endfunction

  function automatic logic signed [15:0] sine(input logic [31:0] p);
    logic [14:0] m;
    m = qsin(p[30] ? ~p[29:22] : p[29:22]);
    return p[31] ? -$signed({1'b0, m}) : $signed({1'b0, m});
  endfunction

  // ---- phase, then two pipeline stages (table, scale) between samples -------
  // The next sample is recomputed every clock from the current phase; the
  // phase moves only on sample_stb, 1546 clocks apart, so the two-stage
  // pipeline has long settled when the next strobe takes its result.
  logic [31:0] ph_l, ph_r;
  logic signed [15:0] sin_l, sin_r;
  logic signed [32:0] prod_l, prod_r;

  always_ff @(posedge clk) begin
    sin_l  <= sine(ph_l);
    sin_r  <= sine(ph_r);
    prod_l <= sin_l * $signed({1'b0, amp_l});
    prod_r <= sin_r * $signed({1'b0, amp_r});
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !en) begin
      ph_l    <= 32'd0;
      ph_r    <= 32'd0;
      audio_l <= 16'd0;
      audio_r <= 16'd0;
    end else if (sample_stb) begin
      ph_l    <= ph_l + inc_l;
      ph_r    <= ph_r + inc_r;
      audio_l <= mute_l ? 16'd0 : prod_l[31:16];
      audio_r <= mute_r ? 16'd0 : prod_r[31:16];
    end
  end

endmodule

`default_nettype wire
