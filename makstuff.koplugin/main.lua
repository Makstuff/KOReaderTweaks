--[[--
Makstuff — All-in-one KOReader / ZenOS plugin.

Features (all toggleable from the Makstuff Settings page):
  1. Smart Image Invert (Dark Mode): per-picture luminance analysis that
     inverts primarily white/light pictures and renders primarily black/dark
     pictures as-is.
  2. Separate Light/Dark Brightness & Warmth: remembers independent brightness
     and warmth levels for Light Mode and Dark Mode and switches automatically.
  3. Single-Slash Page Counters: replaces " // " / double fraction slash with
     a clean single " / " in chapter and book page counters.
  4. Reset Book Layouts (Manual Launcher Action): clears custom per-book layout
     settings so all books inherit your global defaults again, preserving
     reading progress, bookmarks, and highlights.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local ConfirmBox = require("ui/widget/confirmbox")
local CreDocument = require("document/credocument")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local ReaderFooter = require("apps/reader/modules/readerfooter")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local Analyzer = require("makstuff_analyzer")
local Frontlight = require("makstuff_frontlight")
local LayoutReset = require("makstuff_layout_reset")
local SettingsUI = require("makstuff_settings")

local SETTING_PREFIX = "makstuff_"

local DEFAULTS = {
    smart_image_invert_enabled = true,
    threshold = 128,      -- 0..256 (50% brightness)
    min_image_size = 48,  -- pixels
    mode_lighting_enabled = true,
    single_slash_enabled = true,
    layout_reset_enabled = true,
}

-- Shared runtime config referenced by class-level hooks.
local config = {
    smart_image_invert_enabled = DEFAULTS.smart_image_invert_enabled,
    threshold = DEFAULTS.threshold,
    min_image_size = DEFAULTS.min_image_size,
    mode_lighting_enabled = DEFAULTS.mode_lighting_enabled,
    light_brightness = nil,
    light_warmth = nil,
    dark_brightness = nil,
    dark_warmth = nil,
    single_slash_enabled = DEFAULTS.single_slash_enabled,
    layout_reset_enabled = DEFAULTS.layout_reset_enabled,
}

local function pluginDir()
    local source = (debug.getinfo(1, "S").source or ""):gsub("\\", "/")
    local path = source:sub(1, 1) == "@" and source:sub(2):match("^(.*)/main%.lua$") or nil
    if path and path:sub(1, 1) ~= "/" then
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        local cwd = ok and lfs and lfs.currentdir()
        if cwd then
            path = cwd .. "/" .. path
        end
    end
    return path
end

local function readBool(key, default_val)
    local v = G_reader_settings:readSetting(SETTING_PREFIX .. key)
    if v == nil then
        return default_val
    end
    return v and true or false
end

local function readOptNumber(key)
    local v = G_reader_settings:readSetting(SETTING_PREFIX .. key)
    if v == nil then
        return nil
    end
    return tonumber(v)
end

local function loadConfig()
    if not G_reader_settings then
        return
    end
    config.smart_image_invert_enabled = readBool("smart_image_invert_enabled", DEFAULTS.smart_image_invert_enabled)
    config.threshold = tonumber(G_reader_settings:readSetting(SETTING_PREFIX .. "threshold")) or DEFAULTS.threshold
    config.min_image_size = tonumber(G_reader_settings:readSetting(SETTING_PREFIX .. "min_image_size")) or DEFAULTS.min_image_size
    config.mode_lighting_enabled = readBool("mode_lighting_enabled", DEFAULTS.mode_lighting_enabled)
    config.light_brightness = readOptNumber("light_brightness")
    config.light_warmth = readOptNumber("light_warmth")
    config.dark_brightness = readOptNumber("dark_brightness")
    config.dark_warmth = readOptNumber("dark_warmth")
    config.single_slash_enabled = readBool("single_slash_enabled", DEFAULTS.single_slash_enabled)
    config.layout_reset_enabled = readBool("layout_reset_enabled", DEFAULTS.layout_reset_enabled)
end

local function saveConfig()
    if not G_reader_settings then
        return
    end
    G_reader_settings:saveSetting(SETTING_PREFIX .. "smart_image_invert_enabled", config.smart_image_invert_enabled)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "threshold", config.threshold)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "min_image_size", config.min_image_size)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "mode_lighting_enabled", config.mode_lighting_enabled)
    if config.light_brightness ~= nil then
        G_reader_settings:saveSetting(SETTING_PREFIX .. "light_brightness", config.light_brightness)
    end
    if config.light_warmth ~= nil then
        G_reader_settings:saveSetting(SETTING_PREFIX .. "light_warmth", config.light_warmth)
    end
    if config.dark_brightness ~= nil then
        G_reader_settings:saveSetting(SETTING_PREFIX .. "dark_brightness", config.dark_brightness)
    end
    if config.dark_warmth ~= nil then
        G_reader_settings:saveSetting(SETTING_PREFIX .. "dark_warmth", config.dark_warmth)
    end
    G_reader_settings:saveSetting(SETTING_PREFIX .. "single_slash_enabled", config.single_slash_enabled)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "layout_reset_enabled", config.layout_reset_enabled)
