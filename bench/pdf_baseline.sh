#!/usr/bin/env bash
# The pipeline proposed in the provided solution PDFs (Python decorator -> sort -> cut), verbatim
# apart from paths.  Kept only as the baseline to beat.
set -euo pipefail
SEL="$1"; OUT="$2"; shift 2
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Prefer GNU sort: Ubuntu >= 25.10 ships the Rust uutils `sort` as /usr/bin/sort (GNU is `gnusort`).
SORT="${SORT:-$(command -v gnusort || echo sort)}"
python3 "$HERE/pdf_decorator.py" "$SEL" "$@" \
  | "$SORT" -S 200M --parallel=4 -k1,1n -k3,3n -k4,4n \
  | cut -f2- > "$OUT"
