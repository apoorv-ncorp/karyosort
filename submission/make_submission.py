#!/usr/bin/env python3
"""Build every submission document from its Markdown source.

  paper/manuscript.md                       -> paper/manuscript.pdf                 (BMC Bioinformatics, Software)
  paper/manuscript.md (preprint variant)    -> submission/biorxiv/KaryoSort_preprint.docx and .pdf
  submission/bioinformatics_app_note/application_note.md -> .../KaryoSort_application_note.pdf
  submission/joss/paper.md                  -> submission/joss/paper_preview.pdf   (preview only; JOSS builds its own)
  submission/*/cover_letter*.md             -> matching .pdf

Usage (Windows, needs Edge/Chrome; see paper/build_pdf.py):  py -3 submission/make_submission.py
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
BUILD = ROOT / "paper" / "build_pdf.py"


def pdf(src: pathlib.Path, out: pathlib.Path) -> None:
    subprocess.run([sys.executable, str(BUILD), "--src", str(src), "--out", str(out)], check=True)


def preprint_md() -> pathlib.Path:
    s = (ROOT / "paper" / "manuscript.md").read_text(encoding="utf-8")
    # drop the article-type paragraph; mark as preprint; point figures at paper/figures
    s = re.sub(r"\*\*Article type\.\*\*.*?\n\n", "", s, count=1, flags=re.S)
    # drop internal notes: the status/naming block quote and the pre-submission checklist
    s = re.sub(r"\n(> .*\n|>\n)+", "\n", s, count=1)
    s = re.sub(r"\n## Pre-submission checklist\n.*\Z", "\n", s, flags=re.S)
    s = s.replace("### Use of AI tools\n‹Review and keep or adapt; journals require an accurate disclosure.›\n\n", "### Use of AI tools\n")
    s = s.replace("\\* Corresponding author: apoorvsb@hotmail.com\n",
                  "\\* Corresponding author: apoorvsb@hotmail.com\n\n*Preprint, not peer reviewed.*\n", 1)
    s = s.replace("### Acknowledgements\n‹Optional.›\n\n", "")
    s = s.replace("](figures/", "](../../paper/figures/")
    out = ROOT / "submission" / "biorxiv" / "KaryoSort_preprint.md"
    out.write_text(s, encoding="utf-8")
    return out


def jossify(src: pathlib.Path) -> pathlib.Path:
    """Preview of the JOSS paper: drop YAML front matter, render citations as plain keys."""
    s = src.read_text(encoding="utf-8")
    meta, body = s.split("---", 2)[1:]
    title = re.search(r"^title:\s*['\"]?(.*?)['\"]?\s*$", meta, re.M).group(1)
    body = re.sub(r"\[@([^\]]+)\]", lambda m: "[" + m.group(1).replace("@", "") + "]", body)
    out = src.with_name("paper_preview.md")
    out.write_text(f"# {title}\n\nApoorv Singh (IIT Roorkee) — JOSS paper preview; the journal renders the final version.\n{body}",
                   encoding="utf-8")
    return out


if __name__ == "__main__":
    pdf(ROOT / "paper" / "manuscript.md", ROOT / "paper" / "manuscript.pdf")
    pre = preprint_md()
    subprocess.run([sys.executable, str(ROOT / "paper" / "build_docx.py"), "--src", str(pre),
                    "--out", str(ROOT / "submission" / "biorxiv" / "KaryoSort_preprint.docx")], check=True)
    pdf(pre, ROOT / "submission" / "biorxiv" / "KaryoSort_preprint.pdf")
    an = ROOT / "submission" / "bioinformatics_app_note" / "application_note.md"
    if an.exists():
        pdf(an, an.with_name("KaryoSort_application_note.pdf"))
    jp = ROOT / "submission" / "joss" / "paper.md"
    if jp.exists():
        pdf(jossify(jp), jp.with_name("paper_preview.pdf"))
    for cl in sorted((ROOT / "submission").glob("*/cover_letter*.md")):
        pdf(cl, cl.with_suffix(".pdf"))
    print("all submission PDFs built")
