# Makstuff (`makstuff.koplugin`)

All-in-one Kobo & ZenOS quality-of-life toolkit for KOReader.

## Features

All features can be toggled independently from **Makstuff Settings** (accessible from the ZenOS App Launcher or **Tools → More tools → Makstuff**):

1. **Smart Image Invert (Dark Mode)**
   - Inspects each picture on a page individually when dark mode is enabled.
   - Primarily light/white pictures (`mean luminance >= threshold`) are **inverted** so white backgrounds turn dark.
   - Primarily dark/black pictures (`mean luminance < threshold`) are **rendered as-is** so dark artwork stays dark, while trimming pure-white outer SVG cover sidebars so they blend into the dark background.
   - Supports configurable lightness threshold (`0..256`, default `128`) and minimum image size (`0..256 px`, default `48 px`).
   - Zero extra overhead on text-only pages or in light mode.

2. **Separate Light/Dark Brightness & Warmth**
   - Stores independent frontlight brightness and warmth settings for Light Mode and Dark Mode.
   - Remembers any brightness/warmth adjustments you make in the currently active mode and automatically switches profiles whenever you toggle between Light Mode and Dark Mode.

3. **Single-Slash Page Counters**
   - Replaces double slashes (`" // "` and Unicode double fraction slash `" ⁄⁄ "`) with a clean single `" / "` in chapter and book page counters.

4. **Reset Book Layouts (Manual Launcher Action)**
   - Triggered on demand via the **Reset Layouts** button in the ZenOS App Launcher (or from Makstuff Settings).
   - Removes per-book custom layout overrides (`copt_*`, `kopt_*`, `style_tweaks`, `font_face`, `font_family_fonts`) across your library so every book inherits your current global defaults.
   - Preserves reading progress, bookmarks, highlights, and reading statistics.

## Installation on Kobo (KOReader / ZenOS)

Copy `makstuff.koplugin` into:
```text
/mnt/onboard/.adds/koreader/plugins/makstuff.koplugin
```
Then restart KOReader / ZenOS.
