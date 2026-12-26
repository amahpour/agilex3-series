// tb.cpp - Verilator testbench for llm_engine.
//
// Runs one story and checks the hardware against the C model (model/fxmodel.c)
// at every step: the norm scales, q/k/v, the attention output, the residual
// stream after each half-layer, the FFN hidden vector, and the chosen token.
//
//   sim/obj/vtb <prompt#> <trace.txt> [steps]      (run from part4/)
//   sim/obj/vtb typed <trace.txt> [steps]         a typed prompt: the trace's PROMPT line,
//                                                 handed over the way rtl/tokenizer.sv does it
#include "Vllm_engine.h"
#include "Vllm_engine___024root.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <tuple>
#include <vector>

using Key = std::tuple<std::string, int, int>;
static std::map<Key, std::vector<long long>> trace;
static std::vector<int> want_tokens;
static std::vector<int> prompt_tokens;  // "PROMPT n t0 t1 ..."

static void load_trace(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); exit(1); }
    char line[1 << 16];
    while (fgets(line, sizeof line, f)) {
        if (!strncmp(line, "PROMPT ", 7)) {
            char *p = line + 7;
            int x, m, n = (int)strtol(p, &p, 10);
            while (n-- > 0 && sscanf(p, " %d%n", &x, &m) == 1) { prompt_tokens.push_back(x); p += m; }
            continue;
        }
        char tag[8];
        int pos, l, n;
        if (sscanf(line, "%7s %d %d%n", tag, &pos, &l, &n) < 3) continue;
        std::string t = tag;
        std::vector<long long> v;
        if (t == "N1" || t == "N2") {
            int sh, re;
            unsigned rm;
            sscanf(line + n, " sh=%d rm=%u re=%d", &sh, &rm, &re);
            v = {sh, rm, re};
        } else if (t == "NEXT") {
            want_tokens.push_back(l);  // "NEXT pos token"
            continue;
        } else if (t == "ARG") {
            long long lb;
            sscanf(line + n, " %lld", &lb);
            v = {l, lb};  // "ARG pos best logit"
            l = 0;
        } else {
            char *p = line + n;
            long long x;
            int m;
            while (sscanf(p, " %lld%n", &x, &m) == 1) { v.push_back(x); p += m; }
        }
        trace[{t, pos, l}] = v;
    }
    fclose(f);
}

static std::vector<std::string> tokstr(512);
static void load_tokstr(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); exit(1); }
    for (int t = 0; t < 512; t++)
        for (int c = 0; c < 16; c++) {
            unsigned b;
            if (fscanf(f, "%x", &b) != 1) exit(1);
            if (b && tokstr[t].size() == (size_t)c) tokstr[t] += (char)b;
        }
    fclose(f);
}

