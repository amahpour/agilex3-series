// fxmodel.c - bit-exact integer model of the logic-only stories260K engine.
//
// Every number the hardware computes is defined here, using only integer
// arithmetic, so the Verilog can be checked against it bit for bit. The same
// program quantizes the float model, writes the memory files the hardware
// loads, and compares the integer model's story with llama2.c's float one.
//
//   gcc -O2 -I <llama2.c dir> -o fxmodel fxmodel.c -lm
//   ./fxmodel stories260K.bin tok512.bin [-w memdir] [-t trace.txt] [-p prompt# | -P "typed prompt"]
//   ./fxmodel stories260K.bin tok512.bin -e strings.txt   (llama2.c's tokens for each line)
//
// Numerics (see ../README.md for the why):
//   weights      int12, one scale per row (16-bit mantissa + exponent); the
//                RMSNorm gains, 1/sqrt(head_size) and log2(e) are folded in
//   residual x   int32, 16 fractional bits
//   matmul input int16 block floating point (one shift per vector)
//   q, k, v      int16, fixed format per layer (calibrated)
//   softmax      base 2, 10-bit fraction, 2^-f lookup table
//   rsqrt, 1/x,  lookup tables
//   sigmoid
//   rope         cos/sin table, Q1.14

#define main llama2c_main
#include "run.c"
#undef main
#include <stdint.h>
#include <assert.h>

enum { DIM = 64, HID = 172, HIDP = 192, NL = 5, NH = 8, NKV = 4, HS = 8, KVD = 32, VOC = 512, KVMUL = 2 };
#ifndef MAXPOS
#define MAXPOS 256
#endif
enum { FX = 16, FH = 16, FE = 10, RSF = 9, SIGF = 7, SIGN = 32 << SIGF, WQMAX = 2047 };
enum { ROWS_L = 600, WORDS_L = 728 };
enum { W_QKV = 0, W_WO = 128, W_W13 = 192, W_W2 = 536 };  // word offsets in a layer
enum { S_QKV = 0, S_WO = 128, S_W13 = 192, S_W2 = 536 };  // row (scale) offsets in a layer
enum { W_CLS = NL * WORDS_L, S_CLS = NL * ROWS_L };
enum { NWORDS = W_CLS + VOC, NROWS = S_CLS + VOC };
// slot NPROMPT holds a typed prompt: up to TYPED_CHARS characters, TYPED_MAX tokens (rtl/tokenizer.sv)
enum { NPROMPT = 512, PROMPT_MAX = 32, NCAL = 4, NSLOT = NPROMPT + 1, TYPED_CHARS = 62, TYPED_MAX = 64 };

// KEY0 picks one of these at random. Prompt 0 is llama2.c's default, the story
// at power-up; 0-3 are hand-written, and the rest are built from three pieces:
// "<opening> <who> <what>", 2 x 16 x 16 combinations.
static const char *FIXED[NCAL] = {
    "Once upon a time",
    "Tom and Lily went to the park",
    "The little dog was sad because",
    "One day, a girl named Sue found a box",
};
static const char *OPENING[2] = {"Once upon a time,", "One day,"};
static const char *WHO[16] = {
    "a little girl named Lily", "a boy named Tom", "a little dog", "a big bear", "a happy cat", "a small bird",
    "a girl named Sue", "a boy named Ben", "a funny frog", "a little fish", "a kind mom", "an old man",
    "a tiny bunny", "a big lion", "a shy duck", "a red car",
};
static const char *WHAT[16] = {
    "found a box", "lost a ball", "saw a big tree", "wanted to fly", "made a cake", "met a new friend",
    "went to the beach", "heard a loud noise", "found a shiny key", "climbed a hill", "had a bad dream",
    "got a new toy", "played in the mud", "saw a rainbow", "wanted a cookie", "found a little egg",
};
static char PROMPTS[NSLOT][96];
static void make_prompts(void) {
    for (int p = 0; p < NPROMPT; p++) {
        if (p < NCAL) snprintf(PROMPTS[p], sizeof PROMPTS[p], "%s", FIXED[p]);
        else snprintf(PROMPTS[p], sizeof PROMPTS[p], "%s %s %s", OPENING[(p >> 8) & 1], WHO[(p >> 4) & 15], WHAT[p & 15]);
    }
}

typedef struct {
    int16_t w[NWORDS][64];     // weight words: 64 x int12 per word
    uint16_t sm[NROWS];        // row scale mantissa, [2^15, 2^16)
    uint8_t se[NROWS];         // row scale exponent: scale = sm * 2^-se
    int16_t emb[VOC][DIM];     // token embeddings, f_emb fractional bits
    int f_emb, se_base;
    int f_q[NL], f_k[NL], f_v[NL];
    uint16_t lut_exp2[1 << FE];
    uint16_t lut_rsqrt[3 << RSF];
    uint16_t lut_recip[1024];
    uint16_t lut_sig[SIGN];
    int16_t rope_cos[MAXPOS][4], rope_sin[MAXPOS][4];
    uint32_t eps_term[32];
    int prompt[NSLOT][TYPED_MAX], nprompt[NSLOT];
} FxModel;
static FxModel M;

typedef struct {
    int32_t x[DIM];
    int16_t kc[NL][MAXPOS][KVD], vc[NL][MAXPOS][KVD];
} FxState;
static FxState S;

// range checks, reported at the end so the hardware widths can be sized
static int t_min = 99, t_max = -99, sh_max = 0, sat_qkv = 0, sat_x = 0, sat_h = 0;
static int64_t acc_max = 0;

