#!/usr/bin/env python3
"""Generate synthetic, shuffled cfDNA-like BED runs for testing/benchmarking.

Usage: gen_synth.py OUTDIR [--lines-per-file 7000000] [--files 2] [--mode uniform|clustered|adversarial] [--seed 1]

Columns: chrom start end mapq strand  (tab separated), gzip-compressed.
uniform     : starts ~ uniform over each chromosome (with a centromere-like gap), chroms ~ length
clustered   : 50% of fragments fall in 200 hotspots of 5 kb (ChIP/ATAC-like skew)
adversarial : all selected fragments share one 1 Mb window of chr1 (worst case for the prior)
About 1% of lines are on contigs NOT in the standard selection (chrM, chrEBV, chrUn_*, *_random).
"""
import argparse
import os

import numpy as np
import polars as pl

HG38 = {
    "chr1": 248956422, "chr2": 242193529, "chr3": 198295559, "chr4": 190214555, "chr5": 181538259,
    "chr6": 170805979, "chr7": 159345973, "chr8": 145138636, "chr9": 138394717, "chr10": 133797422,
    "chr11": 135086622, "chr12": 133275309, "chr13": 114364328, "chr14": 107043718, "chr15": 101991189,
    "chr16": 90338345, "chr17": 83257441, "chr18": 80373285, "chr19": 58617616, "chr20": 64444167,
    "chr21": 46709983, "chr22": 50818468, "chrX": 156040895, "chrY": 57227415,
}
EXTRA = {"chrM": 16569, "chrEBV": 171823, "chrUn_KI270302v1": 2274, "chr1_KI270706v1_random": 175055}


def make(n, rng, mode):
    names = list(HG38)
    lens = np.array([HG38[c] for c in names], dtype=np.float64)
    ci = rng.choice(len(names), size=n, p=lens / lens.sum())
    L = lens[ci]
    if mode == "uniform":
        u = rng.random(n)
        # centromere-like gap: no reads in [0.45, 0.48) of each chromosome
        u = np.where((u >= 0.45) & (u < 0.48), u - 0.03, u)
        start = (u * (L - 1000)).astype(np.int64)
    elif mode == "clustered":
        start = (rng.random(n) * (L - 1000)).astype(np.int64)
        hot = rng.random(n) < 0.5
        centres = (rng.random((len(names), 200)) * (lens[:, None] - 10000)).astype(np.int64)
        pick = centres[ci[hot], rng.integers(0, 200, hot.sum())]
        start[hot] = pick + rng.integers(0, 5000, hot.sum())
    else:  # adversarial
        ci[:] = 0
        start = 10_000_000 + rng.integers(0, 1_000_000, n)
    flen = np.where(rng.random(n) < 0.85, rng.normal(167, 15, n),
                    np.where(rng.random(n) < 0.67, rng.normal(330, 30, n), rng.uniform(40, 900, n)))
    flen = np.clip(flen, 30, 1000).astype(np.int64)
    chrom = np.array(names, dtype=object)[ci]
    # ~1% off-target contigs
    off = rng.random(n) < 0.01
    xn = list(EXTRA)
    chrom[off] = np.array(xn, dtype=object)[rng.integers(0, len(xn), off.sum())]
    start[off] = rng.integers(0, 2000, off.sum())
    return pl.DataFrame({
        "chrom": chrom.tolist(),
        "start": start,
        "end": start + flen,
        "mapq": rng.integers(0, 61, n),
        "strand": np.where(rng.random(n) < 0.5, "+", "-").tolist(),
    })


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir")
    ap.add_argument("--lines-per-file", type=int, default=7_000_000)
    ap.add_argument("--files", type=int, default=2)
    ap.add_argument("--mode", default="uniform", choices=["uniform", "clustered", "adversarial"])
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    os.makedirs(a.outdir, exist_ok=True)
    rng = np.random.default_rng(a.seed)
    from isal import igzip
    for k in range(a.files):
        df = make(a.lines_per_file, rng, a.mode)
        tsv = df.write_csv(separator="\t", include_header=False).encode()
        path = os.path.join(a.outdir, f"shuf.{chr(97 + k)}.bed.gz")
        with igzip.open(path, "wb", compresslevel=2) as fh:
            fh.write(tsv)
        print(path, len(tsv), "bytes uncompressed")
    with open(os.path.join(a.outdir, "standard_selection.tsv"), "w") as fh:
        fh.write("\n".join(HG38) + "\n")


if __name__ == "__main__":
    main()
