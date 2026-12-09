#!/usr/bin/env bash
# KaryoSort vs specialised BED sorters, in an order every tool supports: lexicographic chromosome
# order (LC_ALL=C), then start, then end.  Two settings:
#   plain : pre-filtered, uncompressed BED (pure sort cost, no gzip)
#   gz    : end to end from the .bed.gz runs (decompress + filter + sort)
# Usage: bench/bench_specialists.sh SELECTION OUTDIR REPEATS FILE.bed.gz...
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
SEL="$1"; OUT="$2"; REP="$3"; shift 3; IN=("$@")
NT=$(nproc)
GNUSORT="$(command -v gnusort || echo sort)"   # Ubuntu >= 25.10: /usr/bin/sort is the Rust uutils sort
mkdir -p "$OUT"
tr -d '\r' < "$SEL" | grep -v '^#' | awk 'NF && !s[$1]++{print $1}' | LC_ALL=C "$GNUSORT" > "$OUT/lex_selection.tsv"
zcat -f "${IN[@]}" | mawk -F'\t' 'NR==FNR{s[$1];next} ($1 in s)' "$OUT/lex_selection.tsv" - > "$OUT/filtered.bed"
"$PY" "$HERE/karyosort.py" -s warm -c "$OUT/lex_selection.tsv" --output "$OUT/warm.bed" "$OUT/filtered.bed" >/dev/null
SORTKEYS="-t \"\$(printf '\\t')\" -k1,1 -k2,2n -k3,3n -s --parallel=$NT -S 4G"
declare -A CMD=(
  [plain_1_sort-bed]="sort-bed $OUT/filtered.bed > $OUT/sortbed.bed"
  [plain_2_gnu_sort]="LC_ALL=C $GNUSORT $SORTKEYS $OUT/filtered.bed > $OUT/gnu.bed"
  [plain_3_uutils_sort]="LC_ALL=C ${UUTILS_SORT:-/usr/bin/sort} $SORTKEYS $OUT/filtered.bed > $OUT/uutils.bed"
  [plain_4_KaryoSort]="$PY $HERE/karyosort.py -s plain -c $OUT/lex_selection.tsv --output $OUT/ks_plain.bed $OUT/filtered.bed"
  [gz_1_zcat_sort-bed]="zcat -f ${IN[*]} | mawk -F'\t' 'NR==FNR{s[\$1];next} (\$1 in s)' $OUT/lex_selection.tsv - | sort-bed - > $OUT/sortbed_gz.bed"
  [gz_2_KaryoSort]="$PY $HERE/karyosort.py -s gz -c $OUT/lex_selection.tsv --output $OUT/ks_gz.bed ${IN[*]}"
)
printf '| setting / method | wall time (s), %s runs | median (s) | peak RSS (MB) |\n|---|---|---|---|\n' "$REP"
for k in $(printf '%s\n' "${!CMD[@]}" | LC_ALL=C "$GNUSORT"); do
  ts=(); rs=()
  for ((r=0; r<REP; r++)); do
    /usr/bin/time -f "%e %M" -o "$OUT/.time" bash -c "${CMD[$k]}" >/dev/null 2>"$OUT/.err" || { echo "FAILED $k"; cat "$OUT/.err"; }
    read -r t m < <(tail -1 "$OUT/.time"); ts+=("$t"); rs+=("$m")
  done
  med=$(printf '%s\n' "${ts[@]}" | "$GNUSORT" -g | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  mx=$(printf '%s\n' "${rs[@]}" | "$GNUSORT" -g | tail -1)
  printf '| %s | %s | **%s** | %d |\n' "$k" "${ts[*]}" "$med" $((mx/1024))
done
echo
echo "correctness vs GNU sort -s (cols 1-3: same interval order; full: byte-identical incl. tie order):"
ref=$(cut -f1-3 "$OUT/gnu.bed" | md5sum | cut -c1-12)
for f in sortbed.bed sortbed_gz.bed uutils.bed ks_plain.bed ks_gz.bed; do
  printf '  %-16s cols1-3 %-4s  full %-9s  lines %s\n' "$f" \
    "$([ "$(cut -f1-3 "$OUT/$f" | md5sum | cut -c1-12)" = "$ref" ] && echo same || echo DIFF)" \
    "$(cmp -s "$OUT/$f" "$OUT/gnu.bed" && echo identical || echo differs)" "$(wc -l < "$OUT/$f")"
done
