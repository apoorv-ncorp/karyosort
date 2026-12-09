# KaryoSort vs pure LSD radix sort (sort stage only)
Run: 2026-11-12 (`bench/radix_compare.py`).

**Method.**
- Both methods start from the same parsed arrays: 64-bit order-embedding keys plus line locators, with filtered-out lines carrying the sentinel key. The I/O stages are identical for both and are excluded.
- **LSD radix:** stable and parallel. It processes only the key bits that vary, and its first pass also drops the filtered-out lines.
- **Measurement:** median of 3 runs on 24 threads (Intel Core Ultra 9 275HX, WSL2).
- **Correctness:** all methods returned identical sorted locators on every dataset.

## Sort-stage time (s), 24 threads
| dataset | lines sorted | KaryoSort | LSD radix, 8-bit digits | LSD radix, 11-bit digits | KaryoSort speed-up vs best LSD |
|---|---:|---:|---:|---:|---:|
| cfDNA-14M (public, 2026-12-04) | 13.78 M | **0.105** | 0.235 | 0.192 | 1.8× |
| ATAC-14M (public) | 13.83 M | **0.075** | 0.205 | 0.209 | 2.7× |
| synthetic uniform | 13.86 M | **0.081** | 0.218 | 0.188 | 2.3× |
| synthetic, 4 files | 55.44 M | **0.374** | 0.862 | 0.710 | 1.9× |
| synthetic adversarial (all reads in 1 Mb) | 13.86 M | 0.153 | 0.172 (6 passes) | **0.131** (4 passes) | 0.86× (LSD faster) |

## Sort-stage time (s), 1 thread
| dataset | KaryoSort | LSD-8 | LSD-11 | NumPy stable argsort (timsort) |
|---|---:|---:|---:|---:|
| cfDNA-14M (public, 2026-12-04) | **0.276** | 0.557 | 0.447 | 1.438 |
| ATAC-14M (public) | **0.371** | 0.512 | 0.468 | 1.466 |
| synthetic uniform | **0.248** | 0.449 | 0.411 | 1.445 |
| synthetic, 56 M | **1.346** | 1.753 | 2.040 | 7.129 |
| synthetic adversarial | 0.306 | 0.400 | **0.293** | 1.470 |

## Why
**LSD radix: full passes over all records.** It makes 6–7 passes over the whole 16-byte (key, locator) array. Each pass streams the entire array through memory and scatters it into 256 or 2,048 destinations.

**KaryoSort: one scatter, then cache-local sorting.**
- It makes a single scatter into cache-sized buckets of about 4,000 records.
- Every further step happens inside the L2 cache.
- So it reads and writes the full array about twice instead of 6–7 times.

**The one exception: extreme skew.**
- When every key falls inside one 1 Mb window, most key bits are constant.
- LSD then needs only 4 passes and becomes about 15% faster.
- KaryoSort still stays linear in this case, because its radix guard handles the overloaded buckets.

**Effect on the whole run.** End to end, the bucket + scatter + sort stages take 0.075 s, about 6% of KaryoSort's 1.19 s run on ATAC-14M. Replacing them with the best LSD radix sort would add about 0.13 s, about 11%.