// ------------------------------------------------------------------ helpers
static int nbits64(uint64_t v) { return v ? 64 - __builtin_clzll(v) : 0; }
static int64_t sat(int64_t v, int bits, int *flag) {
    int64_t mx = ((int64_t)1 << (bits - 1)) - 1, mn = -mx - 1;
    if (v > mx) { if (flag) (*flag)++; return mx; }
    if (v < mn) { if (flag) (*flag)++; return mn; }
    return v;
}
// arithmetic right shift with round-half-up
static int64_t rnd_shr(int64_t p, int t) {
    assert(t >= 0 && t < 62);
    return t ? (p + ((int64_t)1 << (t - 1))) >> t : p;
}

// block floating point: n int32 -> int16 sharing one right shift
static int bfp(const int32_t *in, int n, int16_t *q) {
    uint32_t orv = 0;
    for (int i = 0; i < n; i++) orv |= (uint32_t)(in[i] < 0 ? -(int64_t)in[i] : in[i]);
    int nb = nbits64(orv), sh = nb > 15 ? nb - 15 : 0;
    if (sh > sh_max) sh_max = sh;
    for (int i = 0; i < n; i++) q[i] = (int16_t)sat(rnd_shr(in[i], sh), 16, NULL);
    return sh;
}

static int64_t dot(const int16_t *w, const int16_t *x, int n) {
    int64_t a = 0;
    for (int j = 0; j < n; j++) a += (int32_t)w[j] * x[j];
    return a;
}

// output stage: y = acc * (row scale) * (norm scale r = rm * 2^-re), in f_out fractional bits
static int64_t ostage(int64_t acc, int row, uint32_t rm, int re, int fx_in, int f_out) {
    uint64_t m = ((uint64_t)M.sm[row] * rm + 32768) >> 16;
    int t = M.se[row] + re + fx_in - f_out - 16;
    if (t < t_min) t_min = t;
    if (t > t_max) t_max = t;
    int64_t a = acc < 0 ? -acc : acc;
    if (a > acc_max) acc_max = a;
    return rnd_shr(acc * (int64_t)m, t);
}

// RMSNorm without the per-element multiply: 1/rms as rm * 2^-re
static void norm(const int16_t *xq, int sh, uint32_t *rm, int *re) {
    uint64_t ss = 0;
    for (int i = 0; i < DIM; i++) ss += (int64_t)xq[i] * xq[i];
    uint64_t v = ss + M.eps_term[sh];
    int p = nbits64(v) - 1, k = p >> 1, s = 2 * k - RSF;
    uint64_t mant = s >= 0 ? v >> s : v << -s;  // [2^RSF, 4 * 2^RSF)
    *rm = M.lut_rsqrt[mant - (1 << RSF)];
    *re = 13 + k + sh - FX;
}

static void rope(int16_t *v, int n, int pos) {
    for (int i = 0; i < n; i += 2) {
        int j = (i % HS) / 2;
        int64_t c = M.rope_cos[pos][j], s = M.rope_sin[pos][j];
        int64_t a = v[i] * c - v[i + 1] * s, b = v[i] * s + v[i + 1] * c;
        v[i] = (int16_t)sat(rnd_shr(a, 14), 16, &sat_qkv);
        v[i + 1] = (int16_t)sat(rnd_shr(b, 14), 16, &sat_qkv);
    }
}

static void attention(int l, int pos, const int16_t *q, int16_t *out) {
    static int32_t sc[NH][MAXPOS];
    int32_t mx[NH];
    int ssh = M.f_q[l] + M.f_k[l] - FE;
    for (int t = 0; t <= pos; t++)
        for (int h = 0; h < NH; h++) {
            int64_t s = 0;
            for (int d = 0; d < HS; d++) s += (int32_t)q[h * HS + d] * S.kc[l][t][(h / KVMUL) * HS + d];
            int32_t v = (int32_t)sat(s >> ssh, 24, NULL);
            sc[h][t] = v;
            if (t == 0 || v > mx[h]) mx[h] = v;
        }
    int64_t o[DIM] = {0};
    uint32_t sum[NH] = {0};
    for (int t = 0; t <= pos; t++)
        for (int h = 0; h < NH; h++) {
            uint32_t dd = (uint32_t)(mx[h] - sc[h][t]);
            uint32_t n = dd >> FE, f = dd & ((1 << FE) - 1);
            uint32_t p = n >= 16 ? 0 : (uint32_t)M.lut_exp2[f] >> n;
            sum[h] += p;
            for (int d = 0; d < HS; d++) o[h * HS + d] += (int64_t)p * S.vc[l][t][(h / KVMUL) * HS + d];
        }
    for (int h = 0; h < NH; h++) {
        int e = nbits64(sum[h]) - 1;  // >= 15: the largest score contributes 2^15
        uint32_t ms = sum[h] >> (e - 15);
        uint32_t rc = M.lut_recip[(ms >> 5) & 1023];
        for (int d = 0; d < HS; d++) {
            int64_t o1 = (o[h * HS + d] + ((int64_t)1 << (e - 1))) >> e;
            out[h * HS + d] = (int16_t)sat((o1 * rc + 32768) >> 16, 16, &sat_qkv);
        }
    }
}

static int32_t act(int32_t h1, int32_t h3) {
    int32_t idx = (h1 >> (FH - SIGF)) + SIGN / 2;
    if (idx < 0) idx = 0;
    if (idx > SIGN - 1) idx = SIGN - 1;
    int64_t s = ((int64_t)h1 * M.lut_sig[idx] + 32768) >> 16;
    return (int32_t)sat((s * h3 + ((int64_t)1 << (FH - 1))) >> FH, 32, &sat_h);
}

