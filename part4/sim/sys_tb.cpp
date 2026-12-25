// sys_tb.cpp - run sys_tb: one story per prompt given on the command line
#include "Vsys_tb.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
int main(int argc, char **argv) {
    auto *t = new Vsys_tb;
    auto tick = [&] { t->clk = 0; t->eval(); t->clk = 1; t->eval(); };
    t->rst = 1;
    for (int i = 0; i < 8; i++) tick();
    t->rst = 0;
    for (int a = 1; a < argc; a++) {
        t->psel = atoi(argv[a]);
        t->start = 1; tick(); t->start = 0;
        for (int i = 0; i < 4; i++) tick();
        long n = 0;
        while (!t->idle && n < 100000000) { tick(); n++; }
        fflush(stdout);
        fprintf(stderr, "[prompt %s: %ld clocks until printing finished]\n", argv[a], n);
    }
    delete t;
    return 0;
}
