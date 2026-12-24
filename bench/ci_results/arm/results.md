# KaryoSort second-platform benchmark (cfDNA-14M)

Run: 2026-12-24T19:08Z, commit 71260655a99ee35d7a502e8fd1770d49156d2bda7fbc932b3798430f4a58c22b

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

**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: 3742ec3f7660, b: 93a790e64413); same recipe and size, different sample.

## Table 1 (warm page cache, 4 threads, median of 3 runs)

| method | wall time (s), 3 runs | median (s) | peak RSS (MB) | output == GNU stable reference |
|---|---|---|---|---|
| pdf_baseline | 23.75 23.84 23.73 | **23.75** | 203 | differs (tie order / format) |
| gnu_tuned | 16.78 17.20 17.34 | **17.20** | 1704 | byte-identical |
| bash_bucket | 10.06 9.99 10.05 | **10.05** | 96 | byte-identical |
| polars | 5.47 5.55 5.53 | **5.53** | 4629 | byte-identical |
| numpy_argsort | 4.03 3.59 4.16 | **4.03** | 1830 | byte-identical |
| KaryoSort | 1.54 1.54 1.55 | **1.54** | 1073 | byte-identical |
| KaryoSort_1thread | 2.98 2.97 3.00 | **2.98** | 1001 | byte-identical |
| KaryoSort-C | 2.37 2.21 2.24 | **2.24** | 830 | byte-identical |
| KaryoSort-Rust | 2.35 2.13 2.22 | **2.22** | 831 | byte-identical |
| KaryoSort_external_512M | 6.20 2.69 2.65 | **2.69** | 530 | byte-identical |
| bedtools_sort_g | 22.98 22.99 23.16 | **22.99** | 5471 | differs (tie order / format) |

## Cold cache (inputs evicted from the page cache before every run; median of 3 runs)

| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |
|---|---|---|---|---|
| GNU sort, tuned | 16.96 16.94 17.09 | **16.96** | 1704 | byte-identical |
| KaryoSort-py | 1.65 1.64 1.66 | **1.65** | 1078 | byte-identical |
| KaryoSort-C | 1.89 1.93 1.93 | **1.93** | 830 | byte-identical |
| KaryoSort-Rust | 1.94 1.99 2.40 | **1.99** | 831 | byte-identical |

## Thread scaling (warm cache, median of 3 runs; wall time in s)

| implementation | 1 | 2 | 4 |
|---|---:|---:|---:|
| KaryoSort-py | 3.10 | 2.10 | 1.61 |
| KaryoSort-Rust | 3.36 | 2.55 | 2.22 |

## Diagnostics (warm cache, 4 threads, median of 3 runs; wall time in s)

```
transparent hugepages: always [madvise] never
dirty_ratio / dirty_background_ratio: 20 / 10
copy 426 MB to a file: 0.11 s (page cache), then sync 2.93 s
gzip -dc of both inputs, one core: 2.00 s
```

| implementation | gzip -> file | gzip -> /dev/null | uncompressed -> file |
|---|---:|---:|---:|
| KaryoSort-py | 1.56 | 1.52 | 1.11 |
| KaryoSort-C | 2.18 | 0.79 | 1.57 |
| KaryoSort-Rust | 1.89 | 0.80 | 1.55 |

Per-stage times (`--timings`, gzip -> file, one run after the runs above):

**KaryoSort-py**
```
  mode: memory
  decompress+parse        0.816 s   65.2%
  bucket+scatter          0.045 s    3.6%
  sort                    0.045 s    3.6%
  gather+write            0.339 s   27.1%
  flush                   0.005 s    0.4%
  TOTAL (in-process)      1.252 s
```
**KaryoSort-c**
```
  read+decompress         0.274 s
  count+parse             0.171 s
  bucket+scatter          0.081 s
  sort                    0.069 s
  gather+write            1.612 s
  TOTAL (in-process)      2.206 s
```
**KaryoSort-rs**
```
  read+decompress         0.275 s
  count+parse             0.143 s
  bucket+scatter          0.103 s
  sort                    0.070 s
  gather+write            1.191 s
  TOTAL (in-process)      1.782 s
```

