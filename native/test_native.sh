#!/usr/bin/env bash
# Correctness tests for the native ports (karyosort-c, karyosort-rs): every output must be byte-identical
# to the GNU stable reference (bench/reference_sort.sh) and to karyosort.py.
# Usage: native/test_native.sh BIN_DIR [REAL_SELECTION REAL_FILES...]
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"; [[ -x "$PY" ]] || PY=python3
BIN="$1"; shift
T="$(mktemp -d -p "${TEST_TMP:-$HOME}")"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }
same() { if cmp -s "$2" "$3"; then ok "$1"; else bad "$1 (differs)"; fi; }

printf 'track name=test\n#comment\nchr2\t500\t600\tx\nchr1\t100\t300\ty\nchr10\t5\t9\tz\nchr1\t100\t200\tw\nchrUn_X\t1\t2\tq\nchr1\t100\t200\tdup\nchr2\t50\t60\tv' > "$T/a.bed"
printf 'chr1\t7\t9\tb1\r\nchr10\t1\t2\tb2\r\nchr2\t500\t550\tb3\r\n' | gzip > "$T/b.bed.gz"
printf 'chr10\r\nchr2\r\n# comment\nchr1\r\nchr2\r\nchrZ\r\n' > "$T/crlf_selection.tsv"
expected=$'chr10\t1\t2\tb2\r\nchr10\t5\t9\tz\nchr2\t50\t60\tv\nchr2\t500\t550\tb3\r\nchr2\t500\t600\tx\nchr1\t7\t9\tb1\r\nchr1\t100\t200\tw\nchr1\t100\t200\tdup\nchr1\t100\t300\ty\n'
printf 'chrQ\n' > "$T/none.tsv"
printf 'chr1\t0\t5000000\tbig\nchr1\t10\t20\tsmall\n' > "$T/big.bed"; printf 'chr1\n' > "$T/c1.tsv"
printf 'chr1\tx\t20\tmalformed\n' > "$T/mal.bed"

for mode in uniform clustered adversarial; do
  "$PY" "$HERE/bench/gen_synth.py" "$T/$mode" --mode "$mode" --lines-per-file 1000000 --seed 7 >/dev/null
  bash "$HERE/bench/reference_sort.sh" "$T/$mode/standard_selection.tsv" "$T/ref_$mode.bed" "$T/$mode"/shuf.?.bed.gz
  tac "$T/$mode/standard_selection.tsv" > "$T/$mode/rev.tsv"
  bash "$HERE/bench/reference_sort.sh" "$T/$mode/rev.tsv" "$T/ref_${mode}_rev.bed" "$T/$mode"/shuf.?.bed.gz
done
cat "$T/uniform/shuf.a.bed.gz" "$T/uniform/shuf.b.bed.gz" > "$T/multi.bed.gz"   # 2-member gzip
zcat "$T/uniform/shuf.a.bed.gz" > "$T/plain_a.bed"; zcat "$T/uniform/shuf.b.bed.gz" > "$T/plain_b.bed"

for exe in karyosort-c karyosort-rs; do
  E="$BIN/$exe"; echo "== $exe"
  "$E" -c "$T/crlf_selection.tsv" --output "$T/o.bed" "$T/a.bed" "$T/b.bed.gz" >/dev/null
  [[ "$(cat "$T/o.bed"; echo x)" == "${expected}x" ]] && ok "$exe: exact expected output (CRLF, comments, dup selection, headers, no final newline, plain+gz)" \
    || { bad "$exe: exact expected output"; cat -A "$T/o.bed"; }
  "$E" -c "$T/none.tsv" --output "$T/o.bed" "$T/a.bed" >/dev/null && [[ -f "$T/o.bed" && ! -s "$T/o.bed" ]] && ok "$exe: empty result" || bad "$exe: empty result"
  "$E" -c "$T/c1.tsv" --output "$T/o.bed" "$T/big.bed" >/dev/null 2>&1; [[ $? -eq 3 ]] && ok "$exe: out-of-budget length -> exit 3" || bad "$exe: out-of-budget exit code"
  "$E" -c "$T/c1.tsv" --output "$T/o.bed" "$T/mal.bed" >/dev/null 2>&1; [[ $? -eq 3 ]] && ok "$exe: malformed line -> exit 3" || bad "$exe: malformed exit code"
  "$E" -c "$T/uniform/standard_selection.tsv" --output "$T/o.bed" --mem 1M "$T/uniform/shuf.a.bed.gz" >/dev/null 2>&1; [[ $? -eq 3 ]] && ok "$exe: over memory budget -> exit 3" || bad "$exe: memory budget exit code"
  for mode in uniform clustered adversarial; do
    "$E" -c "$T/$mode/standard_selection.tsv" --output "$T/o.bed" "$T/$mode"/shuf.?.bed.gz >/dev/null && same "$exe == GNU reference [$mode]" "$T/o.bed" "$T/ref_$mode.bed"
    "$E" -c "$T/$mode/rev.tsv" --output "$T/o.bed" "$T/$mode"/shuf.?.bed.gz >/dev/null && same "$exe == GNU reference [$mode, reversed order]" "$T/o.bed" "$T/ref_${mode}_rev.bed"
  done
  "$E" -j 1 -c "$T/uniform/standard_selection.tsv" --output "$T/o.bed" "$T/uniform"/shuf.?.bed.gz >/dev/null && same "$exe -j 1 == GNU reference" "$T/o.bed" "$T/ref_uniform.bed"
  "$E" -c "$T/uniform/standard_selection.tsv" --output "$T/o.bed" "$T/multi.bed.gz" >/dev/null && same "$exe: multi-member gzip" "$T/o.bed" "$T/ref_uniform.bed"
  "$E" -c "$T/uniform/standard_selection.tsv" --output "$T/o.bed" "$T/plain_a.bed" "$T/plain_b.bed" >/dev/null && same "$exe: plain (mmap) input" "$T/o.bed" "$T/ref_uniform.bed"
  if [[ $# -ge 2 ]]; then
    sel="$1"; shift_files=("${@:2}")
    [[ -s "$T/ref_real.bed" ]] || bash "$HERE/bench/reference_sort.sh" "$sel" "$T/ref_real.bed" "${shift_files[@]}"
    "$E" -c "$sel" --output "$T/o.bed" "${shift_files[@]}" >/dev/null && same "$exe == GNU reference [user-supplied data]" "$T/o.bed" "$T/ref_real.bed"
    [[ -s "$T/py_real.bed" ]] || "$PY" "$HERE/karyosort.py" -s p -c "$sel" --output "$T/py_real.bed" "${shift_files[@]}" >/dev/null
    same "$exe == karyosort.py [user-supplied data]" "$T/o.bed" "$T/py_real.bed"
  fi
done
echo "----"; echo "passed: $pass  failed: $fail"
[[ $fail -eq 0 ]]
