# KaryoSort second-platform benchmark (cfDNA-14M)

Run: 2026-12-24T19:41Z, commit e8843dd57223f048da1c3ea1c4c38a2045f959f8fd28ab9dc550bcec1db98765

```
CPU     : Neoverse-V3 (aarch64), 4 logical CPUs
memory  : 15 GB total, 14 GB available
disk    : 145G total, 106G free on /
kernel  : 7.0.0-1020-azure; Ubuntu 24.04.5 LTS
python  : 3.12.16 numpy 2.5.5 numba 0.68.1
sort    : sort (GNU coreutils) 9.4
mawk    : mawk 1.3.4 20240123
gcc     : gcc (Ubuntu 13.3.0-6ubuntu2~24.04.2) 13.3.0; rustc 1.101.0 (4fe83d837 2026-12-22)
```

**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: 2f8391c9f528, b: 77f87d633994); same recipe and size, different sample.

## Table 1 (warm page cache, 4 threads, median of 3 runs)

| method | wall time (s), 3 runs | median (s) | peak RSS (MB) | output == GNU stable reference |
|---|---|---|---|---|
| pdf_baseline | 17.75 17.55 17.46 | **17.55** | 203 | differs (tie order / format) |
| gnu_tuned | 13.09 13.02 13.27 | **13.09** | 1704 | byte-identical |
| bash_bucket | 7.69 7.78 7.70 | **7.70** | 96 | byte-identical |
| polars | 4.23 4.21 4.24 | **4.23** | 5134 | byte-identical |
| numpy_argsort | 3.24 2.95 2.99 | **2.99** | 1829 | byte-identical |
| KaryoSort | 1.19 1.18 1.17 | **1.18** | 1065 | byte-identical |
| KaryoSort_1thread | 2.36 2.39 2.36 | **2.36** | 1001 | byte-identical |
| KaryoSort-C | 0.75 0.75 0.76 | **0.75** | 830 | byte-identical |
| KaryoSort-Rust | 0.73 0.73 0.73 | **0.73** | 831 | byte-identical |
| KaryoSort_external_512M | 4.31 2.15 2.22 | **2.22** | 532 | byte-identical |
| bedtools_sort_g | 18.41 18.20 18.32 | **18.32** | 5471 | differs (tie order / format) |

## Cold cache (inputs evicted from the page cache before every run; median of 3 runs)

| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |
|---|---|---|---|---|
| GNU sort, tuned | 13.32 13.04 13.13 | **13.13** | 1704 | byte-identical |
| KaryoSort-py | 1.20 1.21 1.20 | **1.20** | 1080 | byte-identical |
| KaryoSort-C | 0.83 0.77 0.77 | **0.77** | 830 | byte-identical |
| KaryoSort-Rust | 0.81 0.81 0.75 | **0.81** | 831 | byte-identical |

## Thread scaling (warm cache, median of 3 runs; wall time in s)

| implementation | 1 | 2 | 4 |
|---|---:|---:|---:|
| KaryoSort-py | 2.34 | 1.52 | 1.16 |
| KaryoSort-Rust | 1.69 | 0.94 | 0.70 |

## Diagnostics (warm cache, 4 threads, median of 3 runs; wall time in s)

```
transparent hugepages: always [madvise] never
dirty_ratio / dirty_background_ratio: 20 / 10
copy 426 MB to a file: 0.08 s (page cache), then sync 2.52 s
gzip -dc of both inputs, one core: 2.04 s
```

| implementation | gzip -> file | gzip -> /dev/null | uncompressed -> file |
|---|---:|---:|---:|
| KaryoSort-py | 1.15 | 1.09 | 0.76 |
| KaryoSort-C | 0.73 | 0.62 | 0.50 |
| KaryoSort-Rust | 0.70 | 0.60 | 0.46 |

Per-stage times (`--timings`, gzip -> file, one run after the runs above):

**KaryoSort-py**
```
  mode: memory
  decompress+parse        0.642 s   68.5%
  bucket+scatter          0.031 s    3.4%
  sort                    0.039 s    4.2%
  gather+write            0.219 s   23.3%
  flush                   0.003 s    0.3%
  TOTAL (in-process)      0.936 s
```
**KaryoSort-c**
```
  read+decompress         0.239 s
  count+parse             0.156 s
  bucket+scatter          0.048 s
  sort                    0.061 s
  gather+write            0.211 s
  TOTAL (in-process)      0.715 s
```
**KaryoSort-rs**
```
  read+decompress         0.241 s
  count+parse             0.118 s
  bucket+scatter          0.065 s
  sort                    0.061 s
  gather+write            0.194 s
  TOTAL (in-process)      0.680 s
```

