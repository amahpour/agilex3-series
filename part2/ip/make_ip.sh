#!/usr/bin/env bash
# Regenerate sys_pll.ip: the same clock plan as Altera's Atum A3 Nano Nios V example,
# written from scratch with ip-deploy.
#   outclk0  100 MHz        CPU clock
#   outclk1   75 MHz, -70°  to the SDRAM chip's clock pin
#   outclk2   75 MHz, 125°  SDRAM controller clock
# (reset_release.ip is the same file as in Part 1.)
set -euo pipefail
cd "$(dirname "$0")"
source /opt/altera_pro/26.3/qinit.sh >/dev/null 2>&1 || true
ip-deploy --component-name=altera_iopll --output-directory=. --output-name=sys_pll \
  --family="Agilex 3" --part=A3CZ135BB18AE7S \
  --component-parameter=gui_reference_clock_frequency=50.0 \
  --component-parameter=gui_operation_mode=direct \
  --component-parameter=gui_use_locked=true \
  --component-parameter=gui_pll_auto_reset=true \
  --component-parameter=gui_number_of_clocks=3 \
  --component-parameter=gui_output_clock_frequency0=100.0 \
  --component-parameter=gui_output_clock_frequency1=75.0 \
  --component-parameter=gui_ps_units1=degrees \
  --component-parameter=gui_phase_shift_deg1=-70.0 \
  --component-parameter=gui_output_clock_frequency2=75.0 \
  --component-parameter=gui_ps_units2=degrees \
  --component-parameter=gui_phase_shift_deg2=125.0
