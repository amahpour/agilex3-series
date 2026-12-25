// Drive the board's buttons and switches on the real top.sv; LEDs are active-low.
#include "Vtop_tb.h"
#include "verilated.h"
#include <cstdio>
static int g_host = 1;
extern "C" int host_connected() { return g_host; }
static int fails = 0;
static void check(bool ok, const char *what) { fprintf(stderr, "[tb] %s: %s\n", ok ? "PASS" : "FAIL", what); if (!ok) fails++; }
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    auto *t = new Vtop_tb;
    long cyc = 0, busy_on = 0, pr_on = 0; int stories = 0, busy_prev = 0, beat_prev = 1; long beat_edge = -1;
    auto on = [&](int i) { return !((t->LED >> i) & 1); };
    auto tick = [&] {
        t->clk = 0; t->eval(); t->clk = 1; t->eval(); cyc++;
        int busy = on(0);
        if (busy && !busy_prev) { stories++; fflush(stdout); fprintf(stderr, "\n[tb] story %d starts at cycle %ld (%.1f ms), SW=%d\n", stories, cyc, cyc / 1e5, t->SW); }
        busy_on += busy; pr_on += on(1); busy_prev = busy;
        if (beat_edge < 0 && on(2) != beat_prev && cyc > 1) beat_edge = cyc; beat_prev = on(2);
    };
    auto run = [&](long n) { for (long i = 0; i < n; i++) tick(); };
    auto idle_wait = [&] { run(10); long n = 0; while ((on(0) || on(1)) && n < 20000000) { tick(); n++; } fflush(stdout); };
    t->KEY = 3; t->SW = 0; run(4);
    // 1. power-up with no terminal open
    g_host = 0;
    run(3500000);
    fflush(stdout); fprintf(stderr, "\n");
    check(stories == 1, "a story starts on its own after power-up");
    check(!on(0) && on(1) && on(3), "no terminal: engine done (LED0 off), text waiting (LED1 on), LED3 on");
    t->KEY = 2; run(100000); t->KEY = 3; run(500000);
    check(stories == 1, "KEY0 does nothing while the text is waiting for a terminal");
    g_host = 1; idle_wait();
    check(!on(1), "terminal connects: the rest of story 1 comes out, LED1 goes off");
    // 2. SW selects the prompt, KEY0 starts a story
    t->SW = 1; run(1000); t->KEY = 2; run(100000); t->KEY = 3; idle_wait();
    check(stories == 2, "SW=01 + KEY0 starts story 2");
    // 3. a bouncy press still starts exactly one story
    t->SW = 2; run(1000);
    for (int i = 0; i < 10; i++) { t->KEY = (i & 1) ? 3 : 2; run(500); }
    t->KEY = 2; run(100000); t->KEY = 3; idle_wait();
    check(stories == 3, "SW=10 + bouncy KEY0 press starts exactly one story");
    // 4. holding KEY0 through a whole story does not start a second one
    t->SW = 3; run(1000); t->KEY = 2; run(4000000); t->KEY = 3; run(500000); idle_wait();
    check(stories == 4, "SW=11 + KEY0 held for 40 ms starts exactly one story");
    // 5. back to prompt 0
    t->SW = 0; run(1000); t->KEY = 2; run(100000); t->KEY = 3; idle_wait();
    check(stories == 5, "SW=00 + KEY0 starts story 5");
    fprintf(stderr, "[tb] LED0 on %.1f ms per story; LED1 on %.1f ms in total (this model empties the FIFO faster than real JTAG)\n",
            busy_on / 1e5 / stories, pr_on / 1e5);
    // 6. heartbeat
    while (beat_edge < 0 && cyc < 40000000) tick();
    check(beat_edge > 0, "LED2 heartbeat toggles");
    fprintf(stderr, "[tb] LED2 first toggles at %.1f ms (2^25 clocks = 335.5 ms)\n", beat_edge / 1e5);
    fprintf(stderr, "[tb] %s\n", fails ? "SOME CHECKS FAILED" : "ALL CHECKS PASSED");
    delete t; return fails != 0;
}
