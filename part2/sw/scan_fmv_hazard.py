#!/usr/bin/env python3
"""List places in an ELF where an integer load is followed, within 2 instructions,
by fmv.w.x reading the loaded register (Nios V/g load->fmv.w.x hazard)."""
import re, subprocess, sys, collections
objdump = "riscv32-unknown-elf-objdump"
out = subprocess.run([objdump, "-d", "--no-show-raw-insn", sys.argv[1]], capture_output=True, text=True).stdout
func = None; window = []; hits = collections.Counter(); examples = {}
LOAD = re.compile(r"\s(lw|lh|lhu|lb|lbu|c\.lw|c\.lwsp)\s+([a-z0-9]+),")
for line in out.splitlines():
    m = re.match(r"^[0-9a-f]+ <(.+)>:$", line)
    if m: func = m.group(1); window = []; continue
    m = re.match(r"^\s*([0-9a-f]+):\s+(.*)$", line)
    if not m: continue
    addr, ins = m.groups()
    f = re.search(r"\sfmv\.w\.x\s+[a-z0-9]+,([a-z0-9]+)", " " + ins)
    if f:
        for (a, rd) in window[-2:]:
            if rd == f.group(1):
                hits[func] += 1; examples.setdefault(func, addr)
    lm = LOAD.search(" " + ins)
    window.append((addr, lm.group(2) if lm else None))
for fn, n in hits.most_common():
    print(f"{n:4d}  {fn}  (e.g. {examples[fn]})")
print("total", sum(hits.values()))
