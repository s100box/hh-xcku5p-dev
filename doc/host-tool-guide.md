# ku5p host tool guide

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

See the [README](../tools/README.md) for orientation. Commands use repository-root
paths unless a procedure explicitly changes directory.

**Contents**

- [Running it](#running-it)
- [Safety: what the tool never writes](#safety-what-the-tool-never-writes)
- [Commands](#commands)
- [Layout](#layout)
- [Unit tests](#unit-tests)

`tools/ku5p.py` tests every peripheral of the XCKU5P board while the
`pl/board` bitstream (`ku5p_board`) is loaded. The FPGA has no processor. Each
peripheral is a slave on one 32-bit register bus, and the PC reaches that bus
through a UART bridge on either CP2105 port at 921,600 baud 8N1. The protocol
and address map are in [`pl/board/SPEC.md`](../pl/board/SPEC.md). Each block's
registers are documented in the header comment of its module in
[`pl/board/rtl/`](../pl/board/rtl).

Requirements: Python 3.9 or later (the code uses `str.removesuffix`), and
pyserial (`pip install pyserial`). The commands that drive an RK-ZYNQ7100
(`qsfp-peer --zynq`, `eyescan --zynq` and `zynq-m138`) also run an OpenSSH
client (`ssh`) from the PATH, with key authentication, and need `sh` and
`devmem` on the Zynq. The tool uses nothing else.

When a serbridge started with `--listen` holds the CP2105's port (see
"Sharing the port: RFC 2217" in `doc/serbridge-guide.md` of the sibling
repository `retrosim-transports`), the tool opens it through the
bridge over RFC 2217 instead (`ku5p/bridgeport.py`, a copy of
`retrosim-transports/serbridge/clients/python/bridgeport.py`): the bridge logs
the session and other tools can use the port at the same time. With no bridge
the port is opened directly. The bridge is optional; nothing else needs
`retrosim-transports`.

## Running it

```
python tools/ku5p.py [--port PORT] [--port2 PORT2] <command> [options]
python tools/ku5p.py all                  # every safe test, then a summary table
python tools/ku5p.py <command> --help     # the options of one command
```

Each command prints a report as it runs. It ends with exactly one verdict
line, `<command>: PASS|FAIL|SKIP -- <one-line result>`, and exits with the
matching code:

| Verdict | Exit | Meaning |
|---|---|---|
| `PASS` | 0 | the part answered and every check held |
| `FAIL` | 1 | a check failed; the report's `FAIL:` lines say which |
| `SKIP` | 2 | the part is absent or the test cannot apply: `--port2` cannot be opened for `both-ports`, no DS18B20 plugged in, no SD card, nothing locking through the QSFP cage (or no QPLL lock), a QSFP line rate the `qsfp-peer` far end cannot run, no Ethernet link, nobody pinging `eth serve`, no fan, no EDID reachable for `ddc` |

Before any command but `zynq-m138` (which uses no XCKU5P), the tool pings
the port. A port that cannot be opened, that does not answer, or that answers
with an ID other than `0x4B553550` ("KU5P") gives `FAIL` at once.
Interrupting a command with Ctrl-C also gives `FAIL`.

### Serial ports

The CP2105 provides two ports: UART1, the "Standard COM Port", and UART2, the
"Enhanced COM Port". Both carry a bridge, and either one can run any command.

- `--port` is the port the tool uses, for example `COM11` on Windows or
  `/dev/ttyUSB0` on Linux. By default the tool finds the one CP2105 attached
  (USB 10C4:EA70) and uses its Standard port.
- `--port2` is the other port, which only `both-ports` (and `all`, which runs
  it) opens. By default it is the other port of `--port`'s CP2105.

The tool tells the two ports apart by the name Windows gives each, or on
Linux by the USB interface number (interface 1 is the Standard port,
interface 0 the Enhanced port). With no CP2105 attached, with more than one,
or with ports it cannot tell apart, it stops and asks for `--port`; when it
cannot find the partner of a `--port` you named, `both-ports` is SKIP until
you add `--port2`. Windows Device Manager lists both ports under "Ports (COM & LPT)"
as "Silicon Labs Dual CP2105 USB to UART Bridge: Standard COM Port" and
"... Enhanced COM Port". Only one program can open a port at a time, so close
any terminal that is using it. The bridge discards bytes that are not part of
a frame, and it abandons a half-received frame after 20 ms, so a stray
terminal keystroke cannot leave it stuck.

The CP2105's flow-control pins reach no FPGA pin. With both ports streaming at
once, the Standard port can drop bytes of a long reply. The tool notices the
short reply and sends the read again, up to twice, whenever repeating the read
is harmless; `both-ports` reports how many replies it re-read.

Throughput is about 90 KB/s, or roughly 22,000 bus words per second in each
direction. The slow commands are slow because of this: dumping a 32 KB EEPROM
takes about 6 s, and a ping round trip through the Ethernet MAC takes about
13 ms.

## Safety: what the tool never writes

- **micro-SD card**: never written. The card may hold disk images that other
  designs boot from. `ku5p/sd.py` has no write path at all. It never writes
  UNLOCK, the buffer, or `CTRL.WRITE`. At the end of a run it checks that the block's write guard
  is not armed and never refused a write (`WR_REFUSED` = 0).
- **Configuration flash** (MT25QU128): never written or unlocked. The flash
  holds the board's boot bitstream. The tool sends only the opcodes 9F, 5A,
  03, 05 and 70. `Flash.txn` refuses any other opcode before anything reaches
  the board, and the tool never writes the block's UNLOCK register. The run
  checks that `LOCK_ERR` stays 0.
- **U16** (BL24C256 at 0x50 on the EEPROM bus, WP pulled high): only
  `eeprom --write-test` writes to it, as a deliberate one-byte probe of the
  write protection. `all` never writes U16, even with `--with-eeprom-write`.
- **EEPROMs U4 and U25**: only `eeprom --write-test` writes to them. It first
  saves full dumps of all three EEPROMs. It then writes the inverse of the
  bytes in the last page, verifies them, writes the original bytes back, and
  verifies again. The I2C scan sends only START, address and STOP, so it
  stores nothing.
- ⚠ **Identification pages** (7-bit addresses 0x58-0x5F): never written.
  On the BL24C256, a write there with address bit 10 and data bit 1 set is
  the lock command, and the lock is permanent. U25's page on this board is
  already locked. `Eeprom.write` refuses every address in that range; see
  [user guide section 17](XCKU5P_User_Guide.md#17-i2c-eeproms).
- **PMOD pins**: never driven, except the two pins named by `pmod --loop`.
  Those pins are released again afterwards.
- **Anything changed for a test is restored**: LED auto mode, fan full speed,
  the FMC I2C registers that `both-ports` borrows, the pin routing that `ddc`
  changes, QSFP loopback and polarity, the far end's settings after
  `qsfp-peer`, and the DDR4 words that the single-word and stream tests
  touch. The exceptions: the DDR4 BIST overwrites the memory it tests;
  `hdmi` leaves the video output running with whatever pattern and tone
  options it was given; `qsfp --rate` and `eyescan --rate` leave the lanes
  at the new line rate (`qsfp-peer --rate` returns them to 10.3125 Gb/s);
  and `eyescan` leaves the GTYs' scan circuit enabled, but stopped.

`all` runs only the non-destructive, non-interactive tests. `eeprom
--write-test` runs only with `--with-eeprom-write`, and then without the U16
probe.

## Commands

The example outputs below show the format; the values are illustrative.
Build dates use the placeholder `2026-01-01 00:00:00`; uptime is an elapsed
duration, not a wall-clock time. SD manufacturing dates use the corresponding
placeholder month, `2026-01`.

### info

This command reads the ID, the version, `USR_ACCESS` (decoded as Vivado's
bitstream timestamp), the uptime, and the status bits. It exercises the
scratch register and restores it. It also estimates the register clock
against the PC clock. The bus stickies (a timed-out or unmapped access) are
reported. `--clear` clears them afterwards.

```
  ID          0x4b553550 (KU5P)
  VERSION     0x00010000 (1.0)
  USR_ACCESS  0x08b40000 built 2026-01-01 00:00:00
  uptime      00:01:00.000 (60000 ms)
  STATUS      0x0000000b  CLK_LOCKED DDR4_CALIB QSFP_LOCKED
  STATUS2     0x000f0000  misc_in 0x000f: PERST#=1 W14=1 Y13=1 AA13=1 HPD=0
  SCRATCH     read/write ok
  clk         ~100.1 MHz against the PC clock (100 nominal; USB latency blurs it)
info: PASS -- KU5P v1.0, built 2026-01-01 00:00:00, up 00:01:00.000
```

### both-ports

This command pings both ports. Then two threads, one per port, each repeat
the following sequence: write a two-word pair in one command, read the pair
back in one command, and read 256 words of ID. The pair is the FMC I2C
master's PRESCALE/TIMEOUT, which it restores afterwards. The arbiter grants a
whole command at a time, so a pair can never mix the two ports' values. A
"torn" pair means the arbiter interleaved words. `--rounds N` sets the number
of rounds (default 200).

```
  port 1: ping -> ID 0x4b553550
  port 2: ping -> ID 0x4b553550
  concurrent: 200 rounds per port, 104000 bus words in 5.22 s
  port 1: torn pairs 0, wrong ID words 0
  port 2: torn pairs 0, wrong ID words 0
both-ports: PASS -- both ports answer; 400 concurrent command pairs, none torn
```

### leds

This command switches to register mode, walks a 1 across LD0..LD7 (with read
back), lights all eight, clears them, and restores auto mode. The operator
checks the LEDs by eye. `--step S` sets the seconds per LED (default 0.25).

```
  LED_MODE was 1 (auto)
  walking a 1 across LD0..LD7 -- watch the LEDs
  restored auto mode: LD0 heartbeat, LD1 DDR4 calibrated, LD2 QSFP all locked, ...
leds: PASS -- LED_OUT walked LD0..LD7 (visual check), auto mode restored
```

### keys, dip

These commands show the live levels, the debounced levels, the pressed bits
since the last read (reading clears them), and the press counters. `keys`
fails if a key reads pressed at rest. `dip` fails if the live and debounced
levels disagree.

`keys --wait` is interactive. It prompts the operator to press K1..K4 in turn,
and each key's counter must move while no other key's does. It then prompts
the operator to flip each DIP switch and flip it back, and the debounced level
of that switch, and only that switch, must follow. `dip --wait` runs only the
DIP part. `--timeout S` sets how long each prompt waits (default 15 s).

```
  keys        K1 K2 K3 K4
    live       0  0  0  0
    debounced  0  0  0  0
    pressed    0  0  0  0   (since last read)
    count      0  0  0  0
keys: PASS -- keys released; counts [0, 0, 0, 0]

  >>> press and release K1 (within 15 s)
      K1 counted 1 press(es)
  ...
  >>> flip DIP 1 (to off)
      DIP now 0 0 1 0  ok
  >>> flip back DIP 1 (to ON)
      DIP now 1 0 1 0  ok
```

### pmod

This command reports the level of every PMOD pin. PMOD3 is behind a
TXS0108E level shifter. By default nothing is driven, and an open pin can read
either level. `--loop A:B` is a jumper test. It drives pin A through
1,0,1,0,1,0 and requires pin B to follow each level. It releases both pins
afterwards. Pins are written as `PMODx_k`, `x_k`, or a bit number 0-31, where
bit 8x+k is PMODx_k.

```
  header  pins 7..0   (PMOD3 is behind a TXS0108E level shifter)
  PMOD0   11111111   0xff
  ...
  loop test: driving PMOD0_0, reading PMOD0_1 (jumper them)
    drive 1: PMOD0_0 reads 1, PMOD0_1 reads 1
    ...
pmod: PASS -- PMOD0_1 followed PMOD0_0 6/6 levels
```

### misc

This command reads PCIe PERST# (F22, with a 10K pull-up), HDMI HPD, and the
three unlabeled bank-84 pins W14, Y13 and AA13 (read with internal pull-ups).
It explains what each level suggests. On the related RK-XCKU5P-F board those
pins are QSFP LPMode, IntL and ModPrsL. On this board LPMode is tied to GND
through 1K, so W14 reading low would mean W14 is on that net. AA13 reading low
with a module fitted would mean it is ModPrsL. This command is informational
and always passes.

```
  MISC_IN 0x000f   MISC_OUT 0x0000 (bit 0 = FMC PG_C2M: low)
  PCIe PERST#  F22   1  high: released (10K pull-up; not in a host, or the host is out of reset)
  unlabeled bank-84 pins, read with internal pull-ups (the related RK-XCKU5P-F board routes them to the QSFP cage):
    W14   1  high: undriven. If it went to LPMode it would read low ...
    Y13   1  high: undriven, or an idle IntL (open drain, no interrupt)
    AA13  1  high: undriven -- no module grounding ModPrsL, or not wired to the cage
  HDMI HPD     AB16  0  (not a hot-plug reading: this board wires HPD like a sink, ... -- user guide section 14)
misc: PASS -- PERST#=1 W14=1 Y13=1 AA13=1 HPD=0
```

### freq

This command reads every frequency counter over one gate. It reports Hz,
the nominal frequency, and the ppm error against U1 (the tolerance is
±300 ppm). A channel whose update counter stands still is dead. A dead
required channel fails. The required channels are ch0 DDR4 UI (200 MHz),
ch1 QSFP reference X2 (156.25 MHz), and ch8 QSFP TX user clock (line rate /
user width, from the QSFP block's RATE and USERW registers). ch9-ch12 are the
four QSFP lanes' RX user clocks, each recovered from whatever drives that
lane, so they report the far end's frequency and are never failures: a lane
more than 300 ppm off nominal is marked "free-running" (nothing locked on
it), and a dead one gets a note. With the QSFP fanned out to four boards,
these channels show each board's clock against this one. The PCIe and FMC
channels, and the PHY TX_CLK (10/100 only), are reported as "absent", not as
failures. A note says whether X2 runs at 156.25 MHz or at the 100 MHz that
the schematic's "100M" label suggests.

```
  gate 1.000 s; tolerance +/-300 ppm against U1
  ch  name                                      measured Hz        nominal       ppm  state
   0  DDR4 UI clock (MIG, from X1 100 MHz)      200,000,012    200,000,000      +0.1  ok
   1  QSFP reference X2                         156,250,020    156,250,000      +0.1  ok
   2  PCIe slot reference                                 0    100,000,000            absent
   ...
   8  QSFP TX user clock                        201,416,016    201,416,016      +0.0  ok
   9  QSFP lane 0 RX user clock (far end)       201,416,016    201,416,016      +0.0  ok
  10  QSFP lane 1 RX user clock (far end)       201,426,087    201,416,016     +50.0  ok
  11  QSFP lane 2 RX user clock (far end)       200,625,000    201,416,016   -3927.3  free-running
  12  QSFP lane 3 RX user clock (far end)                 0    201,416,016            dead
  note: ch11 QSFP lane 2 RX user clock (far end): -3927 ppm, so nothing is locked on that lane
  note: ch12 QSFP lane 3 RX user clock (far end) is dead (the RX side needs the GTY up; see `qsfp`)
  note: X2 runs at 156.25 MHz: the schematic's "100M" is a footprint label
freq: PASS -- DDR4 UI 200.0000 MHz, QSFP ref 156.2500 MHz, QSFP user 201.4160 MHz
```

### fan

This command steps the duty through 255, 192, 128, 64 and 0, then force-off.
After each step it waits `--settle` one-second tach windows (default 3) and
reads pulses/s. It then restores duty 255 and clears force-off, which is full
speed. rpm assumes 2 pulses per revolution. The result is SKIP if there are no
pulses at full speed (no 4-pin fan). It fails if the speed does not follow the
PWM (a 3-pin fan), or if the PWM line reads high while forced off.

```
  was: duty 255, force_off 0
  setting         pulses/s     rpm  PWM line
  duty 255              80    2400  high now
  ...
  force_off              0       0  low now
  restored: duty 255 (full speed), force_off 0
fan: PASS -- 2400 rpm at duty 255, 240 at duty 0, 0 forced off
```

### beep

This command plays the scale C5..C6 using the buzzer's hardware auto-off. For
each note it checks that the tone started and stopped by itself. `--ms T`
sets the milliseconds per note (default 150), and `--hz F` plays one tone of
that frequency instead of the scale.

```
    523.25 Hz  150 ms  half=95557   sounding, auto-off ok
    ...
beep: PASS -- C5..C6 scale played; listen
```

### sysmon

This command reads the SYSMON die temperature and VCCINT, VCCAUX and VCCBRAM,
with their minimum and maximum since configuration. The conversions are
UG580's formulas for the internal reference. It fails outside these limits:
0-95 degC, VCCINT and VCCBRAM 0.85 V ±5 %, and VCCAUX 1.8 V ±5 %. It also
fails if OT is asserted.

```
  sensor             now       min       max   limits
  temperature       45.0      35.0      48.0   0.000..95.000 degC
  VCCINT          0.8510    0.8470    0.8550   0.807..0.892 V
  ...
sysmon: PASS -- 45.0 degC, VCCINT 0.851 V, VCCAUX 1.799 V, VCCBRAM 0.850 V
```

### eeprom

This command scans all three I2C buses (PL_I2C, the EEPROM bus, and FMC) for
addresses 0x08-0x77 that acknowledge. It then dumps U4 (BL24C02 at 0x50 on
PL_I2C), U16 (BL24C256 at 0x50) and U25 (BL24C256 at 0x51, measured; a
reading of the schematic gives 0x57). The hexdumps collapse repeated lines to
`*`. `--save DIR` writes `DIR/<ref>_<part>_<addr>.bin`, and `--no-dump`
skips the hexdumps. The FMC bus with no card fitted reads as stuck or empty,
which is expected.

`--write-test` saves the three dumps to `--save DIR`, or by default to
`./ku5p-eeprom-backup-<date>-<time>/`. Next it writes the inverse of the
existing bytes to the last page of U25 (64 bytes at 0x7FC0) and of U4
(8 bytes at 0xF8), verifies them, restores the original bytes, and verifies
the restore. Finally it tries a one-byte write of `original ^ 0xFF` to U16's
last byte. If the byte is unchanged, the part is write-protected, which
passes. If the byte changed, the tool restores it at once and reports
`FAIL: WP not effective`.

```
  I2C scan, addresses 0x08-0x77 (address-only writes; nothing is stored):
  PL_I2C (U4)              0x50 U4 BL24C02
  EEPROM bus (U16, U25)    0x50 U16 BL24C256 (WP), 0x51 U25 BL24C256, 0x58 U16 identification page, 0x59 U25 identification page
  FMC                      stuck low (SCL=0 SDA=0) even after BUS_CLEAR -- no pull-ups (nothing fitted?) or a shorted line
                           (no FMC card fitted: expected)
  U4 BL24C02 @0x50: 256 bytes in 0.3 s
    00000000  03 0a 11 18 ...
  U16 BL24C256 @0x50: 32768 bytes in 5.6 s
  U25 BL24C256 @0x51: 32768 bytes in 5.6 s -- blank (all 0xFF)
eeprom: PASS -- pl: 0x50; ee: 0x50,0x51,0x58,0x59; fmc: -
```

### ddc

This command finds out whether the HDMI connector's DDC reaches the FPGA. The
schematic leaves `FPGA_I2C_SCL1/SDA1` unconnected on the FPGA side, and bank
84's three unlabeled pins (W14, Y13, AA13) are the only 3.3V candidates. The
command routes the third I2C master to each ordered pair of them in turn
(GPIO `MISC_OUT[3:1]`, open drain only), reads 8 bytes at 0x50, and looks for
the EDID header. If a pair returns the header, the command reads and decodes
the base block; otherwise the result is SKIP. It routes the master back to
the FMC pins before it exits. It needs a monitor or receiver with an EDID on
the HDMI port.

```
  SCL W14  SDA Y13   no EDID  (NAK/stuck, status 0x0400)
  ...
ddc: SKIP -- no pin pair reaches an EDID: W14/Y13/AA13 are not the DDC (...)
```

On this board every pair NAKs, even with an ADV7611 holding a valid EDID
attached: the DDC reaches no FPGA pin.

### baro

This command reads the barometer. The schematic names an MS5611, but the
fitted part behaves as an **MS5607** (the MS5611's compensation turns its
readings into half the real pressure), so the command uses the MS5607's
compensation. `baro.compensate(..., part="MS5611")` provides the other.
The command resets the part, reads PROM C0..C7, and checks the CRC4 per
AN520. It converts D1 and D2 at OSR 4096 and applies the datasheet's first-
and second-order compensation. It fails if the CRC is bad, if the PROM is all
0 or all 1 (the part does not answer), if a conversion returns 0, or if the
result is outside 300-1200 hPa or 0-60 degC.

```
  PROM   0000 b524 abcd 7183 6cc2 7b41 6e05 0008
    C1 = 46372
    ...
  CRC4 0x8 (stored 0x8) ok
  D1 6465444  D2 8077636  (OSR 4096)
  compensation: MS5607
  temperature 20.00 degC   pressure 1100.02 hPa (mbar)
baro: PASS -- 1100.02 hPa, 20.00 degC
```

### temp

This command reads the DS18B20 on J11. It runs reset/presence and READ ROM,
checks the ROM's CRC8 and family 0x28, and starts CONVERT T. It polls the
conversion with read slots and times it. Then it runs READ SCRATCHPAD, checks
the CRC8, and reports degC; a reading outside -20..70 degC fails. The result
is SKIP when there is no presence pulse (no probe plugged in).

```
  ROM  28 61 64 12 34 56 00 46   family 0x28, serial 005634126461, CRC 0x46
  scratchpad 78 01 4b 46 7f ff 08 10 51  (conversion ~213 ms)
  temperature 23.5000 degC (12-bit resolution)
temp: PASS -- 23.50 degC, ROM 2861641234560046
```

### flash

This command is read only. It checks that the configuration start-up
finished (STARTUPE3 EOS), then reads and decodes the JEDEC ID, naming the
MT25QU128 fitted on this board or the MT25QU256 the schematic names. It reads
the status and flag status registers and the SFDP header. It reads the first
256 bytes, looks for the bitstream sync word `AA995566`, and hexdumps the
first 64.

```
  QSPI STATUS 0x00000020: EOS 1, UNLOCKED 0, LOCK_ERR 0
  JEDEC ID 20 bb 18: Micron MT25QU128 (MT25QU (1.8V), 128 Mb = 16 MB)
  an MT25QU128, as fitted on this board (the schematic says MT25QU256)
  status 0x00 (WIP 0, WEL 0, BP 0, TB 0, SRWD 0)   flag status 0x80
  SFDP rev 1.6, 2 parameter header(s); first: ID 0xff00 rev 1.6, 16 dwords at 0x000030
  bitstream sync word AA995566 at 0x20: a bitstream is stored
    00000000  ff ff ff ff ff ff ff ff  ff ff ff ff ff ff ff ff  |................|
    ...
flash: PASS -- Micron MT25QU128 (MT25QU (1.8V), 128 Mb = 16 MB); bitstream present
```

### ddr

This command waits up to 5 s for calibration. It tests single-word write and
read, with the original restored, at 0x100 and near the top of the 1 GB. It
streams 256 words with AUTOINC, also restored. It then runs the BIST in
write-then-read mode with every pattern (ADDR, INV, HASH, WALK1, WALK0) from
address 0 over `--size` bytes (default 64M; a multiple of 32 bytes, such as
`256M` or `1G`), or over the whole 1 GB with `--full`. `--seed` sets the HASH
pattern's seed (default 0x12345678). Write and read MB/s come from the cycle
counters at the 200 MHz UI clock. Any error fails, and the report gives the
first error's address, lane, expected and actual values, the lanes that were
wrong in that beat, and the bits that were ever wrong.

```
  STATUS 0x3: CALIB 1, UI_CLK_OK 1, UI_RST 0
  INFO 0x01081c20: 32 bytes/beat, app_addr 28 bits, 8 lanes, version 1
  single word 0x00000100: ok (held 0x3779b100, restored)
  single word 0x3fffffc0: ok (held 0xb22193c0, restored)
  streamed 256 words at 0x3fffe000 (AUTOINC): 0 mismatches, restored
  BIST over 67,108,864 bytes at 0, seed 0x12345678, write then read:
  pattern    errors  write MB/s  read MB/s  max rd out  status
  ADDR            0        4923       5333          24  DONE CALIB
  ...
ddr: PASS -- 64 MB x 5 patterns clean; write >= 4923 MB/s, read >= 5333 MB/s
```

### sd

This command is read only. It initializes the card and decodes the CID
(manufacturer, OEM, product, revision, serial, date), the CSD (version,
capacity), and the OCR (ready, SDHC/SDXC, voltage window). It reads sector 0
and decodes the MBR partition table. With a GPT protective entry it also
reads the GPT header. `--read LBA [--count N]` also hexdumps N blocks from
LBA (default 1). The result is SKIP with no card.

```
  STATUS 0x0000110a: PRESENT, SDHC/SDXC, default speed; init 0.1 ms
  clocks: init 0.391 MHz, data 25.0 MHz; HS_ENABLE 0
  CID 0353445343363447801234567801a100
    manufacturer 0x03 (SanDisk), OEM 'SD', product 'SC64G', rev 8.0, serial 0x12345678, made 2026-01
  CSD 400e00325b5900003b377f800a4040af
    version 2.0, capacity 7,948,206,080 bytes (7.40 GiB), TRAN_SPEED 0x32, CCC 0x5b5
  OCR 0xc0ff8000: ready, SDHC/SDXC (block addressed), 2.7-3.6 V   RCA 0xaaaa
  sector 0 read in 123 us (4.1 MB/s single block)
  MBR partitions:
    #  boot  type                        start LBA      sectors        size
    1  *     0x0c FAT32 LBA                  2,048      524,288  256.00 MiB
    2        0x83 Linux                    526,336    4,194,304    2.00 GiB
sd: PASS -- SanDisk SC64G 7.40 GiB, 2 MBR partition(s)
```

### hdmi

This command turns on video and the 5V output and waits for the MMCM lock and
TMDS alignment. It reports HPD, and it measures the frame rate against the
board's own clock-cycle counter between two frame starts, which must be
60 ± 0.1 fps. Options: `--pattern N` sets the pattern (0 bars, 1 gray ramp,
2 checker, 3 solid, 4 moving box, 5 black). `--pattern cycle` shows each
pattern for `--dwell` seconds (default 3) and then restores the original.
`--solid RRGGBB` sets the solid color. `--tone on|off` turns the audio tone on
or off, and `--left-hz` and `--right-hz` set the tone frequencies. HPD is
reported but never waited for: this board's HPD circuit is a sink's, so it
reads low with a monitor attached, and the output runs regardless. The video
stays on when the command ends.

```
  mode 1280x720, VIC 4
  STATUS 0x09: MMCMs locked, TMDS aligned, SLIP none
  HPD live 0, debounced 0, 0 change(s) since reset/clear  (HPD is not readable on this board: ... section 14)
  frames advancing: 121 in ~2 s = 60.008 frames/s (60.000 expected)
  pattern 0 (color bars), solid #808080
  audio off: left 1000.0 Hz, right 1500.0 Hz, amplitude L -18.1 / R -18.1 dBFS
hdmi: PASS -- 720p60 running, 60.01 fps, audio off
```

### qsfp

This command decodes the status bits and resets the transceivers if needed.
On a multi-rate build, `--rate 10|6|3` first moves every lane to 10.3125,
6.25 or 3.125 Gb/s, and leaves them there; a change that fails gives FAIL
with RATE_STAT's reason (refused by a fixed-rate build, a DRP timeout, QPLL1
not locking, or the core's reset not completing). It sets PRBS-31 in both
directions and waits for every lane's checker to lock. It clears the
counters and runs for `--seconds` (default 10). For each lane it reports:

- error cycles: the fabric's count, a lower bound on errors
- the exact bit-error count, from the GTY's `RX_PRBS_ERR_CNT` read through the
  DRP (GTYE4 DRP 0x25E low half, then 0x25F high half; UG578 Appendix C and
  Table 4-26)
- locked cycles and lost-lock events
- bits tested (locked cycles × user width)
- the BER, or its 95 %-confidence upper bound 3/bits when there were no
  errors

It then injects one error on each TX lane in turn, and only that lane's RX
counters may move. A single flipped bit shows as about 3 bit errors, because
the PRBS-31 checker is self-synchronizing.

The first run goes through the cage, and its result is SKIP when no lane
locks. It needs a loopback module that AC-couples its lanes: the board has
no AC-coupling capacitors on the QSFP lines, so a passive loopback plug is
not reliable at any rate (see
[user guide section 11](XCKU5P_User_Guide.md#11-qsfp28));
`qsfp-peer` tests the cage through an active optical cable instead. `--pma`
repeats the whole test in near-end PMA loopback inside the GTYs, which needs
no plug and passes at every build's line rate, then restores normal
loopback. When the PMA run passes, the cage run's SKIP becomes a note and
the result is PASS.

```
  built for 25.78125 Gb/s per lane, 128 bits per user clock (user clock 201.4160 MHz)
  receivers AC-coupled
  STATUS 0x0ff0ff1f: tx_done 1 rx_done 1 cdr_stable 1 txclk 1 rxclk 1 | per lane 3..0: powergood 1111 cdrlock 1111 prbslocked 0000 txpma 1111 rxpma 1111
  -- through the cage (loopback plug) --
  STATUS 0x0ff0ff1f: ...
  SKIP: no lane's PRBS checker locked through the cage: no plug in J14, or the signal does not survive the channel (--pma isolates the GTYs)
  -- near-end PMA loopback --
  STATUS 0x0fffff1f: ...
  10 s of PRBS-31 at 128 bits per user clock:
  lane  err cycles DRP bit errs   locked cycles lost lock  bits tested  BER
  0              0            0   2,024,349,149         0    2.591e+11  < 1.16e-11
  ...
  error injection, one TX lane at a time:
    inject lane 0: counters moved on [0] (err cycles [1, 0, 0, 0], DRP [3, 0, 0, 0])
  ...
  note: nothing locked through the cage; the PMA loopback run passed
qsfp: PASS -- 4 lanes x 10 s PRBS-31 error-free, injection isolated per lane (+ PMA loopback)
```

### qsfp-peer

```
python tools/ku5p.py qsfp-peer --zynq root@<zynq address> [--ssh-key FILE] [--regbase ADDR] [--rate 3|6|10|all] [--seconds 10]
python tools/ku5p.py qsfp-peer --m138 <port> [--m138-rev 1] [--rate 3|6|10] [--seconds 10]
```

This command tests the QSFP lanes against another board's transceivers,
through a QSFP+ to 4x SFP+ active optical cable, and checks each direction
of each lane on its own, which a loopback module cannot. Passive copper is
not reliable on this board at any rate (user guide
[section 11](XCKU5P_User_Guide.md#11-qsfp28)). The far end is one of:

- `--zynq`: the two SFP+ cages of an RK-ZYNQ7100 (the sibling repository
  `hh-rk-zynq7100-dev`), driven over ssh.
- `--m138`: the two SFP+ cages of a Tang Mega 138K Pro Dock running
  `m138_peer` (the sibling repository `mega138kpro-sfp`), on its debugger's
  channel B at 115200 baud. Its line rate is fixed per bitstream, so load
  the build for the rate under test; the run refuses a mismatch and names
  the build. `--m138-rev 1` reverses its 80-bit words both ways, for a
  SerDes that sends bit 79 first; the dock's sends bit 0 first, so the
  default is right.

Everything below applies to both far ends; for the 138K Pro, read its two
lanes where the text says SFP1 and SFP2. It needs:

- the XCKU5P running a bitstream built for 3.125, 6.25 or 10.3125 Gb/s
  (`pl/board/build.sh synth 10` is the multi-rate build that `--rate`
  needs); any other rate gives SKIP;
- for `--zynq`, the RK-ZYNQ7100 running Linux with its full design (the GTX
  exerciser at `--regbase` + 0x100; `--regbase` defaults to `0x8010_0000`),
  reachable with ssh as a user who can run `devmem`, with key authentication
  (`--ssh-key` if the key is not the default one);
- two legs of the cable in the far end's SFP cages. Which two does not
  matter: the command finds out;
- the Zynq's SFP transmitters enabled. Its `TX_DISABLE` pins are pulled up,
  and an optical leg stays dark until they are held low
  ([`../WORKFLOW.md`](../WORKFLOW.md) has the command). With them high the
  XCKU5P's direction passes and the Zynq reaches no lane.

The tool drives the Zynq's exerciser registers over ssh (`ku5p/zynqpeer.py`),
checking first that its PL is configured, because an AXI access to an
unconfigured PL hangs that board. It sets both SFP channels to the XCKU5P's
line rate and PRBS-31, then:

1. **Into the QSFP lanes.** It finds which lanes' checkers lock on what
   the Zynq sends, trying both RX polarities, then inverts each SFP's TX in
   turn: the lane it feeds starts erring on nearly every cycle. (The lanes'
   lock bits cannot show this: RXPRBSLOCKED stays high once set, until the
   receiver is reset.)
2. **Out of the QSFP lanes.** It finds which SFP checker receives the
   pattern (errs on fewer than half its words), trying both RX polarities,
   then inverts each lane's TX in turn: the SFP it feeds starts erring on
   nearly every word.
3. **The measurement.** Configuring the far end restarts its transmitters
   (on the 138K Pro, a PMA reset). The QSFP checkers ride through it but
   open their next count window with a few error cycles, so the command
   resets the QSFP receivers once more. It then runs PRBS-31 for
   `--seconds`, counted at both ends: bit errors on the QSFP side (the GTY's
   DRP count), erroneous words on the far side (40-bit words on the Zynq,
   80-bit words on the 138K Pro). The Zynq's 32-bit counters saturate, so
   its runs are cut to 15 s at 10.3125 Gb/s, 26 s at 6.25 and 52 s at
   3.125.

Inverting a transmitter moves the far checker from a few errors to nearly
all of them, so the mapping holds even on a noisy leg, where a single
injected bit error would be lost. A leg passes when its SFP receives lane
n, transmits into the same lane n, and both directions are error-free. The
command fails when a direction works only one way, when a leg's two
directions land on different lanes, when either end counts errors, or when
nothing crosses at all. It restores the RX polarities and the far end's
settings afterwards.

On the multi-rate build, `--rate 10|6|3` first changes the line rate, and
`--rate all` runs the whole test at 3.125, 6.25 and 10.3125 Gb/s in turn
(with `--zynq` only: the 138K Pro's rate is fixed, so `--m138` refuses it).
Either way the lanes end at 10.3125 Gb/s. Each rate's run opens with a
`==== <rate> Gb/s ====` line,
the summary gives each rate's verdict, and each failure names its rate. The
Zynq always follows the rate the XCKU5P reports.

A run at 10.3125 Gb/s (`--rate 10`), with the cable's legs 3 and 4 in the
Zynq's SFP1 and SFP2:

```
==== 10.3125 Gb/s ====
  XCKU5P built for 10.31250 Gb/s per lane, receivers AC-coupled
  Zynq: GTX exerciser at 10.3125 Gb/s, PRBS-31 both ways on SFP1 and SFP2
  -- into the QSFP lanes (Zynq TX -> XCKU5P RX) --
    RX polarity normal: lanes locked 1100 (3..0)
    RX polarity inverted: lanes locked 0000 (3..0)
    SFP1's TX inverted: garbled at QSFP lanes [2]
    SFP2's TX inverted: garbled at QSFP lanes [3]
  -- out of the QSFP lanes (XCKU5P TX -> Zynq RX) --
    RX polarity normal: SFP1 0 word errors in 379407530 words, SFP2 0 word errors in 381505870 words
    RX polarity inverted: SFP1 377313697 word errors in 379423138 words, SFP2 379408740 word errors in 381509989 words
    QSFP lane 0's TX inverted: garbled at neither SFP
    QSFP lane 1's TX inverted: garbled at neither SFP
    QSFP lane 2's TX inverted: garbled at SFP1
    QSFP lane 3's TX inverted: garbled at SFP2
  -- 10 s of PRBS-31 at 10.3125 Gb/s --
    QSFP lane 2 -> SFP1: 0 word errors in 1.081e+11 bits  < 2.78e-11
    QSFP lane 3 -> SFP2: 0 word errors in 1.082e+11 bits  < 2.77e-11
    SFP1 -> QSFP lane 2: 0 bit errors (0 error cycles, lost lock 0x) in 1.083e+11 bits  < 2.77e-11
    SFP2 -> QSFP lane 3: 0 bit errors (0 error cycles, lost lock 0x) in 1.083e+11 bits  < 2.77e-11
  SFP1 <-> QSFP lane 2
  SFP2 <-> QSFP lane 3
  lanes 0, 1 not tested: move the SFP legs to cover them
  by rate: 10.3125 Gb/s PASS
qsfp-peer: PASS -- 10.3125 Gb/s PASS
```

Without `--rate`, the run has no `====` or `by rate` lines and the verdict
names the lanes, for example `qsfp-peer: PASS -- QSFP lanes 2, 3 error-free
both ways through the breakout (10 s, PRBS-31, 10.3125 Gb/s)`. With the
Zynq, each ssh step takes about a second, so a run takes about a minute. To
cover all four lanes, run it again with the other two legs in the SFP
cages.

### zynq-m138

```
python tools/ku5p.py zynq-m138 --zynq root@<zynq address> [--ssh-key FILE] [--regbase ADDR] --m138 <port> [--seconds 60]
```

This command tests the two far ends against each other, with no XCKU5P in
the path and no XCKU5P board needed: the RK-ZYNQ7100's two SFP+ cages
(Xilinx GTX) joined to a Tang Mega 138K Pro's two
(`mega138kpro-sfp`, Gowin SerDes) by
direct SFP DAC cables. It runs at the line rate of the 138K Pro's bitstream
and sets the Zynq to it. Like `qsfp-peer`, it first finds which receivers
take the pattern at which polarity, then which cage feeds which by
inverting each transmitter in turn, and then counts PRBS-31 both ways on
every link, in equal windows the Zynq's 32-bit counters can hold (at most
52 s at 3.125 Gb/s, 26 s at 6.25, 15 s at 10.3125), added up. A link passes
when both of its directions are error-free. The 138K Pro counts error bits,
about three per line error; the Zynq counts erroneous 40-bit words.

```
  6.25 Gb/s (the 138K Pro's build), PRBS-31 both ways
  ...
  -- 60 s (3 x 20 s) at 6.25 Gb/s --
    138K lane 0 -> SFP1: 0 word errors in 3.857e+11 bits  < 7.78e-12
    138K lane 1 -> SFP2: 0 word errors in 3.859e+11 bits  < 7.77e-12
    SFP1 -> 138K lane 0: 0 error bits (~3 per line error) in 3.842e+11 bits  < 7.81e-12
    SFP2 -> 138K lane 1: 0 error bits (~3 per line error) in 3.845e+11 bits  < 7.80e-12
  SFP1 <-> 138K lane 0
  SFP2 <-> 138K lane 1
zynq-m138: PASS -- SFP1 <-> 138K lane 0, SFP2 <-> 138K lane 1 error-free both ways (60 s, PRBS-31, 6.25 Gb/s)
```

### eyescan

```
python tools/ku5p.py eyescan [--lanes 0,1,2,3] [--rate 10|6|3] [--zynq USER@HOST [--ssh-key FILE] [--regbase ADDR]]
                             [--cols 17] [--rows 17] [--prescale 3]
```

This command draws each lane's statistical eye with the GTYs' own eye-scan
hardware, over the DRP (UG578, "RX Margin Analysis"). A second sampler runs
beside the data sampler, offset in phase (across -0.5..+0.5 UI) and in
voltage, and counts the bits where the two disagree. Where they never
disagree, the eye is open. It shows whether a lane receives a data eye at
all, and how large, which a PRBS checker that will not lock cannot say.

`--rate` changes the line rate first (a multi-rate build); `--zynq` also
puts an RK-ZYNQ7100 far end at the same rate, sending PRBS-31 (`--ssh-key`
and `--regbase` as for `qsfp-peer`). The Wizard
leaves the scan circuit off, so the command turns it on and resets the
receivers. The scan compares at the GTYs' internal width (32 bits at 3.125
to 10.3125 Gb/s, 64 at 25.78125), left-justified in the sampled word, and
masks the rest. In DFE mode each point takes two counts, one per threshold
sign. A lane with no open point at the center of the eye is a FAIL. Each
point counts up to 65,535 x 2^(1+prescale) x the user width (64 bits at
3.125 to 10.3125 Gb/s), so the default prescale of 3 resolves a BER down to
about 1.5e-8 in a few seconds per lane.

⚠ **After about half of all RX resets, a lane's scan sampler comes up on the
wrong phase**: every sample counts as an error, even at the eye's center,
while the lane's PRBS checker is locked and error-free. The next reset clears
it or not, at random, independently per lane. The command checks each lane
before scanning it: a lane that is PRBS-clean but saturates the center is
out of phase, and it gets another RX reset (at most 16, each one reported)
while the lanes already in phase are scanned. A lane that is not receiving
the pattern is scanned as it is.

Lane 3 at 10.3125 Gb/s from the Zynq, through the active optical cable:

```
  lane 3 at 10.3125 Gb/s (DFE; columns -0.5..+0.5 UI, rows +305..-305 mV; ' ' no errors, . < 1e-6, : < 1e-4, + < 1e-2, # worse)
     +305 mV |#################|
     +266 mV |#################|
     +228 mV |#################|
     +190 mV |#################|
     +154 mV |#######+#########|
     +115 mV |####+:  .::++####|
      +77 mV |###+:      .:+###|
      +38 mV |##+:         :+##|
       +0 mV |##+.          :+#|
      -38 mV |###+.        .+##|
      -77 mV |###++.      .+###|
     -115 mV |#####+:..::++####|
     -154 mV |#################|
     -190 mV |#################|
     -228 mV |#################|
     -266 mV |#################|
     -305 mV |#################|
  lane 3: eye open 0.56 UI wide, 154 mV high at the center
```

### eth

This command works with raw frames through the MAC's registers, following
[`pl/board/ETH_HOST.md`](../pl/board/ETH_HOST.md). The IPv4, ICMP and UDP
checksums are computed on the host. The MAC is gigabit only. `--mac` sets the
board's MAC address for `dhcp`, `ping` and `serve` (default
`02:00:00:5c:05:04`).

- `eth` or `eth status` reports the PHY state, the RX_CLK kHz, LINK and
  TXCLK_OK, the MAC address, the ring, and the counters. It watches RX bursts
  for 2 s, because a moving count is the real proof of a link. The result is
  SKIP with no gigabit link, or with a link but no traffic.
- `eth dhcp` runs a full DORA exchange and prints the lease. `--release`
  sends a DHCPRELEASE afterwards. No lease fails.
- `eth ping IP [--count N]` sends N echo requests (default 4). It first sends
  ARP for the target, or for the gateway when the target is off-link, then
  reports the replies and the RTT. The RTT includes the UART bridge, about
  13 ms. The board takes its address from DHCP, or from `--ip A.B.C.D
  [--mask M] [--gw G]` (mask default 255.255.255.0). It answers ARP requests
  for that address while it waits. No reply fails.
- `eth serve [--ip A.B.C.D] [--seconds N]` answers ARP and ICMP echo
  requests for the board's address (from DHCP unless `--ip` is given) for N
  seconds (default 60), so another machine can ping it. It sends a gratuitous
  ARP first. The result is SKIP if nobody pings the board.

```
$ python tools/ku5p.py --port PORT eth
  wrapper ID 0x45544801   CTRL 0x0018   STATUS 0x0379
  PHY: PHYRST_n 1, busy 0, phase running; RX_CLK 125,000 kHz (present 1, gigabit 1); LINK 1; TXCLK_OK 1
  emac: STATUS 0x10 (link 1, rx ready 0, overflow 0); MAC 02:00:00:5c:05:04; RX ring 0 now, 0 most
  counters: TX 0  RX bursts 0  RX frames 0  FCS errors 0  PHY errors 0
  RX bursts +40 in 2 s
eth: PASS -- gigabit link up, traffic seen

$ python tools/ku5p.py --port PORT eth dhcp
  link up (RX_CLK 125,000 kHz), MAC 02:00:00:5c:05:04
    DHCPDISCOVER xid 0xe9a3a35e (try 1)
    DHCPOFFER 192.168.1.77 from 192.168.1.1
    DHCPACK 192.168.1.77
  lease:
    address      192.168.1.77
    netmask      255.255.255.0
    router       192.168.1.1
    ...
eth: PASS -- lease 192.168.1.77

$ python tools/ku5p.py --port PORT eth serve --ip 192.168.1.99 --seconds 60
  link up (RX_CLK 125,000 kHz), MAC 02:00:00:5c:05:04
  static address 192.168.1.99/255.255.255.0
  answering ARP and ping for 192.168.1.99 for 60 s (try: ping 192.168.1.99)
    ARP: 192.168.1.50 (02:00:00:00:aa:01) asked for 192.168.1.99; answered
    ICMP echo from 192.168.1.50 id 16962 seq 1 (10 data bytes): replied
  answered 1 ARP request(s) and 1 echo request(s); 2 frames examined; 0 bad frames dropped
eth: PASS -- 192.168.1.99: 1 pings answered
```

### all

`all` runs these tests in sequence: info, both-ports (100 rounds), leds,
keys, dip, pmod, misc, freq, fan, beep (one 880 Hz, 100 ms tone), sysmon, eeprom
(without the hexdumps), baro, temp, flash, ddr (`--ddr-size`, default 64M),
sd, hdmi, qsfp (through the cage only, for `--qsfp-seconds`, default 10), and
eth status. It then prints a summary table and a total line. The exit code is
1 if any test failed, and 0 otherwise. A SKIP means an absent part, not a
failure. `--with-eeprom-write` adds the EEPROM write test on U25 and U4,
after `eeprom`.

```
== summary ==
  info        PASS  KU5P v1.0, built 2026-01-01 00:00:00, up 00:01:00.000
  both-ports  PASS  both ports answer; 200 concurrent command pairs, none torn
  ...
  temp        SKIP  no presence pulse on J11 (DQ high): no DS18B20 plugged in
  ...
  qsfp        SKIP  no lane's PRBS checker locked through the cage: no plug in J14, or ...
  eth         PASS  gigabit link up, traffic seen
all: PASS -- 18 PASS, 0 FAIL, 2 SKIP
```

## Layout

| File | What |
|---|---|
| `ku5p.py` | the command line: argument parsing and the `all` table |
| `ku5p/bridge.py` | the UART bridge protocol client |
| `ku5p/bridgeport.py` | opening the serial port, through a serbridge when one holds it |
| `ku5p/regs.py` | window bases of the address map |
| `ku5p/report.py` | `Result` (report lines, verdict), hexdump |
| `ku5p/sysinfo.py` | info, USR_ACCESS decoding, both-ports |
| `ku5p/gpio.py` | leds, keys, dip, pmod, misc |
| `ku5p/freq.py` | frequency counters and the channel map |
| `ku5p/fanbeep.py` | fan and buzzer |
| `ku5p/sysmon.py` | SYSMON |
| `ku5p/i2c.py`, `ku5p/eeprom.py` | the I2C master, 24Cxx access, scan, dumps, write test |
| `ku5p/ports.py` | finding the CP2105 and its Standard and Enhanced ports |
| `ku5p/baro.py` | the MS5607/MS5611 barometer over SPI, CRC4, compensation |
| `ku5p/ds18b20.py` | 1-Wire master, DS18B20, CRC8 |
| `ku5p/flash.py` | configuration flash, read only |
| `ku5p/ddr.py` | DDR4 single word, AUTOINC stream, BIST |
| `ku5p/sd.py` | micro-SD, read only; CID, CSD, OCR, MBR, GPT header |
| `ku5p/hdmi.py` | HDMI video and audio |
| `ku5p/ddc.py` | the HDMI DDC probe over the unlabeled bank-84 pins, EDID decoding |
| `ku5p/qsfp.py` | QSFP BER test, DRP |
| `ku5p/eyescan.py` | QSFP lane eye scan over the DRP |
| `ku5p/qsfp_peer.py` | the QSFP lanes against a far end through a breakout cable |
| `ku5p/zynqpeer.py` | the RK-ZYNQ7100's SFP GTX exerciser over ssh and `devmem` |
| `ku5p/m138peer.py` | the Tang Mega 138K Pro's SerDes PRBS peer over its UART bridge |
| `ku5p/zynq_m138.py` | the Zynq's SFP cages against the 138K Pro's, direct cables |
| `ku5p/eth.py`, `ku5p/netpkt.py` | the MAC, a small ARP/ICMP/DHCP stack; packet building and parsing |

## Unit tests

```
python -m unittest discover -s tools/tests -t tools
```

The tests need no board and no pyserial, and they run in about 2 s. The
pre-commit hook runs them.

- `tests/fakeboard.py` is a fake board. `FakeSerial` implements the bridge
  protocol byte by byte against a register map of peripheral models, each
  written from its RTL module's header. Behind the models are device models:
  24Cxx EEPROMs (with page wrap, write cycle and WP), the barometer (MS5607 or
  MS5611), the DS18B20, the MT25QU (with the lock's allow-list), an SD card,
  the GTYs' PRBS counters, and a LAN peer. The LAN peer is a router with DHCP
  and a host that answers ping. It packs its packets by hand and checks the
  board's checksums. A fake clock makes the timed tests instant.
- `test_pure.py` checks the pure functions against published vectors: the
  MS5611 and MS5607 datasheets' worked examples and AN520's CRC4 example,
  Maxim AN27's CRC8 example and the DS18B20 power-on scratchpad, the classic
  IPv4 header (B861) and the Windows ping packet (4D5A), a hand-worked UDP
  checksum, DHCP/ARP/ICMP round trips, CID/CSD/OCR/MBR decoding, and
  USR_ACCESS, plus the smaller decoders (JEDEC ID, SFDP, BER bound, sizes, PMOD
  pin names, hexdump).
- `test_ports.py` finds the CP2105 in port lists shaped like Windows' and
  Linux's, and refuses to guess with none, two, or ports it cannot tell
  apart.
- `test_freshness.py` runs `pl/board/freshness.sh` under bash against
  scratch inputs; it is skipped where bash is absent.
- `test_bridge.py` covers framing, splitting at 256 words, fixed-address
  commands, bus-timeout status, unknown commands, garbage before the sync
  byte, and short replies.
- `test_board.py` runs every command against the fake board. It checks the
  healthy verdict and the defect or absence each command exists to catch: a
  torn pair, a dead or off-frequency clock, a 3-pin fan, a bad CRC, a missing
  EEPROM, a U16 whose WP does not hold (restored), BIST errors, no card, no
  plug, crossed or noisy QSFP lanes, and no link. For `qsfp-peer` a breakout
  cable joins the QSFP model to a model of the Zynq's exerciser, reached
  through a fake ssh that runs the tool's `devmem` scripts: legs on any
  lanes, P/N swaps, dead or crossed directions, and errors at either end;
  the same cable joins a model of the 138K Pro's registers behind its UART
  bridge (a wrong rate build, bit order, no reference clock). It checks the safety rules
  directly: the SD card sees no write or unlock, the flash sees only read
  opcodes, and `all` writes no EEPROM (and never U16).