// one forward pass; returns the argmax token. tr: optional trace file
static int forward_fx(int token, int pos, FILE *tr) {
    int16_t xq[HIDP], q[DIM], k[KVD], v[KVD], att[DIM];
    int32_t hb[HIDP];
    uint32_t rm;
    int re, sh;
    for (int j = 0; j < DIM; j++) S.x[j] = (int32_t)M.emb[token][j] << (FX - M.f_emb);
    for (int l = 0; l < NL; l++) {
        int wb = l * WORDS_L, sb = l * ROWS_L;
        sh = bfp(S.x, DIM, xq);
        norm(xq, sh, &rm, &re);
        if (tr) fprintf(tr, "N1 %d %d sh=%d rm=%u re=%d\n", pos, l, sh, rm, re);
        for (int i = 0; i < 128; i++) {
            int64_t y = ostage(dot(M.w[wb + W_QKV + i], xq, DIM), sb + S_QKV + i, rm, re, FX - sh,
                               i < 64 ? M.f_q[l] : i < 96 ? M.f_k[l] : M.f_v[l]);
            int16_t yv = (int16_t)sat(y, 16, &sat_qkv);
            if (i < 64) q[i] = yv; else if (i < 96) k[i - 64] = yv; else v[i - 96] = yv;
        }
        rope(q, DIM, pos);
        rope(k, KVD, pos);
        memcpy(S.kc[l][pos], k, sizeof k);
        memcpy(S.vc[l][pos], v, sizeof v);
        if (tr) {
            fprintf(tr, "Q %d %d", pos, l);
            for (int i = 0; i < DIM; i++) fprintf(tr, " %d", q[i]);
            fprintf(tr, "\nK %d %d", pos, l);
            for (int i = 0; i < KVD; i++) fprintf(tr, " %d", k[i]);
            fprintf(tr, "\nV %d %d", pos, l);
            for (int i = 0; i < KVD; i++) fprintf(tr, " %d", v[i]);
            fprintf(tr, "\n");
        }
        attention(l, pos, q, att);
        if (tr) {
            fprintf(tr, "A %d %d", pos, l);
            for (int i = 0; i < DIM; i++) fprintf(tr, " %d", att[i]);
            fprintf(tr, "\n");
        }
        for (int i = 0; i < DIM; i++) {
            int64_t y = ostage(dot(M.w[wb + W_WO + i], att, DIM), sb + S_WO + i, 65536, 16, M.f_v[l], FX);
            S.x[i] = (int32_t)sat((int64_t)S.x[i] + y, 32, &sat_x);
        }
        if (tr) {
            fprintf(tr, "XA %d %d", pos, l);
            for (int i = 0; i < DIM; i++) fprintf(tr, " %d", S.x[i]);
            fprintf(tr, "\n");
        }
        sh = bfp(S.x, DIM, xq);
        norm(xq, sh, &rm, &re);
        if (tr) fprintf(tr, "N2 %d %d sh=%d rm=%u re=%d\n", pos, l, sh, rm, re);
        memset(hb, 0, sizeof hb);
        for (int i = 0; i < HID; i++) {
            int32_t h1 = (int32_t)sat(ostage(dot(M.w[wb + W_W13 + 2 * i], xq, DIM), sb + S_W13 + 2 * i, rm, re, FX - sh, FH), 32, &sat_h);
            int32_t h3 = (int32_t)sat(ostage(dot(M.w[wb + W_W13 + 2 * i + 1], xq, DIM), sb + S_W13 + 2 * i + 1, rm, re, FX - sh, FH), 32, &sat_h);
            hb[i] = act(h1, h3);
        }
        if (tr) {
            fprintf(tr, "H %d %d", pos, l);
            for (int i = 0; i < HID; i++) fprintf(tr, " %d", hb[i]);
            fprintf(tr, "\n");
        }
        int shh = bfp(hb, HIDP, xq);
        for (int i = 0; i < DIM; i++) {
            int64_t acc = 0;
            for (int c = 0; c < 3; c++) acc += dot(M.w[wb + W_W2 + 3 * i + c], xq + 64 * c, 64);
            int64_t y = ostage(acc, sb + S_W2 + i, 65536, 16, FH - shh, FX);
            S.x[i] = (int32_t)sat((int64_t)S.x[i] + y, 32, &sat_x);
        }
        if (tr) {
            fprintf(tr, "X %d %d", pos, l);
            for (int i = 0; i < DIM; i++) fprintf(tr, " %d", S.x[i]);
            fprintf(tr, "\n");
        }
    }
    sh = bfp(S.x, DIM, xq);
    int best = 0;
    int64_t lbest = 0;
    for (int i = 0; i < VOC; i++) {
        int64_t L = rnd_shr(dot(M.w[W_CLS + i], xq, DIM) * (int64_t)M.sm[S_CLS + i], M.se[S_CLS + i] - M.se_base);
        if (i == 0 || L > lbest) { best = i; lbest = L; }
    }
    if (tr) fprintf(tr, "ARG %d %d %lld\n", pos, best, (long long)lbest);
    return best;
}

