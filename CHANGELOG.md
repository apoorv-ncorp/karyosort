# Changelog

## Unreleased
- Fix: the bash fallback engine (`quick_bed_sort.sh -e bash`, also used automatically when Numba is missing) merged the last line of an input file that has no final newline into the first line of the next input file. Each input now ends with a newline before filtering.
- Fix: `karyosort.py --output /dev/null` (or another device) failed at the end: the output is truncated only when it is a regular file, and external mode puts its spill directory in the system temp directory when the output's directory is not writable.
- Native ports: early write-back (`sync_file_range`) only when the output is larger than a quarter of available memory. On slow disks (4-vCPU cloud VMs) it made every write run at disk speed, so the ports were 1.3-1.5x slower than the Python version (2x faster when writing to `/dev/null`). Output unchanged.
- Tests: the edge-case test also runs through the fallback engine (18 checks).
- Benchmark workflow `.github/workflows/benchmark.yml` (`bench/ci_platform.sh`): cfDNA-14M on x86-64 and Arm64 GitHub runners, with warm and cold page cache and thread scaling.
- `native/build.sh` builds on Arm64: it compiles libdeflate's `arm` CPU-feature code instead of the `x86` code.
- CI: `actions/checkout` v4 -> v6. The repository uses SHA-256 object IDs, which checkout supports from v6.0.3; v4 failed before any test ran.

## 1.0.0 (2026-11-06)
First public release.

**Implementations**
- `karyosort.py` (Python + Numba): filters to a selection list, then does a stable sort in selection order (rank, start, end), with output byte-identical to `sort -s`.
  - Parallel gzip decompression (rapidgzip).
  - Automatic bounded-memory external mode.
  - `pip install`able, with a `karyosort` command.
- `quick_bed_sort.sh`: a wrapper that falls back automatically to a portable mawk + GNU sort engine.
- Native ports `karyosort-c` (C11 + OpenMP) and `karyosort-rs` (Rust). They produce the same bytes as the Python version and run in memory only.

**Verification**
- `verify.py`: an independent checker.
- Test suites: 17 checks (Python) and 32 checks (native ports).

**Benchmarks**
- Benchmark harnesses against GNU/uutils sort, bedtools, BEDOPS sort-bed, bedtk, gsort, grit, UCSC bedSort, Polars and NumPy, on five public datasets.

**Fixes before release**
- The memory estimate now accounts for the line count and the decompressor cache.
- The external mode overlaps writing and prefetching.
- Uncompressed inputs larger than memory are no longer copied once at the end of reading.
