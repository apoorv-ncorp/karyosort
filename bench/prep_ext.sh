#!/usr/bin/env bash
# Turn the downloaded public datasets into shuffled, gzip-compressed BED benchmark inputs.
# Shuffling uses a random-key external sort (bounded memory: -S 3G), not `shuf`.
# Usage: bench/prep_ext.sh SRC_DIR OUT_DIR
set -euo pipefail
SRC="$1"; OUT="$2"; mkdir -p "$OUT"
SORT="$(command -v gnusort || echo sort)"
shuffle() {  # stdin BED -> stdout shuffled (deterministic seed)
  mawk -v seed=42 'BEGIN{srand(seed)} {printf "%.12f\t%s\n", rand(), $0}' \
    | LC_ALL=C "$SORT" -t "$(printf '\t')" -k1,1 -S 3G --parallel=8 -T "$OUT" | cut -f2-
}
prep() {  # name, command producing BED on stdout
  local name="$1"; shift
  [[ -s "$OUT/$name.bed.gz" ]] && { echo "$name: exists"; return; }
  echo "$name: preparing"; "$@" | shuffle | gzip -1 > "$OUT/$name.bed.gz.tmp"
  mv "$OUT/$name.bed.gz.tmp" "$OUT/$name.bed.gz"
  echo "$name: $(zcat "$OUT/$name.bed.gz" | wc -l) lines, $(du -h "$OUT/$name.bed.gz" | cut -f1)"
}
prep ccre  cat "$SRC/GRCh38-cCREs.bed"
# rmsk table -> BED6+2: chrom start end repName swScore strand repClass repFamily
prep rmsk  bash -c "zcat '$SRC/rmsk.txt.gz' | mawk -f '$(dirname "$0")/rmsk_to_bed.awk'"
prep snp151common bash -c "zcat '$SRC/snp151Common.txt.gz' | cut -f2-"
prep atac_pbmc10k bash -c "zcat '$SRC/10k_pbmc_ATACv2_nextgem_Chromium_Controller_fragments.tsv.gz' | grep -v '^#'"
printf 'chr%s\n' {1..22} X Y > "$OUT/standard_selection.tsv"
awk 'NR==FNR{L[$1]=$2; next} ($1 in L){print $1"\t"L[$1]}' "$SRC/hg38.chrom.sizes" "$OUT/standard_selection.tsv" > "$OUT/selection.genome"
cp "$SRC/hg38.chrom.sizes" "$OUT/"
ls -la "$OUT"
