# Part 1 walkthrough: your first Agilex 3 designs

This walkthrough follows Part 1 of the series step by step, from an empty computer to two designs running on the board:

1. **Blinky**: one LED blinking once a second.
2. **Switch counter**: four LEDs counting in binary, steered by the switches and buttons.

You can build both from scratch with the steps below, or skip straight to [Using this repo](#using-this-repo).

## What you need

- A **Terasic Atum A3 Nano** (Terasic P0803, about $175 from Mouser or DigiKey), and a USB-C cable.
- A Windows or Linux PC with about **50 GB of free disk** and 16 GB of RAM.
- A free **MyAltera account**, which you need to download the tools.

The board's chip is an Altera Agilex 3, part number `A3CZ135BB18AE7S`. You'll type that part number into Quartus.

## 1. Install Quartus Prime Pro

The series uses **Quartus Prime Pro 26.3** throughout. Use that exact version so your screens match the video.

1. Go to altera.com, open the **Download Center**, and choose **Quartus Prime Pro Edition 26.3** for your OS.
2. Sign in. The first time you download, Altera asks you to fill in a profile form (address, industry, and so on). After that comes an "Accept" page. Both are one-time steps.
3. Download the **online installer** (about 80 MB). It downloads only the parts you choose.
4. Run it and pick these components:
   - **Quartus Prime Pro Edition**
   - Devices: **Agilex 3** only. Every other family adds gigabytes you don't need.
   - **RiscFree IDE**. You don't need it for Part 1, but Part 2 uses it.

   With only those parts you download about 15 GB, and the install takes about 34 GB on disk.
5. **There's no license step.** Agilex 3 is free to use in Quartus Pro, so you won't need a license file.

**Linux only.** Two more steps:

- Let your user reach the programmer without root. Copy the udev rule from this repo, then reload the rules:

  ```bash
  sudo cp tools/60-altera-usb-blaster.rules /etc/udev/rules.d/
  sudo udevadm control --reload-rules && sudo udevadm trigger
  ```

- Put Quartus on your `PATH`. This assumes the install path `/opt/altera_pro/26.3`; change it if you installed elsewhere.

  ```bash
  source /opt/altera_pro/26.3/qinit.sh
  ```

**Windows.** The installer includes the USB-Blaster III driver. Let it install the driver when asked.

## 2. Connect the board

Plug the USB-C cable into the board's USB port. That one cable powers the board and carries two connections:

- the built-in programmer, called USB-Blaster III;
- a serial port. Part 2 uses it.

When the board powers up it runs Terasic's factory demo.

Now check that Quartus can see the board. Open Quartus, go to **Tools → Programmer**, and click **Hardware Setup**. **Atum A3 Nano** should be in the list.

You can also check from a terminal:

```bash
jtagconfig
```

The output should look like this:

```
1) Atum A3 Nano [...]
  436DB0DD   A3CY135BB18A(.|R0)/..
```

If nothing shows up, see [Troubleshooting](#troubleshooting).

## 3. Design 1: blinky

### Create the project

1. **File → New Project Wizard.** Pick an empty folder, and name the project and its top-level entity `blinky`.
2. Choose **Empty project**. Skip the "Add Files" page for now.
3. On the device page, set **Family** to **Agilex 3**, then select the device **A3CZ135BB18AE7S**. Typing `A3CZ135` in the name filter finds it quickly.
4. Finish the wizard.

### Write the Verilog

Create **File → New → Verilog HDL File**, paste in [01_blinky/blinky.v](01_blinky/blinky.v), and save it as `blinky.v`.

What the code does:

- **The clock.** The board has a 50 MHz oscillator, so `CLOCK0_50` ticks 50 million times a second.
- **The counter.** A 25-bit counter counts 25 million ticks, which takes half a second. Then it resets, and the `led` flip-flop toggles. On for half a second and off for half a second gives one blink per second.
- **This is hardware, not a program.** No loop is running. Quartus builds the counter and the compare logic out of the chip's logic cells, and they run on every clock edge.
- **The LEDs are active-low.** An LED lights when its pin is driven to **0**. That's why the last line inverts the signal (`~led`) and drives the other three LEDs to `1` (off).

### Add the Reset Release IP

Agilex 3 designs must wait until the chip has finished configuring before they start running. Altera provides a small IP block for this. Without it, Quartus gives **critical warning 20759**.

1. **Tools → IP Catalog**, then search for **Reset Release**.
2. Double-click it. Name the instance `reset_release` and save it in an `ip/` folder.
3. Keep the default settings and click **Generate HDL**.

`blinky.v` already instantiates it:

```verilog
wire ninit_done;
reset_release u_reset_release (.ninit_done(ninit_done));
```

`ninit_done` stays **1** while the chip is still starting up. The design uses it as its reset: while it's 1, the counter and the LED are held at zero.

### Assign pins

Quartus needs to know which physical pin each signal uses. The pin numbers come from Terasic's reference project (`golden_top` in the [Atum-A3-Nano repo](https://github.com/terasic/Atum-A3-Nano)).

Open **Assignments → Pin Planner** and fill in this table:

| Node | Location | I/O standard |
|---|---|---|
| CLOCK0_50 | PIN_K43 | 1.2-V |
| LED[0] | PIN_AG2 | 3.3-V LVCMOS |
| LED[1] | PIN_AM6 | 3.3-V LVCMOS |
| LED[2] | PIN_AF1 | 3.3-V LVCMOS |
| LED[3] | PIN_AF2 | 3.3-V LVCMOS |

You can paste these lines into `blinky.qsf` instead. It's the same information:

```tcl
set_location_assignment PIN_K43 -to CLOCK0_50
set_instance_assignment -name IO_STANDARD "1.2-V" -to CLOCK0_50
set_location_assignment PIN_AG2 -to LED[0]
set_location_assignment PIN_AM6 -to LED[1]
set_location_assignment PIN_AF1 -to LED[2]
set_location_assignment PIN_AF2 -to LED[3]
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to LED[*]
```

The board also needs a few configuration settings. They tell the chip how it boots from its flash memory. Copy them from [01_blinky/blinky.qsf](01_blinky/blinky.qsf), the lines `USE_CONF_DONE` through `DEVICE_INITIALIZATION_CLOCK`.

### Tell Quartus the clock speed

Create a file named `blinky.sdc` with this content:

```tcl
create_clock -name CLOCK0_50 -period 20.000 [get_ports CLOCK0_50]
derive_clock_uncertainty
set_false_path -to [get_ports {LED[*]}]
```

The period is 20 ns because the clock runs at 50 MHz. Quartus uses this to check that the design is fast enough. Add the file to the project with **Project → Add/Remove Files in Project**.

### Compile

Run **Processing → Start Compilation**. It takes a minute or two. Compilation runs in stages:

- **Synthesis** turns the Verilog into logic gates and flip-flops.
- **Fitter (place and route)** decides where on the chip each one goes, and wires them together.
- **Timing analysis** checks the design against the 50 MHz clock.
- **Assembler** writes `output_files/blinky.sof`, the file you load into the FPGA.

When it finishes, the Compilation Report shows that the design uses 19 logic blocks (ALMs) out of 45,800, under 1% of the chip.

### Program the board

1. **Tools → Programmer.** Check that Hardware Setup shows **Atum A3 Nano**.
2. If the device list is empty, click **Auto Detect**.
3. Add `output_files/blinky.sof`. Make sure **Program/Configure** is checked, then click **Start**.

**LED0 blinks once a second.**

Programming this way loads the design into the FPGA's memory only. Unplug the board and it goes back to the factory demo.

## 4. Design 2: switch counter

Make a second project the same way you made the first, this time named `switch_counter`. Use [02_switch_counter/switch_counter.v](02_switch_counter/switch_counter.v) as the Verilog file. Add a Reset Release IP, the same SDC file, and the pins above, plus these four:

| Node | Location | I/O standard | Note |
|---|---|---|---|
| KEY[0] | PIN_E2 | 3.3-V LVCMOS | push button, reads 0 when pressed |
| KEY[1] | PIN_K3 | 3.3-V LVCMOS | push button, reads 0 when pressed |
| SW[0] | PIN_A19 | 1.2-V | slide switch |
| SW[1] | PIN_B24 | 1.2-V | slide switch |

How the design works:

- **The tick generator** produces a one-clock pulse either 2 or 8 times a second. SW1 picks which.
- **The counter** is 4 bits wide, so it counts 0 to 15. It goes up on each tick, or down if SW0 is on, and wraps around at either end.
- **The buttons.** KEY0 resets the count to 0. KEY1 pauses it while held.
- **The synchronizer.** The switches and buttons change whenever a person moves them, not in step with the clock. Each input passes through two flip-flops before the logic uses it, which keeps the counter from seeing a half-changed value. This "two-flip-flop synchronizer" is standard practice for any outside input.

Compile and program as before, then try these:

| Do this | You should see |
|---|---|
| Nothing | LEDs count up in binary, two steps a second |
| SW1 on | Counting speeds up to eight steps a second |
| SW0 on | It counts down, and wraps from 0 to 15 |
| Hold KEY1 | The count freezes |
| Press KEY0 | The count goes back to 0 |

Every LED is driven by its own logic, all running at the same time. Nothing takes turns the way it would on a microcontroller.

### Optional: simulate it first

[02_switch_counter/sim/](02_switch_counter/sim/) has a testbench that runs in Verilator. It doesn't need Quartus or the board. Run it with:

```bash
part1/02_switch_counter/sim/run.sh
```

The testbench checks reset, both speeds, counting down, pause, and wrap-around, then prints `PASS`.

## Using this repo

Both projects are ready to build. On Linux, run these from the repo root; each compiles the design and then programs the board:

```bash
tools/build.sh part1/01_blinky program
```

```bash
tools/build.sh part1/02_switch_counter program
```

On Windows, open the `.qpf` file in Quartus, then compile and program as described above.

## Troubleshooting

| Problem | Fix |
|---|---|
| `jtagconfig` shows "No JTAG hardware available" (Linux) | Install the udev rule from step 1, then unplug and replug the board. |
| `jtagconfig` lists the board with an error, or the cable seems to be in use | Close any other open Programmer windows, or run `killall jtagd` and try again. |
| Critical warning 20759 when compiling | You haven't added the Reset Release IP. See [Add the Reset Release IP](#add-the-reset-release-ip). |
| The LEDs do the opposite of what you expect | They're active-low. Drive a pin to 0 to turn its LED on. |
| The board does nothing after a power cycle | That's expected. Programming over JTAG only lasts until power-off. |
| The device isn't in the New Project Wizard | Agilex 3 support wasn't installed. Rerun the installer and add the Agilex 3 device files. |

## Next: Part 2

Part 2 builds a RISC-V processor (Nios V) inside this same FPGA and has it print over the board's serial port.
