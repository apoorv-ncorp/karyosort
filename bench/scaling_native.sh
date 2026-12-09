#!/usr/bin/env bash
# Scaling study: KaryoSort-py, KaryoSort-C, KaryoSort-Rust and grit (selection order, end to end from .gz) for
# N = 14, 28, 56, 112 M lines of synthetic uniform cfDNA-like data (bench/gen_synth.py, 8 x 14 M).
# All KaryoSort variants get the same --mem budget (KS_MEM, default 9G) so that all run in memory.
# Each run starts with the output deleted + sync; outputs are evicted from the page cache afterwards.
# Usage: bench/scaling_native.sh DATADIR OUTDIR
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
NATIVE="${NATIVE:-$HOME/qbs/native/build/bin}"
GRIT="${GRIT:-$(command -v grit || echo "$HOME/.cargo/bin/grit")}"
LIMIT_KB="${LIMIT_KB:-11534336}"; MEM="${KS_MEM:-9G}"
DATA="$1"; OUT="$2"; mkdir -p "$OUT"
SEL="$DATA/standard_selection.tsv"
awk 'BEGIN{OFS="\t"} {print $1, 300000000}' "$SEL" > "$OUT/genome.txt"
FILT="mawk -F'\t' 'NR==FNR{s[\$1];next} (\$1 in s)' $SEL -"
files=("$DATA"/shuf.?.bed.gz)
printf '| lines | method | runs: wall s (peak RSS MB) | median (s) | status |\n|---:|---|---|---:|---|\n'
for k in 1 2 4 8; do
  IN="${files[*]:0:$k}"; nl=$((k * 14000000)); reps=3; [[ $k -ge 8 ]] && reps=2
  declare -A CMD=(
    [1_KaryoSort-py]="$PY $HERE/karyosort.py -s s -c $SEL --mem $MEM --output $OUT/o.bed $IN"
    [2_KaryoSort-C]="$NATIVE/karyosort-c -c $SEL --mem $MEM --output $OUT/o.bed $IN"
    [3_KaryoSort-Rust]="$NATIVE/karyosort-rs -c $SEL --mem $MEM --output $OUT/o.bed $IN"
    [4_grit]="ulimit -v $LIMIT_KB; zcat $IN | $FILT | $GRIT sort -i - -g $OUT/genome.txt > $OUT/o.bed"
  )
  for m in $(printf '%s\n' "${!CMD[@]}" | sort); do
    res=""; ts=(); status=ok
    for ((r=0; r<reps; r++)); do
      rm -f "$OUT/o.bed"; sync
      if ! /usr/bin/time -f "%e %M" -o "$OUT/.t" bash -c "${CMD[$m]}" >/dev/null 2>"$OUT/.err"; then
        status="FAILED: $(tail -1 "$OUT/.err" | cut -c1-70)"; break
      fi
      read -r t mm < <(tail -1 "$OUT/.t"); ts+=("$t"); res+="$t ($((mm/1024))) "
    done
    med=$( ((${#ts[@]})) && printf '%s\n' "${ts[@]}" | sort -g | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}' || echo "-")
    printf '| %d | %s | %s| %s | %s |\n' "$nl" "${m#*_}" "$res" "$med" "$status"
    rm -f "$OUT/o.bed"
  done
  unset CMD
  "$PY" "$HERE/bench/evict.py" $IN 2>/dev/null
done
