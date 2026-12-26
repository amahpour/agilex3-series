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
| [`part2/`](part2/) | A Nios V RISC-V processor system with 64 MB of SDRAM, built from a Tcl script, and a C program for it |
| [`part2/sw/llm/`](part2/sw/llm/) | Karpathy's llama2.c running on that processor |
| [`part4/`](part4/) | The same language model built from pure logic, no processor: type a prompt, get a story at about 16,000 tokens a second |
| [`tools/build.sh`](tools/build.sh) | One command to compile a design and load it onto the board |
| [`tools/60-altera-usb-blaster.rules`](tools/60-altera-usb-blaster.rules) | udev rule, so the programmer works without root |

Part 3, Zephyr running on the Nios V, is planned. Part 4 is a bonus: a language
model built entirely from logic.

## Tested with

| | Version |
|---|---|
| Board | Terasic Atum A3 Nano (P0803), Agilex 3 `A3CZ135BB18AE7S` |
| Quartus | Prime Pro 26.3.0 build 114, no license file needed |
| Simulator | Verilator 5.032 (optional) |
| Compilers | The RISC-V toolchain that comes with Quartus (Part 2); `gcc` (Part 4) |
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

[MIT](LICENSE.md), except [`part2/sdram_axi/`](part2/sdram_axi/NOTICE.md): that
SDRAM controller is GPL, from Altera's Nios V example, with Altera's packaging
file under Altera's license. Quartus, the Altera IP and Terasic's reference
designs are under their own licenses. llama2.c and the TinyStories models,
which Part 2 and Part 4 download at build time, are MIT, © Andrej Karpathy.
