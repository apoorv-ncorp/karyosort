#!/usr/bin/env python3
"""Cross-platform test of the installed tools (Linux, macOS, Windows); no bash or GNU sort needed.

Every engine must give exactly the same bytes as an independent stable sort written here:
  karyosort (fast, 1 thread, external mode, portable engine), and karyosort-rs if KARYOSORT_RS is
  set to its path. Inputs: gzip + plain, ties, unselected chromosomes, CRLF lines, a missing final
  newline. A second input with malformed and out-of-range lines is checked against output produced
  by `LC_ALL=C sort -s` (hard-coded below): the fast engines must refuse it (exit status 3) and the
  portable engine must match GNU.

Usage: python tests/test_cross_platform.py          (after `pip install .`)
"""
import gzip
import os
import random
import shutil
import subprocess
import sys
import tempfile

PY = [sys.executable, "-m", "karyosort"]
RS = os.environ.get("KARYOSORT_RS")
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}{'' if ok else '  ' + detail}")


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def main():
    tmp = tempfile.mkdtemp(prefix="ks_test_")
    sel = os.path.join(tmp, "sel.tsv")
    names = ["chr2", "chr1", "chrX", "chr10"]  # deliberately not in natural order
    with open(sel, "w", newline="\n") as fh:
        fh.write("# selection\n" + "\n".join(names) + "\n\n")

    rnd = random.Random(20261205)
    chroms = names + ["chrM", "chrUn_KI270302v1", "chr3"]
    lines = []
    for i in range(60000):
        c = rnd.choice(chroms)
        s = rnd.randrange(0, 2000) * 50  # many equal starts -> ties
        e = s + rnd.choice([53, 100, 167, 167, 334])
        end = "\r\n" if i % 997 == 0 else "\n"
        lines.append(f"{c}\t{s}\t{e}\tid{i}\t{rnd.randrange(61)}\t{'+-'[i % 2]}{end}".encode())
    a, b = lines[:30000], lines[30000:]
    pa, pb = os.path.join(tmp, "a.bed.gz"), os.path.join(tmp, "b.bed")
    with gzip.open(pa, "wb") as fh:
        fh.writelines(a)
    with open(pb, "wb") as fh:
        fh.write(b"".join(b).rstrip(b"\n"))  # no final newline

    # independent reference: filter + stable sort by (selection rank, start, end)
    rank = {n.encode(): r for r, n in enumerate(names)}
    sel_lines = [ln if ln.endswith(b"\n") else ln + b"\n" for ln in a + b]
    sel_lines = [ln for ln in sel_lines if ln.split(b"\t", 1)[0] in rank]
    sel_lines.sort(key=lambda ln: (rank[ln.split(b"\t", 1)[0]], int(ln.split(b"\t")[1]), int(ln.split(b"\t")[2])))
    expected = b"".join(sel_lines)
    print(f"test data: {len(lines)} lines, {len(sel_lines)} selected, in {tmp}")

    def same(path):
        with open(path, "rb") as fh:
            return fh.read() == expected

    variants = {
        "karyosort (fast engine)": [],
        "karyosort -j 1": ["-j", "1"],
        "karyosort --mode external": ["--mode", "external", "--mem", "1M"],
        "karyosort --engine portable": ["--engine", "portable"],
    }
    for name, extra in variants.items():
        out = os.path.join(tmp, "out.bed")
        r = run(PY + ["-c", sel, "--output", out, *extra, pa, pb])
        check(name, r.returncode == 0 and same(out), r.stderr.strip())

    r = run(PY + ["-s", "S1", "-c", sel, "-o", os.path.join(tmp, "res"), pa, pb])
    named = os.path.join(tmp, "res", "S1.sel.sorted.bed")
    check("output naming OUTDIR/SAMPLE.TAG.sorted.bed", r.returncode == 0 and os.path.isfile(named) and same(named),
          r.stderr.strip())
    r = run([sys.executable, "-m", "karyosort_verify", sel, named, pa, pb])
    check("karyosort-verify", r.returncode == 0 and "VERIFIED" in r.stdout, r.stdout[-300:])
    r = run(PY + ["-c", sel, "--output", pb, pb])
    check("refuses to overwrite an input", r.returncode == 2)

    # GNU-derived expected output for inputs outside the fast path
    edge = os.path.join(tmp, "edge.bed")
    with open(edge, "wb") as fh:
        fh.write(b"chr2\t5\t9\tx\r\nchr1\t3\t4\nchrM\t1\t2\nchr1\t-5\t7\tneg\nchr1\tabc\t1\tbad\n"
                 b"chr1\t99999999999\t99999999999\tbig\nchr1\t10\t3000000\tlong\nchr1\t3\t4\tdup")
    sel2 = os.path.join(tmp, "sel2.tsv")
    with open(sel2, "w", newline="\n") as fh:
        fh.write("chr1\nchr2\n")
    gnu = (b"chr1\t-5\t7\tneg\nchr1\tabc\t1\tbad\nchr1\t3\t4\nchr1\t3\t4\tdup\nchr1\t10\t3000000\tlong\n"
           b"chr1\t99999999999\t99999999999\tbig\nchr2\t5\t9\tx\r\n")
    out = os.path.join(tmp, "edge_out.bed")
    r = run(PY + ["-c", sel2, "--output", out, edge])
    check("edge input: auto -> portable engine, same bytes as GNU sort -s",
          r.returncode == 0 and open(out, "rb").read() == gnu, r.stderr.strip())
    r = run(PY + ["-c", sel2, "--output", out, "--engine", "fast", edge])
    check("edge input: --engine fast exits 3", r.returncode == 3, str(r.returncode))

    if RS:
        r = run([RS, "--version"])
        check("karyosort-rs --version", r.returncode == 0 and r.stdout.startswith("karyosort-rs"), r.stderr)
        out = os.path.join(tmp, "rs.bed")
        for extra in ([], ["-j", "1"]):
            r = run([RS, "-c", sel, "--output", out, *extra, pa, pb])
            check(f"karyosort-rs {' '.join(extra)}".rstrip(), r.returncode == 0 and same(out), r.stderr.strip())
        r = run([RS, "-c", sel2, "--output", out, edge])
        check("karyosort-rs: edge input exits 3", r.returncode == 3, str(r.returncode))
    else:
        print("(KARYOSORT_RS not set: karyosort-rs not tested)")

    if all(results):
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"----\npassed: {sum(results)}  failed: {len(results) - sum(results)}")
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
