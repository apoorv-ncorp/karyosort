# Ablation: bucketing rule (bench/ablation_prior.py, median of 3, 24 threads, all outputs byte-identical)

| dataset | variant | buckets | chi2 | max bucket | bucket+scatter (s) | sort (s) | bucket+sort (s) |
|---|---|---:|---:|---:|---:|---:|---:|
| uniform | ks | 3385 | 0.053 | 8425 | 0.065 | 0.015 | 0.080 |
| uniform | kary+radix | 3385 | 0.053 | 8425 | 0.058 | 0.015 | 0.073 |
| uniform | equal+prior | 3360 | 0.263 | 16105 | 0.057 | 0.016 | 0.073 |
| uniform | msd-radix | 6144 | 1.193 | 9547 | 0.065 | 0.022 | 0.087 |
| clustered | ks | 3382 | 0.106 | 10342 | 0.066 | 0.018 | 0.085 |
| clustered | kary+radix | 3382 | 0.106 | 10342 | 0.051 | 0.016 | 0.067 |
| clustered | equal+prior | 3360 | 0.302 | 15299 | 0.048 | 0.022 | 0.071 |
| clustered | msd-radix | 6144 | 1.277 | 11765 | 0.074 | 0.021 | 0.095 |
| adversarial | ks | 3383 | 9.991 | 45639 | 0.060 | 0.115 | 0.176 |
| adversarial | kary+radix | 3383 | 9.991 | 45639 | 0.064 | 0.075 | 0.138 |
| adversarial | equal+prior | 3383 | 9.991 | 45639 | 0.053 | 0.100 | 0.153 |
| adversarial | msd-radix | 4096 | 260.872 | 909706 | 0.068 | 0.230 | 0.298 |

Conclusion:
- On uniform and clustered data (and on the public cfDNA-14M and ATAC-14M data, `results_cfdna14m.md`, `results_public_replica.md`), every bucketing rule takes 0.07–0.10 s, and the differences are within noise.
- Count-weighted buckets matter only under heavy skew: on adversarial data they are 1.7–2.2× faster than MSD radix.
- The end-to-end speed comes from the packed key and the I/O pipeline, not from the bucketing rule.
