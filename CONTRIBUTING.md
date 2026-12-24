# Contributing to KaryoSort

Thank you for your interest in KaryoSort. Bug reports, benchmark results from other machines and pull requests are all welcome.

## Reporting a problem
Open an issue on the GitHub issue tracker and include:
- the exact command you ran;
- the KaryoSort version (`karyosort --version`, `karyosort-rs --version`), or the git commit;
- your OS, CPU count and RAM;
- a small input that reproduces the problem, if possible (a few BED lines plus the selection file).

**Wrong output is the most serious kind of bug.** KaryoSort promises output that is byte-identical to
```
LC_ALL=C sort -s -t$'\t' -k1,1n -k3,3n -k4,4n   # on lines decorated with the selection rank
```
For a ready-made reference, use `bench/reference_sort.sh`. `verify.py` checks any output independently.

## Development setup
```bash
git clone https://github.com/apoorv-ncorp/karyosort && cd karyosort
./setup.sh                                  # venv + dependencies + JIT warm-up
.venv/bin/python tests/test_cross_platform.py   # any OS (13 checks with KARYOSORT_RS set)
bash tests/run_tests.sh                     # Python implementation and fallback engine (18 checks)
native/build.sh build && native/test_native.sh build/bin   # C and Rust ports (needs gcc, cargo)
```

## Pull requests
- Keep each change focused, and describe what it changes and why.
- Every change must keep **all tests passing and outputs byte-identical** to the GNU reference.
- If a change affects speed, include before/after timings from `bench/benchmark.sh` or `bench/bench_ext.sh`, and say which machine you used.
- New behaviour needs a test in `tests/test_cross_platform.py`, `tests/run_tests.sh` or `native/test_native.sh`.

## Code of conduct
Be respectful and constructive. Harassment of any kind is not tolerated.

## Support
For questions about usage, open an issue with the `question` label.
