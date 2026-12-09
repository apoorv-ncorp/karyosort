#!/usr/bin/env bash
# Independent reference: decorate with selection rank (mawk) -> GNU stable sort -> undecorate.
# Usage: [SORT=path] [SORT_BUF=4G] reference_sort.sh SELECTION OUT FILE...
set -euo pipefail
SEL="$1"; OUT="$2"; shift 2
AWK="$(command -v mawk || command -v awk)"
# Prefer GNU sort: Ubuntu >= 25.10 ships the Rust uutils `sort` as /usr/bin/sort (GNU is `gnusort`).
SORT="${SORT:-$(command -v gnusort || echo sort)}"
{ for f in "$@"; do gzip -dc -f "$f"; done; } \
 | "$AWK" -F'\t' -v OFS='\t' 'NR==FNR {sub(/\r$/,""); if ($1!="" && !($1 in r)) r[$1]=++k; next} ($1 in r) {print r[$1], $0}' "$SEL" - \
 | LC_ALL=C "$SORT" -s -t "$(printf '\t')" -k1,1n -k3,3n -k4,4n -S "${SORT_BUF:-4G}" --parallel="$(nproc)" -T "${SORT_TMPDIR:-$(dirname "$OUT")}" \
 | cut -f2- > "$OUT"
