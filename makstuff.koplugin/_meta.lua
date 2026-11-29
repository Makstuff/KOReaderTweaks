local _ = require("gettext")

local source = (debug.getinfo(1, "S").source or ""):gsub("\\", "/")
local plugin_dir = source:match("^(.*)/_meta%.lua$")

return {
    name = "makstuff",
    fullname = _("Makstuff"),
    version = "1.1.0",
    author = "Mak",
    icon = plugin_dir and (plugin_dir .. "/icon.svg") or nil,
    description = _([[All-in-one Kobo & ZenOS quality-of-life toolkit: per-picture smart image inversion in dark mode, separate Light/Dark brightness & warmth profiles, clean single-slash page counters (" / "), and a one-tap launcher action to reset all custom book layout settings — all toggleable from a unified Settings page.]]),
}
