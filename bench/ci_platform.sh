#!/usr/bin/env bash
# Second-platform benchmark on cfDNA-14M (run by .github/workflows/benchmark.yml, or by hand on any Linux box):
#   1. platform description (CPU, memory, disk, tool versions);
#   2. cfDNA-14M is built from the public source and its content checked against the dataset in the paper;
#   3. Table 1 (bench/benchmark.sh): every method, warm page cache, output compared with the GNU reference;
#   4. cold-cache runs: the inputs are dropped from the page cache (bench/evict.py) before every timed run;
#   5. thread scaling of KaryoSort (Python and native ports);
#   6. diagnostics: gzip vs uncompressed input, file vs /dev/null output, per-stage --timings.
# Writes OUTDIR/results.md (and appends it to $GITHUB_STEP_SUMMARY when set).
# Usage: [PYTHON=...] [NATIVE=bin_dir] [REPEATS=3] bench/ci_platform.sh DATADIR OUTDIR
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-$HERE/.venv/bin/python}"
NATIVE="${NATIVE:-$HERE/build/bin}"
REP="${REPEATS:-3}"
DATA="$1"; OUT="$2"; mkdir -p "$DATA" "$OUT"
R="$OUT/results.md"; : > "$R"
say() { printf '%s\n' "$*" | tee -a "$R"; }
evict() { "$PY" "$HERE/bench/evict.py" "$@" >/dev/null 2>&1; }

# ---- 1. platform ---------------------------------------------------------------------------------
say "# KaryoSort second-platform benchmark (cfDNA-14M)"
say ""
say "Run: $(date -u +%Y-%m-%dT%H:%MZ), commit ${GITHUB_SHA:-$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null)}"
say ""
say '```'
say "CPU     : $(lscpu | sed -n 's/^Model name: *//p' | head -1) ($(uname -m)), $(nproc) logical CPUs"
say "memory  : $(free -g | awk '/^Mem:/{print $2 " GB total, " $7 " GB available"}')"
say "disk    : $(df -h "$OUT" | awk 'NR==2{print $2 " total, " $4 " free on " $6}')"
say "kernel  : $(uname -r); $(. /etc/os-release && echo "$PRETTY_NAME")"
say "python  : $("$PY" -c 'import sys,numpy,numba;print(sys.version.split()[0],"numpy",numpy.__version__,"numba",numba.__version__)')"
say "sort    : $(sort --version | head -1)"
say "mawk    : $(mawk -W version 2>&1 | head -1)"
say "gcc     : $(gcc --version | head -1); $(rustc --version 2>/dev/null)"
say '```'
say ""

# ---- 2. data ---------------------------------------------------------------------------------------
SEL="$DATA/standard_selection.tsv"
for c in $(seq 1 22) X Y; do echo "chr$c"; done > "$SEL"
if [[ ! -s "$DATA/shuf.a.bed.gz" || ! -s "$DATA/shuf.b.bed.gz" ]]; then
  t0=$(date +%s); bash "$HERE/bench/prep_cfdna.sh" "$DATA" >/dev/null || { say "prep_cfdna.sh failed"; exit 1; }
  rm -f "$DATA/EE86275.hg38.frag.tsv.bgz"; echo "dataset built in $(( $(date +%s) - t0 )) s"
fi
IN=("$DATA/shuf.a.bed.gz" "$DATA/shuf.b.bed.gz")
# content (not gzip) hashes of the two files used in the paper (WSL2, mawk 1.3.4 20260129)
EXPECT_A=85a67d55bc3a6b70c6b62e0ead9e836bd966e9fa2cae7210ccf2541cc7e96c1f
EXPECT_B=afd52f7c54a0ef85e8ae881a6fae8a493aa91bf7cb21031dcea9a49377429f16
HA=$(gzip -dc "${IN[0]}" | sha256sum | cut -c1-64); HB=$(gzip -dc "${IN[1]}" | sha256sum | cut -c1-64)
if [[ "$HA" == "$EXPECT_A" && "$HB" == "$EXPECT_B" ]]; then
  say "**Dataset:** identical to cfDNA-14M in the paper (content SHA-256 of both files match)."
else
  say "**Dataset:** WARNING: content differs from the paper's cfDNA-14M (a: ${HA:0:12}, b: ${HB:0:12}); same recipe and size, different sample."
