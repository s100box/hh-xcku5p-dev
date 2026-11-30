# hh-xcku5p-dev

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

Constraints, hardware documentation, a board exerciser, and a Python host
tool for the XCKU5P development board with an AMD Kintex UltraScale+
`xcku5p-ffvb676-2-i` FPGA.

Board listing: [XCKU5P development board on AliExpress](https://www.aliexpress.us/item/3256811759855649.html).

## Documentation

| Document | Contents |
|---|---|
| [Board guide](doc/XCKU5P_User_Guide.md) | Hardware, pin provenance, electrical limits, and validation status. |
| [Design](doc/hh-xcku5p-design.md) | Architecture, clocks, register blocks, safety interlocks, and verification. |
| [Coverage](doc/coverage.md) | Measured simulation baseline, its collection scope, and uncovered cases. |
| [PL build guide](pl/README.md) | Bitstream configurations, synthesis, and programming. |
| [Block contract](pl/board/SPEC.md) | RTL conventions, register bus, and UART protocol. |
| [Host tool](tools/README.md) | Setup and command reference. |
| [Workflow](WORKFLOW.md) | Bench setup and tests with the optional far-end boards. |
| [RTL style](https://github.com/s100box/retrosim-build/blob/main/doc/rtl-style.md) | Shared formatting, local lint exceptions, and checked scope. |

## Repository layout

| Path | Contents |
|---|---|
| `XCKU5P_master.xdc`, `xdc/` | Master pin constraints and reusable DDR4 pin assignments. |
| `ip/` | Tcl configurations for DDR4, QSFP GTYs, and native HDMI TX. |
| `pl/` | Board RTL, constraints, build scripts, and simulations. |
| `tools/` | Python host tool and tests. |
| `doc/` | Hardware and design references. |

## Requirements

The user guide and the master XDC need nothing else. The example design, its
simulation benches and its build need the tools and sibling repositories
below.

### Tools

| Tool | Needed for |
|---|---|
| AMD Vivado 2026.1 | `pl/board/build.sh`: IP generation, synthesis, implementation, programming. The design is built and timing-closed with this version. |
| Icarus Verilog (`iverilog`, `vvp`) with `-g2012` support, for example from oss-cad-suite; verified with Icarus 14.0 | `pl/sim/run.sh`, the simulation benches |
| A POSIX shell (bash for `build.sh`; Git Bash on Windows) | the build and the bench runner |
| Python 3.9 or later, and pyserial | `tools/ku5p.py`. Its unit tests need only Python. `qsfp-peer --zynq`, `eyescan --zynq` and `zynq-m138` also run `ssh` from the PC. |
| Python 3.10 or later | shared simulation, coverage, and hook checks in `retrosim-build` |
| [Verible](https://github.com/chipsalliance/verible) (`verible-verilog-lint`, `verible-verilog-format`); verified with v0.0-4053 | `pl/sim/lint.sh` and the commit hook's lint and format check. Found through `VERIBLE_ROOT`, else `verible_root` in the host's untracked `retrosim-build/toolchain.local.ninja`, else `~/verible/verible-*` (`retrosim-build/hooks/gate-env.sh` resolves it) |
| Verilator 5 (`--timing`), a C++20 compiler and `make` on POSIX, or Visual Studio with CMake/Ninja on Windows | `pl/sim/cov.sh`, the optional coverage report; not a gate |

### Sibling repositories

The build and the benches use shared cores in place, by relative path. Nothing
is copied. Check these repositories out **next to this one**, in the same
parent directory:

| Repository | Provides | Needed by |
|---|---|---|
| `hh-uart` | `uart_baud_dds`, `uart_rx_core`, `uart_tx_core` | build, benches |
| `hh-hdmi` | the TMDS encoder, data-island packets, audio source and the UltraScale+ 10:1 serializer | build, benches |
| `hh-emac` | the Ethernet MAC (`emac_core`) and its GMII binding (`emac_gmii_xilinx`) | build, benches |
| `hh-sdcard` | the SD engine (`hh_sdcard`, native 4-bit `sd_sd4`), and the card model the SD bench runs against | build, benches |
| `retrosim-build` | Vivado wrappers, tool discovery, manifest simulation and coverage runners, and hook checks | builds, benches, coverage, commit checks |
| `hh-rk-zynq7100-dev` | optional: the RK-ZYNQ7100 board's design, whose SFP transceivers are the far end for `ku5p.py qsfp-peer`. It runs on that board, so only that board needs it | `qsfp-peer --zynq`, `eyescan --zynq`, `zynq-m138` |
| `mega138kpro-sfp` | optional: `m138_peer`, a Tang Mega 138K Pro Dock design whose two SFP+ cages are the far end for `ku5p.py qsfp-peer --m138` and `zynq-m138`. It is a Gowin design that runs on that board, so only that board needs it | `qsfp-peer --m138`, `zynq-m138` |
| `retrosim-transports` | optional: `serbridge`, a serial-console logger and RFC 2217 sharing service | shared serial-port access; also the standalone SD benchmark host |
| [retrosim-core](https://github.com/s100box/retrosim-core/blob/main/README.md) | shared Rust interfaces required by `retrosim-transports` | building the optional Rust tools |
| [hh-tftpd](https://github.com/s100box/hh-tftpd/blob/main/README.md) | optional: standalone TFTP server with no crate dependencies | RK-ZYNQ7100 network boot; other compatible TFTP servers can substitute |

```
parent/
  hh-xcku5p-dev/     this repository
  hh-uart/
  hh-hdmi/
  hh-emac/
  hh-sdcard/
  retrosim-build/
  hh-rk-zynq7100-dev/   optional, for the RK-ZYNQ7100 far end
  mega138kpro-sfp/      optional, for the Tang Mega 138K Pro far end
  retrosim-transports/  optional, for serbridge and the SD benchmark host
  retrosim-core/        required by those Rust tools
  hh-tftpd/            optional, for RK-ZYNQ7100 network boot
```

[`pl/board/sources.tcl`](pl/board/sources.tcl) lists every shared file the
build reads, and each bench's `.f` file under `pl/sim/benches/` lists what it
compiles. A missing sibling stops the build with a message naming the file,
and makes the benches that use it fail to compile.

Only the listed RTL cores and SD card model are used from these siblings.
Their standalone CPU/firmware demonstrations and Rust harnesses have additional
dependencies, documented in their own READMEs; those are not needed for
`ku5p_board`. The optional serial-port sharing service is described in the
[host-tool guide](doc/host-tool-guide.md).

## Getting started

From the repository root, after installing the requirements:

```sh
pl/board/build.sh synth
VIVADO_TARGET=<cable-serial> pl/board/build.sh prog
python tools/ku5p.py all
```

Run the verification commands below before synthesis. See the
[PL build guide](pl/README.md#getting-started) for line-rate selection and
programming options, and the [host-tool guide](doc/host-tool-guide.md#serial-ports) for serial ports.

**Hardware safety:** never write I2C addresses `0x58`–`0x5F` on the EEPROM
bus; identification-page locking is permanent. The host tool keeps the SD
card and configuration flash read-only. Check the
[board limitations](doc/XCKU5P_User_Guide.md) before connecting peripherals.

## Verification

```sh
pl/sim/run.sh [filter]                               # the RTL benches, iverilog on PATH
pl/sim/lint.sh                                       # Verible lint and format check
python -m unittest discover -s tools/tests -t tools  # the host tool
```

Enable the pre-commit hook once per clone with
`git config core.hooksPath .githooks`. On every commit it checks that each
shell script parses and each Python file compiles, runs the host tool's
unit tests, and runs `pl/sim/lint.sh`. When anything under `pl/board/rtl/`
or `pl/sim/` is staged, it also runs `pl/sim/run.sh`. Without Verible or
iverilog, the hook warns that it skipped the check that needs it.

### RTL style

`pl/sim/lint.sh` runs Verible lint and the format check over every tracked
`.sv` file: the board RTL, the benches, the behavioral models and the
primitive stubs. It writes nothing; `pl/sim/lint.sh --fix` applies the
formatter first. It exits 2 when Verible is not found. `.verible.format` is
the shared release profile described in the
[RTL style guide](https://github.com/s100box/retrosim-build/blob/main/doc/rtl-style.md).

`.rules.verible_lint` turns off `parameter-name-style`, because localparams
here are ALL_CAPS like parameters. `.verible_lint.waive` waives three rules
for named files, each with its reason:

- the UNISIM primitive stubs keep the vendor's module names, several cells to
  a file, and untyped parameters;
- the GTY model keeps the generated IP's module name;
- the board top's `KU5P_BUS` macro expands to named connections that Verible
  reads as positional.

The repository tracks no legacy Verilog and no generated IP. Vivado generates
the DDR4, GTY and HDMI cores from `ip/*.tcl` into the build directory,
outside the checked scope. The shared cores are checked by their own
repositories.

## License

Licensed under either [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE), at your option.
