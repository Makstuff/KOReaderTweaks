--[[--
Manual reset of all custom per-book layout settings to KOReader global defaults.

Clears per-book layout overrides (`copt_*`, `kopt_*`, `style_tweaks`,
`font_face`, `font_family_fonts`, and legacy `_default_sync_versions`) across
all books while preserving reading progress, bookmarks, highlights, and stats.
--]]

local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local LayoutReset = {}

local function isLayoutKey(key)
    if type(key) ~= "string" then
        return false
    end
    return key:match("^copt_") ~= nil
        or key:match("^kopt_") ~= nil
        or key == "style_tweaks"
        or key == "font_face"
        or key == "font_family_fonts"
        or key == "_default_sync_versions"
end

local function stripLayoutKeys(settings)
    if not settings or type(settings.data) ~= "table" then
        return 0
    end
    local to_delete = {}
    for k, _ in pairs(settings.data) do
        if isLayoutKey(k) then
            to_delete[#to_delete + 1] = k
        end
    end
    for i = 1, #to_delete do
        settings:delSetting(to_delete[i])
    end
    return #to_delete
end

local function normalizePath(path)
    if type(path) ~= "string" then
        return nil
    end
    return (path:gsub("/+", "/"):gsub("/$", ""))
end

local function collectMetadataInSdr(sdr_dir, found)
    local ok, iter, dir_obj = pcall(lfs.dir, sdr_dir)
    if not ok or not iter then
        return
    end
    for entry in iter, dir_obj do
        if entry:match("^metadata%..*%.lua$") then
            local full = normalizePath(sdr_dir .. "/" .. entry)
            if full then
                found[full] = true
            end
        end
    end
end

local function scanDirForSdr(root_dir, found, visited_dirs, depth)
    depth = depth or 0
    if depth > 12 then
        return
    end
    local norm = normalizePath(root_dir)
    if not norm or visited_dirs[norm] then
        return
    end
    visited_dirs[norm] = true

    local ok, iter, dir_obj = pcall(lfs.dir, norm)
    if not ok or not iter then
        return
    end
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." then
            local full = norm .. "/" .. entry
            local attr = lfs.attributes(full, "mode")
            if attr == "directory" then
                if entry:sub(-4) == ".sdr" then
                    collectMetadataInSdr(full, found)
                elseif entry:sub(1, 1) ~= "." then
                    -- Skip hidden system directories (.adds, .kobo, .git, etc.)
                    scanDirForSdr(full, found, visited_dirs, depth + 1)
                end
            elseif attr == "file" and entry:match("^metadata%..*%.lua$") then
                found[normalizePath(full)] = true
            end
        end
    end
end

--- Reset custom layout settings across all discovered books.
-- @return table stats { scanned = number, modified = number, keys_removed = number, current_book_reset = boolean }
function LayoutReset.resetAllBooks()
    local found = {}
    local visited = {}

    -- 1. Central docsettings / hashdocsettings directories (if used).
    if type(DataStorage.getDocSettingsDir) == "function" then
        local dir = DataStorage:getDocSettingsDir()
        if dir and lfs.attributes(dir, "mode") == "directory" then
            scanDirForSdr(dir, found, visited, 0)
        end
    end
    local hash_dir = DataStorage:getDataDir() .. "/hashdocsettings"
    if lfs.attributes(hash_dir, "mode") == "directory" then
        scanDirForSdr(hash_dir, found, visited, 0)
    end

    -- 2. User library root (home_dir and /mnt/onboard on Kobo).
    local home_dir = G_reader_settings and G_reader_settings:readSetting("home_dir")
    if type(home_dir) == "string" and lfs.attributes(home_dir, "mode") == "directory" then
        scanDirForSdr(home_dir, found, visited, 0)
    end
    if lfs.attributes("/mnt/onboard", "mode") == "directory" then
        scanDirForSdr("/mnt/onboard", found, visited, 0)
    end

    -- 3. Any books in ReadHistory (in case they live outside home_dir).
    local ok_hist, ReadHistory = pcall(require, "readhistory")
    if ok_hist and ReadHistory and type(ReadHistory.hist) == "table" then
        for _, item in ipairs(ReadHistory.hist) do
            if type(item) == "table" and type(item.file) == "string" then
                local ok_sf, sf = pcall(DocSettings.getSidecarFile, DocSettings, item.file)
                if ok_sf and type(sf) == "string" and lfs.attributes(sf, "mode") == "file" then
                    found[normalizePath(sf)] = true
                end
            end
        end
    end

    -- 4. Clean up legacy global tracking keys left by old 2-sync-defaults patch.
    if G_reader_settings then
        if G_reader_settings:has("_default_sync_seq") then
            G_reader_settings:delSetting("_default_sync_seq")
        end
        if G_reader_settings:has("_default_sync_versions") then
            G_reader_settings:delSetting("_default_sync_versions")
        end
    end

    -- 5. Strip layout keys from every discovered metadata file.
    local scanned = 0
    local modified = 0
    local keys_removed = 0

    for meta_path, _ in pairs(found) do
        scanned = scanned + 1
        local ok_open, ls = pcall(LuaSettings.open, LuaSettings, meta_path)
        if ok_open and ls then
            local removed = stripLayoutKeys(ls)
            if removed > 0 then
                ls:flush()
                modified = modified + 1
                keys_removed = keys_removed + removed
            end
        else
            logger.warn("Makstuff LayoutReset: failed to open", meta_path)
        end
    end

    -- 6. If a book is currently open in ReaderUI, also strip its in-memory doc_settings.
    local current_book_reset = false
    local ok_reader, ReaderUI = pcall(require, "apps/reader/readerui")
    if ok_reader and ReaderUI and ReaderUI.instance and ReaderUI.instance.doc_settings then
        local removed = stripLayoutKeys(ReaderUI.instance.doc_settings)
        if removed > 0 then
            ReaderUI.instance.doc_settings:flush()
            current_book_reset = true
            keys_removed = keys_removed + removed
        end
    end

    logger.info(string.format(
        "Makstuff LayoutReset: scanned=%d modified=%d keys_removed=%d current_book=%s",
        scanned, modified, keys_removed, tostring(current_book_reset)
    ))

    return {
        scanned = scanned,
        modified = modified,
        keys_removed = keys_removed,
        current_book_reset = current_book_reset,
    }
end

return LayoutReset
