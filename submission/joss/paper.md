---
title: 'KaryoSort: byte-exact sorting of BED files in a user-defined chromosome order at near-I/O speed'
tags:
  - Python
  - Rust
  - C
  - bioinformatics
  - genomic intervals
  - BED
  - sorting
authors:
  - name: Apoorv Singh
    orcid: 0000-0000-0000-0000
    corresponding: true
    affiliation: 1
affiliations:
  - name: Indian Institute of Technology Roorkee, India
    index: 1
date: 6 November 2026
bibliography: paper.bib
---

# Summary

Genomic interval files list regions of a genome, one per line. Examples are sequenced DNA fragments, regulatory elements and genetic variants. Many analysis tools read these files in a single pass and require them to be sorted. The sort order is usually by chromosome, in an order given by a reference or by a list of chromosomes the project cares about, then by position. KaryoSort takes one or more such files, possibly gzip-compressed:
- it keeps only the lines on the chosen chromosomes;
- it sorts them in the chosen order, then by start and end, keeping tied lines in their original order;
- it writes them out unchanged.

Its output is identical, byte for byte, to the classical Unix recipe, but it is produced 7–13 times faster (12 times for the C port at 14 M lines) and with a bounded amount of memory. KaryoSort is written in Python with Numba [@lam2015] and installs with `pip`. Optional C and Rust ports of the same algorithm produce the same bytes.

# Statement of need

**Why the order matters.** Sorted BED files are the input to streaming interval operations: intersection, merging, coverage, nearest-feature queries [@quinlan2010; @neph2012; @li2021bedtk] and tabix indexing [@li2011tabix]. Single-cell ATAC and cell-free DNA fragmentomics pipelines produce tens to hundreds of millions of fragments per sample [@snyder2016; @lo2021]. They re-sort them whenever a different reference or chromosome subset is used.

**Who needs it.** The order these pipelines require is often neither lexicographic nor "natural". It is defined by a *selection list* that also removes decoys, unplaced contigs or chrM. The task is therefore "filter, then stably sort by (rank in the list, start, end)". KaryoSort targets bioinformaticians who run this step at scale and need it to be fast, memory-safe and exactly reproducible.

**What it solves.** In practice the step is scripted: an `awk` filter, a rank decoration, GNU `sort`, then removal of the decoration. Every comparison re-parses text, and decompression is single-threaded. KaryoSort replaces that script with one command that:
- produces the same bytes;
- verifies its own preconditions;
- falls back to a portable shell engine for inputs outside its fast path.

# State of the field

We compared KaryoSort with BED-specific and general sorters on five public datasets of 1.06–257.6 M lines, verifying every output against GNU `sort -s`. None of the dedicated sorters performs the filter, an arbitrary order and stable ties in one step:
- **bedtools** `sort -g` [@quinlan2010], **bedtk** `sort -s` [@li2021bedtk] and UCSC **bedSort** [@kent2002] break ties by start only.
- **BEDOPS** `sort-bed` [@neph2012] supports only lexicographic order and rejects zero-length intervals.
- **gsort** [@gsort] does not filter, and its ties are unstable.
- **grit** [@grit] is the closest in design: a parallel stable sort in Rust. However, it does not read gzip and does not filter. Version 0.1.1 corrupts its output once the input exceeds 4 GiB (2^32 bytes), and it exceeded an 11 GiB memory limit on the largest inputs.
- **Data-frame libraries** (Polars, bioframe, PyRanges) can express the task, but they materialise every column in memory.

**Build or contribute?** We built a new tool rather than contributing to these, because the difference is not a missing option:
- bedtk's packed key omits the end coordinate;
- grit's design assumes uncompressed, unfiltered input and in-memory operation;
- GNU `sort` cannot avoid text comparisons.

KaryoSort's contribution is the combination that the task needs, built and verified as a whole:
- an order-embedding integer key that encodes an arbitrary selection order, the start and the end;
- a stable, merge-free distribution sort over that key;
- a fused parallel decompress-and-parse pass;
- an external mode that bounds memory.

# Software design

