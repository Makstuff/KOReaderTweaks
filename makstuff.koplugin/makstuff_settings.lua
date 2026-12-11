--[[--
Unified Settings page and About dialog for Makstuff.
--]]

local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local RenderImage = require("ui/renderimage")
local Screen = require("device").screen
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local SettingsUI = {}

local VERSION = "1.3.1"

local function checkbox(enabled)
    return enabled and "✓ " or "○ "
end

function SettingsUI.showAbout(plugin_dir)
    local icon_path = plugin_dir and (plugin_dir .. "/icon.svg") or nil
    local size = Screen:scaleBySize(64)
    local icon_bb = nil
    if icon_path then
        local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, icon_path, false, size, size)
        if ok and bb and type(bb.getWidth) == "function" then
            icon_bb = bb
        end
    end

    UIManager:show(InfoMessage:new{
        text = string.format(_("Makstuff v%s\n\nLightweight Kobo & ZenOS companion plugin:\n• Smart Image Invert: per-picture dark mode inversion based on brightness, with automatic white SVG cover sidebar trimming.\n• Single-Slash Pages: replaces \" // \" with \" / \" in page counters.\n• Auto-Sync Stats: periodically enables Wi-Fi on wake/boot, syncs reading statistics to Cloud Storage, and turns Wi-Fi back off."), VERSION),
        image = icon_bb,
        image_width = icon_bb and size or nil,
        image_height = icon_bb and size or nil,
        alpha = icon_bb ~= nil,
    })
end

function SettingsUI.show(plugin)
    local config = plugin.config
    local defaults = plugin.defaults
    local menu

    local function buildItems()
        local pct = math.floor((config.threshold / 256) * 100 + 0.5)
        return {
            {
                text = checkbox(config.smart_image_invert_enabled) .. _("Smart Image Invert (Dark Mode)"),
                mandatory = config.smart_image_invert_enabled and _("On") or _("Off"),
                callback = function()
                    config.smart_image_invert_enabled = not config.smart_image_invert_enabled
                    plugin:saveConfig()
                    plugin:refreshView()
                    menu:switchItemTable(nil, buildItems(), menu.page)
                end,
            },
            {
                text = "    " .. _("Lightness threshold"),
                mandatory = string.format("%d (%d%%)", config.threshold, pct),
                dim = not config.smart_image_invert_enabled,
                callback = function()
                    UIManager:show(SpinWidget:new{
                        value = config.threshold,
                        value_min = 0,
                        value_max = 256,
                        value_step = 8,
                        value_hold_step = 32,
                        default_value = defaults.threshold,
                        title_text = _("Lightness threshold"),
                        info_text = _("Pictures brighter than this value are inverted in dark mode; darker pictures are rendered as-is.\n0 = always invert, 128 = 50%, 256 = never invert."),
                        callback = function(spin)
                            config.threshold = spin.value
                            plugin:saveConfig()
                            plugin:refreshView()
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end,
                    })
                end,
            },
            {
                text = "    " .. _("Min image size (longest side)"),
                mandatory = string.format("%d px", config.min_image_size),
                dim = not config.smart_image_invert_enabled,
                callback = function()
                    UIManager:show(SpinWidget:new{
                        value = config.min_image_size,
                        value_min = 0,
                        value_max = 256,
                        value_step = 8,
                        value_hold_step = 32,
                        default_value = defaults.min_image_size,
                        title_text = _("Min image size (longest side, px)"),
                        info_text = _("Applies to an image's longest side (width or height, in pixels).\n\nImages where both width and height are smaller than this (such as inline math or tiny icons) stay inverted in dark mode so they remain visible on dark pages.\n\nSet to 0 to analyze all images."),
                        callback = function(spin)
                            config.min_image_size = spin.value
                            plugin:saveConfig()
                            plugin:refreshView()
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end,
                    })
                end,
            },
            {
                text = checkbox(config.single_slash_enabled) .. _("Single-Slash Page Counters"),
                mandatory = config.single_slash_enabled and _("On") or _("Off"),
                callback = function()
                    config.single_slash_enabled = not config.single_slash_enabled
                    plugin:saveConfig()
                    plugin:refreshView()
                    menu:switchItemTable(nil, buildItems(), menu.page)
                end,
            },
            {
                text = checkbox(config.stats_sync_enabled) .. _("Auto-Sync Stats to Cloud"),
                mandatory = config.stats_sync_enabled and _("On") or _("Off"),
                callback = function()
                    config.stats_sync_enabled = not config.stats_sync_enabled
                    plugin:saveConfig()
                    menu:switchItemTable(nil, buildItems(), menu.page)
                end,
            },
            {
                text = "    " .. _("Sync interval"),
                mandatory = config.stats_sync_interval_days == 1
                    and _("Every 1 day")
                    or string.format(_("Every %d days"), config.stats_sync_interval_days),
                dim = not config.stats_sync_enabled,
                callback = function()
                    UIManager:show(SpinWidget:new{
                        value = config.stats_sync_interval_days,
                        value_min = 1,
                        value_max = 99999,
                        value_step = 1,
                        value_hold_step = 7,
                        default_value = defaults.stats_sync_interval_days,
                        title_text = _("Stats sync interval (days)"),
                        info_text = _("How many days to wait after a successful sync before syncing again on wake or boot.\n\nIf Wi-Fi is unavailable, it retries the next day until it succeeds."),
                        callback = function(spin)
                            config.stats_sync_interval_days = spin.value
                            plugin:saveConfig()
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end,
                    })
                end,
            },
            {
                text = "    " .. _("Last sync"),
                mandatory = plugin.stats_sync.formatLastSync(config),
                dim = not config.stats_sync_enabled,
                callback = function() end,
            },
            {
                text = "    " .. _("Next sync"),
                mandatory = plugin.stats_sync.formatNextSync(config),
                dim = not config.stats_sync_enabled,
                callback = function() end,
            },
            {
                text = "    " .. _("Sync stats now"),
                mandatory = plugin.stats_sync.isBusy() and _("Syncing…") or "→",
                callback = function()
                    plugin:syncStatsNow(function()
                        if menu and UIManager:isWidgetShown(menu) then
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end
                    end)
                    menu:switchItemTable(nil, buildItems(), menu.page)
                end,
            },
            {
                text = _("About Makstuff"),
                mandatory = "v" .. VERSION,
                callback = function()
                    SettingsUI.showAbout(plugin:getPluginDir())
                end,
            },
        }
    end

    menu = Menu:new{
        title = _("Makstuff Settings"),
        item_table = buildItems(),
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        single_line = false,
        multilines_forced = false,
        onMenuSelect = function(self, item)
            if item and item.callback then
                item.callback()
            end
        end,
    }

    UIManager:show(menu)
    return true
end

return SettingsUI
