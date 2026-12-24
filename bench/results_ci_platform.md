# Second-platform benchmark: GitHub Actions runners (cfDNA-14M recipe)

Workflow `.github/workflows/benchmark.yml` (`bench/ci_platform.sh`), run 51654694241 on commit e8843dd (2026-12-24).
Both machines are Azure cloud VMs with 4 vCPUs and 15 GB RAM: x86-64 (AMD EPYC 9V74) and Arm64 (Neoverse-V3).
Raw outputs are in `bench/ci_results/{x86,arm}/results.md`. These are the manuscript's §3.11 and Table 9.

## Findings
- **Correctness:** on both CPUs, every KaryoSort output (Python, C, Rust, external mode, warm and cold cache) is byte-identical to the GNU reference.
- **Speed against tuned GNU `sort`:**
  - KaryoSort-py is 10.4× faster on x86-64 and 11.1× faster on Arm64;
  - the native ports are 20× and 18× faster;
  - against Polars, KaryoSort-py is 4.3× and 3.6× faster.
- **Cold cache:** dropping the inputs from the page cache costs at most 0.08 s.
- **Native write path, fixed in 2c5b266:**
  - **Before:** runs 51641472227 and 51649805803 (commits 4cb4f50 and 7126065). The ports were 1.3–1.5× slower than Python, because `gather+write` took 1.2–1.75 s against 0.34–0.39 s for Python. Writing to `/dev/null` they were 2× faster. The cause was early write-back (`sync_file_range`) after every 128 MB window, which ran the write at disk speed (`sync` of 426 MB took 2.5–3.5 s).
  - **After:** early write-back happens only for outputs larger than a quarter of available memory. `gather+write` now takes about 0.2 s, and the ports are 1.6–2.0× faster than Python.
- **Dataset:** each runner rebuilt the data with `bench/prep_cfdna.sh` (mawk 1.3.4 20240123). The content differs from the paper's cfDNA-14M (mawk 20260129), between x86 and Arm64, and between runs on the same runner type (x86 content hashes 40aab2f9…, 7a62e824…, f2225835… in the three runs). The recipe does not reproduce the subset on these systems. On WSL2 (mawk 20260129), `srand(20161231)` repeats exactly.
- **Arm64 hardware:** the Arm64 runner was a Neoverse-N2 in the first two runs and a Neoverse-V3 in this one. GitHub does not fix the hardware.

---

## x86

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


---

## arm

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


