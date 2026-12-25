#!/usr/bin/env python3
"""Turn llama2.c's run.c (or runq.c) into a bare-metal Nios V program.

The model and tokenizer are linked into the ELF (see blobs.S), so the file and
mmap code is swapped for reads from memory. Everything else is untouched.
usage: port_llama2c.py <run.c> <out.c>
"""
import re, sys
src = open(sys.argv[1]).read()

def sub(pattern, repl, count=1, flags=re.S):
    global src
    new, n = re.subn(pattern, repl, src, count=count, flags=flags)
    if n == 0:
        sys.exit(f"pattern not found: {pattern[:60]}")
    src = new

# headers: drop the POSIX file/mmap ones, add HAL ticks
sub(r'#include <fcntl.h>\n#if defined _WIN32.*?#endif\n',
    '#include <sys/types.h>\n#include <sys/alt_alarm.h>\n'
    'extern const unsigned char g_model[], g_model_end[];\n'
    'extern const unsigned char g_tok[], g_tok_end[];\n')

# checkpoint: point straight at the linked-in copy
if 'ak42' in src or '0x616b3432' in src:          # runq.c, int8 (version 2) format
    sub(r'(void read_checkpoint\(char\* checkpoint, Config\* config, TransformerWeights\* weights,\s*int\* fd, float\*\* data, ssize_t\* file_size\) \{).*?\n\}\n',
        r'''\1
    const unsigned char *h = g_model;
    if (*(const uint32_t*)h != 0x616b3432) { fprintf(stderr, "Bad magic number\\n"); exit(EXIT_FAILURE); }
    if (*(const int*)(h + 4) != 2) { fprintf(stderr, "Bad version\\n"); exit(EXIT_FAILURE); }
    memcpy(config, h + 8, sizeof(Config));
    uint8_t shared_classifier = h[8 + sizeof(Config)];
    memcpy(&GS, h + 8 + sizeof(Config) + 1, sizeof(int));
    *file_size = g_model_end - g_model;
    *fd = -1;
    *data = (float*)g_model;
    memory_map_weights(weights, config, (void*)(h + 256), shared_classifier);
}
''')
    # the float copy of the embedding table would need vocab*dim*4 bytes (37 MB
    # for stories15M); dequantize the one row each token needs instead
    sub(r'    // dequantize token embedding table\n    w->token_embedding_table = malloc\(p->vocab_size \* p->dim \* sizeof\(float\)\);\n    dequantize\(w->q_tokens, w->token_embedding_table, p->vocab_size \* p->dim\);\n',
        '    w->token_embedding_table = NULL; // rows are dequantized on demand in forward()\n')
    sub(r'    memcpy\(x, w->token_embedding_table \+ token\*dim, dim \* sizeof\(float\)\);',
        '    for (int i = 0; i < dim; i++) { int k = token*dim + i; x[i] = w->q_tokens->q[k] * w->q_tokens->s[k / GS]; }')
else:                                             # run.c, float format
    sub(r'(void read_checkpoint\(char\* checkpoint, Config\* config, TransformerWeights\* weights,\s*int\* fd, float\*\* data, ssize_t\* file_size\) \{).*?\n\}\n',
        r'''\1
    memcpy(config, g_model, sizeof(Config));
    int shared_weights = config->vocab_size > 0 ? 1 : 0;
    config->vocab_size = abs(config->vocab_size);
    *file_size = g_model_end - g_model;
    *fd = -1;
    *data = (float*)g_model;
    float* weights_ptr = *data + sizeof(Config)/sizeof(float);
    memory_map_weights(weights, config, weights_ptr, shared_weights);
}
''')
sub(r'    if \(t->data != MAP_FAILED\) \{ munmap\(t->data, t->file_size\); \}\n    if \(t->fd != -1\) \{ close\(t->fd\); \}\n', '')

# tokenizer: read from the linked-in copy
sub(r'    FILE \*file = fopen\(tokenizer_path, "rb"\);.*?    fclose\(file\);\n',
    '''    const unsigned char *p = g_tok;
    memcpy(&t->max_token_length, p, sizeof(int)); p += sizeof(int);
    int len;
    for (int i = 0; i < vocab_size; i++) {
        memcpy(t->vocab_scores + i, p, sizeof(float)); p += sizeof(float);
        memcpy(&len, p, sizeof(int)); p += sizeof(int);
        t->vocab[i] = (char *)malloc(len + 1);
        memcpy(t->vocab[i], p, len); p += len;
        t->vocab[i][len] = '\\\\0';
    }
''')

# time: the Nios V machine timer, through the HAL tick counter
sub(r'    struct timespec time;\n    clock_gettime\(CLOCK_REALTIME, &time\);\n    return time.tv_sec \* 1000 \+ time.tv_nsec / 1000000;\n',
    '    return (long)((long long)alt_nticks() * 1000 / alt_ticks_per_second());\n')

# main: no command line on the board, settings come from -D flags
sub(r'    // poor man\'s C argparse.*?        else \{ error_usage\(\); \}\n    \}\n',
    '''    checkpoint_path = "linked-in";
    temperature = LLM_TEMPERATURE;
    steps = LLM_STEPS;
    prompt = LLM_PROMPT;
    rng_seed = 42;
''')
open(sys.argv[2], 'w').write(src)
print("wrote", sys.argv[2])

# FPGA-style speedup (runq only): with -DLLM_DOT4 the inner int8 loop uses the
# ci_dot4 custom instruction (custom-0 opcode): four int8 multiply-adds per instruction.
if 'ival += ((int32_t) x->q[j + k]) * ((int32_t) w->q[in + j + k]);' in src:
    src = src.replace('''            for (int k = 0; k < GS; k++) {
                ival += ((int32_t) x->q[j + k]) * ((int32_t) w->q[in + j + k]);
            }
''', '''#ifdef LLM_DOT4
            const uint32_t *xa = (const uint32_t*)(x->q + j), *wa = (const uint32_t*)(w->q + in + j);
            for (int k = 0; k < GS / 4; k++) {
                int32_t r;
                // the trailing nop absorbs the extra cycle of `done` (see ci_dot4.v)
                __asm__ volatile(".insn r CUSTOM_0, 0, 0, %0, %1, %2\\n nop" : "=r"(r) : "r"(xa[k]), "r"(wa[k]));
                ival += r;
            }
#else
            for (int k = 0; k < GS; k++) {
                ival += ((int32_t) x->q[j + k]) * ((int32_t) w->q[in + j + k]);
            }
#endif
''')
    open(sys.argv[2], 'w').write(src)
    print("added LLM_DOT4 path")