// ------------------------------------------------------- float reference
// Copy of llama2.c's forward() that also records the ranges of q, k, v.
static double st_q[NL], st_k[NL], st_v[NL], st_emb;
static float *forward_stats(Transformer *T, int token, int pos) {
    Config *p = &T->config;
    TransformerWeights *w = &T->weights;
    RunState *s = &T->state;
    float *x = s->x;
    int dim = p->dim, kv_dim = KVD, kv_mul = KVMUL, hidden_dim = p->hidden_dim, head_size = HS;
    memcpy(x, w->token_embedding_table + token * dim, dim * sizeof(*x));
    for (int l = 0; l < p->n_layers; l++) {
        rmsnorm(s->xb, x, w->rms_att_weight + l * dim, dim);
        int loff = l * p->seq_len * kv_dim;
        s->k = s->key_cache + loff + pos * kv_dim;
        s->v = s->value_cache + loff + pos * kv_dim;
        matmul(s->q, s->xb, w->wq + l * dim * dim, dim, dim);
        matmul(s->k, s->xb, w->wk + l * dim * kv_dim, dim, kv_dim);
        matmul(s->v, s->xb, w->wv + l * dim * kv_dim, dim, kv_dim);
        for (int i = 0; i < dim; i += 2) {
            int head_dim = i % head_size;
            float freq = 1.0f / powf(10000.0f, head_dim / (float)head_size);
            float val = pos * freq, fcr = cosf(val), fci = sinf(val);
            int rotn = i < kv_dim ? 2 : 1;
            for (int vv = 0; vv < rotn; vv++) {
                float *vec = vv == 0 ? s->q : s->k;
                float v0 = vec[i], v1 = vec[i + 1];
                vec[i] = v0 * fcr - v1 * fci;
                vec[i + 1] = v0 * fci + v1 * fcr;
            }
        }
        for (int i = 0; i < dim; i++) st_q[l] = fmax(st_q[l], fabs(s->q[i] * M_LOG2E / sqrt(HS)));
        for (int i = 0; i < kv_dim; i++) {
            st_k[l] = fmax(st_k[l], fabs(s->k[i]));
            st_v[l] = fmax(st_v[l], fabs(s->v[i]));
        }
        for (int h = 0; h < p->n_heads; h++) {
            float *q = s->q + h * head_size, *att = s->att + h * p->seq_len;
            for (int t = 0; t <= pos; t++) {
                float *k = s->key_cache + loff + t * kv_dim + (h / kv_mul) * head_size;
                float score = 0.0f;
                for (int i = 0; i < head_size; i++) score += q[i] * k[i];
                att[t] = score / sqrtf(head_size);
            }
            softmax(att, pos + 1);
            float *xb = s->xb + h * head_size;
            memset(xb, 0, head_size * sizeof(float));
            for (int t = 0; t <= pos; t++) {
                float *v = s->value_cache + loff + t * kv_dim + (h / kv_mul) * head_size;
                for (int i = 0; i < head_size; i++) xb[i] += att[t] * v[i];
            }
        }
        matmul(s->xb2, s->xb, w->wo + l * dim * dim, dim, dim);
        for (int i = 0; i < dim; i++) x[i] += s->xb2[i];
        rmsnorm(s->xb, x, w->rms_ffn_weight + l * dim, dim);
        matmul(s->hb, s->xb, w->w1 + l * dim * hidden_dim, dim, hidden_dim);
        matmul(s->hb2, s->xb, w->w3 + l * dim * hidden_dim, dim, hidden_dim);
        for (int i = 0; i < hidden_dim; i++) {
            float val = s->hb[i];
            val *= (1.0f / (1.0f + expf(-val)));
            s->hb[i] = val * s->hb2[i];
        }
        matmul(s->xb, s->hb, w->w2 + l * dim * hidden_dim, hidden_dim, dim);
        for (int i = 0; i < dim; i++) x[i] += s->xb[i];
    }
    rmsnorm(x, x, w->rms_final_weight, dim);
    matmul(s->logits, x, w->wcls, p->dim, p->vocab_size);
    return s->logits;
}

// ----------------------------------------------------------- quantization
static void quant_row(const double *w, int n, int16_t *q, uint16_t *sm, uint8_t *se) {
    double mx = 0;
    for (int j = 0; j < n; j++) mx = fmax(mx, fabs(w[j]));
    double s = mx > 0 ? mx / WQMAX : 1.0;
    for (int j = 0; j < n; j++) {
        long v = lround(w[j] / s);
        q[j] = (int16_t)(v > WQMAX ? WQMAX : v < -WQMAX ? -WQMAX : v);
    }
    int e = 15 - (int)floor(log2(s));
    long m = lround(ldexp(s, e));
    if (m >= 65536) { m >>= 1; e--; }
    assert(m >= 32768 && m < 65536 && e >= 0 && e < 64);
    *sm = (uint16_t)m;
    *se = (uint8_t)e;
}

