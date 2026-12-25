// Custom instruction check: correctness, and whether the instruction right
// after it is disturbed (the core asserts done one extra cycle).
#include <stdio.h>
#include <stdint.h>
static int32_t dot4_nop(uint32_t a, uint32_t b){ int32_t r; __asm__ volatile(".insn r CUSTOM_0, 0, 0, %0, %1, %2\n nop" : "=r"(r) : "r"(a), "r"(b)); return r; }
int main(void){
    printf("before custom instruction\n");
    volatile uint32_t a = 0x01020304, b = 0xff020301;
    printf("dot4 -> %ld (expect 16)\n", (long)dot4_nop(a, b));
    int bad = 0, clob = 0, bad2 = 0;
    for (int i = 0; i < 100000; i++) {
        uint32_t x = i * 2654435761u, y = i * 40503u + 7;
        int32_t ref = 0; for (int k = 0; k < 4; k++) ref += (int8_t)(x >> 8*k) * (int8_t)(y >> 8*k);
        if (dot4_nop(x, y) != ref) bad++;
        // no nop: is the next instruction's result overwritten?
        int32_t r, t = i;
        __asm__ volatile(".insn r CUSTOM_0, 0, 0, %0, %2, %3\n addi %1, %1, 1" : "=&r"(r), "+r"(t) : "r"(x), "r"(y));
        if (r != ref) bad2++;
        if (t != i + 1) clob++;
    }
    printf("with nop: %d/100000 wrong | without nop: %d wrong results, %d clobbered next instr\n", bad, bad2, clob);
    printf("achieved tok/s: 0\n");
    return 0;
}
