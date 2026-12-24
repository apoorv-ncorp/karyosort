# Second-platform benchmark: GitHub Actions runners (cfDNA-14M recipe)

Workflow `.github/workflows/benchmark.yml` (`bench/ci_platform.sh`), run 51649805803 on commit 7126065 (2026-12-24),
on two Azure cloud VMs with 4 vCPUs and 15 GB RAM each: x86-64 (AMD EPYC 9V74) and Arm64 (Neoverse-N2).
Raw outputs: `bench/ci_results/{x86,arm}/results.md`. An earlier run (51641472227, commit 4cb4f50) gave the same picture.

## Findings
- **Correctness:** on both CPUs, every KaryoSort output (Python, C, Rust, external mode, warm and cold cache) is byte-identical to the GNU reference.
- **Speed:** KaryoSort-py is 10.4× (x86) and 11.2× (Arm64) faster than tuned GNU `sort`, and 3.6–4.2× faster than Polars. With a cold cache it is 9.8× and 10.3× faster than GNU `sort`.
- **Why the native ports are slower than Python here:** it is the output write alone.
  - Their `gather+write` stage takes 1.19–1.75 s, against 0.34–0.39 s for Python.
  - Writing to `/dev/null`, they are about 2× faster than Python: 0.79–0.89 s against 1.52–1.74 s.
  - The cause is the `sync_file_range(SYNC_FILE_RANGE_WRITE)` that both ports issue after every 128 MB window (`native/c/karyosort.c` `write_job`, `native/rust/src/main.rs` writer thread). It starts write-back to disk immediately, so on these VMs the write runs near disk speed (`sync` of 426 MB took 2.9–3.5 s) instead of page-cache speed (0.11–0.13 s). Python, GNU `sort` and the other tools do not do this.
  - It was added to keep dirty pages from piling up on outputs larger than the page cache (dbSNP, §3.6).
- **Dataset:** each runner rebuilt the data with `bench/prep_cfdna.sh` (mawk 1.3.4 20240123). The content differs from the paper's cfDNA-14M (mawk 20260129). It also differs between x86 and Arm64, and between two runs on the same runner type (x86: 40aab2f9… in run 1, 7a62e824… in run 2). The recipe is therefore not reproducible on these systems. On WSL2 (mawk 20260129), `srand(20161231)` gives the same sequence every time.

---

## x86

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


---

## arm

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


