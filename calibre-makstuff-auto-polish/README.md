# Makstuff EPUB Auto-Polish (Calibre Plugin)

A Calibre `FileTypePlugin` (`on_import = True`) that automatically cleans and optimizes every `.epub` you import into Calibre for KOReader / Kobo:

1. **Fixes stretched SVGs** (`preserveAspectRatio="none"` → `"xMidYMid meet"`).
2. **Removes unused CSS rules** using Calibre's built-in polish engine.
3. **Resets `.titlepage` `text-indent`** to `0` so title pages stay centered.
4. **Removes unreferenced/orphaned image files** safely from the EPUB & manifest.
5. **Centers & fits single-image title pages** proportionally to full page height (CREngine-safe `display: table`).
6. **Vertically centers simple text-only title pages** (CREngine-safe `display: table`).

## Note on Custom Covers
Because custom covers are usually chosen in Calibre *after* importing a book, once you set a cover in Calibre you can embed it into the EPUB anytime by selecting the book(s) and pressing **`P`** (**Polish Books** → *Update cover in the book files*).
