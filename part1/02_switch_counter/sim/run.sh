#!/usr/bin/env bash
# Simulate switch_counter with Verilator (no Quartus needed).
set -euo pipefail
cd "$(dirname "$0")"
verilator --binary --timing -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb \
  tb.sv reset_release_stub.v ../switch_counter.v -o tb >/dev/null
./obj_dir/tb
