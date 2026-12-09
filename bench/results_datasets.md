# Five datasets × all sorters, including the C and Rust ports of KaryoSort
Run: 2026-11-06 (`bench/bench_ext.sh`). Raw log: `results_final_raw.log`.

**Setup.**
- Machine: 24 cores, WSL2 Ubuntu 26.04, 15 GB RAM visible to WSL.
- Each value is the median of 3 runs (1 run for ATAC).
- Every timed run starts with its output deleted and `sync`. Afterwards the output is evicted from the page cache.
- In-memory competitors run under `ulimit -v 11 GiB`.
- dbSNP: all three KaryoSort implementations get `--mem 9G`. Elsewhere the default budget applies (½ of MemAvailable).

**Datasets** (all shuffled before the run):
- cCREs: ENCODE SCREEN V3, 1.06 M lines.
- RepeatMasker: UCSC rmsk as BED6+2, 5.68 M lines.
- cfDNA-14M: 13.8 M public plasma cfDNA fragments (Snyder et al. 2016, sample IH02, via FinaleDB), two files (`prep_cfdna.sh`, `results_cfdna14m.md`; raw log `results_cfdna14m_raw.log`, run 2026-12-04 with the same script).
- ATAC-14M: the first 13.8 M lines of the shuffled ATAC file below, split into two files (`results_public_replica.md`; run the same day with the same script, raw log `results_public_replica_raw.log`).
- dbSNP: 151 Common from the UCSC table, 15.2 M lines, 6.4 GB of text, 423 B per line.
- ATAC: 10x PBMC 10k fragments, 257.6 M lines, about 10 GB of text.

**Tasks.**
- **Task A:** filter to chr1–22, X, Y, then sort in selection order (rank, start, end), end to end from `.gz`. Tools that cannot filter get a `mawk` prefilter in the pipeline.
- **Task B:** lexicographic chromosome order on pre-filtered, uncompressed BED.

The output column of each table compares against the GNU `sort -s` reference. "identical" means byte-identical, including the order of ties.

## Task A: selection order, from .gz (wall s, median)
| dataset | KaryoSort-C | KaryoSort-Rust | KaryoSort-py | grit | GNU sort | bedtk | gsort | bedtools |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| cCREs (1.06 M) | 0.20 | 0.20 | 0.60 | 0.50 | 0.70 | 0.70 | 1.10 | 1.40 |
| RepeatMasker (5.7 M) | 0.50 | 0.50 | 0.80 | 2.40 | 3.50 | 3.60 ᵉ | 6.21 | 9.11 ᵉ |
| cfDNA-14M (13.8 M) | 0.65 | **0.57** | 1.06 | 4.38 | 8.10 | 7.88 ᵉ | 14.23 ᵗ | 15.73 ᵉ |
| ATAC-14M (13.8 M) | **0.90** | **0.90** | 1.71 | 5.40 | 9.62 | 8.61 ᵉ | 15.82 ᵗ | 21.32 ᵉ |
| dbSNP (15.2 M, 6.4 GB) ᵈ | 24.96 | 30.45 | 23.35 | failed: memory (11 GiB) | 64.08 | 44.05 ᵉ | 53.26 ᵗ | failed: parse ᵖ |
| ATAC (257.6 M, 10 GB) | declined ˣ | declined ˣ | **109.05** (external mode, 4.1 GB) | failed: memory (11 GiB) | 311.37 | crashed (segfault) | 325.93 ᵗ | not run |

## Task B: lexicographic order, uncompressed input (wall s, median)
| dataset | KaryoSort-C | KaryoSort-Rust | KaryoSort-py ᶠ | grit | GNU sort | sort-bed | bedSort |
|---|---:|---:|---:|---:|---:|---:|---:|
| cCREs | 0.10 | 0.10 | 0.48 | 0.20 | 0.40 | 0.60 | 0.90 |
| RepeatMasker | 0.30 | **0.20** | 0.69 | 0.90 | 2.00 | 3.10 | 5.10 ᵉ |
| cfDNA-14M | 0.38 | **0.37** | 1.04 | 2.20 | 5.61 | 7.32 ᵗ | 12.83 ᵉ |
| ATAC-14M | 0.50 | **0.41** | 1.00 | 2.10 | 6.21 | 7.81 ᵗ | 13.22 ᵉ |
| dbSNP ᵈ | **15.74** | 16.74 | 27.65 | 20.02, **corrupt output** ᶜ | 67.73 | failed ᶻ | 43.85 ᵉ |

## Footnotes
**Output-correctness notes:**
- ᵉ Ties are broken by start only. The interval set is correct, but adjacent lines are out of end order.
- ᵗ The order is correct, but ties keep a different, unstable order, so the output is not byte-identical.
- ᶜ grit 0.1.1 wrote 18,669,969 lines from 14,423,132 input lines: lines were broken into fragments such as `-pop`. The same tool was correct on a 1.9 M-line subset of the same file.

**Failures:**
- ᵖ bedtools: "Differing number of BED fields": the UCSC table has empty fields.
- ᶻ sort-bed rejects zero-length intervals (insertions, start = end), which BED allows.

**Run conditions:**
- ᵈ dbSNP's 6.1 GB output exceeds what the page cache absorbs. Non-zero data writes to this WSL2 virtual disk at 0.27 GB/s, so every tool is disk-bound here and run-to-run variation is large (for example KaryoSort-C 13.3–31.3 s).
- ˣ The native ports are in-memory only. ATAC needs about 18.7 GB (text plus keys), so they exit with status 3, which hands the job to `karyosort.py`.
- ᶠ Task B KaryoSort-py values come from a rerun after fixing a read-buffer headroom bug. Before the fix, uncompressed inputs larger than memory were copied once at the end of reading: dbSNP took 28–76 s with an 11.6 GB peak. Now it takes 26.5–27.7 s with a 6.4 GB peak, and the output is byte-identical.

## Correctness summary
- **KaryoSort:** all three implementations are byte-identical to the GNU reference on every dataset and task.
- **Native-port tests:** `native/test_native.sh` 32/32 pass.
- **Python tests:** `tests/run_tests.sh` 17/17 pass.
