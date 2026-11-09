# ku5p host tool

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

Python command-line access to the `ku5p_board` register bus and board tests.

## Documentation

| Document | Contents |
|---|---|
| [Host-tool guide](../doc/host-tool-guide.md) | Serial setup, commands, output interpretation, and safety rules. |
| [Design](../doc/hh-xcku5p-design.md) | Hardware architecture and register blocks. |
| [Ethernet host interface](../pl/board/ETH_HOST.md) | MAC access from host software. |

## Repository layout

| Path | Contents |
|---|---|
| `ku5p.py` | CLI entry point. |
| `ku5p/` | Protocol, peripheral drivers, and subcommands. |
| `tests/` | Host unit tests and a simulated board. |

## Requirements

Python 3.9 or later and pyserial. Peer tests using the RK-ZYNQ7100 also need
the host's SSH client. See [serial setup](../doc/host-tool-guide.md#running-it)
for port discovery and optional serial-port sharing.

## Getting started

From the repository root, with the board design loaded:

```sh
python tools/ku5p.py --help
python tools/ku5p.py info
python tools/ku5p.py all
```

Read the [command reference](../doc/host-tool-guide.md#commands) before
running peripheral-specific tests. The tool provides no SD-card or
configuration-flash write command and rejects EEPROM identification-page writes.

## Verification

From the repository root:

```sh
python -m unittest discover -s tools/tests -t tools
```

Tests need only Python and do not connect to hardware. Their scope and the
fake-board model are described in the [guide](../doc/host-tool-guide.md#unit-tests).

## License

See the repository [license](../README.md#license).
