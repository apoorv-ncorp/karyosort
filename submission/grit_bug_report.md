# grit bug report: `grit sort` corrupts output on inputs larger than 4 GiB

**Filed 2026-12-24: https://github.com/manish59/grit/issues/3**

Prepared 2026-12-24. File it at https://github.com/manish59/grit/issues/new?template=bug_report.yml
(the repository accepts only template issues; blank issues and Discussions are disabled).

## Duplicate check (done 2026-12-24)
- Issues: the repository has none, open or closed. Its only two items are merged PRs:
  - #1 "perf: reduce memory usage from 12MB to 5MB in streaming mode";
  - #2 "feat: add Python bindings (pygrit) with PyO3 + maturin".
- Searches for "4GB", "corrupt" and "large file": no relevant results.
- Commits up to `main`@5f59a85 (2026-03-03): none mention offsets, overflow, u32/u64 or large files.
- Discussions: not enabled.

**Not yet reported or fixed.**

## What we verified (2026-12-22)
- **Versions:** grit 0.1.1 from crates.io (`grit-genomics`) and from `main`@5f59a85 behave the same. With or without `ulimit -v`, each run gives the same output.
- **dbSNP:** the pre-filtered file (6,093,377,352 bytes, 14,423,132 lines) gives 18,669,969 output lines. 594,758 of them have fewer than 3 fields, e.g. `-pop` and `maf-5-some-pop`.
- **Threshold:** the corruption starts exactly at 2^32 bytes.

| input | bytes | lines in | lines out | broken lines |
|---|---:|---:|---:|---:|
| dbSNP prefix | 4,289,999,898 | 10,154,896 | 10,154,896 | 0 |
| dbSNP prefix | 4,299,999,889 | 10,178,564 | 10,190,446 | 1,731 |
| dbSNP prefix | 4,399,999,727 | 10,415,550 | 10,663,598 | 35,078 |
| synthetic BED3 | 4,199,999,980 | 171,569,718 | 171,569,718 | 0 |
| synthetic BED3 | 4,399,999,985 | 179,739,721 | 183,856,131 | 5,943,635 |

**Root cause** (from the source at 5f59a85): in `src/commands/fast_sort.rs`, `SortEntry` stores the byte offset of each line as `line_start: u32` (line 51). `parse_entries_sequential` (line 445) and `parse_entries_parallel` (line 478) fill it with `line_start as u32`, which silently truncates offsets ≥ 2^32. At output, `entry.line_start as usize` (lines 184/191 for mmap input, 247/254 for buffered input) then points 4 GiB too early. grit writes `line_len` bytes from the wrong place, which is a fragment that spans line boundaries. That explains why the output has *more* lines than the input, and why the fragments are pieces of other lines. The truncated offset is also the stable tie-break key (line 497, and the radix passes from line 578), so tie order is wrong above 4 GiB as well.

---

## Form fields: copy into the template

**Title:** `[Bug]: grit sort writes corrupted, extra lines when the input file is larger than 4 GiB (u32 line offset overflow)`

**GRIT Version:** `grit 0.1.1` (crates.io `grit-genomics` 0.1.1; also reproduced on main @ 5f59a85)

**Operating System:** Linux (Ubuntu/Debian)

**Rust Version:** `rustc 1.99.1 (58cf8f9c3 2026-10-13)`

**Installation Method:** cargo install

**Bug Description:**
```
`grit sort` produces corrupted output when the input file is larger than 4 GiB
(2^32 = 4,294,967,296 bytes). The output has more lines than the input, and many
output lines are fragments of other lines (e.g. `chr15<TAB>81144`, `-pop`).
There is no error or warning, and the exit status is 0.

Inputs up to 4.29 GB sort correctly; the corruption starts as soon as the file
crosses 2^32 bytes and grows with the amount of data past that point. The result
is the same on every run, with or without a memory limit, on 0.1.1 and on main @ 5f59a85.

Likely cause: `SortEntry.line_start` in src/commands/fast_sort.rs is a u32, and it is
filled with `line_start as u32` (lines 445 and 478), which truncates byte offsets
>= 2^32. At output, `entry.line_start as usize` (lines 184/191, 247/254) then points
4 GiB too early, so `line_len` bytes are copied from the wrong place. The same
truncated value is the stable tie-break key, so tie order is also wrong above 4 GiB.
```

