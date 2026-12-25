#!/usr/bin/env bash
# The logic-only LLM, from nothing to a story on the board.
#   part4/build.sh            model -> memory images -> simulation check -> compile -> program
#   part4/build.sh sim        stop after the simulation check (no Quartus or board needed)
#   part4/build.sh program    load the last build into the FPGA and show its output
set -euo pipefail
cd "$(dirname "$0")"
action="${1:-all}"
LLAMA2C_COMMIT=350e04fe35433e6d2941dce5a1f53308f87058eb   # karpathy/llama2.c, 2024-05-29
TINYLLAMAS=https://huggingface.co/karpathy/tinyllamas/resolve/main/stories260K
deps=deps
mkdir -p "$deps"

if [[ "$action" != program ]]; then
  # 1. Karpathy's llama2.c (the C model reuses its run.c) and the 260K-parameter model
  if [[ ! -f "$deps/llama2.c/run.c" ]]; then
    git clone -q https://github.com/karpathy/llama2.c "$deps/llama2.c"
    git -C "$deps/llama2.c" checkout -q "$LLAMA2C_COMMIT"
  fi
  for f in stories260K.bin tok512.bin; do
    [[ -f "$deps/$f" ]] || curl -fsSL -o "$deps/$f" "$TINYLLAMAS/$f"
  done

  # 2. Quantize the model, write the memory images in mem/, and compare the
  #    integer model's stories with llama2.c's floating-point ones
  gcc -O2 -I "$deps/llama2.c" -o "$deps/fxmodel" model/fxmodel.c -lm
  "$deps/fxmodel" "$deps/stories260K.bin" "$deps/tok512.bin" -w mem -q | grep -v '^ranges'
  for p in 0 1 2 3 77 469; do  # one trace per prompt checked in simulation: the hand-written four and two built ones
    "$deps/fxmodel" "$deps/stories260K.bin" "$deps/tok512.bin" -t "$deps/trace_p$p.txt" -p "$p" -q >/dev/null
  done

  # 3. Simulate the hardware and check it against the C model, bit for bit
  if command -v verilator >/dev/null; then
    sim/build.sh
    for p in 0 1 2 3 77 469; do
      echo -n "prompt $p: "; sim/obj/vtb "$p" "$deps/trace_p$p.txt" | tail -1
    done
  else
    echo "verilator not found: skipping the simulation check"
  fi
  [[ "$action" == sim ]] && exit 0

  # 4. Compile (about 7 minutes)
  source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
  (cd quartus && quartus_sh --flow compile top)
fi

# 5. Program, then watch the story arrive (Ctrl-C to quit; KEY0 writes another from a random prompt)
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;quartus/output_files/top.sof"
juart-terminal -c 1 -d 1 -i 0
