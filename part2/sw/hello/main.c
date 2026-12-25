// Part 2: the same switch counter as Part 1, now in C on the Nios V.
//   SW[0]  direction: 0 = up, 1 = down
//   SW[1]  speed:     0 = 2 steps/s, 1 = 8 steps/s
//   KEY[0] hold to reset, KEY[1] hold to pause
// In this system KEY reads 1 while pressed and LED bits are 1 = lit
// (top.v inverts the board's active-low pins).
#include <stdio.h>
#include <unistd.h>
#include "system.h"
#include "altera_avalon_pio_regs.h"

#define PATTERN_STEP(c, down) ((down) ? (c) - 1 : (c) + 1)

int main(void)
{
    printf("Hello from inside the FPGA\n");
    printf("Nios V/g at %d MHz, %d KB on-chip RAM, %d MB SDRAM\n",
           (int)(ALT_CPU_FREQ / 1000000), RAM_SPAN / 1024, SDRAM_SPAN / (1024 * 1024));

    unsigned count = 0, last = 0xff;
    for (;;) {
        unsigned sw  = IORD_ALTERA_AVALON_PIO_DATA(SW_BASE)  & 3;
        unsigned key = IORD_ALTERA_AVALON_PIO_DATA(KEY_BASE) & 3;
        unsigned now = (key << 2) | sw;
        if (now != last) {
            printf("SW1=%u SW0=%u  KEY1=%u KEY0=%u\n", (sw >> 1) & 1, sw & 1, (key >> 1) & 1, key & 1);
            last = now;
        }
        if (key & 1)       count = 0;                       // KEY[0]: reset
        else if (!(key & 2)) count = PATTERN_STEP(count, sw & 1);  // KEY[1]: pause
        IOWR_ALTERA_AVALON_PIO_DATA(LED_BASE, count & 0xf);
        usleep((sw & 2) ? 125000 : 500000);
    }
}