static int errors = 0, checks = 0;
static void cmp(const char *what, int pos, int l, const std::vector<long long> &got) {
    auto it = trace.find({what, pos, l});
    if (it == trace.end()) {
        if (errors++ < 20) printf("  %s pos %d layer %d: no trace line\n", what, pos, l);
        return;
    }
    const auto &want = it->second;
    checks++;
    for (size_t i = 0; i < want.size(); i++)
        if (i >= got.size() || got[i] != want[i]) {
            if (errors++ < 20)
                printf("  MISMATCH %s pos %d layer %d [%zu]: hw %lld, model %lld\n", what, pos, l, i,
                       i < got.size() ? got[i] : -999999LL, want[i]);
            return;
        }
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 3) {
        fprintf(stderr, "usage: %s prompt trace.txt [steps]\n", argv[0]);
        return 1;
    }
    bool typed = !strcmp(argv[1], "typed");
    int prompt = typed ? 0 : atoi(argv[1]);
    int steps = argc > 3 ? atoi(argv[3]) : 256;
    load_trace(argv[2]);
    load_tokstr("mem/tokstr.hex");

    auto *top = new Vllm_engine;
    auto *r = top->rootp;
    // the tokenizer's read port: token tp_addr comes back two clocks later
    int rd1 = 0;
    auto tick = [&] {
        top->clk = 0;
        top->eval();
        int a = top->tp_addr;
        top->clk = 1;
        top->eval();
        top->tp_tok = rd1;
        rd1 = a < (int)prompt_tokens.size() ? prompt_tokens[a] : 0;
    };
    top->rst = 1;
    for (int i = 0; i < 8; i++) tick();
    top->rst = 0;
    tick();
    top->prompt_sel = prompt;
    top->prompt_typed = typed;
    if (typed && prompt_tokens.empty()) { fprintf(stderr, "no PROMPT line in %s\n", argv[2]); return 1; }
    top->steps = steps;
    top->start = 1;
    tick();
    top->start = 0;

    std::vector<int> got_tokens;
    std::string story;
    long long cyc = 0;
    int prev_phase = r->llm_engine__DOT__phase, prev_layer = 0, prev_nsel = 0;
    while (true) {
        tick();
        cyc++;
        int ph = r->llm_engine__DOT__phase;
        int pos = r->llm_engine__DOT__pos;
        if (ph != prev_phase) {
            std::vector<long long> v;
            if (prev_phase == 6 && ph == 7) {  // QKV done
                for (int i = 0; i < 64; i++) v.push_back((int16_t)r->llm_engine__DOT__qv[i]);
                cmp("Q", pos, prev_layer, v);
                v.clear();
                for (int i = 0; i < 32; i++) v.push_back((int16_t)r->llm_engine__DOT__kv[i]);
                cmp("K", pos, prev_layer, v);
                v.clear();
                for (int i = 0; i < 32; i++) v.push_back((int16_t)r->llm_engine__DOT__vv[i]);
                cmp("V", pos, prev_layer, v);
            } else if (prev_phase == 10 && ph == 11) {  // attention done
                for (int i = 0; i < 64; i++) v.push_back((int32_t)r->llm_engine__DOT__vin[i]);
                cmp("A", pos, prev_layer, v);
            } else if (prev_phase == 11 && ph == 3) {  // WO done
                for (int i = 0; i < 64; i++) v.push_back((int32_t)r->llm_engine__DOT__x[i]);
                cmp("XA", pos, prev_layer, v);
            } else if (prev_phase == 5) {  // norm done
                v = {r->llm_engine__DOT__sh_cur, r->llm_engine__DOT__o_rm, (int8_t)r->llm_engine__DOT__o_re};
                cmp(prev_nsel == 0 ? "N1" : "N2", pos, prev_layer, v);
            } else if (prev_phase == 12 && ph == 13) {  // W13 done
                for (int i = 0; i < 172; i++) v.push_back((int32_t)r->llm_engine__DOT__hbuf[i]);
                cmp("H", pos, prev_layer, v);
            } else if (prev_phase == 14 && ph == 3) {  // W2 done
                for (int i = 0; i < 64; i++) v.push_back((int32_t)r->llm_engine__DOT__x[i]);
                cmp("X", pos, prev_layer, v);
            } else if (prev_phase == 15 && ph == 16) {  // classifier done
                long long best = (long long)(r->llm_engine__DOT__best << 5) >> 5;  // 59-bit signed
                v = {r->llm_engine__DOT__bidx, best};
                cmp("ARG", pos, 0, v);
            }
            if (errors > 20) break;
        }
        if (top->tok_valid) {
            got_tokens.push_back(top->tok_id);
            std::string s = tokstr[top->tok_id];
            if (top->tok_after_bos && !s.empty() && s[0] == ' ') s = s.substr(1);
            story += s;
        }
        prev_phase = ph;
        prev_layer = r->llm_engine__DOT__layer;
        prev_nsel = r->llm_engine__DOT__nsel;
        if (top->done || cyc > 50000000) break;
    }
    // the model's emitted tokens: NEXT values up to (not including) a BOS
    std::vector<int> want;
    for (int t : want_tokens) {
        if (t == 1) break;
        want.push_back(t);
    }
    if ((int)want.size() > steps) want.resize(steps);
    int same = 0;
    while (same < (int)got_tokens.size() && same < (int)want.size() && got_tokens[same] == want[same]) same++;
    if (typed) printf("--- story (typed prompt, %zu tokens):\n%s\n---\n", prompt_tokens.size(), story.c_str());
    else printf("--- story (prompt %d):\n%s\n---\n", prompt, story.c_str());
    printf("tokens: hw %zu, model %zu, identical prefix %d\n", got_tokens.size(), want.size(), same);
    printf("vectors checked: %d, mismatches: %d\n", checks, errors);
    printf("cycles: %lld total; timed %u cycles for %u tokens = %.0f cycles/token -> %.0f tok/s at 100 MHz\n", cyc,
           top->ncycles, top->ntok, top->ntok ? (double)top->ncycles / top->ntok : 0.0,
           top->ncycles ? 100e6 * top->ntok / top->ncycles : 0.0);
    bool pass = errors == 0 && checks > 0 && same == (int)want.size() && got_tokens.size() == want.size() && top->done;
    printf("%s\n", pass ? "PASS: bit-exact with the C model" : "FAIL");
    delete top;
    return pass ? 0 : 1;
}
