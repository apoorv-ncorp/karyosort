# cfDNA-14M: main public benchmark dataset (plasma cell-free DNA)
Run: 2026-12-04, Intel Core Ultra 9 275HX, WSL2 (15 GB visible), 24 threads. Raw log: `results_cfdna14m_raw.log`.

## Data
- **Source:** plasma cfDNA of a healthy donor, sample IH02 of Snyder et al. 2016 (*Cell* 164:57–68), GEO GSE71378, SRA SRR2130051, single-stranded library. hg38 fragments as processed by FinaleDB (entry EE86275; Zheng et al. 2021, *Bioinformatics* 37:2502–2503), public download without login:
  `https://s3.us-east-2.amazonaws.com/finaledb.epifluidlab.cchmc.org/entries/EE86275/hg38/EE86275.hg38.frag.tsv.bgz`
  (2,570,392,725 bytes, md5 `399c2aad164be60060119a53e4d84d27`, 456.7 M fragments; columns chrom, start, end, MAPQ, strand).
- **Subset:** `bench/prep_cfdna.sh` takes a seeded Bernoulli sample, shuffles it by a seeded random key, keeps 13,835,737 lines (the size of the original course dataset), writes BED6 (`chrom start end . MAPQ strand`) and splits the lines alternately into `shuf.a.bed.gz` and `shuf.b.bed.gz` (`gzip -6`, 70.1 MB each).
- **Properties:**
  - 426.7 MB of text; 13,780,382 lines (424.9 MB) on chr1–22, X, Y; 55,355 lines on 116 other contigs;
  - fragment lengths 2–431 bp (99.993% in 24–700 bp); mononucleosomal peak 167 bp; short-fragment peak 53 bp; 26.1% of fragments < 100 bp;
  - largest start 248,946,357;
  - χ² = 0.082 against the prior over 3,366 buckets; largest bucket 32,106 lines.

## Table 1 (selection order, `bench/benchmark.sh`, median of 3 runs)
| method | wall (s) | peak RSS (MB) | output vs GNU reference |
|---|---:|---:|---|
| decorate–sort–undecorate script | 13.69 | 201 | unstable ties |
| GNU sort 9.7, tuned | 8.07 | 2750 | reference |
| uutils sort 0.8.0, tuned | 8.10 | 2336 | identical |
| bedtools sort -g | 15.83 | 5472 | ties by start only (36,599 adjacent pairs out of end order) |
| Polars 2.1 | 2.61 | 5502 | identical |
| packed key + NumPy argsort | 2.93 | 2083 | identical |
| fallback engine (mawk + GNU sort) | 5.54 | 92 | identical |
| KaryoSort-py | 1.03 | 1369 | identical |
| KaryoSort-py, 1 thread | 2.31 | 1001 | identical |
| KaryoSort-C | 0.58 | 831 | identical |
| KaryoSort-Rust | 0.57 | 831 | identical |
| KaryoSort-py, external, 512 MB | 1.80 | 484 | identical |

## Table 2 (lexicographic order, `bench/bench_specialists.sh`)
| input | method | wall (s) | peak RSS (MB) | output |
|---|---|---:|---:|---|
| plain | sort-bed | 7.12 | 740 | same interval order, different ties |
| plain | GNU sort 9.7, 24 threads | 5.60 | 2718 | reference |
| plain | uutils sort 0.8.0, 24 threads | 4.55 | 2094 | identical |
| plain | KaryoSort-py | 0.90 | 996 | identical |
| gz | zcat + mawk + sort-bed | 7.38 | 740 | same interval order, different ties |
| gz | KaryoSort-py | 0.94 | 1387 | identical |

