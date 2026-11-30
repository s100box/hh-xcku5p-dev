# XCKU5P Development Board: User Guide

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

This guide covers the Kintex UltraScale+ XCKU5P development board. It is based on the vendor schematic (`0-原理图/XCKU5P原理图.pdf`, 13 sheets), on the example projects and tutorials in `1-教程文件档与项目` (14 folders; 13 hold a project, and the AD9361 folder only says to buy the card), and on measurements made on the board. Every pin number here was read from the schematic and checked against the example projects' constraint files; where the board contradicts the schematic, this guide follows the board and says so.

The companion file [`XCKU5P_master.xdc`](../XCKU5P_master.xdc), in the repository root, has a ready-to-use constraint line for every signal described below.

An example design that exercises every part of the board, and a PC tool that tests each one, are in [`../pl/`](../pl/README.md) and [`../tools/`](../tools/README.md); [section 23](#23-the-example-design-and-the-host-tool) introduces them.

## What has been checked on hardware

Each subsystem below has been run on the board with this repository's example
design ([section 23](#23-the-example-design-and-the-host-tool)), which
exercises every peripheral from a PC.

| Subsystem | Status | Evidence |
|---|---|---|
| JTAG and configuration | **works** | The FT232HQ appears as a Digilent target; the FPGA programs and DONE goes high. |
| Configuration flash | **works; the part is an MT25QU128** | JEDEC ID `20 BB 18` and an SFDP density of 128 Mb, read through `STARTUPE3` -- not the MT25QU256 the schematic lists. A bitstream stored in it configures the FPGA at power-up. |
| 50 MHz U1, 100 MHz X1, 156.25 MHz X2 | **work** | Counted against each other: X1 -5 ppm and X2 +26 ppm on U1's timebase. **X2 is 156.254 MHz**; the schematic's "100M" is a footprint label. |
| DDR4, 1 GB | **works** | The whole gigabyte, five patterns, zero errors; 5,086 MB/s write and 6,014 MB/s read through the MIG's native interface. |
| USB-UART, both ports | **work** | 921,600 baud on both at once. See [section 8](#8-usb-uart) for a byte-loss caveat when both stream long replies. |
| QSFP28 GTYs | **work, with an optical cable** | Through a QSFP+ to 4x SFP+ active optical cable into two other boards' SFP cages, all four lanes are error-free both ways on PRBS-31 at 3.125 and 6.25 Gb/s against both peers, and at 10.3125 Gb/s against the RK-ZYNQ7100. The Mega 138K Pro cannot produce 10.3125 Gb/s from its fitted reference clock. Near-end PMA loopback is clean at every rate including 25.78125 Gb/s. The board has **no AC-coupling capacitors** on the QSFP lines, so passive copper (DAC cables, loopback plugs) is not reliable at any rate ([section 11](#11-qsfp28)). |
| Gigabit Ethernet | **works** | GMII at 1000 Mb/s: DHCP, ARP and ping both ways on a real LAN. |
| Micro-SD, native 4-bit | **works** | Initialized, CID/CSD read, blocks read. |
| HDMI output | **works** | An ADV7611 receiver locks to 1280x720p60 at exactly 74.25 MHz and measures the CEA porches 110/40/220 and 5/5/20; every pixel of three captured test patterns arrives in place (values offset by the receiver's +1); the SPD and AVI InfoFrames and the audio data islands decode. **HPD cannot be read, and DDC and CEC reach no FPGA pin** ([section 14](#14-hdmi-output)). |
| EEPROMs | **work, at corrected addresses** | U16 at 0x50 (write-protected), U25 at **0x51**, each with an identification page at 0x58/0x59; U4's bus has its SCL and SDA **net names crossed** ([section 17](#17-i2c-eeproms)). |
| Barometer | **works; it is an MS5607** | PROM CRC clean; 1000.3 hPa with the MS5607's compensation, 500 hPa with the MS5611's ([section 18](#18-sensors-buzzer-and-fan)). |
| DS18B20 on J11 | **works** | ROM CRC clean, 38.4 C. |
| SYSMON | **works** | Die temperature, VCCINT 0.848 V, VCCAUX 1.828 V, VCCBRAM 0.849 V. |
| Fan | **works** | Tach 6,540 rpm at full duty, following the duty down to stopped. |
| LEDs, buzzer | **work** | Driven and checked by eye and ear. |
| Keys, DIP switch | **read** | Levels, debounce and counters work; the press-each-key test needs an operator. |
| PMODs | **read** | Inputs read (floating); a jumper test (`ku5p.py pmod --loop`) needs a wire. |
| PCIe, FMC | **not checked** | This repository has no PCIe design ([section 10](#10-pci-express) documents the pins and the vendor's XDMA example); the example design only counts the slot's reference clock and reads PERST#. FMC needs a card; the example design counts its four clock inputs, drives PG_C2M and masters its I2C bus. |

---

## Contents

1. [Board overview](#1-board-overview)
2. [Getting started](#2-getting-started)
3. [Power](#3-power)
4. [Configuration, JTAG and flash](#4-configuration-jtag-and-flash)
5. [Clocks](#5-clocks)
6. [FPGA I/O banks](#6-fpga-io-banks)
7. [LEDs, push buttons and DIP switch](#7-leds-push-buttons-and-dip-switch)
8. [USB-UART](#8-usb-uart)
9. [DDR4 memory](#9-ddr4-memory)
10. [PCI Express](#10-pci-express)
11. [QSFP28](#11-qsfp28)
12. [FMC connector](#12-fmc-connector)
13. [Gigabit Ethernet](#13-gigabit-ethernet)
14. [HDMI output](#14-hdmi-output)
15. [Micro-SD card](#15-micro-sd-card)
16. [PMOD headers](#16-pmod-headers)
17. [I2C EEPROMs](#17-i2c-eeproms)
18. [Sensors, buzzer and fan](#18-sensors-buzzer-and-fan)
19. [Example projects](#19-example-projects)
20. [Known issues and design notes](#20-known-issues-and-design-notes)
21. [Appendix: unassigned FPGA pins](#21-appendix-unassigned-fpga-pins)
22. [Related board: RK-XCKU5P-F V1.2](#22-related-board-rk-xcku5p-f-v12)
23. [The example design and the host tool](#23-the-example-design-and-the-host-tool)

---

## 1. Board overview

| Item | Details |
|---|---|
| FPGA | AMD Kintex UltraScale+ **XCKU5P-FFVB676-2-I** (Vivado part `xcku5p-ffvb676-2-i`) |
| Memory | 1 GB DDR4, 32-bit, 2× Micron MT40A256M16GE-075E |
| Config flash | Micron MT25QU (1.8V quad SPI): the schematic says MT25QU256ABA1EW9, the fitted part reads as an **MT25QU128** (128 Mb) |
| High-speed serial | 16 GTY transceivers: PCIe Gen3 x4 edge connector, QSFP28 cage (4 lanes), FMC (8 lanes) |
| Expansion | FMC connector (HPC footprint, LPC signals: LA00–LA33), 4× PMOD (2×6) |
| Networking | 10/100/1000 Ethernet, Realtek RTL8211EG PHY (GMII), RJ45 with magnetics |
| Video | HDMI output (type-A connector) |
| Storage | Micro-SD card slot (SD or SPI mode), 3× I2C EEPROM |
| Debug / USB | One USB-C port → USB2513 hub → FT232HQ (JTAG) + CP2105 (two UARTs) |
| User I/O | 8 LEDs, 4 push buttons, 4-position DIP switch, buzzer |
| Sensors | Barometer (SPI; the schematic says MS5611, the fitted part behaves as an MS5607), header for a DS18B20 1-Wire temperature sensor |
| Other | 4-pin PWM fan header (12V) |
| Power | 12V from the DC connector or the PCIe slot, two ADP5054 quad buck regulators |
| Tools | The vendor examples are Vivado 2024.1 projects. This repository's example design builds with Vivado 2026.1 ([requirements](../README.md#tools)) |

### Block diagram

```
                                                            +----------------------------------+
  USB-C J6 --USB2513 hub-+-> FT232HQ ---- JTAG ------------>|                                  |<== PCIe x4 edge (GTY 224)
                         +-> CP2105 ----- UART1/UART2 ----->|                                  |<== QSFP28 J14   (GTY 225)
                                                            |         XCKU5P-FFVB676           |<== FMC DP0-7    (GTY 226/227)
  MT25QU128 QSPI flash <---- bank 0 config pins ----------->|                                  |
  2x DDR4 x16 (1 GB) <------ banks 64/65 (1.2V) ----------->|                                  |<-- FMC LA00-33  (banks 66/67, VADJ)
  HDMI J13 <---------------- bank 65 (TMDS) --------------->|                                  |<-- PMOD3 via level shifter (bank 66)
  RTL8211EG GMII <---------- bank 87 (3.3V) --------------->|                                  |<-- LEDs, UART, fan, 50 MHz (bank 67)
  Micro-SD, PMOD2, I2C <---- bank 84 (3.3V) --------------->|                                  |<-- keys, DIP, 100 MHz (bank 65)
  PMOD0/1, MS5607, EEPROM <- bank 86 (3.3V) --------------->|                                  |
                                                            +----------------------------------+
```

---

## 2. Getting started

1. **Power.** Plug a 12V supply into the 3-pin power connector J7 and turn on the power switch SW1. The red LED LD11 shows that 12V is present, and LD9 shows that 5V is present.
2. **USB.** Connect the USB-C port J6 to your PC. One cable gives you:
   - a JTAG cable that the Vivado Hardware Manager detects automatically (FT232HQ),
   - two virtual COM ports (CP2105), called UART1 and UART2 below.
3. **Create a project** in Vivado for part `xcku5p-ffvb676-2-i`. The vendor tutorials warn that project paths must not contain Chinese (non-ASCII) characters.
4. **Constraints.** Copy the parts of [`XCKU5P_master.xdc`](../XCKU5P_master.xdc) that you need into your project and uncomment them.
5. **Program.** Open Hardware Manager → Open Target → Auto Connect → Program Device. The blue LED LD10 lights once the FPGA is configured (DONE is high).
6. **Store the design in flash** so it loads at power-up. See [section 4](#4-configuration-jtag-and-flash).

A quick first test is the vendor's `led_shift` example: a 50 MHz counter that cycles one lit LED across LD0 to LD7 once per second.

---

## 3. Power

The board runs from **12V**. The main input is connector J7 (through Schottky diode D4). When the board is installed in a PCIe slot, the slot's 12V (`+12V_PCIE`, through diode D1) also appears to feed the input node near SW1. The board takes no power from the slot's 3.3V pins. The closely related RK-XCKU5P-F board's manual says that when that board is powered from the PCIe slot, its power switch has no effect (see [section 22](#22-related-board-rk-xcku5p-f-v12)); this board probably behaves the same way (unverified).

Two Analog Devices ADP5054 quad buck regulators make all the rails. Each rail's output enables the next one in this order: 12V → 0.85V → 1.8V → 1.2V → 0.9V → 2.5V → VADJ → 3.3V → 5.0V.

| Rail | Regulator / channel | Supplies |
|---|---|---|
| +0.85V | U33 ch1 | VCCINT, VCCINT_IO, VCCBRAM |
| +3.3V | U33 ch2 | HD banks 84/86/87, peripherals, oscillators, FMC 3P3V |
| +0.9V | U33 ch3 | GTY MGTAVCC |
| +1.2V | U33 ch4 | Banks 64/65 VCCO, DDR4 VDD/VDDQ, GTY MGTAVTT, keys and DIP switch |
| +1.8V | U17 ch1 | VCCAUX, VCCAUX_IO, MGTVCCAUX, bank 0, QSPI flash, CP2105 VIO |
| **+ADJ (VADJ)** | U17 ch2 | Banks 66/67 VCCO, FMC VADJ, PMOD3 level shifter (A side) |
| +2.5V | U17 ch3 | DDR4 VPP |
| +5.0V | U17 ch4 | HDMI 5V (through a load switch) |
| DDR4_VTT | U14 TPS51206 | DDR4 address/command termination (0.6V) |

**VADJ selection.** Jumper **CON3** on the power sheet sets +ADJ to **1.8V** or **2.5V**. Every vendor example assumes **1.8V** (LVCMOS18 on banks 66/67). If you change the jumper, change the I/O standards for those banks to match. VADJ must also suit any FMC card you plug in.

---

## 4. Configuration, JTAG and flash

| Item | Details |
|---|---|
| Configuration mode | M[2:0] = `001` (M0 pulled to 1.8V, M1 and M2 tied to GND) = **Master SPI** |
| Config bank voltage | Bank 0 at 1.8V. Use `set_property CONFIG_VOLTAGE 1.8 [current_design]` |
| Flash | MT25QU, 1.8V, x4. The schematic lists MT25QU256ABA1EW9; the fitted part's JEDEC ID is `20 BB 18`, an **MT25QU128** (128 Mb), and Vivado's `program_hw_cfgmem` detects it as such |
| JTAG | FT232HQ on the USB hub (with a 93LC56 EEPROM holding its configuration). The schematic shows no separate JTAG header. Vivado sees it as a Digilent target (`localhost:3121/xilinx_tcf/Digilent/<serial>`) with one device, `xcku5p_0`. |
| PROGRAM_B | Push button **SW2** (labeled `ZYNQ_RESET` on the schematic) goes through a TPS3801 supervisor to PROGRAM_B. Press it to reload the FPGA from flash. The supervisor also holds PROGRAM_B low until the 3.3V rail is valid. |
| DONE | Blue LED **LD10** |
| PUDC_B | Pulled up to 1.8V through 2K, so I/O pull-ups are **off** during configuration |
| SYSMON | VP/VN and DXP/DXN are tied to ground. The internal sensors still work. |

### Bitstream settings for flash boot

The vendor examples add these lines to the XDC. With compression the `.bin` file shrinks from about 15 MB to about 3.7 MB, and boot is faster.

```tcl
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 51.0 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN Pullup [current_design]
```

### Programming the flash

1. In Bitstream Settings, enable `-bin_file` and generate the bitstream.
2. In Hardware Manager, right-click the FPGA → **Add Configuration Memory Device**.
3. Pick the flash part **`mt25qu128-spi-x1_x2_x4`**, as the vendor tutorial does. The fitted chip is a 128 Mb part (see the table above), and Vivado refuses the MT25QU256 entry ("Part selected mt25qu256, but part mt25qu128 detected"). A compressed bitstream fits with room to spare. **Do not pick an `x8` entry:** that means two flash chips.
4. Program the `.bin` file from `<project>.runs/impl_1/`.
5. Power-cycle the board or press SW2. LD10 lights when the design has loaded.

---

## 5. Clocks

| Clock | Source | FPGA pin(s) | Bank | Notes |
|---|---|---|---|---|
| 50 MHz | Oscillator U1, single-ended, 43R series resistor | **E18** | 67 (GC) | Main system clock in all examples, and the source of the example design's bus and HDMI MMCMs. Declare it LVCMOS18, and see the over-voltage note in [section 20](#20-known-issues-and-design-notes). |
| 100 MHz | LVDS oscillator X1, AC-coupled, 100R termination (R114) | **T24** (P) / **U24** (N) | 65 (GC) | DDR4 reference clock (MIG "input clock 100 MHz"). Measures -5 ppm on U1's timebase. |
| 156.25 MHz | Differential oscillator X2, AC-coupled, 100R (R198) | **T7** (P) / **T6** (N) | GTY 225 MGTREFCLK1 | QSFP reference clock. Measures **156.254 MHz** (+26 ppm on U1's timebase). The schematic's "100M" part value is a footprint label. |
| PCIe REFCLK | PCIe slot, 100 MHz, AC-coupled | **AB7** / **AB6** | GTY 224 MGTREFCLK0 | Present only when the board is in a slot |
| FMC CLK0_M2C | FMC card | J23 / J24 | 66 (GC) | |
| FMC CLK1_M2C | FMC card | H23 / H24 | 66 (GC) | |
| FMC GBTCLK0_M2C | FMC card, AC-coupled | M7 / M6 | GTY 226 MGTREFCLK1 | |
| FMC GBTCLK1_M2C | FMC card, AC-coupled | K7 / K6 | GTY 227 MGTREFCLK0 | |
| Ethernet RX_CLK | PHY | D14 | 87 (HDGC) | 125 / 25 / 2.5 MHz |
| Ethernet TX_CLK | PHY | C13 | 87 | 10/100 only. This is not a global-clock pin. |

These reference clock inputs have nothing connected: MGTREFCLK1_224 (Y7/Y6), MGTREFCLK0_225 (V7/V6), MGTREFCLK0_226 (P7/P6) and MGTREFCLK1_227 (H7/H6).

---

## 6. FPGA I/O banks

| Bank | Type | VCCO | Contents | Typical IOSTANDARD |
|---|---|---|---|---|
| 0 | Config | 1.8V | QSPI flash, JTAG, mode pins | n/a |
| 64 | HP | 1.2V | DDR4 data (DQ0–31, DQS0–3, DM0–3) | Set by the MIG IP |
| 65 | HP | 1.2V | DDR4 address/control, 100 MHz clock, keys, DIP switch, HDMI TMDS | LVCMOS12 / SSTL12 / POD12 |
| 66 | HP | VADJ | FMC LA (part), FMC CLK0/CLK1, PMOD3 (A side), PCIe PERST# | LVCMOS18 (VADJ = 1.8V) |
| 67 | HP | VADJ | FMC LA (part), LEDs, UARTs, 50 MHz clock, fan | LVCMOS18 (VADJ = 1.8V) |
| 84 | HD | 3.3V | Micro-SD, PMOD2, HDMI control, PL I2C, buzzer, DS18B20, FMC PG_C2M | LVCMOS33 |
| 86 | HD | 3.3V | PMOD0, PMOD1, barometer (MS5607), I2C EEPROMs, FMC I2C | LVCMOS33 |
| 87 | HD | 3.3V | Ethernet GMII | LVCMOS33 |
| 224 | GTY | n/a | PCIe x4 | n/a |
| 225 | GTY | n/a | QSFP28 | n/a |
| 226, 227 | GTY | n/a | FMC DP4–7, DP0–3 | n/a |

The VREF pin of each HP bank is pulled down to ground. That suits internal VREF, which the DDR4 IP uses.

### What the HD I/O banks can and cannot do

Banks 84, 86 and 87 are **HD** I/O. Three of their differences from the HP
banks (as Vivado 2026.1 implements them on this part) decide how a design uses
them.

| | HD banks (84/86/87) | Consequence |
|---|---|---|
| `IDELAY` / `ODELAY` | **none** | A source-synchronous input on these pins cannot be trimmed. The PHY's or device's own output delay has to be what makes the capture work, and there is no knob if it does not. |
| `ODDRE1` (clock forwarding) | **available** | It implements as an `OSERDESE3` in an `HDIOLOGIC_M` site. ⚠ Its clock pin is then `CLK`, not the `C` of the RTL instance, so a constraint that looks the pin up as `C` finds nothing. |
| `OBUFT` enable (tri-state) path | **~5.5 ns**, against roughly 3 ns for the data path | A pad constraint written "to the port" measures the tri-state turnaround, not the lane. Write the data budget FROM each lane's driver register and give the enable its own, looser one. |

On the micro-SD pads, for example, the four data lanes route at 3.4-3.7 ns,
while the single output-enable register reaches the same pads at 7.3 ns
([section 15](#15-micro-sd-card)).

---

## 7. LEDs, push buttons and DIP switch

### User LEDs (red, active high)

Each LED is driven through an SI2300 N-MOSFET, so driving the pin **high turns the LED on**.

| LED | LD0 | LD1 | LD2 | LD3 | LD4 | LD5 | LD6 | LD7 |
|---|---|---|---|---|---|---|---|---|
| Pin (bank 67, LVCMOS18) | E16 | E17 | F15 | D15 | B16 | D18 | G15 | E22 |

Board status LEDs (not controlled by the FPGA): LD9 = 5V power, LD10 (blue) = FPGA DONE, LD11 = 12V power.

### Push buttons K1–K4 (active high)

Each button connects +1.2V to its pin through 1K, with a 20K pull-down. **A pressed button reads 1.**

| Button | K1 | K2 | K3 | K4 |
|---|---|---|---|---|
| Net | KEY_PL0 | KEY_PL1 | KEY_PL2 | KEY_PL3 |
| Pin (bank 65, **LVCMOS12**) | T19 | N22 | N21 | P19 |

The vendor examples use K1 (T19) as a reset, and the DDR4 example uses K4 (P19) as its reset.

### DIP switch SW3 (active high)

Each switch connects +1.2V through 10K, with a 10K pull-down. **ON reads 1.** The silkscreen note on the schematic says that pins 1–4 are on the bottom row.

| Switch | 1 | 2 | 3 | 4 |
|---|---|---|---|---|
| Pin (bank 65, **LVCMOS12**) | N19 | N23 | R21 | R20 |

---

## 8. USB-UART

USB-C connector **J6** (sheet 13, `USB_JTAG`) is a USB 2.0 device port, and
the only USB on the board. It feeds the upstream port of a **USB2513**
three-port hub: downstream port 1 is the FT232HQ (JTAG, [section 4](#4-configuration-jtag-and-flash)),
port 2 the CP2105 below, and port 3 is unused. No USB data line, hub pin or
PHY reaches the FPGA, and the FT232HQ wires only its four JTAG pins, so the
FPGA can talk to the PC over USB only through the CP2105's two UARTs.

The Silicon Labs **CP2105** dual UART runs its I/O at 1.8V, with 10K pull-ups to 1.8V on the FPGA inputs. The PC sees two COM ports.

| UART | CP2105 port | PC name | PC → FPGA (FPGA RX) | FPGA → PC (FPGA TX) |
|---|---|---|---|---|
| UART1 | SCI | Standard COM Port | H16 | G16 |
| UART2 | ECI | Enhanced COM Port | **H17** | **G19** |

Both are on bank 67, LVCMOS18. On Windows, Device Manager lists the two as "Silicon Labs Dual CP2105 USB to UART Bridge: Standard COM Port" and "...: Enhanced COM Port", so the name tells you which is which. The vendor's UART-to-AXI-Lite and barometer examples use **UART2 at 115200 baud**. Their PC test program writes to AXI address `0x44A00000`.

A design that drives both transmitters from one source and takes the AND of both receivers works on whichever port the user opens.

**No flow control.** The CP2105's RTS/CTS reach no FPGA pin, so nothing can hold the FPGA's transmitter off. Both ports work at 921,600 baud, and each port alone moves 60 KB of 1 KB replies with no loss. With both ports sending long replies at the same time, the **Standard port can drop a few bytes of a reply**, in the first transactions of a burst and never on replies of 66 bytes or less. A host that uses both ports at once should check reply lengths and re-read; the example tool does.

---

## 9. DDR4 memory

- 2× MT40A256M16GE-075E (4 Gb x16 each, DDR4-2666 speed grade), making a **32-bit, 1 GB** interface.
- U22 holds byte lanes 0–1 (DQ0–15) and U23 holds byte lanes 2–3 (DQ16–31).
- Data is on bank 64. Address, command and clock are on bank 65.
- Address and command lines have 39R termination to DDR4_VTT (TPS51206). CK has 39R termination to a 1.2V decoupled node.
- Each chip's ZQ pin has 240R to ground, and TEN is tied low.

### MIG settings (from the vendor DDR4 example)

| Setting | Value |
|---|---|
| IP | DDR4 SDRAM (MIG) |
| Memory part | MT40A256M16GE-075E (component, not DIMM) |
| Data width | 32 |
| Reference input clock | 100 MHz (`c0_sys_clk_p/n` = T24/U24) |
| CAS latency | 19 |
| Everything else | default |

The vendor tutorial doesn't state the memory clock period. For comparison, the related RK-XCKU5P-F board runs the same FPGA, the same DDR4 byte groups and the same banks with these MIG settings:
- `C0.DDR4_TimePeriod = 750` ps (DDR4-2666)
- CAS latency 19, CAS write latency 14
- `Components`, 32-bit, `ROW_COLUMN_BANK` address mapping
- a 200 MHz input clock

Its chips are MT40A512M16LY-075 (8 Gb). The MT40A256M16GE-**075E** chips on this board are also rated DDR4-2666, so 750 ps is a plausible target here too, but it is untested on this board. Vivado checks the combination with this board's 100 MHz input clock when you configure the IP.

In the example, `c0_init_calib_complete` is constrained to LD7 (E22). The tutorial text also describes adding `led[0]` (data-compare error) and `led[1]` (calibration complete) to the top level.

### MIG settings used by this repository

With these settings the MIG calibrates, and the example design's BIST covers
the whole gigabyte with five patterns and zero errors at 5,086 MB/s write and
6,014 MB/s read. The configuration is scripted in
[`../ip/ddr4_ku5p.tcl`](../ip/ddr4_ku5p.tcl) and its pins in
[`../xdc/ddr4_pins.xdc`](../xdc/ddr4_pins.xdc), both meant to be referenced in
place by a design on this board:

| Setting | Value |
|---|---|
| Memory part / type | `MT40A256M16GE-075E`, Components, 32-bit |
| `C0.DDR4_TimePeriod` | **1250 ps** (DDR4-1600), deliberately slower than the parts' 750 ps (DDR4-2666) rating |
| CAS latency / CAS write latency | 11 / 11 |
| Input clock | 10000 ps (100 MHz, `c0_sys_clk_p/n` = T24/U24) |
| Address mapping | `ROW_COLUMN_BANK` |
| Data mask | `DM_NO_DBI` (the board wires DM0-3) |
| User interface | 4:1, so `c0_ddr4_ui_clk` = 200 MHz, `app_addr` 28 bits, `app_wdf_data` 256 bits |

⚠ Give the MIG the pin **locations only**. It sets the I/O standards for its
own pins, and declaring them again in the design's XDC is a conflict rather
than a confirmation. `c0_ddr4_par` (U20) and `c0_ddr4_alert_n` (R23) are wired
on the board but absent from a MIG built without parity, so constraining them
is an error about a port that does not exist.

### Data pins

| Signal | FPGA pin | Bank | Notes |
|---|---|---|---|
| DQ0 | AD24 | 64 | U22, byte 0 |
| DQ1 | AF24 | 64 | U22, byte 0 |
| DQ2 | AB26 | 64 | U22, byte 0 |
| DQ3 | AB24 | 64 | U22, byte 0 |
| DQ4 | AC24 | 64 | U22, byte 0 |
| DQ5 | AB25 | 64 | U22, byte 0 |
| DQ6 | AF25 | 64 | U22, byte 0 |
| DQ7 | AD25 | 64 | U22, byte 0 |
| DQ8 | AD23 | 64 | U22, byte 1 |
| DQ9 | AE23 | 64 | U22, byte 1 |
| DQ10 | AD21 | 64 | U22, byte 1 |
| DQ11 | AC23 | 64 | U22, byte 1 |
| DQ12 | AC22 | 64 | U22, byte 1 |
| DQ13 | AE21 | 64 | U22, byte 1 |
| DQ14 | AB21 | 64 | U22, byte 1 |
| DQ15 | AC21 | 64 | U22, byte 1 |
| DQ16 | AF17 | 64 | U23, byte 2 |
| DQ17 | AE17 | 64 | U23, byte 2 |
| DQ18 | AC19 | 64 | U23, byte 2 |
| DQ19 | AF18 | 64 | U23, byte 2 |
| DQ20 | AF19 | 64 | U23, byte 2 |
| DQ21 | AD19 | 64 | U23, byte 2 |
| DQ22 | AE16 | 64 | U23, byte 2 |
| DQ23 | AD16 | 64 | U23, byte 2 |
| DQ24 | AB20 | 64 | U23, byte 3 |
| DQ25 | AB19 | 64 | U23, byte 3 |
| DQ26 | AA19 | 64 | U23, byte 3 |
| DQ27 | AA20 | 64 | U23, byte 3 |
| DQ28 | Y17 | 64 | U23, byte 3 |
| DQ29 | AA17 | 64 | U23, byte 3 |
| DQ30 | Y18 | 64 | U23, byte 3 |
| DQ31 | AA18 | 64 | U23, byte 3 |
| DQS0_P / _N | AC26 / AD26 | 64 | byte 0 |
| DQS1_P / _N | AA22 / AB22 | 64 | byte 1 |
| DQS2_P / _N | AC18 / AD18 | 64 | byte 2 |
| DQS3_P / _N | AB17 / AC17 | 64 | byte 3 |
| DM0 (DM_n/DBI_n) | AE25 | 64 | byte 0 |
| DM1 (DM_n/DBI_n) | AE22 | 64 | byte 1 |
| DM2 (DM_n/DBI_n) | AD20 | 64 | byte 2 |
| DM3 (DM_n/DBI_n) | Y20 | 64 | byte 3 |

### Address, command and control pins

| Signal | FPGA pin | Bank | Notes |
|---|---|---|---|
| A0 | P26 | 65 |  |
| A1 | P25 | 65 |  |
| A2 | R22 | 65 |  |
| A3 | AA24 | 65 |  |
| A4 | T23 | 65 |  |
| A5 | W20 | 65 |  |
| A6 | T22 | 65 |  |
| A7 | W19 | 65 |  |
| A8 | U21 | 65 |  |
| A9 | P21 | 65 |  |
| A10 | V22 | 65 |  |
| A11 | U19 | 65 |  |
| A12 | Y25 | 65 |  |
| A13 | P20 | 65 |  |
| WE_n / A14 | Y23 | 65 |  |
| CAS_n / A15 | U26 | 65 |  |
| RAS_n / A16 | V26 | 65 |  |
| BA0 | U22 | 65 |  |
| BA1 | R26 | 65 |  |
| BG0 | V21 | 65 | BG1 is not used on x16 parts |
| ACT_n | V19 | 65 |  |
| CKE | Y22 | 65 |  |
| CS_n | Y26 | 65 |  |
| ODT | AA25 | 65 |  |
| RESET_n | P23 | 65 | 4.7K pull-down (R58) |
| PAR | U20 | 65 | optional |
| ALERT_n | R23 | 65 | optional, 4.7K pull-up to 1.2V (R55) |
| CK_t / CK_c | W25 / W26 | 65 | shared by both chips |

---

## 10. PCI Express

- PCIe **x4** edge connector wired to GTY quad **224**. It supports Gen3 (8 GT/s). The vendor example is XDMA Gen3 x4.
- Reference clock: from the slot, AC-coupled, to MGTREFCLK0_224 (**AB7/AB6**).
- **PERST#** → **F22** (bank 66, net `PCIE_RESET`), through 1K, with a 10K pull-up to 3.3V.
- PRSNT1# is connected to both the x1 and x4 PRSNT2# pins through 0R resistors (R186, R242).
- The slot's 3.3V, 3.3VAUX, SMBus, WAKE# and JTAG pins are **not used**.
- TX lanes are AC-coupled on the board (100 nF).

| PCIe lane | TX P / N | RX P / N | GTY quad, channel |
|---|---|---|---|
| Lane 0 | AC5 / AC4 | AB2 / AB1 | 224, channel 3 |
| Lane 1 | AD7 / AD6 | AD2 / AD1 | 224, channel 2 |
| Lane 2 | AE9 / AE8 | AE4 / AE3 | 224, channel 1 |
| Lane 3 | AF7 / AF6 | AF2 / AF1 | 224, channel 0 |

**Lane order is reversed:** PCIe lane 0 is on GTY channel 3 of the quad. The vendor example keeps the XDMA IP defaults (PCIe block X0Y0) and pins the ports with explicit `PACKAGE_PIN` lines, as in the master XDC.

The related RK-XCKU5P-F board has exactly the same PCIe pin assignment, including the lane reversal. Its XDMA settings are a known-good reference: `pcie_blk_locn = X0Y0`, `select_quad = GTY_Quad_224`, Gen3 (8.0 GT/s) x4, 100 MHz reference clock, 128-bit AXI at 250 MHz, device ID `9034`.

### Using the vendor XDMA example

1. Configure the XDMA IP for x4 and 8.0 GT/s, with 4 H2C and 4 C2H DMA channels. Open the IP example design.
2. In the example XDC, set `sys_rst_n` to pin **F22**. The IP default is AF11. Add the lane and refclk pins shown above.
3. Build the design and **program it into flash**. The FPGA must be configured before the host scans the PCIe bus.
4. With the PC **powered off**, fit the board in a slot and boot. On Linux, `lspci | grep Xilinx` should show *Xilinx Corporation Device 9034*.

---

## 11. QSFP28

- Cage J14 is wired to GTY quad **225**. The reference clock is 156.25 MHz on **MGTREFCLK1_225 (T7/T6)**.
- Module power is 3.3V, filtered separately for VCC, VCCRx and VCCTx.
- The module's control lines are hard-wired. The FPGA cannot read or change them:

| QSFP pin | Connection |
|---|---|
| ModSelL | Tied to GND through 100R (module always selected) |
| LPMode | Tied to GND through 1K (high-power mode) |
| ResetL | Pulled up to 3.3V through 10K (never reset) |
| SCL / SDA | Pulled up to 3.3V through 4.7K. **Not connected to the FPGA.** |
| IntL, ModPrsL | Not connected |

On the related RK-XCKU5P-F board, all of these lines go to FPGA bank 84: ResetL W12, ModSelL W13, LPMode W14, IntL Y13, ModPrsL AA13, SCL AE15, SDA AE13. On this board:
- W12, W13, AE13 and AE15 are used for other things (buzzer, DS18B20, SD card).
- **W14, Y13 and AA13 have wires drawn but no net labels** on the schematic.

With the FPGA's pull-ups on and a plug in the cage, all three read high, so AA13 is not ModPrsL (a fitted module pulls that low) and W14 is not LPMode (that net has a 1K pull-down). Y13 could still be IntL, which a passive plug never drives; a continuity check between Y13 and QSFP pin 28 would decide it.

| QSFP lane | TX P / N | RX P / N | GTY quad, channel |
|---|---|---|---|
| Lane 1 | AA5 / AA4 | Y2 / Y1 | 225, channel 0 |
| Lane 2 | W5 / W4 | V2 / V1 | 225, channel 1 |
| Lane 3 | U5 / U4 | T2 / T1 | 225, channel 2 |
| Lane 4 | R5 / R4 | P2 / P1 | 225, channel 3 |

The connector pinout on sheet 10 matches SFF-8679 (TD1..4 on pins 36/37, 3/2, 33/34, 6/5; RD1..4 on 17/18, 22/21, 14/15, 25/24).

⚠ **No AC-coupling capacitors: use optical or active modules.** All 16 lines run straight from the GTY balls (sheet 7) to J14 (sheet 10), with no series capacitor on any of them, where UG578 asks for 100 nF on both the transmitters and the receivers. An optical module or active optical cable AC-couples its contacts internally, and through one the cage is error-free at every rate tested. **Passive copper (DAC cables, breakouts, loopback plugs) is not reliable at any line rate**: the XCKU5P's transmitters and receivers are then DC-coupled to whatever the cable reaches.

**Vendor examples:** IBERT UltraScale GTY on quad 225, reference clock MGTREFCLK1_225 at 156.25 MHz, RX termination programmable 800 mV (the Wizard's AC-coupled default, as in this repository's builds). The 40G test runs 4 lanes at 10 Gb/s and the 100G test runs 4 lanes at 25 Gb/s, both through an optical loopback module, which both tutorials say must be fitted ("开发板要插入一个光口模块"). They report 4 lanes error-free at 10 and 25 Gb/s with PRBS-7.

The four lanes are `GTYE4_CHANNEL_X0Y4`..`X0Y7` and the quad's common block
is `GTYE4_COMMON_X0Y1` (read out of Vivado for this package).
[`../ip/qsfp_gty.tcl`](../ip/qsfp_gty.tcl) generates a Transceivers Wizard
core for them at 10.3125 or 25.78125 Gb/s. ⚠ **25.78125 Gb/s from 156.25 MHz
is not an integer-N setting**: the QPLL multiplier is 82.5, so QPLL0 runs
fractional-N (numerator 0.5 x 2^24). The wizard offers 156.25 MHz as the
reference only once the rate and the numerator are set.

**Measured** (PRBS-31 from the GTYs' own generators and checkers). `ku5p.py`
numbers the lanes 0-3 by GTY channel, so its lane n is connector lane n+1
in the table above:

| Path | Result |
|---|---|
| Near-end PMA loopback (inside the GTY) | **clean**: all four lanes, zero bit errors in 7.9 x 10^10 bits per lane at 25.78125 Gb/s (BER < 3.8 x 10^-11), and at 10.3125, 6.25 and 3.125 Gb/s on the multi-rate build. An error injected on one lane's transmitter is counted on that lane only, by the fabric and by `RX_PRBS_ERR_CNT` (DRP 0x25E/0x25F) |
| A QSFP+ to 4x SFP+ active optical cable, two legs into an RK-ZYNQ7100's SFP cages and two into a Tang Mega 138K Pro's (the sibling repository `mega138kpro-sfp`), then the legs moved so each far end covers the other lanes (`ku5p.py qsfp-peer`) | **error-free both ways on all four lanes**: zero errors in 10 s per direction at 3.125, 6.25 and 10.3125 Gb/s (for example < 2.8 x 10^-11 at 10.3125), normal polarity, leg n on lane n-1. The 138K Pro runs only 3.125 and 6.25, so the Zynq covers 10.3125 on every lane. The eye scan (`ku5p.py eyescan`) shows an open eye on every lane: 0.56 to 0.62 UI wide and 154 to 269 mV high at the center. 25.78125 Gb/s is untested: the cable is QSFP+ (10 Gb/s per lane) |
| Passive copper: two QSFP-to-4xSFP DAC breakouts and a 100G QSFP28 loopback plug, 3.125 to 25.78125 Gb/s | **not reliable at any rate.** Nothing locks through the loopback plug (with the vendor's IBERT as well); the breakouts link with errors or not at all, and no transceiver setting compensates |

The RK-ZYNQ7100's SFP transmitters are off until its `TX_DISABLE` pins are
driven low. A passive cable ignores those pins; an optical leg in a cage left
disabled is dark, and that direction then looks like a broken lane
([`../WORKFLOW.md`](../WORKFLOW.md)).

`ku5p.py qsfp` tests through the cage (with an optical loopback module) and
reports SKIP when no lane locks; `ku5p.py qsfp --pma` adds a near-end
PMA-loopback run. `ku5p.py qsfp-peer` tests each direction of each lane on its
own against the RK-ZYNQ7100's two SFP+ cages (`--zynq`) or the 138K Pro's
(`--m138`): it finds which lane each leg carries and the polarity each
direction needs, then counts errors at both ends; `ku5p.py eyescan` plots each
lane's eye ([the host-tool guide](host-tool-guide.md)). DC-coupled receiver
builds (`pl/board/build.sh synth 25 dc`, for example) are also available;
`ku5p.py qsfp` reports "receivers DC-coupled" when one is loaded.

**Line rate at run time.** The 10.3125 Gb/s build also runs the lanes at
6.25 and 3.125 Gb/s, switched by a register write (`--rate 10|6|3` on `qsfp`,
`qsfp-peer` and `eyescan`, or `qsfp-peer --rate all` for all three in one
run). Its core adds the GTY quad's second PLL, QPLL1, at a 12.5 GHz VCO,
divided by 2 or 4 in each channel. A change resets QPLL1 and waits for its
lock, rewrites each lane's rate-dependent attributes over the DRP (the CDR's
`RXCDR_CFG2`, `RX_WIDEMODE_CDR`, the output dividers, `ADAPT_CFG1`,
`RTX_BUF_CML_CTRL`, the TX phase-interpolator settings and three PCIe-only
fields), selects the PLL, and resets the core. The attribute values are the
differences between the Transceivers Wizard's own cores at the three rates,
at the DRP addresses of UG578 Table C-2. The DRP and the core's free-running
clock run at 25 MHz, below the Wizard's limit (the user clock, 48.8 MHz at
3.125 Gb/s).

---

## 12. FMC connector

J5 is a full-size (HPC, 400-pin) connector, but **only the LPC signal set is wired:**

- LA00–LA33 differential pairs on banks 66/67, running at VADJ
- CLK0_M2C and CLK1_M2C on banks 66
- 8 high-speed lanes, DP0–DP7, on GTY quads 227 and 226
- GBTCLK0_M2C and GBTCLK1_M2C

HA, HB, DP8–9, CLK2/3 and the FMC JTAG pins are **not connected**.

| FMC function | Connection |
|---|---|
| VADJ (C39/C40, H40, …) | +ADJ rail (1.8V or 2.5V, set by jumper CON3) |
| 12P0V, 3P3V | 12V and 3.3V board rails |
| SCL / SDA | FPGA **K9** / **K10** (bank 86, 3.3V), 4.99K and 4.7K pull-ups |
| PG_C2M | FPGA **W15** (bank 84) drives it, with a 4.99K pull-up to 3.3V |
| PG_M2C, PRSNT_M2C_L | Pulled up to 3.3V. **Not connected to the FPGA.** |
| GA0 / GA1 | Tied to GND (the card's EEPROM is at address 0x50) |

### LA pairs

"CC" marks clock-capable pairs. "GC" means the FPGA pin is a global-clock input.

| FMC signal | Connector P / N | FPGA P / N | Bank |
|---|---|---|---|
| LA00 (CC) | G6 / G7 | G24 / G25 | 66 GC |
| LA01 (CC) | D8 / D9 | D19 / D20 | 67 GC |
| LA02 | H7 / H8 | E25 / E26 | 66 |
| LA03 | G9 / G10 | E21 / D21 | 67 |
| LA04 | H10 / H11 | H26 / G26 | 66 |
| LA05 | D11 / D12 | A22 / A23 | 67 |
| LA06 | C10 / C11 | C21 / B21 | 67 |
| LA07 | H13 / H14 | D23 / C24 | 66 |
| LA08 | G12 / G13 | A19 / A20 | 67 |
| LA09 | D14 / D15 | D24 / D25 | 66 |
| LA10 | C14 / C15 | D26 / C26 | 66 |
| LA11 | H16 / H17 | F24 / F25 | 66 |
| LA12 | G15 / G16 | A17 / A18 | 67 |
| LA13 | D17 / D18 | B15 / A15 | 67 |
| LA14 | C18 / C19 | J19 / J20 | 66 |
| LA15 | H19 / H20 | J25 / J26 | 66 |
| LA16 | G18 / G19 | C17 / B17 | 67 |
| LA17 (CC) | D20 / D21 | C18 / C19 | 67 GC |
| LA18 (CC) | C22 / C23 | B19 / B20 | 67 GC |
| LA19 | H22 / H23 | A24 / A25 | 67 |
| LA20 | G21 / G22 | L18 / K18 | 66 |
| LA21 | H25 / H26 | B25 / B26 | 66 |
| LA22 | G24 / G25 | C22 / B22 | 67 |
| LA23 | D23 / D24 | F23 / E23 | 66 |
| LA24 | H28 / H29 | C23 / B24 | 67 |
| LA25 | G27 / G28 | F20 / E20 | 67 |
| LA26 | D26 / D27 | M19 / L19 | 66 |
| LA27 | C26 / C27 | F18 / F19 | 67 |
| LA28 | H31 / H32 | H21 / H22 | 66 |
| LA29 | G30 / G31 | M20 / M21 | 66 |
| LA30 | H34 / H35 | D16 / C16 | 67 |
| LA31 | G33 / G34 | K21 / J21 | 66 |
| LA32 | H37 / H38 | G20 / G21 | 67 |
| LA33 | G36 / G37 | H18 / H19 | 67 |

| FMC clock | Connector P / N | FPGA P / N |
|---|---|---|
| CLK0_M2C | H4 / H5 | J23 / J24 (bank 66 GC) |
| CLK1_M2C | G2 / G3 | H23 / H24 (bank 66 GC) |
| GBTCLK0_M2C | D4 / D5 | M7 / M6 (MGTREFCLK1_226, AC-coupled) |
| GBTCLK1_M2C | B20 / B21 | K7 / K6 (MGTREFCLK0_227, AC-coupled) |

### High-speed lanes

| FMC lane | C2M (FPGA TX) P / N | M2C (FPGA RX) P / N | GTY quad, channel |
|---|---|---|---|
| DP0 | B7 / B6 | A4 / A3 | 227, channel 3 |
| DP1 | D7 / D6 | B2 / B1 | 227, channel 2 |
| DP2 | E5 / E4 | C4 / C3 | 227, channel 1 |
| DP3 | F7 / F6 | D2 / D1 | 227, channel 0 |
| DP4 | G5 / G4 | F2 / F1 | 226, channel 3 |
| DP5 | J5 / J4 | H2 / H1 | 226, channel 2 |
| DP6 | L5 / L4 | K2 / K1 | 226, channel 1 |
| DP7 | N5 / N4 | M2 / M1 | 226, channel 0 |

The vendor offers an AD9361 RF card for this connector; its tutorial comes with the card.

---

## 13. Gigabit Ethernet

- Realtek **RTL8211EG** PHY in **GMII** mode (set by a strap: COL is pulled down, which the schematic notes as "GND: GMII (default)").
- 25 MHz crystal, RJ45 J4 with magnetics. The link LEDs are driven by the PHY.
- All FPGA signals are on bank 87, LVCMOS33.
- Use GTX_CLK (125 MHz from the FPGA) for 1000 Mb/s, and TX_CLK from the PHY for 10/100 Mb/s.

| Transmit | Pin | Receive / control | Pin |
|---|---|---|---|
| TXD0 | E12 | RXD0 | F12 |
| TXD1 | F13 | RXD1 | G14 |
| TXD2 | C14 | RXD2 | G12 |
| TXD3 | C12 | RXD3 | H14 |
| TXD4 | B12 | RXD4 | J15 |
| TXD5 | A12 | RXD5 | J14 |
| TXD6 | A13 | RXD6 | H13 |
| TXD7 | B14 | RXD7 | J13 |
| TX_EN | F14 | RX_DV | H12 |
| TX_ER | A14 | RX_ER | J12 |
| GTX_CLK (FPGA -> PHY) | E13 | RX_CLK | D14 |
| TX_CLK (PHY -> FPGA, 10/100) | C13 | PHYRST_n | D13 |

> **Limitation:** the PHY's **MDC/MDIO** management pins and **COL** are drawn on the schematic but **not connected to any FPGA pin**. The PHY runs on its strap settings (auto-negotiation), and you cannot read link status or speed over MDIO. Detect the speed from the RX_CLK frequency or the in-band status instead.

**What that costs a design:**

- **A GMII MAC, not RGMII.** Most FPGA Ethernet IP assumes RGMII; this PHY
  is strapped for GMII, so it needs a different binding -- a simpler one: a
  byte per clock, no DDR lanes.
- **Gigabit or nothing, in practice.** At 100 and 10 Mb/s the PHY speaks MII
  (four lanes, and the transmit clock comes FROM the PHY on TX_CLK), which is
  a second datapath. With no MDIO there is nothing to tell the MAC which one
  the link negotiated, so a design either assumes gigabit or infers the rate
  by timing RX_CLK.
- **No link status, so no useful gate on transmit.** A MAC that normally
  waits for `link_up` before sending has nothing to wait for here.
- **GTX_CLK can be loop-timed from RX_CLK** through an `ODDRE1` (see the HD
  bank table in [section 6](#what-the-hd-io-banks-can-and-cannot-do)), which saves an MMCM and keeps the packet path in
  one clock domain -- at the price of no transmit clock until the PHY
  produces a receive one.
- **No IDELAY on the receive bus**, so the capture depends on the PHY's own
  output delay relative to RX_CLK. If frames arrive corrupted on a design that
  meets timing, this is where to look first.

### Selecting the speed without MDIO: the PHY's straps

**The FPGA can set the advertised link speed, with no board change**,
because the RTL8211EG samples its configuration from pins the FPGA owns
while PHYRSTB is low, and the FPGA drives PHYRSTB (D13). From the PHY
datasheet's Table 12 and this board's resistors (schematic sheet 12):

| Strap | PHY pin | Board's resistor | FPGA pin |
|---|---|---|---|
| `AN[0]` | RXD7 (29) | R157 10K to 3.3V = **1** | J13 |
| `AN[1]` | RXER (30) | R148 10K to 3.3V = **1** | J12 |
| `PHYAD[2]` | RXDV (18) | R146 10K to GND = 0 | H12 |
| RX Delay | RXD6 (28) | R156 10K to 3.3V = **1** | H13 |
| TX Delay | RXD5 (27) | R150 10K to 3.3V = 1 | J14 |
| `SELRGV` | RXD4 (25) | R149 10K to 3.3V = 3.3V GMII | J15 |
| Mode | COL (31) | R159 10K to GND = **GMII** | not wired |
| `PHYAD[1:0]` | LED1/LED0 (51/50) | R140 to GND, R139 to 3.3V | not wired |

`AN[1:0]`, from Table 13:

| `AN[1:0]` | Advertised |
|---|---|
| `00` | 10Base-T full/half |
| `01` | 100Base-TX half; 10Base-T full/half |
| `10` | 100Base-TX full/half; 10Base-T full/half |
| `11` | NWay: everything, including 1000Base-T |

The board straps **`11`**, so it already advertises gigabit. A design that
wants 10 or 100 drives those two pins low while holding PHYRSTB low, then
**tri-states them before the PHY begins driving them** -- they are the PHY's
own outputs in normal operation. There is no "1000 only" setting; `11` plus a
gigabit partner is how you get a gigabit link.

⚠ **RX Delay is strapped on, but it does not apply to GMII.** The strap adds
2 ns to RXC for RXD latching, the margin a receive path on an HD bank with no
IDELAY ([section 6](#what-the-hd-io-banks-can-and-cannot-do)) would want, but
Tables 3 and 13 define the pin as an *RGMII* timing control, it is listed in
the RGMII pin table, and Table 58's GMII figures make no mention of it. Do not
budget the 2 ns into a GMII constraint. The FPGA owns the strap either way.

**The GMII timing budget**, from Table 58, is better than IEEE 802.3
Clause 35's:

| Symbol | Description | Min |
|---|---|---|
| `tGCC` | RxCLK cycle time | 7.5 ns (8 typical, 8.5 max) |
| `tGSUT` | RxD, RxDV, RxER setup to the rise of RxCLK | **2.5 ns** |
| `tGHTT` | RxD, RxDV, RxER hold from the rise of RxCLK | **0.5 ns** |
| `tGSUR` | TxD, TxEN setup to the rise of GTxCLK | 2 ns |
| `tGHTR` | TxD, TxEN hold from the rise of GTxCLK | 0 ns |

Clause 35 promises the MAC only 2.0 and 0.0 on receive, so a constraint
written against the standard is half a nanosecond pessimistic in each
direction. In an 8 ns period Table 58 is `set_input_delay -max 5.5 -min 0.5`.

⚠ `PHYAD[2:0]` is `001`: the PHY would answer at address 1 if anything could
reach it over management, which on this board nothing can.

### The GMII pins (bank 87, 3.3V)

24 pins, 23 for GMII plus `ETHPL_TXCLK` (C13), the 10/100 transmit clock the
PHY drives; the example design only counts its frequency. MDC/MDIO reach no
FPGA pin at all. The names are the schematic nets; the port names in both
XDC files are the lowercase `eth_*` ones shown in brackets.

| Net (port) | Pin | | Net (port) | Pin |
|---|---|---|---|---|
| `ETHPL_GTX_CLK` (`eth_gtx_clk`) | E13 | | `ETHPL_RXCLK` (`eth_rx_clk`) | D14 |
| `ETHPL_TXEN` (`eth_tx_en`) | F14 | | `ETHPL_RXDV` (`eth_rx_dv`) | H12 |
| `ETHPL_TXER` (`eth_tx_er`) | A14 | | `ETHPL_RXER` (`eth_rx_er`) | J12 |
| `ETHPL_TXD0` (`eth_txd[0]`) | E12 | | `ETHPL_RXD0` (`eth_rxd[0]`) | F12 |
| `ETHPL_TXD1` | F13 | | `ETHPL_RXD1` | G14 |
| `ETHPL_TXD2` | C14 | | `ETHPL_RXD2` | G12 |
| `ETHPL_TXD3` | C12 | | `ETHPL_RXD3` | H14 |
| `ETHPL_TXD4` | B12 | | `ETHPL_RXD4` | J15 |
| `ETHPL_TXD5` | A12 | | `ETHPL_RXD5` | J14 |
| `ETHPL_TXD6` | A13 | | `ETHPL_RXD6` | H13 |
| `ETHPL_TXD7` | B14 | | `ETHPL_RXD7` | J13 |
| `ETHPL_RSTB` (`eth_rst_n`) | D13 | | `ETHPL_TXCLK` (`eth_tx_clk`) | C13 |

Six of these pins are also the PHY's straps (the FPGA-wired rows of the strap
table above; sheet 12). The example design places all 24.

⚠ **A check that a pin reached the design must ask `IS_LOC_FIXED`, not
`PACKAGE_PIN`.** The placer fills `PACKAGE_PIN` in for ports nobody
constrained, so it reports an invented location exactly as it reports a real
one; `write_bitstream`'s DRC UCIO-1 asks the right question, and the example
design's build checks `IS_LOC_FIXED` on every port before writing a bitstream.

**Checked on hardware** with the example design: a gigabit link to a
switch with RX_CLK at 125.002 MHz, a DHCP lease, ARP and ping in both
directions, and zero FCS or PHY errors. The receive capture works with no
IDELAY, on the PHY's own output timing.

---

## 14. HDMI output

| Signal | FPGA pin | Notes |
|---|---|---|
| TMDS clock P / N | T25 / U25 | Bank 65 |
| TMDS D0 P / N | N24 / P24 | Bank 65 |
| TMDS D1 P / N | V24 / W24 | Bank 65 |
| TMDS D2 P / N | V23 / W23 | Bank 65 |
| HDMI1_OUT_EN | Y16 | Bank 84, LVCMOS33. **Must be driven high.** It switches 5V to the connector (TPS2051 load switch) and enables the hot-plug buffer. A 4.7K pull-down keeps it off by default. |
| HDMI1_HPD | AB16 | Bank 84, LVCMOS33. ⚠ **Not a usable hot-plug input** -- the HPD circuit is a sink's; see below. |

- TMDS lines are **AC-coupled** (100 nF) with **51R pull-ups to 3.3V** at the connector, which emulates a TMDS current-mode driver.
- The vendor example drives them with `OBUFDS` / `IOSTANDARD LVDS`. It generates 1024×768 at 60 Hz, using an MMCM that makes 65 MHz (pixel) and 650 MHz (10× serial) from the 50 MHz clock. Other video modes are selectable in the example's top-level file.
- The DDC (EDID) lines go through a PCA9306 level shifter to nets `FPGA_I2C_SCL1/SDA1`, **which do not reach any FPGA pin**, so you cannot read the monitor's EDID. CEC (connector pin 13) is only pulled up to 3.3V (R76). Neither net leaves sheet 5, and the PL's own I2C bus is a different net (`PL_I2C_*`). The only 3.3V candidates, bank 84's unlabeled W14, Y13 and AA13, do not reach the DDC either: `ku5p.py ddc` tries every SCL/SDA pairing of them against a sink with a valid EDID, and each NAKs at 0x50. A source on this board must work without EDID, and CEC is out of reach. To add DDC, wire `FPGA_I2C_SCL1`/`SDA1` (the FPGA side of U27, pulled up by R14) to two free 3.3V FPGA pins, such as PMOD2's.
- Audio needs no extra pins: HDMI carries it in data islands inside the TMDS stream. The example design sends a stereo 48 kHz tone that way, through the encoder of the sibling repository `hh-hdmi`.
- See [section 20](#20-known-issues-and-design-notes) about the bank-65 voltage.
- ⚠ **1080p60 does not fit an OSERDESE3 here.** In component mode on this
  HP bank the OSERDESE3's `CLK` is limited to 625 MHz (Vivado's pulse-width
  check, 1.600 ns), 1.25 Gb/s a lane: enough for 720p60's 742.5 Mb/s, not
  for 1080p60's 1,485 (an OSERDESE3 at that rate fails the pulse-width check
  by 0.253 ns). Native mode is the way past it, the path the DDR4
  MIG takes on these banks: [`ip/hdmi_native_tx.tcl`](../ip/hdmi_native_tx.tcl)
  generates AMD's High Speed SelectIO Wizard for the four pairs at 1,485
  Mb/s with DIFF_SSTL12, its PLL fed from the pixel clock, a byte a word
  clock (pixel × 5/4) per lane, `data_from_fabric[0]` sent first. Behind a
  10-to-8 gearbox (`hh-hdmi`'s `hdmi_gearbox_10to8`) it meets timing on this
  board, but its output has not been confirmed on a sink. The example design here stays at
  720p60 on an OSERDESE3.

### HPD is wired like a sink's, and cannot be read

Sheet 5 wires the HPD pin the way an HDMI *input* would, not an output:

- **U28** (SN74LVC2G07, open-drain) senses the connector's HPD pin on A2 and
  drives `HDMI1_HPD` from Y2 through R70 (1K). An open-drain output can only
  pull low, and **R71 (100K) pulls `HDMI1_HPD` down**, so the net -- and AB16
  -- reads 0 whether a monitor asserts HPD or not.
- **U29** (SN74LVC1G126, tri-state, enabled by `HDMI1_OUT_EN`) drives the
  connector's HPD pin **from** `HDMI1_HPD` through R73 (1K). With the 5V
  switched on, the board therefore pulls the sink's HPD line toward
  `HDMI1_HPD`'s level, against the sink's own pull-up.
- The two form a loop: an internal pull-up on AB16 would make U29 drive the
  line high, which U28 then reports as high, and the state would latch.

With a sink attached, its EDID loaded and its TMDS locked to this board's
output, AB16 reads 0. A source design here must not wait for HPD; the sink
locks to the stream regardless.

### Checked on hardware

The example design's 720p60 output, captured by an ADV7611 HDMI receiver:

- **Timing**: the receiver measures 1280x720 active, 1650x750 total, +hsync
  +vsync, **74,250,000 Hz**, 60.00 frames/s, horizontal front porch, sync
  and back porch 110/40/220 and vertical 5/5/20 -- CEA-861 VIC 4 exactly.
- **Pixels**: a gray ramp with every level exactly 5 pixels wide, a 16x16
  checkerboard, and the color bars were each captured whole and compared with
  what was sent, pixel by pixel: **every pixel is at its position** (no slip,
  no lane swap, no bit error), and the value is `min(sent + 1, 254)` for every
  level -- the ADV7611's output processing, which keeps codes 0 and 255
  free. Sent levels 0-252 arrive as the distinct codes 1-253, and 253-255
  all arrive as 254.
- **InfoFrames**: the SPD InfoFrame names the source "hh" / "ku5p_board",
  and the AVI InfoFrame reads picture aspect 16:9 (from VIC 4) with active
  format "Same as Picture" (the design sends no AFD).
- **Audio**: the receiver's audio PLL locks to the Audio Clock Regeneration
  packets (N 6144, CTS 74250), audio sample packets are detected, and the
  Audio InfoFrame reads 48 kHz, 16-bit. (The receiver board routes none of the
  ADV7611's audio outputs, so the samples themselves are unheard.)
  ⚠ Mainline Linux `adv7604`'s `--log-status` prints the CTS wrongly: it
  computes `(0x5B<<12) + (0x5C<<8) + (0x5D & 0xF0)` where the register
  layout needs `(0x5B<<12) + (0x5C<<4) + (0x5D>>4)`, so the correct CTS of
  74,250 (0x1220A) prints as 82,080.
- **Electrical**: `DIFF_SSTL12` from the 1.2V bank carries 742.5 Mb/s per
  lane into the receiver with no error visible in 30 captured frames.

### Driving TMDS from a 1.2V bank, with the DDR4 in the design

Bank 65 is at 1.2V and carries the DDR4 address and command, so LVDS (1.8V
only on an HP bank) is not an option. **`DIFF_SSTL12` is**: it is a legal
1.2V differential output, and into the AC coupling, the connector's 51R
pull-ups and the sink's 50R termination its ~40R driver gives roughly 0.45V
peak-to-peak per leg, inside TMDS's 0.4-0.6V. The example design does this,
with an `OSERDESE3` per lane (the 10:1 serializer is `hh-hdmi`'s
`hdmi_serializer_us`: a 10:8 gearbox into an 8:1 DDR `OSERDESE3`), and
Vivado places it beside the MIG in the same bank.

UltraScale+'s `OSERDESE3` tops out at 8:1 and cannot cascade, so the pixel,
word and bit clocks must all come from one VCO at a multiple of 371.25 MHz
with integer output dividers. From 50 MHz, a 1485 MHz VCO needs M = 148.5
(above the MMCM's maximum of 128), and 1113.75 MHz needs a fractional M at
the bottom of the PFD range. Two cascaded MMCMs do it with integer dividers:
50 -> 27 MHz (VCO 1350), then 27 -> VCO 1485 -> 74.25 (pixel), 92.8125
(gearbox word) and 371.25 MHz (bit, DDR).

---

## 15. Micro-SD card

The micro-SD slot J8 has 4.7K pull-ups to 3.3V on all six lines, 3.3V power, and **no card-detect or write-protect** connection.

| SD signal | SPI-mode use | FPGA pin (bank 84, LVCMOS33) |
|---|---|---|
| CLK | SCLK | AE15 |
| CMD | MOSI | AD15 |
| DAT0 | MISO | AF13 |
| DAT1 | n/a | AE13 |
| DAT2 | n/a | AF15 |
| DAT3 / CD | CS_n | AF14 |

### Vendor SD example (`XCKU5P_sd`)

This summary comes from the example's tutorial (`SD卡读写测试.pdf`) and its source code.

> **Warning: the test destroys the card's contents.** It writes raw sectors starting at sector 0, where the MBR/partition table lives. Use a card you don't need, and reformat it afterwards.

**Structure.** Seven modules:

| Module | Role |
|---|---|
| `top` | Board top level: 50 MHz clock, SPI pins, 4 LEDs. The `arst` port (pin R20) is declared but not used, and reset is tied to 0. |
| `sd_card_test` | Wraps the test sequencer and the SD driver. It also makes a `start` pulse every 2^25 clocks (about 0.67 s). |
| `fsm_sd_chk` | Test sequencer: write a sector, read it back, compare, report |
| `sd_card_top` | SD driver top level. Sets the SPI speed parameters. |
| `sd_card_sec_read_write` | Card initialization, and single-sector read/write commands |
| `sd_card_cmd` | Turns SD commands and data blocks into SPI byte transfers |
| `spi_master` | Byte-wide SPI master with selectable CPOL and CPHA |

**SPI settings.**

- The example uses **SPI mode 3** (CPOL = 1, CPHA = 1).
- SCLK = 50 MHz / ((`clk_div` + 2) × 2).
  - During initialization `clk_div` = 496, giving about **50 kHz**. SD cards require 400 kHz or less at this stage.
  - After initialization `clk_div` = 0, giving **12.5 MHz**.
- Chip select is SD_DAT3 (AF14).

**Initialization sequence** (from `sd_card_sec_read_write` and `sd_card_cmd`):

1. Send 11 bytes of `0xFF` with CS high. That is at least 74 clocks, as SD cards require at power-up.
2. `CMD0` (GO_IDLE_STATE, CRC `0x95`). Expect R1 = `0x01`.
3. `CMD8` (SEND_IF_COND, argument `0x1AA`, CRC `0x87`), with a 4-byte R7 response. Expect R1 = `0x01`.
4. `CMD55` + `ACMD41` (argument `0x40000000`, HCS = 1). Repeat until R1 = `0x00`.
5. `CMD16` sets the block length to 512 bytes. The SPI clock then switches to high speed.
6. Data transfer uses single blocks: `CMD24` (WRITE_BLOCK, start token `0xFE`, 512 bytes, dummy CRC, then waits for the data-response token `xxx00101` and the busy period) and `CMD17` (READ_SINGLE_BLOCK, waits for token `0xFE`, then 512 bytes + CRC).

**Card compatibility.** The driver never sends `CMD58` to read the card's capacity type (CCS), and it passes the sector number straight through as the command argument. That is correct for **SDHC/SDXC** cards, which use block addressing. Standard-capacity SDSC cards (2 GB or less) expect byte addresses instead, so the driver would access the wrong locations on them. It also needs a card that answers `CMD8`, which means SD version 2.0 or later. **Use an SDHC or SDXC card.**

**Test pattern.**

- Each pass writes one 512-byte sector with the counting pattern `byte[k] = (n + k) mod 256`, where `n` is the pass number. It reads the sector back and compares every byte.
- The sector address is `n`, which is 8 bits wide. The test therefore cycles through **sectors 0–255** forever, starting a new pass on each `start` pulse.
- A `time_out` is raised if a pass does not finish within 2^26 clocks (about 1.34 s).

**LED meanings:**

| LED | Pin | Signal | Meaning |
|---|---|---|---|
| LD0 | E16 | `time_out` | A pass took longer than about 1.34 s (no card, or the card is not responding) |
| LD1 | E17 | `chk_err` | Read-back data did not match |
| LD2 | F15 | `chk_done` | A pass finished |
| LD3 | D15 | `sd_err` | `chk_err` once a pass is done, otherwise `time_out` |

Expected behavior, from the tutorial: just after programming with a card inserted, **LD0 and LD3** light. After a moment **LD2 lights and the other three go out**, which means the test passed. Pulling the card out changes the LED pattern again.

**Constraint note:** the example's XDC declares **LVCMOS18** on the SD pins, but bank 84 runs at 3.3V. Use **LVCMOS33**, as in the master XDC.

**Checked on hardware, in native 4-bit SD mode** (not the vendor example's SPI
mode), at LVCMOS33: the example design initializes a 58.3 GiB SDXC card in
5.3 ms, decodes its CID, CSD and OCR and reads blocks. DAT1 and DAT2 are
wired, so
4-bit works; there is no card-detect, so successful initialization is the
only presence signal. ⚠ For a design placing these pads, the tri-state enable
path is much slower than the data path; see
[section 6](#what-the-hd-io-banks-can-and-cannot-do).

---

## 16. PMOD headers

Four 2×6 headers. On each one, pins 9 and 10 are GND and pins 11 and 12 are +3.3V. The pin numbers below follow the schematic: odd pins are one row and even pins are the other.

| Header pin | Signal | PMOD0 (J1) | PMOD1 (J2) | PMOD2 (J3) | PMOD3 (J12) |
|---|---|---|---|---|---|
| 1 | PMOD*_0 | D10 | J10 | AA14 | K22 |
| 2 | PMOD*_4 | D11 | J11 | AB15 | M25 |
| 3 | PMOD*_1 | D9 | J9 | Y15 | K23 |
| 4 | PMOD*_5 | E10 | H11 | AA15 | K26 |
| 5 | PMOD*_2 | C9 | H9 | AC13 | M26 |
| 6 | PMOD*_6 | F9 | G10 | AD14 | L25 |
| 7 | PMOD*_3 | E11 | G11 | AD13 | K25 |
| 8 | PMOD*_7 | F10 | G9 | AC14 | L24 |

- **PMOD0 (J1), PMOD1 (J2):** bank 86. **PMOD2 (J3):** bank 84. All three are 3.3V with SRV05-4 ESD protection, so use LVCMOS33.
- **PMOD3 (J12)** goes from bank 66 (VADJ) through a **TXS0108E** auto-direction level shifter to 3.3V at the header. Use LVCMOS18 (for VADJ = 1.8V). The TXS0108E has weak output drive and is not suited to open-drain buses, strong pull-ups or heavy loads. For I2C, use PMOD0–2.

---

## 17. I2C EEPROMs

| Device | Bus | FPGA SCL / SDA | Address | Notes |
|---|---|---|---|---|
| U4 BL24C02 (2 Kbit) | PL_I2C | **W16 / AB14** (bank 84) -- see below | 0x50 | 2.2K pull-ups. WP is not connected. |
| U16 BL24C256 (256 Kbit) | SCL / SDA | **A9 / B9** (bank 86) | **0x50**, identification page 0x58 | 4.7K pull-ups. **WP is pulled high, so it is write-protected** (measured: a data byte is NAKed). Blank. |
| U25 BL24C256 (256 Kbit) | SCL / SDA | A9 / B9 | **0x51** (measured), identification page 0x59 | WP is not connected. Blank. |

All use LVCMOS33. The FMC card's I2C bus is separate: K9/K10 (see [section 12](#12-fmc-connector)).

⚠ **Three things the board does differently from the schematic reading:**

- **The PL_I2C net names are crossed at U4.** Sheet 1 (CONFIG) wires net
  `PL_I2C_SDA` to U4 pin 6 (SCL) and `PL_I2C_SCL` to pin 5 (SDA). The FPGA's
  SCL is therefore **W16** (the "SDA" net) and its SDA **AB14**. Driven by
  the names, U4 answers nothing at any address; with the two swapped it
  answers at 0x50 (measured). The master XDC and the example design follow
  the EEPROM's pins.
- **U25 answers at 0x51**, not the 0x57 that reading its address pins as A2..A0 = 111 suggests.
- **Each BL24C256 also answers at device type 1011** (0x58 for U16, 0x59
  for U25): an **identification page**, as on ST's M24xxx-D parts.

⚠ **Never write to 0x58-0x5F.** On these parts a write to the
identification page with address bit 10 set and data bit 1 set (for
example `0x5A` at offset `0x7FF0`) is the one-time, irreversible **lock**
command: the page can never be written again. The main array is not
affected. U25's identification page on the board this guide was measured on
is locked this way, and its lock-status check NAKs the data byte. `ku5p.py`
refuses every write to the 1011 range.

---

## 18. Sensors, buzzer and fan

| Function | Part | FPGA pin(s) | Notes |
|---|---|---|---|
| Barometer | The schematic says MS5611-01BA03; **it behaves as an MS5607** (measured; the vendor's docs also call it MS5607) | CSB **B10**, SCLK **B11**, SDI (MOSI) **C11**, SDO (MISO) **A10** | Bank 86, LVCMOS33. SPI mode (PS tied low), 100R series resistors. The vendor example reads it and sends the data to the PC over UART2 with a UART-to-AXI-Lite bridge. |
| Temperature | DS18B20 (plugs into 3-pin header J11) | **W13** | 1-Wire, 4.7K pull-up to 3.3V. J11 pinout: 1 = +3.3V, 2 = DQ, 3 = GND. |
| Buzzer | Passive buzzer B1, driven by N-MOSFET Q1 from 3.3V | **W12** | Needs a square wave. The vendor example plays a musical scale (262–494 Hz) from the 50 MHz clock. |
| Fan | 4-pin header J10, 12V | PWM **E15**, tach **G17** | Bank 67, LVCMOS18. PWM is open-drain through N-MOSFET Q9, so **the logic is inverted**: pin high = PWM line low. The vendor example uses 25 kHz with `OUT_INVERT = 1`. The tach is pulled up to 1.8V. |

**Measured** (the example design):

- **Barometer.** The PROM's CRC4 checks, and the same raw readings give
  **1000.3 hPa** through the MS5607 datasheet's compensation and 500 hPa
  through the MS5611's. The two parts share the commands, the PROM layout and
  the CRC and differ only in the compensation constants (the MS5607 has twice
  the sensitivity terms), so software written for an MS5611 reads half the
  real pressure on this board. Its temperature reads a few degrees above the
  DS18B20's: it sits on the board.
- **DS18B20** (the fitted probe): family code 0x28, ROM and scratchpad CRC8
  clean, 38.4 C at 12 bits, about 0.62 s per conversion, powered from J11's
  3.3V (no parasite power).
- **Fan** (the fitted one): 218 tach pulses/s = 6,540 rpm at full duty, 176
  at 75%, 127 at 50%, 66 at 25%, and stopped at 0% (it does not hold a
  minimum speed).
- **SYSMON** (the die's own sensors, internal reference): 29-37 C; VCCINT
  0.848 V, VCCAUX 1.828 V, VCCBRAM 0.849 V. SYSMON's since-configuration
  maxima read up to 0.904 V on VCCINT and 0.905 V on VCCBRAM;
  `ku5p.py sysmon` checks only the current value against +/-5 %.

---

## 19. Example projects

| # | Folder | What it shows | Main pins / IP |
|---|---|---|---|
| 1 | 点亮你的LED灯 (LED blink) | Cycles LD0 to LD7 | E18, LEDs |
| 2 | 程序的烧写与固化 (flash programming) | Bitstream settings and QSPI programming | Same as 1 (the LED order differs) |
| 3 | QSFP IBERT 40G | 4 × 10G link and eye scan on QSFP | GTY 225, refclk T7/T6 |
| 4 | QSFP IBERT 100G | 4 × 25G | GTY 225 |
| 5 | XDMA PCIe | Gen3 x4 DMA endpoint | GTY 224, F22 |
| 6 | DDR4 (MIG) | Memory traffic test | Banks 64/65, T24/U24, P19, LEDs |
| 7 | HDMI | 1024×768 color test | T25, N24, V24, V23, Y16 |
| 8 | SD card | SPI-mode sector write/read-back test. **Overwrites sectors 0–255.** | AE15, AD15, AF13, AF14 |
| 9 | AD9361 | RF card on FMC (sold separately) | n/a |
| 10 | 蜂鸣器 (buzzer) | Plays a scale | W12, K1 = reset |
| 11 | 风扇 (fan) | 25 kHz PWM fan control | E15, G17 |
| 12 | DS18B20 | 1-Wire temperature | W13 |
| 13 | 串口转AXI (UART → AXI-Lite) | PC register access over UART2 at 115200 baud | G19, H17, keys |
| 14 | MS5607 (MS5611) barometer | SPI sensor read, results over UART2 | A10, B10, B11, C11 |

---

## 20. Known issues and design notes

Most of these come from reading the schematic; items confirmed on the board are marked ✅.

1. **HDMI shares bank 65 (1.2V) with DDR4.** In UltraScale+ HP banks, LVDS *outputs* need VCCO = 1.8V. The vendor HDMI example gets past Vivado's checks only by setting another bank-65 pin (R20) to LVCMOS18. On real hardware the bank runs at 1.2V, and the AC coupling with 3.3V pull-ups makes the link work. A design that uses **DDR4 and HDMI together** will fail Vivado's bank-voltage checks with those settings. ✅ **`DIFF_SSTL12` is the 1.2V standard that works with both** ([section 14](#14-hdmi-output)); the example design uses it.
2. **The SD example's I/O standard is wrong.** It declares LVCMOS18 on bank 84, which is 3.3V. Use LVCMOS33. ✅ A card works at LVCMOS33 in native 4-bit mode.
3. **Signals that don't reach the FPGA:**
   - Ethernet MDC, MDIO and COL
   - HDMI DDC (`FPGA_I2C_SCL1/SDA1`) and CEC; HPD reaches AB16 only through a sink-style circuit that always reads low
   - All QSFP control and status lines, and the QSFP I2C bus
   - FMC PRSNT_M2C_L and PG_M2C

   Some FPGA pins have wires but no labels on the schematic (see [section 21](#21-appendix-unassigned-fpga-pins)). Measured: the HDMI DDC reaches none of them, AA13 is not ModPrsL and W14 is not LPMode; Y13 may be QSFP IntL (unconfirmed).
4. **Possible over-voltage on 1.8V pins:**
   - The 50 MHz oscillator U1 is powered from 3.3V and drives E18 (a VADJ bank) through only 43R.
   - PCIe PERST# (F22, a VADJ bank) is pulled up to 3.3V through 10K.

   Both work, but they are outside the datasheet limits for a 1.8V HP bank. ⚠ That the 50 MHz path runs for hours says nothing about what it does to the pin over years. Treat it as this board's own design decision, not as a pattern to repeat on a new board.
5. **The 156.25 MHz oscillator (X2) is marked "100M" in the schematic.** ✅ It runs at 156.254 MHz (counted in the fabric); the "100M" is a footprint label.
6. **The PCIe lanes are reversed** (lane 0 = channel 3). The master XDC handles this with explicit pin locations.
7. **The FMC connector is full-size (HPC) with only the smaller (LPC) signal set.** Cards that need HA, HB or more than 8 high-speed lanes will not work fully.
8. **VADJ is set by a jumper, not by software.** Set CON3 for your FMC card before powering up.
9. **The vendor PCIe example constraint file** looks up the reference clock through `GTYE4_CHANNEL_X0Y15`, then overrides it with `PACKAGE_PIN AB7`. Use the explicit pin.
10. **Parts that differ from the schematic** (all measured): the configuration flash is an **MT25QU128**, not an MT25QU256 ([section 4](#4-configuration-jtag-and-flash)); the barometer behaves as an **MS5607**, not an MS5611 ([section 18](#18-sensors-buzzer-and-fan)); U25 answers at **0x51**, not 0x57 ([section 17](#17-i2c-eeproms)).
11. **The PL_I2C net names are crossed at U4**: the FPGA's SCL is W16 and its SDA is AB14 ([section 17](#17-i2c-eeproms)).
12. **The CP2105's flow control reaches no FPGA pin**, and with both ports streaming the Standard port can drop bytes of a long reply ([section 8](#8-usb-uart)).
13. **QSFP28 needs optical or active modules**: the QSFP lines have no AC-coupling capacitors (UG578 asks for 100 nF). Through an active optical cable every lane is error-free; through passive copper (DAC cables, breakouts, loopback plugs) no lane is reliable at any rate ([section 11](#11-qsfp28)).
14. **HDMI hot-plug cannot be read**: the HPD circuit is a sink's, and AB16 reads 0 with a monitor attached ([section 14](#14-hdmi-output)).

---

## 21. Appendix: unassigned FPGA pins

These user I/O pins have no net label in the schematic. Some have a wire drawn that leads nowhere.

The last column shows what the same pin does on the related RK-XCKU5P-F V1.2 board ([section 22](#22-related-board-rk-xcku5p-f-v12)). It hints at what the unlabeled wires may have been meant for.

| Bank | Pin | Use on RK-XCKU5P-F |
|---|---|---|
| 64 (1.2V) | AC16, AE18, AE20, AE26, AF20, AF22, Y21 | Unused on that board too |
| 65 (1.2V) | AA23, N26 | Unused |
| 65 (1.2V) | R25 | DDR4_A10 |
| 65 (1.2V) | T20 | MIPI_LAN2_P |
| 66 (VADJ) | G22, M24 | Unused |
| 66 (VADJ) | K20, L20, L22, L23 | RGMII PHY1_TXD3, TXD2, TXD1, TXD0 |
| 84 (3.3V) | AA13 | QSFP_MODPRSL -- reads **high** with a pull-up and a plug in the cage; not the HDMI DDC either ([section 14](#14-hdmi-output)) |
| 84 (3.3V) | Y13 | QSFP_INTL -- reads high with a pull-up; not the HDMI DDC; may be IntL ([section 11](#11-qsfp28)) |
| 84 (3.3V) | W14 | QSFP_LPMODE -- reads high with a pull-up, so not LPMode (1K pull-down); not the HDMI DDC |

GTY reference clock inputs with nothing connected:
- Y7/Y6 (224 REFCLK1)
- V7/V6 (225 REFCLK0). The RK-XCKU5P-F uses this input for its 156.25 MHz QSFP clock.
- P7/P6 (226 REFCLK0). The RK-XCKU5P-F uses this input for FMC GBTCLK0.
- H7/H6 (227 REFCLK1)

---

## 22. Related board: RK-XCKU5P-F V1.2

The **RK-XCKU5P-F V1.2** (made by RIGUKE) is a closely related board with public collateral at <https://github.com/tommythorn/rk-xcku5p-f-v1.2>. That repository's README mentions "a very similar board on the market *with* HDMI but … only 1 GiB", which matches this board.

The two boards are **not pin-compatible**. Do not use RK-XCKU5P-F constraint files here. They do share the FPGA-side layout for several interfaces, which independently confirms parts of this manual.

### What is the same

| Interface | Shared details |
|---|---|
| FPGA | XCKU5P-FFVB676, speed grade -2, industrial temperature |
| PCIe | Identical: GTY quad 224, refclk AB7/AB6, all 8 lane pairs on the same pins, including the lane reversal (lane 0 = channel 3) |
| DDR4 byte groups | DQS0–3 (AC26/AD26, AA22/AB22, AC18/AD18, AB17/AC17) and DM0–3 (AE25, AE22, AD20, Y20) on identical pins, so data lanes sit in the same bank-64 byte groups. The DQ bit order within each byte and all address/command pins **differ**. |
| DDR4 reference clock | T24/U24, `DIFF_SSTL12`, in bank 65. That board uses a 200 MHz oscillator here; this board uses 100 MHz. |
| QSFP28 lanes | GTY quad 225, lanes 1–4 on the same channels (TX AA5, W5, U5, R5; RX Y2, V2, T2, P2) |
| QSFP clock | 156.25 MHz LVDS oscillator (SiT9120AI). On that board it goes to MGTREFCLK0_225 (V7/V6); on this board it goes to MGTREFCLK1_225 (T7/T6). |
| Configuration | Bank 0 at 1.8V, Master SPI x4. Same bitstream settings (SPIx4, 51 MHz, `UNUSEDPIN Pullup`). |
| XDMA example | Same IP settings, device ID 9034 |

### What is different

| Feature | This board (with HDMI) | RK-XCKU5P-F V1.2 |
|---|---|---|
| DDR4 | 2× MT40A256M16GE-075E = 1 GB | 2× MT40A512M16LY-062E/-075 = 2 GB (BG1 not routed) |
| Flash | MT25QU128 (128 Mb; the schematic says MT25QU256) | MX25U51245G (512 Mb) |
| USB debug | USB2513 hub + FT232HQ (JTAG) + CP2105 (2 UARTs) | FT2232HQ (JTAG + 1 UART) |
| Ethernet | RTL8211EG, GMII, bank 87 (3.3V), no MDIO | RTL8211F-CG, RGMII, bank 66 (1.8V), MDIO on L19/M19 |
| Video / camera | HDMI output | MIPI CSI-2 4-lane (no HDMI) |
| Expansion | 4× PMOD | 40-pin header (ALINX-compatible), banks 86/87 |
| Clocks | 50 MHz (E18) + 100 MHz diff (T24/U24) | 50 MHz (AC13) + 200 MHz diff (T24/U24) |
| QSFP sideband | Hard-wired, not connected to the FPGA | ResetL/ModSelL/LPMode/IntL/ModPrsL/I2C on bank 84 |
| FMC | DP0 on quad 227 channel 3 | DP0 on quad 226 channel 0 (lane order reversed relative to this board). LA pairs on different pins. |
| VADJ | Jumper CON3: 1.8V or 2.5V | Set by a feedback resistor: 1.8V (default) or 1.2V |
| Fan | 4-pin with PWM and tach | 2-wire, on/off only |
| LEDs / keys | 8 LEDs, 4 keys (bank 67/65), 4-way DIP switch | 4 LEDs, 4 keys (bank 86) |

### Other useful points from that repository

- It recommends **SD 2.0 cards of 8–32 GB** (SDHC) for its SD test. That agrees with the SDHC/SDXC requirement of this board's SD example ([section 15](#15-micro-sd-card)).
- The FMC GTY lanes are specified for **25 Gb/s**.
- Its factory test uses an FMC loopback card and gets 12 GTY links (4 QSFP + 8 FMC) in IBERT. The same approach applies to this board's FMC lanes, but it has not been tried here.

---

## 23. The example design and the host tool

This repository carries a design that exercises the whole board, and a PC
program that tests each part of it. The board has no processor, so the PC
does the processor's work: every peripheral is a register block on one bus,
and the PC reaches the bus through a UART bridge on **either** CP2105 port.

| | |
|---|---|
| [Design](hh-xcku5p-design.md) | blocks, clocks, registers, verification, and hardware measurements |
| [PL build guide](../pl/README.md) | synthesis, configuration options, and programming |
| [`../pl/board/SPEC.md`](../pl/board/SPEC.md) | the bus and the UART protocol |
| [the host-tool guide](host-tool-guide.md) | `ku5p.py`: one subcommand per peripheral, and `all` |

### What the design is

- **Clocks.** The bus runs at 100 MHz from an MMCM on U1 (E18); the DDR4
  user interface at 200 MHz from X1; the QSFP user clocks from X2; HDMI from
  two cascaded MMCMs on U1 ([section 14](#14-hdmi-output)). A 16-channel
  frequency counter measures every reference clock against U1.
- **Registers.** One 32-bit bus, a block per peripheral: system (ID, build
  time from `USR_ACCESS`, uptime, status) at `0x0`, GPIO `0x100`, frequency
  counters `0x200`, fan and buzzer `0x300`, SYSMON `0x400`, three I2C
  masters `0x800`, SPI (barometer) `0x900`, 1-Wire `0xA00`, configuration
  flash `0xB00`, DDR4 `0x1000`, micro-SD `0x2000`, HDMI `0x3000`, QSFP
  `0x4000`, Ethernet `0x1_0000` (its control block at `0x1_8000`).
  [the design document](hh-xcku5p-design.md#5-address-map-and-registers) has the map in full.
- **Host link.** A UART bridge at 921,600 baud on each CP2105 port; an
  arbiter lets both ports use the bus at once.
- **LEDs at power-up** (auto mode): LD0 heartbeat, LD1 DDR4 calibrated, LD2
  all four QSFP lanes PRBS-locked, LD3 the HPD pin (always off on this
  board), LD4 UART traffic, LD5 SYSMON over-temperature, LD6 a bus timeout
  has happened, LD7 any key held.
- **HDMI.** 1280x720p60 (CEA VIC 4, 16:9) with a 48 kHz stereo test tone.
  The SPD InfoFrame names the source "hh" / "ku5p_board", and the AVI
  InfoFrame carries no active format description (AFD).
- **Checks before hardware.** `pl/sim/run.sh` runs 22 self-checking
  simulation benches, a four-state board housekeeping test, and a MIG-model reset
  test; `python -m unittest discover -s tools/tests -t tools` tests
  the host tool against a model of the board. The pre-commit hook runs the
  host tool's tests on every commit, and the benches when anything under
  `pl/board/rtl/` or `pl/sim/` is staged.

### What it needs

The design uses shared cores from sibling repositories (`hh-uart`,
`hh-hdmi`, `hh-emac`, `hh-sdcard`) and the Vivado wrapper in
`retrosim-build`, all checked out next to this repository. The README's
[Requirements](../README.md#requirements) section lists what each
repository provides and the tools the build needs.

### Quick start

1. Build and load with Vivado 2026.1:

   ```sh
   pl/board/build.sh synth                         # about 25 minutes
   pl/board/build.sh prog
   ```

   `build.sh [synth|impl|ip|prog|prog-flash] [25|10|6|3] [ac|dc]`: `impl`
   re-implements from the last synthesis checkpoint, `ip` only generates the
   IP cores, and `prog-flash` writes the bitstream into the configuration
   flash. The second argument picks the QSFP line rate (25.78125 Gb/s by
   default; 10.3125, which also switches to 6.25 and 3.125 at run time; or
   6.25 or 3.125 fixed), and the third the QSFP receivers' coupling (AC by
   default; see [section 11](#11-qsfp28)). Output goes to `$KU5P_BUILD`
   (default `C:/ku5p-build` on Windows, `~/ku5p-build` elsewhere), one
   directory per configuration. `prog` loads the bitstream over JTAG and is
   volatile: power-cycling the board, or pressing SW2, reloads whatever the
   flash holds. If more than one JTAG cable is attached, set `VIVADO_TARGET`
   to this board's cable serial (a `get_hw_targets` filter):
   `VIVADO_TARGET=<cable serial> pl/board/build.sh prog`.

2. Talk to it (Python 3.9 or later with pyserial):

   ```sh
   python tools/ku5p.py info     # ID, build time, uptime, status
   python tools/ku5p.py all      # every non-destructive test, with a summary
   ```

   The tool finds the board's CP2105 by its USB ID and uses its Standard
   COM Port (UART1), and the Enhanced COM Port (UART2) for `both-ports` and
   `all`. With more than one CP2105 attached, name the ports with `--port`
   and `--port2` (for example `COM11` on Windows or `/dev/ttyUSB0` on
   Linux).

3. Peripherals one at a time: `both-ports`, `leds`, `keys [--wait]`,
   `dip [--wait]`, `pmod [--loop A:B]`, `misc`, `freq`, `fan`, `beep`,
   `sysmon`, `eeprom [--write-test]`, `baro`, `temp`, `flash`,
   `ddr [--full]`, `sd [--read LBA]`, `ddc`,
   `hdmi [--pattern N|cycle] [--tone on|off]`, `qsfp [--pma] [--rate 10|6|3]`,
   `qsfp-peer --zynq USER@HOST | --m138 PORT`, `eyescan`, and
   `eth [status|dhcp|ping IP|serve]`; `zynq-m138` tests the two peer boards
   against each other with no XCKU5P attached.
   [the host-tool guide](host-tool-guide.md) describes each. `keys --wait`
   and `dip --wait` need an operator to press the keys and flip the
   switches, and `pmod --loop` needs a jumper wire.

### What it will not do

The micro-SD card and the configuration flash may hold another design's
data, such as an operating-system disk image and its bitstream, so both are
**write-locked in hardware** unless a magic value is written to an unlock
register, and the host tool has no path that writes either. The one
exception is deliberate: `build.sh prog-flash` writes a bitstream into the
configuration flash through Vivado's own flash programmer, replacing what the
flash held.

The EEPROM tests write only where they can put the data back:
`eeprom --write-test` saves all three EEPROMs, then inverts and restores the
last page of U4 and of U25, and writes one byte of U16 to prove that its
write protection holds (restoring it if the write gets through). `all
--with-eeprom-write` runs the same test without the U16 probe. Nothing
writes an identification page ([section 17](#17-i2c-eeproms)).

---

*Sources: vendor schematic `XCKU5P原理图.pdf` (13 sheets: CONFIG, DDR4, FMC, HDIO, HDMI, HRIO, GTY, PCIE, POWER, QSFP, REMAIN_PART, RTL8211EG, USB_JTAG), the example projects and tutorials in `1-教程文件档与项目` (including the SD tutorial `SD卡读写测试.pdf`), and the RK-XCKU5P-F V1.2 collateral at github.com/tommythorn/rk-xcku5p-f-v1.2 (user manual, pin-definition spreadsheet, schematic, example projects).*
