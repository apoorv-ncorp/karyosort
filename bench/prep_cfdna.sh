#!/usr/bin/env bash
# Builds cfDNA-14M, the public cell-free DNA benchmark dataset:
#   source : plasma cfDNA of a healthy donor, sample IH02 of Snyder et al. (2016), GEO GSE71378,
#            SRA SRR2130051 (single-stranded library); hg38 fragments as processed by FinaleDB
#            (entry EE86275; Zheng et al. 2021). Columns: chrom, start, end, MAPQ, strand.
#   subset : a seeded Bernoulli sample of the 456.7 M fragments, shuffled, cut to 13,835,737 lines,
#            written as BED6 (chrom, start, end, ".", MAPQ, strand) and split alternately into two
#            gzip files, shuf.a.bed.gz and shuf.b.bed.gz (gzip -6), like two sequencing runs.
# Usage: bench/prep_cfdna.sh OUTDIR        (needs curl, mawk, GNU sort, gzip; about 2.6 GB download)
set -euo pipefail
D="$1"; mkdir -p "$D"; cd "$D"
URL=https://s3.us-east-2.amazonaws.com/finaledb.epifluidlab.cchmc.org/entries/EE86275/hg38/EE86275.hg38.frag.tsv.bgz
SRC=EE86275.hg38.frag.tsv.bgz
N=13835737
[ -s "$SRC" ] || curl -sS --retry 5 -C - -o "$SRC" "$URL"
SORT="$(command -v gnusort || echo sort)"
# `head` closes the pipe early, so pipefail is switched off for this pipeline
set +o pipefail
# sample with probability 0.0322 (about 14.7 M lines), then shuffle by a seeded random key and keep N
gzip -dc "$SRC" \
 | mawk -F'\t' -v OFS='\t' 'BEGIN{srand(20161231)} rand() < 0.0322 {printf "%.12f\t%s\t%s\t%s\t.\t%s\t%s\n", rand(), $1, $2, $3, $4, $5}' \
 | LC_ALL=C "$SORT" -t "$(printf '\t')" -k1,1 -S 2G --parallel="$(nproc)" -T "$D" \
 | head -n "$N" | cut -f2- \
 | mawk -v a="$D/a.bed" -v b="$D/b.bed" '{ if (NR % 2) print > a; else print > b }'
set -o pipefail
[ "$(cat a.bed b.bed | wc -l)" -eq "$N" ] || { echo "prep_cfdna: expected $N lines" >&2; exit 1; }
gzip -6 -c a.bed > shuf.a.bed.gz & gzip -6 -c b.bed > shuf.b.bed.gz; wait
rm -f a.bed b.bed
ls -l shuf.a.bed.gz shuf.b.bed.gz
