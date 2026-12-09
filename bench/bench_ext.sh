#!/usr/bin/env bash
# Benchmark the three KaryoSort implementations (Python/Numba, C, Rust) against all available BED sorters
# on one dataset.
#
# Task A (selection order, end to end from .gz): KaryoSort-py, KaryoSort-C, KaryoSort-Rust, GNU sort (reference),
#   bedtk sort -s, gsort, grit sort -g (stdin), bedtools sort -g.  Tools that cannot filter get a
#   mawk prefilter in the pipeline.
# Task B (lexicographic order, pre-filtered uncompressed input; skipped with BIG=1): the three KaryoSort,
#   GNU sort, BEDOPS sort-bed, UCSC bedSort, grit (memory-mapped file input).
#
# Fairness / hygiene:
#   * each timed run starts with the output deleted and `sync` (no write-back carried over);
#   * after each method its output is evicted from the page cache (bench/evict.py, no root needed),
#     which also keeps WSL2's page cache -- counted against the Windows host -- small;
#   * in-memory competitors run under `ulimit -v` (LIMIT_KB, default 11 GiB): a tool that would
#     exhaust RAM fails cleanly and is reported as such;
#   * KS_MEM (e.g. 9G) passes the same --mem budget to all three KaryoSort implementations.
#
# Usage: BIG=0|1 [NATIVE=bin_dir] [KS_MEM=9G] bench/bench_ext.sh "DATA.bed.gz [MORE.bed.gz]" SELECTION GENOME OUTDIR REPEATS
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
DATA="$1"; SEL="$2"; GEN="$3"; OUT="$4"; REP="$5"     # DATA may hold several space-separated files
BIG="${BIG:-0}"; LIMIT_KB="${LIMIT_KB:-11534336}"; TMO="${TMO:-1800}"
NATIVE="${NATIVE:-$HOME/qbs/native/build/bin}"
MEMOPT=""; [[ -n "${KS_MEM:-}" ]] && MEMOPT="--mem $KS_MEM"
GNUSORT="$(command -v gnusort || echo sort)"
BEDTK="${BEDTK:-$(command -v bedtk || echo "$HOME/tools/bedtk/bedtk")}"
BEDSORT="${BEDSORT:-$(command -v bedSort || echo "$HOME/tools/bedSort")}"
GRIT="${GRIT:-$(command -v grit || echo "$HOME/.cargo/bin/grit")}"
mkdir -p "$OUT"
FILT="mawk -F'\t' 'NR==FNR{s[\$1];next} (\$1 in s)' $SEL -"
TAB="\"\$(printf '\\t')\""
evict() { "$PY" "$HERE/bench/evict.py" "$@" 2>/dev/null; }

declare -A CMD; declare -A FILE
add() { CMD[$1]="$2"; FILE[$1]="$3"; }
add A1_KaryoSort-py   "$PY $HERE/karyosort.py -s a -c $SEL $MEMOPT --output $OUT/A_ks_py.bed $DATA" A_ks_py.bed
[[ -x "$NATIVE/karyosort-c" ]]  && add A1_KaryoSort-C    "$NATIVE/karyosort-c -c $SEL $MEMOPT --output $OUT/A_ks_c.bed $DATA" A_ks_c.bed
[[ -x "$NATIVE/karyosort-rs" ]] && add A1_KaryoSort-Rust "$NATIVE/karyosort-rs -c $SEL $MEMOPT --output $OUT/A_ks_rs.bed $DATA" A_ks_rs.bed
add A2_GNU_sort "SORT_TMPDIR=$OUT bash $HERE/bench/reference_sort.sh $SEL $OUT/A_gnu.bed $DATA" A_gnu.bed
[[ -x "$BEDTK" ]] && add A3_bedtk "ulimit -v $LIMIT_KB; zcat $DATA | $FILT | $BEDTK sort -s $SEL - > $OUT/A_bedtk.bed" A_bedtk.bed
command -v gsort >/dev/null && add A4_gsort "zcat $DATA | $FILT | gsort - $GEN > $OUT/A_gsort.bed" A_gsort.bed
[[ -x "$GRIT" ]] && add A5_grit "ulimit -v $LIMIT_KB; zcat $DATA | $FILT | $GRIT sort -i - -g $GEN > $OUT/A_grit.bed" A_grit.bed
[[ "$BIG" == 0 ]] && add A6_bedtools "ulimit -v $LIMIT_KB; zcat $DATA | $FILT | bedtools sort -g $GEN -i stdin > $OUT/A_bedtools.bed" A_bedtools.bed

