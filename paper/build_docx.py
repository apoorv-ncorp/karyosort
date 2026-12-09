#!/usr/bin/env python3
"""Convert the manuscript Markdown (the subset used in paper/manuscript.md) to a Word .docx.

Usage:  py -3 paper/build_docx.py --src submission/biorxiv/KaryoSort_preprint.md --out submission/biorxiv/KaryoSort_preprint.docx

Handles: headings (#, ##, ###), paragraphs, **bold**, *italic*, `code`, nested bullet lists,
numbered lists, pipe tables, images with an italic caption line, fenced code blocks and
indented display equations. Placeholders written as ‹…› are highlighted in yellow so they are
easy to find and fill in. "Supplementary Table S1" is placed in a landscape section.
"""
import argparse
import pathlib
import re

from docx import Document
from docx.enum.section import WD_ORIENT
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH, WD_COLOR_INDEX
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Inches, Pt, RGBColor

BODY_FONT, CODE_FONT = "Calibri", "Consolas"
INLINE = re.compile(r"(`[^`]+`|\*\*.+?\*\*|(?<![\w*])\*(?!\s)[^*]+?\*(?![\w*])|‹[^›]*›)")
ESC_STAR = ""


def set_cell_shading(cell, hex_fill):
    tcPr = cell._tc.get_or_add_tcPr()
    shd = OxmlElement("w:shd")
    shd.set(qn("w:val"), "clear")
    shd.set(qn("w:color"), "auto")
    shd.set(qn("w:fill"), hex_fill)
    tcPr.append(shd)


def add_runs(par, text, size=None, bold=False, italic=False):
    text = text.replace("\\*", ESC_STAR).replace("\\|", "|")
    for tok in INLINE.split(text):
        if not tok:
            continue
        b, i, code, hl = bold, italic, False, False
        if tok.startswith("**") and tok.endswith("**") and len(tok) > 4:
            add_runs(par, tok[2:-2], size, True, italic)
            continue
        if tok.startswith("`") and tok.endswith("`"):
            tok, code = tok[1:-1], True
        elif tok.startswith("*") and tok.endswith("*") and len(tok) > 2:
            add_runs(par, tok[1:-1], size, bold, True)
            continue
        elif tok.startswith("‹"):
            hl = True
        run = par.add_run(tok.replace(ESC_STAR, "*"))
        run.bold, run.italic = b or None, i or None
        if code:
            run.font.name = CODE_FONT
            run._element.rPr.rFonts.set(qn("w:eastAsia"), CODE_FONT)
            run.font.size = Pt((size or 11) - 1.5)
            run.font.color.rgb = RGBColor(0x30, 0x30, 0x30)
        elif size:
            run.font.size = Pt(size)
        if hl:
            run.font.highlight_color = WD_COLOR_INDEX.YELLOW


def add_page_number_footer(section):
    p = section.footer.paragraphs[0]
    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run = p.add_run()
    for kind, text in (("begin", None), (None, "PAGE"), ("end", None)):
        if kind:
            el = OxmlElement("w:fldChar")
            el.set(qn("w:fldCharType"), kind)
        else:
            el = OxmlElement("w:instrText")
            el.set(qn("xml:space"), "preserve")
            el.text = text
        run._r.append(el)


def new_section(doc, landscape):
    sec = doc.add_section()
    w, h = sec.page_width, sec.page_height
    if landscape != (w > h):
        sec.page_width, sec.page_height = h, w
    sec.orientation = WD_ORIENT.LANDSCAPE if landscape else WD_ORIENT.PORTRAIT
    return sec


def text_width(doc):
    sec = doc.sections[-1]
    return sec.page_width - sec.left_margin - sec.right_margin


def add_table(doc, rows):
    header, align_row, body = rows[0], rows[1], rows[2:]
    ncol = len(header)
    aligns = []
    for c in align_row:
        c = c.strip()
        aligns.append(WD_ALIGN_PARAGRAPH.RIGHT if c.endswith(":") and not c.startswith(":")
                      else WD_ALIGN_PARAGRAPH.CENTER if c.startswith(":") and c.endswith(":")
                      else WD_ALIGN_PARAGRAPH.LEFT)
    size = 9 if ncol <= 5 else 8 if ncol <= 8 else 7
    table = doc.add_table(rows=1 + len(body), cols=ncol)
    table.style = "Table Grid"
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    # column widths proportional to content length, within the text width
    lens = [max(6, max(len(r[k]) if k < len(r) else 0 for r in [header] + body)) for k in range(ncol)]
    lens = [min(l, 60) for l in lens]
    total = text_width(doc)
    widths = [int(total * l / sum(lens)) for l in lens]
    for r_i, cells in enumerate([header] + body):
        for k in range(ncol):
            cell = table.rows[r_i].cells[k]
            cell.width = widths[k]
            par = cell.paragraphs[0]
            par.paragraph_format.space_after = Pt(0)
            par.alignment = aligns[k] if k < len(aligns) else WD_ALIGN_PARAGRAPH.LEFT
            add_runs(par, cells[k].strip() if k < len(cells) else "", size=size, bold=(r_i == 0))
            if r_i == 0:
                set_cell_shading(cell, "E8EEF7")
    # repeat header row on page breaks
    trPr = table.rows[0]._tr.get_or_add_trPr()
    el = OxmlElement("w:tblHeader")
    el.set(qn("w:val"), "true")
    trPr.append(el)
    doc.add_paragraph().paragraph_format.space_after = Pt(2)


