#!/usr/bin/env python3
"""KaryoSort's bucketed distribution sort vs a pure (whole-array) LSD radix sort on the same keys.

Both methods start from the same parsed arrays (64-bit order-embedding keys + line locators, with
the sentinel key on filtered-out lines) and must produce the same stably sorted locators.
Measured: the sort stage only (I/O is identical for both and excluded).

  karyosort      count-weighted karyotype buckets (~4096 records), stable parallel scatter,
                 per-bucket prior-guided fine level + insertion/LSD radix   (karyosort.py)
  lsd-radix-8    parallel stable LSD radix, 8-bit digits, only over key bits that vary;
                 the first pass also drops filtered-out lines (sentinel keys)
  lsd-radix-11   the same with 11-bit digits (fewer passes, 2048-way scatter)
  numpy-argsort  np.argsort(kind="stable") on the selected keys (single-threaded reference)

Usage: radix_compare.py SELECTION REPEATS FILE [FILE...]
"""
import os
import statistics
import sys
import time

import numba as nb
import numpy as np
from numba import njit, prange

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import karyosort as ks  # noqa: E402

SENT = np.int64(0x7FFFFFFFFFFFFFFF)


@njit(parallel=True, cache=True)
def varying_bits(keys):
    """OR of (k ^ k0) over all non-sentinel keys, and their count."""
    n = keys.size
    k0 = SENT
    for i in range(n):
        if keys[i] != SENT:
            k0 = keys[i]
            break
    T = 256
    chunk = (n + T - 1) // T
    parts = np.zeros(T, np.int64)
    cnts = np.zeros(T, np.int64)
    for t in prange(T):
        d = np.int64(0)
        c = 0
        for i in range(t * chunk, min(n, (t + 1) * chunk)):
            k = keys[i]
            if k != SENT:
                d |= k ^ k0
                c += 1
        parts[t] = d
        cnts[t] = c
    diff = np.int64(0)
    for t in range(T):
        diff |= parts[t]
    return diff, cnts.sum()


@njit(parallel=True, cache=True)
def lsd_pass(src_k, src_v, dst_k, dst_v, shift, width, T, drop_sentinel):
    """One stable, parallel counting-sort pass on digit (k >> shift) & (2^width - 1)."""
    n = src_k.size
    nbk = 1 << width
    m = nbk - 1
    chunk = (n + T - 1) // T
    hist = np.zeros((T, nbk), np.int64)
    for t in prange(T):
        for i in range(t * chunk, min(n, (t + 1) * chunk)):
            k = src_k[i]
            if drop_sentinel and k == SENT:
                continue
            hist[t, (k >> shift) & m] += 1
    off = np.empty((T, nbk), np.int64)
    acc = 0
    for d in range(nbk):            # exclusive prefix over (digit, thread) => stable
        for t in range(T):
            off[t, d] = acc
            acc += hist[t, d]
    for t in prange(T):
        o = off[t].copy()
        for i in range(t * chunk, min(n, (t + 1) * chunk)):
            k = src_k[i]
            if drop_sentinel and k == SENT:
                continue
            d = (k >> shift) & m
            j = o[d]
            dst_k[j] = k
            dst_v[j] = src_v[i]
            o[d] = j + 1


def lsd_sort(keys, vals, bits):
    T = nb.get_num_threads()
    diff, cnt = varying_bits(keys)
    a_k, a_v = keys, vals
    b_k, b_v = np.empty(cnt, np.int64), np.empty(cnt, np.int64)
    first, passes, shift = True, 0, 0
    while shift < 63:
        width = min(bits, 63 - shift)
        if (diff >> shift) & ((1 << width) - 1) or (first and shift + width >= 63):
            lsd_pass(a_k, a_v, b_k, b_v, shift, width, T, first)
            passes += 1
            if first:
                a_k, a_v = b_k, b_v
                b_k, b_v = np.empty(cnt, np.int64), np.empty(cnt, np.int64)
                first = False
            else:
                a_k, b_k, a_v, b_v = b_k, a_k, b_v, a_v
        shift += width
    return a_k, a_v, passes


