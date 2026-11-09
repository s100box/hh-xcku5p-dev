# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# Both UART bridges, the arbiter and the decoder, driven with real serial
# bits at 921,600 baud. The UART cores are hh-uart's, used in place.
pl/sim/ku5p_uart_bridge_tb.sv
pl/board/rtl/ku5p_uart_bridge.sv
pl/board/rtl/ku5p_bus_arb.sv
pl/board/rtl/ku5p_bus_decode.sv
../hh-uart/rtl/uart_baud_dds.sv
../hh-uart/rtl/uart_rx_core.sv
../hh-uart/rtl/uart_tx_core.sv
