#!/usr/bin/env python3
"""Ablation: is the karyotype prior what makes KaryoSort fast, or would plain radix do?

Runs the full KaryoSort pipeline in-process, swapping only the bucketing/sort strategy:
  ks          karyotype coarse buckets (∝ n_c) + prior-guided fine counting sort   (default KaryoSort)
  kary+radix    karyotype coarse buckets          + LSD radix inside each bucket
  equal+prior   equal buckets per chromosome (no counts) + prior-guided fine sort
  msd-radix     MSD radix on (rank, top start bits) + LSD radix inside each bucket   (classic radix baseline)
Reports median stage times, chi^2, max bucket size, and checks every output is byte-identical.

Usage: ablation_prior.py SELECTION OUTDIR REPEATS FILE...
"""
import hashlib
import os
import statistics
import sys

import numpy as np
from numba import njit, prange

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import karyosort as g  # noqa: E402

ORIG_PLAN = g.plan_buckets
ORIG_SORT = g.sort_buckets


@njit(cache=True, parallel=True, nogil=True)
def radix_buckets(okeys, ovals, bstart, btot, f, cB, cbase, tau):
    for b in prange(btot.size):
        n = btot[b]
        if n <= 1:
            continue
        lo = bstart[b]
        if n <= tau:
            g._insertion(okeys, ovals, lo, lo + n)
        else:
            g._radix(okeys, ovals, lo, lo + n)


def _counts(segs, K):
    n_c = np.zeros(K, np.int64)
    M_c = np.zeros(K, np.int64)
    for s in segs:
        n_c += s.cnt.sum(0)
        M_c = np.maximum(M_c, s.mxs.max(0))
    return n_c, M_c


def plan_equal(segs, K, coarse):
    n_c, M_c = _counts(segs, K)
    N = int(n_c.sum())
    kp = max(1, int((n_c > 0).sum()))
    per = max(1, N // max(1, coarse) // kp)
    cB = np.where(n_c > 0, per, 0).astype(np.int64)
    cbase = np.zeros(K, np.int64)
    np.cumsum(cB[:-1], out=cbase[1:])
    f = cB.astype(np.float64) / (M_c.astype(np.float64) + 1.0)
    return N, n_c, cB, cbase, int(cB.sum()), f


def plan_msd(segs, K, coarse):
    """Radix digit: the same power-of-two number of buckets per chromosome over the fixed
    28-bit start field, i.e. bucket = top bits of start (what an MSD radix pass does)."""
    n_c, M_c = _counts(segs, K)
    N = int(n_c.sum())
    kp = max(1, int((n_c > 0).sum()))
    bits = max(0, int(np.ceil(np.log2(max(1, N // max(1, coarse) // kp)))))
    span = float(1 << max(28, int(M_c.max()).bit_length()))
    cB = np.where(n_c > 0, 1 << bits, 0).astype(np.int64)
    cbase = np.zeros(K, np.int64)
    np.cumsum(cB[:-1], out=cbase[1:])
    f = cB.astype(np.float64) / span
    return N, n_c, cB, cbase, int(cB.sum()), f


VARIANTS = {
    "ks": (ORIG_PLAN, ORIG_SORT),
    "kary+radix": (ORIG_PLAN, radix_buckets),
    "equal+prior": (plan_equal, ORIG_SORT),
    "msd-radix": (plan_msd, radix_buckets),
}


def md5(path):
    h = hashlib.md5()
    with open(path, "rb") as fh:
        for b in iter(lambda: fh.read(1 << 24), b""):
            h.update(b)
    return h.hexdigest()


def main():
    sel, out, rep, files = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4:]
    os.makedirs(out, exist_ok=True)
    names = g.load_selection(sel)
    threads = os.cpu_count()
    rows = []
    ref = None
    for name, (plan, sorter) in VARIANTS.items():
        g.plan_buckets, g.sort_buckets = plan, sorter
        res = []
        for r in range(rep + 1):  # first run warms the JIT cache, discarded
            t = g.Timer(True)
            st = {}
            path = os.path.join(out, f"{name}.bed")
            g.run(files, names, path, threads, mode="memory", timer=t, stats=st)
            d = dict(t.rows)
            if r:
                res.append((d["bucket+scatter"], d["sort"], sum(d.values()), st))
        dig = md5(path)
        ref = ref or dig
        bs = statistics.median(x[0] for x in res)
        so = statistics.median(x[1] for x in res)
        tot = statistics.median(x[2] for x in res)
        st = res[-1][3]
        rows.append((name, bs, so, tot, st["buckets"], st["chi2"], st["max_bucket"], dig == ref))
        os.remove(path)
    g.plan_buckets, g.sort_buckets = ORIG_PLAN, ORIG_SORT
    print("| variant | bucket+scatter (s) | sort (s) | bucket+sort (s) | total in-process (s) | buckets | chi2 | max bucket | identical |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---|")
    for n, bs, so, tot, B, c2, mx, ok in rows:
        print(f"| {n} | {bs:.3f} | {so:.3f} | {bs + so:.3f} | {tot:.3f} | {B} | {c2:.3f} | {mx} | {'yes' if ok else 'NO'} |")


if __name__ == "__main__":
    main()
