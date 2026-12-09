# Scaling study (bench/scaling.sh; synthetic uniform cfDNA-like data, 8 x 14 M lines; 24 threads; 2026-11-06)

Columns: wall seconds per run (peak RSS MB). GNU = mawk decorator + GNU sort 9.7 -s --parallel=24 -S 4G.
The KaryoSort 112 M memory-mode row predates the line-aware memory estimate; KaryoSort-auto rows use the current estimate.

| N files | lines in | method | runs: wall s (peak RSS MB) | mode | identical to GNU |
|---|---:|---|---|---|---|
| 1 | 14000000 | KaryoSort | 2.38 (1530) 1.15 (1571) 1.22 (1527) | memory | yes |
| 1 | 14000000 | GNU | 9.02 (2738) 8.73 (2738) 8.57 (2738) | - | - |
| 2 | 28000000 | KaryoSort | 1.70 (2445) 1.54 (2362) 1.87 (2443) | memory | yes |
| 2 | 28000000 | GNU | 19.69 (3803) 20.77 (3802) 21.08 (3803) | - | - |
| 4 | 56000000 | KaryoSort | 3.13 (4086) 3.24 (4140) 3.49 (4128) | memory | yes |
| 4 | 56000000 | GNU | 42.18 (3879) 41.76 (3880) 41.80 (3880) | - | - |
| 8 | 112000000 | KaryoSort | 7.67 (7692) 6.13 (7682) | memory | yes |
| 8 | 112000000 | GNU | 90.85 (4096) | - | - |
| 8 | 112000000 | KaryoSort-auto | 11.07 (2084) | external | yes |
| 8 | 112000000 | KaryoSort-mem2G | 11.41 (1520) | external | yes |
| 8 | 112000000 | KaryoSort-mem1G | 21.22 (941) | external | yes |
