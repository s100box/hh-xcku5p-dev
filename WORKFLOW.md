# hh-xcku5p-dev bench workflow

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

The bench runbook for the three boards this repository drives: the XCKU5P,
the RK-ZYNQ7100 and the Tang Mega 138K Pro Dock. Commands run from the
repository root in Git Bash. [`tools/README.md`](tools/README.md) documents
each `ku5p.py` command in full; this file says how to bring the rig up and
what to watch for.

The commands below use these shell variables; set them once for your rig:

```sh
ZYNQ=root@<zynq-address>     # ssh destination of the RK-ZYNQ7100
KEY=~/.ssh/id_ed25519        # an ssh key the Zynq accepts
M138=<port>                  # the 138K Pro dock debugger's channel B (COMn or /dev/ttyUSBn)
CABLE=<cable-serial>         # the XCKU5P's JTAG cable serial, for VIVADO_TARGET
```

## The rig

| Board | Control | Load a design | Notes |
|---|---|---|---|
| XCKU5P | CP2105 UART bridge at 921600 baud, found automatically by `ku5p.py` | `VIVADO_TARGET=$CABLE pl/board/build.sh prog 10` (JTAG, volatile) | The configuration flash may hold another design: load with `prog`, not `prog-flash` |
| RK-ZYNQ7100 | `ssh -i $KEY $ZYNQ` (dropbear: no sftp, pipe files through ssh); serial console | QSPI U-Boot can load the full design from SD (`/rkz7100.bin` on FAT); `fpga_manager` loads others (below). Direct BootROM SD boot remains unqualified | Never type on the console while it boots: a keystroke stops U-Boot at `Zynq>` (type `boot`) |
| Tang Mega 138K Pro Dock | UART bridge at 115200 on `$M138`, the dock debugger's channel B | `../mega138kpro-sfp/fpga/build.sh prog 3\|6` (JTAG into SRAM) | Never write to the debugger's channel A |

Only one Vivado runs at a time, and Gowin's `gw_sh` and `programmer_cli` never
overlap each other.

## Bitstreams

- **XCKU5P:** `pl/board/build.sh synth 10` is the multi-rate build. It comes up
  at 10.3125 Gb/s, and `ku5p.py qsfp-peer --rate 3|6|10|all` switches it to
  3.125 or 6.25 Gb/s at run time. `KU5P_INS_LOSS=<dB>` sets the GTY
  equalizer's channel-loss assumption (build suffix `_l<dB>`); the default is
  the Wizard's 20 dB. Output goes to
  `$KU5P_BUILD/impl_ku5p_board_<gbps>[_dc][_l<dB>]` (see
  [`pl/README.md`](pl/README.md#building)).
- **138K Pro:** built in the sibling repository `mega138kpro-sfp`
  (`fpga/build.sh synth 3` or `6`), one line rate per bitstream (`3` =
  3.125, `6` = 6.25). The SerDes IP comes only from the Gowin IDE; that
  repository's README says how to generate it. `10` builds, but its IP expects a 125 MHz
  reference and the dock's is 100 MHz, so it runs at 8.25 Gb/s, not 10.3125.
- **Zynq:** the full design in `hh-rk-zynq7100-dev/pl/board` includes the
  GTX exerciser at `0x8010_0100`, with TX swing in CTRL[19:16] and RXLPMEN
  in CTRL[30]. Convert its bitstream with that repository's `pl/bit2bin.py`,
  copy the result to `/lib/firmware/rkz7100.bin`, and load it for a session:
  `echo 0 > /sys/class/fpga_manager/fpga0/flags; echo rkz7100.bin > /sys/class/fpga_manager/fpga0/firmware`.
  A reboot loads the design selected by the board's boot configuration.

## Rules the hardware imposes

- **Zynq rate-switch wedge.** After long runs at 10.3125 Gb/s, the first
  switch down to 6.25 or 3.125 can leave the Zynq's GTX receiver in reset.
  The cause is not established. Sweep rates low to high (`--rate all` does). A transition
  through rate 2 back to the requested rate can recover some receiver-reset
  failures; persistent failures may require a PL reload or reboot. See the
  RK-ZYNQ7100 recovery procedure (`../hh-rk-zynq7100-dev/doc/hh-rk-zynq7100-design.md#82-transceiver-validation`)
  for the observed cases; the host tool does not promise automatic recovery.
- **138K Pro false CDR lock.** A Gowin receiver can lock to the wrong
  frequency with its CDR flag high: at 3.125 Gb/s its RX clock reads about
  43.4 MHz instead of 39.06. A PCS reset does not clear this; a PMA reset
  does. `m138peer.configure()` always issues a PMA reset, so the `ku5p.py`
  commands are safe; hand-written scripts must do the same (CTRL bit 1).
- **The Zynq's counters are 32 bits.** They saturate after 2^32 40-bit words:
  about 27 s at 6.25 Gb/s and 55 s at 3.125. `qsfp-peer` caps `--seconds`
  at 95 % of that (15, 26 and 52 s), and `zynq-m138` splits long runs into
  windows of that length.
- **Never write I2C addresses 0x58-0x5F** on the XCKU5P's EEPROM bus (the ID
  page lock is permanent).
- **The Zynq's SFP transmitters are off until TX_DISABLE is driven low.** A
  passive cable ignores the pin; an optical module or AOC leg does not, and
  the Zynq then reaches no QSFP lane while the other direction is clean.
  Hold both low for the session (a reboot releases them):
  `ssh -i $KEY $ZYNQ 'setsid nohup gpioset --mode=signal gpiochip0 106=0 107=0 >/dev/null 2>&1 </dev/null &'`.
  `gpioget gpiochip0 106 107` reads 0 0 while it is held.

## QSFP cabling

Use a QSFP+ to 4x SFP+ active optical cable. The board has no AC-coupling
capacitors on its QSFP lines, so passive copper (DAC cables, loopback plugs)
is not reliable at any rate
([user guide section 11](doc/XCKU5P_User_Guide.md#11-qsfp28)). Put two legs
in the far end's SFP cages; both far ends find the leg-to-lane mapping and
polarity themselves, so any two legs in either cage work. Move the legs to
cover the other two lanes. The Zynq covers 3.125, 6.25 and 10.3125 Gb/s, the
138K Pro 3.125 and 6.25. `ku5p.py eyescan` draws the lanes' eyes through the
same cable.

## Tests

```sh
# XCKU5P QSFP lanes against the Zynq's SFP cages (two cable legs in SFP1/SFP2, TX_DISABLE held low)
python tools/ku5p.py qsfp-peer --zynq $ZYNQ --ssh-key $KEY --rate all

# XCKU5P QSFP lanes against the 138K Pro's SFP cages (load the 138K build for the rate first)
../mega138kpro-sfp/fpga/build.sh prog 6
python tools/ku5p.py qsfp-peer --m138 $M138 --rate 6

# Zynq against the 138K Pro through direct SFP DAC cables, no XCKU5P
python tools/ku5p.py zynq-m138 --zynq $ZYNQ --ssh-key $KEY --m138 $M138 --seconds 900
```

Run long tests detached, with output to a file, and read the file when they
finish.
