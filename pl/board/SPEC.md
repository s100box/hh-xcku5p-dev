# ku5p_board -- design contract

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

This is the contract every block of `pl/board` is written against: the
conventions, the bus, the address map and the UART protocol. Each block's
register layout is in its module's header comment (the Ethernet block's in
[`ETH_HOST.md`](ETH_HOST.md));
[the design document](../../doc/hh-xcku5p-design.md) describes the design as a whole and what it
measured on the board.

## Shape

The XCKU5P has no processor. The design is one bitstream whose
peripherals hang off **one 32-bit register bus**, and the host PC reaches that
bus through a small binary protocol on **both** CP2105 UARTs (UART1 = the
"Standard COM Port", H16/G16; UART2 = the "Enhanced COM Port", H17/G19). A
Python tool on the PC ([`tools/ku5p.py`](../../tools/README.md)) does every
test; the fabric only does what has to happen at wire speed (the DDR4 BIST, the GTY PRBS, the HDMI
stream, the Ethernet MAC, the SD engine).

## Conventions

- SystemVerilog, `` `default_nettype none `` at the top of every file,
  `` `timescale 1ns / 1ps ``, SPDX header
  `// SPDX-License-Identifier: MIT OR Apache-2.0` and
  `// SPDX-FileCopyrightText: 2026 Howard M. Harte`.
- Module names start `ku5p_`. One module per file, file named for it, in
  `pl/board/rtl/`. Benches are `pl/sim/<module>_tb.sv`, self-checking, and
  print a line beginning `<bench>: PASS` or `<bench>: FAIL ...`. A pass
  requires both the marker and exit status zero. They
  must run under Icarus (`iverilog -g2012`), so no classes, no
  `unique`/`priority` qualifiers, no interfaces.
- Xilinx primitives are instantiated only where unavoidable; benches use the
  models in `pl/sim/stubs/prims_<area>.sv`. Shared RTL from sibling repos
  (`../hh-uart`, `../hh-hdmi`, `../hh-emac`, `../hh-sdcard`) is referenced in
  place by relative path, never copied.
- `ku5p_uart_bridge`, `ku5p_freq_chan` and `ku5p_freq_bank` are also built
  in place by the sibling repository `mega138kpro-sfp`, the Tang Mega 138K
  Pro far end: change their ports or parameters together with it.
