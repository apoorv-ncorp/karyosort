#!/usr/bin/env bash
# Scaling study: KaryoSort (auto mode) vs tuned GNU sort for N = 14M, 28M, 56M, 112M lines.
# Usage: bench/scaling.sh DATADIR OUTDIR     (generates 8 x 14M-line uniform synthetic runs if absent)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
DATA="$1"; OUT="$2"; mkdir -p "$OUT"
[[ -f "$DATA/shuf.h.bed.gz" ]] || "$PY" "$HERE/bench/gen_synth.py" "$DATA" --mode uniform --files 8 --lines-per-file 14000000 --seed 7
SEL="$DATA/standard_selection.tsv"
files=("$DATA"/shuf.?.bed.gz)
printf '| N files | lines in | method | runs: wall s (peak RSS MB) | mode | identical to GNU |\n|---|---:|---|---|---|---|\n'
for k in 1 2 4 8; do
  IN=("${files[@]:0:$k}")
  nl=$((k * 14000000))
  reps=3; [[ $k -ge 8 ]] && reps=2
  bash "$HERE/bench/reference_sort.sh" "$SEL" "$OUT/gnu.bed" "${IN[@]}" >/dev/null 2>&1   # reference + cache warm
  for m in KaryoSort GNU; do
    res=""; mode=""
    for ((r=0; r<reps; r++)); do
      if [[ $m == KaryoSort ]]; then
        /usr/bin/time -f "%e %M" -o "$OUT/.t" "$PY" "$HERE/karyosort.py" -s s -c "$SEL" --output "$OUT/ks.bed" --timings "${IN[@]}" 2>"$OUT/.err" >/dev/null
        mode=$(grep -o 'mode: [a-z]*' "$OUT/.err" | cut -d' ' -f2)
      else
        [[ $k -ge 8 && $r -ge 1 ]] && break
        /usr/bin/time -f "%e %M" -o "$OUT/.t" bash "$HERE/bench/reference_sort.sh" "$SEL" "$OUT/gnu.bed" "${IN[@]}" 2>/dev/null >/dev/null
        mode="-"
      fi
      read -r t mm < <(tail -1 "$OUT/.t"); res+="$t ($((mm/1024))) "
    done
    same="-"; [[ $m == KaryoSort ]] && { cmp -s "$OUT/ks.bed" "$OUT/gnu.bed" && same=yes || same=NO; }
    printf '| %d | %d | %s | %s| %s | %s |\n' "$k" "$nl" "$m" "$res" "$mode" "$same"
  done
done
rm -f "$OUT/ks.bed" "$OUT/gnu.bed"
