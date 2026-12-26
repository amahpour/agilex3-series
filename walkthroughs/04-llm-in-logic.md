# Walkthrough 4 — A language model in pure logic

This walkthrough builds a language model out of FPGA logic: no processor, no
software. It takes Andrej Karpathy's 260K-parameter TinyStories model, turns it
into integer arithmetic, checks the hardware against a C model in simulation,
and runs it on the board. At 100 MHz it writes about 16,000 tokens a second,
and you can type your own prompts into it.

Every block of output is real, captured on 2026-12-24 and 2026-12-25. Long outputs are trimmed
where marked with `…`.

## What you need

- Everything from [walkthrough 1](01-first-designs.md): the board, Quartus Prime
  Pro 26.3, and the udev rule.
- `gcc`, `git` and `curl`. With Verilator 5 installed too, the build checks the
  hardware in simulation before it compiles.
- About 5 minutes for a compile.

You don't need Part 2. The Nios V processor isn't involved here, so nothing
needs to be built first.

---

## Step 1 — Turn the model into integers

The model, `stories260K`, is a small Llama-style transformer trained on
children's stories: 5 layers, 8 attention heads, a 512-token vocabulary.
llama2.c runs it in floating point. Hardware wants integers, so the first step
is an integer version of the model in C, [`part4/model/fxmodel.c`](../part4/model/fxmodel.c).
It does exactly what the hardware will do, bit for bit:

- **Weights** become 12-bit integers, with one scale factor per row.
- **Activations** become fixed point: 32 bits between layers, 16 bits going
  into each matrix multiply.
- **`exp`, `1/√x`, `1/x` and the sigmoid** become lookup tables.

From the root of this repo:

```bash
part4/build.sh sim
```

This clones llama2.c, downloads the model, builds the C model, and writes the
memory images the hardware loads (`part4/mem/`), including the 512 built-in
prompts, listed in `part4/mem/prompts.txt`, and the tables the tokenizer uses
to turn typed text into tokens. Then it compares the
integer model with the float one on the four hand-written prompts:

```
tokenizer: 165 pairs merge, 61 x 66 table
wrote memory files to mem (longest token 7 bytes)
=== prompt 0 "Once upon a time": 5 prompt tokens
teacher-forced top-1 agreement with float: 251/251 (100.0%), first miss at pos -1
free-running: same tokens as float for 256 of 256 positions
…
=== prompt 3 "One day, a girl named Sue found a box": 19 prompt tokens
teacher-forced top-1 agreement with float: 170/170 (100.0%), first miss at pos -1
free-running: same tokens as float for 189 of 189 positions
overall teacher-forced agreement: 854/854 (100.00%)
```

Two checks:

- **Teacher-forced:** at every position, given the float model's story so far,
  do both models pick the same next token? Yes, at all 854 positions.
- **Free-running:** let each model write its own story. They're identical.
  (Stories stop early when the model ends them.)

Why 12-bit weights and not 8: with 8 bits, 98.6% of tokens matched and the
stories drifted after a sentence or two.

## Step 2 — Check the hardware in simulation

The same command goes on to build the hardware, [`part4/rtl/`](../part4/rtl/),
with Verilator and run it against the C model:

```
built sim/obj/vtb, sim/obj_tok/vtok and sim/obj_sys/vsys
prompt 0: PASS: bit-exact with the C model
prompt 1: PASS: bit-exact with the C model
prompt 2: PASS: bit-exact with the C model
prompt 3: PASS: bit-exact with the C model
prompt 77: PASS: bit-exact with the C model
prompt 469: PASS: bit-exact with the C model
typed prompt 1: PASS: bit-exact with the C model
typed prompt 2: PASS: bit-exact with the C model
tokenizer: PASS: same tokens as llama2.c
```

