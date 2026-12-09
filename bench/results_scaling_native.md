# Scaling: KaryoSort-py, KaryoSort-C, KaryoSort-Rust and grit
Run: 2026-11-06 (`bench/scaling_native.sh`).

**Setup.**
- Data: synthetic uniform cfDNA-like fragments, 1 to 8 files of 14 M lines each.
- Task: selection order, end to end from `.gz`. grit gets a `mawk` prefilter.
- Memory: all KaryoSort variants use `--mem 9G` (in memory).
- Hygiene: each run starts with the output deleted and `sync`.
- Repeats: median of 3 runs, 2 at 112 M (both runs shown).

| lines | KaryoSort-C | KaryoSort-Rust | KaryoSort-py | grit | GNU sort 9.7 † |
|---:|---:|---:|---:|---:|---:|
| 14 M | 0.92 | 1.12 | 1.21 | 4.90 | 8.73 |
| 28 M | 1.30 | 1.16 | 1.50 | 9.33 | 20.77 |
| 56 M | 2.06 | 2.00 | 2.99 | 18.65 | 41.80 |
| 112 M | 4.29 / 14.67 | 9.65 / 11.87 | 11.16 / 11.52 | aborted (11 GiB limit) | 90.85 |

**Peak RSS:**

| implementation | 14 M | 112 M |
|---|---:|---:|
| KaryoSort-C / Rust | 0.81 GB | 6.5 GB |
| KaryoSort-py | 1.5 GB | 7.6 GB |
| grit | 1.2 GB | — |

**Notes.**
- † GNU values come from `results_scaling.md`, an earlier run with the same data and machine but without the `sync` before each run.
- At 112 M lines the 3.2 GB output exceeds what the page cache absorbs, so runs become disk-bound (non-zero writes at 0.27 GB/s) and vary between runs.
