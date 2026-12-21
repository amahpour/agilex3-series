# Agilex 3 on the Atum A3 Nano

A hands-on guide to Altera's Agilex 3 FPGA on the Terasic Atum A3 Nano, from an
empty Linux machine to your own hardware running on the board.

Everything happens in a terminal: the projects are text files, and a few
commands build and load them. It works over SSH, and it's easy for a coding
agent to drive.

**[Start with walkthrough 1 →](walkthroughs/01-first-designs.md)**

## What's here

| Path | What it is |
|---|---|
| [`walkthroughs/`](walkthroughs/README.md) | Step-by-step tutorials with captured output |
| [`part1/01_blinky/`](part1/01_blinky/) | One LED blinking once a second |
| [`part1/02_switch_counter/`](part1/02_switch_counter/) | A 4-bit counter steered by the switches and buttons, with a simulation testbench |
| [`tools/build.sh`](tools/build.sh) | One command to compile a design and load it onto the board |
| [`tools/60-altera-usb-blaster.rules`](tools/60-altera-usb-blaster.rules) | udev rule, so the programmer works without root |

Two more parts are planned: a RISC-V processor (Nios V) inside the FPGA, then
Zephyr running on it.

## Tested with

| | Version |
|---|---|
| Board | Terasic Atum A3 Nano (P0803), Agilex 3 `A3CZ135BB18AE7S` |
| Quartus | Prime Pro 26.3.0 build 114, no license file needed |
| Simulator | Verilator 5.032 (optional) |
| Host | Linux |

## Build and program

From the root of this repo:

```bash
tools/build.sh part1/01_blinky program
```

```bash
tools/build.sh part1/02_switch_counter program
```

## Things that will catch you out

- **The LEDs are active-low.** Driving a pin to 0 turns its LED on.
- **Agilex 3 designs need the Reset Release IP.** Without it, Quartus raises
  critical warning 20759.
- **Downloading Quartus needs a MyAltera account** and a one-time profile form.
  The download is 15.5 GB, and the install takes 34 GB.
- **Loading over JTAG lasts until power-off.** After that the board goes back to
  Terasic's factory demo.

The walkthrough covers each of these where you'll hit it.

## License

[MIT](LICENSE.md). Quartus, the Altera IP and Terasic's reference designs are
under their own licenses.
