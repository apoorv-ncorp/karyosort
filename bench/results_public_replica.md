# ATAC-14M: main public benchmark dataset (10x ATAC fragments)
Run: 2026-11-06. Raw log: `results_public_replica_raw.log`.

## Data
- **Source:** the first 13,835,737 lines of the shuffled 10x Genomics 10k PBMC ATAC v2 fragments (CC BY 4.0), 13.8 M lines.
- **Files:** the lines are split alternately into `shuf.a.bed.gz` and `shuf.b.bed.gz` (`gzip -6`, 110.6 MB each); 621 MB of text in total.
- **After filtering:** 13,830,986 lines lie on chr1–22, X and Y.
- **Fragment properties:**
  - lengths from 1 to 4,684 bp;
  - largest start 248,945,774;
  - χ² = 0.887 over 3,376 buckets; the largest bucket holds 25,830 lines.
- **How to build it:** `bench/prep_ext.sh` followed by the `head` / split step in `bench/results_public_replica_raw.log`.

## Table S2a. Replica of Table 1 (selection order, 24 threads, median of 3 runs)
| method | wall (s) | peak RSS (MB) | output vs GNU reference |
|---|---:|---:|---|
| decorate–sort–undecorate script | 15.84 | 202 | valid order, unstable ties |
| GNU sort 9.7, tuned | 9.12 | 2946 | reference |
| uutils sort 0.8.0, tuned | 9.79 | 2531 | identical |
| bedtools sort -g | 20.22 | 5934 | ties broken by start only |
| Polars 2.1 | 2.95 | 5556 | identical |
| packed key + NumPy argsort | 2.90 | 2623 | identical |
| fallback engine (mawk + GNU sort) | 6.36 | 121 | identical |
| KaryoSort-py | 1.19 | 1752 | identical |
| KaryoSort-py, 1 thread | 2.43 | 1183 | identical |
| **KaryoSort-C** | **0.76** | 1017 | identical |
| KaryoSort-Rust | 0.79 | 1017 | identical |
| KaryoSort-py, external mode, 512 MB budget | 2.14 | 463 | identical |

## Table S2b. All tools (`bench/bench_ext.sh`, median of 3 runs)
**Task A: selection order, from `.gz`**

| method | wall (s) | output |
|---|---:|---|
| KaryoSort-C | 0.90 | identical |
| KaryoSort-Rust | 0.90 | identical |
| KaryoSort-py | 1.71 | identical |
| grit | 5.40 | identical |
| bedtk | 8.61 | ties broken by start only |
| GNU sort | 9.62 | reference |
| gsort | 15.82 | unstable ties |
| bedtools | 21.32 | ties broken by start only |

**Task B: lexicographic order, uncompressed input**

| method | wall (s) | output |
|---|---:|---|
| KaryoSort-Rust | 0.41 | identical |
| KaryoSort-C | 0.50 | identical |
| KaryoSort-py | 1.00 | identical |
| grit | 2.10 | identical |
| GNU sort | 6.21 | reference |
| sort-bed | 7.81 | unstable ties |
| bedSort | 13.22 | ties broken by start only |

## Stage times, floors, ablation, threads, memory (KaryoSort-py)
**Stage times** (3 runs):

| stage | time (s) |
|---|---:|
| decompress + parse | 0.50–0.88 |
| bucket + scatter | 0.055–0.070 |
| sort | 0.022–0.029 |
| gather + write | 0.25–0.28 |
| flush | 0.03–0.06 |

**I/O floors:**
- import + parallel decompression only: 0.37–0.41 s;
- writing 621 MB from memory: 0.13–0.18 s.

**Bucketing ablation** (bucket+sort time):

| variant | time (s) | χ² |
|---|---:|---:|
| count-weighted prior + prior fine level | 0.085 | 0.887 |
| count-weighted prior + radix | 0.072 | 0.887 |
| equal buckets per chromosome + prior fine level | 0.078 | 1.252 |
| MSD radix | 0.084 | 3.346 |

**Thread scaling** (best of 2):

| threads | 1 | 2 | 4 | 8 | 16 | 24 |
|---|---:|---:|---:|---:|---:|---:|
| wall (s) | 2.32 | 2.43 | 1.72 | 1.18 | 1.10 | 1.12 |

**Memory budgets** (two runs each):

| `--mem` | wall (s) | peak RSS (GB) |
|---|---:|---:|
| 128M | 2.83–3.12 | 0.37–0.39 |
| 256M | 1.94–1.99 | 0.37 |
| 512M | 2.13–2.44 | 0.47 |
| auto (in memory) | 1.13–1.21 | 1.77–1.78 |

Every budget gives byte-identical output.

## Tests after the rename to KaryoSort
- `tests/run_tests.sh`: 17/17 pass.
- `native/test_native.sh`: 32/32 pass.
- The `quick_bed_sort.sh` wrapper output is byte-identical to the reference.