static void build_fx(Transformer *T) {
    Config *p = &T->config;
    TransformerWeights *w = &T->weights;
    assert(p->dim == DIM && p->hidden_dim == HID && p->n_layers == NL && p->n_heads == NH &&
           p->n_kv_heads == NKV && p->vocab_size == VOC);
    double row[HIDP];
    int16_t qr[HIDP];
    const double qsc = M_LOG2E / sqrt(HS);  // softmax in base 2, scores pre-divided by sqrt(head_size)
    for (int l = 0; l < NL; l++) {
        const float *g1 = w->rms_att_weight + l * DIM, *g2 = w->rms_ffn_weight + l * DIM;
        int wb = l * WORDS_L, sb = l * ROWS_L;
        for (int i = 0; i < 128; i++) {
            for (int j = 0; j < DIM; j++)
                row[j] = i < 64 ? w->wq[l * DIM * DIM + i * DIM + j] * g1[j] * qsc
                       : i < 96 ? w->wk[l * DIM * KVD + (i - 64) * DIM + j] * g1[j]
                                : w->wv[l * DIM * KVD + (i - 96) * DIM + j] * g1[j];
            quant_row(row, DIM, M.w[wb + W_QKV + i], &M.sm[sb + S_QKV + i], &M.se[sb + S_QKV + i]);
        }
        for (int i = 0; i < 64; i++) {
            for (int j = 0; j < DIM; j++) row[j] = w->wo[l * DIM * DIM + i * DIM + j];
            quant_row(row, DIM, M.w[wb + W_WO + i], &M.sm[sb + S_WO + i], &M.se[sb + S_WO + i]);
        }
        for (int i = 0; i < 2 * HID; i++) {
            const float *src = (i & 1 ? w->w3 : w->w1) + l * DIM * HID + (i >> 1) * DIM;
            for (int j = 0; j < DIM; j++) row[j] = src[j] * g2[j];
            quant_row(row, DIM, M.w[wb + W_W13 + i], &M.sm[sb + S_W13 + i], &M.se[sb + S_W13 + i]);
        }
        for (int i = 0; i < 64; i++) {
            for (int j = 0; j < HIDP; j++) row[j] = j < HID ? w->w2[l * HID * DIM + i * HID + j] : 0.0;
            quant_row(row, HIDP, qr, &M.sm[sb + S_W2 + i], &M.se[sb + S_W2 + i]);
            for (int c = 0; c < 3; c++) memcpy(M.w[wb + W_W2 + 3 * i + c], qr + 64 * c, 64 * sizeof(int16_t));
        }
    }
    M.se_base = 99;
    for (int i = 0; i < VOC; i++) {
        for (int j = 0; j < DIM; j++) row[j] = w->wcls[i * DIM + j] * w->rms_final_weight[j];
        quant_row(row, DIM, M.w[W_CLS + i], &M.sm[S_CLS + i], &M.se[S_CLS + i]);
        if (M.se[S_CLS + i] < M.se_base) M.se_base = M.se[S_CLS + i];
    }
    double emax = 0;
    for (int i = 0; i < VOC * DIM; i++) emax = fmax(emax, fabs(w->token_embedding_table[i]));
    M.f_emb = (int)floor(log2(32767.0 / emax));
    if (M.f_emb > FX) M.f_emb = FX;
    for (int i = 0; i < VOC; i++)
        for (int j = 0; j < DIM; j++) M.emb[i][j] = (int16_t)lround(ldexp(w->token_embedding_table[i * DIM + j], M.f_emb));
    st_emb = emax;
    for (int f = 0; f < (1 << FE); f++) M.lut_exp2[f] = (uint16_t)lround(32768.0 * exp2(-(double)f / (1 << FE)));
    for (int i = 0; i < (3 << RSF); i++) M.lut_rsqrt[i] = (uint16_t)lround(65536.0 / sqrt((i + (1 << RSF) + 0.5) / (1 << RSF)));
    for (int i = 0; i < 1024; i++) M.lut_recip[i] = (uint16_t)lround(2147483648.0 / (32768 + 32 * i + 16));
    for (int i = 0; i < SIGN; i++) {
        long s = lround(65536.0 / (1.0 + exp(-((i - SIGN / 2) + 0.5) / (1 << SIGF))));
        M.lut_sig[i] = (uint16_t)(s > 65535 ? 65535 : s);
    }
    for (int pos = 0; pos < MAXPOS; pos++)
        for (int j = 0; j < 4; j++) {
            double ang = pos * pow(10000.0, -(2.0 * j) / HS);
            M.rope_cos[pos][j] = (int16_t)lround(16384.0 * cos(ang));
            M.rope_sin[pos][j] = (int16_t)lround(16384.0 * sin(ang));
        }
    for (int sh = 0; sh < 32; sh++) M.eps_term[sh] = (uint32_t)lround(64.0 * 1e-5 * ldexp(1.0, 2 * (FX - sh)));
}

// ------------------------------------------------------------ generation
typedef struct { char buf[8192]; int n; } Text;
static void text_put(Text *t, char *piece) {  // same filter as llama2.c's safe_printf
    if (!piece || !piece[0]) return;
    if (!piece[1]) {
        unsigned char b = piece[0];
        if (!(isprint(b) || isspace(b))) return;
    }
    int len = strlen(piece);
    memcpy(t->buf + t->n, piece, len);
    t->n += len;
    t->buf[t->n] = 0;
}

static int gen_fx(Tokenizer *tok, int pr, int steps, int *toks, Text *out, FILE *tr) {
    int token = M.prompt[pr][0], pos = 0, next;
    toks[0] = token;
    memset(&S, 0, sizeof S);
    while (pos < steps) {
        int am = forward_fx(token, pos, tr);
        next = pos < M.nprompt[pr] - 1 ? M.prompt[pr][pos + 1] : am;
        if (tr) fprintf(tr, "NEXT %d %d\n", pos, next);
        pos++;
        if (next == 1) break;
        text_put(out, decode(tok, token, next));
        toks[pos] = next;
        token = next;
    }
    return pos;
}

static int gen_float(Transformer *T, Tokenizer *tok, int pr, int steps, int *toks, Text *out, int stats) {
    int token = M.prompt[pr][0], pos = 0, next;
    toks[0] = token;
    while (pos < steps) {
        float *lg = stats ? forward_stats(T, token, pos) : forward(T, token, pos);
        next = pos < M.nprompt[pr] - 1 ? M.prompt[pr][pos + 1] : sample_argmax(lg, VOC);
        pos++;
        if (next == 1) break;
        text_put(out, decode(tok, token, next));
        toks[pos] = next;
        token = next;
    }
    return pos;
}

