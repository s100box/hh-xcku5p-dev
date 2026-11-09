# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
#
# One bench built the way Verilator's own --main driver builds it under MSVC:
# every translation unit compiled with VL_TIME_CONTEXT, line and toggle
# coverage, Release (/O2). In this configuration a packed TXD vector driven
# bit by bit from two instances reads stale in the UART bridge bench's monitor
# (doc/coverage.md). check.ps1 configures, builds and runs it; the shared
# runner (pl/sim/cov.sh) builds benches differently.
cmake_minimum_required(VERSION 3.20)
project(ku5p_time_context CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_package(verilator REQUIRED)

set(TOP "" CACHE STRING "bench top module")
set(SRCS "" CACHE STRING "absolute bench sources")
set(VLT "" CACHE STRING "coverage.vlt")
if(NOT TOP OR NOT SRCS OR NOT VLT)
  message(FATAL_ERROR "TOP, SRCS and VLT are required; use check.ps1")
endif()

add_executable(vl-${TOP} placeholder.cpp)
target_link_options(vl-${TOP} PRIVATE /STACK:268435456)
verilate(vl-${TOP}
  TOP_MODULE ${TOP}
  THREADS 1
  PREFIX V_${TOP}
  SOURCES ${SRCS}
  VERILATOR_ARGS
    --main --timing --coverage-line --coverage-toggle ${VLT} -O1 --output-split-cfuncs 0
    -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --x-assign 0 --x-initial 0
)
