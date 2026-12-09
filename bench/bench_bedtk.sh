#!/usr/bin/env bash
# KaryoSort vs bedtk sort -s (lh3/bedtk; packed-key radix sort, custom contig order) in SELECTION order.
# bedtk neither filters nor breaks ties by end, so it gets pre-filtered input and its output is
# checked on (chrom, start) order + line multiset.
# Usage: bench/bench_bedtk.sh SELECTION OUTDIR REPEATS FILE.bed.gz...
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
BEDTK="${BEDTK:-$(command -v bedtk || echo ~/tools/bedtk/bedtk)}"
SEL="$1"; OUT="$2"; REP="$3"; shift 3; IN=("$@")
mkdir -p "$OUT"
tr -d '\r' < "$SEL" | grep -v '^#' | awk 'NF && !s[$1]++{print $1}' > "$OUT/sel.txt"
zcat -f "${IN[@]}" | mawk -F'\t' 'NR==FNR{s[$1];next} ($1 in s)' "$OUT/sel.txt" - > "$OUT/filtered.bed"
bash "$HERE/bench/reference_sort.sh" "$OUT/sel.txt" "$OUT/ref.bed" "${IN[@]}"
"$PY" "$HERE/karyosort.py" -s warm -c "$OUT/sel.txt" --output "$OUT/warm.bed" "$OUT/filtered.bed" >/dev/null
declare -A CMD=(
  [plain_1_bedtk]="$BEDTK sort -s $OUT/sel.txt $OUT/filtered.bed > $OUT/bedtk.bed"
  [plain_2_KaryoSort_1thread]="$PY $HERE/karyosort.py -j 1 -s a -c $OUT/sel.txt --output $OUT/glds1.bed $OUT/filtered.bed"
  [plain_3_KaryoSort]="$PY $HERE/karyosort.py -s b -c $OUT/sel.txt --output $OUT/ks.bed $OUT/filtered.bed"
  [gz_1_zcat_mawk_bedtk]="zcat -f ${IN[*]} | mawk -F'\t' 'NR==FNR{s[\$1];next} (\$1 in s)' $OUT/sel.txt - | $BEDTK sort -s $OUT/sel.txt - > $OUT/bedtk_gz.bed"
  [gz_2_KaryoSort_1thread]="$PY $HERE/karyosort.py -j 1 -s c -c $OUT/sel.txt --output $OUT/glds1_gz.bed ${IN[*]}"
  [gz_3_KaryoSort]="$PY $HERE/karyosort.py -s d -c $OUT/sel.txt --output $OUT/ks_gz.bed ${IN[*]}"
)
printf '| setting / method | wall time (s), %s runs | median (s) | peak RSS (MB) |\n|---|---|---|---|\n' "$REP"
for k in $(printf '%s\n' "${!CMD[@]}" | LC_ALL=C sort); do
  ts=(); rs=()
  for ((r=0; r<REP; r++)); do
    /usr/bin/time -f "%e %M" -o "$OUT/.time" bash -c "${CMD[$k]}" >/dev/null 2>"$OUT/.err" || { echo "FAILED $k"; cat "$OUT/.err"; }
    read -r t m < <(tail -1 "$OUT/.time"); ts+=("$t"); rs+=("$m")
  done
  med=$(printf '%s\n' "${ts[@]}" | LC_ALL=C sort -g | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  mx=$(printf '%s\n' "${rs[@]}" | LC_ALL=C sort -g | tail -1)
  printf '| %s | %s | **%s** | %d |\n' "$k" "${ts[*]}" "$med" $((mx/1024))
done
echo
echo "correctness vs GNU stable reference in selection order:"
r12=$(cut -f1-2 "$OUT/ref.bed" | md5sum | cut -c1-12); r123=$(cut -f1-3 "$OUT/ref.bed" | md5sum | cut -c1-12)
rset=$(LC_ALL=C sort -S 2G "$OUT/ref.bed" | md5sum | cut -c1-12)
for f in bedtk.bed bedtk_gz.bed glds1.bed ks.bed glds1_gz.bed ks_gz.bed; do
  printf '  %-14s (chrom,start) %-4s  (chrom,start,end) %-4s  same lines %-3s  byte-identical %s\n' "$f" \
    "$([ "$(cut -f1-2 "$OUT/$f" | md5sum | cut -c1-12)" = "$r12" ] && echo yes || echo NO)" \
    "$([ "$(cut -f1-3 "$OUT/$f" | md5sum | cut -c1-12)" = "$r123" ] && echo yes || echo NO)" \
    "$([ "$(LC_ALL=C sort -S 2G "$OUT/$f" | md5sum | cut -c1-12)" = "$rset" ] && echo yes || echo NO)" \
    "$(cmp -s "$OUT/$f" "$OUT/ref.bed" && echo yes || echo no)"
done
awk -F'\t' 'NR>1 && $1==pc && $2==ps && $3<pe {v++} {pc=$1; ps=$2; pe=$3} END {print "  bedtk: adjacent pairs with equal (chrom,start) but decreasing end:", v+0}' "$OUT/bedtk.bed"
