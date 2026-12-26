#!/usr/bin/env python3
"""
karyosort.py -- genome-linearized distribution sort (KaryoSort) for BED files.

Filters BED records whose chromosome appears in a selection file and writes them
sorted by (selection-file rank of chrom, start, end).  Ties keep input order
(stable; identical to `LC_ALL=C sort -s`).

Algorithm (see README / paper/draft.md):
  1. Decompress inputs (rapidgzip: parallel gzip; fallback isal / zlib).
  2. Parallel parse (Numba) -> one 64-bit order-embedding key per line:
         key = rank << 56 | start << 20 | (end - start)
     which is strictly monotone in the required order (Lemma 1).
  3. Karyotype-prior CDF: each chromosome gets a block of buckets proportional
     to its record count; inside the block, bucket = floor(start * f_c).
     No sampling / training step: genome coordinate *is* the CDF (assumption:
     near-uniform coverage).  Coarse buckets are disjoint key ranges.
  4. Stable parallel scatter into coarse buckets, then per bucket a second
     prior-guided counting sort into fine bins, insertion sort for small bins
     and LSD radix for large bins (linear worst case).
  5. Merge-free output: prefix sums give each bucket its byte offset; original
     line bytes are copied verbatim in parallel and written with pwrite through a
     small ring of buffers.
  6. Memory budget (--mem, default 50% of available RAM): if the in-memory sort
     would not fit, an external mode spills per-chromosome partitions to disk
     (splitting them further by start range under the same uniform prior) and
     sorts each one in memory -- bounded RAM for any input size.

Exit status 3 means "input outside the fast path's bit budget" -- the bash
wrapper then falls back to the GNU-sort bucket pipeline.
"""
from __future__ import annotations

import argparse
import os
import stat
import sys
import time
from concurrent.futures import ThreadPoolExecutor

import numpy as np

__version__ = "1.1.2"
EXIT_FALLBACK = 3

try:
    import numba as nb
    from numba import njit, prange

    HAVE_NUMBA = True
except ImportError:  # pragma: no cover - the portable engine still works
    nb = None
    HAVE_NUMBA = False
    prange = range

    def njit(*args, **kwargs):
        if len(args) == 1 and callable(args[0]) and not kwargs:
            return args[0]
        return lambda f: f

SENT = np.int64(0x7FFFFFFFFFFFFFFF)  # key of filtered-out lines (sorts last, skipped)
START_BITS = 36
LEN_BITS = 20
START_MASK = (1 << START_BITS) - 1
LEN_MASK = (1 << LEN_BITS) - 1
VAL_LEN_BITS = 24  # vals = line_offset << 24 | line_length
VAL_LEN_MASK = (1 << VAL_LEN_BITS) - 1
MAX_RANKS = 127


# --------------------------------------------------------------------------
# selection file
# --------------------------------------------------------------------------
def load_selection(path: str) -> list[bytes]:
    """First whitespace token per line; skips blanks/#comments; strips CR; dedups (first wins)."""
    names: list[bytes] = []
    seen: set[bytes] = set()
    with open(path, "rb") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith(b"#"):
                continue
            name = line.split()[0]
            if name not in seen:
                seen.add(name)
                names.append(name)
    return names


def selection_tag(path: str) -> str:
    base = os.path.basename(path)
    for ext in (".gz", ".tsv", ".txt", ".csv", ".list"):
        if base.endswith(ext):
            base = base[: -len(ext)]
    for suf in ("_selection", ".selection", "-selection"):
        if base.endswith(suf):
            base = base[: -len(suf)]
    return base or "selection"


def _poly_hash(name: bytes) -> int:
    """Must match the int64 wrap-around hash computed in parse_chunks()."""
    h = 0
    for b in name:
        h = (h * 31 + b) & 0xFFFFFFFFFFFFFFFF
    return h - (1 << 64) if h >= (1 << 63) else h


def build_table(names: list[bytes]):
    size = 64
    while size < 4 * len(names):
        size *= 2
    tab_hash = np.zeros(size, np.int64)
    tab_rank = np.full(size, -1, np.int64)
    tab_len = np.zeros(size, np.int64)
    tab_off = np.zeros(size, np.int64)
    blob = np.frombuffer(b"".join(names) or b"\0", dtype=np.uint8).copy()
    off = 0
    mask = size - 1
    for r, nm in enumerate(names):
        h = _poly_hash(nm)
        j = h & mask
        while tab_rank[j] >= 0:
            j = (j + 1) & mask
        tab_hash[j], tab_rank[j], tab_len[j], tab_off[j] = h, r, len(nm), off
        off += len(nm)
    return tab_hash, tab_rank, tab_len, tab_off, blob


# --------------------------------------------------------------------------
# input
# --------------------------------------------------------------------------
def _open_stream(path: str, threads: int, low_mem: bool = False):
    """Binary stream of the decompressed file.  gzip: rapidgzip (parallel, but keeps a
    ~0.3-0.7 GB chunk cache) > isal (streaming, ~0.1 GB) > zlib.  low_mem skips rapidgzip."""
    with open(path, "rb") as fh:
        magic = fh.read(2)
    if magic != b"\x1f\x8b":
        return open(path, "rb", buffering=0)
    if not low_mem:
        try:
            import rapidgzip

            return rapidgzip.open(path, parallelization=max(1, threads))
        except ImportError:
            pass
    try:
        from isal import igzip

        return igzip.open(path, "rb")
    except ImportError:
        import gzip

        return gzip.open(path, "rb")


