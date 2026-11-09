# hh-xcku5p-dev -- agent and contributor guide

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

Humans and agents use the same documentation. Read it before making changes:

- [README.md](README.md): what the repository holds, the tools and sibling
  repositories it needs, and the checks.
- [doc/XCKU5P_User_Guide.md](doc/XCKU5P_User_Guide.md): the board.
- [doc/hh-xcku5p-design.md](doc/hh-xcku5p-design.md): the architecture,
  address map, safety interlocks, and verification scope.
- [pl/README.md](pl/README.md): building, programming, and simulation commands.
- [pl/board/SPEC.md](pl/board/SPEC.md): the conventions every RTL block and
  bench follows, the register bus and the UART protocol.
- [tools/README.md](tools/README.md): the host tool.
- [WORKFLOW.md](WORKFLOW.md): the bench runbook -- ports, loads and the rules
  the XCKU5P, RK-ZYNQ7100 and Tang Mega 138K Pro impose.
- [pl/board/ETH_HOST.md](pl/board/ETH_HOST.md): driving the Ethernet MAC from
  the host.

Rules that protect the hardware:

- Never write I2C addresses 0x58-0x5F on the EEPROM bus: the identification
  page lock is permanent.
- The micro-SD card and the configuration flash hold other data. Keep them
  write-locked, and keep the host tool free of write paths to them.

Run `pl/sim/run.sh` before committing RTL or bench changes; the pre-commit
hook (`git config core.hooksPath .githooks`) enforces it when iverilog is on
PATH.