## Table 2b (selection order, `bench/bench_bedtk.sh`)
| input | method | wall (s) | peak RSS (MB) | output |
|---|---|---:|---:|---|
| plain | bedtk sort -s | 7.20 | 888 | 36,426 adjacent pairs out of end order |
| plain | KaryoSort-py, 1 thread | 1.68 | 987 | identical |
| plain | KaryoSort-py, 24 threads | 0.85 | 996 | identical |
| gz | zcat + mawk + bedtk sort -s | 8.07 | 888 | as above |
| gz | KaryoSort-py, 1 thread | 2.11 | 1001 | identical |
| gz | KaryoSort-py, 24 threads | 1.15 | 1420 | identical |

## Five-dataset row (`bench/bench_ext.sh`)
- Task A (selection order, from gz): C 0.65, Rust 0.57, py 1.06, grit 4.38, GNU 8.10, bedtk 7.88 (ties by start), gsort 14.23 (unstable ties), bedtools 15.73 (ties by start).
- Task B (lexicographic, plain): C 0.38, Rust 0.37, py 1.04, grit 2.20, GNU 5.61, sort-bed 7.32 (unstable ties), bedSort 12.83 (ties by start).

## Stages, floors, ablation, radix, threads, memory
- Stages (3 runs): decompress+parse 0.48–0.55 s (58–61%); bucket+scatter 0.07–0.11 s (9–11%); sort 0.016–0.030 s (2–3%); gather+write 0.20–0.21 s (22–25%); flush 0.03–0.04 s (3–5%); in-process total 0.79–0.94 s; wall 1.08–1.35 s.
- Interpreter start-up and imports (`karyosort.py --help`): 0.20–0.25 s.
- I/O floors: import + parallel decompression 0.28–0.32 s; writing 425 MB from memory 0.08–0.15 s.
- Ablation (bucket+sort): KaryoSort 0.073 s (χ² 0.082, 3,366 buckets); prior + radix 0.065; equal buckets 0.072 (χ² 0.357); MSD radix 0.079 (χ² 1.296, 6,144 buckets). Largest bucket 32,106 in every variant.
- Sort stage vs LSD radix (24 threads): KaryoSort 0.105 s; LSD-8 0.235 (7 passes); LSD-11 0.192 (6 passes). 1 thread: 0.276 / 0.557 / 0.447; NumPy stable argsort 1.438.
- Threads 1/2/4/8/16/24 (best of 2): 2.05 / 1.82 / 1.17 / 0.92 / 0.87 / 0.89 s.
- Memory budgets: 128 MB 1.43–2.19 s at 0.30 GB; 256 MB 1.46–1.96 s at 0.32 GB; 512 MB 1.55–1.88 s at 0.48 GB; auto (memory) 0.91–1.03 s at 1.41 GB. All byte-identical.
- Native tests on this dataset: 32 passed, 0 failed.

## uutils `sort -S <percent>` bug (`bench/uutils_buffer_check.sh`)
Tuned reference pipeline with uutils `sort` in place of GNU `sort`:
- **uutils 0.8.0** (official release binary): `-S 1%`, `-S 10%` and `-S 40%` produced 13,780,383 lines instead of 13,780,382 in 3 of 3 runs on cfDNA-14M: one line was split in two (e.g. `chr9 17106148 17106303 .` / `+`). On ATAC-14M, `-S 1%` and `-S 40%` did the same in 2 of 2 runs. Absolute sizes (`-S 50M`, `1G`, `4G`, `6G`) were byte-identical to GNU.
- **uutils 0.10.0** (Ubuntu's `/usr/bin/sort` on 2026-12-04): correct at `-S 1%`, `-S 40%` and `-S 4G`.
- **Re-check, 2026-12-22**, 2 runs per setting (`-S 1%`, `10%`, `40%`, `4G`):
  - 0.8.0 again gave 13,780,383 lines at every percentage setting; the broken line was `chr9 17106148 17106303 .` with its `+` moved to the end of the output.
  - 0.9.0 (official release binary) and 0.10.0 were byte-identical to GNU at every setting, so the bug was fixed in 0.9.0. Its release notes list PR #12471, "sort: fix incorrect sort ordering/output corruption with long line inputs", a chunk-boundary offset fix in `chunks.rs`.
