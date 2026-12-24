#!/usr/bin/env python3
"""verify.py -- independent correctness check for a Quick Bed Sort output.

Checks, without reusing any code from karyosort.py:
  1. completeness : output line count == number of input lines whose chrom is selected
  2. content      : output is a permutation of those lines (order-independent 64-bit multiset hash)
  3. order        : (selection rank, start, end) never decreases
  4. no foreign   : every output chromosome is in the selection file

Usage: karyosort-verify SELECTION OUTPUT.bed INPUT.bed[.gz] [INPUT ...]
"""
import gzip
import hashlib
import sys


def opener(path):
    with open(path, "rb") as fh:
        gz = fh.read(2) == b"\x1f\x8b"
    if not gz:
        return open(path, "rb")
    try:
        from isal import igzip
        return igzip.open(path, "rb")
    except ImportError:
        return gzip.open(path, "rb")


def h64(line: bytes) -> int:
    return int.from_bytes(hashlib.blake2b(line, digest_size=8).digest(), "little")


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    sel, outp, inputs = sys.argv[1], sys.argv[2], sys.argv[3:]
    rank = {}
    with open(sel, "rb") as fh:
        for raw in fh:
            t = raw.split()
            if t and not t[0].startswith(b"#") and t[0] not in rank:
                rank[t[0]] = len(rank)

    n_in = 0
    acc_in = 0
    for p in inputs:
        with opener(p) as fh:
            for line in fh:
                if not line.endswith(b"\n"):
                    line += b"\n"
                if line.split(b"\t", 1)[0] in rank:
                    n_in += 1
                    acc_in = (acc_in + h64(line)) & 0xFFFFFFFFFFFFFFFF

    n_out = 0
    acc_out = 0
    prev = (-1, -1, -1)
    errors = 0
    with open(outp, "rb") as fh:
        for ln, line in enumerate(fh, 1):
            n_out += 1
            acc_out = (acc_out + h64(line)) & 0xFFFFFFFFFFFFFFFF
            f = line.split(b"\t", 3)
            r = rank.get(f[0])
            if r is None:
                errors += 1
                if errors <= 5:
                    print(f"line {ln}: chromosome {f[0]!r} not in selection")
                continue
            cur = (r, int(f[1]), int(f[2]))
            if cur < prev:
                errors += 1
                if errors <= 5:
                    print(f"line {ln}: order violation {prev} -> {cur}")
            prev = cur

    ok = True
    print(f"selected input lines : {n_in}")
    print(f"output lines         : {n_out}  {'OK' if n_in == n_out else 'MISMATCH'}")
    ok &= n_in == n_out
    print(f"multiset hash        : {'OK' if acc_in == acc_out else 'MISMATCH'}")
    ok &= acc_in == acc_out
    print(f"order / foreign lines: {'OK' if errors == 0 else f'{errors} errors'}")
    ok &= errors == 0
    print("VERIFIED" if ok else "FAILED")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
