#!/bin/bash
# run_elf.sh <elf> [timeout_s]: load a program onto the Nios V and print its console
# output until it reports "achieved tok/s" (or the timeout runs out).
#
# The console is attached before the program starts, because the HAL's JTAG UART
# driver throws output away while no host is reading. And after the FPGA is
# programmed, the previous program, still in SDRAM, boots and prints for a moment;
# that output is skipped.
elf=$1; to=${2:-300}
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1
log=$(mktemp)
t0=$(date +%s)
# reset the CPU, load the program, and leave it halted
timeout 600 niosv-download -r "$elf" -c 1 < /dev/null > "$log.dl" 2>&1 || { tail -5 "$log.dl"; exit 1; }
echo "[download took $(( $(date +%s) - t0 )) s]"
pkill -u "$USER" -f ash-probe-server   # niosv-download leaves its debug server running
timeout "$to" juart-terminal -c 1 -d 1 -i 0 < /dev/null > "$log" 2>&1 &
jt=$!
for i in $(seq 40); do grep -q "Ctrl-C to terminate" "$log" && break; sleep 0.5; done
sleep 1                                # let it drain what the previous program printed
skip=$(stat -c %s "$log")
new() { tail -c +$((skip + 1)) "$log"; }
timeout 60 niosv-download -g -c 1 < /dev/null > "$log.go" 2>&1 || { tail -5 "$log.go"; kill $jt; exit 1; }
pkill -u "$USER" -f ash-probe-server
for i in $(seq "$to"); do sleep 1; new | grep -q "achieved tok/s" && break; kill -0 $jt 2>/dev/null || break; done
sleep 1; kill $jt 2>/dev/null; wait $jt 2>/dev/null
new | grep -av "^juart-terminal"
rm -f "$log" "$log.dl" "$log.go"
