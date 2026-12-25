# Walkthrough 2 — A RISC-V processor inside the FPGA

This walkthrough builds a computer inside the FPGA: a Nios V RISC-V processor
with 256 KB of on-chip RAM, the board's 64 MB SDRAM, a console over the USB
cable, and the LEDs, switches and buttons. Then it runs C on it: first "Hello",
then Part 1's switch counter, rewritten in software.

Everything happens in a terminal. The processor system is a Tcl script, so
there's no GUI to click through and nothing to license.

Every block of output is real, captured on 2026-12-24. Long outputs are trimmed
where marked with `…`.

## What you need

- Everything from [walkthrough 1](01-first-designs.md): the board, Quartus
  Prime Pro 26.3, and the udev rule.
- Nothing else. The RISC-V compiler, CMake and the Nios V tools come with
  Quartus.

To build everything in one go, from the root of this repo:

```bash
part2/build.sh
```

The steps below do the same thing one command at a time. Run them in `part2/`,
after setting up the tools:

```bash
cd part2
source /opt/altera_pro/26.3/qinit.sh
export PATH=/opt/altera_pro/26.3/riscfree/build_tools/cmake/bin:/opt/altera_pro/26.3/riscfree/toolchain/riscv32-unknown-elf/bin:$PATH
export QUARTUS_ROOTDIR=/opt/altera_pro/26.3/quartus
```

---

## Step 1 — Describe the system

A processor system in Platform Designer is a set of blocks and the connections
between them. Here it's written as a script, [`niosv_sys.tcl`](../part2/niosv_sys.tcl).
The processor:

```tcl
add_instance cpu intel_niosv_g
set_instance_parameter_value cpu enableFPU true
set_instance_parameter_value cpu enableMulDiv true
set_instance_parameter_value cpu instCacheSize 16384
set_instance_parameter_value cpu dataCacheSize 16384
```

Each peripheral gets an address on the processor's bus:

```tcl
both  ram.s1                    0x04000000
both  sdram.axi4_slave          0x08000000
data  jtag_uart.avalon_jtag_slave 0x040900e0
data  led.s1                    0x04090100
data  sw.s1                     0x04090110
data  key.s1                    0x04090120
```

`both` connects a block to the instruction and data buses, so code can run from
it; `data` connects it to the data bus only.

**Nios V/g, not /m:** the smaller Nios V/m would run this walkthrough's
program. The /g has caches and a floating-point unit, which the
[language model](../part2/sw/llm/) needs.

**The SDRAM controller** isn't one of Quartus's own blocks. It comes from
Altera's Nios V example for this board, and it's GPL licensed, so it lives in
its own folder, [`part2/sdram_axi/`](../part2/sdram_axi/NOTICE.md).

## Step 2 — Generate it

`qsys-script` runs the script and saves the system; `qsys-generate` writes its
Verilog:

```bash
qsys-script --script=niosv_sys.tcl --quartus-project=top.qpf --search-path='sdram_axi/,ci_dot4/,$'
qsys-generate niosv_sys.qsys --synthesis=VERILOG --quartus-project=top.qpf --search-path='sdram_axi/,ci_dot4/,$'
```

The last line of `qsys-generate`:

```
2026.12.24.22:21:19 Info: Generation of …/part2/niosv_sys.qsys (niosv_sys) took 4608 ms
```

`qsys-script` also lists the system's IP files in `top.qsf`. Those lines are
already in the repo's copy. To run the script a second time, delete
`niosv_sys.qsys` and `ip/niosv_sys/` first: on an existing system it adds a
second copy of every block instead of replacing them. `build.sh` does this for
you.

## Step 3 — The top level

[`top.v`](../part2/top.v) connects the system to the board:

- **Reset Release**, as in Part 1, holds everything in reset until the chip is
  fully configured.
- **A PLL** turns the board's 50 MHz into 100 MHz for the processor and 75 MHz
  for the SDRAM, plus a phase-shifted copy for the SDRAM chip's clock pin.
  [`ip/make_ip.sh`](../part2/ip/make_ip.sh) shows how it was made.
- **The LEDs and buttons are inverted** here, so the software sees 1 for a lit
  LED and 1 for a pressed button.

The pins come from Terasic's reference design for the board.

## Step 4 — Compile

```bash
quartus_sh --flow compile top
```

It takes about 4 minutes and ends with:

```
Info (24095): Timing requirements were met
…
Info (21793): Quartus Prime Full Compilation was successful. 0 errors, 91 warnings
```

The warnings all come from inside Altera's IP, and none of them is critical.
The whole computer uses 15% of the chip:

```
Logic utilization (in ALMs) : 6,831 / 45,800 ( 15 % )
Total RAM Blocks : 165 / 353 ( 47 % )
Total DSP Blocks : 5 / 184 ( 3 % )
```

## Step 5 — The board support package

The C program needs startup code, a linker script, drivers and a `printf` that
writes to the USB console. `niosv-bsp` generates them from the system:

```bash
niosv-bsp -c --quartus-project=top.qpf --qsys=niosv_sys.qsys --type=hal \
  --search-path='sdram_axi/,ci_dot4/,$' --script=sw/bsp_settings.tcl sw/bsp/settings.bsp
```

```
2026.12.24.22:25:53 Info: Tcl message: "STDIO character device is jtag_uart"
2026.12.24.22:25:53 Info: Tcl message: "System timer device is cpu"
2026.12.24.22:25:53 Info: Tcl message: "Default linker sections mapped to sdram"
…
```

