#!/usr/bin/env python3
"""verify.py -- independent correctness check (same as the `karyosort-verify` command).
Usage: verify.py SELECTION OUTPUT.bed INPUT.bed[.gz] [INPUT ...]"""
from karyosort_verify import main

if __name__ == "__main__":
    main()