// ------------------------------------------------------------ mem files
static FILE *fopen_mem(const char *dir, const char *name);

// The tables rtl/tokenizer.sv uses to do what llama2.c's encode() does. encode()
// starts with one token per character and then, again and again, merges the
// adjacent pair whose merged token has the best score. Here: which pairs merge
// at all. tokmap gives each token a row (as a pair's left token) and a column
// (as its right token), merges.hex holds the merged token for row x column.
static void write_tokenizer(const char *dir, Tokenizer *tok) {
    static int row[VOC], col[VOC], ea[1024], eb[1024], er[1024];
    static uint8_t tbl[4096];
    int nrow = 0, ncol = 0, ne = 0;
    for (int t = 0; t < VOC; t++) row[t] = col[t] = -1;
    for (int r = 0; r < VOC; r++) {
        char *s = tok->vocab[r], pre[64];
        int len = strlen(s);
        assert(len < 64 && str_lookup(s, tok->sorted_vocab, VOC) == r);  // no two tokens spell the same
        for (int k = 1; k < len; k++) {  // every way to spell token r as two tokens
            memcpy(pre, s, k);
            pre[k] = 0;
            int a = str_lookup(pre, tok->sorted_vocab, VOC), b = str_lookup(s + k, tok->sorted_vocab, VOC);
            if (a < 0 || b < 0) continue;
            assert(ne < 1024 && r >= 257);  // merged tokens are stored as r - 256, 0 for none
            ea[ne] = a, eb[ne] = b, er[ne++] = r;
            if (row[a] < 0) row[a] = nrow++;
            if (col[b] < 0) col[b] = ncol++;
        }
    }
    // the hardware merges the pair whose merged token has the lowest id, which
    // is right only if a lower id always has a higher score
    for (int i = 0; i < ne; i++)
        for (int j = 0; j < ne; j++)
            if (er[i] < er[j]) assert(tok->vocab_scores[er[i]] > tok->vocab_scores[er[j]]);
    assert(nrow <= 64 && ncol <= 128 && nrow * ncol <= 4096);
    for (int i = 0; i < ne; i++) tbl[row[ea[i]] * ncol + col[eb[i]]] = (uint8_t)(er[i] - 256);
    FILE *f = fopen_mem(dir, "tokmap.hex");  // {row valid, row[5:0], column valid, column[6:0]}
    for (int t = 0; t < VOC; t++)
        fprintf(f, "%04x\n", (row[t] >= 0 ? 0x4000 | row[t] << 8 : 0) | (col[t] >= 0 ? 0x80 | col[t] : 0));
    fclose(f);
    f = fopen_mem(dir, "merges.hex");  // address row * TZ_NCOL + column: merged token - 256, 0 for none
    for (int i = 0; i < 4096; i++) fprintf(f, "%02x\n", tbl[i]);
    fclose(f);
    f = fopen_mem(dir, "tokenizer.vh");
    fprintf(f, "// generated by fxmodel.c - do not edit\n");
    fprintf(f, "localparam logic [8:0] TZ_SPACE = 9'd%d;  // \" \": llama2.c puts it in front of the text\n",
            str_lookup(" ", tok->sorted_vocab, VOC));
    fprintf(f, "localparam int TZ_NCOL = %d;  // columns in merges.hex (%d rows, %d pairs merge)\n", ncol, nrow, ne);
    fprintf(f, "// the token for each character 0x20-0x7e, 0x20 in the low bits; a character the\n");
    fprintf(f, "// vocabulary doesn't have gets its byte's token, byte + 3\n");
    fprintf(f, "localparam logic [95*9-1:0] TZ_C2T = {");
    for (int c = 126; c >= 32; c--) {
        char s[2] = {(char)c, 0};
        int t = str_lookup(s, tok->sorted_vocab, VOC);
        fprintf(f, "9'd%d%s", t >= 0 ? t : c + 3, c > 32 ? (c % 12 == 0 ? ",\n    " : ", ") : "};\n");
    }
    fclose(f);
    fprintf(stderr, "tokenizer: %d pairs merge, %d x %d table\n", ne, nrow, ncol);
}

static FILE *fopen_mem(const char *dir, const char *name) {
    char path[1024];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "w");
    if (!f) { perror(path); exit(1); }
    return f;
}