[`sw/bsp_settings.tcl`](../part2/sw/bsp_settings.tcl) puts the program, its
data, the heap and the stack in SDRAM. They have to share one memory: with the
heap in SDRAM and the stack in on-chip RAM, `malloc` fails.

## Step 6 — The program

[`sw/hello/main.c`](../part2/sw/hello/main.c) prints a greeting, then runs the
switch counter. The peripherals are plain memory reads and writes:

```c
unsigned sw  = IORD_ALTERA_AVALON_PIO_DATA(SW_BASE)  & 3;
unsigned key = IORD_ALTERA_AVALON_PIO_DATA(KEY_BASE) & 3;
…
IOWR_ALTERA_AVALON_PIO_DATA(LED_BASE, count & 0xf);
usleep((sw & 2) ? 125000 : 500000);
```

`SW_BASE` and the other names come from `system.h`, which the BSP generated
from the system. Build it:

```bash
cmake -S sw/hello -B sw/hello/build -DCMAKE_BUILD_TYPE=Release
make -C sw/hello/build
```

```
[ 95%] Linking C executable hello.elf
[ 95%] Built target hello.elf
…
 * 65428.75 KB - Free for stack + heap.
```

## Step 7 — Run it

Load the FPGA, then the program, then open the console:

```bash
quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;output_files/top.sof"
niosv-download -r sw/hello/build/hello.elf -c 1 < /dev/null
pkill -u $USER -f ash-probe-server
timeout 3 juart-terminal -c 1 -d 1 -i 0 < /dev/null > /dev/null
niosv-download -g -c 1 < /dev/null
pkill -u $USER -f ash-probe-server
juart-terminal -c 1 -d 1 -i 0
```

Why so many steps:

- Programming the FPGA doesn't clear the SDRAM, so whatever program ran last
  starts up for a moment and prints into the console's buffer.
- `niosv-download -r` loads the new program but leaves the processor stopped.
- The 3-second `juart-terminal` empties the buffer of the old program's text.
- `niosv-download -g` starts the new program.
- `niosv-download` leaves a debug server running that holds the USB cable, so
  `pkill` stops it before each `juart-terminal`.
- `< /dev/null` keeps `niosv-download` and the first `juart-terminal` from
  reading the terminal. Without it, they swallow the lines you paste after them.

`./build.sh run` does all of this in one command.

```
juart-terminal: connected to hardware target using JTAG UART on cable
juart-terminal: "Atum A3 Nano [1-11.2-iface0]", device 1, instance 0
juart-terminal: (Use the IDE stop button or Ctrl-C to terminate)

Hello from inside the FPGA
Nios V/g at 100 MHz, 256 KB on-chip RAM, 64 MB SDRAM
SW1=0 SW0=0  KEY1=0 KEY0=0
```

Try the switches and buttons. They work as in Part 1, but now software reads
them, and the console prints each change:

| Do this | You should see |
|---|---|
| Nothing (both switches at 0) | the LEDs count up in binary, two steps a second |
| SW1 to 1 | eight steps a second, and `SW1=1 SW0=0  KEY1=0 KEY0=0` on the console |
| SW0 to 1 | it counts down |
| Hold KEY1 | the count freezes |
| Hold KEY0 | the count stays at 0 |

Press Ctrl-C to leave the console. The program keeps running.

## Bonus: a language model on the processor

[`part2/sw/llm/`](../part2/sw/llm/) runs Andrej Karpathy's llama2.c on this
processor, with his TinyStories models. One command builds it and runs it,
from the root of this repo (`cd ..` first if you're still in `part2/`):

```bash
part2/sw/llm/llm.sh float
```

```
[download took 4 s]
Once upon a time, there was a little girl named Lily. She loved to play outside in the park. One day, she saw a big, red ball. She wanted to play with it, but it was too high.
…
achieved tok/s: 10.154103
```

The story is identical to llama2.c's on a PC.

The [README there](../part2/sw/llm/README.md) covers the int8 version, a custom
instruction that speeds it up, and two processor bugs found along the way.
[Walkthrough 4](04-llm-in-logic.md) builds the same model out of pure logic,
about 1,500 times faster.

## Troubleshooting

| Problem | Fix |
|---|---|
| `niosv-bsp` says "Memory device sdram not found" | The SDRAM controller's `_hw.tcl` is missing the line that marks it as memory. Use the copy in `part2/sdram_axi/`. |
| The program prints `malloc failed!` | The heap and the stack are in different memories. Use `sw/bsp_settings.tcl`. |
| `juart-terminal` can't connect | Stop the debug server: `pkill -u $USER -f ash-probe-server`. |
| The console starts with a few words from an earlier program | After the FPGA is programmed, the program still in SDRAM runs for a moment. Load with `niosv-download -r`, empty the console with the 3-second `juart-terminal`, then start with `niosv-download -g`, as in step 7. `part2/build.sh run` does it for you. |
| Platform Designer reports duplicate blocks | `niosv_sys.qsys` was already there when `qsys-script` ran. Delete it and `ip/niosv_sys/`, then run it again. |
| Altera's own Nios V example won't build: `Error (25606): Visual Designer Studio license is not available` | It needs a paid license. This walkthrough's script doesn't. |

## Next: Part 3

Part 3 will run the Zephyr real-time operating system on this processor.
