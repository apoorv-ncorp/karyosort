# Changelog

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
