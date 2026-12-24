# KaryoSort: linear-time, byte-exact sorting of BED files in a user-defined chromosome order at near-I/O speed

**Article type.** The manuscript is written as a software article in the *BMC Bioinformatics* "Software" structure. It can be cut down to a *Bioinformatics* Application Note or a *GigaScience* Technical Note.

**Author.** Apoorv Singh¹\* (ORCID [0009-0007-7553-2895](https://orcid.org/0009-0007-7553-2895))

¹ M.Tech. Structural and Computational Biology, Indian Institute of Technology Roorkee, Roorkee 247667, Uttarakhand, India

\* Corresponding author: apoorvsb@hotmail.com

> **Status.** Manuscript v6 (2026-12-04). The course cfDNA data are no longer used. Every result that was measured on them has been re-measured on cfDNA-14M, a public, same-size subset of plasma cfDNA fragments from a healthy donor (Snyder et al. 2016, sample IH02, processed by FinaleDB). Its numbers come from `bench/results_cfdna14m.md` and `bench/results_cfdna14m_raw.log`.
>
> Manuscript v4 (2026-11-06). Every number in it is produced by a script in `bench/`; the *Reproducibility* section maps each table and figure to its command. Items marked ‹…› must be completed by the authors. Items marked **[pending]** need experiments that could not be run in our environment. They are listed in the *Pre-submission checklist*.
>
> **Naming.** The tool was renamed from GLDS to KaryoSort, because "GLDS" is the accession prefix of NASA GeneLab datasets.

---

## Abstract

**Background.** Many genomics workflows require interval (BED) files that are:
- restricted to a chosen set of chromosomes, and
- ordered by the chromosome's position in a reference or *selection* list, then by start, then by end.

This order is a precondition for single-pass interval sweeps, merging, coverage computation and indexing.

**The gap.** No dedicated BED sorter performs the filter and an arbitrary chromosome order with stable ties in one step. In practice the task is done in one of three ways:
- GNU `sort` inside a decorate–sort–undecorate script;
- `bedtools sort` with a genome file;
- data-frame libraries.

**Results.** We present KaryoSort, a genome-linearized distribution sort. It:
- embeds the user-defined order into one 64-bit integer per record;
- sorts the keys with a stable, merge-free parallel distribution sort;
- fuses parallel gzip decompression, parsing, filtering and key construction into one pass;
- writes the original line bytes unchanged.

We prove that the key embedding preserves the order exactly. We also bound the cost of prior-guided bucketing by the χ² divergence between data and prior, and show that with count-weighted buckets only *within-chromosome* non-uniformity contributes to it. A radix guard keeps the worst case linear.

Performance on 13.84 million public plasma cell-free DNA fragments (427 MB of text in two gzip files):
- **Speed:** 1.03 s with 24 threads, and 0.57–0.58 s for the C and Rust ports. That is **7.8×** faster than tuned GNU `sort` 9.7 (**14×** for the ports), **2.5×** faster than Polars, **7.9×** faster than BEDOPS `sort-bed` (in that tool's lexicographic order), **7.0–8.5×** faster than `bedtk sort` (the closest competitor, a packed-key radix sorter; 3.8–4.3× on one core) and **13×** faster than a typical decorate–sort–undecorate script.
- **Correctness:** output byte-identical to `LC_ALL=C sort -s`.
- **Efficiency:** within about 2–3× of the decompress-plus-write I/O floor.
- **Scaling:** time grows linearly. At 112 million lines KaryoSort takes 6.9 s in memory, against 90.8 s for GNU `sort` (13×). With the default memory budget it switches to an external mode, which takes 11.1 s and peaks at 2.1 GB.
- **Second platform:** on x86-64 and Arm64 cloud VMs with 4 vCPUs, the speed-ups hold, with byte-identical output: 10–11× over GNU `sort` for the Python version and 18–20× for the native ports.
- **Native ports and five public datasets.**
  - C and Rust ports of the same algorithm produce byte-identical output.
  - The five datasets range from 1.06 M to 257.6 M lines: ENCODE cCREs, RepeatMasker, cfDNA, dbSNP Common and 10x ATAC fragments.
  - On every dataset and task, a KaryoSort implementation is the fastest *correct* sorter.
  - Against grit, a parallel Rust sorter and the strongest competitor, the faster native KaryoSort port is 4.5–7.7× faster on 5.7–13.8 M lines.
  - On 257.6 M lines it is 2.9× faster than GNU `sort`; grit, bedtk and the in-memory native ports cannot run there.

An ablation shows that, once the key is packed, the bucketing rule hardly affects speed: the karyotype prior is no faster than a plain radix split on realistic data. Its benefit is robustness: it is 1.7–2.2× faster under extreme skew. What does matter is the top-down, cache-local structure: on the same keys, KaryoSort's single scatter into cache-sized buckets is 1.8–2.7× faster than a whole-array LSD radix sort, which needs 6–7 full passes. LSD radix wins, by 15%, only under extreme skew.

A bug in Ubuntu's default `sort` at the time (uutils 0.8.0), which splits lines when the buffer size is given as a percentage, is documented on both public fragment datasets.

**Conclusions.** Sorting BED files in a custom chromosome order is limited by I/O, not by the sorting algorithm or the language. A packed-key, stable distribution sort fused with parallel decompression approaches that limit. KaryoSort is open source, checked by an independent verifier, and falls back automatically to a portable shell engine.

**Keywords:** BED; genomic intervals; sorting; radix sort; distribution sort; learned sorting; parallel gzip; cell-free DNA; Numba.

---

## 1 Background

### 1.1 Sorted interval files
**Why order matters.** Coordinate order is a precondition for most streaming interval algorithms.
- Single-pass sweeps in BEDTools (`-sorted`), BEDOPS (`bedops`, `bedmap`) and bedtk intersect or merge intervals with bounded memory, *provided* both inputs share one chromosome order [1–3].
- tabix indexes require position-sorted, BGZF-compressed input [4].
- Coverage tracks, fragment-length profiles and cell-free DNA (cfDNA) fragmentomics pipelines [5–7] all start from sorted fragments.

**Which order.** The required chromosome order is often neither lexicographic (chr1, chr10, chr11, …) nor "natural" (chr1, chr2, …, chr10). It is set either by:
- a reference index or genome file (`.fai`, `.genome`), or
- a project-specific *selection list*, which also drops decoys, unplaced contigs and chrM.

**The task.** Given BED files and a selection list S:
1. keep only records on chromosomes in S;
2. order them by the chromosome's position in S, then by start, then by end;
3. keep records that are equal under this order in their input order.

### 1.2 Existing tools
We surveyed BED and interval sorters across ecosystems (Supplementary Table S1). Their behaviour was taken from documentation and, where the documentation was silent, from source code.

**Dedicated BED sorters.** None performs the task in one step.

| tool | chromosome order | ends as tie-breaker? stable? | other behaviour | engine |
|---|---|---|---|---|
| `bedtools sort` [1] | genome-file order with `-g`/`-faidx` | no / no: compares starts only, with C++ `std::sort` | stops with an error on a chromosome missing from the genome file | single-threaded |
| BEDOPS `sort-bed` [2] | lexicographic only | yes / no: breaks remaining ties by comparing the rest of the line | — | single-threaded |
| `bedtk sort` [3] | custom, via `-s` | no / no: radix sort on the packed key `contig≪32 \| start` | does not filter | single-threaded |
| `gsort` [8] | genome-file order | yes / no: unstable Go `sort.Sort` | stops with an error on unknown chromosomes | external merge |
| UCSC `bedSort` [9] | lexicographic | no / no | — | — |
| `igvtools sort` [10] | — | no | — | — |
| grit (Rust) | genome-file order | yes / yes | appends unknown chromosomes after known ones; reads no gzip | parallel |

**General-purpose tools.**
- **GNU `sort`.** It can do everything required: a rank prefix gives the custom order, and `-s` gives stability. It needs an external filter, however, and its default parallelism is capped at 8 threads.
- **Data-frame libraries.** bioframe [11], PyRanges [12], polars-bio [13], Polars, GenomicRanges [14] and valr can express parts of the task, at the cost of materialising columns in memory.
  - bioframe and GenomicRanges support arbitrary orders.
  - bioframe sorts unlisted chromosomes last instead of dropping them.
  - GenomicRanges needs `keepSeqlevels(…, pruning.mode="coarse")` followed by `sort()`.

**Published throughput.**
- **bedtk paper [3].** It sorted 9.94 M intervals in 5.35 s of CPU time on a 2.2 GHz EPYC core (≈1.9 M lines/s), against 11.25 s for `sort-bed` and 21.14 s for `bedtools sort`.
- **Other tools:** we found no published sort benchmarks for grit, gia/bedrs, PyRanges v1, polars-bio, bioframe or Polars on BED data.
- **Parallel decompression:** no BED sorter documents parallel decompression of ordinary gzip.

### 1.3 Why sorting is the wrong place to optimise
**The sort itself is cheap.** A comparison sort needs only about log₂N ≈ 24 comparisons per record. The decorate–sort–undecorate pipeline is slow for other reasons:
- every comparison re-parses text fields;
- decompression is single-threaded;
- every byte passes through two or three pipes.

**The floor is I/O.** Any correct method must decompress and read every input byte and write every output byte. Once that floor is approached, the choice of sorting algorithm matters little. §3 quantifies this.

### 1.4 Contributions
1. **Order-embedding key (§2.3).** A 64-bit key with a proof of correctness. It encodes an arbitrary selection order and the start/end tie-break, and lets filtering be fused into parsing.
2. **Stable, merge-free parallel distribution sort (§2.4, §2.6).** The output is byte-identical to the POSIX stable sort.
3. **Divergence-based cost analysis of prior-guided bucketing (§2.4).**
   - It specialises the classical Devroye–Klincsek criterion [15, 16] to genomic records.
   - A chain-rule decomposition shows that count-weighted buckets cancel all between-chromosome skew.
4. **Fused, memory-bounded implementation (§2.6–§2.8):**
   - parallel decompression;
   - one-pass parsing and filtering;
   - ring-buffered gather;
   - automatic external mode with a line-aware memory estimate;
   - independent verifier and portable fallback.
5. **Three implementations of one algorithm:** Python/Numba, C/OpenMP and Rust, all with byte-identical output (§2.9).
6. **Empirical study (§3):**
   - comparisons with general and BED-specific sorters, including grit, bedtk, gsort, BEDOPS, UCSC `bedSort` and bedtools, on five public datasets of 1.06–257.6 M lines;
   - a scaling study to 1.12 × 10⁸ records;
   - a stage breakdown;
   - an ablation with a negative result: the distribution prior buys robustness, not speed;
   - a sort-stage comparison with whole-array LSD radix sorting, which locates the gain in cache locality.

---

## 2 Implementation

### 2.1 Problem definition
**Records and input.**
- A BED record is a line r = (c, s, e, x): c is the chromosome name, s and e are integers with 0 ≤ s ≤ e (0-based, half-open), and x is the rest of the line.
- The input R = (r₁, …, r_N) is the concatenation of one or more files.

**Selection list.**
- S = (c₁, …, c_K) is the selection list with duplicates removed (first occurrence wins).
- rank(cᵢ) = i − 1.

**Order.** x <_S y if and only if (rank(c_x), s_x, e_x) <_lex (rank(c_y), s_y, e_y).

**Output.** The subsequence R_S = (r ∈ R : c_r ∈ S), stably sorted by <_S: records that are equal under <_S keep their input order. Each record is written as its original bytes. This output is a deterministic function of the input.

**Reference implementation.** The same output is produced by decorating each line with its rank and running `LC_ALL=C sort -s -t$'\t' -k1,1n -k3,3n -k4,4n`, then removing the decoration (`bench/reference_sort.sh`). We use that pipeline as the correctness reference.

### 2.2 Properties of BED data that we use
BED is tab-separated, with 3 required and up to 9 standard optional fields. Lines beginning with `track`, `browser` or `#` are metadata [17].

| | property | value in our data | consequence |
|---|---|---|---|
| P1 | small coordinates | max start 248,946,357 < 2²⁸ (longest human chromosome 2.49 × 10⁸ bp) | 36 bits for start leave a 2⁸ margin |
| P2 | short intervals | ℓ = e − s ∈ [2, 431]; a mononucleosomal peak at 167 bp, as expected for cfDNA [5, 6], plus a short-fragment population from the single-stranded library (26% of fragments < 100 bp, peak at 53 bp) | storing ℓ instead of e needs ≤ 20 bits |
| P3 | unordered input | shuffled runs; about N/2 ascending runs | adaptive (run-merging) sorts gain nothing |
| P4 | near-uniform coverage in whole-genome assays | χ² = 0.082 against the prior (§2.4); 0.89 for ATAC fragments | the genome coordinate is a good CDF estimate |

Correctness never depends on P1–P4. P1 and P2 decide whether the fast path applies (§2.3), and P4 affects speed only (§2.4).

### 2.3 Order-embedding key
**Definition 1 (packed key).** For a record with rank r, start s and end e,

  κ(r, s, e) = r·2⁵⁶ + s·2²⁰ + (e − s)

within the *bit budget* 0 ≤ r < 2⁷, 0 ≤ s < 2³⁶ and 0 ≤ e − s < 2²⁰. κ fits in a signed 64-bit integer. Records not in S receive the sentinel key 2⁶³ − 1.

**Lemma 1 (order embedding).** For records x and y within the budget, κ(x) < κ(y) if and only if x <_S y. Also, κ(x) = κ(y) if and only if their (r, s, e) are equal.

*Proof.*
- The fields occupy the disjoint bit ranges [56, 63), [20, 56) and [0, 20), and each value is below its range's capacity. So integer comparison of κ is lexicographic comparison of (r, s, e − s).
- For equal r and s, the map e ↦ e − s is strictly increasing.
- Together these give the order claim, and equality follows the same way. ∎

**Consequences.**
- **Integer sort.** Sorting the records becomes sorting N integers from a universe of size 2⁶³. The comparison lower bound ⌈log₂N!⌉ does not apply, and radix or distribution sorting runs in O(N·w/b) for w-bit keys and b-bit digits [18].
- **Record layout.** Each record becomes a pair (κ, v). Here v = (byte offset ≪ 24) | (line length) locates the original line, which allows lines up to 16 MiB and buffers up to 512 GiB.
- **Free filtering.** Lines not in S, header lines and lines with malformed coordinates receive the sentinel key during parsing and cost nothing afterwards.

**Out-of-budget inputs.** The fast path exits with status 3 when the input has any of:
- more than 128 selected chromosomes;
- a start of 2³⁶ or more;
- a length of 2²⁰ or more;
- a line longer than 16 MiB.

`karyosort.py` then switches automatically to its portable engine, and the wrapper `quick_bed_sort.sh` to its shell engine (§2.8). Correctness therefore never depends on the budget.

**Relation to existing keys.**
- SAMtools has radix-sorted a packed (reference id, position, strand) key since release 1.9 (2018) [19, 20].
- bedtk packs `contig≪32 | start` and radix-sorts it [3].
- fgumi uses a similar 64-bit key [21].

Our key differs in three ways:
- it uses the *selection rank*, so any user order maps to one contiguous integer range;
- it carries the length, so ends break ties within one word;
- combined with a stable sort, it reproduces `sort -s` byte for byte.

### 2.4 Distribution sort with a karyotype prior
**Distribution sorting.** A distribution sort maps a key x to bucket ⌊B·F̂(x)⌋ for some estimate F̂ of the key CDF, then sorts each bucket.
- If F̂ is monotone, the buckets are disjoint key ranges, so the output is their concatenation and no merge is needed.
- Flashsort uses a linear F̂ [22]; LearnedSort trains a model [23, 24]; AIPS²o integrates such a model into parallel sample sort [25].

**Karyotype prior.** For whole-genome assays, coverage is approximately uniform along each chromosome (P4). That gives a training-free F̂ built from two statistics collected during parsing:
- n_c, the number of records on chromosome c;
- M_c, the largest start on chromosome c.

The bucket map is:

  B_c = max(1, round(B·n_c/N)),  base_c = Σ_{c′ <_S c} B_{c′},  bucket(c, s) = base_c + min(B_c − 1, ⌊s·B_c/(M_c + 1)⌋).

This map is monotone in κ. In effect it is one radix digit on the chromosome rank followed by a per-chromosome Flashsort, with each chromosome's bucket budget proportional to its record count. KaryoSort uses B = ⌈N/4096⌉ coarse buckets, so a typical bucket (about 64 KB of keys and values) fits in L2 cache.

**Theorem 1 (expected bucket occupancy).** Let N keys be i.i.d. from a distribution P, and let the B buckets have equal mass under the prior Q (q_b = 1/B). Let p_b = P(bucket b), and let n_b be the bucket counts. Then

  E[Σ_b n_b²] = N + N(N − 1)·(1 + χ²(P_B ‖ Q_B))/B,  where χ²(P‖Q) = Σ_b (p_b − q_b)²/q_b.

*Proof.*
- n_b ~ Bin(N, p_b), so E[n_b²] = N·p_b + N(N − 1)·p_b².
- Summing over buckets gives E[Σ_b n_b²] = N + N(N − 1)·Σ_b p_b².
- With q_b = 1/B, Σ_b p_b² = (1/B)·Σ_b p_b²/q_b = (1 + χ²)/B. ∎

**Credit.** Theorem 1 is a restatement, not a new result. For keys on [0, 1] and uniform Q we have 1 + χ²(P‖U) = ∫f². Linear expected time for bucket sort when ∫f² < ∞ is the classical criterion of Devroye and Klincsek [15, 16]. Our version applies it after transforming the keys through Q's CDF.

**Corollary 1.** Sort each bucket by insertion sort (at most n_b²/2 moves) and set B = N/α. The bucket phase then has expected cost O(N·(1 + α(1 + χ²))). By the data-processing inequality, χ²(P_B‖Q_B) ≤ χ²(P‖Q), so refining a prior can only lower the bound.

**Proposition 1 (chain rule).** Suppose buckets are nested within chromosomes, chromosome c owns B_c buckets, and q_b = Q(c)/B_c inside its block. Then

  1 + χ²(P_B‖Q_B) = Σ_c (P(c)²/Q(c))·(1 + χ²_c),

where χ²_c is the divergence of the within-chromosome bucket distribution from uniform over B_c buckets. Under count weighting, Q(c) = B_c/B = P(c) up to rounding, and the identity reduces to

  χ²(P_B‖Q_B) = Σ_c P(c)·χ²_c.

*Proof.* Write p_b = P(c)·p_{b|c} and q_b = Q(c)·q_{b|c}, so that Σ_{b∈c} p²_{b|c}/q_{b|c} = 1 + χ²_c. Then sum over chromosomes. ∎

**Interpretation.** With count-weighted buckets, between-chromosome skew costs nothing. Examples of such skew:
- no chrY reads in female samples;
- aneuploidy;
- uneven mappability between chromosomes.

Only the record-weighted average of *within*-chromosome non-uniformity remains. This explains the ablation (§3.7):
- Equal buckets per chromosome raise χ² from 0.082 to 0.357 on cfDNA-14M.
- An MSD radix split over the fixed 28-bit start field raises it to 1.30, because short chromosomes leave most of their buckets empty.

**Caveats.**
- BED records are not i.i.d., but Σn_b² is deterministic and is reported by `--stats`.
- Rounding B_c breaks exact equal mass slightly.
- Duplicate starts are point masses, which make the continuous χ² infinite. We therefore always use the discretised χ²(P_B‖Q_B), and the radix guard below caps their cost.

**Two-level refinement and radix guard.** Inside each coarse bucket b (n_b records):
1. A counting sort places the records into n_b fine bins, using the linear map restricted to the bucket's start range.
2. Each fine bin of size m is finished by:
   - insertion sort if m ≤ τ (τ = 32);
   - otherwise, a stable LSD radix sort with 8-bit digits, over only the bit positions that vary within the bin (the OR of k ⊕ k₀).

Coarse buckets with n_b ≤ τ go straight to insertion sort.

**Lemma 2 (linear worst case).** The bucket phase costs O(N·(τ + w/8) + B·w) in the worst case, which is O(N) for w = 64 and τ = 32.

*Proof.* Each record is counted and moved once at the fine level. Insertion sort on a bin of size m ≤ τ costs O(m·τ). Radix sort on a bin of size m costs O((m + 256)·w/8). Summing over all bins gives the bound. ∎

### 2.5 Complexity
**Notation.** S is the number of uncompressed input bytes, N the number of lines, B ≈ N/4096 the number of coarse buckets, T the number of threads and K the number of selected chromosomes.

**Proposition 2 (time).** KaryoSort runs in Θ(S + N + T·B + T·K) time, which is Θ(S) since S ≥ N. This is optimal, because any correct algorithm must read every input byte. By stage:
- decompression: O(S);
- line splitting, parsing and filtering: O(S), with an O(1) expected hash lookup per line;
- histogram and stable scatter: O(N + T·B);
- bucket sort: O(N) (Lemma 2);
- gather and write: O(S).

**Parallel span.** Every stage except gzip decompression is data-parallel, giving a span of O(S/T + T·B). Ordinary gzip is decompressed by speculative parallel inflation (rapidgzip) [26], which scales sub-linearly.

**Proposition 3 (memory, in-memory mode).** Peak memory is about S + 32N + 8TB + 3P + C bytes:
- the decompressed text (S);
- the (κ, v) arrays before and after the scatter, 16 B per line each (32N). Per-segment parse arrays are freed once they are scattered.
- the bucket histogram (8TB);
- three output ring buffers of at most P = 64 MiB each (3P);
- the decompressor cache (C).

Total memory is O(S + N). The output itself is never held in memory.

**Memory estimate.** KaryoSort predicts its need before reading the input. It estimates S from the gzip trailer, and N from the mean line length in the first 4 MB of input. It then uses

  need = S + 34N + max(1 GiB, 0.3·S).

The last term covers the decompressor's cache and the output ring buffers, and the cache grows with the input. Three calibration cases:

| input | S | estimate | measured peak (forced memory mode) |
|---|---:|---:|---:|
| cfDNA-14M, 13.8 M lines | 0.43 GB | 2.0 GB | 1.37–1.44 GB |
| 112 M short synthetic lines | 3.2 GB | 8.1 GB | 8.1 GB |
| dbSNP, 15 M lines of 423 B | 6.4 GB | 8.9 GB | 8.8 GB |

### 2.6 Parallel, stable, merge-free pipeline
**Algorithm 1** (KaryoSort, in-memory mode):
```
input : BED files F1..Fm (gzip or plain), selection list S, threads T
1  build open-addressing hash table  chromosome name -> rank
2  for each file Fi   (decompression of Fi+1 overlaps parsing of Fi)
3      parallel-gzip decompress Fi into the shared buffer BUF (readinto; no copy)
4      split BUF[Fi] at newlines into T chunks; count lines per chunk         (parallel)
5      parse chunks: line -> (kappa, v);  per chunk: n_c, M_c                   (parallel)
6  bucket map from n_c, M_c (Section 2.4);  B = ceil(N / 4096)
7  H[t][b] <- per-chunk bucket histogram                                       (parallel over t)
8  D[t][b] <- exclusive prefix sum of H in (bucket, chunk) order               # stability
9  scatter (kappa, v) of chunk t to D[t][b]++                                  (parallel over t)
10 sort each bucket: fine counting sort; insertion (<= tau) or LSD radix (> tau) (parallel over b)
11 O[b] <- exclusive prefix sum of output bytes per bucket
12 for each window of buckets covering ~64 MiB of output:
13     copy BUF[v.offset : v.offset + v.len] of every record to its output offset (parallel)
14     pass the window to the writer thread (pwrite); reuse one of 3 ring buffers
```

**Lemma 3 (stability).** Records with equal κ are output in input order.

*Proof.*
1. Chunks are contiguous and numbered in input order, and step 8 runs its prefix sum over (bucket, chunk) in that order. So within each bucket, the records of chunk t precede those of chunk t + 1.
2. Within one chunk, the scatter visits records in input order.
3. Counting sort, insertion sort with strict comparison, and LSD radix sort are all stable. ∎

**No merge step.**
- **Concatenation.** Buckets are disjoint, increasing key ranges, so their concatenation is the sorted output.
- **Parallel gather.** Step 11 gives every bucket its output byte offset, so threads copy lines independently. A dedicated thread writes each 64 MiB window while the next one is gathered.
- **Exact bytes.** Lines are copied as raw bytes and never re-formatted, so optional columns, CR characters and other content are preserved exactly.

**Parsing.**
- Lines are split at `\n`. A trailing `\r` is accepted after the end coordinate.
- The chromosome name is hashed with a polynomial hash while scanning to the first tab, then looked up in an open-addressing table. A byte comparison rules out hash collisions.
- Coordinates are parsed with bounded digit loops (≤ 11 digits).
- Malformed lines on a *selected* chromosome are counted. If any are found, the whole run is handed to the fallback engine, which reproduces `sort`'s semantics exactly.

### 2.7 Bounded-memory external mode
**When it is used.** KaryoSort switches to external mode when the estimate in §2.5 exceeds the budget M. The default budget is half of `MemAvailable`; `--mem` overrides it.

**Steps.**
1. **Partition.** Stream the input in blocks of min(1 GiB, max(16 MiB, M/4)) and append each line to a per-chromosome spill file, preserving input order.
   - A writer thread writes block i while block i+1 is decompressed, parsed and grouped.
   - If M < 3 GiB, a streaming single-threaded decompressor (ISA-L) replaces rapidgzip, whose cache would not fit.
2. **Sort.** Process the spill files in selection order:
   - a file of size ≤ M/3 is sorted in memory with the core of §2.6 and appended to the output;
   - a larger file is split into G = min(4096, 2⌈size/(M/3)⌉) start-coordinate ranges using the uniform prior, and each range is processed recursively, to depth ≤ 6.

**Properties.**
- **Stability.** Partitioning preserves input order, so the output is identical to in-memory mode.
- **I/O.** Each recursion level reads and writes the data once. On cfDNA-14M one level suffices for practical budgets.
- **Overlap.** While spill file r is sorted, spill file r + 1 is read by a prefetch thread.
  - On dbSNP (6.4 GB of text), these two overlaps cut external-mode time from 64 s to 39 s, with identical output.
  - Each overlap holds at most one extra block or spill file in memory, so the budget still holds.
- **Relation to prior work.** This is the external-memory distribution sort [27, 28], with split points taken from the prior instead of from samples.
- **Memory guarantee and its limit.** Peak memory is bounded by about M plus the runtime, *unless* a single start position holds more than M/3 bytes of lines; recursion cannot split such a range. A two-word key with a sequence-number tie-break would remove this limit (§4.4).

### 2.8 Fallback engines, wrapper and verifier
**Portable engine.** For inputs outside the fast path, `karyosort.py` switches automatically to a pure-Python engine. Such inputs are malformed or non-numeric fields, out-of-budget coordinates or lengths, or more than 127 selected chromosomes. The portable engine is slower, but its output is still byte-identical to `sort -s`. `--engine fast` disables the switch and exits with status 3 instead.

**Wrapper.** `quick_bed_sort.sh` runs KaryoSort and switches to the bash engine when needed. It writes `<outdir>/<sample>.<selection-tag>.sorted.bed`.

**Shell engine.**
1. `mawk` partitions the lines by rank.
2. GNU `sort -s -k2,2n -k3,3n` sorts each partition; partitions are sorted in parallel.
3. The partitions are concatenated in selection order.

It needs about 0.11 GB, and the wrapper runs it automatically when Numba is missing or the bit budget is exceeded.

**Verifier.** `verify.py` shares no code with KaryoSort. It checks:
- line counts;
- multiset equality of line contents (an order-independent sum of 64-bit BLAKE2b hashes);
- that no foreign chromosomes are present;
- the order <_S between consecutive lines.

**Test suite** (18 cases) covers:
- input formatting: CRLF selection files with comments and duplicates, header lines, CRLF data, a missing final newline, mixed plain and gzip input, run through both the KaryoSort engine and the fallback engine;
- edge cases: empty results, and out-of-budget lines that trigger the fallback;
- data shapes: synthetic uniform, clustered and adversarial data, each in normal and reversed selection order;
- external mode with a 24 MB budget.

A second, cross-platform suite (`tests/test_cross_platform.py`, 13 checks with `karyosort-rs`) runs in CI on Linux, macOS and Windows with Python 3.10 and 3.13. CI also tests the installers on all three systems.

**Implementation.** About 1,100 lines of Python using:
- NumPy;
- Numba [29]: native compilation, parallel loops, cached compilation;
- rapidgzip [26];
- python-isal.

### 2.9 Native implementations in C and Rust
To separate the algorithm from the runtime, we implemented the same in-memory pipeline twice more:
- **karyosort-c:** C11 with OpenMP, about 670 lines.
- **karyosort-rs:** Rust with standard-library scoped threads and no async runtime, about 1,000 lines. Its operating-system calls are in one module, so it builds on Linux, macOS and Windows. Prebuilt binaries are attached to each GitHub release.

**What is identical across all three implementations:**
- key packing (Definition 1);
- the count-weighted bucket map, with ties rounded to even as in NumPy;
- the stable per-chunk histogram and scatter (Lemma 3);
- the per-bucket finish: insertion sort for buckets of ≤ τ records, otherwise LSD radix over the varying bytes. The prior-guided fine level is dropped, following the ablation (§3.7).

The outputs of all three are therefore byte-identical (§3.2).

**Where the native ports differ from the Python version:**
1. **Input.** All inputs live in one reserved virtual address range, so a line is addressed by one 40-bit global offset.
   - Uncompressed files are `mmap`ed into that range in place, with no copy.
   - Gzip files are decompressed by libdeflate, using one thread per file and any number of gzip members. Both ports link the same libdeflate 1.26 source.
   - Unlike rapidgzip, a single large gzip member is therefore decoded on one core.
2. **Output.**
   - All threads gather about 2 MB parts in parallel into a 128 MB window.
   - A single writer thread streams the previous window to disk in file order, with double buffering.
   - Gathering stays parallel and writing stays sequential. In an earlier version every thread `pwrite`d its own part at scattered offsets, which was several times slower once the output exceeded the page cache (§3.6).
   - Write-back to disk is started early (`sync_file_range`) after each window only when the output is larger than a quarter of available memory. For smaller outputs, early write-back made the write run at disk speed on slow disks (§3.11).
3. **Memory.**
   - Peak memory is S + 32N plus about 0.3 GB of buffers, with no decompressor cache.
   - If this exceeds the budget, the program exits with status 3, as it does for malformed or out-of-budget lines. The caller then falls back to `karyosort.py` (external mode) or to the shell engine.
   - The native ports have no external mode.

---

## 3 Results

### 3.1 Data, hardware and protocol
**Main dataset: cfDNA-14M.** Plasma cell-free DNA of a healthy donor, sample IH02 of Snyder et al. [6] (GEO GSE71378, SRA SRR2130051, single-stranded library), as hg38 fragments processed by FinaleDB [45]. `bench/prep_cfdna.sh` downloads the 456.7 M-fragment file, draws a seeded random subset and writes it as two shuffled BED6 files, like two sequencing runs:
- 13,835,737 fragments, the size of the dataset used in earlier drafts;
- 140 MB of gzip, 427 MB uncompressed;
- 13,780,382 fragments (425 MB) on the 24 selected chromosomes (chr1–22, X, Y); 55,355 on 116 other contigs.

The random subset depends on the `mawk` build. Re-running `prep_cfdna.sh` on Ubuntu 24.04 (mawk 1.3.4 20240123) gave a different subset of the same size on every run (§3.11). The exact files can therefore be rebuilt from a line index into the public source file, archived on Zenodo (doi:10.5281/zenodo.25615719) [47]. `bench/rebuild_cfdna14m.sh` extracts the indexed lines and checks their content against SHA-256 values. The fragments themselves are not redistributed.

**Synthetic data** (`bench/gen_synth.py`). About 1% of fragments fall on unselected contigs. Three models:
- *uniform*: fragments uniform along each chromosome, with a centromere-like gap;
- *clustered*: 50% of fragments in 200 hotspots of 5 kb, imitating ChIP or ATAC data;
- *adversarial*: all fragments in one 1 Mb window of chr1.

Each model is generated as 14 M fragments in two files. The scaling study uses 8 files × 14 M uniform fragments (3.2 GB of text).

**Public datasets** (§3.4). Each was shuffled with a fixed seed before benchmarking; `bench/prep_ext.sh` reproduces this.

| dataset | source | lines | text |
|---|---|---:|---:|
| cCREs | ENCODE SCREEN V3 candidate cis-regulatory elements [39] | 1.06 M | 0.1 GB |
| RepeatMasker | UCSC hg38 `rmsk` [41], as BED6+2 | 5.68 M | 0.4 GB |
| cfDNA-14M | plasma cfDNA, healthy donor IH02 [6], hg38 fragments from FinaleDB [45]; random subset (above) | 13.8 M | 0.43 GB |
| dbSNP | UCSC hg38 `snp151Common` [40] | 15.2 M | 6.4 GB |
| ATAC | 10x Genomics 10k PBMC ATAC v2 fragments [42] | 257.6 M | about 10 GB |
| ATAC-14M | the first 13,835,737 lines of the shuffled ATAC fragments (Supplementary Table S2) | 13.8 M | 0.62 GB |

Notes on these datasets:
- **dbSNP** has 423 B per line on average, with empty fields and zero-length insertions; 14.4 M of its lines are on the selected chromosomes.
- **ATAC** has its 51 comment lines removed.

**Second fragment dataset.** ATAC-14M has the same size as cfDNA-14M but comes from a different assay, with longer fragments (1–4,684 bp) and stronger within-chromosome skew (χ² = 0.89). Supplementary Table S2 repeats Table 1 and §3.6–§3.10 on it.

**Hardware.** Intel Core Ultra 9 275HX (24 cores) with 31 GB RAM, of which 15 GB is visible to WSL2. Ubuntu 26.04 runs under WSL2, and all data are on the Linux ext4 volume.

**Software.**
- Python 3.13, NumPy 2, Numba 0.6x, rapidgzip 0.16.
- Two `sort` implementations: GNU coreutils 9.7 `sort` (`gnusort`), and uutils coreutils 0.8.0 `sort`, which was Ubuntu's default `/usr/bin/sort` when the study began (by 2026-12 Ubuntu shipped uutils 0.10.0; the final runs use the official 0.8.0 release binary).
- bedtools 2.31.1, BEDOPS `sort-bed` (Ubuntu package), Polars 2.1.
- Interval sorters:
  - grit 0.1.1 [43];
  - bedtk (commit fa2cc15);
  - gsort 0.1.4 (Ubuntu package);
  - UCSC `bedSort` (Kent utilities binary).
- Native KaryoSort ports: gcc 15.2 (`-O3 -march=native`), rustc 1.99 (`-C target-cpu=native`, fat LTO), libdeflate 1.26 [44].

**Protocol.**
- One warm-up run, then the median of 3 timed runs (2 runs at 112 M).
- Wall time and peak RSS come from `/usr/bin/time`, with a warm page cache. RSS is reported as MB = KiB/1024 and GB = MB/1000.
- Each output is compared byte for byte with the GNU reference, or with GNU `sort` in the tool's own order when the tool supports only another order.
- **Five-dataset runs (§3.4) and native scaling runs (§3.5)** follow a stricter protocol:
  - each timed run starts with its output deleted and `sync`;
  - each output is then evicted from the page cache (`bench/evict.py`, `posix_fadvise`);
  - each output is checked four ways: line-multiset fingerprint, (chromosome, start) order, (chromosome, start, end) order, and byte identity;
  - in-memory competitors run under `ulimit -v 11 GiB`.
- **Disk speed.** The WSL2 virtual disk writes non-zero data at only 0.27 GB/s (zeros: 1.3 GB/s). Outputs larger than the page cache can absorb are therefore disk-bound for every tool (§3.6).

### 3.2 Correctness
**KaryoSort.** On cfDNA-14M KaryoSort output is byte-identical to the GNU stable reference:
- in memory mode;
- in external mode at every tested budget (128 MB–2 GB);
- at every thread count;
- at every scale up to 112 M lines.

**Other methods matching the reference.** The fallback engine, Polars and the packed-key NumPy variant are byte-identical as well. `verify.py` reports `VERIFIED`, and all 18 tests pass.

**Native ports.** The C and Rust ports pass 32 checks (`native/test_native.sh`). They are byte-identical to the GNU reference and to `karyosort.py` on:
- the edge cases;
- three synthetic distributions, in normal and reversed order;
- multi-member gzip and memory-mapped plain input;
- a single thread;
- cfDNA-14M.

All three implementations are also byte-identical to the reference on all five public datasets, in both orders (§3.4).

**Other tools.**
- `bedtools sort -g` orders by (chromosome, start) only, which is its documented behaviour. On cfDNA-14M it leaves 36,599 adjacent pairs out of end order.
- `sort-bed` produces the same order of (chromosome, start, end) as GNU `sort` in lexicographic order, but breaks ties among identical coordinates differently.
- gsort orders by (chromosome, start, end), but its ties are not stable.
- bedtk and UCSC `bedSort` break ties by start only.
- On the 6.4 GB dbSNP file:
  - **grit 0.1.1** wrote 18,669,969 lines from 14,423,132 input lines: lines were broken into fragments such as `-pop`. On a 1.9 M-line subset of the same file, its output was correct. The corruption starts once the input exceeds 2³² bytes (4 GiB), also on synthetic BED3 data (`bench/grit_4gib_check.sh`), which points to a 32-bit offset overflow. We reported it upstream (grit issue #3, https://github.com/manish59/grit/issues/3).
  - **`sort-bed`** rejected the zero-length insertions (start = end), which BED permits.
  - **bedtools** stopped at the UCSC table's empty fields.
- On the 257.6 M-line ATAC data, **bedtk** crashed with a segmentation fault.

**A `sort` bug.** Ubuntu's default `sort` at the time (uutils 0.8.0) corrupted output when given a percentage buffer size (`bench/uutils_buffer_check.sh`):
- with `-S 1%`, `-S 10%` or `-S 40%`, one line was split in two in every run (3 of 3 on cfDNA-14M, 2 of 2 on ATAC-14M), so the output had one line more than the input;
- absolute sizes (`-S 50M`–`-S 6G`) gave byte-identical output;
- uutils 0.9.0 and 0.10.0 (Ubuntu's `sort` by 2026-12) give correct output at the same settings. The 0.9.0 release notes list a fix for output corruption at chunk boundaries (PR #12471), which is the likely cause.

### 3.3 End-to-end performance in selection order
**Table 1.** cfDNA-14M, 13.84 M lines, 24 threads, median of 3 runs.

| method | wall (s) | peak RSS (GB) | output vs GNU reference |
|---|---:|---:|---|
| decorate–sort–undecorate script (Python decorator → GNU `sort` → `cut`) | 13.69 | 0.20 | valid order, unstable ties |
| GNU `sort` 9.7 tuned (`mawk` decorator, `LC_ALL=C`, `-s`, `--parallel=24`, `-S 4G`) | 8.07 | 2.75 | reference |
| same pipeline, uutils `sort` 0.8.0 | 8.10 | 2.34 | identical |
| `bedtools sort -g` (pre-filtered input) | 15.83 | 5.47 | does not order by end |
| Polars 2.1 (lazy: read, join on rank, stable multi-key sort) | 2.61 | 5.50 | identical |
| packed key κ + NumPy stable `argsort` (single-threaded sort) | 2.93 | 2.08 | identical |
| KaryoSort fallback engine (`mawk` partition + parallel GNU `sort`) | 5.54 | **0.09** | identical |
| **KaryoSort-py** | 1.03 | 1.37 | identical |
| KaryoSort-py, 1 thread | 2.31 | 1.00 | identical |
| KaryoSort-C | 0.58 | 0.83 | identical |
| **KaryoSort-Rust** | **0.57** | 0.83 | identical |
| KaryoSort-py, external mode, 512 MB budget | 1.80 | 0.48 | identical |

![Figure 1](figures/fig1_end_to_end.png)
*Figure 1. End-to-end wall time on cfDNA-14M (Table 1).*

**Findings.**
- KaryoSort-py is 7.8× faster than tuned GNU `sort`, 2.5× faster than Polars and 13× faster than the decorate–sort–undecorate script. The C and Rust ports are 14× faster than GNU `sort`.
- KaryoSort-py uses a quarter of Polars' memory; the native ports use less than a sixth.
- The packed key alone, with a single-threaded library sort, is already 2.8× faster than GNU `sort`. It is the largest single improvement.
- Single-threaded, KaryoSort-py (2.31 s) is still 3.5× faster than 24-thread GNU `sort`.
- KaryoSort-py wall times ranged from 0.91 to 1.35 s across the runs of this study.

### 3.4 Comparison with BED-specific sorters
**Setup.** BEDOPS `sort-bed` supports only lexicographic chromosome order, so here every tool sorts in that order, and KaryoSort is given a lexicographically ordered selection file. Two inputs are used:
- the pre-filtered, uncompressed BED (425 MB). This measures sorting without decompression.
- the gzip files, end to end.

**Table 2.** Lexicographic order, cfDNA-14M, median of 3 runs.

| input | method | wall (s) | peak RSS (GB) | output vs GNU `sort -s` |
|---|---|---:|---:|---|
| plain | BEDOPS `sort-bed` | 7.12 | 0.74 | same interval order, different tie order |
| plain | GNU `sort` 9.7, 24 threads | 5.60 | 2.72 | reference |
| plain | uutils `sort` 0.8.0, 24 threads | 4.55 | 2.09 | identical |
| plain | **KaryoSort** | **0.90** | 1.00 | identical |
| gz | `zcat` + `mawk` filter + `sort-bed` | 7.38 | 0.74 | same interval order, different tie order |
| gz | **KaryoSort** | **0.94** | 1.39 | identical |

**Findings.**
- On uncompressed input, KaryoSort is 7.9× faster than `sort-bed` and 6.2× faster than 24-thread GNU `sort`. End to end from gzip it is 7.9× faster than `sort-bed`.
- Its advantage therefore does not come from parallel decompression alone.

**`bedtk sort`.** `bedtk sort -s` [3] is the closest competitor:
- it is a single-threaded radix sort on the packed key `contig≪32 | start`;
- it supports a custom contig order;
- it neither filters nor breaks ties by end.

We therefore compare in the selection order itself, giving `bedtk` pre-filtered input (commit fa2cc15, 2025-08-24).

**Table 2b.** Selection order, cfDNA-14M, median of 3 runs.

| input | method | wall (s) | peak RSS (GB) | output vs GNU reference |
|---|---|---:|---:|---|
| plain | `bedtk sort -s` | 7.20 | 0.89 | (chromosome, start) order and line set correct; 36,426 adjacent pairs out of end order |
| plain | KaryoSort, 1 thread | 1.68 | 0.99 | identical |
| plain | **KaryoSort**, 24 threads | **0.85** | 1.00 | identical |
| gz | `zcat` + `mawk` filter + `bedtk sort -s` | 8.07 | 0.89 | as above |
| gz | KaryoSort, 1 thread | 2.11 | 1.00 | identical |
| gz | **KaryoSort**, 24 threads | **1.15** | 1.42 | identical |

**Findings.**
- On the same core count, KaryoSort is 3.8–4.3× faster than `bedtk`, so the advantage is per core and not only from parallelism.
- With 24 threads KaryoSort is 8.5× faster on plain input and 7.0× faster end to end.
- Both tools pack the key into an integer, so the difference comes from the rest of the pipeline:
  - fused parsing into a byte buffer instead of per-line record objects;
  - the cache-sized distribution sort;
  - byte-copy output.

**Five public datasets, three KaryoSort implementations, eight other sorters.** Two tasks:
- **Task A:** selection order, end to end from `.gz`. Tools that cannot filter get a `mawk` prefilter in the same pipeline.
- **Task B:** lexicographic order on pre-filtered, uncompressed input.

dbSNP runs give all three KaryoSort implementations the same `--mem 9G` budget, so they run in memory. Elsewhere the default budget applies.

**Table 2c.** Task A, wall time in seconds, median of 3 runs (1 run for ATAC).

| dataset | KaryoSort-C | KaryoSort-Rust | KaryoSort-py | grit | GNU sort | bedtk | gsort | bedtools |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| cCREs (1.06 M) | **0.20** | **0.20** | 0.60 | 0.50 | 0.70 | 0.70 ᵉ | 1.10 ᵗ | 1.40 ᵉ |
| RepeatMasker (5.7 M) | **0.50** | **0.50** | 0.80 | 2.40 | 3.50 | 3.60 ᵉ | 6.21 | 9.11 ᵉ |
| cfDNA-14M (13.8 M) | 0.65 | **0.57** | 1.06 | 4.38 | 8.10 | 7.88 ᵉ | 14.23 ᵗ | 15.73 ᵉ |
| dbSNP (15.2 M, 6.4 GB) ᵈ | 24.96 | 30.45 | **23.35** | failed (memory) | 64.08 | 44.05 ᵉ | 53.26 ᵗ | failed (parse) |
| ATAC (257.6 M, about 10 GB) | declined ˣ | declined ˣ | **109.05** (external, 4.1 GB) | failed (memory) | 311.37 | crashed | 325.93 ᵗ | not run |

**Table 2d.** Task B, wall time in seconds, median of 3 runs.

| dataset | KaryoSort-C | KaryoSort-Rust | KaryoSort-py | grit | GNU sort | sort-bed | bedSort |
|---|---:|---:|---:|---:|---:|---:|---:|
| cCREs | **0.10** | **0.10** | 0.48 | 0.20 | 0.40 | 0.60 | 0.90 ᵉ |
| RepeatMasker | 0.30 | **0.20** | 0.69 | 0.90 | 2.00 | 3.10 | 5.10 ᵉ |
| cfDNA-14M | 0.38 | **0.37** | 1.04 | 2.20 | 5.61 | 7.32 ᵗ | 12.83 ᵉ |
| dbSNP ᵈ | **15.74** | 16.74 | 27.65 | 20.02, corrupt ᶜ | 67.73 | failed ᶻ | 43.85 ᵉ |

Footnotes to Tables 2c and 2d:
- ᵉ Ties are broken by start only, so adjacent lines are out of end order.
- ᵗ The order is correct, but ties are not stable.
- ᶜ grit's output had more lines than its input (§3.2).
- ᶻ `sort-bed` rejected the zero-length intervals.
- ᵈ The run is disk-bound: run-to-run spread was 13–31 s for every fast tool (§3.6).
- ˣ The native ports are in-memory only. ATAC needs about 18.7 GB, so they exit with status 3 and defer to `karyosort.py`.
- Every KaryoSort output is byte-identical to the GNU reference.
- Full table: `bench/results_datasets.md`.

![Figure 2](figures/fig2_datasets.png)
*Figure 2. Task A wall time on four public datasets (Table 2c). Blue/violet/green: KaryoSort in C, Rust and Python; orange: grit; grey: other sorters.*

**Findings.**
1. **A KaryoSort implementation is the fastest correct sorter in every dataset and task.**
2. **Against grit, the strongest competitor:**
   - On RepeatMasker and cfDNA-14M, KaryoSort-C and KaryoSort-Rust are 4.8–7.7× faster in task A and 3.0–5.9× faster in task B.
   - On the 1 M-line cCREs they are 2.0–2.5× faster.
   - The Python implementation is 1.3–4.1× faster than grit on RepeatMasker and cfDNA-14M. It is slower only on the 1 M-line cCREs, where its 0.4 s start-up dominates. On dbSNP, grit failed in task A and produced corrupt output in task B.
3. **Native ports against Python.** On cfDNA-14M the ports are 1.6–1.9× faster from gzip and 2.7–2.8× faster on uncompressed input. On the 1 M-line input, where start-up dominates, they are up to 5× faster.
4. **dbSNP, the largest in-memory input.** All tools are disk-bound here (§3.6). The three KaryoSort implementations fall within each other's run-to-run spread. They remain 1.9–4.3× faster than GNU `sort`, gsort, bedtk and `bedSort`.
5. **ATAC, 257.6 M lines, about 10 GB of text.** Only external-memory tools complete:
   - KaryoSort-py's external mode takes 109 s with a 4.1 GB peak;
   - GNU `sort` takes 311 s and gsort 326 s.
   - grit and the native ports exceed memory or decline, and bedtk crashes.

### 3.5 Scaling with input size
**Table 3.** Synthetic uniform data, 24 threads. Median of 3 runs (2 runs at 112 M; GNU at 112 M is a single run).

| lines | KaryoSort in memory (s) | peak (GB) | GNU `sort` 9.7 tuned (s) | peak (GB) | speed-up |
|---:|---:|---:|---:|---:|---:|
| 14 M | 1.22 | 1.5 | 8.73 | 2.7 | 7.2× |
| 28 M | 1.70 | 2.4 | 20.77 | 3.8 | 12.2× |
| 56 M | 3.24 | 4.1 | 41.80 | 3.9 | 12.9× |
| 112 M | 6.90 | 7.7 | 90.85 | 4.1 | 13.2× |
| 112 M, KaryoSort auto → external (default budget 7 GB) | 11.07 | 2.1 | | | 8.2× |
| 112 M, external, `--mem 2G` | 11.41 | 1.5 | | | 8.0× |
| 112 M, external, `--mem 1G` | 21.22 | 0.94 | | | 4.3× |

**Table 3b.** The same data with all three KaryoSort implementations and grit, under the stricter protocol of §3.1. All KaryoSort implementations use `--mem 9G`. Median of 3 runs; at 112 M both runs are shown.

| lines | KaryoSort-C | KaryoSort-Rust | KaryoSort-py | grit 0.1.1 | GNU sort (Table 3) |
|---:|---:|---:|---:|---:|---:|
| 14 M | 0.92 | 1.12 | 1.21 | 4.90 | 8.73 |
| 28 M | 1.30 | 1.16 | 1.50 | 9.33 | 20.77 |
| 56 M | 2.06 | 2.00 | 2.99 | 18.65 | 41.80 |
| 112 M | 4.29 / 14.67 | 9.65 / 11.87 | 11.16 / 11.52 | aborted (11 GiB) | 90.85 |

![Figure 3](figures/fig3_scaling.png)
*Figure 3. Wall time against input size, log–log axes (Table 3b). At 112 M the bars span the two runs.*

**Findings from Table 3b.**
- **Against grit:** grit scales linearly but is 5.3–9.1× slower than KaryoSort-C, and it aborts at 112 M lines under the 11 GiB limit.
- **At 112 M lines:** the 3.2 GB output is no longer absorbed by the page cache, so every KaryoSort run becomes disk-bound and the spread between runs grows.

**Growth rates.**
- KaryoSort time grows by 1.9× per doubling from 28 M to 56 M lines, and 2.1× from 56 M to 112 M. That is linear growth, as Proposition 2 predicts.
- GNU `sort` grows by 2.0–2.4× per doubling, consistent with Θ(N log N) work plus external merge passes.
- The speed-up over GNU `sort` therefore *increases* with N, reaching 13× at 112 M lines.

**External mode at the largest size.**
- At 112 M lines the line-aware memory estimate (7.7 GB) exceeds the default budget (half of available memory, about 7 GB), so KaryoSort picks external mode automatically: 11.1 s at a 2.1 GB peak.
- Even at a 1 GB budget it remains 4.3× faster than GNU `sort`, which itself peaked at 4.1 GB.
- Every output was byte-identical to GNU `sort`.

### 3.6 Where the time goes
**Table 4.** KaryoSort-py in-process stage times on cfDNA-14M, 24 threads, 3 runs.

| stage | time (s) | share |
|---|---:|---:|
| decompress + parse (overlapped) | 0.48–0.55 | 58–61% |
| bucket + scatter | 0.07–0.11 | 9–11% |
| **sort buckets** | **0.016–0.030** | **2–3%** |
| gather + write | 0.20–0.21 | 22–25% |
| flush | 0.03–0.04 | 3–5% |
| interpreter start-up and imports (before the timer; `karyosort.py --help`) | 0.20–0.25 | — |

**I/O floors**, measured separately:
- interpreter start-up plus parallel decompression of both inputs into memory: 0.28–0.32 s;
- writing 425 MB from memory: 0.08–0.15 s.

KaryoSort-py therefore runs at about 2–3× the I/O floor (1.03 s against 0.36–0.47 s), the C and Rust ports at about 1.2–1.6×, and the sort itself is 2–3% of the runtime.

**When the output exceeds the page cache.** These floors assume a warm page cache that absorbs the 0.42 GB output. Larger outputs reach the disk itself.
- On this machine's WSL2 virtual disk, writing 6 GiB of non-zero data with `fsync` takes 23.7 s (0.27 GB/s). Zeros take 5.0 s, because the virtual disk does not store them.
- On dbSNP (6.1 GB output), KaryoSort-C spends 0.6 s parsing, bucketing and sorting. It spends 0.8 s gathering when writing to `/dev/null`, but 13–31 s when writing to the file.
- Every tool in Tables 2c and 2d is subject to the same floor.
- **Write pattern matters.** An earlier version of the native ports wrote each 8 MB part from its own thread at scattered offsets, and was several times slower once the output exceeded the cache. Hence the sequential, double-buffered writer of §2.9.

![Figure 4](figures/fig4_stages.png)
*Figure 4. Stage breakdown of a KaryoSort run, compared with the I/O floor.*

### 3.7 Ablation: does the bucketing rule matter?
`bench/ablation_prior.py` runs the full pipeline and replaces only the bucket map and the within-bucket sort. All outputs are byte-identical.

**Table 5.** Median of 3 runs. The full table is in `bench/results_ablation.md`.

| dataset | variant | buckets | χ² | max bucket | bucket+sort (s) |
|---|---|---:|---:|---:|---:|
| cfDNA-14M | KaryoSort: count-weighted prior + prior fine level | 3,366 | 0.082 | 32,106 | 0.073 |
| | count-weighted prior + radix | 3,366 | 0.082 | 32,106 | 0.065 |
| | equal buckets per chromosome + prior fine level | 3,360 | 0.357 | 32,106 | 0.072 |
| | MSD radix on (rank, top start bits) + radix | 6,144 | 1.30 | 32,106 | 0.079 |
| uniform | KaryoSort | 3,385 | 0.05 | 8,425 | 0.080 |
| | MSD radix | 6,144 | 1.19 | 9,547 | 0.087 |
| clustered | KaryoSort | 3,382 | 0.11 | 10,342 | 0.085 |
| | MSD radix | 6,144 | 1.28 | 11,765 | 0.095 |
| adversarial | KaryoSort | 3,383 | 9.99 | 45,639 | 0.176 |
| | count-weighted prior + radix | 3,383 | 9.99 | 45,639 | **0.138** |
| | equal + prior | 3,383 | 9.99 | 45,639 | 0.153 |
| | MSD radix | 4,096 | 260.9 | 909,706 | **0.298** |

![Figure 5](figures/fig5_ablation.png)
*Figure 5. Bucket+sort time for each bucketing variant and dataset.*

**Findings.**
1. **No speed difference on realistic data.** On cfDNA-14M, uniform and clustered data every variant finishes bucketing and sorting in 0.065–0.10 s (ATAC-14M: 0.072–0.085 s, Supplementary Table S2). The differences are within run-to-run noise and below 1.5% of the end-to-end time. The prior lowers χ² by up to 20× (Proposition 1), but with about 4,000 records per bucket every bucket fits in cache whatever the χ².
2. **Robustness under skew.** In the adversarial case MSD radix puts 0.9 M records into one bucket (χ² = 261). Count-weighted, range-adapted buckets keep the largest at 46 k and halve the cost. The benefit comes from using the *observed* n_c and M_c; the uniformity assumption itself contributes nothing measurable.
3. **The fine level is unnecessary.** The prior-guided fine level is never better than radix inside buckets.

This is a negative result relative to our initial hypothesis that the prior is the main source of speed. It shows that the speed comes from the packed key and the I/O path.

### 3.8 Sort stage against a whole-array LSD radix sort
§3.7 varies the bucketing rule *inside* KaryoSort. A more basic question is whether bucketing is needed at all. The key is a 64-bit integer, so a textbook least-significant-digit (LSD) radix sort over the whole array would also sort it stably in linear time [18]. `bench/radix_compare.py` compares the two.

**Protocol.**
- Both methods start from the same parsed arrays: the 64-bit keys and line locators from stage 2 (§2.6), with filtered-out lines carrying the sentinel key. Decompression, parsing and output are identical for both and are excluded.
- **KaryoSort:** count-weighted buckets, one stable scatter, then a sort of each bucket (stages 3–4 of §2.6). This is the same code as the "bucket+sort" column of Table 5.
- **LSD radix:** one stable, parallel counting-sort pass per digit, with 8-bit or 11-bit digits, written in Numba like KaryoSort. To favour it, it skips digit positions in which no key varies, and its first pass also drops the filtered-out lines.
- Median of 3 runs, at 24 threads and at 1 thread.
- Every method returned identical sorted locators on every dataset. NumPy's stable `argsort` served as an independent check.

**Table 5b.** Sort-stage time (s), 24 threads, median of 3 runs. Lines sorted = lines kept by the filter. The full output is in `bench/results_radix_compare.md`.

| dataset | lines sorted | KaryoSort | LSD radix, 8-bit digits | LSD radix, 11-bit digits | KaryoSort speed-up vs best LSD |
|---|---:|---:|---:|---:|---:|
| cfDNA-14M | 13.78 M | **0.105** | 0.235 (7 passes) | 0.192 (6 passes) | 1.8× |
| ATAC-14M (S2) | 13.83 M | **0.075** | 0.205 | 0.209 | 2.7× |
| synthetic uniform | 13.86 M | **0.081** | 0.218 | 0.188 | 2.3× |
| synthetic, 4 files | 55.44 M | **0.374** | 0.862 | 0.710 | 1.9× |
| synthetic adversarial (all records in 1 Mb) | 13.86 M | 0.153 | 0.172 (6 passes) | **0.131** (4 passes) | 0.86× |

**Table 5c.** The same comparison with 1 thread.

| dataset | KaryoSort | LSD-8 | LSD-11 | NumPy stable `argsort` (timsort) |
|---|---:|---:|---:|---:|
| cfDNA-14M | **0.276** | 0.557 | 0.447 | 1.438 |
| ATAC-14M | **0.371** | 0.512 | 0.468 | 1.466 |
| synthetic uniform | **0.248** | 0.449 | 0.411 | 1.445 |
| synthetic, 4 files | **1.346** | 1.753 | 2.040 | 7.129 |
| synthetic adversarial | 0.306 | 0.400 | **0.293** | 1.470 |

**Findings.**
1. **KaryoSort's sort stage is about 2× faster on realistic data.** It is 1.8–2.7× faster than the best LSD variant at 24 threads, and 1.3–1.7× faster at 1 thread. Against a single-threaded comparison sort (timsort), KaryoSort is 4–6× faster and LSD radix 3–5× faster.
2. **The difference is memory traffic, not operation count.**
   - Each LSD pass streams the whole 16-byte (key, locator) array, about 220 MB for cfDNA-14M, through main memory and scatters it to 256 or 2,048 destinations. Six or seven passes are needed.
   - KaryoSort scatters the array once into buckets of about 4,000 records (≈64 KB), which fit in L2 cache. All later work stays in cache, so the full array crosses the memory bus about twice instead of 6–7 times.
   - The gap is larger at 24 threads than at 1 thread, because the threads share one memory bus.
3. **Extreme skew is the exception.** When every record lies in one 1 Mb window, most key bits are constant. LSD-11 then needs only 4 passes and is 15% faster (0.131 s against 0.153 s). KaryoSort's buckets become uneven (Table 5), and the radix guard (Lemma 2) keeps it linear.
4. **What drives the gain is structure, not the prior.** KaryoSort's sort stage is a top-down (most-significant-first) distribution sort. Table 5 shows that a plain MSD radix split is as fast as the karyotype prior on realistic data. The advantage over LSD therefore comes from sorting top-down into cache-sized, independent buckets.
5. **End-to-end effect.** The bucket, scatter and sort stages take about 0.10 s, about 10% of the 1.03 s cfDNA-14M run. Replacing them with the best LSD sort would add about 0.09 s, or 8%. This is consistent with §1.3: once the sort is linear, I/O dominates.

Our LSD baseline is a straightforward parallel implementation, not a tuned library. Cache-aware in-place MSD radix sorters such as IPS²Ra [34] and Regions Sort [35] belong to the same top-down family as KaryoSort and would likely narrow the gap.

### 3.9 Divergence and sort cost
**Table 6.** Sort-stage time against the divergence of each dataset from the prior.

| dataset | χ²(P_B‖Q_B) | max bucket / mean | sort stage (s) |
|---|---:|---:|---:|
| uniform | 0.053 | 2.1 | 0.015–0.025 |
| cfDNA-14M | 0.082 | 7.8 | 0.016–0.030 |
| clustered | 0.106 | 2.5 | 0.018–0.023 |
| ATAC-14M | 0.887 | 6.3 | 0.022–0.029 |
| adversarial | 9.991 | 11.1 | 0.075–0.115 |

Sort time stays flat for χ² ≲ 1 and rises about 4× at χ² ≈ 10. This is the trend Theorem 1 predicts, and the rise is capped by Lemma 2.

### 3.10 Threads and memory budget
**Table 7.** KaryoSort-py wall time against thread count, cfDNA-14M, best of 2 runs.

| threads | 1 | 2 | 4 | 8 | 16 | 24 |
|---|---:|---:|---:|---:|---:|---:|
| KaryoSort-py wall (s) | 2.05 | 1.82 | 1.17 | 0.92 | 0.87 | 0.89 |

**Table 8.** External-mode budgets, cfDNA-14M, 2 runs.

| `--mem` | 128 MB | 256 MB | 512 MB | auto (in memory) |
|---|---:|---:|---:|---:|
| peak RSS (GB) | 0.30 | 0.32 | 0.48 | 1.41 |
| wall (s) | 1.4–2.2 | 1.5–2.0 | 1.6–1.9 | 0.91–1.03 |

![Figure 6](figures/fig6_threads.png)
*Figure 6. Thread scaling of KaryoSort-py on cfDNA-14M, compared with 24-thread GNU `sort`.*

**Findings.**
- Single-threaded, KaryoSort-py (2.05 s) is still 3.9× faster than 24-thread GNU `sort`.
- Scaling flattens beyond about 8 threads, because gzip decompression and memory bandwidth dominate (Table 4).
- Peak memory follows the budget down to 0.3 GB, at less than twice the in-memory wall time.

### 3.11 Second platform: x86-64 and Arm64 cloud VMs
To check that the results do not depend on one machine, on WSL2 or on one CPU architecture, `bench/ci_platform.sh` repeats Table 1, cold-cache runs and thread scaling on GitHub-hosted runners (`.github/workflows/benchmark.yml`):
- **Machines:** native Ubuntu 24.04 (not WSL2) on Azure VMs with 4 vCPUs and 15 GB RAM. One is x86-64 (AMD EPYC 9V74); the other is Arm64 (Neoverse-V3).
- **Software:** GNU coreutils 9.4 `sort` is the system `sort`; the KaryoSort ports are built on the runner.
- **Data:** each runner rebuilds cfDNA-14M with `bench/prep_cfdna.sh`. Its subset has the same recipe and size but different fragments (§3.1).
- **Cold cache:** before every cold run, the inputs are dropped from the page cache with `posix_fadvise` (`bench/evict.py`). A full cache flush needs root.

**Table 9.** cfDNA-14M recipe, 4 threads, median of 3 runs (run 51654694241, commit e8843dd). Wall time in seconds.

| method | x86-64, warm | x86-64, cold | Arm64, warm | Arm64, cold |
|---|---:|---:|---:|---:|
| GNU `sort` 9.4, tuned | 18.92 | 19.35 | 13.09 | 13.13 |
| Polars | 7.91 | — | 4.23 | — |
| KaryoSort-py | 1.82 | 1.85 | 1.18 | 1.20 |
| KaryoSort-py, 1 thread | 2.47 | — | 2.36 | — |
| KaryoSort-C | 0.94 | 0.94 | 0.75 | 0.77 |
| KaryoSort-Rust | 0.93 | 0.95 | 0.73 | 0.81 |
| KaryoSort-py, external mode, 512 MB | 2.57 | — | 2.22 | — |

Every KaryoSort output was byte-identical to the GNU reference on both machines. Full output, including thread scaling and per-stage times: `bench/results_ci_platform.md`.

**Findings.**
- **The speed-ups hold on both architectures.** Compared with GNU `sort`:
  - KaryoSort-py is 10.4× faster on x86-64 and 11.1× faster on Arm64;
  - the native ports are 20× and 18× faster;
  - KaryoSort-py is also 4.3× and 3.6× faster than Polars.
- **Arm64 gives identical output.** All three implementations produce the same bytes as on x86-64, so neither the algorithm nor the native code depends on x86.
- **A cold cache costs at most 0.08 s.** The 140 MB of gzip input is read faster than it can be decompressed.
- **This platform exposed a write-path problem in the native ports.** In the first runs they were 1.3–1.5× slower than the Python version.
  - Per-stage times located the cost in writing: 1.2–1.75 s, against 0.34–0.39 s for Python. Writing to `/dev/null`, the native ports were 2× faster than Python.
  - The cause was the early write-back after every window, which ran the write at the VMs' disk speed (flushing 426 MB took 2.5–3.5 s).
  - The ports now start early write-back only for outputs larger than a quarter of available memory (§2.9). They are 1.6–2.0× faster than the Python version here.
  - Before the change, `gather+write` took 1.2–1.75 s; after it, about 0.2 s.
  - On the desktop, outputs are unchanged and timings changed within run-to-run noise. On cfDNA-14M, old against new: C 0.74 against 0.77 s; Rust 0.77 against 0.66 s. All other native results in this paper were measured before the change. dbSNP still uses early write-back, because its output exceeds a quarter of memory.

---

## 4 Discussion

### 4.1 Why KaryoSort is fast
Four decisions account for nearly all of the speed-up. In decreasing order of impact (Tables 1, 4 and 5):
1. **Packed key.** One integer comparison replaces repeated parsing and comparison of text fields. With a single-threaded library sort, this alone gives 3×.
2. **Fused single pass.** Decompression, line splitting, filtering and key construction happen in one parallel pass over a buffer written once. There are no pipes and no intermediate text.
3. **Parallel gzip.** Decompression is the largest remaining cost. BGZF input would scale further.
4. **Byte-copy output.** Original lines are gathered into ring buffers and written while the next window is gathered.

The bucketing rule is the most mathematical part of the design, yet it matters least for speed. Its contribution is robustness on skewed input.

**Structure matters more than the prior.** Among linear-time sorts, the shape of the sort does matter (§3.8):
- A whole-array LSD radix sort makes 6–7 passes, each streaming every record through main memory.
- KaryoSort makes one scatter into cache-sized buckets and finishes each bucket in cache, which makes its sort stage about 2× faster.
- Because the sort stage is about 10% of the run, this appears as about 8% end to end.

**Algorithm, not language.** The C and Rust ports are 1.6–2.8× faster than the Python implementation on cfDNA-14M, mostly by removing start-up and Python-level overhead. That is much less than the gap to grit, which is itself compiled, multithreaded Rust: on 5.7–13.8 M lines the native ports are 3–8× faster, and even the Python implementation is 1.3–4× faster. The pipeline design therefore matters more than the implementation language:
- packed key;
- fused parse;
- stable distribution sort;
- byte-copy output.

C and Rust perform within each other's run-to-run spread.

### 4.2 Relation to prior work, and what is new
**Already known.**
- *Packed integer keys and radix sorting of genomic records:*
  - SAMtools since release 1.9 (2018) [19, 20];
  - bedtk via cgranges [3];
  - fgumi [21].
- *Distribution sorting with a model CDF:*
  - Flashsort [22];
  - LearnedSort and its duplicate-robust redesign [23, 24];
  - AIPS²o [25], parallel learned sorting [30] and PCF Learned Sort [31].
- *Bucket-sort occupancy analysis* [15, 16, 32].
- *Engineered parallel integer and comparison sorting:*
  - IPS⁴o and IPS²Ra [33, 34];
  - Regions Sort [35];
  - DovetailSort [36];
  - vqsort [37].
- *Parallel decompression of ordinary gzip:* rapidgzip [26], pugz [38].
- *External distribution sorting* [27, 28].

**What we add.** Our literature search found no published work that uses chromosome or karyotype structure as a training-free CDF for sorting. Nor did it find a learned or distribution sort applied to BED or BAM data. Our contributions:
1. The selection-rank key, with the length field as tie-breaker. Together with filtering it reduces an arbitrary user order to one integer range, and with a stable sort it reproduces `sort -s` byte for byte.
2. The karyotype prior, with the chain-rule decomposition (Proposition 1). It explains why count weighting removes between-chromosome skew.
3. A stable, merge-free, memory-bounded end-to-end design.
4. A measured account of where time goes once the sort is linear, including a negative ablation.

**Closest tool.** grit [43] is the closest existing tool in design. It is a parallel stable sort on (rank, start, end), written in Rust, using memory-mapped I/O. It does not filter, does not read gzip and, in our runs, failed on the largest inputs.

**What is not new.** The novelty is in the application and the engineering, not in the algorithm. KaryoSort's sort stage is a top-down distribution sort, and its advantage over LSD radix (§3.8) is the known advantage of cache-aware MSD radix sorting [34, 35]. We therefore target a bioinformatics software venue, not an algorithms venue.

### 4.3 Practical lessons
1. **Name the binary.** Since Ubuntu 25.10, `/usr/bin/sort` is uutils. Benchmarks that say "GNU sort" must name the binary and its version.
2. **Verify, don't only time.** The uutils line-splitting failure (§3.2) would have passed a timing-only harness. It also shows that a system tool can change under a benchmark: Ubuntu moved from uutils 0.8.0 to 0.10.0 during this study, so versions must be pinned. Benchmarks should check line counts and content hashes.
3. **Specifications differ between tools.**
   - `bedtools sort -g` does not break ties by end.
   - `sort-bed` breaks ties differently from `sort -s`.
   - `bedtk sort -s` neither filters nor breaks ties by end.
   - Pipelines that compare outputs across tools should not assume byte identity.
4. **Test at scale.** grit's output was correct on a 1.9 M-line subset and corrupt on the full 6.4 GB file (§3.2). Correctness checks belong in the benchmark harness itself, at full size.
5. **Measure the disk with real data.** Writing zeros overstated this machine's write bandwidth fivefold (§3.6).

### 4.4 Limitations
- **Bit budget.** The fast path requires at most 128 selected chromosomes, starts below 2³⁶, lengths below 2²⁰ and lines of at most 16 MiB. Assemblies with thousands of contigs fall back to the slower engine.
- **External mode with a single huge start.** It cannot split a single start position holding more than M/3 bytes.
- **Narrow evaluation.** The main results come from one desktop machine (WSL2) with a slow virtual disk, and the scaling study uses synthetic data. A second platform, 4-vCPU cloud VMs on x86-64 and Arm64 (§3.11), confirms Table 1, the cold-cache behaviour and thread scaling. Bare-metal servers with many cores, and inputs of 10⁹ records, remain to be measured.
- **Native ports:**
  - they are in-memory only, with no external mode;
  - they decode a single large gzip member on one core, where rapidgzip decodes it in parallel.
- **Start-up cost.** The Python implementation pays 0.2–0.25 s for the interpreter, imports and JIT cache load, which dominates on inputs of about 1 M lines.

### 4.5 Future work
- **Native ports.**
  - Add an external mode.
  - Add parallel decoding of single-member gzip (rapidgzip-style) and of BGZF.
  - Add SIMD line scanning.
- **BGZF input and output.** Native support, with optional tabix indexing.
- **Wider keys.** 128-bit or two-word keys for large contig sets and huge duplicate runs.
- **Assay-specific priors.** A learned refinement for strongly non-uniform assays (peaks, targeted panels).

---

## 5 Conclusions
Sorting BED files in a user-defined chromosome order can be done in linear time, close to the speed of the I/O. The ingredients are:
- embedding the order in a 64-bit integer;
- a stable, merge-free distribution sort;
- fusing decompression, parsing and filtering into one parallel pass.

KaryoSort does this in Python with Numba, and its C and Rust ports produce the same bytes. Its output is byte-identical to the POSIX reference, and memory is bounded on request. Against existing tools it is:
- 7.8× faster than tuned GNU `sort` on 13.8 M cfDNA fragments (14× for the native ports) and 13× faster at 112 M lines;
- 7.9× faster than BEDOPS `sort-bed`;
- 7.0–8.5× faster than `bedtk sort`, and 3.8–4.3× faster per core;
- 4.5–7.7× faster than grit, the fastest existing multithreaded sorter (faster native port; 1.3–4.1× for the Python implementation).

Across five public datasets of 1.06–257.6 M lines, a KaryoSort implementation was the fastest correct sorter in every case. The results hold on x86-64 and Arm64 cloud VMs, where the output was byte-identical.

For this task, the I/O path rather than the choice of sorting algorithm determines performance. Within the sort stage, one cache-local scatter is about 2× faster than a whole-array LSD radix sort, but that stage is about 10% of the run.

---

## Availability and requirements
| | |
|---|---|
| Project name | KaryoSort |
| Project home page | https://github.com/apoorv-ncorp/karyosort (release v1.1.0 archived at Zenodo, doi:10.5281/zenodo.25615687 [46]) |
| Operating systems | Linux, macOS and Windows (tested in CI). The benchmarks ran on Ubuntu 26.04 under WSL2 and on Ubuntu 24.04 (x86-64 and Arm64). The C port and the shell engine are Linux only. |
| Programming language | Python ≥ 3.10 (NumPy, Numba, rapidgzip, python-isal); C11 with OpenMP and Rust ≥ 1.75 for the native ports (libdeflate); Bash, `mawk` and GNU coreutils for the fallback engine |
| License | MIT |
| Restrictions for non-academic use | none |
| Installation | One-line installers: `install.sh` (Linux, macOS) and `install.ps1` (Windows); or `pip install git+https://github.com/apoorv-ncorp/karyosort`. Prebuilt `karyosort-rs` binaries are on each release. `native/build.sh` builds the C and Rust ports for benchmarking. |

## Abbreviations
| abbreviation | meaning |
|---|---|
| BED | Browser Extensible Data |
| BGZF | Blocked GNU Zip Format |
| CDF | cumulative distribution function |
| cfDNA | cell-free DNA |
| JIT | just-in-time compilation |
| LSD/MSD | least/most significant digit |
| RSS | resident set size |

## Declarations

### Ethics approval and consent to participate
Not applicable. The study uses only publicly available, de-identified datasets and synthetic data. The cfDNA data were released publicly by their original study [6].

### Consent for publication
Not applicable.

### Availability of data and materials
- **Public datasets.** All benchmark data are public:
  - plasma cfDNA, sample IH02 of Snyder et al. [6] (GEO GSE71378, SRA SRR2130051), as hg38 fragments from FinaleDB [45] (entry EE86275), used as the 13.8 M-fragment subset cfDNA-14M. The subset is rebuilt exactly from the public FinaleDB file with the line index archived at Zenodo [47] (doi:10.5281/zenodo.25615719) and `bench/rebuild_cfdna14m.sh`;
  - ENCODE SCREEN cCREs V3 [39];
  - UCSC hg38 `rmsk` and `snp151Common` [9, 40, 41];
  - 10x Genomics 10k PBMC ATAC v2 fragments, CC BY 4.0 [42], used in full and as the 13.8 M-line subset ATAC-14M.
- **Code and scripts.**
  - Download URLs and the shuffling and subsetting scripts are in the repository (`bench/prep_cfdna.sh`, `bench/prep_ext.sh`, `bench/results_datasets.md`, `bench/results_cfdna14m.md`, `bench/results_public_replica.md`).
  - Synthetic data are regenerated with `bench/gen_synth.py`.
  - All benchmark scripts and raw logs are in `bench/`.
  - The software version described here, v1.1.0, is archived at Zenodo [46] (doi:10.5281/zenodo.25615687; all versions: doi:10.5281/zenodo.25615686).

### Competing interests
The author declares no competing interests.

### Funding
None.

### Authors' contributions
A.S. conceived the study, designed the method, implemented and tested the software, performed the benchmarks, and wrote and approved the manuscript.

### Use of AI tools
The author used Claude (Anthropic; model Claude Opus 5.5, through the Claude Code command-line tool, November–December 2026) as an assistant for:
- writing and refactoring code: the Python implementation, the C and Rust ports, the installers, and the benchmark, test and CI scripts;
- running and diagnosing benchmarks, including the investigation of the uutils `sort`, grit and native write-path problems reported here;
- searching the literature and checking references;
- drafting and editing the manuscript text and figures.

The author made the design decisions, and reviewed and approved all AI-assisted code and text. The software was validated with independent test suites (18 Linux checks for the Python implementation, 32 for the native ports, 13 cross-platform checks in CI on Linux, macOS and Windows). Every benchmark output was also checked byte for byte against an independent GNU `sort -s` reference.

The author takes full responsibility for the content of this article.

### Acknowledgements
Not applicable.

## References
1. Quinlan AR, Hall IM. BEDTools: a flexible suite of utilities for comparing genomic features. *Bioinformatics.* 2010;26(6):841–842. doi:10.1093/bioinformatics/btq033
2. Neph S, Kuehn MS, Reynolds AP, Haugen E, Thurman RE, Johnson AK, et al. BEDOPS: high-performance genomic feature operations. *Bioinformatics.* 2012;28(14):1919–1920. doi:10.1093/bioinformatics/bts277
3. Li H, Rong J. Bedtk: finding interval overlap with implicit interval tree. *Bioinformatics.* 2021;37(9):1315–1316. doi:10.1093/bioinformatics/btaa827
4. Li H. Tabix: fast retrieval of sequence features from generic TAB-delimited files. *Bioinformatics.* 2011;27(5):718–719. doi:10.1093/bioinformatics/btq671
5. Lo YMD, Chan KCA, Sun H, Chen EZ, Jiang P, Lun FMF, et al. Maternal plasma DNA sequencing reveals the genome-wide genetic and mutational profile of the fetus. *Sci Transl Med.* 2010;2(61):61ra91. doi:10.1126/scitranslmed.3001720
6. Snyder MW, Kircher M, Hill AJ, Daza RM, Shendure J. Cell-free DNA comprises an in vivo nucleosome footprint that informs its tissues-of-origin. *Cell.* 2016;164(1–2):57–68. doi:10.1016/j.cell.2015.11.050
7. Lo YMD, Han DSC, Jiang P, Chiu RWK. Epigenetics, fragmentomics, and topology of cell-free DNA in liquid biopsies. *Science.* 2021;372(6538):eaaw3616. doi:10.1126/science.aaw3616
8. Pedersen BS. gsort: sort genomic files according to a genome file. Software. https://github.com/brentp/gsort
9. Kent WJ, Sugnet CW, Furey TS, Roskin KM, Pringle TH, Zahler AM, Haussler D. The human genome browser at UCSC. *Genome Res.* 2002;12(6):996–1006. doi:10.1101/gr.229102
10. Thorvaldsdóttir H, Robinson JT, Mesirov JP. Integrative Genomics Viewer (IGV): high-performance genomics data visualization and exploration. *Brief Bioinform.* 2013;14(2):178–192. doi:10.1093/bib/bbs017
11. Open2C, Abdennur N, Fudenberg G, et al. Bioframe: operations on genomic intervals in Pandas dataframes. *Bioinformatics.* 2024;40(2):btae088. doi:10.1093/bioinformatics/btae088
12. Stovner EB, Sætrom P. PyRanges: efficient comparison of genomic intervals in Python. *Bioinformatics.* 2020;36(3):918–919. doi:10.1093/bioinformatics/btz615
13. Wiewiórka M, Khamutou P, Zbysiński M, Gambin T. polars-bio — fast, scalable, and out-of-core operations on large genomic interval datasets. *Bioinformatics.* 2025;41(12):btaf640. doi:10.1093/bioinformatics/btaf640
14. Lawrence M, Huber W, Pagès H, Aboyoun P, Carlson M, Gentleman R, et al. Software for computing and annotating genomic ranges. *PLoS Comput Biol.* 2013;9(8):e1003118. doi:10.1371/journal.pcbi.1003118
15. Devroye L, Klincsek T. Average time behavior of distributive sorting algorithms. *Computing.* 1981;26(1):1–7. doi:10.1007/BF02243418
16. Devroye L. *Lecture Notes on Bucket Algorithms.* Progress in Computer Science 6. Boston: Birkhäuser; 1986. doi:10.1007/978-1-4899-3531-1
17. Niu J, Denisko D, Hoffman MM. The Browser Extensible Data (BED) format, v1.0. GA4GH / hts-specs; 2022. https://samtools.github.io/hts-specs/BEDv1.pdf
18. Andersson A, Hagerup T, Nilsson S, Raman R. Sorting in linear time? *J Comput Syst Sci.* 1998;57(1):74–93. doi:10.1006/jcss.1998.1580
19. Li H, Handsaker B, Wysoker A, Fennell T, Ruan J, Homer N, et al. The Sequence Alignment/Map format and SAMtools. *Bioinformatics.* 2009;25(16):2078–2079. doi:10.1093/bioinformatics/btp352
20. Danecek P, Bonfield JK, Liddle J, Marshall J, Ohan V, Pollard MO, et al. Twelve years of SAMtools and BCFtools. *GigaScience.* 2021;10(2):giab008. doi:10.1093/gigascience/giab008 (radix sort in `bam_sort.c` since release 1.9, PR #835)
21. Fulcrum Genomics. fgumi. Software. https://github.com/fulcrumgenomics/fgumi
22. Neubert K-D. The Flashsort1 algorithm. *Dr. Dobb's Journal.* 1998;23(2):123–125, 131.
23. Kristo A, Vaidya K, Çetintemel U, Misra S, Kraska T. The case for a learned sorting algorithm. In: *Proc. SIGMOD 2020.* p. 1001–1016. doi:10.1145/3318464.3389752
24. Kristo A, Vaidya K, Kraska T. Defeating duplicates: a re-design of the LearnedSort algorithm. arXiv:2107.03290; 2021.
25. Carvalho I, Lawrence R. LearnedSort as a learning-augmented SampleSort: analysis and parallelization. In: *Proc. SSDBM 2023.* p. 1–9. doi:10.1145/3603719.3603731
26. Knespel M, Brunst H. Rapidgzip: parallel decompression and seeking in gzip files using cache prefetching. In: *Proc. HPDC '23.* p. 295–307. doi:10.1145/3588195.3592992
27. Aggarwal A, Vitter JS. The input/output complexity of sorting and related problems. *Commun ACM.* 1988;31(9):1116–1127. doi:10.1145/48529.48535
28. Vitter JS. Algorithms and data structures for external memory. *Found Trends Theor Comput Sci.* 2008;2(4):305–474. doi:10.1561/0400000014
29. Lam SK, Pitrou A, Seibert S. Numba: a LLVM-based Python JIT compiler. In: *Proc. LLVM-HPC '15.* p. 1–6. doi:10.1145/2833157.2833162
30. Carvalho I. Towards parallel learned sorting. arXiv:2208.06902; 2022.
31. Sato A, Matsui Y. PCF Learned Sort: a learning augmented sort algorithm with O(n log log n) expected complexity. *Trans Mach Learn Res.* 2025. arXiv:2405.07122
32. Akl SG, Meijer H. On the average-case complexity of "bucketing" algorithms. *J Algorithms.* 1982;3(1):9–13. doi:10.1016/0196-6774(82)90003-7
33. Axtmann M, Witt S, Ferizovic D, Sanders P. In-place parallel super scalar samplesort (IPS⁴o). In: *Proc. ESA 2017.* LIPIcs 87:9:1–9:14. doi:10.4230/LIPIcs.ESA.2017.9
34. Axtmann M, Witt S, Ferizovic D, Sanders P. Engineering in-place (shared-memory) sorting algorithms. *ACM Trans Parallel Comput.* 2022;9(1):1–62. doi:10.1145/3505286
35. Obeya O, Kahssay E, Fan E, Shun J. Theoretically-efficient and practical parallel in-place radix sorting. In: *Proc. SPAA 2019.* p. 213–224. doi:10.1145/3323165.3323198
36. Dong X, Dhulipala L, Gu Y, Sun Y. Parallel integer sort: theory and practice. In: *Proc. PPoPP 2024.* p. 301–315. doi:10.1145/3627535.3638483
37. Wassenberg J, Blacher M, Giesen J, Sanders P. Vectorized and performance-portable quicksort. *Softw Pract Exper.* 2022;52(12):2684–2699. doi:10.1002/spe.3142
38. Kerbiriou M, Chikhi R. Parallel decompression of gzip-compressed files and random access to DNA sequences. In: *Proc. IPDPSW 2019.* p. 209–217. doi:10.1109/IPDPSW.2019.00042
39. ENCODE Project Consortium, Moore JE, Purcaro MJ, Pratt HE, Epstein CB, Shoresh N, et al. Expanded encyclopaedias of DNA elements in the human and mouse genomes. *Nature.* 2020;583(7818):699–710. doi:10.1038/s41586-020-2493-4
40. Sherry ST, Ward MH, Kholodov M, Baker J, Phan L, Smigielski EM, Sirotkin K. dbSNP: the NCBI database of genetic variation. *Nucleic Acids Res.* 2001;29(1):308–311. doi:10.1093/nar/29.1.308
41. Smit AFA, Hubley R, Green P. RepeatMasker Open-4.0. 2013–2015. http://www.repeatmasker.org
42. 10x Genomics. 10k Human PBMCs, ATAC v2, Chromium Controller (Cell Ranger ARC/ATAC 2.1.0). Dataset, CC BY 4.0. https://www.10xgenomics.com/datasets
43. Bobbili MK. GRIT: Genomic Range Interval Toolkit, version 0.1.1 (crate `grit-genomics`). Software. https://github.com/manish59/grit
44. Biggers E. libdeflate, version 1.26. Software. https://github.com/ebiggers/libdeflate
45. Zheng H, Zhu MS, Liu Y. FinaleDB: a browser and database of cell-free DNA fragmentation patterns. *Bioinformatics.* 2021;37(16):2502–2503. doi:10.1093/bioinformatics/btaa999
46. Singh A. KaryoSort: linear-time, byte-exact sorting of BED files in a user-defined chromosome order, version 1.1.0. Software. Zenodo; 2026. doi:10.5281/zenodo.25615687
47. Singh A. cfDNA-14M line index: exact reconstruction of the KaryoSort benchmark dataset, version 1.0. Dataset. Zenodo; 2026. doi:10.5281/zenodo.25615719

---

## Supplementary Table S1. Survey of BED and interval sorters
Compiled 2026-11-06 from documentation and source code.

| tool | chromosome order | ties broken by end? stable? | filters to selection? | engine | threads | gzip input | published sort throughput |
|---|---|---|---|---|---|---|---|
| bedtools sort | lexicographic; `-g`/`-faidx` order | no / no (`std::sort` on start) | no: error on missing chromosome | in memory, comparison sort | 1 | yes | 0.47 M lines/s (bedtk paper) |
| BEDOPS sort-bed | lexicographic | yes / deterministic (rest-of-line compare) | no | in memory; `--max-mem` external | 1 | no | 0.88 M lines/s (bedtk paper) |
| bedtk sort | first appearance, or `-s` file order | no / no (MSD radix on ctg≪32\|start) | no (unlisted contigs appended; confirmed) | in memory, radix | 1 | yes (zlib) | 1.86 M lines/s CPU time (paper); 1.47 M lines/s measured here (plain input) |
| gsort | genome-file order | yes / no | no: fatal on unknown chromosome | external merge, gzip temp files | ≈1 | likely | 0.13 M lines/s (VCF) |
| UCSC bedSort | lexicographic | no / no | no | in memory, qsort | 1 | — | — |
| igvtools sort | comparator (likely natural) | no | no | external (htsjdk) | 1 | no | — |
| GNU sort recipe | any (with rank prefix) | with `-k3,3n` / with `-s` | with awk prefilter | external merge | `--parallel` (default ≤ 8) | via pipe | — |
| grit 0.1.1 (Rust) | lexicographic, natural, `-g` order | yes / yes | no (unknowns appended) | in memory, rayon parallel stable sort | all cores | no | none published. Measured here: 3.2 M lines/s on cfDNA-14M from gz (task A), 6.3 M lines/s on plain input (task B); corrupt output on 6.4 GB dbSNP |
| pyranges1 | natural or lexicographic | yes / — | no | in memory (Rust kernel) | — | yes | none published |
| bioframe | arbitrary (`view_df`) | yes / effectively stable | no (unassigned rows last) | pandas | 1 | yes | none published |
| polars-bio / Polars | arbitrary via Enum | yes / with `maintain_order` | with `filter(is_in)` | in memory, parallel | all cores | yes | none published (BED) |
| GenomicRanges / plyranges | seqlevels (arbitrary) | yes / — | `keepSeqlevels(…, "coarse")` | in memory | 1 | yes | none published |
| **KaryoSort (this work: Python, C, Rust)** | **arbitrary selection order** | **yes / yes (byte-identical to `sort -s`)** | **yes, fused** | **in memory (all three) or external (Python), distribution + radix** | **all cores** | **yes (parallel: rapidgzip; per file: libdeflate)** | **cfDNA-14M from gz: 24.3 M lines/s (Rust), 13.1 M lines/s (Python); plain input: 36–37 M lines/s (C/Rust)** |

---

## Supplementary Table S2. Second fragment dataset: ATAC-14M
To check that the conclusions do not depend on one assay, we built a second fragment dataset of the same size from a different assay:
- the first 13,835,737 lines of the shuffled 10x Genomics PBMC ATAC fragments [42], the same line count as cfDNA-14M;
- split alternately into two `gzip -6` files, 621 MB of text in total;
- 13,830,986 lines on the selected chromosomes;
- fragment lengths 1–4,684 bp;
- χ² = 0.887 over 3,376 buckets.

We repeated every experiment of §3.3 and §3.6–§3.10 on it (`bench/results_public_replica.md`).

**S2a. Table 1 on ATAC-14M.** Selection order, 24 threads, median of 3 runs.

| method | wall (s) | peak RSS (GB) | output |
|---|---:|---:|---|
| decorate–sort–undecorate script | 15.84 | 0.20 | unstable ties |
| GNU `sort` 9.7, tuned | 9.12 | 2.95 | reference |
| uutils `sort` 0.8.0, tuned | 9.79 | 2.53 | identical |
| `bedtools sort -g` | 20.22 | 5.93 | ties broken by start only |
| Polars 2.1 | 2.95 | 5.56 | identical |
| packed key + NumPy `argsort` | 2.90 | 2.62 | identical |
| fallback engine | 6.36 | 0.12 | identical |
| KaryoSort-py (24 / 1 threads) | 1.19 / 2.43 | 1.75 / 1.18 | identical |
| **KaryoSort-C** | **0.76** | 1.02 | identical |
| KaryoSort-Rust | 0.79 | 1.02 | identical |
| KaryoSort-py, external mode, 512 MB | 2.14 | 0.46 | identical |

**S2b. All tools, ATAC-14M.**

| task | KaryoSort-C | KaryoSort-Rust | KaryoSort-py | grit | GNU sort | bedtk | gsort | bedtools | sort-bed | bedSort |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A: selection order, from `.gz` | 0.90 | 0.90 | 1.71 | 5.40 | 9.62 | 8.61 ᵉ | 15.82 ᵗ | 21.32 ᵉ | — | — |
| B: lexicographic, uncompressed | 0.50 | 0.41 | 1.00 | 2.10 | 6.21 | — | — | — | 7.81 ᵗ | 13.22 ᵉ |

ᵉ Ties are broken by start only. ᵗ Ties are not stable.

**S2c. Stage times, ablation, threads and memory on ATAC-14M:**
- **Stage times:**
  - decompress + parse: 0.50–0.88 s;
  - bucket + scatter: 0.06–0.07 s;
  - **sort: 0.02–0.03 s**;
  - gather + write: 0.25–0.28 s.
- **I/O floors:** import plus decompression 0.37–0.41 s; writing 621 MB from memory 0.13–0.18 s.
- **Ablation** (bucket + sort time):
  - count-weighted prior: 0.085 s;
  - count-weighted prior + radix: 0.072 s;
  - equal buckets per chromosome: 0.078 s;
  - MSD radix: 0.084 s, with χ² = 3.35 against 0.89.
- **Threads** 1/2/4/8/16/24: 2.32 / 2.43 / 1.72 / 1.18 / 1.10 / 1.12 s.
- **Memory budgets:**
  - 128 MB: 2.8–3.1 s at a 0.39 GB peak;
  - 256 MB: 1.9–2.0 s at 0.37 GB;
  - 512 MB: 2.1–2.4 s at 0.47 GB;
  - auto: 1.1–1.2 s at 1.78 GB.

**Conclusion.** Every conclusion drawn from cfDNA-14M holds on ATAC-14M:
- the ranking of methods;
- KaryoSort's 7.7× speed-up over GNU `sort` (12× for the C port);
- a sort stage under 3% of the runtime;
- no speed benefit from the prior;
- flat thread scaling beyond 8 threads;
- bounded memory.

---

## Reproducibility
| item | command |
|---|---|
| setup | `./setup.sh` |
| cfDNA-14M | `bash bench/prep_cfdna.sh data/cfdna14m` (download, subset, split into `shuf.a/b.bed.gz`) |
| Table 1, Figure 1 | `UUTILS_SORT=path/to/uutils-0.8.0/sort bash bench/benchmark.sh standard_selection.tsv benchout 3 shuf.a.bed.gz shuf.b.bed.gz` |
| Table 2 | `UUTILS_SORT=… bash bench/bench_specialists.sh standard_selection.tsv specout 3 shuf.a.bed.gz shuf.b.bed.gz` |
| uutils `sort -S %` bug (§3.2) | `UUTILS_SORT=… bash bench/uutils_buffer_check.sh standard_selection.tsv uuout 3 shuf.a.bed.gz shuf.b.bed.gz` |
| Supplementary Table S2 | see `bench/results_public_replica.md` (same scripts, ATAC-14M) |
| Table 2b | `BEDTK=path/to/bedtk bash bench/bench_bedtk.sh standard_selection.tsv bedtkout 3 shuf.a.bed.gz shuf.b.bed.gz` |
| native ports | `native/build.sh BUILD`; `native/test_native.sh BUILD/bin standard_selection.tsv shuf.a.bed.gz shuf.b.bed.gz` |
| public datasets | `bash bench/prep_ext.sh DOWNLOADS data/bench` (URLs in `bench/results_datasets.md`) |
| Tables 2c–2d, Figure 2 | `BIG=0 bash bench/bench_ext.sh "<data.gz>" standard_selection.tsv selection.genome out 3` (`KaryoSort_MEM=9G` for dbSNP, `BIG=1` for ATAC) |
| Table 3b, Figure 3 | `bash bench/scaling_native.sh data/scale out` |
| Table 3 | `bash bench/scaling.sh data/scale scaleout`; external rows: `karyosort.py --mem 2G` / `--mem 1G` |
| Table 4, Figure 4 | `python karyosort.py -s X -c standard_selection.tsv --timings --stats shuf.a.bed.gz shuf.b.bed.gz` |
| Table 5, Figure 5 | `python bench/ablation_prior.py standard_selection.tsv ablout 3 <files>` (cfDNA-14M, ATAC-14M and `bench/gen_synth.py` data) |
| Tables 5b–5c | `python bench/radix_compare.py standard_selection.tsv 3 <files>` (cfDNA-14M, ATAC-14M and `bench/gen_synth.py` data) |
| Tables 6–8, Figure 6 | `karyosort.py --stats`; sweeps over `-j` and `--mem` |
| Table 9 (second platform) | GitHub: Actions → benchmark → Run workflow (`.github/workflows/benchmark.yml`); or `bash bench/ci_platform.sh DATADIR OUTDIR` on any Linux machine |
| figures | `python paper/make_figures.py` |
| correctness | `bash tests/run_tests.sh`; `python verify.py …` |

## Pre-submission checklist
- [x] Benchmark `bedtk sort -s` (Table 2b).
- [x] Benchmark `gsort`, grit and UCSC `bedSort` (Tables 2c–2d, 3b).
- [x] C and Rust ports (§2.9).
- [x] Report the grit 0.1.1 large-file corruption upstream: filed 2026-12-24 as https://github.com/manish59/grit/issues/3 (open, labelled `bug`). Re-checked 2026-12-22:
  - The corruption reproduces with crate 0.1.1 and with current `main` (5f59a85), with or without `ulimit -v`. Every run gives the same 18,669,969 lines from 14,423,132.
  - It starts exactly when the input exceeds 2³² bytes. dbSNP prefixes of 4.20 and 4.29 GB sort correctly; 4.30 GB gives 1,731 broken lines and 4.40 GB gives 35,078. Synthetic BED3 data behave the same: 4.2 GB is correct, and 4.4 GB gives 5.9 M broken lines. This points to a 32-bit offset overflow.
  - The repository has no issue about it.
  - Reproducer, no downloads needed: `bench/grit_4gib_check.sh`.
- [x] Run on native Linux and a second CPU, including cold-cache runs. Done on GitHub-hosted 4-vCPU VMs, x86-64 (EPYC 9V74) and Arm64 (Neoverse-V3), in §3.11 / Table 9. The cold-cache runs drop the inputs with `posix_fadvise`, not a root cache flush. Bare-metal many-core runs are still open, and are listed in §4.4.
- [x] Deposit the cfDNA-14M line index on Zenodo: doi:10.5281/zenodo.25615719 (CC0). The rebuild was verified end to end from the files downloaded from Zenodo: the content matches the paper's files.
- [ ] Optional: make `bench/prep_cfdna.sh` independent of the platform, e.g. sampling by a hash of the line number instead of mawk's `rand()`.
- [x] Add real non-cfDNA inputs (cCREs, RepeatMasker, dbSNP, 10x ATAC fragments at 2.6 × 10⁸ records).
- [x] Replace the course cfDNA data with public cfDNA (cfDNA-14M, v6) and re-measure every result that used them.
- [ ] Add a 10⁹-record input and long-read alignments. A 10⁹-record input needs about 30 GB of text, about twice the 15 GB of memory visible to WSL2, so it must run in external mode (with enough free disk for spill files) or on a larger machine.
- [x] Check the uutils changelog for the `sort -S <percent>` fix (correct in 0.10.0). Checked 2026-12-22: the 0.9.0 and 0.10.0 release notes record no fix for percentage buffer sizes, and no issue or PR describes this bug. The closest entry is PR #12471, merged into 0.9.0, "sort: fix incorrect sort ordering/output corruption with long line inputs". It fixed a wrong chunk-boundary offset in `chunks.rs` that split long lines, but its reproducer uses long lines and `-m`, not `-S %`. Issue #15638, split lines over 16 KiB in external sort, is a different trigger.
- [x] Decide whether to report the `-S <percent>` bug to uutils. Re-run 2026-12-22 with `bench/uutils_buffer_check.sh` on cfDNA-14M, 2 runs per setting: 0.8.0 still splits one line (13,780,383 lines instead of 13,780,382) at `-S 1%`, `10%` and `40%`, while 0.9.0 and 0.10.0 are byte-identical to GNU at every setting. The bug was fixed in 0.9.0, probably by #12471, so no report is needed; §3.2 now says it was fixed in 0.9.0.
- [x] Verify reference 18 (DOI). Crossref, 2026-12-22: 10.1006/jcss.1998.1580 gives Andersson, Hagerup, Nilsson, Raman, *J Comput Syst Sci* 57(1):74–93, 1998, which matches. Refs 11 (Bioframe, 40(2):btae088), 13 (polars-bio, 41(12):btaf640) and 24 (Kristo, Vaidya, Kraska) also match.
- [x] Ref 34 (Axtmann et al. 2022, doi:10.1145/3505286). Crossref and Semantic Scholar, 2026-12-24: the authors, title and *ACM Trans Parallel Comput* 9(1), pages 1–62, published 2022 all match. Neither source gives an article number, so the citation now uses the page range in place of "Article 2".
- [x] Resolve reference 43's author: Manish Kumar Bobbili (GitHub profile and `Cargo.toml` of manish59/grit). The crate is `grit-genomics` 0.1.1; the repository has no tagged releases.
- [x] Final name: KaryoSort. It replaced GLDS, which collides with NASA GeneLab accession IDs (the old checklist line had the two names swapped).
- [x] Public repository: https://github.com/apoorv-ncorp/karyosort (`git remote`, release bundle).
- [x] Licence: MIT. The root `LICENSE` now has the MIT text (2026-12-25). It was Apache-2.0, added by GitHub's initial commit, while `pyproject.toml`, `CITATION.cff`, `native/rust/Cargo.toml`, the manuscript and the release bundle all declared MIT.
- [x] Replace `OWNER` with `apoorv-ncorp` in the root `pyproject.toml`, `CITATION.cff` and `CONTRIBUTING.md`, the application note and the bioRxiv form (2026-12-24).
- [x] Archive the release on Zenodo: v1.1.0 (tag on commit d2936cf), doi:10.5281/zenodo.25615687; concept DOI (all versions) doi:10.5281/zenodo.25615686. The release workflow attached the native binaries, wheel, installers and SHA256SUMS. The one-line installer was tested against the release.
- [ ] Review the *Use of AI tools* statement (updated 2026-12-25 to cover November–December 2026) and the *Acknowledgements* ("Not applicable."); change either if it does not match what happened.
