# hh-xcku5p coverage

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

[README](../README.md) · [Design](hh-xcku5p-design.md)

## Collection

All 22 manifest benches pass with Verilator 5.049, native Windows MSVC,
and the shared runner. The separate four-state housekeeping test and MIG reset
model test run under Icarus and are excluded from these coverage totals.
This is a software simulation baseline. Release source trees (Git object IDs):

- `hh-xcku5p-dev/pl/board/rtl/`: `c1b01d4e8c95cb7a46f849e0594a2bf1f0e91ebe`
- `hh-xcku5p-dev/pl/sim/`: `4ec138042ca687e5dbc6186cfe1c7215e74bc9d8`
- `hh-uart/rtl/`: `93b0c0154e0ec714b2e0a1fcfc879afe8e575c5d`
- `hh-hdmi/rtl/`: `16ecf24751d0d378d19bbb9178e8fe2681bd567d`
- `hh-emac/rtl/`: `a386bbd90d92def26bbf2f03c2d7f9a33e3b4f8b`
- `hh-sdcard/rtl/`: `26f41b411088073fdbe8a9717f434217c8aa8444`

These content identities remain valid when commit history is repackaged.

Coverage points are merged across instances by logical identity. From the
repository root, regenerate the measurements and table with:

```sh
python ../retrosim-build/tools/bench_suite.py pl/sim/suite.json --mode coverage --jobs 2 --output tmp/coverage
python pl/sim/cov_summary.py tmp/coverage/merged.dat --md
```

Replace the table below with the summary output; retain and review the collection
provenance and hole triage. `--missed` lists uncovered line and branch points.
Run the full suite when refreshing this baseline; a filtered run has a narrower
scope. Coverage is optional and is not a commit gate.

## Design RTL

| File | Line | Branch | Toggle |
|---|---:|---:|---:|
| `ku5p_bus_arb.sv` | 100.0% (5/5) | 100.0% (18/18) |  95.8% (550/574) |
| `ku5p_bus_cdc.sv` | 100.0% (8/8) | 100.0% (20/20) |  91.8% (483/526) |
| `ku5p_bus_decode.sv` | 100.0% (21/21) | 100.0% (14/14) |  75.9% (2289/3014) |
| `ku5p_ddr4.sv` |  93.5% (58/62) |  92.7% (76/82) |  76.8% (4509/5868) |
| `ku5p_eth.sv` |  96.8% (60/62) | 100.0% (32/32) |  24.6% (821/3336) |
| `ku5p_fan_beep.sv` |  93.5% (29/31) |  95.8% (23/24) |  45.6% (308/676) |
| `ku5p_freq_bank.sv` | 100.0% (8/8) | 100.0% (12/12) |  38.1% (122/320) |
| `ku5p_freq_chan.sv` | 100.0% (13/13) | 100.0% (16/16) |  47.2% (136/288) |
| `ku5p_gpio.sv` | 100.0% (27/27) | 100.0% (20/20) |  46.8% (443/946) |
| `ku5p_gt_userclk.sv` | 100.0% (1/1) | 100.0% (2/2) | 100.0% (14/14) |
| `ku5p_hdmi.sv` | 100.0% (42/42) | 100.0% (38/38) |  40.7% (972/2386) |
| `ku5p_hdmi_clocks.sv` | -- | -- | 100.0% (30/30) |
| `ku5p_i2c.sv` |  90.4% (47/52) |  98.2% (55/56) |  57.0% (441/774) |
| `ku5p_onewire.sv` |  89.3% (25/28) |  98.2% (55/56) |  58.7% (545/928) |
| `ku5p_qsfp.sv` |  88.5% (100/113) |  96.1% (98/102) |  34.3% (2062/6008) |
| `ku5p_qspi.sv` |  89.5% (17/19) |  95.7% (44/46) |  70.1% (255/364) |
| `ku5p_sd.sv` |  97.3% (36/37) |  95.2% (40/42) |  44.1% (878/1990) |
| `ku5p_spi.sv` |  85.7% (6/7) | 100.0% (26/26) |  51.5% (137/266) |
| `ku5p_sys_regs.sv` | 100.0% (16/16) | 100.0% (10/10) |  43.6% (364/834) |
| `ku5p_sysmon.sv` | 100.0% (4/4) | 100.0% (12/12) |  60.4% (186/308) |
| `ku5p_tone.sv` |  94.7% (252/266) | 100.0% (14/14) |  82.1% (578/704) |
| `ku5p_uart_bridge.sv` |  96.4% (27/28) | 100.0% (50/50) |  86.9% (770/886) |
| `ku5p_video_pattern.sv` | 100.0% (27/27) | 100.0% (16/16) |  80.6% (477/592) |
| **TOTAL** |  94.5% (829/877) |  97.6% (691/708) |  54.9% (17370/31632) |

## Hole triage

The isolated Icarus housekeeping bench instantiates `ku5p_board.sv` to check
four-state startup and LED timing. The top is excluded from this coverage
report; other top-level wiring is checked by build and elaboration. Misses include defensive defaults,
unvisited sine-table entries, configuration readback, DDR4 watchdogs, receive-FIFO
overflow, QSFP DRP error-counter saturation. The counts include these
uncovered points; they are not waived as unreachable. Sibling cores and behavioral
models are excluded by `pl/sim/coverage.vlt` and the summary's design-file filter.

`ku5p_uart_bridge_tb` uses one TXD net per port to avoid stale monitor reads
with MSVC `/O2` and `VL_TIME_CONTEXT`. The optional
`pl/sim/time_context/check.ps1` regression checks that configuration.
The shared runner does not define `VL_TIME_CONTEXT`.
