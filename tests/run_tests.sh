#!/usr/bin/env bash
# Edge-case + equivalence tests.  Every case is checked by verify.py (independent) and, where
# the GNU reference is well defined, compared byte-for-byte with bench/reference_sort.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"; [[ -x "$PY" ]] || PY=python3
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() {  # name sel out inputs...
  local name="$1" sel="$2" out="$3"; shift 3
  if "$PY" "$HERE/verify.py" "$sel" "$out" "$@" > "$T/v.log" 2>&1; then
    echo "PASS  $name"; pass=$((pass+1))
  else
    echo "FAIL  $name"; cat "$T/v.log"; fail=$((fail+1))
  fi
}
same() {  # name a b
  if cmp -s "$2" "$3"; then echo "PASS  $1 (byte-identical)"; pass=$((pass+1)); else echo "FAIL  $1 (differs)"; fail=$((fail+1)); fi
}
run() { bash "$HERE/quick_bed_sort.sh" -o "$T/out" "$@" >/dev/null; }

# ---- small hand-made inputs ------------------------------------------------------------
printf 'track name=test\n#comment\nchr2\t500\t600\tx\nchr1\t100\t300\ty\nchr10\t5\t9\tz\nchr1\t100\t200\tw\nchrUn_X\t1\t2\tq\nchr1\t100\t200\tdup\nchr2\t50\t60\tv' > "$T/a.bed"
printf 'chr1\t7\t9\tb1\r\nchr10\t1\t2\tb2\r\nchr2\t500\t550\tb3\r\n' | gzip > "$T/b.bed.gz"
printf 'chr10\r\nchr2\r\n# comment\nchr1\r\nchr2\r\nchrZ\r\n' > "$T/crlf_selection.tsv"
run -s S1 -c "$T/crlf_selection.tsv" "$T/a.bed" "$T/b.bed.gz"
check "CRLF+dup+comment selection, headers, CRLF data, no trailing newline, plain+gz" \
      "$T/crlf_selection.tsv" "$T/out/S1.crlf.sorted.bed" "$T/a.bed" "$T/b.bed.gz"
expected=$'chr10\t1\t2\tb2\r\nchr10\t5\t9\tz\nchr2\t50\t60\tv\nchr2\t500\t550\tb3\r\nchr2\t500\t600\tx\nchr1\t7\t9\tb1\r\nchr1\t100\t200\tw\nchr1\t100\t200\tdup\nchr1\t100\t300\ty'
if [[ "$(cat "$T/out/S1.crlf.sorted.bed")" == "$expected" ]]; then echo "PASS  exact expected output (stable ties)"; pass=$((pass+1)); else echo "FAIL  exact expected output"; cat -A "$T/out/S1.crlf.sorted.bed"; fail=$((fail+1)); fi
# the same edge cases through the bash fallback engine (used when Numba is missing): the file
# without a final newline must not merge its last line into the next file's first line
run -s S1b -c "$T/crlf_selection.tsv" -e bash "$T/a.bed" "$T/b.bed.gz"
if [[ "$(cat "$T/out/S1b.crlf.sorted.bed")" == "$expected" ]]; then echo "PASS  bash engine: exact expected output (no final newline, plain+gz)"; pass=$((pass+1)); else echo "FAIL  bash engine: exact expected output"; cat -A "$T/out/S1b.crlf.sorted.bed"; fail=$((fail+1)); fi

# ---- empty selection result ---------------------------------------------------------------
printf 'chrQ\n' > "$T/none_selection.tsv"
run -s S2 -c "$T/none_selection.tsv" "$T/a.bed"
[[ -f "$T/out/S2.none.sorted.bed" && ! -s "$T/out/S2.none.sorted.bed" ]] && { echo "PASS  empty result"; pass=$((pass+1)); } || { echo "FAIL  empty result"; fail=$((fail+1)); }

# ---- out-of-budget fragment (length >= 2^20) -> automatic bash fallback ----------------------
printf 'chr1\t0\t5000000\tbig\nchr1\t10\t20\tsmall\n' > "$T/big.bed"
printf 'chr1\n' > "$T/c1_selection.tsv"
bash "$HERE/quick_bed_sort.sh" -o "$T/out" -s S3 -c "$T/c1_selection.tsv" "$T/big.bed" 2> "$T/fb.log" >/dev/null
grep -q "falling back" "$T/fb.log" && check "out-of-budget -> fallback engine" "$T/c1_selection.tsv" "$T/out/S3.c1.sorted.bed" "$T/big.bed" \
  || { echo "FAIL  fallback not triggered"; fail=$((fail+1)); }

# ---- synthetic distributions vs GNU reference (both engines) -----------------------------
for mode in uniform clustered adversarial; do
  "$PY" "$HERE/bench/gen_synth.py" "$T/$mode" --mode "$mode" --lines-per-file 1000000 --seed 7 >/dev/null
  sel="$T/$mode/standard_selection.tsv"; ins=("$T/$mode/shuf.a.bed.gz" "$T/$mode/shuf.b.bed.gz")
  bash "$HERE/bench/reference_sort.sh" "$sel" "$T/ref_$mode.bed" "${ins[@]}"
  run -s G -e karyosort -c "$sel" "${ins[@]}" && same "KaryoSort == GNU reference [$mode]" "$T/out/G.standard.sorted.bed" "$T/ref_$mode.bed"
  run -s B -e bash -c "$sel" "${ins[@]}" && same "bash == GNU reference [$mode]" "$T/out/B.standard.sorted.bed" "$T/ref_$mode.bed"
  check "verify.py [$mode]" "$sel" "$T/out/G.standard.sorted.bed" "${ins[@]}"
  # custom order: reversed selection
  tac "$sel" > "$T/rev_selection.tsv"
  bash "$HERE/bench/reference_sort.sh" "$T/rev_selection.tsv" "$T/ref_rev.bed" "${ins[@]}"
  run -s G -e karyosort -c "$T/rev_selection.tsv" "${ins[@]}" && same "KaryoSort == GNU reference [$mode, reversed order]" "$T/out/G.rev.sorted.bed" "$T/ref_rev.bed"
done

# ---- bounded-memory external mode (forces spilling and start-range sub-splitting) ----------
sel="$T/uniform/standard_selection.tsv"; ins=("$T/uniform/shuf.a.bed.gz" "$T/uniform/shuf.b.bed.gz")
"$PY" "$HERE/karyosort.py" -s E -c "$sel" -o "$T/out" --mode external --mem 24M "${ins[@]}" >/dev/null   && same "KaryoSort external mode (24M budget) == GNU reference" "$T/out/E.standard.sorted.bed" "$T/ref_uniform.bed"

echo "----"; echo "passed: $pass  failed: $fail"
[[ $fail -eq 0 ]]
