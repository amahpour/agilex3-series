// tok_tb.cpp - checks rtl/tokenizer.sv against llama2.c's encode().
//
//   sim/obj_tok/vtok gen N > strings.txt                     N test strings, 1-62 characters
//   deps/fxmodel <model> <tokenizer> -e strings.txt > want.txt  llama2.c's tokens for each one
//   sim/obj_tok/vtok strings.txt want.txt                    type each into the tokenizer and compare
//
// Each string is typed one character at a time, with a few wrong characters
// taken back with Backspace on the way, like a person would.
#include "Vtokenizer.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <vector>

static const char *WORDS[] = {
    "once", "upon", "a", "time", "there", "was", "little", "girl", "named", "Lily", "she", "loved", "to", "play",
    "with", "her", "toys", "one", "day", "saw", "big", "red", "ball", "in", "the", "park", "Tom", "and", "went",
    "dog", "cat", "happy", "sad", "because", "found", "box", "friend", "said", "mom", "tree", "bird", "fly", "sun",
    "jumped", "ran", "very", "they", "were", "had", "fun", "together", "is", "it", "of", "on", "an", "old", "man",
    "wanted", "make", "cake", "Ben", "Sue", "beach", "rainbow", "cookie", "dragon", "spaceship", "FPGA", "robot",
    "Hello", "world", "I", "you", "we", "can't", "don't", "Let's", "go!", "What?", "Yes,", "no.", "42", "2026",
};

static std::vector<std::string> gen(int n) {
    std::mt19937 rng(12345);
    auto rnd = [&](int k) { return (int)(rng() % (unsigned)k); };
    std::vector<std::string> v;
    for (int c = 0x20; c <= 0x7e; c++) v.push_back(std::string(1, (char)c));  // every character alone
    v.push_back(std::string(62, ' '));
    v.push_back(std::string(62, 'a'));
    v.push_back(std::string(62, 'e'));
    v.push_back(std::string(62, '#'));  // no token of its own: byte fallback
    std::string ab;
    while (ab.size() < 62) ab += "ab";
    v.push_back(ab);
    v.push_back("Once upon a time");
    v.push_back(" Once upon a time ");
    v.push_back("#=@^_{}#=@^_{}");
    v.push_back("0123456789 0123456789 0123456789 0123456789 0123456789 012345");
    while ((int)v.size() < n) {
        std::string s;
        if (rnd(3) == 0) {  // random printable characters
            int len = 1 + rnd(62);
            for (int i = 0; i < len; i++) s += (char)(0x20 + rnd(95));
        } else {  // words, the kind of prompt people type
            while (true) {
                std::string w = WORDS[rnd(sizeof WORDS / sizeof *WORDS)];
                if (s.empty() && rnd(2)) w[0] = (char)toupper(w[0]);
                std::string t = s.empty() ? w : s + (rnd(8) ? " " : rnd(2) ? ", " : "  ") + w;
                if (t.size() > 62) break;
                s = t;
                if (rnd(6) == 0) break;
            }
            if (s.size() < 62 && rnd(4) == 0) s += ".";
        }
        v.push_back(s);
    }
    return v;
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    if (argc == 3 && !strcmp(argv[1], "gen")) {
        for (auto &s : gen(atoi(argv[2]))) printf("%s\n", s.c_str());
        return 0;
    }
    if (argc < 3) {
        fprintf(stderr, "usage: %s gen N | %s strings.txt want.txt\n", argv[0], argv[0]);
        return 1;
    }
    FILE *fs = fopen(argv[1], "r"), *fw = fopen(argv[2], "r");
    if (!fs || !fw) { perror("open"); return 1; }
    auto *t = new Vtokenizer;
    long long cyc = 0;
    auto tick = [&] { t->clk = 0; t->eval(); t->clk = 1; t->eval(); cyc++; };
    auto pulse = [&](unsigned char &sig) { sig = 1; tick(); sig = 0; tick(); tick(); };
    t->rst = 1;
    for (int i = 0; i < 4; i++) tick();
    t->rst = 0;
    tick();
    std::mt19937 rng(777);
    char line[512];
    int tested = 0, bad = 0, longest = 0, most = 0;
    while (fgets(line, sizeof line, fs)) {
        line[strcspn(line, "\n")] = 0;
        std::vector<int> want;
        int n;
        if (fscanf(fw, "%d", &n) != 1) { fprintf(stderr, "want.txt is short\n"); return 1; }
        for (int i = 0, x; i < n; i++) want.push_back(fscanf(fw, "%d", &x) == 1 ? x : -1);
        if (!line[0]) continue;
        pulse(t->clear);
        for (char *c = line; *c; c++) {
            if (rng() % 12 == 0) {  // a typo, taken back
                t->ch = (unsigned char)(0x20 + rng() % 95);
                pulse(t->put);
                pulse(t->back);
            }
            t->ch = (unsigned char)*c;
            pulse(t->put);
        }
        pulse(t->go);
        long long c0 = cyc;
        while (t->busy) tick();
        if (cyc - c0 > longest) longest = (int)(cyc - c0);
        std::vector<int> got;
        for (int a = 0; a < 64; a++) {
            t->rd_addr = a;
            tick(); tick(); tick();
            if (!t->rd_tok) break;
            got.push_back(t->rd_tok);
        }
        if ((int)got.size() > most) most = (int)got.size();
        tested++;
        if (got != want) {
            if (bad++ < 10) {
                printf("MISMATCH \"%s\"\n  llama2.c:", line);
                for (int x : want) printf(" %d", x);
                printf("\n  hardware:");
                for (int x : got) printf(" %d", x);
                printf("\n");
            }
        }
    }
    printf("%d strings, %d mismatches; longest merge %d clocks (%.0f us), most tokens %d\n", tested, bad, longest,
           longest / 100.0, most);
    printf("%s\n", bad == 0 && tested > 0 ? "PASS: same tokens as llama2.c" : "FAIL");
    delete t;
    return bad != 0;
}
