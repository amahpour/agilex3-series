// Drive the board's buttons on the real top.sv and read what it prints; LEDs are active-low.
#include "Vtop_tb.h"
#include "verilated.h"
#include <cstdio>
#include <fstream>
#include <set>
#include <string>
#include <vector>
static int g_host = 1;
static std::string g_out;  // everything the board has printed
extern "C" int host_connected() { return g_host; }
extern "C" void uart_put(int c) { g_out += (char)c; }
static int fails = 0;
static void check(bool ok, const char *what) { fprintf(stderr, "[tb] %s: %s\n", ok ? "PASS" : "FAIL", what); if (!ok) fails++; }
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    std::set<std::string> prompts;  // mem/prompts.txt: "  7  text"
    std::ifstream pf("../mem/prompts.txt");
    for (std::string l; std::getline(pf, l);) prompts.insert(l.substr(5));
    auto *t = new Vtop_tb;
    long cyc = 0, busy_on = 0, pr_on = 0; int stories = 0, busy_prev = 0, beat_prev = 1; long beat_edge = -1;
    auto on = [&](int i) { return !((t->LED >> i) & 1); };
    auto tick = [&] {
        t->clk = 0; t->eval(); t->clk = 1; t->eval(); cyc++;
        int busy = on(0);
        if (busy && !busy_prev) { stories++; fprintf(stderr, "[tb] story %d starts at cycle %ld (%.1f ms)\n", stories, cyc, cyc / 1e5); }
        busy_on += busy; pr_on += on(1); busy_prev = busy;
        if (beat_edge < 0 && on(2) != beat_prev && cyc > 1) beat_edge = cyc; beat_prev = on(2);
    };
    auto run = [&](long n) { for (long i = 0; i < n; i++) tick(); };
    auto idle_wait = [&] { run(10); long n = 0; while ((on(0) || on(1)) && n < 20000000) { tick(); n++; } };
    // the last story printed: its "Prompt: " line, and whether the story then starts with that prompt
    std::vector<std::string> seen;
    auto last_prompt = [&](const char *what) {
        size_t a = g_out.rfind("\nPrompt: ");
        std::string p, rest;
        if (a != std::string::npos) {
            size_t b = g_out.find('\n', a + 9);
            if (b != std::string::npos) { p = g_out.substr(a + 9, b - a - 9); rest = g_out.substr(b + 1); }
        }
        fprintf(stderr, "[tb]   Prompt: %s\n", p.c_str());
        std::string msg = std::string(what) + ": prints one of the 512 prompts, then a story that starts with it";
        check(prompts.count(p) && rest.compare(0, p.size(), p) == 0 && rest.find("achieved tok/s") != std::string::npos, msg.c_str());
        seen.push_back(p);
    };
    t->KEY = 3; run(4);
    // 1. power-up with no terminal open
    g_host = 0;
    run(3500000);
    check(stories == 1, "a story starts on its own after power-up");
    check(!on(0) && on(1) && on(3), "no terminal: engine done (LED0 off), text waiting (LED1 on), LED3 on");
    t->KEY = 2; run(100000); t->KEY = 3; run(500000);
    check(stories == 1, "KEY0 does nothing while the text is waiting for a terminal");
    g_host = 1; idle_wait();
    check(!on(1), "terminal connects: the rest of story 1 comes out, LED1 goes off");
    check(g_out.rfind("\nPrompt: Once upon a time\nOnce upon a time", 0) == 0, "story 1 is prompt 0, \"Once upon a time\"");
    last_prompt("story 1");
    // 2. KEY0 starts a story from a random prompt
    run(1234); t->KEY = 2; run(100000); t->KEY = 3; idle_wait();
    check(stories == 2, "KEY0 starts story 2");
    last_prompt("story 2");
    // 3. a bouncy press still starts exactly one story
    run(777);
    for (int i = 0; i < 10; i++) { t->KEY = (i & 1) ? 3 : 2; run(500); }
    t->KEY = 2; run(100000); t->KEY = 3; idle_wait();
    check(stories == 3, "a bouncy KEY0 press starts exactly one story");
    last_prompt("story 3");
    // 4. holding KEY0 through a whole story does not start a second one
    run(301); t->KEY = 2; run(4000000); t->KEY = 3; run(500000); idle_wait();
    check(stories == 4, "KEY0 held for 40 ms starts exactly one story");
    last_prompt("story 4");
    run(4321); t->KEY = 2; run(100000); t->KEY = 3; idle_wait();
    check(stories == 5, "KEY0 starts story 5");
    last_prompt("story 5");
    std::set<std::string> distinct(seen.begin() + 1, seen.end());
    check(distinct.size() >= 3, "the four KEY0 stories use at least three different prompts");
    fprintf(stderr, "[tb] LED0 on %.1f ms per story; LED1 on %.1f ms in total (this model empties the FIFO faster than real JTAG)\n",
            busy_on / 1e5 / stories, pr_on / 1e5);
    // 6. heartbeat
    while (beat_edge < 0 && cyc < 40000000) tick();
    check(beat_edge > 0, "LED2 heartbeat toggles");
    fprintf(stderr, "[tb] LED2 first toggles at %.1f ms (2^25 clocks = 335.5 ms)\n", beat_edge / 1e5);
    std::ofstream("obj_top/printed.txt") << g_out;  // what juart-terminal would have shown
    fprintf(stderr, "[tb] %s\n", fails ? "SOME CHECKS FAILED" : "ALL CHECKS PASSED");
    delete t; return fails != 0;
}
