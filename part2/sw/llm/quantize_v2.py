#!/usr/bin/env python3
"""Convert a llama2.c float checkpoint (v0 .bin) to the int8 Q8_0 format
runq.c reads (version 2), without PyTorch.  Same maths as export.py.
usage: quantize_v2.py in.bin out.bin [group_size]
"""
import struct, sys
import numpy as np

src, dst = sys.argv[1], sys.argv[2]
gs = int(sys.argv[3]) if len(sys.argv) > 3 else 64
raw = open(src, 'rb').read()
dim, hidden, L, nh, nkv, vocab, seq = struct.unpack('7i', raw[:28])
shared = vocab > 0
vocab = abs(vocab)
hs = dim // nh
kv = nkv * hs
f = np.frombuffer(raw, dtype=np.float32, offset=28)
pos = 0
def take(*shape):
    global pos
    n = int(np.prod(shape))
    a = f[pos:pos + n].reshape(shape)
    pos += n
    return a
tok   = take(vocab, dim)
rms_a = take(L, dim)
wq    = take(L, dim, dim)
wk    = take(L, kv, dim)
wv    = take(L, kv, dim)
wo    = take(L, dim, dim)
rms_f = take(L, dim)
w1    = take(L, hidden, dim)
w2    = take(L, dim, hidden)
w3    = take(L, hidden, dim)
rms_o = take(dim)
take(seq, hs // 2); take(seq, hs // 2)          # old RoPE tables, unused
wcls  = tok if shared else take(vocab, dim)

while dim % gs or hidden % gs:
    gs //= 2
def q80(w):
    w = w.astype(np.float32).reshape(-1, gs)
    scale = np.abs(w).max(axis=1) / 127.0
    scale[scale == 0] = 1.0
    q = np.round(w / scale[:, None]).astype(np.int8)
    err = np.abs(q * scale[:, None] - w).max()
    return q, scale.astype(np.float32), err

with open(dst, 'wb') as o:
    o.write(struct.pack('I', 0x616b3432))
    o.write(struct.pack('i', 2))
    o.write(struct.pack('7i', dim, hidden, L, nh, nkv, vocab, seq))
    o.write(struct.pack('B', int(shared)))
    o.write(struct.pack('i', gs))
    o.write(b'\0' * (256 - o.tell()))
    for a in (rms_a, rms_f, rms_o):
        o.write(a.astype(np.float32).tobytes())
    tensors = [tok, *wq, *wk, *wv, *wo, *w1, *w2, *w3]
    if not shared:
        tensors.append(wcls)
    worst = 0
    for t in tensors:
        q, s, e = q80(t)
        o.write(q.tobytes()); o.write(s.tobytes())
        worst = max(worst, e)
print(f"dim={dim} hidden={hidden} layers={L} heads={nh}/{nkv} vocab={vocab} seq={seq} "
      f"group={gs} shared={shared} max_err={worst:.5f} -> {dst}")
