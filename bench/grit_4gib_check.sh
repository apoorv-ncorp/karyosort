#!/usr/bin/env bash
# Reproducer for grit `sort` output corruption on inputs larger than 4 GiB (2^32 bytes).
# Writes a synthetic BED3 file just below and just above 4 GiB, sorts each with `grit sort -i`,
# and compares line counts. Needs about 9 GB of free disk in WORKDIR. Do not use /tmp if it is a
# RAM-backed tmpfs; use a directory on disk. Linux only (GNU stat). Counts below are with gawk;
# another awk (e.g. mawk) draws different random lines, but the symptom (lines out > lines in) is the same.
# Result on 2026-12-22 (grit 0.1.1, crate and main@5f59a85):
#   below 4 GiB: 171,569,718 lines in, 171,569,718 out, 0 broken lines
#   above 4 GiB: 179,739,721 lines in, 183,856,131 out, 5,943,635 broken lines (e.g. "chr15<TAB>81144")
# Usage: [GRIT=path/to/grit] bench/grit_4gib_check.sh WORKDIR
set -uo pipefail
W="${1:?usage: $0 WORKDIR}"; mkdir -p "$W"
G="${GRIT:-$(command -v grit)}"
[ -x "$G" ] || { echo "grit not found: put it on PATH or set GRIT=/path/to/grit" >&2; exit 1; }
echo "$("$G" --version)"
gen() {  # BYTES OUT: random BED3 lines on chr1-22 until BYTES
  awk -v B="$1" 'BEGIN { srand(7); n = 0
    while (1) { s = int(rand() * 2e8)
      l = sprintf("chr%d\t%d\t%d\n", 1 + int(rand() * 22), s, s + 100 + int(rand() * 400))
      n += length(l); if (n >= B) break; printf "%s", l } }' > "$2"
}
for B in 4200000000 4400000000; do
  f="$W/syn_$B.bed"; gen "$B" "$f"
  "$G" sort -i "$f" > "$W/out.bed"
  printf 'input %s bytes (%s 2^32): %s lines in, %s lines out, %s lines with < 3 fields\n' \
    "$(stat -c %s "$f")" "$([ "$(stat -c %s "$f")" -gt 4294967296 ] && echo '>' || echo '<')" \
    "$(wc -l < "$f")" "$(wc -l < "$W/out.bed")" "$(awk -F'\t' 'NF < 3' "$W/out.bed" | wc -l)"
  awk -F'\t' 'NF < 3 { print "  e.g. output line " NR ": [" $0 "]" }' "$W/out.bed" | head -3
  rm -f "$f" "$W/out.bed"
done
