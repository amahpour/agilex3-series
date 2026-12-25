#!/usr/bin/env bash
# llama2.c on Part 2's Nios V, in one command.
#   part2/sw/llm/llm.sh float   stories260K, float32 (llama2.c's run.c)
#   part2/sw/llm/llm.sh int8    stories260K, int8 (llama2.c's runq.c)
#   part2/sw/llm/llm.sh dot4    stories260K, int8, inner loop on the ci_dot4 custom instruction
#   part2/sw/llm/llm.sh 15m     stories15M (17 MB as int8) with ci_dot4; loading it takes about a minute
# float and int8 run on the Part 2 hardware (part2/build.sh hw sw);
# dot4 and 15m need the hardware with the custom instruction (part2/build.sh dot4).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
part2=$(cd "$here/../.." && pwd)
deps=$here/deps
LLAMA2C_COMMIT=350e04fe35433e6d2941dce5a1f53308f87058eb   # karpathy/llama2.c, 2024-05-29
HF=https://huggingface.co/karpathy/tinyllamas/resolve/main
mkdir -p "$deps"

# llama2.c, ported to the Nios V by a script (the model is linked into the program)
if [[ ! -f "$deps/llama2.c/run.c" ]]; then
  git clone -q https://github.com/karpathy/llama2.c "$deps/llama2.c"
  git -C "$deps/llama2.c" checkout -q "$LLAMA2C_COMMIT"
fi
[[ -f "$here/llm.c" ]]  || python3 "$here/port_llama2c.py" "$deps/llama2.c/run.c" "$here/llm.c"
[[ -f "$here/llmq.c" ]] || python3 "$here/port_llama2c.py" "$deps/llama2.c/runq.c" "$here/llmq.c"

get() { [[ -f "$deps/$2" ]] || curl -fsSL -o "$deps/$2" "$1"; }
q8()  { [[ -f "$deps/$2" ]] || python3 "$here/quantize_v2.py" "$deps/$1" "$deps/$2" "$3"; }
defs=()
case "${1:-float}" in
  float) get "$HF/stories260K/stories260K.bin" stories260K.bin
         get "$HF/stories260K/tok512.bin" tok512.bin
         name=f260k src=llm.c model=stories260K.bin tok=tok512.bin ;;
  int8|dot4)
         get "$HF/stories260K/stories260K.bin" stories260K.bin
         get "$HF/stories260K/tok512.bin" tok512.bin
         q8 stories260K.bin stories260K_q80.bin 4
         name=q260k src=llmq.c model=stories260K_q80.bin tok=tok512.bin
         if [[ "$1" == dot4 ]]; then name=q260k_dot4; defs=(-DLLM_DEFS=LLM_DOT4); fi ;;
  15m)   get "$HF/stories15M.bin" stories15M.bin
         [[ -f "$deps/tokenizer.bin" ]] || cp "$deps/llama2.c/tokenizer.bin" "$deps/tokenizer.bin"
         q8 stories15M.bin stories15M_q80.bin 32
         name=q15m_dot4 src=llmq.c model=stories15M_q80.bin tok=tokenizer.bin defs=(-DLLM_DEFS=LLM_DOT4) ;;
  *)     echo "usage: $0 float|int8|dot4|15m"; exit 1 ;;
esac

"$here/build_llm.sh" "$name" "$src" "$deps/$model" "$deps/$tok" "${defs[@]}"
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;$part2/output_files/top.sof" >/dev/null
"$part2/sw/run_elf.sh" "$here/build_$name/llm.elf" 900
