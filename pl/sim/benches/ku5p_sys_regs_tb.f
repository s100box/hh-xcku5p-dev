# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
# System registers (ID, version, USR_ACCESS, scratch, uptime, status).
# The stub comes first: the bench reads its KU5P_USR_ACCESS_SIM macro.
pl/sim/stubs/prims_infra.sv
pl/sim/ku5p_sys_regs_tb.sv
pl/board/rtl/ku5p_sys_regs.sv