- Register blocks use synchronous active-low `rst_n`. The register-bus CDC
  asserts reset asynchronously on both sides when either domain resets and
  releases it through each domain's two-stage synchronizer; see
  [the clock/reset contract](../../doc/hh-xcku5p-design.md#clocks).
- The register clock is `clk` = **100 MHz** (MMCM from the 50 MHz U1 on E18).

## The register bus (in `clk`)

A single-outstanding request/acknowledge bus:

| Signal | Dir (at slave) | Meaning |
|---|---|---|
| `req` | in | one-cycle strobe: a request is presented |
| `we` | in | 1 = write, 0 = read (valid with `req` and held until `ack`) |
| `addr[N-1:0]` | in | byte offset inside the slave's window, word aligned (valid with `req` and held until `ack`) |
| `wdata[31:0]` | in | write data (valid with `req`, held until `ack`) |
| `ack` | out | one-cycle strobe: the request is complete; may come any number of cycles after `req`, including the next cycle |
| `rdata[31:0]` | out | read data, valid in the cycle `ack` is high |

The master never issues a second `req` before `ack`. A slave that ignores an
address still acks it (reads return 0). An address in no window is acked in
the next cycle with 0 and sets a sticky unmapped flag. The decoder
(`ku5p_bus_decode`) gives up on a slave after 65,536 cycles and acks with
`rdata = 32'hDEAD_BEEF` and a sticky timeout flag, so a slave in a dead clock
domain (no link, no card) can never hang the host.

A slave in another clock domain uses `ku5p_bus_cdc` to carry the request over
and the acknowledge back.

## Address map (byte addresses, 24-bit)

| Base | Size | Block | Module |
|---|---|---|---|
| `0x00_0000` | 256 B | system: ID, version, build time, scratch, uptime, status | `ku5p_sys_regs` |
| `0x00_0100` | 256 B | LEDs, keys, DIP switch, PMODs, misc pins | `ku5p_gpio` |
| `0x00_0200` | 256 B | frequency counters | `ku5p_freq_bank` |
| `0x00_0300` | 256 B | fan and buzzer | `ku5p_fan_beep` |
| `0x00_0400` | 1 KB | SYSMONE4 DRP (register n at `0x400 + 4n`) | `ku5p_sysmon` |
| `0x00_0800` | 64 B each | I2C masters: `0x800` PL_I2C (U4), `0x840` EEPROM bus (U16, U25), `0x880` FMC | `ku5p_i2c` x3 |
| `0x00_0900` | 64 B | SPI master for the barometer (MS5607) | `ku5p_spi` |
| `0x00_0A00` | 64 B | 1-Wire master (DS18B20 on J11) | `ku5p_onewire` |
| `0x00_0B00` | 64 B | configuration flash through STARTUPE3 | `ku5p_qspi` |
| `0x00_1000` | 4 KB | DDR4: BIST and single-word access | `ku5p_ddr4` |
| `0x00_2000` | 4 KB | micro-SD: control at `0x2000`, 512-byte buffer at `0x2800` | `ku5p_sd` |
| `0x00_3000` | 4 KB | HDMI: video, audio, HPD, 5V enable | `ku5p_hdmi` |
| `0x00_4000` | 16 KB | QSFP28 GTY: PRBS, loopback, counters, line rate, DRP (offsets from `0x1000` up read 0) | `ku5p_qsfp` |
| `0x01_0000` | 32 KB | Ethernet: `emac_core`'s 13-bit byte bus, byte n at `0x1_0000 + 4n` | `ku5p_eth` |
| `0x01_8000` | 256 B | Ethernet wrapper: PHY reset, speed straps, link detect, counters | `ku5p_eth` |

## The UART bridge protocol

8 data bits, no parity, 1 stop, **921,600 baud** on both ports (the CP2105's
Standard port tops out there). Big-endian throughout.

Host to board:

```
A5  CMD  A23..16  A15..8  A7..0  N  [ (N+1) x 4 data bytes, writes only ]
```

`N` is the word count minus one (1 to 256 words). Address bits 1:0 are
ignored, and an incrementing address wraps within 24 bits. `CMD`:

| CMD | Operation |
|---|---|
| `0x00` | ping: no bus access; the reply's status byte is followed by the 4-byte design ID |
| `0x01` | read N+1 words, address incrementing by 4 |
| `0x02` | write N+1 words, address incrementing by 4 |
| `0x03` | read N+1 words from one address (a FIFO register) |
| `0x04` | write N+1 words to one address |

Board to host: `5A STATUS [ (N+1) x 4 data bytes, reads only ]`. For a write,
the reply comes after the last word is acknowledged. `STATUS` bit 0 = at
least one word timed out on the bus (it reads `0xDEADBEEF`); bit 1 = unknown
`CMD` (the reply is `5A 02`, and no data follows).

Bytes before an `A5`, and bytes that arrive while a command executes or
replies, are discarded. A frame with more than 20 ms between two of its bytes,
or with a framing error, is abandoned, so a host can always resynchronize by
waiting. Write data is collected in full before the bus is requested, so an
abandoned frame writes nothing.

The two bridges share the bus through `ku5p_bus_arb`, which grants a whole
command at a time, so a multi-word command from one port is never interleaved
with the other's.

## Blocks

Register layouts are defined in each module's header comment. Fixed points
the host tool depends on:

- `SYS 0x00` ID reads `0x4B55_3550` ("KU5P"); `0x04` version; `0x08`
  USR_ACCESS (Vivado's bitstream timestamp); `0x0C` scratch (RW); `0x10`
  uptime in milliseconds; `0x14` status: [0] register-clock MMCM locked,
  [1] DDR4 calibrated, [2] reads 0, [3] all four QSFP lanes PRBS-locked, [4] SYSMON
  over-temperature, [5] Ethernet interrupt, [16] bus timeout sticky and
  [17] unmapped-address sticky (write 1 to clear either); `0x18` status 2,
  the GPIO block's misc inputs in [31:16]; `0x1C` a free-running cycle count.
- Every block that can be absent on the wire (the DS18B20, an FMC card, the
  QSFP link, the Ethernet link, the SD card) reports its presence explicitly,
  never by timing out.

## Simulation

`pl/sim/run.sh [filter]` runs every bench described by a file
`pl/sim/benches/<bench>.f` (or only those whose name contains `filter`). A
`.f` file has one entry per line, paths relative to the repository root
(`../hh-uart/...` reaches a sibling repo); `#` starts a comment, and a line
beginning with `-` supplies a compiler option. Entries support shell-style
quoting; use forward slashes in paths. The bench top is the file's basename.
[`suite.json`](../sim/suite.json) configures the shared Python runner: it
compiles with `iverilog -g2012 -Wall -Wimplicit`, runs `vvp -n`, and requires
both exit status zero and a line beginning `<bench>: PASS`. Timeouts and
failed benches return nonzero. The [shared service reference](https://github.com/s100box/retrosim-build/blob/main/doc/host-services.md#3-manifest-benches-and-coverage)
defines manifest parsing, bounded concurrency, logs and compile receipts.

Primitive models for simulation live in `pl/sim/stubs/prims_<area>.sv`, one
file per area of the design, so no two blocks edit the same file. Device
models live in `pl/sim/models/`.

Tools: Python 3.10+ and `retrosim-build` are required alongside Icarus. Shared
tool discovery resolves the OSS CAD Suite and puts both its `bin` and `lib`
directories on PATH on Windows, including for Icarus child programs.
