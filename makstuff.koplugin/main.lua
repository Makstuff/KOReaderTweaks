--[[--
Makstuff — Lightweight KOReader / ZenOS companion plugin.

Features (toggleable from the Makstuff Settings page):
  1. Smart Image Invert (Dark Mode): per-picture luminance analysis that
     inverts primarily white/light pictures, renders primarily black/dark
     pictures as-is, trims pure-white outer SVG cover sidebars, and safeguards
     thin divider rules & small inline icons.
  2. Single-Slash Page Counters: replaces " // " / double fraction slash with
     a clean single " / " in chapter and book page counters.
  3. Auto-Sync Reading Stats: periodically turns on Wi-Fi silently on wake or
     boot, syncs statistics.sqlite3 to Cloud Storage (Dropbox), and turns Wi-Fi
     back off, retrying the next day on failure.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CreDocument = require("document/credocument")
local Dispatcher = require("dispatcher")
local ReaderFooter = require("apps/reader/modules/readerfooter")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local Analyzer = require("makstuff_analyzer")
local SettingsUI = require("makstuff_settings")
local StatsSync = require("makstuff_stats_sync")

local SETTING_PREFIX = "makstuff_"

local DEFAULTS = {
    smart_image_invert_enabled = true,
    threshold = 128,      -- 0..256 (50% brightness)
    min_image_size = 48,  -- pixels
    single_slash_enabled = true,
    stats_sync_enabled = true,
    stats_sync_interval_days = 7,
    stats_sync_last_success = 0,
    stats_sync_last_attempt_date = "",
}

-- Shared runtime config referenced by class-level hooks.
local config = {
    smart_image_invert_enabled = DEFAULTS.smart_image_invert_enabled,
    threshold = DEFAULTS.threshold,
    min_image_size = DEFAULTS.min_image_size,
    single_slash_enabled = DEFAULTS.single_slash_enabled,
    stats_sync_enabled = DEFAULTS.stats_sync_enabled,
    stats_sync_interval_days = DEFAULTS.stats_sync_interval_days,
    stats_sync_last_success = DEFAULTS.stats_sync_last_success,
    stats_sync_last_attempt_date = DEFAULTS.stats_sync_last_attempt_date,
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

local function loadConfig()
    if not G_reader_settings then
        return
    end
    config.smart_image_invert_enabled = readBool("smart_image_invert_enabled", DEFAULTS.smart_image_invert_enabled)
    config.threshold = tonumber(G_reader_settings:readSetting(SETTING_PREFIX .. "threshold")) or DEFAULTS.threshold
    config.min_image_size = tonumber(G_reader_settings:readSetting(SETTING_PREFIX .. "min_image_size")) or DEFAULTS.min_image_size
    config.single_slash_enabled = readBool("single_slash_enabled", DEFAULTS.single_slash_enabled)
    config.stats_sync_enabled = readBool("stats_sync_enabled", DEFAULTS.stats_sync_enabled)
    local interval = math.floor(tonumber(G_reader_settings:readSetting(SETTING_PREFIX .. "stats_sync_interval_days")) or DEFAULTS.stats_sync_interval_days)
    config.stats_sync_interval_days = interval >= 1 and interval or 1
    config.stats_sync_last_success = tonumber(G_reader_settings:readSetting(SETTING_PREFIX .. "stats_sync_last_success")) or DEFAULTS.stats_sync_last_success
    local last_attempt = G_reader_settings:readSetting(SETTING_PREFIX .. "stats_sync_last_attempt_date")
    config.stats_sync_last_attempt_date = type(last_attempt) == "string" and last_attempt or DEFAULTS.stats_sync_last_attempt_date
end

local function saveConfig()
    if not G_reader_settings then
        return
    end
    G_reader_settings:saveSetting(SETTING_PREFIX .. "smart_image_invert_enabled", config.smart_image_invert_enabled)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "threshold", config.threshold)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "min_image_size", config.min_image_size)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "single_slash_enabled", config.single_slash_enabled)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "stats_sync_enabled", config.stats_sync_enabled)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "stats_sync_interval_days", config.stats_sync_interval_days)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "stats_sync_last_success", config.stats_sync_last_success)
    G_reader_settings:saveSetting(SETTING_PREFIX .. "stats_sync_last_attempt_date", config.stats_sync_last_attempt_date)
end

-- Install class-level hooks once per KOReader session.
local hooks_installed = false
-- Ensure cold-boot auto-sync check only triggers once per KOReader launch (not on book switches).
local boot_sync_checked = false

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
Makstuff.stats_sync = StatsSync

function Makstuff:getPluginDir()
    return pluginDir()
end

function Makstuff:saveConfig()
    saveConfig()
end

function Makstuff:onDispatcherRegisterActions()
    Dispatcher:registerAction("makstuff_settings", {
        category = "none",
        event = "MakstuffOpenSettings",
        title = _("Makstuff: Settings"),
        general = true,
    })
    Dispatcher:registerAction("makstuff_sync_stats", {
        category = "none",
        event = "MakstuffSyncStats",
        title = _("Makstuff: Sync Stats Now"),
        general = true,
    })
end

function Makstuff:init()
    loadConfig()
    installHooks()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    if not boot_sync_checked then
        boot_sync_checked = true
        StatsSync.scheduleIfDue(self.ui, config, saveConfig)
    end
end

function Makstuff:onResume()
    StatsSync.scheduleIfDue(self.ui, config, saveConfig)
end

function Makstuff:onSuspend()
    StatsSync.cancelPending()
end

function Makstuff:syncStatsNow(on_complete_cb)
    return StatsSync.runSync(self.ui, config, saveConfig, true, on_complete_cb)
end

function Makstuff:onMakstuffSyncStats()
    self:syncStatsNow()
    return true
end

function Makstuff:refreshView()
    if self.view then
        if self.view.footer and type(self.view.footer.updateFooterTextGenerator) == "function" then
            pcall(self.view.footer.updateFooterTextGenerator, self.view.footer)
        end
        UIManager:setDirty(self.view, "full")
    end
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
