local _ = require("gettext")

local source = (debug.getinfo(1, "S").source or ""):gsub("\\", "/")
local plugin_dir = source:match("^(.*)/_meta%.lua$")

return {
    name = "makstuff",
    fullname = _("Makstuff"),
    version = "1.2.0",
    author = "Mak",
    icon = plugin_dir and (plugin_dir .. "/icon.svg") or nil,
    description = _([[Lightweight Kobo & ZenOS companion plugin: per-picture smart image inversion in dark mode (with automatic white SVG sidebar trimming) and clean single-slash page counters (" / ") — toggleable from a unified Settings page.]]),
}