def karyosort_sort(segs, K, coarse=4096, tau=32):
    """The bucket + scatter + sort stages of karyosort.sort_segments (without the gather)."""
    N, n_c, cB, cbase, Btot, f = ks.plan_buckets(segs, K, coarse)
    hists = [ks.bucket_hist(s.keys, s.lstart, s.nl, f, cB, cbase, Btot) for s in segs]
    hist = np.vstack(hists)
    btot = hist.sum(0)
    bstart = np.zeros(Btot, np.int64)
    np.cumsum(btot[:-1], out=bstart[1:])
    dest = np.cumsum(hist, axis=0) - hist + bstart[None, :]
    okeys = np.empty(N, np.int64)
    ovals = np.empty(N, np.int64)
    r = 0
    for s, h in zip(segs, hists):
        ks.scatter(s.keys, s.vals, s.lstart, s.nl, f, cB, cbase, dest[r: r + h.shape[0]], okeys, ovals)
        r += h.shape[0]
    ks.sort_buckets(okeys, ovals, bstart, btot, f, cB, cbase, tau)
    return okeys, ovals, Btot


def main():
    sel, reps, files = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
    names = ks.load_selection(sel)
    K = len(names)
    tab = ks.build_table(names)
    T_all = os.cpu_count()
    nb.set_num_threads(min(T_all, nb.config.NUMBA_NUM_THREADS))
    buf, segs = ks.decompress_and_parse(files, tab, K, T_all, min(T_all, 16))
    keys_all = np.concatenate([s.keys for s in segs])
    vals_all = np.concatenate([s.vals for s in segs])
    sel_mask = keys_all != SENT
    n_in, n_sel = keys_all.size, int(sel_mask.sum())
    print(f"lines {n_in:,}  selected {n_sel:,}")

    # warm-up (JIT) + reference result
    _, ref_v, Btot = karyosort_sort(segs, K)
    for bits in (8, 11):
        _, v, _ = lsd_sort(keys_all, vals_all, bits)
        assert np.array_equal(v, ref_v), f"LSD-{bits} differs from KaryoSort"
    order = np.argsort(keys_all[sel_mask], kind="stable")
    assert np.array_equal(vals_all[sel_mask][order], ref_v), "numpy argsort differs"
    print(f"correctness: lsd-radix-8, lsd-radix-11 and numpy argsort == KaryoSort (identical {n_sel:,} locators)")

    def timeit(fn):
        ts = []
        for _ in range(reps):
            t0 = time.perf_counter()
            out = fn()
            ts.append(time.perf_counter() - t0)
        return statistics.median(ts), out

    rows = []
    for threads in (T_all, 1):
        nb.set_num_threads(threads if threads <= nb.config.NUMBA_NUM_THREADS else nb.config.NUMBA_NUM_THREADS)
        t, (_, _, B) = timeit(lambda: karyosort_sort(segs, K))
        rows.append((threads, "karyosort (buckets + scatter + per-bucket sort)", t, f"{B} buckets, 1 scatter pass"))
        for bits in (8, 11):
            t, (_, _, p) = timeit(lambda: lsd_sort(keys_all, vals_all, bits))
            rows.append((threads, f"lsd-radix-{bits}", t, f"{p} full passes"))
    t, _ = timeit(lambda: np.argsort(keys_all[sel_mask], kind="stable"))
    rows.append((1, "numpy stable argsort (timsort)", t, "comparison sort"))
    print("| threads | method | sort-stage time (s), median | notes |\n|---:|---|---:|---|")
    for th, m, t, note in rows:
        print(f"| {th} | {m} | {t:.3f} | {note} |")


if __name__ == "__main__":
    main()
