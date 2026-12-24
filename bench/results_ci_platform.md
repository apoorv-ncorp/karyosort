# Second-platform benchmark: GitHub Actions runners (cfDNA-14M recipe)

Workflow `.github/workflows/benchmark.yml` (`bench/ci_platform.sh`), run 51641472227 on commit 4cb4f50 (2026-12-24),
on two Azure cloud VMs with 4 vCPUs and 15 GB RAM each: x86-64 (AMD EPYC 9V74) and Arm64 (Neoverse-N2).
Raw outputs are in `bench/ci_results/{x86,arm}/results.md`.

Notes:
- **Dataset:** each runner rebuilt the dataset with `bench/prep_cfdna.sh` (mawk 1.3.4 20240123). The content differs from the paper's cfDNA-14M (built with mawk 20260129) and also differs between the two runners. mawk's seeded `rand()` is not reproducible across mawk versions or CPU architectures. The samples have the same recipe and size (13,835,737 fragments) but are different subsets.
- **Correctness:** on both CPUs, every KaryoSort output (Python, C, Rust, external mode, cold and warm) is byte-identical to the GNU reference.
- **Native ports:** on these VMs the C and Rust ports are slower than the Python implementation; on the 24-core desktop they are faster. Not yet explained; see the stage timings in a follow-up run.

---


Run: 2026-12-24T18:13Z, commit 4cb4f50024317ac233233f5c6c0cdfa135c8480ec0d875e75d70e949c711727e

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

**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: 40aab2f93427, b: 3b8ecc277624); same recipe and size, different sample.

## Table 1 (warm page cache, 4 threads, median of 3 runs)

| method | wall time (s), 3 runs | median (s) | peak RSS (MB) | output == GNU stable reference |
|---|---|---|---|---|
| pdf_baseline | 25.01 24.72 24.82 | **24.82** | 203 | differs (tie order / format) |
| gnu_tuned | 18.47 18.68 18.91 | **18.68** | 1704 | byte-identical |
| bash_bucket | 10.82 10.71 10.73 | **10.73** | 96 | byte-identical |
| polars | 7.81 7.98 7.91 | **7.91** | 4383 | byte-identical |
| numpy_argsort | 4.99 4.61 4.85 | **4.85** | 1871 | byte-identical |
| KaryoSort | 1.89 1.84 1.83 | **1.84** | 1083 | byte-identical |
| KaryoSort_1thread | 2.44 2.49 2.46 | **2.46** | 1031 | byte-identical |
| KaryoSort-C | 2.91 2.63 2.77 | **2.77** | 831 | byte-identical |
| KaryoSort-Rust | 2.32 2.33 2.85 | **2.33** | 831 | byte-identical |
| KaryoSort_external_512M | 6.25 2.55 2.63 | **2.63** | 564 | byte-identical |
| bedtools_sort_g | 23.44 23.68 23.98 | **23.68** | 5472 | differs (tie order / format) |

## Cold cache (inputs evicted from the page cache before every run; median of 3 runs)

| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |
|---|---|---|---|---|
| GNU sort, tuned | 20.89 18.97 19.69 | **19.69** | 1704 | byte-identical |
| KaryoSort-py | 2.22 2.08 1.85 | **2.08** | 1095 | byte-identical |
| KaryoSort-C | 3.59 2.47 3.38 | **3.38** | 831 | byte-identical |
| KaryoSort-Rust | 2.40 2.83 2.79 | **2.79** | 831 | byte-identical |

## Thread scaling (warm cache, median of 3 runs; wall time in s)

| implementation | 1 | 2 | 4 |
|---|---:|---:|---:|
| KaryoSort-py | 2.39 | 1.87 | 1.83 |
| KaryoSort-Rust | 3.68 | 2.90 | 2.78 |


---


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


