# A language model on the Nios V

Andrej Karpathy's [llama2.c](https://github.com/karpathy/llama2.c) running
bare-metal on Part 2's Nios V/g, with his TinyStories models. This is the
"before" for [Part 4](../../../part4/), where the same model runs as pure logic.

```bash
part2/sw/llm/llm.sh float     # stories260K, float
part2/sw/llm/llm.sh int8      # stories260K, int8
part2/build.sh dot4           # hardware with the custom instruction, then:
part2/sw/llm/llm.sh dot4      # stories260K, int8 on the custom instruction
part2/sw/llm/llm.sh 15m       # stories15M (17 MB), int8 on the custom instruction
```

Each one downloads what it needs (llama2.c at a pinned commit, the model from
Hugging Face), builds the program with the model linked in, loads the FPGA and
the program, and prints the story and llama2.c's own `achieved tok/s` line.

## Results

Greedy decoding, prompt "Once upon a time", Nios V/g at 100 MHz.

| Model | Format | Software | With `ci_dot4` |
|---|---|---|---|
| stories260K | float32 | 10.2 tok/s | n/a |
| stories260K | int8 (groups of 4) | 6.2 tok/s | 6.9 tok/s |
| stories15M | int8 (groups of 32), 17 MB | 0.43 tok/s | **0.69 tok/s (1.6×)** |

The stories15M numbers come from one compile of the hardware. Another compile
of the same design ran the custom-instruction version at 0.66 tok/s, about 5%
slower. The stories260K numbers didn't change between compiles: that model runs
mostly from the caches, while stories15M streams from SDRAM.

The float story is identical to llama2.c's on a PC. The int8 story matches
llama2.c's int8 version (`runq.c`) on a PC except for the last five words, where
a tiny floating-point difference between the two machines tips one choice the
other way. With the custom instruction, the output is byte-for-byte the same
as without.

int8 is slower than float for stories260K on this CPU, which has a
floating-point unit. int8's advantage is size: stories15M is 17 MB as int8
instead of 58 MB, so it loads over JTAG in about 25 seconds.

## How the port works

[`port_llama2c.py`](port_llama2c.py) turns llama2.c's `run.c` (or `runq.c`) into
`llm.c` (`llmq.c`) with a few text substitutions:

- The model and tokenizer are linked into the program ([`blobs.S`](blobs.S))
  instead of read from files.
- The timer comes from the HAL, and the prompt and step count are fixed at
  build time, because there's no command line.
- In `runq.c`, each token's embedding row is converted to float when it's
  needed, instead of converting the whole table up front (37 MB for
  stories15M). The `ci_dot4` inner loop is added too, used only with
  `-DLLM_DOT4`.

The model code itself is Karpathy's, unchanged.
[`quantize_v2.py`](quantize_v2.py) makes the int8 checkpoints `runq.c` reads,
without PyTorch.

## The custom instruction

[`ci_dot4`](../../ci_dot4/ci_dot4.v) multiplies four pairs of int8 values and
adds the products, in one instruction. The int8 inner loop in `llmq.c` uses it
when built with `-DLLM_DOT4`. It adds one DSP block and a handful of ALMs
(6,839 instead of 6,831).

[`bench.c`](bench.c) shows where the time goes: about 11 to 13 CPU cycles per
multiply-add in software with the data in cache, and about 18 MB/s streaming
from SDRAM. With `ci_dot4`, stories15M is close to that memory limit, so the
next speed-up would come from the memory path, not more arithmetic.

## Two CPU issues found on the way

1. **Nios V/g (Quartus 26.3): an integer load followed directly by `fmv.w.x`
   on the loaded register puts the load's *address* in the float register.**
   It failed 10,000 times out of 10,000 in [`hazard.c`](hazard.c). With one
   instruction in between it still fails now and then; with two, it never
   did. newlib's `powf(x, 0)` contains exactly this sequence, and llama2.c's
   RoPE calls it every token, so the story turned to gibberish after the first
   word. [`niosv_fixes.c`](niosv_fixes.c) works around it, and
   [`../scan_fmv_hazard.py`](../scan_fmv_hazard.py) lists any remaining sites
   in a program (`build_llm.sh` runs it). It still reports one, in
   `__ieee754_powf`: that's the `y == 0` path the wrapper now skips.
2. **A custom instruction that raises `done` in the same cycle hangs the
   CPU**, so hard that the debugger can't halt it. The core sets a pending flag
   while the instruction waits and only clears it on a later `done`.
   Registering `done` fixes it; [`citest.c`](citest.c) checks 100,000 random
   operands and that the next instruction isn't disturbed.

## Files

| File | What it is |
|---|---|
| [`llm.sh`](llm.sh) | One command per experiment |
| [`build_llm.sh`](build_llm.sh) | Builds one program: source, model, tokenizer, options |
| [`port_llama2c.py`](port_llama2c.py) | `run.c`/`runq.c` to bare-metal Nios V |
| [`quantize_v2.py`](quantize_v2.py) | Float checkpoint to int8 (`runq.c` format) |
| [`blobs.S`](blobs.S) | Links the model and tokenizer into the program |
| [`niosv_fixes.c`](niosv_fixes.c) | `powf` wrapper for the load/`fmv.w.x` hazard |
| [`bench.c`](bench.c), [`citest.c`](citest.c), [`hazard.c`](hazard.c) | Benchmark, custom instruction test, hazard test |

llama2.c and the tinyllamas models are MIT licensed, © Andrej Karpathy. They're
downloaded at build time, not stored here.