def _size_hint(path: str) -> int:
    """Upper-bound guess of the decompressed size.  gzip ISIZE is exact for single-member
    files < 4 GiB; np.empty() does not commit untouched pages, so over-allocation is free."""
    csize = os.path.getsize(path)
    with open(path, "rb") as fh:
        if fh.read(2) != b"\x1f\x8b":
            # + one read step of headroom: the read loop needs `step` free bytes; without this
            # margin it doubled-and-copied the whole buffer at the end of large plain inputs
            return csize + (64 << 20) + 2
        fh.seek(-4, 2)
        isize = int.from_bytes(fh.read(4), "little") if csize >= 18 else 0
    return max(isize, 12 * csize) + (64 << 20) + 2



# --------------------------------------------------------------------------
# Numba kernels
# --------------------------------------------------------------------------
@njit(cache=True, parallel=True, nogil=True)
def chunk_lines(buf, T):
    n = buf.size
    bounds = np.empty(T + 1, np.int64)
    bounds[0] = 0
    for t in range(1, T):
        p = (n * t) // T
        if p < bounds[t - 1]:
            p = bounds[t - 1]
        while p > 0 and p < n and buf[p - 1] != 10:
            p += 1
        bounds[t] = p
    bounds[T] = n
    nl = np.zeros(T, np.int64)
    for t in prange(T):
        c = 0
        for p in range(bounds[t], bounds[t + 1]):
            if buf[p] == 10:
                c += 1
        nl[t] = c
    return bounds, nl


@njit(cache=True, parallel=True, nogil=True)
def parse_chunks(buf, bounds, lstart, tab_hash, tab_rank, tab_len, tab_off, blob, K, keys, vals):
    """One pass over the text.  Per chunk returns record counts / max start per rank and
    a status vector: [malformed lines in selected chroms, out-of-budget lines]."""
    T = bounds.size - 1
    mask = tab_hash.size - 1
    cnt = np.zeros((T, K), np.int64)
    mxs = np.zeros((T, K), np.int64)
    bad = np.zeros((T, 2), np.int64)
    sent = 0x7FFFFFFFFFFFFFFF
    for t in prange(T):
        p = bounds[t]
        end = bounds[t + 1]
        i = lstart[t]
        while p < end:
            ls = p
            h = 0
            while buf[p] != 9 and buf[p] != 10:
                h = h * 31 + buf[p]
                p += 1
            clen = p - ls
            rank = -1
            if buf[p] == 9:
                j = h & mask
                while tab_rank[j] >= 0:
                    if tab_hash[j] == h and tab_len[j] == clen:
                        o = tab_off[j]
                        ok = True
                        for q in range(clen):
                            if blob[o + q] != buf[ls + q]:
                                ok = False
                                break
                        if ok:
                            rank = tab_rank[j]
                            break
                    j = (j + 1) & mask
            key = sent
            if rank >= 0:
                p += 1
                s = 0
                nd = 0
                while buf[p] >= 48 and buf[p] <= 57:
                    s = s * 10 + (buf[p] - 48)
                    p += 1
                    nd += 1
                good = nd > 0 and nd <= 11 and buf[p] == 9
                e = 0
                if good:
                    p += 1
                    nd = 0
                    while buf[p] >= 48 and buf[p] <= 57:
                        e = e * 10 + (buf[p] - 48)
                        p += 1
                        nd += 1
                    c = buf[p]
                    good = nd > 0 and nd <= 11 and (c == 9 or c == 10 or c == 13)
                if not good:
                    bad[t, 0] += 1
                elif e < s or s > 0xFFFFFFFFF or (e - s) > 0xFFFFF:
                    bad[t, 1] += 1
                else:
                    key = (rank << 56) | (s << 20) | (e - s)
                    cnt[t, rank] += 1
                    if s > mxs[t, rank]:
                        mxs[t, rank] = s
            while buf[p] != 10:
                p += 1
            p += 1
            ll = p - ls
            if ll > 0xFFFFFF:
                bad[t, 1] += 1
                key = sent
            keys[i] = key
            vals[i] = (ls << 24) | ll
            i += 1
    return cnt, mxs, bad


@njit(cache=True, inline="always")
def _coarse(k, f, cB, cbase):
    r = k >> 56
    s = (k >> 20) & 0xFFFFFFFFF
    b = np.int64(s * f[r])
    if b >= cB[r]:
        b = cB[r] - 1
    return cbase[r] + b


@njit(cache=True, parallel=True, nogil=True)
def bucket_hist(keys, lstart, nl, f, cB, cbase, Btot):
    T = nl.size
    hist = np.zeros((T, Btot), np.int64)
    sent = 0x7FFFFFFFFFFFFFFF
    for t in prange(T):
        for i in range(lstart[t], lstart[t] + nl[t]):
            k = keys[i]
            if k != sent:
                hist[t, _coarse(k, f, cB, cbase)] += 1
    return hist


@njit(cache=True, parallel=True, nogil=True)
def scatter(keys, vals, lstart, nl, f, cB, cbase, dest, okeys, ovals):
    T = nl.size
    sent = 0x7FFFFFFFFFFFFFFF
    for t in prange(T):
        d = dest[t].copy()
        for i in range(lstart[t], lstart[t] + nl[t]):
            k = keys[i]
            if k != sent:
                b = _coarse(k, f, cB, cbase)
                j = d[b]
                okeys[j] = k
                ovals[j] = vals[i]
                d[b] = j + 1


