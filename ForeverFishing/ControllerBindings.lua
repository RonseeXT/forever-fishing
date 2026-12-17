-- Forever Fishing
-- Copyright © 2026 Hamish336. All Rights Reserved.
-- Applies to original Forever Fishing code and assets only.
-- Blizzard-owned assets and trademarks remain property of Blizzard Entertainment.
-- Unauthorized redistribution or modification is prohibited.
local FF = _G.ForeverFishing
local api = { version = 1 }
FF.ControllerBindings = api

local requests, dirty, scheduled
local callbacks = {}

local function InCombat()
    return InCombatLockdown and InCombatLockdown()
end

function api:IsRequested(key)
    return requests ~= nil and type(key) == "string"
        and not (issecretvalue and issecretvalue(key)) and not InCombat() and requests[key] == true
end

function api:RegisterCallback(callback)
    if type(callback) ~= "function" then return false end
    callbacks[callback] = true
    return true
end

function api:UnregisterCallback(callback)
    if type(callback) == "function" then callbacks[callback] = nil end
    if not next(callbacks) then dirty = nil end
end

local function Notify()
    scheduled = nil
    if not dirty or InCombat() then return end
    dirty = nil
    local listeners = {}
    for callback in pairs(callbacks) do listeners[#listeners + 1] = callback end
    for _, callback in ipairs(listeners) do
        if callbacks[callback] then
            local ok, failure = pcall(callback, api)
            if not ok and geterrorhandler then pcall(geterrorhandler(), failure) end
        end
    end
end

local function SameKeys(previous, current)
    if not previous or not current then return previous == current end
    for key in pairs(previous) do if not current[key] then return false end end
    for key in pairs(current) do if not previous[key] then return false end end
    return true
end

function FF:UpdateControllerBindingRequests(routes)
    local current
    if routes and self:IsFishingSessionOpen() then
        local toggle = self.fishingActions.open.target
        for key, route in pairs(routes) do
            if route.button ~= toggle and self:IsFishingGamepadKey(key) then
                current = current or {}
                current[key] = true
            end
        end
    end
    if not SameKeys(requests, current) then
        requests = current
        dirty = next(callbacks) ~= nil
    end
    -- Give consumers the current set outside native UI and binding dispatch.
    -- A change made in combat is delivered at the next safe reconciliation.
    if dirty and not scheduled and not InCombat() then
        scheduled = true
        C_Timer.After(0, Notify)
    end
end