def split_row(line):
    line = line.strip().replace("\\|", "")
    return [c.replace("", "|") for c in line.strip("|").split("|")]


def build(src: pathlib.Path, out: pathlib.Path):
    doc = Document()
    sec = doc.sections[0]
    sec.page_width, sec.page_height = Inches(8.27), Inches(11.69)  # A4
    for s in doc.sections:
        s.left_margin = s.right_margin = s.top_margin = s.bottom_margin = Inches(1)
    st = doc.styles["Normal"]
    st.font.name, st.font.size = BODY_FONT, Pt(11)
    st.element.rPr.rFonts.set(qn("w:eastAsia"), BODY_FONT)
    st.paragraph_format.space_after = Pt(6)
    st.paragraph_format.line_spacing = 1.15
    for name, size in (("Title", 18), ("Heading 1", 15), ("Heading 2", 13), ("Heading 3", 11.5)):
        hs = doc.styles[name]
        hs.font.name, hs.font.size, hs.font.bold = BODY_FONT, Pt(size), True
        hs.font.color.rgb = RGBColor(0x1F, 0x3A, 0x5F)
        rf = hs.element.rPr.rFonts
        for att in ("w:ascii", "w:hAnsi", "w:eastAsia", "w:cs"):
            rf.set(qn(att), BODY_FONT)
        for att in ("w:asciiTheme", "w:hAnsiTheme", "w:eastAsiaTheme", "w:cstheme"):
            if rf.get(qn(att)) is not None:
                del rf.attrib[qn(att)]
        hs.paragraph_format.space_before = Pt(14 if name != "Heading 3" else 10)
        hs.paragraph_format.space_after = Pt(6)
        hs.paragraph_format.keep_with_next = True
    add_page_number_footer(doc.sections[0])

    lines = src.read_text(encoding="utf-8").splitlines()
    base = src.parent
    i, landscape = 0, False
    while i < len(lines):
        line = lines[i]
        s = line.rstrip()
        if not s or s == "---":
            i += 1
            continue
        if s.startswith("```"):
            i += 1
            code = []
            while i < len(lines) and not lines[i].startswith("```"):
                code.append(lines[i])
                i += 1
            i += 1
            for c in code:
                p = doc.add_paragraph()
                p.paragraph_format.space_after = Pt(0)
                p.paragraph_format.left_indent = Inches(0.2)
                r = p.add_run(c)
                r.font.name, r.font.size = CODE_FONT, Pt(8.5)
            doc.add_paragraph().paragraph_format.space_after = Pt(2)
            continue
        m = re.match(r"^(#{1,3}) (.*)", s)
        if m:
            level, title = len(m.group(1)), m.group(2)
            want_land = title.startswith("Supplementary Table S1")
            if want_land != landscape and (want_land or level <= 2):
                sec = new_section(doc, want_land)
                add_page_number_footer(sec)
                landscape = want_land
            if level == 1:
                p = doc.add_paragraph(style="Title")
                add_runs(p, title)
            else:
                p = doc.add_heading(level=level - 1)
                add_runs(p, title)
            i += 1
            continue
        if s.startswith("|"):
            rows = []
            while i < len(lines) and lines[i].strip().startswith("|"):
                rows.append(split_row(lines[i]))
                i += 1
            add_table(doc, rows)
            continue
        m = re.match(r"^!\[[^\]]*\]\(([^)]+)\)", s)
        if m:
            img = (base / m.group(1)).resolve()
            p = doc.add_paragraph()
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            p.paragraph_format.keep_with_next = True
            p.add_run().add_picture(str(img), width=min(Inches(6.2), text_width(doc)))
            i += 1
            continue
        m = re.match(r"^(\s*)([-*]|\d+\.) (.*)", line)
        if m:
            indent = len(m.group(1).replace("\t", "  ")) // 2
            marker, body = m.group(2), m.group(3)
            if marker in "-*":
                style = ["List Bullet", "List Bullet 2", "List Bullet 3"][min(indent, 2)]
                p = doc.add_paragraph(style=style)
                add_runs(p, body)
            else:
                p = doc.add_paragraph()
                p.paragraph_format.left_indent = Inches(0.3 + 0.25 * indent)
                p.paragraph_format.first_line_indent = Inches(-0.25)
                add_runs(p, f"{marker} {body}")
            p.paragraph_format.space_after = Pt(2)
            i += 1
            continue
        if line.startswith("  ") and not line.startswith("   -"):
            p = doc.add_paragraph()
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            add_runs(p, s.strip())
            i += 1
            continue
        # ordinary paragraph: join soft-wrapped lines
        para = [s]
        i += 1
        while i < len(lines) and lines[i].strip() and not re.match(r"^(\s*([-*]|\d+\.) |#|\||!\[|```|---)", lines[i]):
            para.append(lines[i].strip())
            i += 1
        p = doc.add_paragraph()
        text = " ".join(para)
        if re.match(r"^\*Figure \d", text):
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            add_runs(p, text, size=9.5)
        else:
            add_runs(p, text)
    doc.core_properties.title = lines[0].lstrip("# ").strip()
    doc.core_properties.author = "Apoorv Singh"
    out.parent.mkdir(parents=True, exist_ok=True)
    doc.save(out)
    print("wrote", out)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True, type=pathlib.Path)
    ap.add_argument("--out", required=True, type=pathlib.Path)
    a = ap.parse_args()
    build(a.src, a.out)