end

-- Install class-level hooks once per KOReader session.
local hooks_installed = false

local function installHooks()
    if hooks_installed then
        return
    end
    hooks_installed = true

    -------------------------------------------------------------------------
    -- 1. Smart Image Invert hooks (CreDocument)
    -------------------------------------------------------------------------
    local orig_drawCurrentView = CreDocument.drawCurrentView
    local orig_close = CreDocument.close

    function CreDocument:drawCurrentView(target, x, y, rect, pos)
        if not config.smart_image_invert_enabled or not Screen.night_mode then
            return orig_drawCurrentView(self, target, x, y, rect, pos)
        end

        if self.buffer and (self.buffer.w ~= rect.w or self.buffer.h ~= rect.h) then
            self.buffer:free()
            self.buffer = nil
        end
        if not self.buffer then
            self.buffer = Blitbuffer.new(rect.w, rect.h, self.render_color and Blitbuffer.TYPE_BBRGB32 or nil)
        end

        -- Pass 1: invert_images = false (appears INVERTED after dark mode).
        self._drawn_images_count, self._drawn_images_surface_ratio = self._document:drawCurrentPage(
            self.buffer,
            self.render_color,
            false,
            self._smooth_scaling,
            Screen.sw_dithering
        )

        if (self._drawn_images_count or 0) > 0 then
            local bb_type = self.buffer:getType()
            if self._makstuff_alt_buffer and (
                self._makstuff_alt_buffer.w ~= rect.w
                or self._makstuff_alt_buffer.h ~= rect.h
                or self._makstuff_alt_buffer:getType() ~= bb_type
            ) then
                self._makstuff_alt_buffer:free()
                self._makstuff_alt_buffer = nil
            end
            if not self._makstuff_alt_buffer then
                self._makstuff_alt_buffer = Blitbuffer.new(rect.w, rect.h, bb_type)
            end

            -- Pass 2: invert_images = true (appears AS-IS after dark mode).
            self._document:drawCurrentPage(
                self._makstuff_alt_buffer,
                self.render_color,
                true,
                self._smooth_scaling,
                Screen.sw_dithering
            )

            local ok, total_or_err, kept = pcall(
                Analyzer.compositeSmartInvert,
                self.buffer,
                self._makstuff_alt_buffer,
                {
                    threshold = config.threshold,
                    min_image_size = config.min_image_size,
                    Blitbuffer = Blitbuffer,
                }
            )
            if ok then
                logger.dbg("Makstuff SmartImageInvert: pictures=", total_or_err, "kept_as_is=", kept)
            else
                logger.err("Makstuff SmartImageInvert: analysis failed:", total_or_err)
            end
        end

        target:blitFrom(self.buffer, x, y, 0, 0, rect.w, rect.h)
    end

    function CreDocument:close(...)
        if self._makstuff_alt_buffer then
            self._makstuff_alt_buffer:free()
            self._makstuff_alt_buffer = nil
        end
        return orig_close(self, ...)
    end

    -------------------------------------------------------------------------
    -- 2. Single-Slash Page Counter hooks (ReaderFooter)
    -------------------------------------------------------------------------
    local orig_getChapterProgress = ReaderFooter.getChapterProgress
    function ReaderFooter:getChapterProgress(get_percentage, pageno)
        local res = orig_getChapterProgress(self, get_percentage, pageno)
        if config.single_slash_enabled and type(res) == "string" then
            -- Replace Unicode double fraction slash (" ⁄⁄ ", U+2044 x2) or ASCII " // " with " / "
            return (res:gsub(" \226\129\132\226\129\132 ", " / "):gsub(" // ", " / "))
        end
        return res
    end

    if ReaderFooter.textGeneratorMap then
        local orig_page_progress = ReaderFooter.textGeneratorMap.page_progress
        if type(orig_page_progress) == "function" then
            ReaderFooter.textGeneratorMap.page_progress = function(footer)
                local res = orig_page_progress(footer)
                if config.single_slash_enabled and type(res) == "string" then
                    return (res:gsub(" // ", " / "))
                end
                return res
            end
        end

        local orig_pages_left_book = ReaderFooter.textGeneratorMap.pages_left_book
        if type(orig_pages_left_book) == "function" then
            ReaderFooter.textGeneratorMap.pages_left_book = function(footer)
                local res = orig_pages_left_book(footer)
                if config.single_slash_enabled and type(res) == "string" then
                    return (res:gsub(" // ", " / "))
                end
                return res
            end
        end
    end
