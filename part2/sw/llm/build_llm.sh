#!/bin/bash
# build_llm.sh <name> <llm.c|llmq.c> <model.bin> <tokenizer.bin> [extra cmake -D args...]
set -e
here=$(cd "$(dirname "$0")" && pwd)
name=$1 src=$2 model=$(realpath "$3") tok=$(realpath "$4"); shift 4
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1
export PATH=/opt/altera_pro/26.3/riscfree/build_tools/cmake/bin:/opt/altera_pro/26.3/riscfree/toolchain/riscv32-unknown-elf/bin:$PATH
cmake -S "$here" -B "$here/build_$name" -DCMAKE_BUILD_TYPE=Release \
      -DLLM_SRC="$src" -DMODEL_BIN="$model" -DTOK_BIN="$tok" "$@" > "$here/build_$name.cmake.log"
nice make -C "$here/build_$name" llm.elf 2>&1 | grep -E "error|Error" || true
riscv32-unknown-elf-size "$here/build_$name/llm.elf"
python3 "$here/../scan_fmv_hazard.py" "$here/build_$name/llm.elf" | sed 's/^/hazard scan: /'
