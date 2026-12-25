# Walkthrough 1 — Your first Agilex 3 designs

This walkthrough takes you from an empty Linux machine to two designs running on the board:

1. **Blinky**: one LED blinking once a second.
2. **Switch counter**: four LEDs counting in binary, steered by the switches and buttons.

Everything happens in a terminal, so it works over SSH. A Quartus project is a handful of text files, and three commands build it and load it. To skip the typing, go to [Using this repo](#using-this-repo).

Every block of output is real, captured on 2026-12-21. Long outputs are trimmed where marked with `…`.

## What you need

- A **Terasic Atum A3 Nano** (Terasic P0803, about $175 from Mouser or DigiKey) and a USB-C cable.
- A Linux PC with about **50 GB of free disk**. These steps were tested on native Linux only. For Windows, see [On WSL](#on-wsl-untested).
- A free **MyAltera account**, which you need to download the tools.

---

## Step 1 — Install Quartus Prime Pro

The series uses **Quartus Prime Pro 26.3** throughout.

**Download the installer.** This is the one step that needs a browser. On altera.com, open the Download Center and get the Quartus Prime Pro 26.3 **online installer** for Linux (about 80 MB). The first download asks you to sign in, fill in a profile form, and accept a disclaimer. If you're working over SSH, copy the file across with `scp`.

**Create the install folder** and make yourself its owner:

```bash
sudo mkdir -p /opt/altera_pro
sudo chown $USER /opt/altera_pro
```

**Run the installer** from the folder you downloaded it to:

```bash
chmod +x qinst-linux-26.3-114.run
./qinst-linux-26.3-114.run --nox11 -- --cli --accept-eula \
  --download-dir ~/quartus-dl --delete-downloads \
  --install-dir /opt/altera_pro/26.3 \
  --components quartus,riscfree,agilex3
```

`--accept-eula` accepts Altera's license agreement, so read it first. The components are Quartus itself, support for Agilex 3 only, and RiscFree, which Part 2 uses. Expect a 15.5 GB download and 34 GB on disk.

**There's no license file to set up.** Agilex 3 compiles without one.

**Put the tools on your `PATH`.** Add this line to `~/.bashrc` to make it permanent:

```bash
source /opt/altera_pro/26.3/qinit.sh
```

**Allow access to the programmer without root.** From the root of this repo:

```bash
sudo cp tools/60-altera-usb-blaster.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
```

---

## Step 2 — Connect the board

Plug in the USB-C cable. It carries power, the built-in programmer (USB-Blaster III), and a serial port that Part 2 uses. Then check that Quartus sees the board:

```bash
jtagconfig
```

```
1) Atum A3 Nano [1-11.2-iface0]
  436DB0DD   A3CY135BB18A(.|R0)/..
```

The first line is the programmer and the second is the FPGA. The numbers in brackets depend on your USB port.

### On WSL (untested)

These steps should also work in WSL2 on Windows, but we haven't tried it. Installing and compiling should be the same. The difference is USB: WSL can't see the board until you pass it through with [usbipd-win](https://learn.microsoft.com/windows/wsl/connect-usb).

With `usbipd-win` installed, open PowerShell as administrator, find the board (USB ID `09fb:6022`), and share it. You only do this once:

```powershell
usbipd list
usbipd bind --busid <BUSID>
```

Then, with a WSL terminal open, attach it. Do this again whenever you replug the board:

```powershell
usbipd attach --wsl --busid <BUSID>
```

Now run `jtagconfig` in WSL. The udev rule from step 1 needs systemd turned on in WSL. Keep your projects in WSL's own filesystem, not under `/mnt/c`, which is much slower.

---

## Step 3 — Design 1: blinky

The project has four parts:

| File | What it holds |
|---|---|
| `blinky.v` | the design, in Verilog |
| `blinky.qsf` | the chip, the pins, and the list of source files |
| `blinky.sdc` | the timing constraint: how fast the clock runs |
| `ip/reset_release.ip` | a small Altera block that Agilex 3 designs need |

Start with an empty folder:

```bash
mkdir blinky && cd blinky
```

### The design: `blinky.v`

```verilog
module blinky (
    input        CLOCK0_50,   // 50 MHz oscillator on the board
    output [3:0] LED          // four user LEDs, active-low (0 = on)
);
    // Stays 1 until the FPGA has finished configuring.
    wire ninit_done;
    reset_release u_reset_release (.ninit_done(ninit_done));

    reg [24:0] count = 0;     // 25 bits is enough to count to 25 million
    reg        led   = 0;

    always @(posedge CLOCK0_50) begin
        if (ninit_done) begin
            count <= 0;
            led   <= 0;
        end else if (count == 25_000_000 - 1) begin
            count <= 0;
            led   <= ~led;    // half a second has passed: toggle
        end else begin
            count <= count + 1;
        end
    end

    assign LED = {3'b111, ~led};   // LED[3:1] stay off
endmodule
```

- **The clock** ticks 50 million times a second. The counter counts 25 million ticks, which is half a second, then flips the LED.
- **This is hardware, not a program.** No loop is running. Quartus builds the counter out of the chip's logic, and it updates on every clock edge.
- **The LEDs are active-low.** Driving a pin to 0 lights its LED, which is why the last line inverts `led`.

### The constraints: `blinky.qsf` and `blinky.sdc`

`blinky.qsf` says which chip you have and which physical pin each signal uses. The pin numbers and configuration settings come from Terasic's reference project, `golden_top`, in the [Atum-A3-Nano repo](https://github.com/terasic/Atum-A3-Nano).

```tcl
# Chip and top-level module
set_global_assignment -name FAMILY "Agilex 3"
set_global_assignment -name DEVICE A3CZ135BB18AE7S
set_global_assignment -name TOP_LEVEL_ENTITY blinky
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files

# Source files
set_global_assignment -name VERILOG_FILE blinky.v
set_global_assignment -name SDC_FILE blinky.sdc
set_global_assignment -name IP_FILE ip/reset_release.ip

# How this board configures the FPGA
set_global_assignment -name USE_CONF_DONE SDM_IO16
set_global_assignment -name USE_INIT_DONE SDM_IO13
set_global_assignment -name STRATIXV_CONFIGURATION_SCHEME "ACTIVE SERIAL X4"
set_global_assignment -name ACTIVE_SERIAL_CLOCK AS_FREQ_100MHZ
set_global_assignment -name DEVICE_INITIALIZATION_CLOCK OSC_CLK_1_125MHZ

# Pins
set_location_assignment PIN_K43 -to CLOCK0_50
set_location_assignment PIN_AG2 -to LED[0]
set_location_assignment PIN_AM6 -to LED[1]
set_location_assignment PIN_AF1 -to LED[2]
set_location_assignment PIN_AF2 -to LED[3]
set_instance_assignment -name IO_STANDARD "1.2-V" -to CLOCK0_50
set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to LED[*]
```

`blinky.sdc` tells Quartus the clock period, 20 ns for 50 MHz, so it can check that the design is fast enough. The last line says that nobody cares about the LEDs' timing to the nanosecond.

```tcl
create_clock -name CLOCK0_50 -period 20.000 [get_ports CLOCK0_50]
derive_clock_uncertainty
set_false_path -to [get_ports {LED[*]}]
```

### The Reset Release IP

An Agilex 3 design has to wait until the whole chip has finished configuring. This Altera block provides the signal for that, `ninit_done`. It's 1 while the chip is still starting up and 0 once everything is ready, so `blinky.v` uses it as its reset. Without the block, Quartus raises **critical warning 20759**.

**Why does the chip need this?** Older FPGAs load a design as one long stream through a single controller, then start everything together. That's simple, but it gets slow as chips grow. Agilex splits the chip into sectors, and each one has its own small controller. They load in parallel, which is faster, but they don't all finish at exactly the same moment. If your design started right away, one part of it could be running while another was still asleep, and a counter could start from a garbage value.

This is how the chip is designed to work, not a bug. `ninit_done` tells you when the last sector is ready.

```bash
ip-deploy --component-name=altera_s10_user_rst_clkgate \
  --output-name=reset_release --output-directory=ip \
  --family="Agilex 3" --part=A3CZ135BB18AE7S
```

```
…
2026.12.21.10:38:45 Info: Deploying reset_release to …/blinky/ip/reset_release.ip
```

### Compile

```bash
quartus_sh --flow compile blinky
```

```
…
Info (21793): Quartus Prime Full Compilation was successful. 0 errors, 5 warnings
…
```

This takes a minute or two and runs these stages:

- **Synthesis** turns the Verilog into logic gates and flip-flops.
- **The Fitter** decides where on the chip each one goes and wires them together.
- **Timing analysis** checks the result against the 50 MHz clock.
- **The Assembler** writes `output_files/blinky.sof`, the file you load into the FPGA.

Look at how much of the chip it used, and whether it met timing:

```bash
grep -E "ALMs|pins" output_files/blinky.fit.summary
grep Slack output_files/blinky.sta.summary
```

```
Logic utilization (in ALMs) : 19 / 45,800 ( < 1 % )
Total pins : 5 / 208 ( 2 % )
Slack : 17.680
Slack : 0.143
Slack : 9.473
```

Blinky takes about 19 of the chip's 45,800 logic blocks (ALMs). Positive slack on every line means the design is fast enough.

### Program the board

```bash
quartus_pgm -c "Atum A3 Nano" -m jtag -o "p;output_files/blinky.sof"
```

**LED0 blinks once a second.** The design lasts until you unplug the board, which then goes back to Terasic's factory demo.

---

## Step 4 — Design 2: switch counter

Same recipe, new folder:

1. Make a folder named `switch_counter` and copy in [switch_counter.v](../part1/02_switch_counter/switch_counter.v).
2. Copy `blinky.qsf` to `switch_counter.qsf` and `blinky.sdc` to `switch_counter.sdc`. In the `.qsf`, change `blinky` to `switch_counter` on the `TOP_LEVEL_ENTITY`, `VERILOG_FILE` and `SDC_FILE` lines.
3. Add the buttons and switches to `switch_counter.qsf`:

   ```tcl
   set_location_assignment PIN_E2  -to KEY[0]
   set_location_assignment PIN_K3  -to KEY[1]
   set_location_assignment PIN_A19 -to SW[0]
   set_location_assignment PIN_B24 -to SW[1]
   set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to KEY[*]
   set_instance_assignment -name IO_STANDARD "1.2-V" -to SW[*]
   ```

4. Add one line to `switch_counter.sdc`, because people don't press buttons in step with the clock:

   ```tcl
   set_false_path -from [get_ports {KEY[*] SW[*]}]
   ```

5. Run the same `ip-deploy` command, then compile and program with `switch_counter` in place of `blinky`. The programmer ends with:

   ```
   Info (18942): Configuring device index 1
   Info (18943): Configuration succeeded at device index 1
   Info (209011): Successfully performed operation(s)
   Info: Quartus Prime Programmer was successful. 0 errors, 0 warnings
   ```

How the design works:

- **The tick generator** produces a pulse 2 or 8 times a second. SW1 picks which.
- **The counter** is 4 bits wide, so it counts 0 to 15 and wraps around. SW0 sets the direction.
- **The synchronizer** passes each switch and button through two flip-flops before the logic uses it, because they can change at any moment.

Try it:

| Do this | You should see |
|---|---|
| Nothing (both switches at 0) | the LEDs count up in binary, two steps a second |
| SW1 to 1 | eight steps a second |
| SW0 to 1 | it counts down, and wraps from 0 to 15 |
| Hold KEY1 | the count freezes |
| Hold KEY0 | the count stays at 0 |

Every LED has its own logic, all running at the same time. Nothing takes turns the way it would on a microcontroller.

### Optional: simulate it first

With Verilator 5 installed, this testbench checks the counter without Quartus or the board, and prints `PASS`. From the root of this repo:

```bash
part1/02_switch_counter/sim/run.sh
```

---

## Using this repo

Both projects are ready to build. From the root of this repo, each command compiles a design and loads it:

```bash
tools/build.sh part1/01_blinky program
```

```bash
tools/build.sh part1/02_switch_counter program
```

## Troubleshooting

| Problem | Fix |
|---|---|
| `jtagconfig` says "No JTAG hardware available" | Install the udev rule from step 1, then unplug the board and plug it back in. |
| `jtagconfig` says "JTAG chain broken" | Unplug the board and plug it back in. |
| Critical warning 20759 | The Reset Release IP is missing. Run the `ip-deploy` command and check the `IP_FILE` line in the `.qsf`. |
| The LEDs do the opposite of what you expect | They're active-low: 0 turns an LED on. |
| Your design is gone after a power cycle | Expected. Loading over JTAG lasts until power-off. |

## Next: Part 2

[Walkthrough 2](02-nios-v.md) builds a RISC-V processor (Nios V) inside this same FPGA and runs C on it. Or jump to [walkthrough 4](04-llm-in-logic.md), a language model built from logic alone.
