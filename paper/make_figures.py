#!/usr/bin/env python3
"""Regenerate the manuscript figures from the benchmark result files in ../bench/.

Usage: python paper/make_figures.py        (writes paper/figures/fig*.png and .pdf)
"""
import os
import re
import statistics

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
BENCH = os.path.join(HERE, "..", "bench")
FIG = os.path.join(HERE, "figures")
os.makedirs(FIG, exist_ok=True)

# reference palette (dataviz skill): slot 1 blue highlights our method, others recede in grey
BLUE, ORANGE, AQUA, YELLOW, MAGENTA = "#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4"
GREY, INK, INK2, GRID = "#a3a29c", "#0b0b0b", "#52514e", "#e6e5e0"
plt.rcParams.update({
    "font.size": 9, "axes.edgecolor": INK2, "axes.labelcolor": INK, "xtick.color": INK2, "ytick.color": INK2,
    "axes.spines.top": False, "axes.spines.right": False, "axes.grid": True, "grid.color": GRID,
    "grid.linewidth": 0.6, "axes.axisbelow": True, "savefig.dpi": 200, "savefig.bbox": "tight",
})


def table(path):
    rows = []
    for line in open(path, encoding="utf-8"):
        if line.startswith("|") and not line.startswith("|---"):
            rows.append([c.strip() for c in line.strip().strip("|").split("|")])
    return rows[0], rows[1:]


def save(fig, name):
    for ext in ("png", "pdf"):
        fig.savefig(os.path.join(FIG, f"{name}.{ext}"))
    plt.close(fig)


# ---- Fig 1: end-to-end wall time (selection order) ------------------------------------------
LABEL = {
    "pdf_baseline": "decorate–sort–undecorate script", "gnu_tuned": "GNU sort 9.7, tuned",
    "uutils_tuned": "uutils sort 0.8, tuned", "bash_bucket": "partition + GNU sort (fallback)",
    "polars": "Polars 2.1", "numpy_argsort": "packed key + NumPy argsort",
    "KaryoSort": "KaryoSort", "KaryoSort_external_512M": "KaryoSort, 512 MB budget", "bedtools_sort_g": "bedtools sort -g †",
}
# cfDNA-14M (public plasma cfDNA, Snyder IH02 via FinaleDB), Table 1 of bench/results_cfdna14m.md
data = [("decorate–sort–undecorate script", 13.69), ("GNU sort 9.7, tuned", 8.07), ("uutils sort 0.8, tuned", 8.10),
        ("bedtools sort -g †", 15.83), ("Polars 2.1", 2.61), ("packed key + NumPy argsort", 2.93),
        ("partition + GNU sort (fallback)", 5.54), ("KaryoSort-py", 1.03), ("KaryoSort-py, 1 thread", 2.31),
        ("KaryoSort-C", 0.58), ("KaryoSort-Rust", 0.57), ("KaryoSort-py, 512 MB budget", 1.80)]
data.sort(key=lambda x: x[1], reverse=True)
fig, ax = plt.subplots(figsize=(5.2, 3.6))
ys = range(len(data))
ax.barh(ys, [d[1] for d in data], height=0.62, color=[BLUE if d[0].startswith("KaryoSort") else GREY for d in data])
for y, (n, t) in zip(ys, data):
    ax.text(t + 0.25, y, f"{t:.2f} s", va="center", fontsize=8, color=INK)
ax.set_yticks(list(ys), [d[0] for d in data])
ax.set_xlabel("wall time (s), median of 3, cfDNA-14M (13.84 M lines), 24 threads")
ax.grid(axis="y", visible=False)
ax.set_xlim(0, max(d[1] for d in data) * 1.15)
fig.text(0.01, -0.04, "† orders by (chrom, start) only; does not meet the specification", fontsize=7, color=INK2)
save(fig, "fig1_end_to_end")

# ---- Fig 2: where the time goes (KaryoSort stages vs I/O floors) -----------------------------------
# cfDNA-14M, median in-process run (bench/results_cfdna14m_raw.log)
stages = [("decompress + parse", 0.507, BLUE), ("bucket + scatter", 0.080, AQUA),
          ("sort", 0.024, MAGENTA), ("gather + write + flush", 0.255, ORANGE)]
