--[[--
Automatic & manual reading statistics sync to Cloud Storage (Dropbox, etc.)
with non-blocking Wi-Fi management, background HTTPS transfers (zero UI freeze),
and next-day retry on failure.
--]]

local DataStorage = require("datastorage")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local _ = require("gettext")

local StatsSync = {}

-- 5s lets MTK Kobo Bluetooth finish its ~3-4s wake/Wi-Fi init cycle first.
local SETTLE_DELAY_SEC = 5
local WIFI_POLL_INTERVAL_SEC = 0.5
local WIFI_TIMEOUT_SEC = 25
local SUBPROC_POLL_INTERVAL_SEC = 0.2
local SUBPROC_TIMEOUT_SEC = 45
local MAX_412_RETRIES = 3

local TMP_DL_RESULT = "/tmp/makstuff_stats_dl.tmp"
local TMP_UL_RESULT = "/tmp/makstuff_stats_ul.tmp"

-- Runtime state (shared across the session so only one sync runs at a time).
local state = {
    in_progress = false,
    pending_trigger = nil,
    poll_fn = nil,
    turned_on_by_us = false,
    active_pid = nil,
    standby_prevented = false,
}

local function todayStr(now)
    return os.date("%Y-%m-%d", now or os.time())
end

local function startOfDay(ts)
    local t = os.date("*t", ts)
    return os.time({
        year = t.year,
        month = t.month,
        day = t.day,
        hour = 0,
        min = 0,
        sec = 0,
    })
end

local function getIntervalDays(config)
    local days = math.floor(tonumber(config.stats_sync_interval_days) or 7)
    if days < 1 then
        days = 1
    end
    return days
end

local function showToast(text, timeout)
    UIManager:show(Notification:new{
        text = text,
        timeout = timeout or 3,
    })
end

local function resolveSyncServer(ui)
    if G_reader_settings then
        local stats_settings = G_reader_settings:readSetting("statistics")
        if type(stats_settings) == "table" and type(stats_settings.sync_server) == "table" then
            return stats_settings.sync_server
        end
    end
    if ui and ui.statistics and ui.statistics.settings and type(ui.statistics.settings.sync_server) == "table" then
        return ui.statistics.settings.sync_server
    end
    return nil
end

local function isCallable(v)
    if type(v) == "function" then
        return true
    end
    if type(v) == "table" then
        local mt = getmetatable(v)
        return mt ~= nil and type(mt.__call) == "function"
    end
    return false
end

local function resolveSyncCallback(ui)
    if ui and ui.statistics and isCallable(ui.statistics.onSync) then
        return ui.statistics.onSync
    end
    return nil
end

function StatsSync.isDue(config, now)
    if not config or not config.stats_sync_enabled then
        return false
    end
    now = now or os.time()
    local today = todayStr(now)
    if config.stats_sync_last_attempt_date == today then
        return false
    end

    local last_success = tonumber(config.stats_sync_last_success) or 0
    if last_success <= 0 then
        return true
    end

    local interval = getIntervalDays(config)
    local days_since = math.floor((startOfDay(now) - startOfDay(last_success)) / 86400 + 0.5)
    return days_since >= interval
end

function StatsSync.formatLastSync(config)
    local last_success = config and tonumber(config.stats_sync_last_success) or 0
    if last_success <= 0 then
        return _("Never")
    end
    return os.date("%Y-%m-%d %H:%M", last_success)
end

function StatsSync.formatNextSync(config)
    if not config or not config.stats_sync_enabled then
        return _("Disabled")
    end
    local now = os.time()
    local today = todayStr(now)
    local today_ts = startOfDay(now)
    local interval = getIntervalDays(config)
    local last_success = tonumber(config.stats_sync_last_success) or 0

    if last_success <= 0 then
        if config.stats_sync_last_attempt_date == today then
            return os.date("%Y-%m-%d", today_ts + 86400) .. " (" .. _("retry") .. ")"
        end
        return _("On next wake")
    end

    local due_ts = startOfDay(last_success) + interval * 86400
    if due_ts <= today_ts then
        if config.stats_sync_last_attempt_date == today then
            return os.date("%Y-%m-%d", today_ts + 86400) .. " (" .. _("retry") .. ")"
        end
        return _("On next wake")
    end
    return os.date("%Y-%m-%d", due_ts)
end

function StatsSync.isBusy()
    return state.in_progress
end

local function clearPendingTimers()
    if state.pending_trigger then
        UIManager:unschedule(state.pending_trigger)
        state.pending_trigger = nil
    end
    if state.poll_fn then
        UIManager:unschedule(state.poll_fn)
        state.poll_fn = nil
    end
end

