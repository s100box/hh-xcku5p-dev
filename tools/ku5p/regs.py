# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Window bases of the ku5p_board register bus (pl/board/SPEC.md).

Register offsets inside each window live in the module that drives it.
"""

SYS = 0x00_0000
GPIO = 0x00_0100
FREQ = 0x00_0200
FANBEEP = 0x00_0300
SYSMON = 0x00_0400
I2C_PL = 0x00_0800      # U4 BL24C02
I2C_EE = 0x00_0840      # U16 + U25 BL24C256
I2C_FMC = 0x00_0880     # the FMC connector's bus
SPI = 0x00_0900         # barometer (MS5611 on the schematic, behaves as an MS5607)
ONEWIRE = 0x00_0A00     # DS18B20 on J11
QSPI = 0x00_0B00        # configuration flash
DDR4 = 0x00_1000
SD = 0x00_2000
HDMI = 0x00_3000
QSFP = 0x00_4000
ETH = 0x01_0000         # emac_core byte bus, one byte per word
ETHW = 0x01_8000        # Ethernet wrapper

CLK_HZ = 100_000_000    # the register clock