if [[ "$BIG" == 0 ]]; then
  LC_ALL=C "$GNUSORT" "$SEL" > "$OUT/lex_sel.tsv"
  zcat $DATA | mawk -F'\t' 'NR==FNR{s[$1];next} ($1 in s)' "$SEL" - > "$OUT/plain.bed"
  add B1_KaryoSort-py "$PY $HERE/karyosort.py -s b -c $OUT/lex_sel.tsv $MEMOPT --output $OUT/B_ks_py.bed $OUT/plain.bed" B_ks_py.bed
  [[ -x "$NATIVE/karyosort-c" ]]  && add B1_KaryoSort-C    "$NATIVE/karyosort-c -c $OUT/lex_sel.tsv $MEMOPT --output $OUT/B_ks_c.bed $OUT/plain.bed" B_ks_c.bed
  [[ -x "$NATIVE/karyosort-rs" ]] && add B1_KaryoSort-Rust "$NATIVE/karyosort-rs -c $OUT/lex_sel.tsv $MEMOPT --output $OUT/B_ks_rs.bed $OUT/plain.bed" B_ks_rs.bed
  add B2_GNU_sort "LC_ALL=C $GNUSORT -t $TAB -k1,1 -k2,2n -k3,3n -s --parallel=$(nproc) -S 4G -T $OUT $OUT/plain.bed > $OUT/B_gnu.bed" B_gnu.bed
  command -v sort-bed >/dev/null && add B3_sort-bed "ulimit -v $LIMIT_KB; sort-bed $OUT/plain.bed > $OUT/B_sortbed.bed" B_sortbed.bed
  [[ -x "$BEDSORT" ]] && add B4_bedSort "ulimit -v $LIMIT_KB; $BEDSORT $OUT/plain.bed $OUT/B_bedsort.bed" B_bedsort.bed
  [[ -x "$GRIT" ]] && add B5_grit "ulimit -v $LIMIT_KB; $GRIT sort -i $OUT/plain.bed > $OUT/B_grit.bed" B_grit.bed
fi

"$PY" "$HERE/karyosort.py" -s w -c "$SEL" --output "$OUT/.warm.bed" $DATA >/dev/null 2>&1; rm -f "$OUT/.warm.bed"
names=""; for f in $DATA; do names+="$(basename "$f") "; done
echo "dataset: ${names}  lines: $(zcat $DATA | wc -l)  repeats: $REP  ks-mem: ${KS_MEM:-default}"
printf '| task / method | wall s per run (peak RSS MB) | median (s) | status |\n|---|---|---:|---|\n'
PENDING_A=(); PENDING_B=()
for k in $(printf '%s\n' "${!CMD[@]}" | LC_ALL=C "$GNUSORT"); do
  ts=(); runs=""; status=ok
  for ((r=0; r<REP; r++)); do
    rm -f "$OUT/${FILE[$k]}"; sync
    if ! /usr/bin/time -f "%e %M" -o "$OUT/.time" timeout "$TMO" bash -c "${CMD[$k]}" >/dev/null 2>"$OUT/.err"; then
      if grep -qiE "budget|external mode" "$OUT/.err"; then status="declined: over memory budget (exit 3)"
      elif grep -qiE "memory|alloc|cannot allocate|bad_alloc|out of" "$OUT/.err"; then status="FAILED (memory limit $((LIMIT_KB/1048576)) GiB)"
      else status="FAILED: $(grep -v 'gsort version' "$OUT/.err" | tail -1 | cut -c1-80)"; fi
      rm -f "$OUT/${FILE[$k]}"; break
    fi
    read -r t m < <(tail -1 "$OUT/.time"); ts+=("$t"); runs+="$t ($((m/1024))) "
  done
  med=$( ((${#ts[@]})) && printf '%s\n' "${ts[@]}" | LC_ALL=C "$GNUSORT" -g | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}' || echo "-")
  printf '| %s | %s| %s | %s |\n' "$k" "$runs" "$med" "$status"
  [[ -s "$OUT/${FILE[$k]}" ]] && evict "$OUT/${FILE[$k]}"
  if [[ "$k" != A2_GNU_sort && "$k" != B2_GNU_sort && -s "$OUT/${FILE[$k]}" ]]; then
    case "$k" in A*) PENDING_A+=("${FILE[$k]}");; B*) PENDING_B+=("${FILE[$k]}");; esac
  fi
done

echo
echo "correctness (A vs A2_GNU_sort; B vs B2_GNU_sort): same line multiset | (chrom,start) order | (chrom,start,end) order | byte-identical"
check() {  # file ref
  [[ -s "$OUT/$1" ]] || { printf '  %-17s (no output)\n' "$1"; return; }
  [[ -s "$OUT/$2" ]] || { printf '  %-17s (no reference output)\n' "$1"; return; }
  local ms o2 o3 bi f1 f2
  f1=$("$PY" "$HERE/bench/lineset.py" "$OUT/$1") || f1=ERR1
  f2=$("$PY" "$HERE/bench/lineset.py" "$OUT/$2") || f2=ERR2
  ms=$([ -n "$f1" ] && [ "$f1" = "$f2" ] && echo yes || echo NO)
  o2=$([ "$(cut -f1-2 "$OUT/$1" | md5sum)" = "$(cut -f1-2 "$OUT/$2" | md5sum)" ] && echo yes || echo NO)
  o3=$([ "$(cut -f1-3 "$OUT/$1" | md5sum)" = "$(cut -f1-3 "$OUT/$2" | md5sum)" ] && echo yes || echo NO)
  bi=$(cmp -s "$OUT/$1" "$OUT/$2" && echo yes || echo no)
  printf '  %-17s %-4s | %-4s | %-4s | %s\n' "$1" "$ms" "$o2" "$o3" "$bi"
  evict "$OUT/$1"
}
for f in "${PENDING_A[@]}"; do check "$f" A_gnu.bed; done
for f in "${PENDING_B[@]}"; do check "$f" B_gnu.bed; done
rm -f "$OUT"/A_*.bed "$OUT"/B_*.bed "$OUT/plain.bed"
evict $DATA "$OUT"
