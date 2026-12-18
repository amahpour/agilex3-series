# OC-101 shoot prep: Getting Started with the Altera Agilex 3 FPGA

Prepared 2026-12-17. Target 12 min, ≤16 min hard cap.

## Gates

| Gate | Status | Evidence |
|---|---|---|
| 1. Board in hand; LEDs, switches/buttons, USB-UART, onboard programmer | **Pass** | Terasic Atum A3 Nano. 4 LEDs, 2 keys, 2 switches. One USB-C gives the USB-Blaster III (JTAG, `09fb:6022`) and a UART (`/dev/ttyUSB0`). UART loopback through the FPGA passed at 115200 baud, using Terasic's UART example. |
| 2. Quartus installs and sees the board, no-cost license | **Pass** | Quartus Prime Pro **26.3.0 build 114**. `jtagconfig` lists `Atum A3 Nano`, device ID `436DB0DD`. Compiled and programmed with no license file set up. |
| 3. Pin assignments known | **Pass** | Taken from Terasic's golden_top; table in [README.md](README.md). Both designs verified on the board. |

## Price (Octopart, 2026-12-17)

| Part | Distributor | Price (qty 1) | Stock |
|---|---|---|---|
| P0803, Atum A3 Nano | Mouser 993-P0803 | $174.37 | 53 |
| P0803, Atum A3 Nano | DigiKey 771-P0803-ND | $181.62 | 115 |
| P0839, Atum A3 Nano (CE compliance) | Mouser 993-P0839 | $183.18 | 10 |

On camera: "about $175". Re-check on shoot day.

## Segment notes

### 02 What's on the board (2:00)
- Chip: Agilex 3 `A3CZ135BB18AE7S`. Quartus reports 45,800 ALMs and 208 user I/O pins for it.
  The blinky uses 19 ALMs (<1%), the counter 31.
- On the board: 4 user LEDs, 2 push buttons, 2 slide switches, four 50 MHz clocks, 64 MB SDRAM, HDMI out, Ethernet,
  microSD, and a USB-C port carrying both the programmer (USB-Blaster III) and a serial port.
- Family line: the DE0-Nano video was a Cyclone IV. Agilex 3 is Altera's newest low-cost family.
- Out of the box it runs Terasic's factory demo (Default_Code). A 10-second look is fine (scope guard).

### 03 Installing Quartus (2:30)
Done once off camera; it works. What a beginner hits, in order:
1. altera.com → Download Center → Quartus Prime Pro 26.3 → Linux or Windows. The **online installer** (`qinst`, 78 MB) is the easy path.
2. **Sign-in, then a one-time profile form** (address, industry, job title) before the first download. Then an "Accept" disclaimer. Keep this on camera: every viewer hits it.
3. Installer choices that matter: **Quartus Prime Pro**, devices **Agilex 3 only**. Optionally **RiscFree** (needed in Part 2). Skip Questa and the other device families.
4. Size: 15.5 GB download, 34 GB installed. Here: ~3 min to download on a fast link, 2 min to install.
5. **No license step**: Agilex 3 compiles without one. Worth saying, since beginners expect a license fight.
6. Linux only: a udev rule so the programmer works without root ([tools/60-altera-usb-blaster.rules](../tools/60-altera-usb-blaster.rules)).
   On Windows the USB-Blaster III driver comes with the installer. That wasn't tested here; check it on the Windows box before the shoot.
7. Board detected: Tools → Programmer → Hardware Setup shows "Atum A3 Nano". Or run `jtagconfig`.

Installer CLI used here, for the record:

    ./qinst-linux-26.3-114.run -- --cli --accept-eula --download-dir ~/Downloads/quartus-26.3-dl \
      --install-dir /opt/altera_pro/26.3 --components quartus,riscfree,agilex3 --delete-downloads

### 04 Your first design (3:30): `01_blinky`
- New project wizard: family **Agilex 3**, device **A3CZ135BB18AE7S**.
  Or open the repo's project and walk through what it contains.
- Walk through [blinky.v](01_blinky/blinky.v) top to bottom: the 50 MHz clock, a counter to 25 million, a flip-flop that toggles.
  "This isn't a loop running. It's a 25-bit counter and a comparator, built out of the chip."
- Two Agilex 3 gotchas worth 15 seconds each:
  - **LEDs are active-low** (write 0 to light one). That's why `~led`.
  - **Reset Release IP.** Without it Quartus raises critical warning 20759. Add it from the IP Catalog
    (Reset Release, `altera_s10_user_rst_clkgate`) and use its `ninit_done` as the reset.
- Pin assignments: Pin Planner, or the `.qsf` lines. Pins come from Terasic's golden_top.
- Compile: about 1.5 min here. Synthesis: "turns the Verilog into gates and flip-flops." Place-and-route: "decides where on the chip each one goes and wires them up."
- Program: Programmer → Start (`.sof`). LED0 blinks.

### 05 Switches and a counter (2:30): `02_switch_counter`
- [switch_counter.v](02_switch_counter/switch_counter.v): a tick generator (2 or 8 per second, chosen by SW1), a 4-bit up/down counter (direction from SW0), KEY0 reset, KEY1 pause.
- One beginner-level idea: the **two-flip-flop synchronizer** on the switches. Keep it to a sentence.
- Demo order: counting up slowly, flip SW1 (fast), flip SW0 (down, wraps past 0 to 15), hold KEY1 (pause), press KEY0 (reset).
- Must say: "Every LED here is its own piece of hardware running in parallel. Nothing is taking turns."
- Optional B-roll: `sim/run.sh` prints PASS for 7 checks. It's off-script, so only use it if there's time.

### 06 Conclusion: tease Part 2
Part 2 is ready on the hardware side: the UART works, and Altera's Nios V examples for this board are in `~/code/agilex3-ed-niosv` (branch `rel/26.3`, matching our Quartus).

## Before the shoot
- [ ] Re-check the price.
- [ ] Decide which OS to show the install on. If it's Windows, run the installer and the driver check there once.
- [ ] Power-cycle the board so it opens on the factory demo.
- [ ] Shot list: switch positions visible in frame, so SW0/SW1 changes read on camera.
