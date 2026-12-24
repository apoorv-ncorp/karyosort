#!/usr/bin/env bash
# quick_bed_sort.sh -- filter BED runs of one sample by a chromosome selection file and
# sort by (selection order, start, end).  Output:
#   <outdir>/<sample>.<selection_tag>.sorted.bed      e.g. sorted_bed_file_per_sample/X.standard.sorted.bed
#
# Engine: KaryoSort (karyosort.py, Python+Numba) when available; otherwise (or when the input is
# outside KaryoSort' bit budget) a pure-bash bucket pipeline: mawk partition -> parallel
# `LC_ALL=C sort -s` per chromosome -> concatenate in selection order.  Both engines
# produce byte-identical output (stable ties = input order).
set -euo pipefail

usage() {
  cat <<EOF
Usage: $0 -s SAMPLE -c SELECTION_FILE [-n TAG] [-o OUTDIR] [-m MEM] [-j THREADS] [-e auto|karyosort|bash] [-t] FILE.bed[.gz] ...
  -s  sample name (e.g. X)
  -c  selection file, one chromosome per line, in the desired output order
  -n  selection tag for the output name (default: derived from the selection file name)
  -o  output directory (default: sorted_bed_file_per_sample)
  -j  threads (default: all cores)
  -m  memory budget, e.g. 4G (default: 50% of available RAM). KaryoSort switches to its external
      (spill-to-disk) mode when the in-memory sort would not fit.
  -e  engine: auto (default), karyosort, bash
  -t  print per-stage timings
EOF
  exit 1
}

SAMPLE="" SEL="" TAG="" OUTDIR="sorted_bed_file_per_sample" THREADS="$(nproc)" ENGINE="auto" TIMINGS="" MEM=""
while getopts "s:c:n:o:j:m:e:th" opt; do
  case "$opt" in
    s) SAMPLE="$OPTARG" ;; c) SEL="$OPTARG" ;; n) TAG="$OPTARG" ;; o) OUTDIR="$OPTARG" ;;
    j) THREADS="$OPTARG" ;; m) MEM="$OPTARG" ;; e) ENGINE="$OPTARG" ;; t) TIMINGS="--timings" ;; *) usage ;;
  esac
done
shift $((OPTIND - 1))
[[ -n "$SAMPLE" && -n "$SEL" && $# -ge 1 ]] || usage
[[ -f "$SEL" ]] || { echo "selection file not found: $SEL" >&2; exit 1; }
for f in "$@"; do [[ -f "$f" ]] || { echo "input not found: $f" >&2; exit 1; }; done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Prefer GNU sort: Ubuntu >= 25.10 ships the Rust uutils `sort` as /usr/bin/sort (GNU is `gnusort`).
SORT="${SORT:-$(command -v gnusort || echo sort)}"
PY="${PYTHON:-}"
if [[ -z "$PY" ]]; then
  if [[ -x "$HERE/.venv/bin/python" ]]; then PY="$HERE/.venv/bin/python"; else PY="python3"; fi
fi

tag="$(basename "$SEL")"; tag="${tag%.gz}"; tag="${tag%.*}"
for suf in _selection .selection -selection; do tag="${tag%"$suf"}"; done
[[ -n "$TAG" ]] && tag="$TAG"
mkdir -p "$OUTDIR"
OUT="$OUTDIR/$SAMPLE.$tag.sorted.bed"

bash_engine() {
  local tmp; tmp="$(mktemp -d "${TMPDIR:-/tmp}/qbs.XXXXXX")"
  trap 'rm -rf "$tmp"' RETURN
  local AWK; AWK="$(command -v mawk || command -v awk)"
  # normalised selection list: first token, strip CR, skip blanks/#, de-duplicate
  "$AWK" '{sub(/\r$/,"")} $1=="" || $1 ~ /^#/ {next} !($1 in s) {s[$1]=1; print $1}' "$SEL" > "$tmp/sel"
  local K; K="$(wc -l < "$tmp/sel")"
  dec() {
    local f
    for f in "$@"; do
      if [[ "$(head -c2 "$f" | od -An -tx1 | tr -d ' ')" == "1f8b" ]]; then
        if command -v pigz >/dev/null; then pigz -dc "$f"; else gzip -dc "$f"; fi
      else cat "$f"; fi
      # end every file with a newline, so a file without one does not merge its last line into the
      # next file's first line; the blank line this adds otherwise is dropped by the filter below
      printf '\n'
    done
  }
  # 1) partition: one file per selected chromosome (rank), input order preserved
  dec "$@" | "$AWK" -F'\t' -v dir="$tmp" 'NR==FNR {r[$1]=FNR; next} ($1 in r) {print > (dir "/" r[$1] ".bed")}' "$tmp/sel" -
  # 2) sort each chromosome by start, end (stable) in parallel
  local per=$(( THREADS > K ? THREADS / K : 1 ))
  find "$tmp" -name '*.bed' -print0 | xargs -0 -r -P "$THREADS" -I{} \
    env LC_ALL=C "$SORT" -s -t "$(printf '\t')" -k2,2n -k3,3n --parallel="$per" -S 1G -T "$tmp" -o {}.s {}
  # 3) concatenate in selection order
  : > "$OUT"
  local i
  for ((i = 1; i <= K; i++)); do
    [[ -f "$tmp/$i.bed.s" ]] && cat "$tmp/$i.bed.s" >> "$OUT"
  done
  echo "$OUT"
}

case "$ENGINE" in
  bash) bash_engine "$@" ;;
  karyosort|glds|auto)
    set +e
    "$PY" "$HERE/karyosort.py" --engine fast -s "$SAMPLE" -c "$SEL" -n "$tag" -o "$OUTDIR" -j "$THREADS" ${MEM:+--mem "$MEM"} $TIMINGS "$@"
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then exit 0; fi
    if [[ "$ENGINE" == "auto" && ( $rc -eq 3 || $rc -eq 127 || $rc -eq 1 ) ]]; then
      echo "falling back to bash engine" >&2
      bash_engine "$@"
    else
      exit $rc
    fi ;;
  *) usage ;;
esac
