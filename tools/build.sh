#!/usr/bin/env bash
# Compile a Quartus project and optionally program the Atum A3 Nano over JTAG.
#   tools/build.sh part1/01_blinky            compile only
#   tools/build.sh part1/01_blinky program    compile, then load into the FPGA (until power-off)
set -euo pipefail
dir="$1"; action="${2:-}"
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
cd "$dir"
proj="$(basename "$(ls *.qpf)" .qpf)"
quartus_sh --flow compile "$proj"
if [[ "$action" == program ]]; then
  quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;output_files/$proj.sof"
fi