local function setStandbyPrevented(prevent)
    if prevent and not state.standby_prevented then
        state.standby_prevented = true
        pcall(UIManager.preventStandby, UIManager)
    elseif not prevent and state.standby_prevented then
        state.standby_prevented = false
        pcall(UIManager.allowStandby, UIManager)
    end
end

local function killActiveSubprocess()
    if state.active_pid then
        local pid = state.active_pid
        state.active_pid = nil
        pcall(function()
            ffi.C.kill(pid, 9)
        end)
        pcall(ffiUtil.isSubProcessDone, pid)
    end
end

local function cleanupTempFiles()
    os.remove(TMP_DL_RESULT)
    os.remove(TMP_UL_RESULT)
    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    os.remove(db_path .. ".temp")
end

local function enableWifiSilently()
    -- Prefer ZenOS's non-blocking toggleWifiOn (interactive=false suppresses notices).
    if NetworkMgr._zen_nonblocking_wifi and type(NetworkMgr.toggleWifiOn) == "function" then
        pcall(NetworkMgr.toggleWifiOn, NetworkMgr, nil, false, false)
    else
        pcall(NetworkMgr.turnOnWifi, NetworkMgr, nil, false)
    end
end

local function restoreWifiIfNeeded()
    if state.turned_on_by_us then
        state.turned_on_by_us = false
        if NetworkMgr._zen_nonblocking_wifi and type(NetworkMgr.toggleWifiOff) == "function" then
            pcall(NetworkMgr.toggleWifiOff, NetworkMgr, nil, false)
        else
            pcall(NetworkMgr.turnOffWifi, NetworkMgr)
        end
    end
end

function StatsSync.cancelPending()
    clearPendingTimers()
    killActiveSubprocess()
    if state.in_progress then
        state.in_progress = false
        cleanupTempFiles()
        setStandbyPrevented(false)
        restoreWifiIfNeeded()
    end
end

local function writeLines(path, lines)
    local f = io.open(path, "w")
    if not f then
        return
    end
    for i = 1, #lines do
        local v = lines[i]
        if v == nil then
            v = ""
        else
            v = tostring(v):gsub("[\r\n]", " ")
        end
        f:write(v, "\n")
    end
    f:close()
end

