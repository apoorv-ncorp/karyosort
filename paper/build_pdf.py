#!/usr/bin/env python3
"""Build the submission PDF from manuscript.md.

  manuscript.md --(markdown-it-py, CommonMark + tables)--> manuscript.submission.html --(headless Edge/Chrome)--> manuscript.pdf

Internal working notes are removed from the submission version:
  * the "Status" / "Naming" blockquote under the title
  * the "Pre-submission checklist" section
Usage:  py -3 paper/build_pdf.py            (Windows; finds msedge.exe or chrome.exe)
        python3 paper/build_pdf.py --browser /usr/bin/chromium
"""
import argparse
import os
import re
import shutil
import subprocess
import sys

from markdown_it import MarkdownIt
from mdit_py_plugins.anchors import anchors_plugin

HERE = os.path.dirname(os.path.abspath(__file__))

CSS = r"""
@page { size: A4; margin: 22mm 20mm 22mm 20mm;
        @bottom-center { content: counter(page) " / " counter(pages); font: 9pt "Times New Roman", serif; color: #444; } }
html { font-family: "Times New Roman", "Liberation Serif", Georgia, serif; font-size: 11pt; line-height: 1.5; color: #000; }
body { margin: 0; }
h1 { font-size: 17pt; line-height: 1.25; margin: 0 0 10pt; text-align: center; }
h2 { font-size: 13pt; margin: 18pt 0 6pt; border-bottom: 0.6pt solid #888; padding-bottom: 2pt; break-after: avoid; }
h3 { font-size: 11.5pt; margin: 12pt 0 4pt; break-after: avoid; }
p { margin: 0 0 7pt; text-align: justify; hyphens: auto; }
ul, ol { margin: 0 0 7pt; padding-left: 18pt; }
li { margin: 1pt 0; }
table { border-collapse: collapse; margin: 6pt 0 10pt; font-size: 9pt; line-height: 1.3; width: 100%; break-inside: auto; }
thead { display: table-header-group; }
tr { break-inside: avoid; }
th, td { border-top: 0.4pt solid #999; border-bottom: 0.4pt solid #999; padding: 2.5pt 4pt; vertical-align: top; text-align: left; }
th { border-top: 1pt solid #000; border-bottom: 0.8pt solid #000; font-weight: bold; }
td:not(:first-child) { font-variant-numeric: tabular-nums; }
code { font-family: "Consolas", "DejaVu Sans Mono", monospace; font-size: 8.8pt; }
pre { font-size: 8.3pt; line-height: 1.3; background: #f6f6f4; border: 0.4pt solid #ccc; padding: 6pt; white-space: pre-wrap; break-inside: avoid; }
img { display: block; max-width: 92%; max-height: 95mm; margin: 6pt auto 2pt; }
p:has(> img) { text-align: center; break-after: avoid; margin-bottom: 0; }
p.caption { font-size: 9.5pt; text-align: left; }
blockquote { margin: 6pt 0; padding: 4pt 10pt; border-left: 2pt solid #999; color: #333; }
hr { border: 0; border-top: 0.4pt solid #bbb; margin: 12pt 0; }
.meta { text-align: center; margin-bottom: 12pt; }
h2#references + ol, h2#references ~ ol { font-size: 9.5pt; line-height: 1.35; }
"""


def strip_internal(md: str) -> str:
    lines = md.splitlines()
    out, skip_quote, skip_section = [], False, False
    for i, ln in enumerate(lines):
        if ln.startswith("> **Status.**"):
            skip_quote = True
        if skip_quote:
            if ln.startswith(">") or ln.strip() == "" and i + 1 < len(lines) and lines[i + 1].startswith(">"):
                continue
            skip_quote = False
        if ln.startswith("## Pre-submission checklist"):
            skip_section = True
        elif skip_section and ln.startswith("## "):
            skip_section = False
        if skip_section:
            continue
        out.append(ln)
    text = "\n".join(out)
    text = re.sub(r"\n---\n\s*$", "\n", text)
    return text


def to_html(md_text: str, title: str) -> str:
    md = MarkdownIt("commonmark", {"html": False, "typographer": False}).enable("table")
    md.use(anchors_plugin, max_level=3)
    body = md.render(md_text)
    body = re.sub(r"<p><em>(Figure \d+\..*?)</em></p>", r'<p class="caption"><em></em></p>', body)
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<title>{title}</title><style>{CSS}</style></head><body>{body}</body></html>"""


def find_browser(explicit):
    cands = [explicit] if explicit else []
    cands += [r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
              r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
              r"C:\Program Files\Google\Chrome\Application\chrome.exe",
              shutil.which("chromium") or "", shutil.which("google-chrome") or "", shutil.which("msedge") or ""]
    for c in cands:
        if c and os.path.exists(c):
            return c
    sys.exit("no Chromium-based browser found; pass --browser")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=os.path.join(HERE, "manuscript.md"))
    ap.add_argument("--out", default=os.path.join(HERE, "manuscript.pdf"))
    ap.add_argument("--browser")
    a = ap.parse_args()
    md = open(a.src, encoding="utf-8").read()
    title = md.splitlines()[0].lstrip("# ").strip()
    html = to_html(strip_internal(md), title)
    # the HTML sits next to the source so relative figure paths resolve
    src_dir = os.path.dirname(os.path.abspath(a.src))
    stem = os.path.splitext(os.path.basename(a.src))[0]
    html_path = os.path.join(src_dir, stem + ".html")
    with open(html_path, "w", encoding="utf-8") as fh:
        fh.write(html)
    browser = find_browser(a.browser)
    profile = os.path.join(HERE, "build", "browser-profile")
    os.makedirs(profile, exist_ok=True)
    out = os.path.abspath(a.out)
    cmd = [browser, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
           f"--user-data-dir={profile}", "--no-pdf-header-footer", "--allow-file-access-from-files",
           f"--print-to-pdf={out}", "file:///" + html_path.replace("\\", "/")]
    if os.path.exists(out):
        os.remove(out)
    subprocess.run(cmd, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=180)
    if not os.path.exists(out):
        sys.exit("PDF was not produced")
    print(f"wrote {out} ({os.path.getsize(out) / 1e6:.2f} MB) from {html_path}")


if __name__ == "__main__":
    main()