fig, ax = plt.subplots(figsize=(5.2, 1.7))
left = 0.0
for name, w, c in stages:
    ax.barh(1, w, left=left, height=0.5, color=c, edgecolor="white", linewidth=1.5, label=name)
    left += w
floor = [("start-up + decompress only", 0.28, BLUE), ("write only", 0.09, ORANGE)]
left = 0.0
for name, w, c in floor:
    ax.barh(0, w, left=left, height=0.5, color=c, edgecolor="white", linewidth=1.5, alpha=0.55)
    left += w
ax.set_yticks([0, 1], ["I/O floor\n(incl. start-up)", "KaryoSort-py\n(in-process)"])
ax.set_xlabel("seconds (cfDNA-14M, 24 threads)")
ax.grid(axis="y", visible=False)
ax.legend(ncol=3, fontsize=7, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 1.55))
save(fig, "fig4_stages")

# ---- Fig 3: scaling with N (three KaryoSort implementations, grit, GNU) -----------------------------
VIOLET = "#6250d6"
lines_m = [14, 28, 56, 112]
SCALE = {  # bench/results_scaling_native.md (112 M: two runs -> plotted as min with a bar to max)
    "KaryoSort-C": ([0.92, 1.30, 2.06, (4.29, 14.67)], BLUE, "o"),
    "KaryoSort-Rust": ([1.12, 1.16, 2.00, (9.65, 11.87)], VIOLET, "s"),
    "KaryoSort-py": ([1.21, 1.50, 2.99, (11.16, 11.52)], AQUA, "^"),
    "grit 0.1.1": ([4.90, 9.33, 18.65, None], ORANGE, "D"),
    "GNU sort 9.7 (tuned)": ([8.73, 20.77, 41.80, 90.85], GREY, "v"),
}
fig, ax = plt.subplots(figsize=(4.6, 3.3))
for name, (vals, col, mk) in SCALE.items():
    xs, ys, lo, hi = [], [], [], []
    for n, v in zip(lines_m, vals):
        if v is None:
            continue
        a, b = (v if isinstance(v, tuple) else (v, v))
        xs.append(n); ys.append(a); lo.append(0); hi.append(b - a)
    ax.errorbar(xs, ys, yerr=[lo, hi], fmt="-" + mk, color=col, lw=2, ms=5, capsize=2, label=name)
ax.annotate("grit aborted\n(11 GiB limit)", (112, 30), fontsize=7, color=ORANGE, ha="center")
ax.set_xscale("log", base=2)
ax.set_yscale("log")
ax.set_xticks(lines_m, ["14 M", "28 M", "56 M", "112 M"])
ax.set_xlabel("input lines (synthetic, selection order, from .gz)")
ax.set_ylabel("wall time (s)")
ax.set_ylim(0.6, 200)
ax.legend(frameon=False, fontsize=7, loc="upper left")
save(fig, "fig3_scaling")