end

local Makstuff = WidgetContainer:extend{
    name = "makstuff",
    is_doc_only = false,
}

Makstuff.config = config
Makstuff.defaults = DEFAULTS
Makstuff.frontlight = Frontlight

function Makstuff:getPluginDir()
    return pluginDir()
end

function Makstuff:saveConfig()
    saveConfig()
end

function Makstuff:onDispatcherRegisterActions()
    Dispatcher:registerAction("makstuff_reset_book_layouts", {
        category = "none",
        event = "MakstuffResetBookLayouts",
        title = _("Makstuff: Reset Book Layouts"),
        general = true,
    })
    Dispatcher:registerAction("makstuff_settings", {
        category = "none",
        event = "MakstuffOpenSettings",
        title = _("Makstuff: Settings"),
        general = true,
    })
end

function Makstuff:init()
    loadConfig()
    installHooks()
    Frontlight.installHooks(config, saveConfig)
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function Makstuff:refreshView()
    if self.view then
        if self.view.footer and type(self.view.footer.updateFooterTextGenerator) == "function" then
            pcall(self.view.footer.updateFooterTextGenerator, self.view.footer)
        end
        UIManager:setDirty(self.view, "full")
    end
end

function Makstuff:promptResetBookLayouts()
    if not config.layout_reset_enabled then
        UIManager:show(InfoMessage:new{
            text = _("Reset Book Layouts is disabled in Makstuff Settings."),
            timeout = 3,
        })
        return true
    end

    UIManager:show(ConfirmBox:new{
        text = _("Remove all custom book layout settings (fonts, margins, spacing, style tweaks) so every book inherits your global defaults?\n\nReading progress, bookmarks, and highlights will be kept."),
        ok_text = _("Reset layouts"),
        cancel_text = _("Cancel"),
        ok_callback = function()
            local ok, stats_or_err = pcall(LayoutReset.resetAllBooks)
            if not ok then
                logger.err("Makstuff LayoutReset failed:", stats_or_err)
                UIManager:show(InfoMessage:new{
                    text = _("Failed to reset book layouts:\n") .. tostring(stats_or_err),
                })
                return
            end
            local stats = stats_or_err
            local msg
            if stats.modified == 0 and not stats.current_book_reset then
                msg = string.format(_("Checked %d book(s). No custom layout overrides found."), stats.scanned)
            else
                msg = string.format(
                    _("Reset custom layout settings for %d of %d book(s) (%d setting(s) cleared)."),
                    stats.modified, stats.scanned, stats.keys_removed
                )
                if stats.current_book_reset then
                    msg = msg .. "\n\n" .. _("Reopen the current book to apply your global defaults.")
                end
            end
            UIManager:show(InfoMessage:new{
                text = msg,
                timeout = 5,
            })
        end,
    })
    return true
end

function Makstuff:onMakstuffResetBookLayouts()
    return self:promptResetBookLayouts()
end

function Makstuff:onMakstuffOpenSettings()
    return SettingsUI.show(self)
end

-- Standard launcher entry points recognized by ZenOS App Launcher.
function Makstuff:open()
    return SettingsUI.show(self)
end

function Makstuff:show()
    return SettingsUI.show(self)
end

function Makstuff:addToMainMenu(menu_items)
    menu_items.makstuff = {
        text = _("Makstuff"),
        sorting_hint = "more_tools",
        callback = function()
            SettingsUI.show(self)
        end,
    }
end

return Makstuff