**Key and sort.**
- **Key.** Each line becomes one 64-bit key, `rank << 56 | start << 20 | (end − start)`, plus a pointer to the original bytes. Comparing keys is provably equivalent to the required order, and sorting becomes integer sorting.
- **Buckets.** Keys are distributed into about N/4096 cache-sized buckets. Each chromosome receives a number of buckets proportional to its record count, a training-free "karyotype prior" in the spirit of learned sorting [@kristo2020]. Its expected cost is bounded by the classical second-moment analysis of bucket sort [@devroye1981]. A per-chunk histogram and prefix sum make the parallel scatter stable.
- **Finishing.** Buckets are finished by insertion sort or by LSD radix sort, so the worst case is linear.
- **No merge.** Buckets cover disjoint key ranges, so no merge is needed. Gzip input is decompressed in parallel with rapidgzip [@knespel2023]. Lines are gathered in parallel and written sequentially, never re-formatted.

**Trade-offs we chose.**
- **Exactness over flexibility.** The output must equal `sort -s`, so every benchmark and test compares bytes against an independent reference.
- **Memory safety.** KaryoSort predicts its memory need before reading. When the need exceeds the budget it partitions by chromosome on disk, and peak memory follows the budget (0.4 GB at a 256 MB budget).
- **Fallback.** Inputs outside the 64-bit key's limits are detected during parsing and passed to a `mawk` + GNU `sort` engine, so correctness never depends on the fast path.
- **Python first, with native ports.** The Python/Numba implementation keeps the code short and installable with `pip`. The C (OpenMP) and Rust ports exist to show that the speed comes from the design, not the language: they are 1.6–2.8× faster than the Python version on 13.8 M lines, and the Python version is already 1.3–4.1× faster than grit on 5.7–13.8 M lines.

**Measured behaviour.** An ablation found that the karyotype prior adds robustness to skewed coverage, but no speed on realistic data; sorting itself is 2–3% of the run time. Decompression and writing dominate, and KaryoSort runs at about 2–3× the decompress-plus-write floor.

# Research impact statement

**Speed on realistic data.**
- On 13.8 M public plasma cell-free DNA fragments [@snyder2016], KaryoSort sorts in 0.57–1.03 s (native ports to Python version), against 8.1 s for tuned GNU `sort`, 4.4 s for grit, 7.9 s for `bedtk sort` and 15.8 s for `bedtools sort`.
- On five public inputs (ENCODE cCREs, RepeatMasker, plasma cfDNA fragments, dbSNP Common, and 10x ATAC fragments), a KaryoSort implementation was the fastest *correct* sorter in every case.
- On 257.6 M ATAC fragments, its external mode took 109 s with a 4.1 GB peak, against 311 s for GNU `sort`.

**Reproducibility.**
- All benchmarks, raw logs and dataset-preparation scripts are in the repository.
- Every benchmark input is public or synthetic, so every reported result can be reproduced.

**Wider value.** The benchmark harness found a data-corrupting bug in grit 0.1.1 on inputs larger than 4 GiB (reported upstream as grit issue #3), and a line-splitting bug in uutils `sort` 0.8.0 (then Ubuntu's default `sort`) when the buffer size is given as a percentage. Such findings are useful to anyone benchmarking or depending on these tools.

**Use in research.** KaryoSort is described in a preprint ‹bioRxiv DOI›. ‹Before submitting, add evidence of use by others: issues, citing preprints or pipelines. JOSS requires concrete evidence of research use.›

# AI usage disclosure

‹Review and keep accurate.›

Generative AI was used in this project. The tool was Claude (Anthropic), model Claude Opus 5.5, accessed through the Claude Code command-line tool in November 2026. It assisted with:
- **code:** implementing and refactoring the Python implementation, the C and Rust ports, the test suites and the benchmark scripts;
- **literature:** searching the literature and checking references;
- **text:** drafting documentation and this paper.

The author framed the problem, made the design decisions and reviewed, edited and validated all AI-assisted code and text. Validation comprised:
- 49 automated checks;
- byte-level comparison of every benchmark output against an independent GNU `sort -s` reference.

# Acknowledgements

This work received no specific funding.

# References
