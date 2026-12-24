# KaryoSort second-platform benchmark (cfDNA-14M)

Run: 2026-12-24T18:13Z, commit 4cb4f50024317ac233233f5c6c0cdfa135c8480ec0d875e75d70e949c711727e

```
CPU     : Neoverse-N2 (aarch64), 4 logical CPUs
memory  : 15 GB total, 14 GB available
disk    : 145G total, 106G free on /
kernel  : 7.0.0-1020-azure; Ubuntu 24.04.5 LTS
python  : 3.12.16 numpy 2.5.5 numba 0.68.1
sort    : sort (GNU coreutils) 9.4
mawk    : mawk 1.3.4 20240123
gcc     : gcc (Ubuntu 13.3.0-6ubuntu2~24.04.2) 13.3.0; rustc 1.101.0 (4fe83d837 2026-12-22)
```

**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: be394de65db9, b: 107fbfbe7e28); same recipe and size, different sample.

## Table 1 (warm page cache, 4 threads, median of 3 runs)

| method | wall time (s), 3 runs | median (s) | peak RSS (MB) | output == GNU stable reference |
|---|---|---|---|---|
| pdf_baseline | 24.01 23.96 24.04 | **24.01** | 202 | differs (tie order / format) |
| gnu_tuned | 17.05 17.39 17.24 | **17.24** | 1704 | byte-identical |
| bash_bucket | 10.12 9.97 9.97 | **9.97** | 96 | byte-identical |
| polars | 5.19 5.01 5.51 | **5.19** | 4656 | byte-identical |
| numpy_argsort | 4.05 3.63 3.69 | **3.69** | 1832 | byte-identical |
| KaryoSort | 1.54 1.55 1.56 | **1.55** | 1049 | byte-identical |
| KaryoSort_1thread | 3.01 3.04 3.05 | **3.04** | 1021 | byte-identical |
| KaryoSort-C | 1.88 2.01 2.29 | **2.01** | 830 | byte-identical |
| KaryoSort-Rust | 2.15 2.25 2.30 | **2.25** | 830 | byte-identical |
| KaryoSort_external_512M | 6.11 2.67 2.65 | **2.67** | 531 | byte-identical |
| bedtools_sort_g | 22.88 23.71 23.37 | **23.37** | 5471 | differs (tie order / format) |

## Cold cache (inputs evicted from the page cache before every run; median of 3 runs)

| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |
|---|---|---|---|---|
| GNU sort, tuned | 17.65 17.60 17.52 | **17.60** | 1704 | byte-identical |
| KaryoSort-py | 1.68 1.63 1.67 | **1.67** | 1068 | byte-identical |
| KaryoSort-C | 3.14 4.56 3.83 | **3.83** | 830 | byte-identical |
| KaryoSort-Rust | 3.03 3.65 3.78 | **3.65** | 830 | byte-identical |

## Thread scaling (warm cache, median of 3 runs; wall time in s)

| implementation | 1 | 2 | 4 |
|---|---:|---:|---:|
| KaryoSort-py | 3.03 | 2.02 | 1.55 |
| KaryoSort-Rust | 3.41 | 2.54 | 2.27 |

