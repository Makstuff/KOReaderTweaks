# Makstuff (`makstuff.koplugin`)

Lightweight Kobo & ZenOS companion plugin for KOReader.

## Features

All features can be toggled independently from **Makstuff Settings** (accessible from the ZenOS App Launcher or **Tools → More tools → Makstuff**):

1. **Smart Image Invert (Dark Mode)**
   - Inspects each picture on a page individually when dark mode is enabled.
   - Primarily light/white pictures (`mean luminance >= threshold`) are **inverted** so white backgrounds turn dark.
   - Primarily dark/black pictures (`mean luminance < threshold`) are **rendered as-is** so dark artwork stays dark, while automatically trimming pure-white outer SVG cover sidebars so they blend into the dark background.
   - Safeguards ultra-thin horizontal divider rules and small inline icons/math (`Min image size`, configurable) so they stay visible on dark pages.
   - Zero extra overhead on text-only pages or in light mode.

2. **Single-Slash Page Counters**
   - Replaces double slashes (`" // "` and Unicode double fraction slash `" ⁄⁄ "`) with a clean single `" / "` in chapter and book page counters.

3. **Auto-Sync Reading Stats**
   - Automatically syncs KOReader reading statistics (`statistics.sqlite3`) to your configured Cloud Storage server (e.g. Dropbox) every *X* days (1 to unlimited).
   - Triggers only on wake from sleep or cold boot, silently enabling Wi-Fi, syncing, and turning Wi-Fi back off afterward.
   - Shows a brief notification on success or failure, retrying the next day if Wi-Fi is unavailable.
   - Shows **Last sync** and **Next sync** dates in settings and provides a manual **Sync stats now** trigger.

*(Note: Separate Light/Dark brightness & warmth and global default book layout syncing were removed in v1.2.0 because ZenOS v4.4+ now provides both natively.)*

## Installation on Kobo (KOReader / ZenOS)

Copy `makstuff.koplugin` into:
```text
/mnt/onboard/.adds/koreader/plugins/makstuff.koplugin
```
Then restart KOReader / ZenOS.
