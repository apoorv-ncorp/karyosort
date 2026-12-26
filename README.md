# KaryoSort

[![tests](https://github.com/apoorv-ncorp/karyosort/actions/workflows/tests.yml/badge.svg)](https://github.com/apoorv-ncorp/karyosort/actions/workflows/tests.yml)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.25615686.svg)](https://doi.org/10.5281/zenodo.25615686)

**Fast BED sorting in your own chromosome order.** KaryoSort keeps the lines of one or more BED
files (`.bed` or `.bed.gz`) whose chromosome is listed in a *selection file*. It then sorts them in
the order of that file, then by start and end. Ties keep their input order, so the output is
byte-identical to `LC_ALL=C sort -s`, which makes it a drop-in replacement for that command.

On 13.8 million plasma cell-free DNA fragments it takes about 1 s (Python) or 0.6 s (native binary).
For the same task GNU `sort` takes 8 s and `bedtools sort` 16 s (Linux, 24 threads; see [Performance](#performance)).

Runs on **Linux, macOS and Windows**.

## Install

The installer puts the commands into your user account; it needs no administrator rights.

**Linux and macOS** (in a terminal):

```sh
curl -fsSL https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.sh | sh
```

**Windows** (in PowerShell):

```powershell
irm https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.ps1 | iex
```

You get three commands:

| command | what it is | needs |
|---|---|---|
| `karyosort` | the full tool: any input size (spills to disk when RAM is short), any input | Python ≥ 3.10 or [uv](https://docs.astral.sh/uv/) |
| `karyosort-rs` | native binary, fastest, in memory only | nothing |
| `karyosort-verify` | independent checker of an output file | Python ≥ 3.10 or uv |

- **Python setup.** The Python tool goes into a private virtual environment, so your own Python
  packages are not touched.
- **Without Python**, the installer still installs `karyosort-rs` and tells you how to add Python later.

**Installer options**

| option (Linux / macOS) | option (Windows) | meaning |
|---|---|---|
| `--version v1.1.0` | `-Version v1.1.0` | install a given release (default: latest) |
| `--native-only` | `-NativeOnly` | only `karyosort-rs`, no Python needed |
| `--python-only` | `-PythonOnly` | only `karyosort` and `karyosort-verify` |
| `--bin-dir DIR` | `-InstallDir DIR` | where to install (default: `~/.local/bin` + `~/.karyosort`; `%LOCALAPPDATA%\karyosort`) |
| `--uninstall` | `-Uninstall` | remove KaryoSort |

To pass options to the one-line installers:

```sh
curl -fsSL https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.sh | sh -s -- --native-only
```

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/apoorv-ncorp/karyosort/main/install.ps1))) -NativeOnly
```

**Other ways to install**
- **With pip** (any OS, Python ≥ 3.10): `pip install git+https://github.com/apoorv-ncorp/karyosort`
- **Manual download:** prebuilt binaries are on the [Releases](https://github.com/apoorv-ncorp/karyosort/releases) page:

  | platform | file |
  |---|---|
  | Linux x86_64 | `karyosort-rs-x86_64-unknown-linux-gnu.tar.gz` |
  | Linux ARM64 | `karyosort-rs-aarch64-unknown-linux-gnu.tar.gz` |
  | macOS Apple silicon | `karyosort-rs-aarch64-apple-darwin.tar.gz` |
  | macOS Intel | `karyosort-rs-x86_64-apple-darwin.tar.gz` |
  | Windows x64 | `karyosort-rs-x86_64-pc-windows-msvc.zip` |

  - Check a download against `SHA256SUMS`.
  - The Linux binaries need glibc 2.17 or later (any Linux since about 2014).
- **From source:** `git clone https://github.com/apoorv-ncorp/karyosort && cd karyosort`, then:
  - Linux and macOS: `sh install.sh --source .`
  - Windows: `.\install.ps1 -Source .`
  - Building `karyosort-rs` needs Rust from [rustup.rs](https://rustup.rs).

## Quick start

A selection file lists the chromosomes to keep, one per line, in the order you want:

```text
chr1
chr2
chrX
```

**Sort with an explicit output file:**

```sh
karyosort -c selection.tsv --output sorted.bed run1.bed.gz run2.bed.gz
```

**Sort with automatic output naming.** This writes `sorted_bed_file_per_sample/X.selection.sorted.bed`:

```sh
karyosort -s X -c selection.tsv run1.bed.gz run2.bed.gz
```

**Use the native binary** (same output):

```sh
karyosort-rs -c selection.tsv --output sorted.bed run1.bed.gz run2.bed.gz
```

**Check a result independently:**

```sh
karyosort-verify selection.tsv sorted.bed run1.bed.gz run2.bed.gz
```

**Input and output details**
- **Inputs:** any number of tab-separated BED files, plain or gzip (including bgzip), concatenated in the order given.
- **Selection file:** lines starting with `#` and empty lines are ignored, and only the first word of each line is used.
- **Output order:** selection order, then start, then end, all compared numerically. Lines with equal keys stay in input order.
- **Output bytes:** every line is written exactly as it was read (extra columns, CRLF endings). A final newline is added if the last input line had none.

### Options of `karyosort`

| option | meaning |
|---|---|
| `-c FILE` | selection file (required) |
| `--output FILE` | output file; or `-s SAMPLE` [`-o DIR`] [`-n TAG`] for `DIR/SAMPLE.TAG.sorted.bed` |
| `-j N` | threads (default: all cores) |
| `-m 4G` | memory budget (default: half of the available RAM); above it, KaryoSort sorts in parts on disk |
| `--mode auto\|memory\|external` | force in-memory or on-disk sorting |
| `--tmpdir DIR` | where to put the temporary files of the external mode |
| `--engine auto\|fast\|portable` | `auto` uses the fast Numba engine, and for inputs outside its limits a pure-Python engine (see below) |
| `--timings`, `--stats` | per-stage times and bucket statistics on stderr |
| `-V`, `--version` | print the version |

**Limits of the fast engines and exit status 3.** The fast engines (`karyosort` and `karyosort-rs`) pack every line into a 64-bit key. They cannot handle:
- more than 127 selected chromosomes;
- coordinates of 2^36 (69 billion) or more;
- intervals of 1 Mb or longer;
- non-numeric start or end values.

For such inputs, `karyosort` automatically switches to its portable engine. It is slower but gives the same bytes as `sort -s`. `karyosort-rs` instead stops with exit status 3; use `karyosort` for those inputs. `karyosort-rs` also stops with status 3 when the data would not fit in memory.

## Performance

cfDNA-14M is 13.8 M plasma cell-free DNA fragments (two `.bed.gz` files, 140 MB). The task is to filter to chr1–22, X, Y and sort in that order. Each value is the median of 3 runs on an Intel Core Ultra 9 275HX with 24 threads, measured in WSL2 Ubuntu (see `bench/results_cfdna14m.md`).

| method | wall time | peak memory |
|---|---:|---:|
| KaryoSort, native (`karyosort-rs`) | 0.57 s | 0.8 GB |
| KaryoSort, Python (`karyosort`) | 1.03 s | 1.4 GB |
| KaryoSort, Python, external mode with a 512 MB budget | 1.80 s | 0.5 GB |
| Polars | 2.61 s | 5.5 GB |
| GNU `sort` (tuned, 24 threads) | 8.07 s | 2.8 GB |
| `bedtools sort -g` | 15.83 s | 5.5 GB |

On the same machine under native Windows 11, the same task took:
- 0.8–0.9 s with `karyosort-rs`;
- 2.5–3.1 s with `karyosort`.

All outputs were byte-identical to GNU `sort -s`.

To rebuild cfDNA-14M exactly, use `bench/rebuild_cfdna14m.sh` with the line index archived at [doi:10.5281/zenodo.25615719](https://doi.org/10.5281/zenodo.25615719). It downloads the public FinaleDB source file.

## Platform support

| | Linux x86_64 / ARM64 | macOS (Apple silicon / Intel) | Windows x64 |
|---|---|---|---|
| `karyosort` (Python) | yes | yes | yes |
| `karyosort-rs` (prebuilt) | yes | yes | yes (Windows on Arm: x64 build, untested) |
| `quick_bed_sort.sh` (bash wrapper with a mawk + GNU sort fallback) | yes | yes | WSL |
| `native/c` (C + OpenMP port, built from source) | yes | no | no |

## Repository layout

| path | contents |
|---|---|
| `karyosort.py` | the Python implementation (`karyosort` command) |
| `karyosort_verify.py`, `verify.py` | independent output checker |
| `native/rust`, `native/c` | native ports; `native/build.sh` builds both with `-march=native` for benchmarking |
| `quick_bed_sort.sh` | bash wrapper that falls back to a mawk + GNU `sort` pipeline |
| `install.sh`, `install.ps1` | installers |
| `tests/` | `test_cross_platform.py` (any OS) and `run_tests.sh` (Linux, against GNU sort) |
| `bench/` | benchmark harnesses and results of the paper |
| `paper/` | JOSS paper (`paper.md`, `paper.bib`) and `make_figures.py`, which draws the figures of the full manuscript (on bioRxiv) |

## Development

```sh
pip install -e .                               # or ./setup.sh for a local .venv
python tests/test_cross_platform.py            # any OS; set KARYOSORT_RS=path/to/karyosort-rs to include it
bash tests/run_tests.sh                        # Linux: Python implementation and fallback engine vs GNU sort
native/build.sh build && native/test_native.sh build/bin   # Linux: C and Rust ports
```

See `CONTRIBUTING.md` for how to report problems and send changes, and `RELEASING.md` for how releases are built.

## Citation

If you use KaryoSort, please cite the archived software: Singh A. *KaryoSort* (version 1.1.2). Zenodo, 2026. doi:[10.5281/zenodo.25653652](https://doi.org/10.5281/zenodo.25653652). For all versions, use doi:[10.5281/zenodo.25615686](https://doi.org/10.5281/zenodo.25615686). Details are in `CITATION.cff`.

## License

MIT; see `LICENSE`. The prebuilt `karyosort-rs` binaries include third-party code (libdeflate and others); see `THIRD_PARTY_LICENSES`.
