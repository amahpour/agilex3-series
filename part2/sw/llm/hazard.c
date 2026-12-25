// Integer load followed directly by an FPU instruction that reads the loaded register.
#include <stdio.h>
#include <string.h>
static unsigned bits(float f){unsigned u; memcpy(&u,&f,4); return u;}
static volatile unsigned one_bits = 0x3f800000u;   // 1.0f
static volatile int seven = 7;
#define N 10000
#define T(name, body, expect) do { int bad = 0; unsigned got = 0; \
    for (int i = 0; i < N; i++) { float r; body; if (bits(r) != (expect)) { bad++; got = bits(r); } } \
    printf("%-34s wrong %5d/%d  %s%08x\n", name, bad, N, bad ? "e.g. " : "", bad ? got : 0); } while (0)
int main(void){
    const volatile unsigned *p = &one_bits; const volatile int *q = &seven;
    T("lw ; fmv.w.x",           asm volatile("lw t0,0(%1)\n fmv.w.x %0,t0" : "=f"(r) : "r"(p) : "t0"), 0x3f800000u);
    T("lw ; nop ; fmv.w.x",     asm volatile("lw t0,0(%1)\n nop\n fmv.w.x %0,t0" : "=f"(r) : "r"(p) : "t0"), 0x3f800000u);
    T("lw ; nop ; nop ; fmv.w.x", asm volatile("lw t0,0(%1)\n nop\n nop\n fmv.w.x %0,t0" : "=f"(r) : "r"(p) : "t0"), 0x3f800000u);
    T("lw ; fcvt.s.w",          asm volatile("lw t0,0(%1)\n fcvt.s.w %0,t0" : "=f"(r) : "r"(q) : "t0"), 0x40e00000u);
    T("lw ; nop ; fcvt.s.w",    asm volatile("lw t0,0(%1)\n nop\n fcvt.s.w %0,t0" : "=f"(r) : "r"(q) : "t0"), 0x40e00000u);
    T("lb ; fcvt.s.w",          asm volatile("lb t0,0(%1)\n fcvt.s.w %0,t0" : "=f"(r) : "r"(q) : "t0"), 0x40e00000u);
    T("lw ; add ; fmv.w.x(dep)", asm volatile("lw t0,0(%1)\n addi t1,t0,0\n fmv.w.x %0,t1" : "=f"(r) : "r"(p) : "t0","t1"), 0x3f800000u);
    T("flw (control)",          asm volatile("flw %0,0(%1)" : "=f"(r) : "r"(p)), 0x3f800000u);
    printf("achieved tok/s: 0\n");
    return 0;
}
