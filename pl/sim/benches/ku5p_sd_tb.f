# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# ku5p_sd with ../hh-sdcard's engine and bit-level card model, referenced in
# place. SIM_SPEEDUP shortens sd_sd4's power-up ramp and poll caps only.
-DSIM_SPEEDUP
../hh-sdcard/rtl/hh_sdcard_pkg.sv
../hh-sdcard/rtl/sd_spi.sv
../hh-sdcard/rtl/sd_sd4.sv
../hh-sdcard/rtl/sdcard_clock_dds.sv
../hh-sdcard/rtl/sdcard_speed_auto.sv
../hh-sdcard/rtl/hh_sdcard.sv
../hh-sdcard/sim/models/sd_card_unified.sv
pl/board/rtl/ku5p_sd.sv
pl/sim/ku5p_sd_tb.sv
