# UCSC rmsk table -> BED6+2: chrom start end repName swScore strand repClass repFamily
BEGIN { FS = OFS = "\t" }
{ print $6, $7, $8, $11, $2, $10, $12, $13 }
