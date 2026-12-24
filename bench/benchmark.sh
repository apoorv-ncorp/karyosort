#!/usr/bin/env bash
# Benchmark all engines on one dataset; writes a markdown table.
# Usage: bench/benchmark.sh SELECTION OUTDIR REPEATS FILE...
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
SEL="$1"; OUT="$2"; REP="$3"; shift 3; IN=("$@")
mkdir -p "$OUT"
"$PY" "$HERE/karyosort.py" -s warm -c "$SEL" --output "$OUT/warm.bed" "${IN[@]}" >/dev/null   # JIT cache warm-up
bash "$HERE/bench/reference_sort.sh" "$SEL" "$OUT/ref.bed" "${IN[@]}"
declare -A CMD=(
  [2_gnu_tuned]="bash $HERE/bench/reference_sort.sh $SEL $OUT/gnu.bed ${IN[*]}"
  [2b_uutils_tuned]="SORT=${UUTILS_SORT:-/usr/bin/sort} bash $HERE/bench/reference_sort.sh $SEL $OUT/uutils.bed ${IN[*]}"
  [3_bash_bucket]="bash $HERE/quick_bed_sort.sh -e bash -s bash -c $SEL -n x -o $OUT ${IN[*]}"
  [4_polars]="$PY $HERE/bench/polars_sort.py $SEL $OUT/polars.bed ${IN[*]}"
  [5_numpy_argsort]="$PY $HERE/bench/numpy_argsort.py $SEL $OUT/argsort.bed ${IN[*]}"
  [6_KaryoSort]="$PY $HERE/karyosort.py -s ks -c $SEL -n x -o $OUT ${IN[*]}"
  [7_KaryoSort_external_512M]="$PY $HERE/karyosort.py -s glext -c $SEL -n x -o $OUT --mode external --mem 512M ${IN[*]}"
  [6b_KaryoSort_1thread]="$PY $HERE/karyosort.py -j 1 -s glds1 -c $SEL -n x -o $OUT ${IN[*]}"
)
declare -A FILE=([1_pdf_baseline]=pdf.bed [2_gnu_tuned]=gnu.bed [2b_uutils_tuned]=uutils.bed [3_bash_bucket]=bash.x.sorted.bed
                 [4_polars]=polars.bed [5_numpy_argsort]=argsort.bed [6_KaryoSort]=ks.x.sorted.bed
                 [7_KaryoSort_external_512M]=glext.x.sorted.bed [6b_KaryoSort_1thread]=glds1.x.sorted.bed)
# decorate-sort-undecorate baseline of the paper (not distributed with this repository): runs only if present
[[ -f "$HERE/bench/pdf_baseline.sh" ]] && CMD[1_pdf_baseline]="bash $HERE/bench/pdf_baseline.sh $SEL $OUT/pdf.bed ${IN[*]}"
# the uutils row only makes sense where that `sort` is uutils (not on systems whose /usr/bin/sort is GNU)
"${UUTILS_SORT:-/usr/bin/sort}" --version 2>/dev/null | grep -q uutils || unset 'CMD[2b_uutils_tuned]'
NATIVE="${NATIVE:-$HERE/native/build/bin}"
[[ -x "$NATIVE/karyosort-c" ]] && { CMD[6c_KaryoSort-C]="$NATIVE/karyosort-c -c $SEL --output $OUT/gldsc.bed ${IN[*]}"; FILE[6c_KaryoSort-C]=gldsc.bed; }
[[ -x "$NATIVE/karyosort-rs" ]] && { CMD[6d_KaryoSort-Rust]="$NATIVE/karyosort-rs -c $SEL --output $OUT/gldsrs.bed ${IN[*]}"; FILE[6d_KaryoSort-Rust]=gldsrs.bed; }
if command -v bedtools >/dev/null; then
  awk '{sub(/\r$/,""); if ($1 != "") print $1"\t999999999"}' "$SEL" > "$OUT/sel.genome"
  # bedtools -g requires every chromosome to be in the genome file, so filter first (mawk)
  CMD[8_bedtools_sort_g]="zcat -f ${IN[*]} | mawk -F'\t' 'NR==FNR{s[\$1];next} (\$1 in s)' $OUT/sel.genome - | bedtools sort -g $OUT/sel.genome -i stdin > $OUT/bedtools.bed"
  FILE[8_bedtools_sort_g]=bedtools.bed

fi
printf '| method | wall time (s), %s runs | median (s) | peak RSS (MB) | output == GNU stable reference |\n|---|---|---|---|---|\n' "$REP"
for k in $(printf '%s\n' "${!CMD[@]}" | sort); do
  ts=(); rss=0
  for ((i = 0; i < REP; i++)); do
    rm -f "$OUT/${FILE[$k]}"; sync; /usr/bin/time -o "$OUT/.time" -f "%e %M" bash -c "${CMD[$k]}" >/dev/null 2>"$OUT/.err" || { echo "FAILED: $k" >&2; cat "$OUT/.err" >&2; }
    line=$(tail -1 "$OUT/.time")
    ts+=("${line% *}"); r="${line#* }"; (( r > rss )) && rss=$r
  done
  med=$(printf '%s\n' "${ts[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  if cmp -s "$OUT/${FILE[$k]}" "$OUT/ref.bed"; then same="byte-identical"; else same="differs (tie order / format)"; fi
  printf '| %s | %s | **%s** | %d | %s |\n' "${k#*_}" "${ts[*]}" "$med" $((rss / 1024)) "$same"
done
