# Makstuff EPUB Auto-Polish (Calibre Plugin)

A Calibre `FileTypePlugin` (`on_import = True`) that automatically cleans and optimizes every `.epub` you import into Calibre for KOReader / Kobo:

1. **Strips noisy OPF metadata** (`tags` / `dc:subject`, `publisher`, `comments` / `dc:description`, `rating`, and extra identifiers — keeping only `ISBN`, `Google`, and the EPUB's required unique ID) while keeping title, author, published date, language, series, and cover.
2. **Fixes stretched SVGs** (`preserveAspectRatio="none"` → `"xMidYMid meet"`).
3. **Removes unused CSS rules** using Calibre's built-in polish engine.
4. **Resets `.titlepage` `text-indent`** to `0` so title pages stay centered.
5. **Removes unreferenced/orphaned image files** safely from the EPUB & manifest.
6. **Centers & fits single-image title pages** proportionally to full page height (CREngine-safe `display: table`).
7. **Vertically centers simple text-only title pages** (CREngine-safe `display: table`).

## Note on Custom Covers
Because custom covers are usually chosen in Calibre *after* importing a book, once you set a cover in Calibre you can embed it into the EPUB anytime by selecting the book(s) and pressing **`P`** (**Polish Books** → *Update cover in the book files*).
