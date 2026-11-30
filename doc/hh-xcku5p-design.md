# hh-xcku5p-dev design

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

For setup, build commands, and commit checks, see the [README](../README.md).
This document defines the design and its verification scope.

**Contents**

- [1. Purpose](#1-purpose)
- [2. Shared cores](#2-shared-cores)
- [3. Modules](#3-modules)
- [4. Clocks](#4-clocks)
- [5. Address map and registers](#5-address-map-and-registers)
- [6. Safety interlocks](#6-safety-interlocks)
- [7. Verification](#7-verification)
- [8. Hardware validation](#8-hardware-validation)

<a id="purpose"></a>
## 1. Purpose

`pl/board/` is a single bitstream that puts every piece of hardware on the
XCKU5P development board within reach of a PC: the 1 GB DDR4, the QSFP28
transceivers, HDMI video and audio, Gigabit Ethernet, the micro-SD card, the
configuration flash, the three I2C buses and their EEPROMs, the barometer,
the 1-Wire temperature probe, the on-die SYSMON, the fan and buzzer, the LEDs,
keys and DIP switch, the four PMODs, and every reference clock on the board.

The FPGA has no processor, and the design adds none. Every peripheral is a
slave on one 32-bit register bus, and the PC reaches that bus through a small
binary protocol on **both** CP2105 USB-UART ports. The fabric does only what
has to happen at wire speed: the DDR4 BIST, the GTY PRBS generators and
checkers, the HDMI stream, the Ethernet MAC, the SD engine. The protocols
(EEPROM reads, the barometer's compensation, DHCP and ping) run on the PC in
[`../tools/ku5p.py`](../tools/README.md).

<a id="shared-cores-referenced-in-place"></a>
<a id="2-shared-cores-referenced-in-place"></a>
## 2. Shared cores

Nothing is copied from a sibling repository; `pl/board/sources.tcl` and the bench
`.f` files reach them by relative path. The top-level
[README](../README.md#sibling-repositories) says where to check them out.

| Core | From | Used for |
|---|---|---|
| `uart_baud_dds`, `uart_rx_core`, `uart_tx_core` | `../hh-uart` | the two UART bridges |
| `hdmi_encoder`, `hdmi_packet`, `hdmi_audio_src`, `hdmi_channel` | `../hh-hdmi` | TMDS video with audio data islands; `ku5p_hdmi` sets the SPD InfoFrame to "hh" / "ku5p_board" |
| `hdmi_serializer_us` | `../hh-hdmi` | the UltraScale+ 10:1 serializer (10:8 gearbox into `OSERDESE3`) |
| `emac_core`, `emac_tx_engine`, `emac_rx_engine`, `emac_mdio`, `emac_gmii_xilinx` | `../hh-emac` | the Ethernet MAC and its GMII binding for this board |
| `hh_sdcard`, `sd_sd4`, `sd_spi`, `sdcard_clock_dds`, `sdcard_speed_auto` | `../hh-sdcard` | the micro-SD, run in native 4-bit mode |
| `ddr4_ku5p.tcl`, `ddr4_pins.xdc` | `ip/`, `xdc/` (this repository) | the board's DDR4 MIG, sourced in place so every design on this board gets the same controller |
| `qsfp_gty.tcl` | `ip/` (this repository) | the QSFP28 GTY core (Transceivers Wizard) |

<a id="modules"></a>
## 3. Modules

| Module | Role |
|---|---|
| `ku5p_board` | the top: clocks and reset, the two bridges, the bus, every slave, the frequency-counter channel map, the auto-mode LEDs |
| `ku5p_uart_bridge` | one CP2105 port to one bus master ([protocol](../pl/board/SPEC.md#the-uart-bridge-protocol)) |
| `ku5p_bus_arb` | grants the bus to one bridge for a whole command |
| `ku5p_bus_decode` | the address decoder, with the unmapped-address and timeout stickies |
| `ku5p_bus_cdc` | carries a bus request into another clock domain and the acknowledge back |
| `ku5p_freq_chan` | one frequency-counter channel, inside `ku5p_freq_bank` |
| `ku5p_gt_userclk` | one QSFP lane's RX user clock from its recovered clock, inside `ku5p_qsfp` |
| `ku5p_hdmi_clocks`, `ku5p_video_pattern`, `ku5p_tone` | the HDMI MMCMs, the test patterns and the sine tone, inside `ku5p_hdmi` |

Every other module is a bus slave, listed in the [address map](#address-map-and-registers).

<a id="block-notes"></a>
### 3.1 Block notes

Each block's register layout is in its module's header; these are the
mechanisms behind them.

**`ku5p_bus_cdc`.** A toggle handshake: `s_req` flips `req_tgl`; the far side
sees the flip through a two-flop synchronizer and issues a one-cycle `m_req`.
The slave's `m_ack` captures `m_rdata` and flips `ack_tgl`, which comes back
the same way. The address, write data and direction are held in `s_clk`
registers for the whole exchange (the bus contract already holds them until
`ack`), so the far side samples them only after the synchronized toggle says
they are stable, and read data is held in an `m_clk` register until the next
request. The decoder times a request out after 65,536 `s_clk` cycles, so a far
domain whose clock is dead (no Ethernet link, GTY in reset) cannot hang the
host. A request abandoned that way is still in flight here, so while it is, a
new request is not launched (the decoder times it out too), and its late
acknowledge is swallowed rather than taken as the answer to a later request.
Either reset clears both sides asynchronously, with release synchronized
separately to each clock; this also captures a reset pulse while a clock is
stopped, so the two toggle pairs always restart together. Resetting one side
alone would leave the toggles out of step, replaying the last request or
producing an acknowledge nobody asked for. A request abandoned by the reset is
never acknowledged; the decoder times it out. A stopped domain stays in reset
until its clock resumes and its two-stage release has completed.

**`ku5p_ddr4`.** With `UI_AW` 28 and `UI_DW` 256, `app_addr` counts 4-byte
device words: `app_addr = byte_address >> 2` with `[2:0] = 0`, so each command
moves one 32-byte BL8 beat, and the 1 GB wraps. Lane j of a beat
(`data[32j+31:32j]`) is the word at `beat_address + 4j`, little-endian;
`app_wdf_mask` is an active-high suppress, one bit per byte. A write command
and its data beat are presented together and each retires on its own ready;
neither stream may run more than one beat ahead, because a data beat pushed
ahead of its command can mispair the whole stream by one burst.

**`ku5p_eth`.** `emac_core`'s packet-RAM reads are registered, so every
byte-bus access is strobed for one cycle and captured on the next. The MDIO
registers are unconnected; the wrapper writes `PHY_STATE` (r `0x16`) = `0x05`
once after reset, so the emac's `STATUS[4]` follows the wrapper's `LINK`. The
frame counters are kept in the RX_CLK domain as Gray codes, so a stopped clock
freezes them. The AN straps and the reset timing (RTL8211E datasheet 7.16) are
in [ETH_HOST.md](../pl/board/ETH_HOST.md) section 8.

**`ku5p_freq_chan`.** The `meas_clk` side has no reset, because its clock may
not exist and a reset release would need it; every flop has an initial value
and the first gate edge starts a clean window. The gate crosses in through a
two-flop synchronizer, plus one more flop to see its falling edge. While it is
high the counter counts; when it falls, the count is copied to `latched` and
`tog` flips; while it is low the counter is held at 0. The counter is split so
it runs at the top of the ~420 MHz range: an 8-bit low part and a 24-bit high
part whose enable is a flop (`lo == 8'hFE` registered, "lo wraps at the next
edge"), so the long carry chain never sits behind a comparator in one cycle. In
`clk`, `tog` crosses through a two-flop synchronizer and each change publishes
`latched` into `hz` and advances `updates`. `latched` changes on the same
`meas_clk` edge as `tog`, so it has settled for at least the two synchronizer
cycles when it is sampled, and it does not change again for a whole gate
period: a quasi-static bus with no synchronizer, left untimed by the clock
groups. At every gate fall the channel checks whether a result arrived since
the previous one; if not, the clock is dead (or slower than the gate's low time
can catch), `hz` is set to 0 and `updates` stands still, so a clock that stops
reads 0 within two gate periods. The count is the `meas_clk` edges in
`GATE_CYCLES` of `clk`, +/-1 for the synchronizer's uncertainty at each gate
edge.

**`ku5p_hdmi` and `ku5p_hdmi_clocks`.** `OUT_EN` (Y16) switches 5 V to the
connector; HPD (AB16) arrives through an SN74LVC2G07 wired as a sink's would
be, so it reads 0 with or without a monitor, and the sink must support the
fixed format. The configuration bundle goes `clk` to `clk_pix` by toggle
handshake and is held while a copy is in flight, so it is never torn; `VID_EN`
is a synchronized level; a frame toggle comes back and is counted in `clk`;
lock, gearbox status and HPD are two-flop synchronized. A write reaches the
pixel domain within a few clocks, so a pattern change may split one frame. The
video chain is raster, `ku5p_video_pattern`, `hdmi_encoder` (1650 x 750,
H 1280/110/40/220, V 720/5/5/20, sync +/+, 10 data-island packets a line) and
four `hdmi_serializer_us` (D0 blue, D1 green, D2 red, the clock lane
`10'b1111100000`); the audio is `ku5p_tone` on the encoder's sample divider,
1546 + 224/256 pixel clocks = 48 kHz exactly. The two MMCMs share rising edges
every 80 VCO periods (4 pixel = 5 word = 20 bit); feedback is internal, since
nothing needs deskew, and each domain synchronizes `locked` itself. The top
buffers the 50 MHz pin once and shares that BUFG with the register clock's
MMCM.

**`ku5p_i2c`.** A bit is four phases of `PRESCALE+1` `clk` cycles: SCL low for
two (SDA changes after the first) and high for two (SDA sampled after the
first). 249 gives 100 kHz; 64 is the fastest that meets Fast-mode tLOW >=
1.3 us. START hold, repeated-START setup, STOP setup and bus-free time are two
phases. High phases count from SCL seen high, and bus-free from SDA seen high.
The inputs are two-flop synchronized. A transaction's commands go in one
bridge frame (CMD `0x04` to `CMD`) and the bytes read pop from `RXFIFO` in
another (CMD `0x03`). A random read is START, WRITE 0xA0, WRITE a, START,
WRITE 0xA1, READ+ACK x (n-1), READ+NACK, STOP; then wait for `BUSY` = 0, check
`NAK_SEEN`, `ARB_LOST` and `TIMEOUT`, and pop n bytes. After a page write,
ACK-poll (START, WRITE 0xA0, STOP) until `NAK` = 0.

**`ku5p_onewire`.** The DS18B20 on J11 is powered from 3.3 V, so there is no
strong pull-up. Standard-speed timing (Maxim AN126), in us: A 6, B 64, C 60,
D 10, E 9, F 55, G 0, H 480, I 70, J 410. Write 1: low A, release B. Write 0:
low C, release D. Read: low A, release E, sample, wait F. Reset: low H,
release I, sample presence, wait J. The line must be high before every slot
and reset; if it stays low for 1 ms, or is still low at the end of J, `STUCK`
sets, `PRESENCE` clears and the rest of the queue is discarded. A temperature
read: RESET, WRITE_BYTE 0xCC, 0x44; READ_BIT until 1 (at most 750 ms); RESET,
0xCC, 0xBE, READ_BYTE x 9; the CRC8 over all nine is 0 and
T = (int16)(b1:b0) / 16 degC.

**`ku5p_qsfp`.** The core (X0Y4..X0Y7) keeps the TX user clocking and the
reset controller. The cage's side-band lines are hard-wired or unconnected,
so no module can be identified. Near-end PMA loopback (`LOOPBACK` = 2) takes
the cage out of the path, which splits a failure between the silicon and the
channel; with no AC-coupling capacitors on the QSFP lines, the channel must be
an optical or active module. A `MULTI_RATE` build's core is generated at
10.3125 Gb/s on QPLL0, with QPLL1 as its secondary PLL at a 12.5 GHz VCO. A
`RATE_SEL` write resets QPLL1 and requires its lock (for the two lower rates),
rewrites each lane's rate-dependent attributes over the DRP read-modify-write
(so the rest of each word is kept), moves the lanes' PLL selects, and restarts
the core with `reset_all`. The attributes and values are the differences
between the Wizard's own cores at the three rates; the DRP addresses and
fields are UG578's Table C-2, each checked against the live 10.3125 Gb/s
values (`rate_field` in the RTL). 25.78125 Gb/s needs fractional QPLL0 and a
128-bit datapath, so it stays a build of its own, with `MULTI_RATE` = 0. The
DRP and the core's free-running clock run on `dclk` (25 MHz) because the
Wizard bounds the free-running clock by the user clock, 48.8 MHz at
3.125 Gb/s. Bus DRP transactions and rate requests cross to `dclk` as toggles,
and reset requests from the bus are stretched to 16 `clk` so `dclk` sees them.

**`ku5p_qspi`.** The flash pins are dedicated configuration pins, so the block
reaches them through `STARTUPE3`: USRCCLKO to CCLK, FCSBO to FCS_B, DO[0] to
D00 (MOSI), DI[1] from D01 (MISO), D02 (W#) and D03 (HOLD#/RESET#) driven
high. It is the device's only `STARTUPE3`. The warm-up after EOS runs at
6.25 MHz, with `STATUS.WARM` set meanwhile. A transfer's ack waits for the
byte's eighth clock, under 4,400 `clk` at `DIV` 255 including the half period
after FCS_B falls, so the host never polls. MISO is sampled on the `clk` edge
that raises SCK, half a period after launch, which must cover
USRCCLKO-to-CCLK, tCLQV and the D01 path: ample at the default 12.5 MHz,
marginal at 25 MHz. A byte with CS = 0 is eight dummy clocks. A refused opcode
leaves FCS_B high for the rest of that CS assertion. The allow-list refuses an
opcode nobody thought of too. It keeps out programs and erases (including 42
PROGRAM OTP, which is irreversible); the non-volatile settings the
configuration read depends on (01, B1, E3/E4, A6, 2C/28/29); and volatile
state that would break a PROGRAM_B reconfiguration (B7/E9, C5, 81, 61, E5, B9,
75/7A, 66/99). A lone WREN only sets WEL; WRDI clears it. JEDEC ID: CTRL=1,
DATA=0x9F, XFER x 3 (20 BB 18 = MT25QU128), CTRL=0. Read: CTRL=1, DATA=0x03
and a[23:16], a[15:8], a[7:0], XFER x n, CTRL=0.

**`ku5p_sd`.** Out of reset the engine is held, with SD_CLK low and CMD/DAT
released. With no card, INIT ends with `ERR_CODE` 1 within milliseconds;
`INIT_TIMEOUT_CYCLES` (3 s) is the backstop. The write unlock is spent by the
next WRITE request, performed or not, and by INIT.

**`ku5p_spi`.** A transfer's ack comes at most 4,096 `clk` after the request
at `DIV` 255, inside the decoder's timeout; `DIV` 2 is 16.7 MHz, and the part
allows 20. MOSI changes while SCLK is low and MISO is sampled at the rising
edge. The MS5607 commands, with CS = 1 around each: RESET 0x1E, then wait
2.8 ms. PROM word n: 0xA0 + 2n, XFER x 2 (word 7's low nibble is the CRC4,
AN520). Convert D1 0x40 + 2 x osr or D2 0x50 + 2 x osr (osr 0..4), wait up to
9.1 ms, then 0x00 and XFER x 3; a result of 0 means the conversion had not
finished.

**`ku5p_sysmon`.** The configuration written into the SYSMONE4:

| Register | Value | Meaning |
|---|---|---|
| 40h | 1000h | 16-sample averaging for the channels in 4Ah |
| 41h | 2FFEh | continuous sequence, alarms 0-6 off, calibration on, OT on |
| 42h | 2000h | ADCCLK = DCLK / 32 = 3.125 MHz (limit 5.2 MHz) |
| 43h | 000Fh | user-supply alarms off |
| 48h | 4701h | sequence: calibration, temperature, VCCINT, VCCAUX, VCCBRAM |
| 4Ah | 4700h | average all four |

The results are 16-bit codes with the top 10 bits significant: 00h
temperature, 01h VCCINT, 02h VCCAUX, 06h VCCBRAM; 20h-23h their maxima and
24h-27h their minima since configuration or a write to 03h (soft reset); 3Fh
flags. T degC = code x 509.3140064 / 65536 - 280.23087870 (internal
reference); V = code x 3.0 / 65536.

**`ku5p_tone`.** `hdmi_audio_src` samples `audio_l`/`audio_r` on an internal
clock enable, `audio_en`, made by a fractional divider: the period alternates
between `div_max` and `div_max + 1` pixel clocks under an 8-bit accumulator of
`div_frac`, averaging `div_max + div_frac/256` (1546 + 224/256 = 1546.875 =
74.25 MHz / 48 kHz). `ku5p_tone` repeats that divider, so every sample is sent
exactly once, one sample period after it was made.

**`ku5p_uart_bridge`.** The buffer keeps the bus free for the ~11 ms a
256-word frame takes to arrive. `uart_baud_dds` places each 16 x BAUD edge
within one `clk` of ideal, without accumulating; an integer divider from
100 MHz would give 892,857 baud.

<a id="clocks"></a>
## 4. Clocks

| Clock | Source | Frequency | Used by |
|---|---|---|---|
| `clk` | MMCM from U1 (50 MHz, E18) | 100 MHz | the register bus and every slave, the SD engine, the Ethernet MAC's bus side |
| `ui_clk` | the MIG, from X1 (100 MHz, T24/U24) | 200 MHz | the DDR4 BIST |
| pixel / word / bit | two cascaded MMCMs from U1: 50 → 27 MHz, then a 1485 MHz VCO | 74.25 / 92.8125 / 371.25 MHz | HDMI (720p60); one MMCM cannot make all three from 50 MHz, since the 1485 MHz VCO would need M = 148.5 (user guide [section 14](XCKU5P_User_Guide.md#14-hdmi-output) has the arithmetic) |
| GTY TX user clock | the QSFP core, from X2 (156.25 MHz, T7/T6) | 201.416 MHz at 25.78125 Gb/s; 161.133, 97.656 or 48.828 MHz at 10.3125, 6.25 or 3.125 Gb/s | every lane's transmitter: all four lanes send at one frequency |
| GTY RX user clocks | one per lane, from that lane's recovered clock (`ku5p_gt_userclk`) | the far end's line rate / user width | that lane's PRBS counters. Each lane can face a different board, so each runs on its own far end's clock; a lane with nothing plugged in clocks only itself |
| `dclk` | the register clock's MMCM, from U1 | 25 MHz | the QSFP core's DRP, its reset controller and `ku5p_qsfp`'s rate sequencer |
| GMII RX_CLK | the PHY | 125 MHz | the Ethernet engines; GTX_CLK is forwarded from it, so there is no transmit clock without a link |

The separate `ip/hdmi_native_tx.tcl` configuration targets native-mode
TX_BITSLICE output at 1080p60. It has met timing at 1,485 Mb/s per lane in a
consumer design, but its picture has not been confirmed on a sink. It is not
used by `ku5p_board`; that path still requires sink qualification on hardware.

Every crossing between these groups is a designed one (toggle handshakes,
Gray counters, synchronized levels), and `ku5p_board_timing.tcl` makes them
asynchronous groups. The HDMI clocks are a group of their own even though they
come from the same pin as `clk`. The pixel-to-word gearbox inside that group
stays timed, because it is only correct if it meets timing.

The register-bus CDC asserts reset asynchronously on both sides when either
domain resets. Each clock has its own two-stage synchronous reset release, so a
reset pulse is retained even while the other clock is stopped. Reset abandons
an in-flight request; the decoder times it out rather than receiving a stale
acknowledgment after restart.

SYSMON returns error bit 31 when its DRP access times out. It retains the
outstanding hardware transaction across a wrapper reset and rejects further
accesses until the late DRDY has drained, then accepts a fresh access. This
follows [UG580's DRP arbitration contract](https://docs.amd.com/api/khub/documents/DLdo8Aiuh9s2hefZMHZ9NQ/content):
another DEN must wait for the preceding DRDY. The wrapper leaves the primitive's
measurement/configuration state running during this recovery.

<a id="address-map-and-registers"></a>
## 5. Address map and registers

Byte addresses, 32-bit words. The full bit-level map of each block is in its
module's header comment (the Ethernet block's in
[`ETH_HOST.md`](../pl/board/ETH_HOST.md)), which is what the host tool is
written from.
[`board/SPEC.md`](../pl/board/SPEC.md#address-map-byte-addresses-24-bit) gives each
window's size.

| Base | Block | Module | What it gives the host |
|---|---|---|---|
| `0x00_0000` | system | `ku5p_sys_regs` | ID `0x4B553550` ("KU5P"), version, USR_ACCESS (the bitstream's build time), scratch, uptime in ms, status (clock lock, DDR4 calibration, QSFP lock, over-temperature, Ethernet interrupt, and the bus timeout and unmapped-address stickies), a free-running cycle counter |
| `0x00_0100` | GPIO | `ku5p_gpio` | LEDs (register or auto mode), keys and DIP switch live and debounced with per-key press counters, 32 PMOD pins with direction, misc inputs (PERST#, the bank-84 pins W14/Y13/AA13, HPD), misc outputs: `[0]` FMC PG_C2M, `[3:1]` routes the third I2C master from the FMC pins to a pair of the unlabeled bank-84 pins (the DDC probe; `ku5p_board.sv` has the table) |
| `0x00_0200` | frequency counters | `ku5p_freq_bank` | 16 channels counted over a 1 s gate of `clk`, so the reading **is** Hz; an update counter per channel that stands still for a dead clock |
| `0x00_0300` | fan and buzzer | `ku5p_fan_beep` | 25 kHz fan PWM (inverted at the pin), tach pulses per second, buzzer square wave with auto-off |
| `0x00_0400` | SYSMON | `ku5p_sysmon` | the SYSMONE4 DRP, register n at `0x400 + 4n` |
| `0x00_0800` | I2C ×3 | `ku5p_i2c` | `0x800` PL_I2C (U4), `0x840` EEPROM bus (U16, U25), `0x880` FMC: byte-level masters with a 64-deep command queue and receive FIFO |
| `0x00_0900` | SPI | `ku5p_spi` | the barometer |
| `0x00_0A00` | 1-Wire | `ku5p_onewire` | the DS18B20 on J11 |
| `0x00_0B00` | config flash | `ku5p_qspi` | the MT25QU128 through `STARTUPE3`, behind an opcode allow-list |
| `0x00_1000` | DDR4 | `ku5p_ddr4` | BIST (five patterns, error details, cycle counts) and single-word access |
| `0x00_2000` | micro-SD | `ku5p_sd` | init, CID/CSD/OCR/RCA, block read and (unlocked) write; 512-byte buffer at `0x2800` |
| `0x00_3000` | HDMI | `ku5p_hdmi` | video enable and 5V switch, five test patterns, stereo test tone, HPD, frame counter |
| `0x00_4000` | QSFP28 | `ku5p_qsfp` | GTY resets, PRBS select, loopback, polarity, TX swing/emphasis, per-lane counters, error injection, line rate (3.125, 6.25 or 10.3125 Gb/s on a multi-rate build), DRP; `0x5000`-`0x7FFF` read 0 rather than alias the registers |
| `0x01_0000` | Ethernet MAC | `ku5p_eth` | `emac_core`'s byte bus, byte n at `0x1_0000 + 4n` |
| `0x01_8000` | Ethernet wrapper | `ku5p_eth` | PHY reset, speed straps, link detect, RX clock frequency, frame and error counters |

<a id="frequency-counter-channels"></a>
### 5.1 Frequency counter channels

| Ch | Clock | Nominal |
|---|---|---|
| 0 | DDR4 UI clock (the MIG, from X1) | 200 MHz |
| 1 | QSFP reference X2, through `IBUFDS_GTE4` ODIV2 | 156.25 MHz |
| 2 | PCIe slot reference | 100 MHz, only in a slot |
| 3, 4 | FMC GBTCLK0/1_M2C | card-defined |
| 5, 6 | FMC CLK0/1_M2C | card-defined |
| 7 | Ethernet PHY TX_CLK | 25 / 2.5 MHz, only at 100 / 10 Mb/s |
| 8 | QSFP TX user clock | line rate / user width: 201.416 MHz at 25.78125 Gb/s (128 bits); 161.133, 97.656 or 48.828 MHz at 10.3125, 6.25 or 3.125 Gb/s (64 bits) |
| 9-12 | QSFP lanes 0-3 RX user clocks | the same, but recovered from each lane's far end: its frequency and ppm are the far end's, and a lane with nothing locked free-runs well off nominal |
| 13-15 | unused | 0 |

Every count is against `clk`, which is U1 multiplied up, so each reading is
that clock on U1's timebase. Channel 0 therefore compares the board's two
oscillators.

<a id="auto-mode-leds"></a>
### 5.2 Auto-mode LEDs

`LED_MODE` resets to auto: LD0 heartbeat, LD1 DDR4 calibrated, LD2 all four
QSFP lanes PRBS-locked, LD3 the HDMI HPD pin (which on this board always
reads low; user guide [section 14](XCKU5P_User_Guide.md#14-hdmi-output)),
LD4 received traffic on either UART, LD5 SYSMON over-temperature, LD6 a bus
timeout has happened, LD7 any key held.

<a id="safety-what-the-design-will-not-do-by-accident"></a>
<a id="6-safety-what-the-design-will-not-do-by-accident"></a>
## 6. Safety interlocks

The micro-SD card and the configuration flash usually hold another design's
data (for example an operating-system disk image and that design's
bitstream), so both refuse writes in hardware unless unlocked:

- **SD:** a block write is refused (and the card sees no clock edge) unless
  `UNLOCK` holds `0x5344_5752` ("SDWR"), and one unlock admits exactly one
  write. The host tool has no SD write path at all.
- **Flash:** unless `UNLOCK` holds `0x464C_5348` ("FLSH"), `ku5p_qspi` selects
  the flash only for opcodes on an allow-list: reads, ID and SFDP, status and
  configuration reads, OTP and lock reads, WREN, WRDI and clear-flag-status.
  Programs, erases and every configuration write are refused. The host tool
  sends only `9F 5A 03 05 70` and never writes `UNLOCK`. A writer would set
  `UNLOCK`, send WREN (`06`) and a page program (`02` with address and data),
  poll WIP with `05`, and clear `UNLOCK` again.
- **EEPROMs:** U16 is write-protected by its WP pin. Only `ku5p.py eeprom
  --write-test` writes: it saves all three parts, inverts and restores the
  last page of U4 and U25, and writes one byte of U16 to prove the write
  protection (restoring it if the write gets through). The tool refuses
  device type 1011 (7-bit `0x58`-`0x5F`, the identification pages) outright;
  U25's page is already locked, and the lock is permanent (user guide
  [section 17](XCKU5P_User_Guide.md#17-i2c-eeproms)).
- **`build.sh prog-flash`** is the one deliberate exception: it writes this
  design into the configuration flash through Vivado, replacing whatever
  bitstream the flash held.

<a id="verification"></a>
## 7. Verification

22 manifest benches for `ku5p_board`'s blocks, a four-state housekeeping unit
test on the real top, and an isolated MIG-model reset test. Where a block talks to a
device, the bench has a behavioral model of it, and each bench fails when its
block is deliberately broken. The pre-commit hook runs the gate whenever anything
under `pl/board/rtl/` or `pl/sim/` is staged and iverilog is on PATH. On every
commit it also runs `pl/sim/lint.sh`, the Verible lint and format check over
the RTL, the benches, the models and the stubs
([README](../README.md#rtl-style)).

| Bench | What it checks |
|---|---|
| `ku5p_bus_arb_tb` | the two-master arbiter: one grant at a time, whole commands never interleaved |
| `ku5p_bus_cdc_tb` | the bus clock-domain crossing, alone and behind the decoder, and its far side reset on its own |
| `ku5p_bus_cdc_reset_tb` | a source-only or far-only reset pulse while the opposite clock is stopped: no replay or stale acknowledgment, followed by a successful new transfer |
| `ku5p_board_housekeeping_tb` | known heartbeat/activity startup and counter boundaries under Icarus; unrelated vendor IP is omitted, so this fixture stays outside Verilator coverage |
| `ku5p_mig_reset_tb` | queued commands, write data and delayed read replies are discarded on model reset; fresh traffic remains correct. This model-only fixture runs under Icarus outside DUT coverage |
| `ku5p_bus_decode_tb` | the decoder against the address map: every window, unmapped addresses, timeouts |
| `ku5p_uart_bridge_tb` | both UART bridges, the arbiter and the decoder, driven with serial bits at 921,600 baud |
| `ku5p_sys_regs_tb` | the system registers |
| `ku5p_gpio_tb` | LEDs, keys, DIP switch, PMODs, misc pins |
| `ku5p_freq_bank_tb` | the 16-channel frequency counter, including dead clocks |
| `ku5p_fan_beep_tb` | fan PWM and tach, buzzer |
| `ku5p_sysmon_tb` | the SYSMON DRP against a SYSMONE4 model, including a response delayed past the bus timeout and across a wrapper reset, a refused overlapping access, and recovery |
| `ku5p_i2c_tb` | two I2C masters against BL24C02 and BL24C256 EEPROM models |
| `ku5p_spi_tb` | the SPI master against a barometer model (MS5611; the MS5607 has the same commands) |
| `ku5p_onewire_tb` | the 1-Wire master against a DS18B20 model |
| `ku5p_qspi_tb` | the flash master through a `STARTUPE3` model to an MT25QU model, including the opcode allow-list |
| `ku5p_ddr4_tb` | the DDR4 BIST and single-word access against a MIG user-interface model |
| `ku5p_sd_tb` | the SD block with `hh-sdcard`'s engine against its bit-level card model |
| `ku5p_video_pattern_tb` | every pixel of every test pattern |
| `ku5p_tone_tb` | the sine tone against a `$sin` reference, and its sample strobe against `hh-hdmi`'s audio source |
| `ku5p_hdmi_tb` | the HDMI block from the bus to the serial lanes, decoded back to pixels, syncs and data islands |
| `ku5p_qsfp_tb` | the BER tester against a model of the GTY core: PRBS lock, error injection, loopback, DRP, the full 14-bit window decode; on a multi-rate instance, each rate change's QPLL1 reset and lock, its DRP rewrites (the table's fields on every lane, every other bit kept), PLL selects and reset_all in that order, and each way a change fails; each lane's counters on its own recovered clock (the model's lanes 1-3 run within 0.8 % of lane 0), and lanes 1-3 unaffected when lane 0's clock stops |
| `ku5p_eth_tb` | the Ethernet block over both bus windows against a GMII link-partner model |
| `ku5p_eth_phy_tb` | the PHY reset and auto-negotiation strap sequence on the pins |

<a id="coverage"></a>
### 7.1 Coverage

`pl/sim/cov.sh` uses the shared manifest runner to build the same benches
with Verilator's line, branch and toggle instrumentation. A successful full
suite merges results and produces annotated source. Only this repository's
design RTL is reported; benches, models and sibling cores are excluded.
The [coverage baseline](coverage.md) owns figures, collection scope and
hole triage. `pl/sim/time_context/check.ps1` builds the UART bridge bench in
Verilator's `--main` MSVC configuration, in which a packed TXD vector reads
stale, and requires it to pass.
Coverage is optional and does not replace top-level elaboration, vendor timing
checks or hardware qualification.

<a id="hardware-validation"></a>
## 8. Hardware validation

Measured with `tools/ku5p.py`, the bitstream loaded over JTAG. The user
guide's [opening table](XCKU5P_User_Guide.md#what-has-been-checked-on-hardware)
is the board-level summary.

| Block | Result |
|---|---|
| UART bridges | Both CP2105 ports answer. With both streaming long replies at once, the Standard port occasionally loses a few bytes of a reply in the first transactions (no flow control is wired); the tool re-reads such a reply. The arbiter never interleaved two commands in 400 concurrent pairs. |
| DDR4 | 1 GB × five patterns, **zero errors**; **5,086 MB/s write, 6,014 MB/s read** (DDR4-1600 ×32 peaks at 6,400). |
| Clocks | X1 −5 ppm and X2 +26 ppm against U1; **X2 is 156.254 MHz** (the schematic labels it "100M"). PCIe reference absent (no slot); FMC clocks absent (no card). A floating GBTCLK input can count noise (1.4 MHz was seen on GBTCLK0). |
| QSFP28 GTY | **Through a QSFP+ to 4x SFP+ active optical cable into an RK-ZYNQ7100's and a Tang Mega 138K Pro's SFP cages, all four lanes are error-free both ways** on PRBS-31 at 3.125, 6.25 and 10.3125 Gb/s (`ku5p.py qsfp-peer`; 10.3125 against the RK-ZYNQ7100, since the 138K Pro's reference cannot make that rate), and the eye scan shows open eyes on every lane (0.56-0.62 UI). Near-end PMA loopback is clean at every rate, including 25.78125 Gb/s (zero bit errors in 7.9 × 10¹⁰ bits per lane), and an error injected on one lane is counted on that lane only. The board has no AC-coupling capacitors on the QSFP lines, so **passive copper (DAC cables, loopback plugs) is not reliable at any rate** (user guide [section 11](XCKU5P_User_Guide.md#11-qsfp28)). |
| Ethernet | Gigabit link, RX_CLK 125.002 MHz. DHCP lease from the LAN's server; ARP and 4/4 pings of the router; the PC pinged the board 6/6. |
| micro-SD | Native 4-bit init in 5.3 ms, CID/CSD/OCR decoded (58.3 GiB SDXC), a block read. |
| Flash | JEDEC ID `20 BB 18` and SFDP density 128 Mb: an **MT25QU128**, not the MT25QU256 on the schematic; a bitstream is stored at address 0. |
| SYSMON | 36 °C, VCCINT 0.848 V, VCCAUX 1.828 V, VCCBRAM 0.849 V. |
| DS18B20 (J11) | Family 0x28, CRC clean, 38.4 °C. |
| Barometer | PROM CRC clean; **1000.3 hPa with the MS5607's compensation** (the MS5611's gives 500 hPa: the fitted part behaves as an MS5607). |
| EEPROMs | U16 at 0x50 (write-protected), U25 at **0x51**, each with an identification page at 0x58/0x59 (U25's is locked); U4 on PL_I2C answers at 0x50 with SCL and SDA swapped against the schematic's net names. |
| HDMI DDC probe | The FMC I2C master routed to every pair of the unlabeled W14/Y13/AA13 (`ku5p.py ddc`): all NAK against a receiver holding a valid EDID. The DDC reaches no FPGA pin, as the schematic says. |
| Fan | 6,540 rpm at full duty, falling with duty, stopped at 0 and when forced off. |
| Buzzer, LEDs | Driven (checked by eye and ear). |
| HDMI | Captured with an ADV7611 receiver: 1280x720p60 (VIC 4) at exactly 74.25 MHz, porches 110/40/220 and 5/5/20. The ramp, checker and bars arrive with every pixel in place (values `min(sent+1, 254)`, the receiver's offset). The SPD InfoFrame reads back as "hh" / "ku5p_board", and the AVI InfoFrame as 16:9 with no active format data (the receiver reports "Same as Picture"). Audio: PLL locked on the ACR (N 6144, CTS 74250), samples detected, 48 kHz 16-bit Audio InfoFrame. HPD reads 0 regardless: the board's HPD circuit is a sink's (user guide [section 14](XCKU5P_User_Guide.md#14-hdmi-output)). |
| Keys, DIP switch | Read, debounced and counted; the interactive press test needs an operator. |
