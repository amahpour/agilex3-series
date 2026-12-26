#!/usr/bin/env bash
# Build the Verilator testbenches (run from part4/):
#   sim/obj/vtb        the engine alone, checked against the C model's trace
#   sim/obj_tok/vtok   the tokenizer alone, checked against llama2.c's encode()
#   sim/obj_sys/vsys   engine + tokenizer + console + a JTAG UART model: prints what juart-terminal shows
set -euo pipefail
cd "$(dirname "$0")/.."
V="verilator --cc --exe --build -O3 -j 8 -Wno-fatal -Wno-WIDTH -Irtl -Imem"
nice $V --public-flat-rw --top-module llm_engine -Mdir sim/obj -o vtb \
    rtl/llm_mem.sv rtl/llm_engine.sv sim/tb.cpp >sim/build.log 2>&1 || { tail -30 sim/build.log; exit 1; }
nice $V --top-module tokenizer -Mdir sim/obj_tok -o vtok \
    rtl/llm_mem.sv rtl/tokenizer.sv sim/tok_tb.cpp >>sim/build.log 2>&1 || { tail -30 sim/build.log; exit 1; }
nice $V --top-module sys_tb -Mdir sim/obj_sys -o vsys rtl/llm_mem.sv rtl/llm_engine.sv rtl/tokenizer.sv \
    rtl/console.sv sim/sys_tb.sv sim/sys_tb.cpp >>sim/build.log 2>&1 || { tail -30 sim/build.log; exit 1; }
echo "built sim/obj/vtb, sim/obj_tok/vtok and sim/obj_sys/vsys"
