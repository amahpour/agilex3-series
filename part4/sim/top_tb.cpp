// top_tb.cpp - work the real top.sv: the buttons, and typing in juart-terminal.
// Typed stories are checked against the C model's (sim/buttons.sh writes them
// to obj_top/want*.txt). LEDs are active-low.
#include "Vtop_tb.h"
#include "verilated.h"
#include <cstdio>
#include <deque>
#include <fstream>
#include <set>
#include <sstream>
#include <string>
#include <vector>
static int g_host = 1;
static std::string g_out;       // everything the board has printed
static std::deque<int> g_keys;  // typed in juart-terminal, not read by the board yet
extern "C" int host_connected() { return g_host; }
extern "C" void uart_put(int c) { g_out += (char)c; }
extern "C" int host_key() {
    if (!g_host || g_keys.empty()) return -1;
    int k = g_keys.front();
    g_keys.pop_front();
    return k;
}
static void type(const std::string &s) { for (char c : s) g_keys.push_back((unsigned char)c); }
static int fails = 0;
static void check(bool ok, const std::string &what) {
    fprintf(stderr, "[tb] %s: %s\n", ok ? "PASS" : "FAIL", what.c_str());
    if (!ok) fails++;
}
static std::string slurp(const std::string &path) { std::ifstream f(path); std::stringstream s; s << f.rdbuf(); return s.str(); }
static bool ends_with(const std::string &s, const std::string &e) { return s.size() >= e.size() && s.compare(s.size() - e.size(), e.size(), e) == 0; }
static const std::string MARK = "\nPrompt: ", STATS = "\n\nachieved tok/s: ";
static const std::string T3 = "Zyx Quokka #42 & Wolfgang Jr. vexed @Bjorn: {Pzazz} 9876543210";  // 62 characters, 60 tokens

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    std::set<std::string> prompts;  // mem/prompts.txt: "  7  text"
    std::ifstream pf("../mem/prompts.txt");
    for (std::string l; std::getline(pf, l);) prompts.insert(l.substr(5));
    std::string want[5];
    for (int i = 1; i <= 4; i++) want[i] = slurp("obj_top/want" + std::to_string(i) + ".txt");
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
    auto story_wait = [&](int n) { long k = 0; while (stories < n && k < 5000000) { tick(); k++; } idle_wait(); };
    auto press = [&](long hold) { t->KEY = 2; run(hold); t->KEY = 3; };
    std::vector<std::string> seen;  // the ROM prompts KEY0 picked
    // a story from a prompt in ROM, printed from offset `from`: [what was typed + a new "Prompt: "]
    // the prompt, then a story that starts with it, the speed, and "Prompt: " again
    auto rom_story = [&](size_t from, const std::string &typed, const std::string &what) {
        std::string s = g_out.substr(from), p, rest;
        bool ok = true;
        if (!typed.empty()) {
            ok = s.compare(0, typed.size() + MARK.size(), typed + MARK) == 0;
            s = s.substr(std::min(s.size(), typed.size() + MARK.size()));
        }
        size_t b = s.find('\n');
        if (b != std::string::npos) { p = s.substr(0, b); rest = s.substr(b + 1); }
        fprintf(stderr, "[tb]   Prompt: %s\n", p.c_str());
        ok = ok && prompts.count(p) && rest.compare(0, p.size(), p) == 0 && rest.find(STATS) != std::string::npos && ends_with(rest, MARK);
        check(ok, what + ": one of the 512 prompts, then a story that starts with it, then \"Prompt: \"");
        seen.push_back(p);
    };
    // a typed story printed from offset `from`: the echo of the keys, the C model's story, the speed, "Prompt: "
    auto typed_story = [&](size_t from, const std::string &echo, int w, const std::string &what) {
        std::string s = g_out.substr(from);
        bool ok = s.compare(0, echo.size(), echo) == 0;
        check(ok, what + ": the keys are echoed");
        std::string story = s.substr(std::min(s.size(), echo.size()));
        size_t e = story.find(STATS);
        fprintf(stderr, "[tb]   story: %.70s...\n", story.c_str());
        check(e != std::string::npos && story.substr(0, e) == want[w] && ends_with(story, MARK),
              what + ": the story is the C model's, word for word");
    };
    t->KEY = 3; run(4);
    // 1. power-up with no terminal open
    g_host = 0;
    run(3500000);
    check(stories == 1, "a story starts on its own after power-up");
    check(!on(0) && on(1) && on(3), "no terminal: engine done (LED0 off), text waiting (LED1 on), LED3 on");
    press(100000); run(500000);
    check(stories == 1, "KEY0 does nothing while the text is waiting for a terminal");
    g_host = 1; idle_wait();
    check(!on(1), "terminal connects: the rest of story 1 comes out, LED1 goes off");
    check(g_out.rfind("\nPrompt: Once upon a time\nOnce upon a time", 0) == 0, "story 1 is prompt 0, \"Once upon a time\"");
    check(ends_with(g_out, MARK), "then the board waits at \"Prompt: \"");
    rom_story(MARK.size(), "", "story 1");
    seen.clear();
    // 2. type a prompt, press Enter
    size_t from = g_out.size();
    type("The cat sat on the mat\n");
    story_wait(2);
    check(stories == 2, "Enter starts story 2 from what was typed");
    typed_story(from, "The cat sat on the mat\n", 1, "story 2");
    // 3. Enter on an empty line does nothing; Backspace (both codes terminals send)
    from = g_out.size();
    type("\n"); run(300000);
    check(stories == 2 && g_out.size() == from, "Enter on an empty line does nothing");
    type("The dgo\x7f\bog ran\n");
    story_wait(3);
    typed_story(from, "The dgo\b \b\b \bog ran\n", 2, "story 3, \"The dgo\" + 2 Backspaces + \"og ran\"");
    // 3b. arrow keys, Delete and an ESC [ ... with parameters send escape sequences: skipped
    from = g_out.size();
    type("The cat \x1b[Dsat on\x1b[3~ the\x1bOA mat\x1b[1;5C\n");
    story_wait(4);
    typed_story(from, "The cat sat on the mat\n", 1, "story 4, with arrow keys and Delete in between");
    // 4. a full line: 62 characters, and the keys after them are ignored; 60 tokens, more than a ROM prompt
    from = g_out.size();
    type(T3 + "EXTRA\n");
    story_wait(5);
    typed_story(from, T3 + "\n", 3, "story 5, 62 characters + 5 more");
    // 5. KEY0 with something typed: the line is dropped, a new "Prompt: " line, a prompt from ROM
    from = g_out.size();
    type("Hel"); run(200000);
    press(100000);
    story_wait(6);
    rom_story(from, "Hel", "story 6, KEY0 after typing \"Hel\"");
    // 6. KEY0 on an empty line; a bouncy press; a held press
    from = g_out.size(); run(1234); press(100000); story_wait(7);
    check(stories == 7, "KEY0 starts story 7");
    rom_story(from, "", "story 7");
    from = g_out.size(); run(777);
    for (int i = 0; i < 10; i++) { t->KEY = (i & 1) ? 3 : 2; run(500); }
    press(100000); idle_wait();
    check(stories == 8, "a bouncy KEY0 press starts exactly one story");
    rom_story(from, "", "story 8");
    from = g_out.size(); run(301); press(4000000); run(500000); idle_wait();
    check(stories == 9, "KEY0 held for 40 ms starts exactly one story");
    rom_story(from, "", "story 9");
    // 7. keys typed during a story wait for "Prompt: ", then run
    from = g_out.size(); run(4321); press(100000);
    run(300000);
    type("Hi\n");
    story_wait(11);
    check(stories == 11, "\"Hi\" + Enter typed during story 10 starts story 11 after it");
    size_t hi = g_out.find(MARK + "Hi\n", from);
    if (hi != std::string::npos) {
        std::string tail = g_out.substr(hi + MARK.size());
        g_out.resize(hi + MARK.size());
        rom_story(from, "", "story 10");
        g_out += tail;
        typed_story(hi + MARK.size(), "Hi\n", 4, "story 11");
    } else check(false, "story 11 follows story 10");
    // 8. KEY0 during a typed story does nothing
    type("Once\n"); run(300000); press(100000); story_wait(12); run(300000);
    check(stories == 12, "KEY0 pressed during a typed story starts nothing");
    std::set<std::string> distinct(seen.begin(), seen.end());
    check(distinct.size() >= 3, "the five KEY0 stories use at least three different prompts");
    fprintf(stderr, "[tb] LED0 on %.1f ms per story; LED1 on %.1f ms in total (this model empties the FIFO faster than real JTAG)\n",
            busy_on / 1e5 / stories, pr_on / 1e5);
    // 9. heartbeat
    while (beat_edge < 0 && cyc < 40000000) tick();
    check(beat_edge > 0, "LED2 heartbeat toggles");
    fprintf(stderr, "[tb] LED2 first toggles at %.1f ms (2^25 clocks = 335.5 ms)\n", beat_edge / 1e5);
    std::ofstream("obj_top/printed.txt") << g_out;  // what juart-terminal would have shown
    fprintf(stderr, "[tb] %s\n", fails ? "SOME CHECKS FAILED" : "ALL CHECKS PASSED");
    delete t; return fails != 0;
}
