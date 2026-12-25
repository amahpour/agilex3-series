#!/usr/bin/env bash
# Simulate the real board top, rtl/top.sv, with stand-ins for the Altera IP and
# work the buttons and switches: power-up story, no terminal, all four prompts,
# a bouncy press, a held press, the heartbeat. Takes about a minute.
set -euo pipefail
cd "$(dirname "$0")/.."
V="verilator --cc --exe --build -O3 -j 8 -Wno-fatal -Wno-WIDTH -Irtl -Imem"
nice $V --top-module top_tb -Mdir sim/obj_top -o vtop rtl/llm_mem.sv rtl/llm_engine.sv \
    rtl/printer.sv rtl/top.sv sim/top_tb.sv sim/top_tb.cpp > sim/buttons_build.log 2>&1 \
    || { tail -30 sim/buttons_build.log; exit 1; }
cd sim && ./obj_top/vtop 2>&1 | grep -a '^\[tb\]'
