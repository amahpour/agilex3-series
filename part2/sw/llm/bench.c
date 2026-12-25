// Where does the time go? cycles per multiply-add for float and int8 dot products,
// with the data in SDRAM (cached) vs. small enough to stay in the 16 KB data cache.
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <sys/alt_timestamp.h>
// mtime-based timestamp, scaled to 100 MHz CPU cycles
static uint32_t cyc(void){ return (uint32_t)((uint64_t)alt_timestamp() * 100000000ull / alt_timestamp_freq()); }
__attribute__((noinline)) float dotf(const float *a, const float *b, int n){ float s=0; for(int i=0;i<n;i++) s+=a[i]*b[i]; return s; }
__attribute__((noinline)) int32_t doti8(const int8_t *a, const int8_t *b, int n){ int32_t s=0; for(int i=0;i<n;i++) s+=(int32_t)a[i]*(int32_t)b[i]; return s; }
int main(void){
    int big = 4*1024*1024;                 // 4 MB: streams from SDRAM
    float *wf = malloc(big); int8_t *wq = malloc(big); float xf[1024]; int8_t xq[1024];
    for (int i=0;i<big/4;i++) wf[i]=(i%7)*0.25f; for (int i=0;i<big;i++) wq[i]=i%13-6;
    for (int i=0;i<1024;i++){ xf[i]=i*0.001f; xq[i]=i%11-5; }
    alt_timestamp_start(); printf("timestamp freq %lu Hz\n", (unsigned long)alt_timestamp_freq());
    volatile float sf=0; volatile int32_t si=0; uint32_t t;
    // in-cache: same 1024-element rows over and over
    t=cyc(); for(int r=0;r<256;r++) sf+=dotf(wf, xf, 1024); t=cyc()-t; printf("float dot, in cache : %5.2f cycles/MAC\n", t/(256.0*1024));
    t=cyc(); for(int r=0;r<256;r++) si+=doti8(wq, xq, 1024); t=cyc()-t; printf("int8  dot, in cache : %5.2f cycles/MAC\n", t/(256.0*1024));
    // streaming: walk the whole 4 MB once
    t=cyc(); for(int r=0;r<big/4/1024;r++) sf+=dotf(wf+r*1024, xf, 1024); t=cyc()-t; printf("float dot, from SDRAM: %5.2f cycles/MAC  (%.1f MB/s)\n", t/(big/4.0), big/(t/100.0));
    t=cyc(); for(int r=0;r<big/1024;r++) si+=doti8(wq+r*1024, xq, 1024); t=cyc()-t; printf("int8  dot, from SDRAM: %5.2f cycles/MAC  (%.1f MB/s)\n", t/(float)big, big/(t/100.0));
    printf("achieved tok/s: 0\n");
    return 0;
}
