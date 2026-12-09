# Future options

> **Update (2026-11-06):** item 1 is now partly done. `native/` contains in-memory C and Rust ports with byte-identical output (see the README). Not done yet: parallel decoding of a *single* gzip member (rapidgzip-style or BGZF), SIMD parsing, an external mode for the native ports, and an in-place sort kernel.

The original plan follows.

## Where the time goes now
Measured on the project data with 24 threads. Total 1.3 s wall, of which:

| stage | time |
|---|---:|
| Python + Numba import | 0.2 s |
| decompress + parse | 0.5 s |
| bucket + sort | 0.1 s |
| gather + write | 0.35 s |

The sort itself is already negligible, so further gains come from I/O, start-up and memory traffic.

## 1. Rust or C core (expected about 2–4× end-to-end)
- **Single static binary.** Removes the 0.2 s interpreter and JIT start-up and the Numba dependency.
- **Decompression:**
  - Use libdeflate per block when the input is BGZF (`bgzip`). Blocks are independent, so this scales linearly with cores.
  - For plain gzip, link rapidgzip's C++ library directly instead of going through the Python wrapper.
- **SIMD parsing:** find `\t`/`\n` with AVX2 `movemask`, and parse integers with SWAR (8 digits per multiply-shift, as in simdjson). Parsing would cost about 0.1 cycle per byte.
- **Sort kernel:** keep the karyotype-prior buckets, but use IPS²Ra-style in-place block permutation to avoid the second key array (−16 B per line of RAM).
- **Output:** `io_uring` or `vmsplice`/`splice` straight from the gather buffers. Alternatively `O_DIRECT` with aligned parts, which bypasses the page cache for very large outputs.

## 2. Single-pass prior-allocated scatter
Use the karyotype prior to pre-size every bucket before parsing: expected count plus a Poisson-tail slack of z·√λ. Each record is then scattered directly while it is parsed, with an overflow area for the rare spills.
- **Gain:** removes the separate histogram pass and one pass over the key arrays.
- **Cost:** ties are no longer stable across threads, unless the thread id is appended to the key.

## 3. Learned refinement of the prior
Fit a tiny piecewise-linear CDF per chromosome (about 64 knots) on a 0.1% sample. This lowers χ² on non-uniform assays such as ChIP-seq and ATAC-seq peaks, and capture panels, where the uniform-coverage prior is weak. Even so, the worst case stays linear because of the radix guard.

## 4. GPU path
For N ≥ 10⁹ fragments, sort the 64-bit keys with CuPy/cuDF radix (or CUB `DeviceRadixSort`) and gather the lines on the host. Host↔device PCIe transfer bounds the gain, so this only pays off for very large N.

## 5. Output side
- Optionally emit a BGZF-compressed and tabix-indexed file, using a multi-threaded `bgzip` writer.
- Emit `<selection>.genome` in selection order, so the output can go straight into `bedtools intersect -sorted -g`.
- Store per-chromosome byte offsets in a sidecar index, so later tools can seek by chromosome in O(1).

## 6. Engineering
- Ship AOT-compiled Numba kernels (or a Cython build) to remove the first-run JIT cost (about 5 s).
- In external mode, overlap the partition pass with sorting of already-complete spill files. This is useful when the input is already grouped by chromosome.