fi
say ""

if [[ -z "${SKIP_MAIN:-}" ]]; then   # SKIP_MAIN=1 runs only the diagnostics (section 6)
# ---- 3. Table 1 ---------------------------------------------------------------------------------------
say "## Table 1 (warm page cache, $(nproc) threads, median of $REP runs)"
say ""
PYTHON="$PY" NATIVE="$NATIVE" bash "$HERE/bench/benchmark.sh" "$SEL" "$OUT/t1" "$REP" "${IN[@]}" 2> "$OUT/t1.err" | tee -a "$R"
say ""
REF="$OUT/t1/ref.bed"
find "$OUT/t1" -name '*.bed' ! -name ref.bed -delete    # free disk; keep the reference

# ---- 4. cold cache --------------------------------------------------------------------------------------
say "## Cold cache (inputs evicted from the page cache before every run; median of $REP runs)"
say ""
say "| method | wall times (s) | median (s) | peak RSS (MB) | output == GNU reference |"
say "|---|---|---|---|---|"
cold() {  # name outfile cmd...
  local name=$1 of=$2; shift 2; local ts=() rss=0 line
  for ((i = 0; i < REP; i++)); do
    rm -f "$of"; sync; evict "${IN[@]}" "$REF"
    /usr/bin/time -o "$OUT/.time" -f "%e %M" "$@" >/dev/null 2>"$OUT/.err" || { echo "FAILED: $name" >&2; cat "$OUT/.err" >&2; }
    line=$(tail -1 "$OUT/.time"); ts+=("${line% *}"); (( ${line#* } > rss )) && rss=${line#* }
  done
  local med; med=$(printf '%s\n' "${ts[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  local same="differs"; cmp -s "$of" "$REF" && same="byte-identical"
  say "| $name | ${ts[*]} | **$med** | $((rss / 1024)) | $same |"
  rm -f "$of"
}
cold "GNU sort, tuned" "$OUT/c_gnu.bed" bash "$HERE/bench/reference_sort.sh" "$SEL" "$OUT/c_gnu.bed" "${IN[@]}"
cold "KaryoSort-py" "$OUT/c_py.bed" "$PY" "$HERE/karyosort.py" -s c -c "$SEL" --output "$OUT/c_py.bed" "${IN[@]}"
[[ -x "$NATIVE/karyosort-c" ]]  && cold "KaryoSort-C"    "$OUT/c_c.bed"  "$NATIVE/karyosort-c"  -c "$SEL" --output "$OUT/c_c.bed"  "${IN[@]}"
[[ -x "$NATIVE/karyosort-rs" ]] && cold "KaryoSort-Rust" "$OUT/c_rs.bed" "$NATIVE/karyosort-rs" -c "$SEL" --output "$OUT/c_rs.bed" "${IN[@]}"
say ""

# ---- 5. threads -------------------------------------------------------------------------------------------
NP=$(nproc); TH="1 2"; (( NP >= 4 )) && TH="$TH 4"; (( NP > 4 )) && TH="$TH $NP"
say "## Thread scaling (warm cache, median of $REP runs; wall time in s)"
say ""
hdr="| implementation |"; sep="|---|"; for t in $TH; do hdr="$hdr $t |"; sep="$sep---:|"; done
say "$hdr"; say "$sep"
row() {  # name cmd-prefix (threads appended as -j N)...
  local name=$1; shift; local cells="| $name |"
  for t in $TH; do
    local ts=()
    for ((i = 0; i < REP; i++)); do
      rm -f "$OUT/th.bed"; /usr/bin/time -o "$OUT/.time" -f "%e" "$@" -j "$t" --output "$OUT/th.bed" "${IN[@]}" >/dev/null 2>&1
      ts+=("$(tail -1 "$OUT/.time")")
    done
    cells="$cells $(printf '%s\n' "${ts[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}') |"
  done
  say "$cells"; rm -f "$OUT/th.bed"
}
row "KaryoSort-py" "$PY" "$HERE/karyosort.py" -s th -c "$SEL"
[[ -x "$NATIVE/karyosort-rs" ]] && row "KaryoSort-Rust" "$NATIVE/karyosort-rs" -c "$SEL"
say ""
fi

# ---- 6. diagnostics: where does each implementation spend its time? ----------------------------------------
# Same inputs three ways: gzip -> file (the normal case), gzip -> /dev/null (no output write), and
# uncompressed -> file (no decompression); then per-stage --timings of the gzip -> file run.
say "## Diagnostics (warm cache, $(nproc) threads, median of $REP runs; wall time in s)"
say ""
say '```'
say "transparent hugepages: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)"
say "dirty_ratio / dirty_background_ratio: $(cat /proc/sys/vm/dirty_ratio 2>/dev/null) / $(cat /proc/sys/vm/dirty_background_ratio 2>/dev/null)"
PL=("$DATA/plain.a.bed" "$DATA/plain.b.bed")
gzip -dc "${IN[0]}" > "${PL[0]}"; gzip -dc "${IN[1]}" > "${PL[1]}"
cat "${PL[@]}" > /dev/null
t0=$(date +%s.%N); cat "${PL[@]}" > "$OUT/w.bed"; t1=$(date +%s.%N); sync; t2=$(date +%s.%N)
say "copy $(( $(stat -c %s "$OUT/w.bed") / 1000000 )) MB to a file: $(awk -v a="$t1" -v b="$t0" 'BEGIN{printf "%.2f", a-b}') s (page cache), then sync $(awk -v a="$t2" -v b="$t1" 'BEGIN{printf "%.2f", a-b}') s"
rm -f "$OUT/w.bed"
t0=$(date +%s.%N); gzip -dc "${IN[@]}" > /dev/null; t1=$(date +%s.%N)
say "gzip -dc of both inputs, one core: $(awk -v a="$t1" -v b="$t0" 'BEGIN{printf "%.2f", a-b}') s"
say '```'
say ""
med3() {  # cmd... ; prints the median wall time of REP runs
  local ts=()
  for ((i = 0; i < REP; i++)); do
    /usr/bin/time -o "$OUT/.time" -f "%e" "$@" >/dev/null 2>"$OUT/.err" || { echo "FAILED: $*" >&2; cat "$OUT/.err" >&2; }
    ts+=("$(tail -1 "$OUT/.time")"); rm -f "$OUT/d.bed"
  done
  printf '%s\n' "${ts[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}'
}
say "| implementation | gzip -> file | gzip -> /dev/null | uncompressed -> file |"
say "|---|---:|---:|---:|"
diag() {  # name cmd-prefix...   (each adds --output and the inputs)
  local name=$1; shift
  local a b c
  a=$(med3 "$@" --output "$OUT/d.bed" "${IN[@]}")
  b=$(med3 "$@" --output /dev/null "${IN[@]}")
  c=$(med3 "$@" --output "$OUT/d.bed" "${PL[@]}")
  say "| $name | $a | $b | $c |"
}
diag "KaryoSort-py" "$PY" "$HERE/karyosort.py" -s d -c "$SEL"
[[ -x "$NATIVE/karyosort-c" ]]  && diag "KaryoSort-C"    "$NATIVE/karyosort-c"  -c "$SEL"
[[ -x "$NATIVE/karyosort-rs" ]] && diag "KaryoSort-Rust" "$NATIVE/karyosort-rs" -c "$SEL"
say ""
say "Per-stage times (\`--timings\`, gzip -> file, one run after the runs above):"
say ""
for impl in py c rs; do
  case $impl in
    py) cmd=("$PY" "$HERE/karyosort.py" -s d -c "$SEL") ;;
    c)  [[ -x "$NATIVE/karyosort-c" ]]  || continue; cmd=("$NATIVE/karyosort-c" -c "$SEL") ;;
    rs) [[ -x "$NATIVE/karyosort-rs" ]] || continue; cmd=("$NATIVE/karyosort-rs" -c "$SEL") ;;
  esac
  "${cmd[@]}" --timings --output "$OUT/d.bed" "${IN[@]}" >/dev/null 2>"$OUT/timings_$impl.txt"; rm -f "$OUT/d.bed"
  say "**KaryoSort-$impl**"; say '```'; cat "$OUT/timings_$impl.txt" | tee -a "$R"; say '```'
done
rm -f "${PL[@]}"
say ""

[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$R" >> "$GITHUB_STEP_SUMMARY"
rm -f "$OUT"/t1/*.bed     # keep the tables and logs, not the 0.4 GB outputs
echo "results: $R"