static void write_mem(const char *dir, Tokenizer *tok) {
    FILE *f = fopen_mem(dir, "weights.hex");  // 768-bit words, lane j in bits [12j+11:12j]
    for (int a = 0; a < NWORDS; a++) {
        for (int j = 63; j >= 0; j--) fprintf(f, "%03x", (uint16_t)M.w[a][j] & 0xfff);
        fprintf(f, "\n");
    }
    fclose(f);
    f = fopen_mem(dir, "scales.hex");  // {se[5:0], sm[15:0]}
    for (int r = 0; r < NROWS; r++) fprintf(f, "%06x\n", ((unsigned)M.se[r] << 16) | M.sm[r]);
    fclose(f);
    f = fopen_mem(dir, "emb.hex");  // 1024-bit rows, element j in bits [16j+15:16j]
    for (int i = 0; i < VOC; i++) {
        for (int j = DIM - 1; j >= 0; j--) fprintf(f, "%04x", (uint16_t)M.emb[i][j]);
        fprintf(f, "\n");
    }
    fclose(f);
    f = fopen_mem(dir, "exp2.hex");
    for (int i = 0; i < (1 << FE); i++) fprintf(f, "%04x\n", M.lut_exp2[i]);
    fclose(f);
    f = fopen_mem(dir, "rsqrt.hex");
    for (int i = 0; i < (3 << RSF); i++) fprintf(f, "%04x\n", M.lut_rsqrt[i]);
    fclose(f);
    f = fopen_mem(dir, "recip.hex");
    for (int i = 0; i < 1024; i++) fprintf(f, "%04x\n", M.lut_recip[i]);
    fclose(f);
    f = fopen_mem(dir, "sigmoid.hex");
    for (int i = 0; i < SIGN; i++) fprintf(f, "%04x\n", M.lut_sig[i]);
    fclose(f);
    f = fopen_mem(dir, "rope.hex");  // address pos*4+j: {sin[15:0], cos[15:0]}
    for (int p = 0; p < MAXPOS; p++)
        for (int j = 0; j < 4; j++) fprintf(f, "%04x%04x\n", (uint16_t)M.rope_sin[p][j], (uint16_t)M.rope_cos[p][j]);
    fclose(f);
    f = fopen_mem(dir, "eps.hex");
    for (int i = 0; i < 32; i++) fprintf(f, "%06x\n", M.eps_term[i]);
    fclose(f);
    // address p*32+i, 0 ends the prompt; 9 binary digits a line, because a hex
    // file would need 12 bits and Quartus would warn about every line
    f = fopen_mem(dir, "prompts.mem");
    for (int p = 0; p < NPROMPT; p++)
        for (int i = 0; i < PROMPT_MAX; i++) {
            int v = i < M.nprompt[p] ? M.prompt[p][i] : 0;
            for (int b = 8; b >= 0; b--) fputc('0' + ((v >> b) & 1), f);
            fputc('\n', f);
        }
    fclose(f);
    f = fopen_mem(dir, "prompts.txt");  // the same prompts as text, for reading
    for (int p = 0; p < NPROMPT; p++) fprintf(f, "%3d  %s\n", p, PROMPTS[p]);
    fclose(f);
    f = fopen_mem(dir, "tokstr.hex");  // address token*16+c: the bytes this token prints, 0-terminated
    int longest = 0;
    for (int t = 0; t < VOC; t++) {
        char *piece = decode(tok, 0, t);  // prev != BOS: keep a leading space (hardware strips it after BOS)
        char b[16] = {0};
        int printable = piece[0] && (piece[1] || isprint((unsigned char)piece[0]) || isspace((unsigned char)piece[0]));
        int len = printable ? strlen(piece) : 0;
        if (len > longest) longest = len;
        assert(len < 16);
        memcpy(b, piece, len);
        for (int c = 0; c < 16; c++) fprintf(f, "%02x\n", (uint8_t)b[c]);
    }
    fclose(f);
    write_tokenizer(dir, tok);
    f = fopen_mem(dir, "params.vh");
    fprintf(f, "// generated by fxmodel.c - do not edit\n");
    fprintf(f, "localparam MAXPOS = %d;\nlocalparam F_EMB = %d;\nlocalparam SE_BASE = %d;\n", MAXPOS, M.f_emb, M.se_base);
    fprintf(f, "localparam [5*5-1:0] F_Q = {");
    for (int l = NL - 1; l >= 0; l--) fprintf(f, "5'd%d%s", M.f_q[l], l ? ", " : "};\n");
    fprintf(f, "localparam [5*5-1:0] F_K = {");
    for (int l = NL - 1; l >= 0; l--) fprintf(f, "5'd%d%s", M.f_k[l], l ? ", " : "};\n");
    fprintf(f, "localparam [5*5-1:0] F_V = {");
    for (int l = NL - 1; l >= 0; l--) fprintf(f, "5'd%d%s", M.f_v[l], l ? ", " : "};\n");
    fclose(f);
    fprintf(stderr, "wrote memory files to %s (longest token %d bytes)\n", dir, longest);
}

