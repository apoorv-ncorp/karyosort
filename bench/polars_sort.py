#!/usr/bin/env python3
"""Competitor: Polars (multithreaded, Rust) filter + stable sort by (rank, start, end).
Usage: polars_sort.py SELECTION OUT FILE..."""
import sys
import polars as pl
sel, out, files = sys.argv[1], sys.argv[2], sys.argv[3:]
names = []
for l in open(sel):
    t = l.split()
    if t and t[0] not in names:
        names.append(t[0])
rank = pl.DataFrame({"column_0": names, "_r": list(range(len(names)))}, schema={"column_0": pl.Utf8, "_r": pl.Int32})
frames = [pl.read_csv(f, separator="\t", has_header=False, infer_schema=False, quote_char=None).lazy()
          for f in files]  # read_csv transparently decompresses .gz (scan_csv does not)
lf = (pl.concat(frames, how="vertical")
        .join(rank.lazy(), on="column_0", how="inner", maintain_order="left")
        .with_columns(pl.col("column_1").cast(pl.Int64).alias("_s"), pl.col("column_2").cast(pl.Int64).alias("_e"))
        .sort(["_r", "_s", "_e"], maintain_order=True)
        .drop(["_r", "_s", "_e"]))
lf.collect().write_csv(out, separator="\t", include_header=False, quote_style="never")
