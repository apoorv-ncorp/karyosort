# KaryoSort second-platform benchmark (cfDNA-14M)

Run: 2026-12-24T19:41Z, commit e8843dd57223f048da1c3ea1c4c38a2045f959f8fd28ab9dc550bcec1db98765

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

**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: f2225835c891, b: 05df27078318); same recipe and size, different sample.

## Table 1 (warm page cache, 4 threads, median of 3 runs)

| method | wall time (s), 3 runs | median (s) | peak RSS (MB) | output == GNU stable reference |
|---|---|---|---|---|
| pdf_baseline | 24.43 24.84 24.84 | **24.84** | 203 | differs (tie order / format) |
| gnu_tuned | 18.69 19.09 18.92 | **18.92** | 1704 | byte-identical |
| bash_bucket | 10.81 10.78 10.68 | **10.78** | 96 | byte-identical |
| polars | 7.72 8.01 7.91 | **7.91** | 4303 | byte-identical |
| numpy_argsort | 4.43 4.03 4.08 | **4.08** | 1870 | byte-identical |
| KaryoSort | 1.82 1.82 1.85 | **1.82** | 1108 | byte-identical |
| KaryoSort_1thread | 2.51 2.47 2.43 | **2.47** | 1031 | byte-identical |
| KaryoSort-C | 0.93 0.97 0.94 | **0.94** | 831 | byte-identical |
| KaryoSort-Rust | 0.94 0.93 0.92 | **0.93** | 831 | byte-identical |
| KaryoSort_external_512M | 6.16 2.57 2.57 | **2.57** | 563 | byte-identical |
| bedtools_sort_g | 23.50 23.96 23.66 | **23.66** | 5472 | differs (tie order / format) |

## Cold cache (inputs evicted from the page cache before every run; median of 3 runs)

| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |
|---|---|---|---|---|
| GNU sort, tuned | 19.42 19.35 18.89 | **19.35** | 1704 | byte-identical |
| KaryoSort-py | 1.87 1.85 1.85 | **1.85** | 1091 | byte-identical |
| KaryoSort-C | 0.92 0.95 0.94 | **0.94** | 831 | byte-identical |
| KaryoSort-Rust | 0.95 0.95 0.97 | **0.95** | 831 | byte-identical |

## Thread scaling (warm cache, median of 3 runs; wall time in s)

| implementation | 1 | 2 | 4 |
|---|---:|---:|---:|
| KaryoSort-py | 2.39 | 1.89 | 1.85 |
| KaryoSort-Rust | 1.95 | 1.06 | 0.92 |

## Diagnostics (warm cache, 4 threads, median of 3 runs; wall time in s)

```
transparent hugepages: always [madvise] never
dirty_ratio / dirty_background_ratio: 20 / 10
copy 426 MB to a file: 0.13 s (page cache), then sync 3.05 s
gzip -dc of both inputs, one core: 2.25 s
```

| implementation | gzip -> file | gzip -> /dev/null | uncompressed -> file |
|---|---:|---:|---:|
| KaryoSort-py | 1.86 | 1.79 | 1.42 |
| KaryoSort-C | 0.94 | 0.90 | 0.63 |
| KaryoSort-Rust | 0.96 | 0.90 | 0.61 |

Per-stage times (`--timings`, gzip -> file, one run after the runs above):

**KaryoSort-py**
```
  mode: memory
  decompress+parse        0.951 s   62.7%
  bucket+scatter          0.083 s    5.5%
  sort                    0.068 s    4.5%
  gather+write            0.404 s   26.6%
  flush                   0.006 s    0.4%
  TOTAL (in-process)      1.516 s
```
**KaryoSort-c**
```
  read+decompress         0.298 s
  count+parse             0.194 s
  bucket+scatter          0.098 s
  sort                    0.074 s
  gather+write            0.219 s
  TOTAL (in-process)      0.882 s
```
**KaryoSort-rs**
```
  read+decompress         0.302 s
  count+parse             0.189 s
  bucket+scatter          0.116 s
  sort                    0.072 s
  gather+write            0.195 s
  TOTAL (in-process)      0.875 s
```

