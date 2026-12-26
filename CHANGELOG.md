# Changelog

## 1.1.2 (2026-12-26)
Licence notices for the prebuilt binaries; **no changes to the code or its output**.
- Added `THIRD_PARTY_LICENSES` (libdeflate, libdeflate-sys, memchr, libc, Rust standard library) and included it in the `karyosort-rs` release archives.

## 1.1.1 (2026-12-25)
Repository cleanup for the archived release; **no changes to the code or its output**.
- The manuscript, its build scripts and figures, and the journal-submission drafts are no longer in the repository; the manuscript is on bioRxiv. `paper/make_figures.py` stays.
- The JOSS paper moved from `submission/joss/` to `paper/paper.md` and `paper/paper.bib`.
- Removed unused files: `FUTURE_OPTIONS.md`, `selection.tsv`.
- README: Zenodo DOI badge and citation; `CITATION.cff` lists the DOIs; `.zenodo.json` links the cfDNA-14M line index (doi:10.5281/zenodo.25615719).

## 1.1.0 (2026-12-25)
**Install and platforms**
- One-line installers for Linux and macOS (`install.sh`) and Windows (`install.ps1`). They install `karyosort`, `karyosort-rs` and `karyosort-verify` without administrator rights, verify SHA-256 checksums, and support `--uninstall`.
- Prebuilt `karyosort-rs` binaries on each GitHub release: Linux x86_64 and ARM64 (glibc 2.17 or later), macOS Apple silicon and Intel, Windows x64.
- `karyosort` (Python) now runs on Windows and macOS as well as Linux: binary-mode output on Windows, positional writes without `pwrite`, and available-memory detection on all three systems.
- `karyosort-rs` now builds on Linux, macOS and Windows (the operating-system calls are in one module) and has `--version` and `--help`.

**Behaviour**
- New portable engine (pure Python). `karyosort` switches to it automatically for inputs outside the fast path, so no bash fallback is needed. Such inputs are malformed or non-numeric fields, coordinates of 2^36 or more, intervals of 1 Mb or longer, or more than 127 selected chromosomes. Its output is still byte-identical to `sort -s`.
  - `--engine fast` keeps the old behaviour (exit status 3), and `quick_bed_sort.sh` uses it.
- New command `karyosort-verify` (same checker as `verify.py`).
- `-s` is optional when `--output` is given.
- `karyosort` refuses to write its output over one of its inputs.

**Tests**
- `tests/test_cross_platform.py` runs on Linux, macOS and Windows in CI. The installers are tested in CI too.

**Fixes and verification since the 1.0.0 code**
- Fix: the bash fallback engine (`quick_bed_sort.sh -e bash`, also used automatically when Numba is missing) merged the last line of an input file that has no final newline into the first line of the next input file. Each input now ends with a newline before filtering.
- Fix: `karyosort.py --output /dev/null` (or another device) failed at the end: the output is truncated only when it is a regular file, and external mode puts its spill directory in the system temp directory when the output's directory is not writable.
- Native ports: early write-back (`sync_file_range`) only when the output is larger than a quarter of available memory. On slow disks (4-vCPU cloud VMs) it made every write run at disk speed, so the ports were 1.3-1.5x slower than the Python version (2x faster when writing to `/dev/null`). Output unchanged.
- Tests: the edge-case test also runs through the fallback engine (18 checks).
- Benchmark workflow `.github/workflows/benchmark.yml` (`bench/ci_platform.sh`): cfDNA-14M on x86-64 and Arm64 GitHub runners, with warm and cold page cache and thread scaling.
- `native/build.sh` builds on Arm64: it compiles libdeflate's `arm` CPU-feature code instead of the `x86` code.
- CI: `actions/checkout` v4 -> v6. The repository uses SHA-256 object IDs, which checkout supports from v6.0.3; v4 failed before any test ran.
- `bench/rebuild_cfdna14m.sh`: rebuilds the paper's cfDNA-14M files exactly from the public FinaleDB file and a line index deposited on Zenodo. `bench/prep_cfdna.sh` alone gives different subsets on different mawk builds.
- Windows: `karyosort-rs` builds with Visual Studio 2026. Its C dependency libdeflate uses C11 atomics, which recent MSVC accepts only with `/std:c11`; `.cargo/config.toml` and `install.ps1` now pass it.
- The decorate-sort-undecorate baseline (`bench/pdf_baseline.sh`) is no longer distributed; `bench/benchmark.sh` runs it only if present.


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
