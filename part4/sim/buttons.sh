#!/usr/bin/env bash
# Simulate the real board top, rtl/top.sv, with stand-ins for the Altera IP, and
# work it like a person would: the power-up story with no terminal open, typed
# prompts (with Backspace, a full line, keys typed during a story), KEY0 for a
# random prompt (a bouncy press, a held press), the heartbeat. Typed stories are
# compared with the C model's, word for word. Takes a few minutes; what the
# board printed ends up in sim/obj_top/printed.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -x deps/fxmodel ]] || { echo "run part4/build.sh sim first (it builds deps/fxmodel)"; exit 1; }
V="verilator --cc --exe --build -O3 -j 8 -Wno-fatal -Wno-WIDTH -Irtl -Imem"
nice $V --top-module top_tb -Mdir sim/obj_top -o vtop rtl/llm_mem.sv rtl/llm_engine.sv rtl/tokenizer.sv \
    rtl/console.sv rtl/top.sv sim/top_tb.sv sim/top_tb.cpp > sim/buttons_build.log 2>&1 \
    || { tail -30 sim/buttons_build.log; exit 1; }
# the C model's stories for the prompts the testbench types
i=1
for p in "The cat sat on the mat" "The dog ran" "Zyx Quokka #42 & Wolfgang Jr. vexed @Bjorn: {Pzazz} 9876543210" "Hi"; do
  deps/fxmodel deps/stories260K.bin deps/tok512.bin -P "$p" -s "sim/obj_top/want$i.txt" -q >/dev/null
  i=$((i + 1))
done
cd sim && ./obj_top/vtop 2>&1 | grep -a '^\[tb\]'
