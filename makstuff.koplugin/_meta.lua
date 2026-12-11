local _ = require("gettext")

local source = (debug.getinfo(1, "S").source or ""):gsub("\\", "/")
local plugin_dir = source:match("^(.*)/_meta%.lua$")

return {
    name = "makstuff",
    fullname = _("My ZenOS Extensions"),
    version = "1.3.2",
    author = "Makstuff",
    icon = plugin_dir and (plugin_dir .. "/icon.svg") or nil,
    description = _([[Lightweight Kobo & ZenOS plugin: per-picture smart dark-mode image inversion (with automatic white SVG cover sidebar trimming), clean single-slash page counters (" / "), and automatic scheduled reading-stats sync to Cloud Storage.]]),
}
