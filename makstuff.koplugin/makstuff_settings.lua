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

local VERSION = "1.1.0"

local function checkbox(enabled)
    return enabled and "✓ " or "○ "
end

local function formatBrightness(val)
    local n = tonumber(val) or 0
    if n <= 0 then
        return _("Off (0)")
    end
    return tostring(n)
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
        text = string.format(_("Makstuff v%s\n\nAll-in-one Kobo & ZenOS toolkit:\n• Smart Image Invert: per-picture dark mode inversion based on picture brightness.\n• Separate Light/Dark Lighting: stores independent brightness & warmth for Light and Dark mode and switches automatically.\n• Single-Slash Pages: replaces \" // \" with \" / \" in page counters.\n• Reset Book Layouts: one-tap launcher action to clear custom book layout settings and re-inherit your global defaults."), VERSION),
        image = icon_bb,
        image_width = icon_bb and size or nil,
        image_height = icon_bb and size or nil,
        alpha = icon_bb ~= nil,
    })
end

function SettingsUI.show(plugin)
    local config = plugin.config
    local defaults = plugin.defaults
    local fl = plugin.frontlight
    local menu

    if fl then
        fl.ensureInitialized(config, function() plugin:saveConfig() end)
    end

    local function buildItems()
        local pct = math.floor((config.threshold / 256) * 100 + 0.5)
        local has_fl = fl and fl.hasFrontlight() or false
        local has_warmth = fl and fl.hasWarmth() or false
        local max_b = (fl and fl.getMaxBrightness()) or 100
        local fl_active = config.mode_lighting_enabled and has_fl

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
                text = checkbox(config.mode_lighting_enabled) .. _("Separate Light/Dark Brightness & Warmth"),
                mandatory = config.mode_lighting_enabled and _("On") or _("Off"),
                dim = not has_fl,
                callback = function()
                    config.mode_lighting_enabled = not config.mode_lighting_enabled
                    plugin:saveConfig()
                    if config.mode_lighting_enabled and fl then
                        fl.ensureInitialized(config, function() plugin:saveConfig() end)
                        fl.applyMode(Screen.night_mode and true or false, config)
                    end
                    menu:switchItemTable(nil, buildItems(), menu.page)
                end,
            },
            {
                text = "    " .. _("Light mode: Brightness"),
                mandatory = formatBrightness(config.light_brightness),
                dim = not fl_active,
                callback = function()
                    UIManager:show(SpinWidget:new{
                        value = tonumber(config.light_brightness) or 0,
                        value_min = 0,
                        value_max = max_b,
                        value_step = 1,
                        value_hold_step = 5,
                        title_text = _("Light mode brightness"),
                        info_text = _("Saved brightness for Light Mode (0 turns the frontlight off).\nAlso updates automatically whenever you adjust brightness while in Light Mode."),
                        callback = function(spin)
                            config.light_brightness = spin.value
                            plugin:saveConfig()
                            if config.mode_lighting_enabled and not Screen.night_mode and fl then
                                fl.applyMode(false, config)
                            end
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end,
                    })
                end,
            },
            {
                text = "    " .. _("Light mode: Warmth"),
                mandatory = string.format("%d%%", tonumber(config.light_warmth) or 0),
                dim = not (fl_active and has_warmth),
                callback = function()
                    if not has_warmth then return end
                    UIManager:show(SpinWidget:new{
                        value = tonumber(config.light_warmth) or 0,
                        value_min = 0,
                        value_max = 100,
                        value_step = 1,
                        value_hold_step = 5,
                        title_text = _("Light mode warmth (%)"),
                        info_text = _("Saved warmth for Light Mode (0% = cool, 100% = max warm).\nAlso updates automatically whenever you adjust warmth while in Light Mode."),
                        callback = function(spin)
                            config.light_warmth = spin.value
                            plugin:saveConfig()
                            if config.mode_lighting_enabled and not Screen.night_mode and fl then
                                fl.applyMode(false, config)
                            end
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end,
                    })
                end,
            },
            {
                text = "    " .. _("Dark mode: Brightness"),
                mandatory = formatBrightness(config.dark_brightness),
                dim = not fl_active,
                callback = function()
                    UIManager:show(SpinWidget:new{
                        value = tonumber(config.dark_brightness) or 0,
                        value_min = 0,
                        value_max = max_b,
                        value_step = 1,
                        value_hold_step = 5,
                        title_text = _("Dark mode brightness"),
                        info_text = _("Saved brightness for Dark Mode (0 turns the frontlight off).\nAlso updates automatically whenever you adjust brightness while in Dark Mode."),
                        callback = function(spin)
                            config.dark_brightness = spin.value
                            plugin:saveConfig()
                            if config.mode_lighting_enabled and Screen.night_mode and fl then
                                fl.applyMode(true, config)
                            end
                            menu:switchItemTable(nil, buildItems(), menu.page)
                        end,
                    })
                end,
            },
            {
                text = "    " .. _("Dark mode: Warmth"),
                mandatory = string.format("%d%%", tonumber(config.dark_warmth) or 0),
                dim = not (fl_active and has_warmth),
                callback = function()
                    if not has_warmth then return end
                    UIManager:show(SpinWidget:new{
                        value = tonumber(config.dark_warmth) or 0,
                        value_min = 0,
                        value_max = 100,
                        value_step = 1,
                        value_hold_step = 5,
                        title_text = _("Dark mode warmth (%)"),
                        info_text = _("Saved warmth for Dark Mode (0% = cool, 100% = max warm).\nAlso updates automatically whenever you adjust warmth while in Dark Mode."),
                        callback = function(spin)
                            config.dark_warmth = spin.value
                            plugin:saveConfig()
                            if config.mode_lighting_enabled and Screen.night_mode and fl then
                                fl.applyMode(true, config)
                            end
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
                text = checkbox(config.layout_reset_enabled) .. _("Reset Book Layouts (Launcher Action)"),
                mandatory = config.layout_reset_enabled and _("Enabled") or _("Disabled"),
                callback = function()
                    config.layout_reset_enabled = not config.layout_reset_enabled
                    plugin:saveConfig()
                    menu:switchItemTable(nil, buildItems(), menu.page)
                end,
            },
            {
                text = "    " .. _("Reset all custom book layouts now…"),
                dim = not config.layout_reset_enabled,
                callback = function()
                    plugin:promptResetBookLayouts()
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