@njit(cache=True, nogil=True)
def _insertion(k, v, lo, hi):
    for i in range(lo + 1, hi):
        kk = k[i]
        vv = v[i]
        j = i - 1
        while j >= lo and k[j] > kk:
            k[j + 1] = k[j]
            v[j + 1] = v[j]
            j -= 1
        k[j + 1] = kk
        v[j + 1] = vv


@njit(cache=True, nogil=True)
def _radix(k, v, lo, hi):
    """Stable LSD radix (8-bit digits) over the bits that actually vary in k[lo:hi]."""
    n = hi - lo
    k0 = k[lo]
    diff = 0
    for i in range(lo, hi):
        diff |= k[i] ^ k0
    ak = k[lo:hi].copy()
    av = v[lo:hi].copy()
    bk = np.empty(n, np.int64)
    bv = np.empty(n, np.int64)
    cnt = np.empty(257, np.int64)
    shift = 0
    while (diff >> shift) != 0:
        if ((diff >> shift) & 0xFF) != 0:
            cnt[:] = 0
            for i in range(n):
                cnt[((ak[i] >> shift) & 0xFF) + 1] += 1
            for d in range(256):
                cnt[d + 1] += cnt[d]
            for i in range(n):
                d = (ak[i] >> shift) & 0xFF
                pos = cnt[d]
                bk[pos] = ak[i]
                bv[pos] = av[i]
                cnt[d] = pos + 1
            ak, bk = bk, ak
            av, bv = bv, av
        shift += 8
    k[lo:hi] = ak
    v[lo:hi] = av


@njit(cache=True, parallel=True, nogil=True)
def sort_buckets(okeys, ovals, bstart, btot, f, cB, cbase, tau):
    """Within each coarse bucket: prior-guided counting sort into fine bins, then
    insertion sort (small bins) or radix sort (large bins).  Stable throughout."""
    B = btot.size
    for b in prange(B):
        n = btot[b]
        if n <= 1:
            continue
        lo = bstart[b]
        hi = lo + n
        if n <= tau:
            _insertion(okeys, ovals, lo, hi)
            continue
        r = okeys[lo] >> 56
        fr = f[r]
        local = b - cbase[r]
        m = n
        fine = np.empty(n, np.int64)
        cnt = np.zeros(m + 1, np.int64)
        for i in range(n):
            s = (okeys[lo + i] >> 20) & 0xFFFFFFFFF
            x = s * fr - local
            q = np.int64(x * m)
            if q < 0:
                q = 0
            elif q >= m:
                q = m - 1
            fine[i] = q
            cnt[q + 1] += 1
        for q in range(m):
            cnt[q + 1] += cnt[q]
        tk = np.empty(n, np.int64)
        tv = np.empty(n, np.int64)
        pos = cnt[:m].copy()
        for i in range(n):
            q = fine[i]
            j = pos[q]
            tk[j] = okeys[lo + i]
            tv[j] = ovals[lo + i]
            pos[q] = j + 1
        for q in range(m):
            a = cnt[q]
            z = cnt[q + 1]
            if z - a > 1:
                if z - a <= tau:
                    _insertion(tk, tv, a, z)
                else:
                    _radix(tk, tv, a, z)
        okeys[lo:hi] = tk
        ovals[lo:hi] = tv


@njit(cache=True, parallel=True, nogil=True)
def bucket_bytes(ovals, bstart, btot):
    B = btot.size
    out = np.zeros(B, np.int64)
    for b in prange(B):
        s = 0
        for j in range(bstart[b], bstart[b] + btot[b]):
            s += ovals[j] & 0xFFFFFF
        out[b] = s
    return out


@njit(cache=True, parallel=True, nogil=True)
def gather(buf, ovals, bstart, btot, obyte, out, b0, b1):
    """Copy the original line bytes of buckets [b0, b1) to their final output offsets."""
    for b in prange(b0, b1):
        o = obyte[b]
        for j in range(bstart[b], bstart[b] + btot[b]):
            v = ovals[j]
            s = v >> 24
            ln = v & 0xFFFFFF
            out[o : o + ln] = buf[s : s + ln]  # lowered to memcpy-like copy (~40% faster than a byte loop)
            o += ln


