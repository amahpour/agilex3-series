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
  # two typed prompts; the second is 60 tokens, more than a prompt in ROM can have
  "$deps/fxmodel" "$deps/stories260K.bin" "$deps/tok512.bin" -t "$deps/trace_typed1.txt" -q \
    -P "The cat sat on the mat" >/dev/null
  "$deps/fxmodel" "$deps/stories260K.bin" "$deps/tok512.bin" -t "$deps/trace_typed2.txt" -q \
    -P "Zyx Quokka #42 & Wolfgang Jr. vexed @Bjorn: {Pzazz} 9876543210" >/dev/null

  # 3. Simulate the hardware and check it against the C model, bit for bit
  if command -v verilator >/dev/null; then
    sim/build.sh
    for p in 0 1 2 3 77 469; do
      echo -n "prompt $p: "; sim/obj/vtb "$p" "$deps/trace_p$p.txt" | tail -1
    done
    for t in 1 2; do
      echo -n "typed prompt $t: "; sim/obj/vtb typed "$deps/trace_typed$t.txt" | tail -1
    done
    # the tokenizer: 3000 strings typed into it, against llama2.c's own encode()
    sim/obj_tok/vtok gen 3000 > "$deps/tok_strings.txt"
    "$deps/fxmodel" "$deps/stories260K.bin" "$deps/tok512.bin" -e "$deps/tok_strings.txt" > "$deps/tok_want.txt"
    echo -n "tokenizer: "; sim/obj_tok/vtok "$deps/tok_strings.txt" "$deps/tok_want.txt" | tail -1
  else
    echo "verilator not found: skipping the simulation check"
  fi
  [[ "$action" == sim ]] && exit 0

  # 4. Compile (about 5 minutes)
  source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
  (cd quartus && quartus_sh --flow compile top)
fi

# 5. Program, then watch the story arrive. Then type a prompt and press Enter, or
#    press KEY0 for a random one; Ctrl-C quits.
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;quartus/output_files/top.sof"
juart-terminal -c 1 -d 1 -i 0
