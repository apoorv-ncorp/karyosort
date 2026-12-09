#!/usr/bin/env python3
"""Ablation: KaryoSort parsing/IO, but the bucket+sort stages replaced by numpy stable argsort of the
64-bit keys (O(N log N) timsort/radix depending on numpy).  Usage: numpy_argsort.py SELECTION OUT FILE..."""
import os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import numpy as np, numba
import karyosort as g
from numba import njit, prange

@njit(parallel=True, nogil=True, cache=True)
def gather_perm(buf, vals, perm, obyte, out):
    for j in prange(perm.size):
        v = vals[perm[j]]; s = v >> 24; ln = v & 0xFFFFFF
        out[obyte[j]:obyte[j] + ln] = buf[s:s + ln]

sel, outp, files = sys.argv[1], sys.argv[2], sys.argv[3:]
names = g.load_selection(sel); K = len(names); tab = g.build_table(names)
t0 = time.perf_counter()
buf, segs = g.decompress_and_parse(files, tab, K, os.cpu_count(), 16)
keys = np.concatenate([s.keys for s in segs]); vals = np.concatenate([s.vals for s in segs])
t1 = time.perf_counter()
perm = np.argsort(keys, kind="stable")
n = int((keys != g.SENT).sum()); perm = perm[:n]
t2 = time.perf_counter()
lens = vals[perm] & 0xFFFFFF
obyte = np.zeros(n + 1, np.int64); np.cumsum(lens, out=obyte[1:])
out = np.empty(int(obyte[-1]), np.uint8)
gather_perm(buf, vals, perm, obyte, out)
with open(outp, "wb") as fh: fh.write(out)
t3 = time.perf_counter()
sys.stderr.write(f"  read+parse {t1-t0:.3f}s  argsort {t2-t1:.3f}s  gather+write {t3-t2:.3f}s\n")
