#!/usr/bin/env bash
# Checks the tuned reference pipeline (bench/reference_sort.sh) with Ubuntu's default `sort`
# (uutils coreutils, /usr/bin/sort) at several -S buffer sizes, against GNU sort with -S 4G.
# Reports, per buffer size: output lines, lines whose field count differs from the input's,
# whether the line multiset matches, and byte identity with the GNU reference.
# Usage: bench/uutils_buffer_check.sh SELECTION OUTDIR REPEATS FILE.bed.gz...
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
SEL="$1"; OUT="$2"; REP="$3"; shift 3; IN=("$@")
UU="${UUTILS_SORT:-/usr/bin/sort}"
mkdir -p "$OUT"
echo "uutils: $($UU --version 2>&1 | head -1)   GNU: $($(command -v gnusort || echo sort) --version | head -1)"
bash "$HERE/bench/reference_sort.sh" "$SEL" "$OUT/gnu.bed" "${IN[@]}"
NF0=$(head -1 "$OUT/gnu.bed" | awk -F'\t' '{print NF}')
REFLS=$("$PY" "$HERE/bench/lineset.py" "$OUT/gnu.bed" | awk '{print $1, $2, $3}')
echo "reference: $(wc -l < "$OUT/gnu.bed") lines, $NF0 fields per line"
printf '| -S | run | lines | lines with != %s fields | same line multiset | byte-identical |\n|---|---:|---:|---:|---|---|\n' "$NF0"
for S in ${BUFS:-1% 10% 40% 50M 1G 4G 6G}; do
  for r in $(seq 1 "$REP"); do
    rm -f "$OUT/uu.bed"
    SORT="$UU" SORT_BUF="$S" bash "$HERE/bench/reference_sort.sh" "$SEL" "$OUT/uu.bed" "${IN[@]}"
    n=$(wc -l < "$OUT/uu.bed")
    bad=$(awk -F'\t' -v k="$NF0" 'NF!=k' "$OUT/uu.bed" | wc -l)
    ls=$("$PY" "$HERE/bench/lineset.py" "$OUT/uu.bed" | awk '{print $1, $2, $3}')
    [ "$ls" = "$REFLS" ] && same=yes || same=NO
    cmp -s "$OUT/uu.bed" "$OUT/gnu.bed" && ident=yes || ident=NO
    printf '| %s | %d | %d | %d | %s | %s |\n' "$S" "$r" "$n" "$bad" "$same" "$ident"
    if [ "$bad" -gt 0 ] && [ "$r" -eq 1 ]; then
      awk -F'\t' -v k="$NF0" 'NF!=k {print "    broken line " NR ": " $0}' "$OUT/uu.bed" | head -4 >> "$OUT/broken_examples.txt"
    fi
  done
done
[ -s "$OUT/broken_examples.txt" ] && { echo "examples of broken lines:"; cat "$OUT/broken_examples.txt"; }
rm -f "$OUT/uu.bed" "$OUT/broken_examples.txt"
