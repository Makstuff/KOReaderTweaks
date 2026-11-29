# KOReaderTweaks (`makstuff.koplugin`)

<p align="center">
  <img src="makstuff.koplugin/icon.svg" alt="Makstuff Cat Logo" width="84" />
</p>

All-in-one quality-of-life plugin (**Makstuff**) for **KOReader** and **ZenOS** on Kobo (and other KOReader devices), plus a companion Calibre auto-polish plugin.

## Features (`makstuff.koplugin`)

Every feature can be toggled independently from **Makstuff Settings** (accessible via the ZenOS App Launcher or **Tools → More tools → Makstuff**):

1. **Smart Image Invert (Dark Mode)**
   - Inspects each picture on a page individually when dark mode (`Night Mode`) is active.
   - Primarily light/white pictures (`mean luminance ≥ threshold`) are **inverted** so bright backgrounds turn dark.
   - Primarily dark/black pictures (`mean luminance < threshold`) are **rendered as-is** so dark artwork stays dark.
   - Automatically trims pure-white outer pillarbox/letterbox bars (such as SVG cover sidebars) so they blend seamlessly into the dark-mode background.
   - Safeguards ultra-thin horizontal divider rules and small inline icons/math (`Min image size`, configurable) so they never disappear in dark mode.
   - Zero overhead on text-only pages and in light mode.

2. **Separate Light/Dark Brightness & Warmth**
   - Stores independent frontlight brightness and warmth settings for **Light Mode** and **Dark Mode**.
   - Automatically remembers brightness/warmth slider tweaks per mode and swaps between your Light and Dark profiles whenever you toggle Night Mode.

3. **Single-Slash Page Counters**
   - Replaces double slashes (`" // "` and Unicode double fraction slash `" ⁄⁄ "`) with a clean single `" / "` in chapter and book page counters.

4. **Reset Book Layouts (Manual Launcher Action)**
   - One-tap launcher action (**Makstuff: Reset Book Layouts**) that removes custom per-book layout overrides (`copt_*`, `kopt_*`, `style_tweaks`, `font_face`, `font_family_fonts`) across your library so every book inherits your global defaults again.
   - Preserves reading progress, bookmarks, highlights, and reading statistics.

## Installation

1. Download **`makstuff.koplugin.zip`** from the latest [Releases](../../releases/latest) page.
2. Unzip it so you have the `makstuff.koplugin` folder.
3. Copy `makstuff.koplugin` into your KOReader plugins directory:
   - **Kobo:** `/mnt/onboard/.adds/koreader/plugins/makstuff.koplugin`
4. Safely eject and restart KOReader / ZenOS.

## Companion Calibre Plugin

This repository also includes [`calibre-makstuff-auto-polish/`](calibre-makstuff-auto-polish/), a Calibre `FileTypePlugin` that automatically cleans imported EPUBs (fixes `preserveAspectRatio="none"`, removes unused CSS and orphaned images, resets `.titlepage` indent, and vertically centers title pages).