# ---- Fig 6: five datasets, task A (selection order from .gz) ------------------------------------
DS = {  # bench/results_datasets.md; None = failed / declined
    "cCREs (1.06 M)": {"KaryoSort-C": 0.20, "KaryoSort-Rust": 0.20, "KaryoSort-py": 0.60, "grit": 0.50, "GNU sort": 0.70,
                       "bedtk": 0.70, "gsort": 1.10, "bedtools": 1.40},
    "RepeatMasker (5.7 M)": {"KaryoSort-C": 0.50, "KaryoSort-Rust": 0.50, "KaryoSort-py": 0.80, "grit": 2.40, "GNU sort": 3.50,
                             "bedtk": 3.60, "gsort": 6.21, "bedtools": 9.11},
    "cfDNA-14M (13.8 M)": {"KaryoSort-C": 0.65, "KaryoSort-Rust": 0.57, "KaryoSort-py": 1.06, "grit": 4.38, "GNU sort": 8.10,
                           "bedtk": 7.88, "gsort": 14.23, "bedtools": 15.73},
    "dbSNP (15.2 M, 6.4 GB)": {"KaryoSort-C": 24.96, "KaryoSort-Rust": 30.45, "KaryoSort-py": 23.35, "grit": None,
                               "GNU sort": 64.08, "bedtk": 44.05, "gsort": 53.26, "bedtools": None},
}
COL = {"KaryoSort-C": BLUE, "KaryoSort-Rust": VIOLET, "KaryoSort-py": AQUA, "grit": ORANGE}
fig, axes = plt.subplots(1, 4, figsize=(9.6, 2.9))
for ax, (title, d) in zip(axes, DS.items()):
    names = list(d)[::-1]
    vals = [d[n] for n in names]
    top = max(v for v in vals if v)
    ax.barh(range(len(names)), [v or 0 for v in vals], height=0.65,
            color=[COL.get(n, GREY) for n in names])
    for y, v in enumerate(vals):
        ax.text((v or 0) + top * 0.02, y, f"{v:.2f}" if v else "failed", va="center", fontsize=6.5,
                color=INK if v else "#a33")
    ax.set_yticks(range(len(names)), names, fontsize=7)
    ax.set_xlim(0, top * 1.3)
    ax.set_title(title, fontsize=8)
    ax.grid(axis="y", visible=False)
    ax.tick_params(axis="x", labelsize=7)
axes[0].set_xlabel("wall time (s)", fontsize=7)
fig.tight_layout()
save(fig, "fig2_datasets")

# ---- Fig 4: bucketing ablation ----------------------------------------------------------------
_, rows = table(os.path.join(BENCH, "results_ablation.md"))
datasets = ["real", "uniform", "clustered", "adversarial"]
variants = [("ks", "count-weighted prior + prior fine level (KaryoSort)", BLUE),
            ("kary+radix", "count-weighted prior + radix", AQUA),
            ("equal+prior", "equal buckets per chromosome + prior fine level", YELLOW),
            ("msd-radix", "MSD radix on key bits", ORANGE)]
val = {(r[0], r[1].split(" ")[0]): float(r[7]) for r in rows}
# cfDNA-14M (bench/results_cfdna14m_raw.log, ablation)
val.update({("real", "ks"): 0.073, ("real", "kary+radix"): 0.065, ("real", "equal+prior"): 0.072, ("real", "msd-radix"): 0.079})
fig, ax = plt.subplots(figsize=(5.2, 2.8))
w = 0.2
for i, (k, lab, col) in enumerate(variants):
    xs = [j + (i - 1.5) * w for j in range(len(datasets))]
    ax.bar(xs, [val[(d, k)] for d in datasets], width=w * 0.9, color=col, label=lab)
ax.set_xticks(range(len(datasets)), ["cfDNA-14M\nχ²=0.08", "uniform\nχ²=0.05", "clustered\nχ²=0.11", "adversarial\nχ²=10"])
ax.set_ylabel("bucket + sort time (s)")
ax.grid(axis="x", visible=False)
ax.legend(frameon=False, fontsize=7, loc="upper left")
save(fig, "fig5_ablation")

# ---- Fig 5: thread scaling --------------------------------------------------------------------
th = [1, 2, 4, 8, 16, 24]
tt = [2.05, 1.82, 1.17, 0.92, 0.87, 0.89]  # cfDNA-14M
fig, ax = plt.subplots(figsize=(3.6, 2.6))
ax.plot(th, tt, "-o", color=BLUE, lw=2, ms=5)
ax.axhline(8.07, color=GREY, lw=1.5, ls="--")
ax.text(1.05, 7.5, "GNU sort, 24 threads (8.07 s)", fontsize=7, color=INK2)
ax.set_xscale("log", base=2)
ax.set_xticks(th, [str(t) for t in th])
ax.set_ylim(0, 10)
ax.set_xlabel("KaryoSort-py threads")
ax.set_ylabel("wall time (s)")
save(fig, "fig6_threads")
print("figures written to", FIG)
