#!/usr/bin/env bash
# Compile and (optionally) program over the on-board USB-Blaster III.
#   ./build.sh           compile only
#   ./build.sh program   compile, then program the FPGA (volatile, SRAM)
set -euo pipefail
cd "$(dirname "$0")"
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
quartus_sh --flow compile blinky
if [[ "${1:-}" == program ]]; then
  jtagconfig
  quartus_pgm -c 1 -m jtag -o "p;output_files/blinky.sof"
fi
