# hh-xcku5p-dev programmable logic

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

Build and load `ku5p_board`, the board exerciser controlled by the `ku5p` host tool.

## Documentation

| Document | Contents |
|---|---|
| [Design](../doc/hh-xcku5p-design.md) | Architecture, clocks, registers, safety interlocks, and verification. |
| [Block contract](board/SPEC.md) | RTL conventions, register bus, and UART protocol. |
| [Host tool](../tools/README.md) | Installation and board commands. |

## Repository layout

| Path | Contents |
|---|---|
| `board/rtl/` | Board wrappers and register blocks. |
| `board/xdc/`, `board/ku5p_board_timing.tcl` | Pin and timing constraints. |
| `board/build.sh`, `board/build.tcl`, `board/sources.tcl` | Vivado build driver and source manifest. |
| `sim/` | Benches, device models, primitive stubs, and runners. |

## Requirements

See the root [requirements](../README.md#requirements) for tool versions and
sibling checkouts. Commands below run from the repository root.

## Getting started

### Building

Vivado 2026.1, driven through `vivado.sh` from the sibling repository
`retrosim-build`:

```sh
pl/board/build.sh synth [25|10|6|3] [ac|dc]     # IPs if needed, synth, place, route, bitstream
pl/board/build.sh impl  [25|10|6|3] [ac|dc]     # again from the post-synthesis checkpoint (constraint changes only)
pl/board/build.sh ip    [25|10|6|3] [ac|dc]     # only generate the DDR4 MIG and the QSFP GTY core
VIVADO_TARGET=<cable serial> pl/board/build.sh prog [25|10|6|3] [ac|dc]         # JTAG, volatile
VIVADO_TARGET=<cable serial> pl/board/build.sh prog-flash [25|10|6|3] [ac|dc]   # replaces the flash's bitstream
```

The rate argument selects the QSFP line rate the bitstream is built for:

| GBPS | Line rate | |
|---|---|---|
| `25` (default) | 25.78125 Gb/s | fixed: fractional-N QPLL0, 128-bit datapath |
| `10` | 10.3125 Gb/s | multi-rate: also 6.25 and 3.125 at run time |
| `6` | 6.25 Gb/s | fixed |
| `3` | 3.125 Gb/s | fixed |

A fixed build's core is the Wizard's own for that one rate, with nothing
switched at run time: the reference to compare the multi-rate build against.
The 10.3125 Gb/s build is the multi-rate one: its core has QPLL1 at a
12.5 GHz VCO beside QPLL0, and a write to QSFP register `0x038`
(`ku5p.py qsfp --rate` or `qsfp-peer --rate`) moves every lane to 3.125,
6.25 or 10.3125 Gb/s at run time. `ku5p_qsfp` rewrites each lane's
rate-dependent attributes over the DRP, moves the PLL selects and resets the
core; its header lists the attributes and where their values come from.
25.78125 Gb/s needs fractional-N QPLL0 and a 128-bit datapath, so it stays a
build of its own.

The coupling argument selects the QSFP receivers' coupling: `ac` (default) or `dc`,
which generates the GTY core with `RX_COUPLING DC` (termination floating),
for experiments with DC-coupled links; `ku5p.py qsfp` reports which one is
loaded (QSFP register `0x034`).

| Variable | Effect |
|---|---|
| `KU5P_BUILD` | the build area (default `C:/ku5p-build` on Windows, `~/ku5p-build` elsewhere) |
| `KU5P_INS_LOSS=<dB>` | sizes the GTY receivers' equalizer for that channel loss at Nyquist instead of the Wizard's 20 dB; the build's name gains `_l<dB>` |
| `VIVADO_TARGET` | a filter on Vivado's hardware targets: the board's JTAG cable serial when more than one cable is attached |

Each configuration builds in `$KU5P_BUILD/impl_ku5p_board_<gbps>[_dc][_l<dB>]/`,
outside the repository, because Vivado's IP flow fails on Windows paths near
260 characters. `prog` and `prog-flash` refuse an artifact older than board
RTL, constraints, build/IP scripts, or RTL in any of the four shared-core
siblings. The sibling check is conservative: even an unused RTL file can
require a rebuild. `ALLOW_STALE_BITSTREAM=1` explicitly bypasses the check.
This compares file modification times, not content hashes; rebuild after
restoring files with preserved timestamps. If `ip/ddr4_ku5p.tcl` changes,
remove the cached `$KU5P_BUILD/ip/ddr4` directory before rebuilding so the
MIG is regenerated with the new settings.

The build fails loudly: a port without a location of ours (`IS_LOC_FIXED`,
not `PACKAGE_PIN`, which the placer fills in), a timing anchor that matched
nothing, a GMII constraint that reached no path, or negative slack after
routing all stop it before the bitstream.

A representative 25.78125 Gb/s build closes with WNS +0.796 ns and WHS
+0.011 ns.

## Verification

```sh
pl/sim/run.sh [filter]
pl/sim/lint.sh [--fix]     # Verible lint and format check
pl/sim/cov.sh [filter]     # optional Verilator coverage
```

On Windows, `powershell -File pl/sim/time_context/check.ps1` builds the UART
bridge bench the way Verilator's own `--main` driver does under MSVC
(`VL_TIME_CONTEXT`, coverage, `/O2`) and requires it to pass; see the
[coverage baseline](../doc/coverage.md#hole-triage).

Run simulation before synthesis. The [verification specification](../doc/hh-xcku5p-design.md#verification)
lists the benches and recorded coverage limitations. The root
[verification guide](../README.md#verification) describes the commit hook.

## License

See the repository [license](../README.md#license).
