#!/usr/bin/env bash
# Rebuilds cfDNA-14M exactly -- the two files used in the KaryoSort paper -- from the public FinaleDB
# fragment file and the line index deposited on Zenodo (cfdna14m_index.txt.gz).
#
# Why: bench/prep_cfdna.sh draws its random subset with mawk's rand(), which gives different subsets on
# different mawk builds and platforms. The index lists, for each line of the shuffled subset (in order),
# its line number in the source file, so the subset can be rebuilt byte for byte without redistributing
# the fragments themselves.
#   source : FinaleDB entry EE86275 (Snyder et al. 2016, sample IH02), hg38 fragments
#   output : OUTDIR/shuf.a.bed.gz, OUTDIR/shuf.b.bed.gz (BED6: chrom, start, end, ".", MAPQ, strand)
#   check  : the content SHA-256 of both files is compared with the values used in the paper.
# Usage: bench/rebuild_cfdna14m.sh cfdna14m_index.txt.gz OUTDIR     (needs curl, mawk, GNU sort, gzip;
#        about 2.6 GB download and 3 GB of temporary disk)
set -euo pipefail
IDX="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; D="$2"; mkdir -p "$D"; cd "$D"
URL=https://s3.us-east-2.amazonaws.com/finaledb.epifluidlab.cchmc.org/entries/EE86275/hg38/EE86275.hg38.frag.tsv.bgz
SRC=EE86275.hg38.frag.tsv.bgz
EXPECT_A=85a67d55bc3a6b70c6b62e0ead9e836bd966e9fa2cae7210ccf2541cc7e96c1f
EXPECT_B=afd52f7c54a0ef85e8ae881a6fae8a493aa91bf7cb21031dcea9a49377429f16
[ -s "$SRC" ] || curl -sS --retry 5 -C - -o "$SRC" "$URL"
SORT="$(command -v gnusort || echo sort)"
# index line k (1-based) = source line number of line k of the shuffled subset; sort by source line
gzip -dc "$IDX" | mawk '{ print $1 "\t" NR }' | LC_ALL=C "$SORT" -t "$(printf '\t')" -k1,1n -S 1G -T . > idx.sorted
set +o pipefail
# stream the source once, emit "k <TAB> BED6" for every wanted line, then restore the shuffled order
gzip -dc "$SRC" \
 | mawk -F'\t' -v OFS='\t' -v F=idx.sorted '
     function next_want() { if ((getline l < F) > 0) { split(l, a, "\t"); want = a[1] + 0; k = a[2] } else want = -1 }
     BEGIN { next_want() }
     { while (FNR == want) { print k, $1, $2, $3, ".", $4, $5; next_want() }
       if (want < 0) exit }' \
 | LC_ALL=C "$SORT" -t "$(printf '\t')" -k1,1n -S 1G -T . | cut -f2- \
 | mawk -v a=a.bed -v b=b.bed '{ if (NR % 2) print > a; else print > b }'
set -o pipefail
rm -f idx.sorted
HA=$(sha256sum < a.bed | cut -c1-64); HB=$(sha256sum < b.bed | cut -c1-64)
gzip -6 -c a.bed > shuf.a.bed.gz & gzip -6 -c b.bed > shuf.b.bed.gz; wait
rm -f a.bed b.bed
if [[ "$HA" == "$EXPECT_A" && "$HB" == "$EXPECT_B" ]]; then
  echo "cfDNA-14M rebuilt: content identical to the paper's files"; ls -l shuf.a.bed.gz shuf.b.bed.gz
else
  echo "ERROR: rebuilt content differs from the paper's files (a: ${HA:0:12}, b: ${HB:0:12})" >&2; exit 1
fi