Prompts 77 and 469 are two of the 508 built ones: "Once upon a time, a happy
cat saw a rainbow" and "One day, a big lion met a new friend". The two typed
prompts reach the engine the way the board's tokenizer hands them over: "The
cat sat on the mat", and a 62-character jumble that makes 60 tokens. The last
line types 3,000 strings into the tokenizer and compares its tokens with the
ones llama2.c's own `encode()` makes. The whole run takes about 20 seconds. To see what the testbench checks, run it
on one prompt (the parentheses keep you in the root of the repo):

```bash
(cd part4 && sim/obj/vtb 0 deps/trace_p0.txt | tail -4)
```

```
tokens: hw 256, model 256, identical prefix 256
vectors checked: 11776, mismatches: 0
cycles: 1602565 total; timed 1597576 cycles for 255 tokens = 6265 cycles/token -> 15962 tok/s at 100 MHz
PASS: bit-exact with the C model
```

It compares the hardware with the C model after every step of every layer
(the attention inputs, the attention output, the feed-forward layer, the
residual stream, the chosen token): 11,776 vectors in one story, all identical.
It also counts clock cycles, so you know the speed before you compile.

Another testbench, `sim/obj_sys/vsys`, adds the part that prints the story,
and shows exactly what the board will send:

```
Prompt: Once upon a time
Once upon a time, there was a little girl named Lily. She loved to play outside in the park. …

achieved tok/s: 15961
(255 tokens in 1597576 clock cycles at 100 MHz, 6265 cycles per token)
```

## Step 3 — How the hardware works

The design is one datapath that's reused for every step of the model:

- **64 multipliers and an adder tree.** Each clock, 64 weights (one 768-bit
  word from on-chip RAM) meet the current input vector. The tree has a tap
  after 8 products and another after 64, so the same hardware computes a row
  of a weight matrix, the attention scores of all 8 heads at once, or a sum of
  squares for RMSNorm.
- **A sequencer.** A state machine walks the model, phase by phase: embedding;
  then, for each of the 5 layers, RMSNorm, q/k/v, attention, the output
  projection, RMSNorm, the feed-forward layer; then the classifier and argmax.
- **A tokenizer.** A typed prompt becomes tokens the way llama2.c's `encode()`
  makes them: one token per character, then, over and over, merge the adjacent
  pair whose merged token scores best. Two small tables say which pairs merge.
- **Everything stays on the chip.** The weights (3.2 Mbit as 12-bit integers),
  the key/value cache for 256 tokens, the lookup tables, the 512 prompts and
  the tokenizer's tables use 344 of the 353 RAM blocks.

The [Part 4 README](../part4/README.md) has a block diagram and the numeric
formats.

## Step 4 — Compile and run

```bash
part4/build.sh
```

With no argument it repeats steps 1 and 2 (a few seconds), compiles (about 5
minutes), programs the board and opens the terminal. After that,
`part4/build.sh program` reloads the last build without compiling. The compile
ends with:

```
Info (24095): Timing requirements were met
…
Info (21793): Quartus Prime Full Compilation was successful. 0 errors, 26 warnings
```

The design uses half the logic and nearly all the on-chip RAM:

```
Logic utilization (in ALMs) : 25,451 / 45,800 ( 56 % )
Total RAM Blocks : 344 / 353 ( 97 % )
Total DSP Blocks : 45 / 184 ( 24 % )
```

Three of the warnings are critical warning 127004, one for each lookup table
whose depth isn't a power of two. Quartus pads the table and the extra entries
are never read, so they're safe to ignore.

A story starts as soon as the board is programmed. `juart-terminal` prints it:

```
juart-terminal: connected to hardware target using JTAG UART on cable
juart-terminal: "Atum A3 Nano [1-11.2-iface0]", device 1, instance 0
juart-terminal: (Use the IDE stop button or Ctrl-C to terminate)

Prompt: Once upon a time
Once upon a time, there was a little girl named Lily. She loved to play outside in the park. One day, she saw a big, red ball. She wanted to play with it, but it was too high.
Lily's mom said, "Lily, let's go to the park." Lily was sad and didn't know what to do. She said, "I want to play with your ball, but I can't find it."
Lily was sad and didn't know what to do. She said, "I'm sorry, Lily. I didn't know what to do."
Lily didn't want to help her mom, so she said, "I'm sorry, mom. I didn't know what to do." Her mom said, "Don't worry, Lily. We can help you.

achieved tok/s: 15961
(255 tokens in 1597576 clock cycles at 100 MHz, 6265 cycles per token)
```

The `Prompt:` line shows what the model was given, and the story continues it.
The board's story is identical to the simulation's, and to llama2.c's on a PC.
After the story the board prints `Prompt:` again and waits for you. Leave the
terminal open for the next step.

## Step 5 — Try it

At `Prompt:`, type a prompt and press Enter:

```
Prompt: The FPGA wanted to tell a story.
The FPGA wanted to tell a story. Every day, she would go to the park with her mom. She saw a big box with a big box. She wanted to see what was inside.
One day, Fluffy went to the park. …

achieved tok/s: 15961
(255 tokens in 1597576 clock cycles at 100 MHz, 6265 cycles per token)
```

The board echoes what you type, because `juart-terminal` doesn't, and
Backspace works; arrow keys are ignored. A prompt can be up to 62 characters,
and the board ignores keys past that. When you press Enter, the tokenizer in
the logic turns your text into tokens, the same ones llama2.c's `encode()`
makes, and the engine starts. The story begins with your prompt, because
llama2.c prints the prompt as part of the story too, and it's the same story
llama2.c writes on a PC.

The speed is exactly the first story's. Every story that runs to 256 tokens
takes the same number of clock cycles, whatever the words, because the
hardware does the same work for every token. A story the model ends early is
shorter, and its average is a little faster.

Or press KEY0. The board picks one of its 512 built-in prompts at random,
prints it after `Prompt:`, and writes a story from it:

```
Prompt: One day, a big lion met a new friend
One day, a big lion met a new friend named Jack. Jack was very excited to play with his friends. …

achieved tok/s: 16142
(241 tokens in 1492996 clock cycles at 100 MHz, 6195 cycles per token)
```

Each prompt always gives the same story, because the model always takes the
most likely next word; a different prompt gives a different story. Press
Ctrl-C to leave the terminal.

The LEDs show what the design is doing: LED2 blinks as a heartbeat and LED3
lights once a story has finished. LED0 (the engine thinking) and LED1 (a story
under way, until `Prompt:` comes back) are on for only milliseconds per story,
so they just flicker.

The text isn't lost if the terminal isn't open: it waits on the chip until
`juart-terminal` connects. Until then LED1 stays lit, and the board takes no
new prompt, because a new story starts only once the last one has gone out.

## How fast is that?

| Where it runs | Tokens per second |
|---|---|
| This design: pure logic at 100 MHz | 15,961 |
| One core of an Intel Core Ultra 7 265 (llama2.c, float, `gcc -O2`) | 8,793 |
| Part 2's Nios V processor, on the same chip (llama2.c, float) | 10.2 |

The processor needs about 10 million clock cycles per token. The logic needs
about 6,000, because it does 64 multiply-adds every clock and nothing else: no
instructions to fetch, no cache misses, no loop overhead.

## Troubleshooting

| Problem | Fix |
|---|---|
| `part4/build.sh sim` says Verilator isn't installed | The simulation is optional. Install Verilator 5 to run it, or go straight to `part4/build.sh`. |
| `juart-terminal` connects but prints nothing | The story and `Prompt:` already went to an earlier terminal. Type a prompt and press Enter, or press KEY0. If another `juart-terminal` is still open, close it, because only one can connect. |
| Arrow keys don't move the cursor | The line can only be edited with Backspace; the board skips arrow keys. |
| The story stops mid-sentence | That's the 256-token limit, the same as llama2.c's default. |