@njit(cache=True, parallel=True, nogil=True)
def group_lines(buf, keys, vals, lstart, nl, G, by_start, lo, span):
    """Stable parallel partition of the selected lines of a block into G groups, copying the
    line bytes.  Group = rank (by_start=False) or floor((start-lo)*G/span) (by_start=True).
    Returns (staging bytes grouped by g, group byte offsets[G+1], group max start[G])."""
    T = nl.size
    sent = 0x7FFFFFFFFFFFFFFF
    hb = np.zeros((T, G), np.int64)
    mx = np.zeros((T, G), np.int64)
    for t in prange(T):
        for i in range(lstart[t], lstart[t] + nl[t]):
            k = keys[i]
            if k != sent:
                s = (k >> 20) & 0xFFFFFFFFF
                if by_start:
                    g = ((s - lo) * G) // span
                    if g >= G:
                        g = G - 1
                else:
                    g = k >> 56
                hb[t, g] += vals[i] & 0xFFFFFF
                if s > mx[t, g]:
                    mx[t, g] = s
    off = np.zeros(G + 1, np.int64)
    for g in range(G):
        off[g + 1] = off[g] + hb[:, g].sum()
    dest = np.empty((T, G), np.int64)
    for g in range(G):
        acc = off[g]
        for t in range(T):
            dest[t, g] = acc
            acc += hb[t, g]
    out = np.empty(off[G], np.uint8)
    for t in prange(T):
        d = dest[t].copy()
        for i in range(lstart[t], lstart[t] + nl[t]):
            k = keys[i]
            if k != sent:
                s = (k >> 20) & 0xFFFFFFFFF
                if by_start:
                    g = ((s - lo) * G) // span
                    if g >= G:
                        g = G - 1
                else:
                    g = k >> 56
                v = vals[i]
                a = v >> 24
                ln = v & 0xFFFFFF
                out[d[g] : d[g] + ln] = buf[a : a + ln]
                d[g] += ln
    gmax = np.zeros(G, np.int64)
    for g in range(G):
        gmax[g] = mx[:, g].max()
    return out, off, gmax


# --------------------------------------------------------------------------
# pipeline driver
# --------------------------------------------------------------------------
class Timer:
    def __init__(self, enabled: bool):
        self.enabled = enabled
        self.t0 = self.t = time.perf_counter()
        self.rows: list[tuple[str, float]] = []

    def lap(self, name: str) -> None:
        if not self.enabled:
            return
        now = time.perf_counter()
        self.rows.append((name, now - self.t))
        self.t = now

    def report(self) -> None:
        if self.enabled:
            tot = time.perf_counter() - self.t0
            for name, dt in self.rows:
                sys.stderr.write(f"  {name:<20s} {dt:8.3f} s  {100 * dt / tot:5.1f}%\n")
            sys.stderr.write(f"  {'TOTAL (in-process)':<20s} {tot:8.3f} s\n")


class Segment:
    """Parsed view of buf[a:z] (whole lines): per-line keys/vals and per-rank statistics."""

    __slots__ = ("nl", "lstart", "keys", "vals", "cnt", "mxs", "bad")

    def __init__(self, buf, a, z, tab, K, threads):
        T = int(max(1, min(4 * threads, (z - a) >> 20)))
        bounds, self.nl = chunk_lines(buf[a:z], T)
        bounds += a
        self.lstart = np.zeros(T, np.int64)
        np.cumsum(self.nl[:-1], out=self.lstart[1:])
        L = int(self.nl.sum())
        self.keys = np.empty(L, np.int64)
        self.vals = np.empty(L, np.int64)
        self.cnt, self.mxs, self.bad = parse_chunks(buf, bounds, self.lstart, *tab, K, self.keys, self.vals)
        b = self.bad.sum(0)
        if b[0] or b[1]:
            raise OverflowError(f"{b[0]} malformed / {b[1]} out-of-budget lines in selected chromosomes")


def decompress_and_parse(paths, tab, K, threads, dthreads):
    """In-memory mode: decompress files back-to-back into one preallocated buffer (readinto,
    no copies) while the previous file is parsed by Numba in a helper thread (GIL released)."""
    cap = sum(_size_hint(p) for p in paths) + len(paths)
    buf = np.empty(cap, dtype=np.uint8)  # virtual: untouched pages are never committed
    o = 0
    step = 64 << 20
    futs = []
    with ThreadPoolExecutor(1) as parser:
        for p in paths:
            start = o
            with _open_stream(p, dthreads) as fh:
                while True:
                    if cap - o < step + 1:  # grow (rare: hint too small, e.g. multi-member gzip)
                        cap = 2 * cap + step
                        nbuf = np.empty(cap, dtype=np.uint8)
                        nbuf[:o] = buf[:o]
                        buf = nbuf
                    n = fh.readinto(memoryview(buf)[o : o + step])
                    if not n:
                        break
                    o += n
            if o > start and buf[o - 1] != 10:
                buf[o] = 10
                o += 1
            if o > start:
                futs.append(parser.submit(Segment, buf, start, o, tab, K, threads))
        segs = [f.result() for f in futs]
    return buf, segs


class Sink:
    """Output file written with positional writes from a small ring of part buffers."""

    def __init__(self, path: str, part_bytes: int = 64 << 20, nbuf: int = 3):
        self.fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_BINARY", 0), 0o644)
        self.lock = None if hasattr(os, "pwrite") else __import__("threading").Lock()
        self.pos = 0
        self.part_bytes = part_bytes
        self.ring = [None] * nbuf
        self.pending = [None] * nbuf
        self.k = 0
        self.pool = ThreadPoolExecutor(2)

    def buffer(self, nbytes: int) -> np.ndarray:
        """Next free ring buffer with at least nbytes (waits for its previous write)."""
        i = self.k % len(self.ring)
        if self.pending[i] is not None:
            self.pending[i].result()
            self.pending[i] = None
        if self.ring[i] is None or self.ring[i].size < nbytes:
            self.ring[i] = np.empty(max(nbytes, self.part_bytes), np.uint8)
        return self.ring[i]

    def submit(self, arr: np.ndarray, nbytes: int) -> None:
        i = self.k % len(self.ring)
        fd, at, mv = self.fd, self.pos, memoryview(arr)[:nbytes]

        lock = self.lock

        def put():
            a = 0
            if lock is None:
                while a < nbytes:
                    a += os.pwrite(fd, mv[a:], at + a)
                return
            with lock:  # Windows: no pwrite, so seek + write under a lock
                os.lseek(fd, at, os.SEEK_SET)
                while a < nbytes:
                    a += os.write(fd, mv[a:])

        self.pending[i] = self.pool.submit(put)
        self.pos += nbytes
        self.k += 1

    def write_bytes(self, arr: np.ndarray) -> None:
        n = int(arr.size)
        b = self.buffer(n)
        b[:n] = arr
        self.submit(b, n)

    def close(self) -> None:
        for p in self.pending:
            if p is not None:
                p.result()
        self.pool.shutdown()
        if stat.S_ISREG(os.fstat(self.fd).st_mode):   # not for /dev/null or other devices
            os.ftruncate(self.fd, self.pos)
        os.close(self.fd)