// ------------------------------------------------------------------ main
int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s model.bin tokenizer.bin [-w memdir] [-t trace] [-s story] [-p prompt | -P text] [-n steps] [-q] [-e file]\n",
                argv[0]);
        return 1;
    }
    const char *memdir = NULL, *trace = NULL, *typed = NULL, *encfile = NULL, *storyfile = NULL;
    int pr = 0, steps = 256, quiet = 0;
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[i], "-w")) memdir = argv[++i];
        else if (!strcmp(argv[i], "-t")) trace = argv[++i];
        else if (!strcmp(argv[i], "-p")) pr = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-P")) typed = argv[++i];
        else if (!strcmp(argv[i], "-e")) encfile = argv[++i];
        else if (!strcmp(argv[i], "-s")) storyfile = argv[++i];  // the integer model's story, as the board prints it
        else if (!strcmp(argv[i], "-n")) steps = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-q")) quiet = 1;
    }
    if (steps > MAXPOS) steps = MAXPOS;
    static Transformer T;
    static Tokenizer tok;
    build_transformer(&T, argv[1]);
    build_tokenizer(&tok, argv[2], T.config.vocab_size);
    if (encfile) {  // llama2.c's tokens for each line, "n t0 t1 ...": what sim/tok_tb checks rtl/tokenizer.sv against
        FILE *f = fopen(encfile, "r");
        if (!f) { perror(encfile); return 1; }
        char line[512];
        int buf[600], n;
        while (fgets(line, sizeof line, f)) {
            line[strcspn(line, "\n")] = 0;
            encode(&tok, line, 1, 0, buf, &n);
            printf("%d", n);
            for (int i = 0; i < n; i++) printf(" %d", buf[i]);
            printf("\n");
        }
        fclose(f);
        return 0;
    }
    build_fx(&T);
    make_prompts();
    if (typed) {  // the same limits as the board: printable ASCII, TYPED_CHARS at most
        int len = strlen(typed), ok = len > 0 && len <= TYPED_CHARS;
        for (int i = 0; i < len; i++) ok &= typed[i] >= 0x20 && typed[i] <= 0x7e;
        if (!ok) { fprintf(stderr, "a typed prompt is 1..%d printable ASCII characters\n", TYPED_CHARS); return 1; }
        snprintf(PROMPTS[NPROMPT], sizeof PROMPTS[NPROMPT], "%s", typed);
        pr = NPROMPT;
    }
    for (int p = 0; p < (typed ? NSLOT : NPROMPT); p++) {
        int buf[256];
        encode(&tok, PROMPTS[p], 1, 0, buf, &M.nprompt[p]);
        assert(M.nprompt[p] <= (p < NPROMPT ? PROMPT_MAX : TYPED_MAX));
        memcpy(M.prompt[p], buf, sizeof(int) * M.nprompt[p]);
    }
    if (pr < 0 || pr >= (typed ? NSLOT : NPROMPT)) { fprintf(stderr, "prompt must be 0..%d\n", NPROMPT - 1); return 1; }

    // calibrate the q/k/v formats on the hand-written prompts with the float model: 2 bits of headroom in int16
    static int ftoks[NSLOT][MAXPOS + 1];
    static Text ftext[NSLOT];
    static int fn[NSLOT];
    for (int p = 0; p < NCAL; p++) fn[p] = gen_float(&T, &tok, p, steps, ftoks[p], &ftext[p], 1);
    for (int l = 0; l < NL; l++) {
        M.f_q[l] = (int)floor(log2(8192.0 / st_q[l]));
        M.f_k[l] = (int)floor(log2(8192.0 / st_k[l]));
        M.f_v[l] = (int)floor(log2(8192.0 / st_v[l]));
        if (!quiet)
            fprintf(stderr, "layer %d: max|q|=%.2f max|k|=%.2f max|v|=%.2f -> F_Q=%d F_K=%d F_V=%d\n", l, st_q[l], st_k[l],
                    st_v[l], M.f_q[l], M.f_k[l], M.f_v[l]);
    }
    if (!quiet) fprintf(stderr, "max|emb|=%.3f -> F_EMB=%d, SE_BASE=%d\n", st_emb, M.f_emb, M.se_base);
    if (memdir) write_mem(memdir, &tok);

    int total_agree = 0, total_cmp = 0;
    int one = trace || storyfile;  // just prompt pr
    for (int p = one ? pr : 0; p < (one ? pr + 1 : NCAL); p++) {
        if (p >= NCAL) fn[p] = gen_float(&T, &tok, p, steps, ftoks[p], &ftext[p], 0);
        // teacher forcing: feed the float model's tokens, count matching argmaxes
        memset(&S, 0, sizeof S);
        int agree = 0, cmp = 0, first_miss = -1;
        for (int pos = 0; pos + 1 < fn[p]; pos++) {
            int am = forward_fx(ftoks[p][pos], pos, NULL);
            if (pos >= M.nprompt[p] - 1) {
                cmp++;
                if (am == ftoks[p][pos + 1]) agree++;
                else if (first_miss < 0) first_miss = pos;
            }
        }
        total_agree += agree;
        total_cmp += cmp;
        static int xtoks[MAXPOS + 1];
        static Text xtext;
        xtext.n = 0;
        xtext.buf[0] = 0;
        FILE *tr = trace && p == pr ? fopen(trace, "w") : NULL;
        if (tr) {  // the prompt's tokens, for sim/tb.cpp to hand the engine a typed prompt
            fprintf(tr, "PROMPT %d", M.nprompt[p]);
            for (int i = 0; i < M.nprompt[p]; i++) fprintf(tr, " %d", M.prompt[p][i]);
            fprintf(tr, "\n");
        }
        int xn = gen_fx(&tok, p, steps, xtoks, &xtext, tr);
        if (tr) fclose(tr);
        if (storyfile && p == pr) {
            FILE *sf = fopen(storyfile, "w");
            if (!sf) { perror(storyfile); return 1; }
            fputs(xtext.buf, sf);
            fclose(sf);
        }
        int div = 0;
        while (div < xn && div < fn[p] && xtoks[div] == ftoks[p][div]) div++;
        printf("=== prompt %d \"%s\": %d prompt tokens\n", p, PROMPTS[p], M.nprompt[p]);
        printf("teacher-forced top-1 agreement with float: %d/%d (%.1f%%), first miss at pos %d\n", agree, cmp,
               100.0 * agree / cmp, first_miss);
        printf("free-running: same tokens as float for %d of %d positions\n", div, fn[p]);
        if (!quiet) printf("--- float:\n%s\n--- integer:\n%s\n", ftext[p].buf, xtext.buf);
    }
    printf("overall teacher-forced agreement: %d/%d (%.2f%%)\n", total_agree, total_cmp, 100.0 * total_agree / total_cmp);
    printf("ranges: out-stage shift %d..%d, max|acc|=%lld (%d bits), max bfp shift %d, saturations qkv=%d x=%d h=%d\n", t_min,
           t_max, (long long)acc_max, nbits64(acc_max) + 1, sh_max, sat_qkv, sat_x, sat_h);
    free_transformer(&T);
    free_tokenizer(&tok);
    return 0;
}
