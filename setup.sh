#!/usr/bin/env bash
# One-time setup: Python venv with NumPy + Numba (+ fast gzip readers), then warm the JIT cache.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"
if command -v uv >/dev/null; then
  uv venv -q .venv --python 3.13
  uv pip install -q --python .venv/bin/python numpy numba rapidgzip isal
else
  python3 -m venv .venv
  .venv/bin/pip install -q numpy numba rapidgzip isal
fi
# compile + cache the Numba kernels once (first compilation takes ~5 s)
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
printf 'chr1\t5\t9\nchr2\t1\t3\nchr1\t1\t2\n' > "$tmp/t.bed"; printf 'chr1\nchr2\n' > "$tmp/sel.tsv"
.venv/bin/python karyosort.py -s warm -c "$tmp/sel.tsv" -o "$tmp" "$tmp/t.bed" >/dev/null
.venv/bin/python karyosort.py -s warm -c "$tmp/sel.tsv" -o "$tmp" --mode external --mem 16M "$tmp/t.bed" >/dev/null
echo "setup complete: $HERE/.venv"
