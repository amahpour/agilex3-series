# Agilex 3 FPGA series

Code for the three-part Agilex 3 series (OC-100) on the **Terasic Atum A3 Nano**
(Altera Agilex 3 `A3CZ135BB18AE7S`). Each part builds on the previous one.

| Part | Ticket | Folder | Status |
|---|---|---|---|
| 1. Getting started: blinky, switch counter | OC-101 | [part1/](part1/) | designs done, verified on board |
| 2. A RISC-V (Nios V) CPU inside the FPGA | OC-102 | — | not started |
| 3. Zephyr on the Nios V | OC-103 | — | not started |

## Tools

- **Quartus Prime Pro 26.3.0 build 114** (the series stays on this version), no-cost license for Agilex 3.
  Installed at `/opt/altera_pro/26.3` with components `quartus,riscfree,agilex3`.
  `source /opt/altera_pro/26.3/qinit.sh` puts it on `PATH` (already in `~/.bashrc`).
- Linux USB access to the on-board USB-Blaster III: install [tools/60-altera-usb-blaster.rules](tools/60-altera-usb-blaster.rules)
  into `/etc/udev/rules.d/`. The same USB-C cable also gives a serial port (`/dev/ttyUSB0`, FTDI); your user needs the `dialout` group.
- Verilator 5 for the switch counter's testbench (optional).

## Build and program

    tools/build.sh part1/01_blinky program
    tools/build.sh part1/02_switch_counter program
    part1/02_switch_counter/sim/run.sh          # simulation, no Quartus needed

Programming over JTAG is volatile: the board goes back to Terasic's factory demo at power-off.
