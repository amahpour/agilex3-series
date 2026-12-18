# Part 1: Getting started (OC-101)

| Design | What it does | Board I/O |
|---|---|---|
| [01_blinky](01_blinky/blinky.v) | LED0 blinks once a second (clock divider) | `CLOCK0_50`, `LED[3:0]` |
| [02_switch_counter](02_switch_counter/switch_counter.v) | 4-bit counter on the LEDs | + `SW[1:0]`, `KEY[1:0]` |

Switch counter controls: **SW0** direction (0 up, 1 down), **SW1** speed (0 = 2 steps/s, 1 = 8 steps/s),
hold **KEY0** to reset, hold **KEY1** to pause.

## Pins (from Terasic's golden_top)

| Signal | Pin | I/O standard | Note |
|---|---|---|---|
| CLOCK0_50 | K43 | 1.2-V | 50 MHz |
| LED[0..3] | AG2, AM6, AF1, AF2 | 3.3-V LVCMOS | active-low |
| KEY[0..1] | E2, K3 | 3.3-V LVCMOS | active-low (0 = pressed) |
| SW[0..1] | A19, B24 | 1.2-V | |

Step-by-step guide: [WALKTHROUGH.md](WALKTHROUGH.md). Shoot prep: [PREP-OC-101.md](PREP-OC-101.md).
