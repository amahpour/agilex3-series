# Part 4 — An LLM with no CPU

A language model built from pure FPGA logic. Andrej Karpathy's 260K-parameter
TinyStories model (`stories260K`, from [llama2.c](https://github.com/karpathy/llama2.c))
runs entirely as hardware on the Agilex 3: no processor, no instructions, no
program counter. A fixed state machine walks the model and drives 64
multipliers. The board writes a story over USB and measures its own speed.

```text
Prompt: Once upon a time
Once upon a time, there was a little girl named Lily. She loved to play outside in the park. One day, she saw a big, red ball. She wanted to play with it, but it was too high.
Lily's mom said, "Lily, let's go to the park." Lily was sad and didn't know what to do. …

achieved tok/s: 15961
(255 tokens in 1597576 clock cycles at 100 MHz, 6265 cycles per token)

Prompt: The FPGA wanted to tell a story.
The FPGA wanted to tell a story. Every day, she would go to the park with her mom. She saw a big box with a big box. She wanted to see what was inside. …
```

That's the board's output. The first story starts by itself when the board is
programmed. Then the board prints `Prompt:` and waits: the second story came
from typing a prompt and pressing Enter. Turning the typed text into tokens is
done in logic too. Both are word for word the stories llama2.c writes on a PC
with floating point. Or press KEY0, and the board picks one of 512 built-in
prompts at random.

## Results

Greedy decoding, prompt "Once upon a time", 256 tokens, speed measured the way
llama2.c measures it (tokens after the first, over the time since the first).

| Where it runs | Tokens per second |
|---|---|
| **This design: pure logic, 100 MHz** | **15,961** |
| One core of an Intel Core Ultra 7 265 (llama2.c `run.c`, float, `-O2`) | 8,793 |
| Nios V/g soft CPU on the same chip, float ([Part 2](../part2/sw/llm/)) | 10.2 |
| Nios V/g, int8 | 6.2 |
| Nios V/g, int8 + a custom dot-product instruction | 6.9 |

About 1,500 times the soft CPU, and faster than a desktop core running the C
code, at 100 MHz.

| Resource | Used | Of |
|---|---|---|
| Logic (ALMs) | 25,451 (56%) | 45,800 |
| RAM blocks (M20K) | 344 (97%) | 353 |
| DSP blocks | 45 (24%) | 184 |
| Clock | 100 MHz: timing met, with 0.46 ns to spare | |

Each token takes about 5,000 clock cycles at the start of a story and about
7,500 by token 256, because attention looks back over every earlier token.
Compiling takes about 5 minutes.

## How it works

```mermaid
flowchart LR
    seq["Sequencer<br/>(state machine)"] -.->|addresses| W
    subgraph mem["On-chip RAM"]
        W["Weights<br/>4,152 × 768 bits"]
        KV["K/V cache<br/>5 layers × 256 tokens"]
        T["Tables: 2^-x, 1/√x,<br/>1/x, sigmoid, RoPE"]
    end
    X["Residual x<br/>64 × int32"] --> Q["Quantize<br/>to int16"]
    H["FFN hidden<br/>192 × int32"] --> Q
    Q --> MAC["64 multipliers<br/>+ adder tree"]
    W --> MAC
    KV --> MAC
    MAC --> OS["Row scale<br/>+ rounding"]
    OS --> R["RoPE"] --> KV
    OS --> A["SwiGLU"] --> H
    OS --> X
    OS --> AM["Argmax"] --> P["Console"] <--> U["JTAG UART"]
    P -->|typed text| TK["Tokenizer"] -->|prompt tokens| seq
```

**One datapath, reused for everything.** Each clock, 64 multipliers take one
weight word (64 weights) and the current input vector, and an adder tree sums
the products. The tree has taps after 8 products (one attention head) and after
64 (one matrix row), so the same hardware does matrix rows, attention scores
for all 8 heads at once, the weighted sum of values, and the sum of squares for
RMSNorm. The sequencer steps through the model's phases: embedding, then for
each of the 5 layers RMSNorm, q/k/v, attention, the output projection, RMSNorm,
the feed-forward layer; then the classifier and argmax.

**Integers only.** Hardware wants integers, so the model is converted once on
the PC:

- weights: 12-bit integers with one scale per row; the RMSNorm gains,
  1/√(head size) and log2(e) are folded in
- activations: 32-bit fixed point for the residual stream; 16-bit going into
  each matrix, sharing one shift per vector (block floating point)
- `exp`, `1/√x`, `1/x` and sigmoid: lookup tables; softmax works in base 2

12-bit weights were the smallest that gave the same story as floating point on
all four test prompts. 8-bit weights agreed on 98.6% of tokens, and the stories
drifted.

**The tokenizer is logic too.** A typed prompt has to become tokens before the
model can read it. llama2.c does that in `encode()`: BOS, a space, one token per
character, and then, over and over, it merges the adjacent pair whose merged
token scores best, until no pair merges. [`rtl/tokenizer.sv`](rtl/tokenizer.sv)
does the same thing. The single-character tokens pile up as you type, and Enter
starts the merging. Which pairs merge comes from two tables that `fxmodel.c`
writes from the vocabulary: 165 pairs, in a 61 × 66 grid. Merging a full line
of 62 characters takes at most about 130 microseconds.

**Checked twice before touching the board.** [`model/fxmodel.c`](model/fxmodel.c)
is an integer-only C model of exactly what the hardware computes. It writes the
memory images and compares its stories with llama2.c's: all 854 tokens it
predicts on the four hand-written prompts match the float model's. Then a Verilator
testbench runs the Verilog and compares it with the C model at every step (q,
k, v, attention output, the residual stream after each half-layer, the FFN
hidden vector, the chosen token): 11,776 vectors per story, zero mismatches,
on six prompts and two typed ones, one of them 60 tokens long. The tokenizer
is checked against llama2.c's own `encode()` on 3,000 strings typed into it,
with the same tokens every time. A last testbench, [`sim/buttons.sh`](sim/buttons.sh),
runs the real board top with stand-ins for the Altera IP. It types prompts
(with Backspace, arrow keys and too many characters), presses KEY0, and checks
what the board prints; typed stories have to match the C model's word for word.

## Build and run

```bash
part4/build.sh
```

That one command clones llama2.c and downloads the model, builds the C model
and writes the memory images, runs the simulation check, compiles, programs
the board, and opens the terminal. Use `part4/build.sh sim` to stop after the
simulation (no Quartus or board needed), or `part4/build.sh program` to load
the last build. The memory images are also committed, so Quartus alone can
build the design.

On the board:

| | |
|---|---|
| Keyboard | at `Prompt:`, type a prompt and press Enter |
| KEY0 | write a story from one of 512 built-in prompts, picked at random |
| LED0 | on while the engine is thinking: about 16 ms a story, so only a flicker |
| LED1 | on while a story is under way, until `Prompt:` comes back: a flicker with a terminal open, steady until one connects |
| LED2 | heartbeat, about 1.5 blinks a second |
| LED3 | on once a story has finished |

After each story the board prints `Prompt:` and waits. Type up to 62
characters and press Enter. Backspace works, and the board echoes what you type
(`juart-terminal` doesn't). The story starts with your prompt, because
llama2.c prints the prompt too, and then continues it. A typed prompt can be up
to 64 tokens long; the built-in ones are limited to 32.

KEY0 picks one of the built-in prompts instead and prints it after `Prompt:`.
They're listed in [`mem/prompts.txt`](mem/prompts.txt): four written by hand and
508 built from three pieces, like "One day, a big lion met a new friend". KEY0
picks one from a counter that wraps every 5 microseconds, too fast for any hand
to time.

A story also starts by itself right after programming, from prompt 0, "Once
upon a time". The text waits in a FIFO until `juart-terminal` connects, so you
won't miss it. Keys and KEY0 count only at `Prompt:`. Keys typed during a story
wait until it's over, and KEY0 presses are ignored.

## Files

| Path | What it is |
|---|---|
| [`model/fxmodel.c`](model/fxmodel.c) | Integer C model: quantizes the model, writes `mem/` (with the tokenizer's tables), checks against float, writes traces |
| [`rtl/llm_engine.sv`](rtl/llm_engine.sv) | The engine: sequencer and datapath |
| [`rtl/llm_mem.sv`](rtl/llm_mem.sv) | ROM and RAM building blocks |
| [`rtl/console.sv`](rtl/console.sv) | The terminal side: token FIFO, token-to-text table, JTAG UART, the tok/s line; reads and echoes keys, and starts each story |
| [`rtl/tokenizer.sv`](rtl/tokenizer.sv) | llama2.c's `encode()` in logic: typed text to tokens |
| [`rtl/top.sv`](rtl/top.sv) | Board top: PLL, reset, KEY0 and the random count, LEDs |
| [`sim/`](sim/) | Verilator testbenches: `tb.cpp` checks the engine against the C model, `tok_tb.cpp` the tokenizer against llama2.c, `sys_tb` prints stories, `buttons.sh` types and presses KEY0 on the board top and checks what it prints |
| [`quartus/`](quartus/) | Quartus project and the three IP files (PLL, JTAG UART, Reset Release) |
| [`mem/`](mem/) | Memory images, `params.vh` and `tokenizer.vh`, written by `fxmodel.c`; `prompts.txt` lists the 512 prompts |

## Credits

The model and the C code this builds on are Andrej Karpathy's:
[llama2.c](https://github.com/karpathy/llama2.c) and the
[tinyllamas](https://huggingface.co/karpathy/tinyllamas) `stories260K`
checkpoint, both MIT licensed. `fxmodel.c` includes llama2.c's `run.c` for the
float reference; the build script downloads both.

Small transformers have been built in FPGA logic before (microGPT-style
designs with a few thousand parameters). We didn't find a logic-only TinyStories
model, but we haven't searched exhaustively.
