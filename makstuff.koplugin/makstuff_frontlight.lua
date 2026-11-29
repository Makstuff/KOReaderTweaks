--[[--
Per-mode (Light Mode vs. Dark Mode) frontlight brightness & warmth manager.

Stores independent brightness and warmth settings for Light Mode and Dark Mode:
  - Whenever you adjust brightness or warmth (via ZenOS Quick Controls, KOReader
    sliders, gestures, etc.), the new values are saved to the currently active
    mode's profile.
  - Whenever you switch between Light Mode and Dark Mode, the target mode's
    saved brightness and warmth are applied automatically.
--]]

local Device = require("device")
local Event = require("ui/event")
local Screen = Device.screen
local UIManager = require("ui/uimanager")
local logger = require("logger")

local Frontlight = {}

local hooks_installed = false
local session_synced = false
local applying_profile = false

function Frontlight.hasFrontlight()
    return Device:hasFrontlight() and Device:getPowerDevice() ~= nil
end

function Frontlight.hasWarmth()
    return Device:hasFrontlight() and Device:hasNaturalLight() and Device:getPowerDevice() ~= nil
end

function Frontlight.getMaxBrightness()
    local powerd = Device:getPowerDevice()
    return (powerd and tonumber(powerd.fl_max)) or 100
end

function Frontlight.getMinBrightness()
    local powerd = Device:getPowerDevice()
    return (powerd and tonumber(powerd.fl_min)) or 0
end

--- Read current live frontlight state from hardware/powerd.
-- Brightness 0 means the frontlight is turned off.
function Frontlight.readHardwareState()
    if not Frontlight.hasFrontlight() then
        return nil, nil
    end
    local powerd = Device:getPowerDevice()
    local is_on = true
    if type(powerd.isFrontlightOn) == "function" then
        is_on = powerd:isFrontlightOn() and true or false
    end
    local brightness = 0
    if is_on and type(powerd.frontlightIntensity) == "function" then
        brightness = tonumber(powerd:frontlightIntensity()) or 0
    end
    local warmth = 0
    if Device:hasNaturalLight() and type(powerd.frontlightWarmth) == "function" then
        warmth = tonumber(powerd:frontlightWarmth()) or 0
    end
    return brightness, warmth
end

--- Seed unset Light/Dark profile values from current hardware state on first run.
function Frontlight.ensureInitialized(config, save_fn)
    if config.light_brightness ~= nil and config.dark_brightness ~= nil then
        return
    end
    local cur_b, cur_w = Frontlight.readHardwareState()
    cur_b = cur_b or 0
    cur_w = cur_w or 0
    local dirty = false
    if config.light_brightness == nil then
        config.light_brightness = cur_b
        dirty = true
    end
    if config.light_warmth == nil then
        config.light_warmth = cur_w
        dirty = true
    end
    if config.dark_brightness == nil then
        config.dark_brightness = cur_b
        dirty = true
    end
    if config.dark_warmth == nil then
        config.dark_warmth = cur_w
        dirty = true
    end
    if dirty and type(save_fn) == "function" then
        save_fn()
    end
end

--- Capture current hardware brightness/warmth into the given mode's profile.
function Frontlight.captureMode(is_dark, config, save_fn)
    if applying_profile or not Frontlight.hasFrontlight() then
        return
    end
    local cur_b, cur_w = Frontlight.readHardwareState()
    if cur_b == nil then
        return
    end
    local changed = false
    if is_dark then
        if config.dark_brightness ~= cur_b then
            config.dark_brightness = cur_b
            changed = true
        end
        if Device:hasNaturalLight() and cur_w ~= nil and config.dark_warmth ~= cur_w then
            config.dark_warmth = cur_w
            changed = true
        end
    else
        if config.light_brightness ~= cur_b then
            config.light_brightness = cur_b
            changed = true
        end
        if Device:hasNaturalLight() and cur_w ~= nil and config.light_warmth ~= cur_w then
            config.light_warmth = cur_w
            changed = true
        end
    end
    if changed and type(save_fn) == "function" then
        save_fn()
    end