local function readLines(path)
    local f = io.open(path, "r")
    if not f then
        return nil
    end
    local lines = {}
    for line in f:lines() do
        lines[#lines + 1] = line
    end
    f:close()
    return lines
end

local function runInBackground(worker_fn, on_done)
    local pid = ffiUtil.runInSubProcess(worker_fn)
    if not pid then
        on_done(false, "fork_failed")
        return
    end
    state.active_pid = pid
    local deadline = os.time() + SUBPROC_TIMEOUT_SEC

    local function poll()
        state.poll_fn = nil
        if not state.in_progress or state.active_pid ~= pid then
            return
        end
        if ffiUtil.isSubProcessDone(pid) then
            state.active_pid = nil
            on_done(true, nil)
            return
        end
        if os.time() >= deadline then
            killActiveSubprocess()
            on_done(false, "timeout")
            return
        end
        state.poll_fn = poll
        UIManager:scheduleIn(SUBPROC_POLL_INTERVAL_SEC, poll)
    end

    state.poll_fn = poll
    UIManager:scheduleIn(SUBPROC_POLL_INTERVAL_SEC, poll)
end

local function buildServerCopy(cloud, server)
    local server_copy = {}
    for k, v in pairs(server) do
        server_copy[k] = v
    end

    -- KOReader's Cloud:sync sometimes persists an expired 4-hour Dropbox access token
    -- (password="sl....", username=true) into statistics.sync_server. If so, recover
    -- the permanent refresh token from cloudstorage.lua (ui.cloudstorage.servers).
    if server_copy.type == "dropbox"
        and server_copy.address and server_copy.address ~= ""
        and (server_copy.username or (type(server_copy.password) == "string" and server_copy.password:sub(1, 3) == "sl."))
        and type(cloud.servers) == "table"
    then
        for _, cs in ipairs(cloud.servers) do
            if cs.type == "dropbox"
                and (cs.address == server_copy.address or cs.name == server_copy.name)
                and type(cs.password) == "string"
                and cs.password ~= ""
                and cs.password:sub(1, 3) ~= "sl."
            then
                server_copy.password = cs.password
                server_copy.username = nil
                logger.info("Makstuff StatsSync: using Dropbox refresh token from cloudstorage.lua")
                break
            end
        end
    end

    return server_copy
end

local function formatFailureReason(reason)
    if reason == "no_wifi" then
        return _("no Wi-Fi")
    elseif reason == "auth" then
        return _("cloud auth error")
    elseif reason == "no_provider" then
        return _("cloud provider unavailable")
    elseif reason == "no_server" then
        return _("no cloud server configured")
    elseif reason == "merge" then
        return _("database merge error")
    elseif reason == "timeout" then
        return _("network timeout")
    elseif reason == "exception" then
        return _("unexpected error")
    elseif type(reason) == "string" then
        local dl = reason:match("^download:(.+)$")
        if dl then
            return string.format(_("download error (%s)"), dl)
        end
        local ul = reason:match("^upload:(.+)$")
        if ul then
            return string.format(_("upload error (%s)"), ul)
        end
        return reason
    end
    return _("unknown error")
end

local function finishSync(config, save_fn, is_manual, success, reason, on_complete_cb)
    clearPendingTimers()
    killActiveSubprocess()
    state.in_progress = false
    setStandbyPrevented(false)

    local now = os.time()
    local today = todayStr(now)
    if success then
        config.stats_sync_last_success = now
        config.stats_sync_last_attempt_date = today
    elseif not is_manual then
        config.stats_sync_last_attempt_date = today
    end
    if type(save_fn) == "function" then
        pcall(save_fn)
    end
    if G_reader_settings and type(G_reader_settings.flush) == "function" then
        pcall(G_reader_settings.flush, G_reader_settings)
    end

    restoreWifiIfNeeded()

    if success then
        logger.info("Makstuff StatsSync: sync succeeded")
        showToast(_("Stats synced to cloud."), 2)
    else
        logger.warn("Makstuff StatsSync: sync failed:", reason)
        local detail = formatFailureReason(reason)
        if is_manual then
            showToast(string.format(_("Stats sync failed: %s."), detail), 4)
        else
            showToast(string.format(_("Stats sync failed (%s) — will retry tomorrow."), detail), 4)
        end
    end

    if type(on_complete_cb) == "function" then
        pcall(on_complete_cb, success, reason)
    end
end

local function startAsyncCloudSync(ui, server, sync_cb, on_done)
    local cloud = ui and ui.cloudstorage
    local provider = cloud and cloud.providers and server and server.type and cloud.providers[server.type]
    if not provider then
        on_done(false, "no_provider")
        return
    end

    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local file_name = ffiUtil.basename(db_path)
    local income_file_path = db_path .. ".temp"
    local cached_file_path = db_path .. ".sync"
    local server_copy = buildServerCopy(cloud, server)
    local remote_base = server_copy.url or ""
    local remote_file = remote_base .. "/" .. file_name
    local attempts = 0

    local function runAttempt()
        attempts = attempts + 1
        os.remove(income_file_path)
        os.remove(TMP_DL_RESULT)
        os.remove(TMP_UL_RESULT)

        -- Step 1: Refresh OAuth token (if applicable) + download remote file in background.
        runInBackground(function()
            provider.base = server_copy
            local ok_dl, res_lines = pcall(function()
                if type(provider.genAccessToken) == "function" then
                    if not provider.genAccessToken() then
                        return { "err", "auth" }
                    end
                end
                local code, etag = provider.downloadFile(remote_file, income_file_path)
                return { "ok", tostring(code or ""), tostring(etag or ""), tostring(server_copy.password or ""), server_copy.username and "1" or "0" }
            end)
            if ok_dl and type(res_lines) == "table" then
                writeLines(TMP_DL_RESULT, res_lines)
            else
                writeLines(TMP_DL_RESULT, { "err", "exception" })
            end
        end, function(done_ok, done_err)
            if not state.in_progress then
                return
            end
            if not done_ok then
                os.remove(income_file_path)
                os.remove(TMP_DL_RESULT)
                on_done(false, done_err or "timeout")
                return
            end

            local lines = readLines(TMP_DL_RESULT)
            os.remove(TMP_DL_RESULT)
            if not lines or lines[1] ~= "ok" then
                os.remove(income_file_path)
                on_done(false, (lines and lines[2] ~= "" and lines[2]) or "exception")
                return
            end

            local code_response = tonumber(lines[2]) or lines[2]
            local etag = lines[3] ~= "" and lines[3] or nil
            -- Reuse the freshly generated short-lived access token for upload.
            if lines[4] and lines[4] ~= "" then
                server_copy.password = lines[4]
                if lines[5] == "1" then
                    server_copy.username = true
                end
            end

            if code_response ~= 200 and code_response ~= 404
                and not (server_copy.type == "dropbox" and code_response == 409)
                and not (server_copy.type == "ftp" and code_response == 550)
            then
                os.remove(income_file_path)
                on_done(false, "download:" .. tostring(code_response))
                return
            end

            -- Step 2: Run local 3-way SQLite merge on the main thread (~20 ms).
            local ok_cb, cb_ret = pcall(sync_cb, db_path, cached_file_path, income_file_path)
            os.remove(income_file_path)
            if not ok_cb or not cb_ret then
                logger.err("Makstuff StatsSync: merge callback failed:", cb_ret)
                on_done(false, "merge")
                return
            end

            -- Step 3: Upload merged statistics.sqlite3 in background.
            runInBackground(function()
                provider.base = server_copy
                local ok_ul, code = pcall(function()
                    return provider.uploadFile(remote_base, db_path, etag, true)
                end)
                if ok_ul then
                    writeLines(TMP_UL_RESULT, { "ok", tostring(code or "") })
                else
                    writeLines(TMP_UL_RESULT, { "err", "exception" })
                end
            end, function(ul_ok, ul_err)
                if not state.in_progress then
                    return
                end
                if not ul_ok then
                    os.remove(TMP_UL_RESULT)
                    on_done(false, ul_err or "timeout")
                    return
                end

                local ul_lines = readLines(TMP_UL_RESULT)
                os.remove(TMP_UL_RESULT)
                if not ul_lines or ul_lines[1] ~= "ok" then
                    on_done(false, (ul_lines and ul_lines[2] ~= "" and ul_lines[2]) or "exception")
                    return
                end

                local ul_code = tonumber(ul_lines[2]) or ul_lines[2] or 412
                if ul_code == 412 and attempts < MAX_412_RETRIES then
                    runAttempt()
                    return
                end

                if type(ul_code) == "number" and ul_code >= 200 and ul_code < 300 then
                    os.remove(cached_file_path)
                    ffiUtil.copyFile(db_path, cached_file_path)
                    on_done(true, nil)
                else
                    on_done(false, "upload:" .. tostring(ul_code))
                end
            end)
        end)
    end

    runAttempt()
end

function StatsSync.runSync(ui, config, save_fn, is_manual, on_complete_cb)
    if state.in_progress then
        if is_manual then
            showToast(_("Stats sync already in progress…"), 2)
        end
        return false
    end

    local server = resolveSyncServer(ui)
    local sync_cb = resolveSyncCallback(ui)
    if not server or not server.type then
        logger.info("Makstuff StatsSync: skipped (no sync server configured)")
        if is_manual then
            showToast(_("Stats sync: configure Cloud Sync in Reading Statistics first."), 3)
        end
        return false
    end
    if not sync_cb then
        logger.warn("Makstuff StatsSync: skipped (statistics.onSync unavailable)")
        if is_manual then
            showToast(_("Stats sync: Statistics plugin is unavailable."), 3)
        end
        return false
    end

    logger.info("Makstuff StatsSync: starting sync (manual=", is_manual and true or false, ")")
    clearPendingTimers()
    state.in_progress = true
    state.turned_on_by_us = false
    setStandbyPrevented(true)

    local function runTransfer()
        if not state.in_progress then
            return
        end
        UIManager:nextTick(function()
            if not state.in_progress then
                return
            end
            startAsyncCloudSync(ui, server, sync_cb, function(ok, reason)
                finishSync(config, save_fn, is_manual, ok, reason, on_complete_cb)
            end)
        end)
    end

    pcall(NetworkMgr.queryNetworkState, NetworkMgr)
    local wifi_was_on = NetworkMgr:isWifiOn()
    if NetworkMgr:isConnected() then
        runTransfer()
        return true
    end

    state.turned_on_by_us = not wifi_was_on
    enableWifiSilently()

    local deadline = os.time() + WIFI_TIMEOUT_SEC
    local function pollWifi()
        state.poll_fn = nil
        if not state.in_progress then
            return
        end
        pcall(NetworkMgr.queryNetworkState, NetworkMgr)
        if NetworkMgr:isConnected() then
            runTransfer()
            return
        end
        if os.time() >= deadline then
            finishSync(config, save_fn, is_manual, false, "no_wifi", on_complete_cb)
            return
        end
        state.poll_fn = pollWifi
        UIManager:scheduleIn(WIFI_POLL_INTERVAL_SEC, pollWifi)
    end

    state.poll_fn = pollWifi
    UIManager:scheduleIn(WIFI_POLL_INTERVAL_SEC, pollWifi)
    return true
end

function StatsSync.scheduleIfDue(ui, config, save_fn)
    if state.in_progress or state.pending_trigger then
        return false
    end
    if not StatsSync.isDue(config) then
        return false
    end

    -- Defer server/callback resolution until after SETTLE_DELAY_SEC so plugins
    -- loaded alphabetically after makstuff (e.g. statistics) are initialized.
    local function trigger()
        state.pending_trigger = nil
        if StatsSync.isDue(config) then
            StatsSync.runSync(ui, config, save_fn, false)
        end
    end

    logger.info("Makstuff StatsSync: due, scheduling auto-sync in", SETTLE_DELAY_SEC, "s")
    state.pending_trigger = trigger
    UIManager:scheduleIn(SETTLE_DELAY_SEC, trigger)
    return true
end

return StatsSync
