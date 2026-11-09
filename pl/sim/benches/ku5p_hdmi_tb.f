# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# ku5p_hdmi from the register bus to the serial lanes, decoded back to pixels,
# syncs and data islands. VENDOR_XILINX_US takes hdmi_serializer_us's OSERDESE3
# path, against the models in prims_hdmi.sv; ../hh-hdmi is referenced in place.
-DVENDOR_XILINX_US
pl/sim/stubs/prims_hdmi.sv
../hh-hdmi/rtl/hdmi_channel.sv
../hh-hdmi/rtl/hdmi_packet.sv
../hh-hdmi/rtl/hdmi_audio_src.sv
../hh-hdmi/rtl/hdmi_encoder.sv
../hh-hdmi/rtl/hdmi_serializer_us.sv
pl/board/rtl/ku5p_hdmi_clocks.sv
pl/board/rtl/ku5p_video_pattern.sv
pl/board/rtl/ku5p_tone.sv
pl/board/rtl/ku5p_hdmi.sv
pl/sim/ku5p_hdmi_tb.sv