end

--- Apply the saved brightness & warmth for `is_dark` to hardware.
function Frontlight.applyMode(is_dark, config)
    if not Frontlight.hasFrontlight() then
        return
    end
    local powerd = Device:getPowerDevice()
    local target_b = is_dark and config.dark_brightness or config.light_brightness
    local target_w = is_dark and config.dark_warmth or config.light_warmth

    applying_profile = true
    local ok, err = pcall(function()
        if Device:hasNaturalLight() and target_w ~= nil and type(powerd.setWarmth) == "function" then
            local clamped_w = math.max(0, math.min(100, math.floor(target_w + 0.5)))
            powerd:setWarmth(clamped_w)
        end

        if target_b ~= nil then
            local b = math.floor(target_b + 0.5)
            if b <= 0 then
                if type(powerd.isFrontlightOn) == "function" and powerd:isFrontlightOn()
                    and type(powerd.turnOffFrontlight) == "function" then
                    powerd:turnOffFrontlight()
                elseif type(powerd.setIntensity) == "function" then
                    powerd:setIntensity(0)
                end
            else
                local fl_min = math.max(1, Frontlight.getMinBrightness())
                local fl_max = Frontlight.getMaxBrightness()
                local clamped_b = math.max(fl_min, math.min(fl_max, b))
                if type(powerd.setIntensity) == "function" then
                    powerd:setIntensity(clamped_b)
                end
                if type(powerd.isFrontlightOn) == "function" and not powerd:isFrontlightOn()
                    and type(powerd.turnOnFrontlight) == "function" then
                    powerd:turnOnFrontlight()
                    if type(powerd.setIntensity) == "function" then
                        powerd:setIntensity(clamped_b)
                    end
                end
            end
        end
    end)
    applying_profile = false

    if not ok then
        logger.err("Makstuff Frontlight: failed to apply profile:", err)
    else
        UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    end
end

--- Install Screen:toggleNightMode and powerd hooks once per KOReader session.
function Frontlight.installHooks(config, save_fn)
    Frontlight.ensureInitialized(config, save_fn)

    if not hooks_installed then
        hooks_installed = true

        -- 1. Hook Screen:toggleNightMode (the universal choke-point used by
        --    KOReader menus, gestures, ZenOS Quick Controls, and schedules).
        if type(Screen.toggleNightMode) == "function" then
            local orig_toggleNightMode = Screen.toggleNightMode
            function Screen:toggleNightMode(...)
                local was_dark = self.night_mode and true or false
                if config.mode_lighting_enabled and not applying_profile then
                    Frontlight.captureMode(was_dark, config, save_fn)
                end
                local res = orig_toggleNightMode(self, ...)
                local is_dark = self.night_mode and true or false
                if config.mode_lighting_enabled and is_dark ~= was_dark then
                    Frontlight.applyMode(is_dark, config)
                end
                return res
            end
        end

        -- 2. Hook powerd methods so manual brightness/warmth adjustments are
        --    immediately remembered for the currently active mode.
        local powerd = Device:getPowerDevice()
        if powerd then
            local methods = {
                "setIntensity",
                "setWarmth",
                "turnOnFrontlight",
                "turnOffFrontlight",
                "toggleFrontlight",
            }
            for _, method in ipairs(methods) do
                local orig = powerd[method]
                if type(orig) == "function" then
                    powerd[method] = function(pd_self, ...)
                        local r1, r2, r3 = orig(pd_self, ...)
                        if config.mode_lighting_enabled and not applying_profile then
                            Frontlight.captureMode(Screen.night_mode and true or false, config, save_fn)
                        end
                        return r1, r2, r3
                    end
                end
            end
        end
    end

    -- Apply active mode's profile once on session startup if enabled.
    if not session_synced then
        session_synced = true
        if config.mode_lighting_enabled then
            Frontlight.applyMode(Screen.night_mode and true or false, config)
        end
    end
end

return Frontlight
