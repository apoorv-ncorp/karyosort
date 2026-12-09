#!/usr/bin/env python3
"""Order-independent fingerprint of the lines of a (large) text file, streaming, bounded memory.

Prints: <lines> <sum of 64-bit FNV-1a line hashes mod 2^64> <xor of the same hashes>
Two files with equal fingerprints contain the same multiset of lines (with overwhelming probability).
Usage: lineset.py FILE [FILE...]
"""
import sys

import numpy as np
from numba import njit


@njit(cache=True, nogil=True)
def _fold(buf, n, h, h0, state):
    # state: [lines, sum, xor]; h: running hash of the partial line carried across blocks;
    # h0: FNV offset basis, passed in as uint64 (a literal > 2**63 would be typed as float64)
    for i in range(n):
        c = buf[i]
        if c == 10:
            state[0] += 1
            state[1] += h
            state[2] ^= h
            h = h0
        else:
            h = (h ^ np.uint64(c)) * np.uint64(0x100000001B3)
    return h


def fingerprint(path, block=1 << 26):
    buf = np.empty(block, np.uint8)
    state = np.zeros(3, np.uint64)
    h0 = np.uint64(0xCBF29CE484222325)
    h = h0
    last = 10
    with open(path, "rb", buffering=0) as fh:
        while True:
            n = fh.readinto(memoryview(buf))
            if not n:
                break
            # numba returns the uint64 as a Python int; re-wrap it so the next call types it as uint64
            h = np.uint64(_fold(buf, n, h, h0, state))
            last = buf[n - 1]
    if last != 10:  # unterminated last line
        one = np.array([10], np.uint8)
        _fold(one, 1, h, h0, state)
    return int(state[0]), int(state[1]), int(state[2])


if __name__ == "__main__":
    for p in sys.argv[1:]:
        n, s, x = fingerprint(p)
        print(f"{n} {s:016x} {x:016x}")
