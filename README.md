# KOReaderTweaks (`makstuff.koplugin`)

<p align="center">
  <img src="makstuff.koplugin/icon.svg" alt="Makstuff Cat Logo" width="84" />
</p>

Lightweight plugin (**Makstuff**) for **KOReader** and **ZenOS** on Kobo (and other KOReader devices), along with a separate Calibre EPUB import-processing plugin.

## Features (`makstuff.koplugin`)

Every feature can be toggled independently from **Makstuff Settings** (accessible via the ZenOS App Launcher or **Tools → More tools → Makstuff**):

1. **Smart Image Invert (Dark Mode)**
   - Inspects each picture on a page individually when dark mode (`Night Mode`) is active.
   - Primarily light/white pictures (`mean luminance ≥ threshold`) are **inverted** so bright backgrounds turn dark.
   - Primarily dark/black pictures (`mean luminance < threshold`) are **rendered as-is** so dark artwork stays dark.
   - Automatically trims pure-white outer pillarbox/letterbox bars (such as SVG cover sidebars) so they blend seamlessly into the dark-mode background.
   - Safeguards ultra-thin horizontal divider rules and small inline icons/math (`Min image size`, configurable) so they never disappear in dark mode.
   - Zero overhead on text-only pages and in light mode.

2. **Single-Slash Page Counters**
   - Replaces double slashes (`" // "` and Unicode double fraction slash `" ⁄⁄ "`) with a clean single `" / "` in chapter and book page counters.

3. **Auto-Sync Reading Stats**
   - Periodically syncs KOReader reading statistics (`statistics.sqlite3`) to your configured Cloud Storage server (e.g. Dropbox) every *X* days (configurable from 1 to unlimited days).
   - Triggers only on wake from sleep or cold boot (never during sleep/standby), silently turning Wi-Fi on, syncing, and turning Wi-Fi back off afterward (leaving Wi-Fi on if it was already on).
   - Displays a brief toast notification on success or failure; if Wi-Fi is unavailable, automatically retries the next day until it succeeds.
   - Displays **Last sync** and **Next sync** dates in settings, includes a **Sync stats now** button, and exposes a `makstuff_sync_stats` Dispatcher action / `syncStatsNow` plugin entry point for ZenOS App Launcher.

*(As of v1.2.0, per-mode brightness/warmth and layout default syncing were removed to avoid overlapping with ZenOS v4.4+'s built-in Light/Dark mode lighting and global defaults.)*

## Installation

1. Download **`makstuff.koplugin.zip`** from the latest [Releases](../../releases/latest) page.
2. Unzip it so you have the `makstuff.koplugin` folder.
3. Copy `makstuff.koplugin` into your KOReader plugins directory:
   - **Kobo:** `/mnt/onboard/.adds/koreader/plugins/makstuff.koplugin`
4. Safely eject and restart KOReader / ZenOS.

## Calibre EPUB Import Processing

This repository also contains a separate Calibre `FileTypePlugin` under [`calibre-makstuff-auto-polish/`](calibre-makstuff-auto-polish/) that automatically processes newly imported EPUBs (strips tags, publisher, comments, and ratings; fixes `preserveAspectRatio="none"`; removes unused CSS and orphaned images; resets `.titlepage` indent; and vertically centers title pages).
