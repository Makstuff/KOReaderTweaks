# -*- coding: utf-8 -*-
"""
Makstuff EPUB Auto-Polish — Calibre FileTypePlugin.

Runs automatically whenever an EPUB is imported into Calibre:
  1. Fixes stretched SVG covers/illustrations (preserveAspectRatio="none" -> "xMidYMid meet").
  2. Removes unused CSS rules (via Calibre's polish engine).
  3. Resets non-zero text-indent on .titlepage rules so title pages stay centered.
  4. Removes unreferenced/orphaned image files safely.
  5. Vertically centers & proportionally fits single-image title pages (CREngine-safe CSS table).
  6. Vertically centers simple text-only title pages (CREngine-safe CSS table).

Never modifies the original file on error; returns the untouched EPUB if anything fails.
"""

import io
import os
import re
import shutil

from calibre.customize import FileTypePlugin


def _replace_body_inner(raw, new_inner, body_attrs=None):
    def repl(m):
        attrs = body_attrs if body_attrs is not None else m.group(1)
        return "<body{}>\n{}\n</body>".format(attrs, new_inner)
    out, n = re.subn(r"<body([^>]*)>.*?</body>", repl, raw, count=1, flags=re.S | re.I)
    return out if n == 1 else raw


def _get_img_size(container, html_name, src):
    try:
        from PIL import Image
        img_name = container.href_to_name(src, html_name)
        data = container.raw_data(img_name, decode=False)
        im = Image.open(io.BytesIO(data))
        return im.size
    except Exception:
        return None


def _make_single_img_page(src, anchor="", is_portrait=True):
    if is_portrait:
        img_style = "height: 92vh; width: auto; max-width: 100%; max-height: 92vh; display: inline-block;"
    else:
        img_style = "width: 92%; height: auto; max-width: 100%; max-height: 92vh; display: inline-block;"
    return (
        '<div style="display: table; width: 100%; height: 96vh; text-align: center; text-indent: 0;">\n'
        '  <div style="display: table-cell; vertical-align: middle; text-align: center; text-indent: 0;">\n'
        '    {}<img alt="" src="{}" style="{}" />\n'
        '  </div>\n'
        '</div>'
    ).format(anchor, src, img_style)


def _wrap_centered_text_page(inner_html):
    return (
        '<div style="display: table; width: 100%; height: 94vh; text-align: center; text-indent: 0;">\n'
        '  <div style="display: table-cell; vertical-align: middle; text-align: center; padding: 1em 0;">\n'
        '    {}\n'
        '  </div>\n'
        '</div>'
    ).format(inner_html)


