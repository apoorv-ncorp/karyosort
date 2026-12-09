#!/usr/bin/env python3
"""quick_bed_sort_decorator.py from the provided PDF (verbatim logic) -- baseline only."""
import sys, gzip
def load_selection_ranks(selection_file):
    ranks = {}
    with open(selection_file, 'r') as f:
        for idx, line in enumerate(f, 1):
            chrom = line.strip().split()[0]
            if chrom: ranks[chrom] = f"{idx:05d}"
    return ranks
def process_stream(selection_file, bed_files):
    ranks = load_selection_ranks(selection_file)
    for bed_path in bed_files:
        open_fn = gzip.open if bed_path.endswith('.gz') else open
        with open_fn(bed_path, 'rt') as f:
            for line in f:
                if line.startswith('#') or not line.strip(): continue
                cols = line.strip().split('\t')
                if cols[0] in ranks:
                    sys.stdout.write(f"{ranks[cols[0]]}\t{line}")
if __name__ == '__main__':
    process_stream(sys.argv[1], sys.argv[2:])
