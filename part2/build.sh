#!/usr/bin/env bash
# Part 2: a Nios V system, from a Tcl script to "Hello from inside the FPGA".
#   part2/build.sh          build the system and the C program, load both, open the terminal
#   part2/build.sh hw       hardware only: generate the system and compile (about 4 minutes)
#   part2/build.sh sw       the C program only (after hw)
#   part2/build.sh run      load the hardware and the program, open the terminal
#   part2/build.sh dot4     hardware + BSP with the int8 dot-product custom instruction (for llm/)
set -euo pipefail
cd "$(dirname "$0")"
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
export PATH=/opt/altera_pro/26.3/riscfree/build_tools/cmake/bin:/opt/altera_pro/26.3/riscfree/toolchain/riscv32-unknown-elf/bin:$PATH
export QUARTUS_ROOTDIR=${QUARTUS_ROOTDIR:-/opt/altera_pro/26.3/quartus}   # elf2hex needs it; qinit.sh doesn't set it
search='sdram_axi/,ci_dot4/,$'

hw() {
  # qsys-script adds to an existing system instead of replacing it, so start clean.
  # It lists each generated IP in top.qsf; drop those lines and let it add them back.
  rm -rf niosv_sys.qsys niosv_sys ip/niosv_sys
  sed -i '\|IP_FILE ip/niosv_sys/|d' top.qsf
  qsys-script --script=niosv_sys.tcl --quartus-project=top.qpf --search-path="$search" --cmd="set dot4 ${dot4:-0}"
  qsys-generate niosv_sys.qsys --synthesis=VERILOG --quartus-project=top.qpf --search-path="$search"
  quartus_sh --flow compile top
}
bsp() {
  rm -rf sw/bsp
  niosv-bsp -c --quartus-project=top.qpf --qsys=niosv_sys.qsys --type=hal \
    --search-path="$search" --script=sw/bsp_settings.tcl sw/bsp/settings.bsp
}
sw() {
  bsp
  cmake -S sw/hello -B sw/hello/build -DCMAKE_BUILD_TYPE=Release
  make -C sw/hello/build
}
run() {
  quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;output_files/top.sof"
  # After programming, whatever program is still in SDRAM boots for a moment.
  # Load ours with the CPU halted, throw away what the old one printed, then start.
  niosv-download -r sw/hello/build/hello.elf -c 1 < /dev/null
  pkill -u "$USER" -f ash-probe-server || true   # niosv-download leaves its debug server running
  # < /dev/null: timeout moves the command out of the terminal's foreground, and a
  # background program that touches the terminal is frozen by it.
  timeout 3 juart-terminal -c 1 -d 1 -i 0 < /dev/null > /dev/null 2>&1 || true
  niosv-download -g -c 1 < /dev/null
  pkill -u "$USER" -f ash-probe-server || true
  juart-terminal -c 1 -d 1 -i 0
}
case "${1:-all}" in
  all)  hw; sw; run ;;
  hw)   hw ;;
  sw)   sw ;;
  run)  run ;;
  dot4) dot4=1 hw; bsp ;;
  *)    echo "usage: $0 [all|hw|sw|run|dot4]"; exit 1 ;;
esac
