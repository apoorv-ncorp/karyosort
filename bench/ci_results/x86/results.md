# KaryoSort second-platform benchmark (cfDNA-14M)

Run: 2026-12-24T19:08Z, commit 71260655a99ee35d7a502e8fd1770d49156d2bda7fbc932b3798430f4a58c22b

```
CPU     : AMD EPYC 9V74 80-Core Processor (x86_64), 4 logical CPUs
memory  : 15 GB total, 14 GB available
disk    : 145G total, 85G free on /
kernel  : 7.0.0-1020-azure; Ubuntu 24.04.5 LTS
python  : 3.12.16 numpy 2.5.5 numba 0.68.1
sort    : sort (GNU coreutils) 9.4
mawk    : mawk 1.3.4 20240123
gcc     : gcc (Ubuntu 13.3.0-6ubuntu2~24.04.1) 13.3.0; rustc 1.101.0 (4fe83d837 2026-12-22)
```

**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: 7a62e824a755, b: ffa5032ca0ab); same recipe and size, different sample.

## Table 1 (warm page cache, 4 threads, median of 3 runs)

| method | wall time (s), 3 runs | median (s) | peak RSS (MB) | output == GNU stable reference |
|---|---|---|---|---|
| pdf_baseline | 24.80 25.12 25.02 | **25.02** | 203 | differs (tie order / format) |
| gnu_tuned | 18.37 18.72 18.64 | **18.64** | 1704 | byte-identical |
| bash_bucket | 10.76 10.67 10.78 | **10.76** | 96 | byte-identical |
| polars | 7.57 7.54 7.65 | **7.57** | 4371 | byte-identical |
| numpy_argsort | 5.15 3.95 4.54 | **4.54** | 1863 | byte-identical |
| KaryoSort | 1.79 1.77 1.79 | **1.79** | 1112 | byte-identical |
| KaryoSort_1thread | 2.35 2.36 2.35 | **2.35** | 1031 | byte-identical |
| KaryoSort-C | 2.82 2.62 2.78 | **2.78** | 831 | byte-identical |
| KaryoSort-Rust | 2.28 2.28 2.74 | **2.28** | 831 | byte-identical |
| KaryoSort_external_512M | 5.91 2.51 2.54 | **2.54** | 563 | byte-identical |
| bedtools_sort_g | 23.41 23.85 23.77 | **23.77** | 5472 | differs (tie order / format) |

## Cold cache (inputs evicted from the page cache before every run; median of 3 runs)

| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |
|---|---|---|---|---|
| GNU sort, tuned | 19.80 18.97 19.22 | **19.22** | 1704 | byte-identical |
| KaryoSort-py | 2.03 1.97 1.80 | **1.97** | 1093 | byte-identical |
| KaryoSort-C | 2.48 2.49 2.60 | **2.49** | 831 | byte-identical |
| KaryoSort-Rust | 2.31 2.76 2.95 | **2.76** | 831 | byte-identical |

## Thread scaling (warm cache, median of 3 runs; wall time in s)

| implementation | 1 | 2 | 4 |
|---|---:|---:|---:|
| KaryoSort-py | 2.42 | 1.84 | 1.79 |
| KaryoSort-Rust | 3.68 | 2.88 | 2.79 |

## Diagnostics (warm cache, 4 threads, median of 3 runs; wall time in s)

```
transparent hugepages: always [madvise] never
dirty_ratio / dirty_background_ratio: 20 / 10
copy 426 MB to a file: 0.13 s (page cache), then sync 3.50 s
gzip -dc of both inputs, one core: 2.23 s
```

| implementation | gzip -> file | gzip -> /dev/null | uncompressed -> file |
|---|---:|---:|---:|
| KaryoSort-py | 1.80 | 1.74 | 1.36 |
| KaryoSort-C | 2.52 | 0.89 | 2.03 |
| KaryoSort-Rust | 2.37 | 0.88 | 2.26 |

Per-stage times (`--timings`, gzip -> file, one run after the runs above):

**KaryoSort-py**
```
  mode: memory
  decompress+parse        0.974 s   63.1%
  bucket+scatter          0.098 s    6.4%
  sort                    0.069 s    4.5%
  gather+write            0.393 s   25.4%
  flush                   0.006 s    0.4%
  TOTAL (in-process)      1.544 s
```
**KaryoSort-c**
```
  read+decompress         0.309 s
  count+parse             0.195 s
  bucket+scatter          0.097 s
  sort                    0.072 s
  gather+write            1.747 s
  TOTAL (in-process)      2.420 s
```
**KaryoSort-rs**
```
  read+decompress         0.304 s
  count+parse             0.189 s
  bucket+scatter          0.115 s
  sort                    0.070 s
  gather+write            1.647 s
  TOTAL (in-process)      2.326 s
```