def spill_dir_for(out_path: str) -> str:
    """Default spill directory: next to the output, or the system temp directory when that is not
    writable (e.g. --output /dev/null)."""
    import tempfile
    d = os.path.dirname(os.path.abspath(out_path))
    return d if os.access(d, os.W_OK) else tempfile.gettempdir()


def plan_buckets(segs, K, coarse):
    """Karyotype prior: chromosome c gets round(B * n_c / N) coarse buckets; inside its block
    bucket = floor(start * f_c), f_c = buckets_c / (max_start_c + 1)."""
    n_c = np.zeros(K, np.int64)
    M_c = np.zeros(K, np.int64)
    for s in segs:
        n_c += s.cnt.sum(0)
        M_c = np.maximum(M_c, s.mxs.max(0))
    N = int(n_c.sum())
    Bc = max(1, N // max(1, coarse))
    cB = np.where(n_c > 0, np.maximum(1, np.rint(Bc * n_c / max(N, 1))), 0).astype(np.int64)
    cbase = np.zeros(K, np.int64)
    np.cumsum(cB[:-1], out=cbase[1:])
    f = cB.astype(np.float64) / (M_c.astype(np.float64) + 1.0)
    return N, n_c, cB, cbase, int(cB.sum()), f


def sort_segments(buf, segs, K, sink, coarse=4096, tau=32, timer=None, stats=None):
    """KaryoSort core on already-parsed segments of buf; appends the sorted lines to sink."""
    N, n_c, cB, cbase, Btot, f = plan_buckets(segs, K, coarse)
    if N == 0:
        return 0
    # stable scatter: histogram rows = (segment, chunk) in input order
    hists = [bucket_hist(s.keys, s.lstart, s.nl, f, cB, cbase, Btot) for s in segs]
    hist = np.vstack(hists)
    btot = hist.sum(0)
    bstart = np.zeros(Btot, np.int64)
    np.cumsum(btot[:-1], out=bstart[1:])
    dest = np.cumsum(hist, axis=0) - hist + bstart[None, :]
    okeys = np.empty(N, np.int64)
    ovals = np.empty(N, np.int64)
    r = 0
    for s, h in zip(segs, hists):
        scatter(s.keys, s.vals, s.lstart, s.nl, f, cB, cbase, dest[r : r + h.shape[0]], okeys, ovals)
        r += h.shape[0]
        s.keys = s.vals = None  # free per-line arrays as soon as they are scattered
    del hists, hist, dest
    if timer:
        timer.lap("bucket+scatter")
    sort_buckets(okeys, ovals, bstart, btot, f, cB, cbase, tau)
    del okeys
    if timer:
        timer.lap("sort")
    bb = bucket_bytes(ovals, bstart, btot)
    obyte = np.zeros(Btot + 1, np.int64)
    np.cumsum(bb, out=obyte[1:])
    total = int(obyte[-1])
    # pipelined gather -> pwrite through the sink's bounded ring buffers
    b0 = 0
    while b0 < Btot:
        b1 = int(np.searchsorted(obyte, obyte[b0] + sink.part_bytes, side="right")) - 1
        b1 = min(max(b1, b0 + 1), Btot)
        nbytes = int(obyte[b1] - obyte[b0])
        out = sink.buffer(nbytes)
        gather(buf, ovals, bstart, btot, obyte - obyte[b0], out, b0, b1)
        sink.submit(out, nbytes)
        b0 = b1
    if timer:
        timer.lap("gather+write")
    if stats is not None:
        q = 1.0 / Btot
        p = btot / N
        stats.update(N=stats.get("N", 0) + N, buckets=stats.get("buckets", 0) + Btot,
                     chi2=float(((p - q) ** 2 / q).sum()), max_bucket=max(stats.get("max_bucket", 0), int(btot.max())))
    return total


# ---------------------------- external (bounded-memory) mode ------------------------------
def _stream_blocks(paths, block, dthreads, low_mem=True):
    """Yield (buf, z): buf[:z] holds whole lines only; at most ~block bytes per yield."""
    buf = np.empty(block + (1 << 20), np.uint8)
    for p in paths:
        carry = 0
        with _open_stream(p, dthreads, low_mem) as fh:
            eof = False
            while not eof:
                o = carry
                while o < block:
                    n = fh.readinto(memoryview(buf)[o:block])
                    if not n:
                        eof = True
                        break
                    o += n
                if eof:
                    if o and buf[o - 1] != 10:
                        buf[o] = 10
                        o += 1
                    z = o
                else:
                    w = min(o, 1 << 20)
                    nlpos = np.flatnonzero(buf[o - w : o][::-1] == 10)
                    if nlpos.size == 0 and w < o:
                        nlpos = np.flatnonzero(buf[:o][::-1] == 10)
                    if nlpos.size == 0:  # one line longer than the block: grow
                        nb_ = np.empty(2 * buf.size, np.uint8)
                        nb_[:o] = buf[:o]
                        buf, block = nb_, 2 * block
                        carry = o
                        continue
                    z = o - int(nlpos[0])
                if z:
                    yield buf, z
                carry = o - z
                if carry:
                    buf[:carry] = buf[z:o].copy()


def _partition_to_files(blocks, tab, K, threads, G, by_start, lo, span, paths_out):
    """Stream blocks, append each line to its group's spill file; returns per-group max start."""
    gmax = np.zeros(G, np.int64)
    fhs = [None] * G

    def write_groups(staging, off):  # runs on the writer thread (file writes release the GIL)
        for g in np.flatnonzero(off[1:] > off[:-1]):
            if fhs[g] is None:
                fhs[g] = open(paths_out[g], "ab")
            fhs[g].write(memoryview(staging)[off[g] : off[g + 1]])

    pending = None
    try:
        # block i is written while block i+1 is decompressed, parsed and grouped
        with ThreadPoolExecutor(1) as writer:
            for buf, z in blocks:
                seg = Segment(buf, 0, z, tab, K, threads)
                staging, off, mx = group_lines(buf, seg.keys, seg.vals, seg.lstart, seg.nl, G, by_start, lo, span)
                del seg
                np.maximum(gmax, mx, out=gmax)
                if pending is not None:
                    pending.result()
                pending = writer.submit(write_groups, staging, off)
                del staging
            if pending is not None:
                pending.result()
    finally:
        for fh in fhs:
            if fh is not None:
                fh.close()
    return gmax


def _load_spill(path):
    size = os.path.getsize(path)
    buf = np.empty(size + 1, np.uint8)
    with open(path, "rb", buffering=0) as fh:
        o = 0
        while o < size:
            o += fh.readinto(memoryview(buf)[o:size])
    return buf, size


def _sort_spill(path, lo, hi, tab, K, threads, sink, text_budget, coarse, tau, depth=0, pre=None):
    """Sort one spill file (single chromosome, starts in [lo, hi]); split by start range
    (uniform prior) while it is larger than the in-memory budget.  `pre` = (buf, size) if the
    file was already read by the prefetcher."""
    size = os.path.getsize(path)
    if size == 0:
        os.unlink(path)
        return
    if size <= text_budget or hi <= lo or depth >= 6:
        buf, size = pre if pre is not None else _load_spill(path)
        os.unlink(path)
        seg = Segment(buf, 0, size, tab, K, threads)
        sort_segments(buf, [seg], K, sink, coarse, tau)
        return
    G = int(min(4096, 2 * -(-size // text_budget)))
    span = hi - lo + 1
    subs = [f"{path}.{g}" for g in range(G)]
    _partition_to_files(_stream_blocks([path], max(16 << 20, text_budget // 2), 1), tab, K, threads,
                        G, True, lo, span, subs)
    os.unlink(path)
    for g in range(G):
        if os.path.exists(subs[g]):
            glo = lo + (span * g) // G
            ghi = lo + (span * (g + 1)) // G - 1
            _sort_spill(subs[g], glo, ghi, tab, K, threads, sink, text_budget, coarse, tau, depth + 1)


def run_external(paths, tab, K, sink, threads, budget, tmpdir, coarse, tau, timer):
    import tempfile

    text_budget = max(16 << 20, budget // 3)  # in-memory sort needs ~1.7x the text it sorts
    block = int(min(1 << 30, max(16 << 20, budget // 4)))
    spill = tempfile.mkdtemp(prefix="ks_spill_", dir=tmpdir)
    try:
        files = [os.path.join(spill, f"r{r}.bed") for r in range(K)]
        low_mem = budget < (3 << 30)  # rapidgzip's cache would not fit a small budget
        gmax = _partition_to_files(_stream_blocks(paths, block, min(threads, 16), low_mem), tab, K, threads,
                                   K, False, 0, 1, files)
        if timer:
            timer.lap("partition(spill)")
        order = [r for r in range(K) if os.path.exists(files[r])]
        # read spill r+1 while spill r is sorted (only spills that will be sorted in one piece)
        with ThreadPoolExecutor(1) as reader:
            fut = None
            for i, r in enumerate(order):
                pre = fut.result() if fut is not None else None
                fut = None
                if i + 1 < len(order) and 0 < os.path.getsize(files[order[i + 1]]) <= text_budget:
                    fut = reader.submit(_load_spill, files[order[i + 1]])
                _sort_spill(files[r], 0, int(gmax[r]), tab, K, threads, sink, text_budget, coarse, tau, pre=pre)
                del pre
        if timer:
            timer.lap("sort spills")
    finally:
        import shutil

        shutil.rmtree(spill, ignore_errors=True)


# ---------------------------------- memory budget ----------------------------------------
def available_memory() -> int:
    try:
        with open("/proc/meminfo") as fh:
            for line in fh:
                if line.startswith("MemAvailable:"):
                    return int(line.split()[1]) * 1024
    except OSError:
        pass
    if sys.platform == "win32":
        try:
            import ctypes

            class MEMORYSTATUSEX(ctypes.Structure):
                _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong),
                            ("ullTotalPhys", ctypes.c_ulonglong), ("ullAvailPhys", ctypes.c_ulonglong),
                            ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong),
                            ("ullTotalVirtual", ctypes.c_ulonglong), ("ullAvailVirtual", ctypes.c_ulonglong),
                            ("ullAvailExtendedVirtual", ctypes.c_ulonglong)]

            st = MEMORYSTATUSEX()
            st.dwLength = ctypes.sizeof(MEMORYSTATUSEX)
            if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(st)):
                return int(st.ullAvailPhys)
        except (OSError, AttributeError):
            pass
        return 4 << 30
    try:
        return os.sysconf("SC_AVPHYS_PAGES") * os.sysconf("SC_PAGE_SIZE")
    except (ValueError, OSError, AttributeError):
        pass
    try:  # macOS has no SC_AVPHYS_PAGES: count free + inactive + purgeable pages from vm_stat
        import re
        import subprocess

        out = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=5).stdout
        page = int(re.search(r"page size of (\d+)", out).group(1))
        pages = sum(int(m) for m in re.findall(r"Pages (?:free|inactive|purgeable):\s+(\d+)", out))
        if pages:
            return pages * page
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        pass
    try:
        return os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") // 2
    except (ValueError, OSError, AttributeError):
        return 4 << 30


def parse_size(s: str) -> int:
    s = s.strip().upper()
    mult = {"K": 1 << 10, "M": 1 << 20, "G": 1 << 30, "T": 1 << 40}
    if s and s[-1] in mult:
        return int(float(s[:-1]) * mult[s[-1]])
    return int(s)


def estimate_text_bytes(paths) -> int:
    """Decompressed-size estimate: gzip ISIZE when plausible, else 5x the compressed size."""
    tot = 0
    for p in paths:
        csize = os.path.getsize(p)
        with open(p, "rb") as fh:
            if fh.read(2) != b"\x1f\x8b":
                tot += csize
                continue
            fh.seek(-4, 2)
            isize = int.from_bytes(fh.read(4), "little")
        tot += isize if isize >= 2 * csize else 5 * csize
    return tot


def estimate_bytes_per_line(paths, sample=4 << 20) -> float:
    """Mean line length from the first few MB of the first non-empty input (cheap, single thread).
    Memory need scales with lines (32 B/line of keys), not only with bytes, so short-line inputs
    need more than 1.8x the text."""
    import gzip

    for p in paths:
        try:
            with open(p, "rb") as fh:
                gz = fh.read(2) == b"\x1f\x8b"
            with (gzip.open(p, "rb") if gz else open(p, "rb")) as fh:
                head = fh.read(sample)
        except OSError:
            continue
        n = head.count(b"\n")
        if n:
            return max(8.0, len(head) / n)
    return 48.0


def run(paths, names, out_path, threads, coarse=4096, tau=32, mem=None, mode="auto", tmpdir=None,
        timer=None, stats=None):
    K = len(names)
    if K > MAX_RANKS:
        raise OverflowError(f"{K} selected chromosomes > {MAX_RANKS}")
    if K == 0:
        open(out_path, "wb").close()
        return "memory"
    tab = build_table(names)
    budget = mem if mem else available_memory() // 2
    est = estimate_text_bytes(paths)
    lines = est / estimate_bytes_per_line(paths)
    # text + (key,val) arrays before/after scatter + decompressor cache and ring buffers (grows with S)
    need = int(est + 34 * lines + max(1 << 30, 0.3 * est))
    if mode == "auto":
        mode = "memory" if need <= budget else "external"
    sink = Sink(out_path, part_bytes=int(min(64 << 20, max(8 << 20, budget // 16))))
    try:
        if mode == "memory":
            buf, segs = decompress_and_parse(paths, tab, K, threads, min(threads, 16))
            if timer:
                timer.lap("decompress+parse")
            sort_segments(buf, segs, K, sink, coarse, tau, timer, stats)
        else:
            run_external(paths, tab, K, sink, threads, budget,
                         tmpdir or spill_dir_for(out_path), coarse, tau, timer)
    finally:
        sink.close()
    if timer:
        timer.lap("flush")
    return mode


# ---------------------------------- portable engine --------------------------------------
_NUM = None


def _gnu_numeric(field: bytes):
    """Key of `LC_ALL=C sort -n` for one field: leading blanks, optional '-', digits, optional
    '.digits'; anything else counts as 0.  Exact for any number of digits."""
    global _NUM
    if field.isdigit():
        return int(field)
    if _NUM is None:
        import re

        _NUM = re.compile(rb"[ \t]*(-?)(\d*)(?:\.(\d*))?")
    m = _NUM.match(field)
    sign, ip, fp = m.group(1), m.group(2), (m.group(3) or b"").rstrip(b"0")
    if not ip and not fp:
        return 0
    if not fp:
        return -int(ip) if sign else int(ip)
    from fractions import Fraction

    v = Fraction(int((ip or b"0") + fp), 10 ** len(fp))
    return -v if sign else v


def run_portable(paths, names, out_path) -> int:
    """Pure-Python engine: same output as the fast path and as `sort -s` (stable ties), for any
    input: malformed fields, coordinates beyond 2^36, fragments of 1 Mb or more, more than 127
    selected chromosomes, or no Numba.  Slower and holds the selected lines in memory."""
    rank = {nm: r for r, nm in enumerate(names)}
    groups = [[] for _ in names]
    for p in paths:
        with _open_stream(p, 1, low_mem=True) as fh:
            rest = b""
            while True:
                block = fh.read(16 << 20)
                if not block:
                    break
                lines = (rest + block).split(b"\n")
                rest = lines.pop()
                for ln in lines:
                    r = rank.get(ln.split(b"\t", 1)[0])
                    if r is not None:
                        groups[r].append(ln)
            if rest:
                r = rank.get(rest.split(b"\t", 1)[0])
                if r is not None:
                    groups[r].append(rest)

    def key(ln):
        f = ln.split(b"\t", 3)
        return (_gnu_numeric(f[1]) if len(f) > 1 else 0, _gnu_numeric(f[2]) if len(f) > 2 else 0)

    n = 0
    with open(out_path, "wb") as out:
        for g in groups:
            if g:
                g.sort(key=key)  # stable: ties keep input order
                out.write(b"\n".join(g))
                out.write(b"\n")
                n += len(g)
    return n


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        prog="karyosort",
        description="KaryoSort: keep the BED lines whose chromosome is in a selection file and sort them "
                    "in that order, then by start and end. Ties keep input order (same bytes as `sort -s`).",
        epilog="example: karyosort -c selection.tsv --output sorted.bed run1.bed.gz run2.bed.gz")
    ap.add_argument("-V", "--version", action="version", version=f"karyosort {__version__}")
    ap.add_argument("-s", "--sample", help="sample name, e.g. X (needed unless --output is given)")
    ap.add_argument("-c", "--selection", required=True, help="selection file (one chromosome per line, in order)")
    ap.add_argument("-o", "--outdir", default="sorted_bed_file_per_sample")
    ap.add_argument("-n", "--tag", help="selection tag used in the output name (default: from selection file name)")
    ap.add_argument("--output", help="explicit output path (overrides --outdir naming)")
    ap.add_argument("-j", "--threads", type=int, default=os.cpu_count() or 1)
    ap.add_argument("-m", "--mem", help="memory budget, e.g. 4G (default: 50%% of available RAM)")
    ap.add_argument("--mode", choices=["auto", "memory", "external"], default="auto",
                    help="auto = in-memory if it fits the budget, else external (spill to disk)")
    ap.add_argument("--tmpdir", help="spill directory for external mode (default: output directory)")
    ap.add_argument("--coarse", type=int, default=4096, help="target records per coarse bucket")
    ap.add_argument("--tau", type=int, default=32, help="insertion-sort threshold")
    ap.add_argument("--timings", action="store_true", help="print per-stage timings to stderr")
    ap.add_argument("--stats", action="store_true", help="print bucket statistics (chi^2) to stderr")
    ap.add_argument("--engine", choices=["auto", "fast", "portable"], default="auto",
                    help="fast = Numba engine (exit status 3 if the input is outside its limits); "
                         "portable = pure Python, any input; auto (default) = fast, else portable")
    ap.add_argument("inputs", nargs="+", help="BED files (.bed or .bed.gz) of the sample")
    a = ap.parse_args(argv)
    if not a.sample and not a.output:
        ap.error("give -s SAMPLE (output: OUTDIR/SAMPLE.TAG.sorted.bed) or --output FILE")
    for f in [a.selection, *a.inputs]:
        if not os.path.isfile(f):
            ap.error(f"file not found: {f}")

    timer = Timer(a.timings)
    names = load_selection(a.selection)
    tag = a.tag or selection_tag(a.selection)
    out_path = a.output or os.path.join(a.outdir, f"{a.sample}.{tag}.sorted.bed")
    if os.path.exists(out_path) and any(os.path.samefile(out_path, f) for f in a.inputs):
        ap.error(f"the output would overwrite an input: {out_path}")
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    stats = {} if a.stats else None
    reason = None if HAVE_NUMBA else "numba not available"
    if a.engine == "portable":
        reason = "--engine portable"
    elif reason is None:
        nb.set_num_threads(max(1, min(a.threads, nb.config.NUMBA_NUM_THREADS)))
        try:
            mode = run(a.inputs, names, out_path, a.threads, a.coarse, a.tau,
                       parse_size(a.mem) if a.mem else None, a.mode, a.tmpdir, timer, stats)
        except OverflowError as exc:
            reason = f"fast path not applicable ({exc})"
    if reason is not None:
        if a.engine == "fast":
            sys.stderr.write(f"karyosort: {reason}; use fallback\n")
            return EXIT_FALLBACK
        if a.engine == "auto":
            sys.stderr.write(f"karyosort: {reason}; using the portable engine\n")
        run_portable(a.inputs, names, out_path)
        timer.lap("portable engine")
        mode = "portable"
    if a.timings:
        sys.stderr.write(f"  mode: {mode}\n")
    timer.report()
    if stats:
        sys.stderr.write(f"  stats: N={stats['N']} buckets={stats['buckets']} "
                         f"chi2={stats['chi2']:.4f} max_bucket={stats['max_bucket']}\n")
    print(out_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