def _polish_epub_file(src_path, dst_path):
    from calibre.ebooks.oeb.polish.container import get_container
    from calibre.ebooks.oeb.polish.css import remove_unused_css

    shutil.copy2(src_path, dst_path)
    c = get_container(dst_path, tweak_mode=True)
    changed = False

    # 1. Remove unused CSS rules via Calibre's built-in engine
    try:
        if remove_unused_css(c):
            changed = True
    except Exception:
        pass

    # 2. Fix preserveAspectRatio="none" in HTML/XHTML and .titlepage text-indent in CSS
    for name, mt in list(c.mime_map.items()):
        if mt in ("application/xhtml+xml", "text/html"):
            try:
                raw = c.raw_data(name, decode=True)
            except Exception:
                continue
            if re.search(r'preserveAspectRatio\s*=\s*["\']none["\']', raw, re.I):
                new_raw = re.sub(
                    r'preserveAspectRatio\s*=\s*["\']none["\']',
                    'preserveAspectRatio="xMidYMid meet"',
                    raw,
                    flags=re.I,
                )
                if new_raw != raw:
                    with c.open(name, "wb") as f:
                        f.write(new_raw.encode("utf-8"))
                    c.dirty(name)
                    changed = True

        elif mt == "text/css":
            try:
                raw = c.raw_data(name, decode=True)
            except Exception:
                continue

            def _fix_indent(m):
                return re.sub(r"text-indent\s*:\s*[^;}\n]+", "text-indent: 0", m.group(0))

            new_raw = re.sub(
                r"\.titlepage\s*\{[^}]*text-indent\s*:\s*(?!0\b)[^}]*\}",
                _fix_indent,
                raw,
            )
            if new_raw != raw:
                with c.open(name, "wb") as f:
                    f.write(new_raw.encode("utf-8"))
                c.dirty(name)
                changed = True

    # 3. Polish single-image and simple text-only title pages in the first 3 spine items
    spine_names = [n for n, _ in c.spine_names]
    for idx, name in enumerate(spine_names[:3]):
        try:
            raw = c.raw_data(name, decode=True)
        except Exception:
            continue
        if "<svg" in raw.lower() or "display: table;" in raw:
            continue

        m_body = re.search(r"<body[^>]*>(.*?)</body>", raw, re.S | re.I)
        if not m_body:
            continue
        body = m_body.group(1).strip()
        imgs = re.findall(r"<img\b[^>]*>", body, re.I)
        plain = re.sub(r"<[^>]+>", " ", body)
        plain = re.sub(r"\s+", " ", plain).strip()
        lower_name = name.lower()

        # Case A: Single-image title page (1 image, no text, not the SVG cover)
        if len(imgs) == 1 and len(plain) == 0 and idx > 0:
            m_src = re.search(r'\bsrc\s*=\s*["\']([^"\']+)["\']', imgs[0], re.I)
            if m_src:
                src = m_src.group(1)
                anchors = "".join(
                    re.findall(r'<a\b[^>]*\bid\s*=\s*["\'][^"\']+["\'][^>]*>\s*</a>', body, re.I)
                )
                if 'id="tp"' in body and 'id="tp"' not in anchors:
                    anchors = '<a id="tp"></a>' + anchors
                dims = _get_img_size(c, name, src)
                is_portrait = True if (not dims or dims[1] >= dims[0]) else False
                new_inner = _make_single_img_page(src, anchor=anchors, is_portrait=is_portrait)
                new_raw = _replace_body_inner(
                    raw, new_inner, body_attrs=' style="margin: 0; padding: 0; text-align: center;"'
                )
                if new_raw != raw:
                    with c.open(name, "wb") as f:
                        f.write(new_raw.encode("utf-8"))
                    c.dirty(name)
                    changed = True

        # Case B: Simple text-only title page (short, title-named, no images)
        elif (
            len(imgs) == 0
            and 5 <= len(plain) <= 120
            and idx > 0
            and re.search(r"(title|titel|haupttitel|tp_r)", lower_name)
            and not re.search(r"(toc|content|copy|dedic|ack|widm)", lower_name)
        ):
            new_raw = _replace_body_inner(raw, _wrap_centered_text_page(body))
            if new_raw != raw:
                with c.open(name, "wb") as f:
                    f.write(new_raw.encode("utf-8"))
                c.dirty(name)
                changed = True

    # 4. Remove unreferenced image files safely
    ref_parts = []
    for name, mt in c.mime_map.items():
        if mt in (
            "application/xhtml+xml",
            "text/html",
            "text/css",
            "image/svg+xml",
            "application/x-dtbncx+xml",
        ):
            try:
                ref_parts.append(c.raw_data(name, decode=True))
            except Exception:
                pass
    all_refs = "\n".join(ref_parts)

    cover_img_name = None
    try:
        for item in c.opf_xpath('//*[local-name()="item" and contains(@properties, "cover-image")]'):
            href = item.get("href")
            if href:
                cover_img_name = c.href_to_name(href, c.opf_name)
        if not cover_img_name:
            for meta in c.opf_xpath('//*[local-name()="meta" and @name="cover"]'):
                cid = meta.get("content")
                if cid and cid in c.manifest_id_map:
                    cover_img_name = c.manifest_id_map[cid]
    except Exception:
        pass

    for name, mt in list(c.mime_map.items()):
        if mt and mt.startswith("image/") and name != cover_img_name:
            base = os.path.basename(name)
            if base not in all_refs and base.replace(" ", "%20") not in all_refs:
                c.remove_item(name)
                changed = True

    # 5. Strip unwanted OPF metadata (tags, publisher, comments/description, rating)
    #    so imported books match a clean minimal library (keeping title, author,
    #    published date, language, series, identifiers, and cover).
    try:
        opf = c.opf
        removed_meta = False
        for xp in (
            '//*[local-name()="subject"]',
            '//*[local-name()="publisher"]',
            '//*[local-name()="description"]',
            '//*[local-name()="meta" and (@name="calibre:rating" or @property="calibre:rating")]',
        ):
            for el in list(c.opf_xpath(xp)):
                parent = el.getparent()
                if parent is not None:
                    parent.remove(el)
                    removed_meta = True

        # Strip all dc:identifier elements except ISBN, Google, and the EPUB's required unique-identifier
        unique_id_attr = opf.get("unique-identifier") if opf is not None else None
        for el in list(c.opf_xpath('//*[local-name()="identifier"]')):
            el_id = el.get("id")
            if unique_id_attr and el_id == unique_id_attr:
                continue
            scheme = ""
            for ak, av in el.attrib.items():
                if ak.endswith("scheme"):
                    scheme = (av or "").strip().lower()
                    break
            val = (el.text or "").strip().lower()
            keep = (
                scheme in ("isbn", "google")
                or val.startswith("urn:isbn:")
                or val.startswith("isbn:")
                or val.startswith("google:")
            )
            if not keep:
                parent = el.getparent()
                if parent is not None:
                    parent.remove(el)
                    removed_meta = True

        if removed_meta:
            c.dirty(c.opf_name)
            changed = True
    except Exception:
        pass

    if changed:
        c.commit(dst_path)
    return changed


class MakstuffEpubAutoPolish(FileTypePlugin):
    name = "Makstuff EPUB Auto-Polish"
    description = (
        "Automatically polishes imported EPUBs for KOReader/Kobo: strips tags, "
        "publisher, comments, ratings, and extra identifiers (keeping only ISBN "
        "& Google); fixes stretched SVG aspect ratios; removes unused CSS and "
        "orphaned images; resets .titlepage text-indent; and vertically centers "
        "single-image/text title pages."
    )
    supported_platforms = ["windows", "osx", "linux"]
    author = "Mak"
    version = (1, 1, 1)
    minimum_calibre_version = (5, 0, 0)

    file_types = {"epub"}
    on_import = True

    def run(self, path_to_ebook):
        try:
            tmp = self.temporary_file(".epub")
            out_path = tmp.name
            tmp.close()
            changed = _polish_epub_file(path_to_ebook, out_path)
            if changed and os.path.exists(out_path) and os.path.getsize(out_path) > 0:
                return out_path
        except Exception as exc:
            print("Makstuff EPUB Auto-Polish: skipped due to error:", exc)
        return path_to_ebook