**Steps to Reproduce:**
````
Needs about 9 GB of free disk. Do not use a RAM-backed /tmp.

1. Generate a synthetic BED3 file just above 4 GiB (gawk; any awk shows the bug, but
   the exact counts below are with gawk):

   awk -v B=4400000000 'BEGIN { srand(7); n = 0
     while (1) { s = int(rand() * 2e8)
       l = sprintf("chr%d\t%d\t%d\n", 1 + int(rand() * 22), s, s + 100 + int(rand() * 400))
       n += length(l); if (n >= B) break; printf "%s", l } }' > above4G.bed

2. Sort it and count lines:

   grit sort -i above4G.bed > out.bed
   wc -l above4G.bed out.bed
   awk -F'\t' 'NF < 3' out.bed | wc -l      # lines that are fragments

3. Control: the same command with B=4200000000 (below 2^32) gives correct output.

A script that does both runs is attached (grit_4gib_check.sh).
````

**Expected Behavior:**
```
The output has exactly as many lines as the input (179,739,721) and the same set of
lines, sorted by (chrom, start, end), with no broken lines. This is what grit
produces for the 4.2 GB control file.
```

**Actual Behavior:**
```
input 4199999980 bytes (< 2^32): 171569718 lines in, 171569718 lines out, 0 lines with < 3 fields
input 4399999985 bytes (> 2^32): 179739721 lines in, 183856131 lines out, 5943635 lines with < 3 fields
  e.g. output line 2: [chr15	81144]
  e.g. output line 35: [chr1	11858974]
  e.g. output line 67: [41	160560846]

Real data shows the same: UCSC hg38 snp151Common (bin column removed, filtered to
chr1-22,X,Y; 6.09 GB, 14,423,132 lines) gives 18,669,969 output lines, 594,758 of
them fragments such as `-pop` and `maf-5-some-pop`. Prefixes of that file are correct
up to 4.29 GB and corrupt from 4.30 GB.

No error message, exit status 0.
```

**bedtools Comparison:** (optional)
```
Not run here: bedtools sort needs more memory than this machine has for this input.
On the 6.09 GB dbSNP file, GNU sort (`LC_ALL=C sort -t$'\t' -k1,1 -k2,2n -k3,3n -s`)
gives correct output, with 14,423,132 lines in and 14,423,132 out.
```

**Additional Context:**
```
- Hardware: Intel Core Ultra 9 275HX (24 cores), 15 GB RAM visible, Ubuntu 26.04 under WSL2, ext4.
- Found while benchmarking BED sorters (KaryoSort, https://github.com/apoorv-ncorp/karyosort).
- Possible fixes:
  (a) make `line_start` a u64 (SortEntry grows from 20 to 24 bytes, and the
      line_start radix passes cover 8 bytes; constant high bytes can be skipped as
      `radix_pass_line_start` already does);
  (b) store a u32 line *index* instead of a byte offset and keep the offsets in the
      existing `line_offsets` Vec<(usize, usize)>; this works up to 2^32 lines;
  (c) at minimum, check `data.len() > u32::MAX as usize` and fail with an error
      instead of writing corrupted output.
- The buffered/stdin path (`sort_buffered`) uses the same SortEntry, so it is
  probably affected too for > 4 GiB of input; not tested.
```

**Checklist:**
- [x] I have searched existing issues for duplicates
- [x] I am using the latest version of GRIT
- [x] I can provide sample data to reproduce the issue

**Attachment:** `bench/grit_4gib_check.sh`. GitHub accepts only some file types, so either rename it to `grit_4gib_check.txt` or paste it into a code block.
