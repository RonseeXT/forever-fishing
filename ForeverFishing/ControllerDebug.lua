-- Forever Fishing
-- Copyright © 2026 Hamish336. All Rights Reserved.
-- Applies to original Forever Fishing code and assets only.
-- Blizzard-owned assets and trademarks remain property of Blizzard Entertainment.
-- Unauthorized redistribution or modification is prohibited.
local FF = _G.ForeverFishing

local BUTTONS = {
    "PAD1", "PAD2", "PAD3", "PAD4", "PADDUP", "PADDDOWN", "PADDLEFT", "PADDRIGHT",
    "PADLSHOULDER", "PADRSHOULDER", "PADLTRIGGER", "PADRTRIGGER", "PADLSTICK", "PADRSTICK", "PADBACK", "PADFORWARD",
    "PADPADDLE1", "PADPADDLE2", "PADPADDLE3", "PADPADDLE4",
}
local SHORTCUTS = {"open", "recast", "jump", "gear", "lure", "chef-menu", "utility-menu", "journal"}
local WINDOWS = {"WorldMapFrame", "QuestMapFrame", "MerchantFrame", "LootFrame", "ContainerFrameCombinedBags",
    "ContainerFrame1", "SettingsPanel", "GameMenuFrame", "StaticPopup1", "ControllerKeyboardWheel"}
local EVENTS = {
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "LUA_WARNING", "UI_ERROR_MESSAGE", "UPDATE_BINDINGS", "CVAR_UPDATE",
    "INPUT_DEVICE_INTERFACE_TRANSITION", "GAME_PAD_CONNECTED", "GAME_PAD_DISCONNECTED", "GAME_PAD_ACTIVE_CHANGED",
    "MODIFIER_STATE_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST",
    "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD", "PLAYER_LOGOUT", "LOOT_READY", "LOOT_OPENED", "LOOT_CLOSED",
    "MERCHANT_SHOW", "MERCHANT_CLOSED", "PLAYER_SOFT_INTERACT_CHANGED", "QUEST_LOG_UPDATE",
}
local CVARS = {
    softtargetinteract=true, softtargetinteractarc=true, softtargetinteractrange=true, softtargeticongameobject=true,
    gamepadenable=true, gamepademulatealt=true, gamepademulatectrl=true, gamepademulateshift=true,
    autolootdefault=true,
}

local function Public(value)
    return not (issecretvalue and issecretvalue(value))
end

local function Read(reader, ...)
    if type(reader) ~= "function" then return end
    local ok, value, second = pcall(reader, ...)
    if ok then
        if not Public(value) then value = nil end
        if not Public(second) then second = nil end
        return value, second
    end
end

local function Field(owner, key)
    if not Public(owner) or type(owner) ~= "table" then return end
    local value = rawget(owner, key)
    if Public(value) then return value end
end

local function Token(value)
    if not Public(value) then return "?" end
    if type(value) == "boolean" or type(value) == "number" then return tostring(value) end
    if type(value) ~= "string" then return "?" end
    if value == "" then return "(none)" end
    if #value <= 100 and value:match("^[%w_!%.:%-()]+$") then return value end
    return "?"
end

local function Binding(value)
    if type(value) == "string" and Public(value) then
        local button = #value <= 104 and value:match("^CLICK ([%w_]*:[%w_]+)$")
        if button then return "CLICK " .. button end
        if value:find("^MACRO ") then return "MACRO (name omitted)" end
        if value:find("^SPELL ") then return "SPELL (name omitted)" end
    end
    return Token(value)
end

local function AddEntry(list, limit, line)
    if #list == limit then table.remove(list, 1) end
    list[#list + 1] = line
end

local function Stamp(state)
    return string.format("+%.3fs ", GetTime() - state.started)
end

function FF:RecordControllerDebugEvent(event)
    local state = self.controllerDebug
    if not state then return end
    if #state.timeline == 80 then state.dropped = state.dropped + 1 end
    AddEntry(state.timeline, 80, Stamp(state) .. event)
    state.sampleNeeded = true
end

local function Shown(frame)
    if Public(frame) and frame then return Read(frame.IsShown, frame) end
end

local function Security(owner, field)
    if type(owner) ~= "table" or not Public(owner) then return "?" end
    local secure, source = Read(issecurevariable, owner, field)
    if secure == true then return "secure" end
    if secure == false then return "tainted(" .. Token(source) .. ")" end
    return "?"
end

local function RouteLine(self, action, configured, route)
    local resolved = Field(route, "key")
    if not resolved and type(configured) == "string" then
        resolved = Read(self.GetFishingTriggerBindingKey, self, configured)
    end
    return action .. " route: configured=" .. Token(configured or "") .. " resolved=" .. Token(resolved or "")
        .. " expected=" .. Binding(Field(route, "action") or "")
        .. " effective=" .. Binding(resolved and Read(GetBindingAction, resolved, true))
end

local function LootInputState()
    local cvar = C_CVar and C_CVar.GetCVar or GetCVar
    return " autoLootDefault=" .. Token(Read(cvar, "autoLootDefault"))
        .. " lootKey=" .. Token(Read(GetModifiedClick, "AUTOLOOTTOGGLE"))
        .. " lootModifier=" .. Token(Read(IsModifiedClick, "AUTOLOOTTOGGLE"))
end

function FF:RecordControllerReelInput(button, edge)
    local state = self.controllerDebug
    if not state or not state.reelInput or Read(InCombatLockdown) ~= false
        or Read(FF.IsFishingNativeGamepadUI, FF) ~= true
        or not Public(button) or type(button) ~= "string" then return true end
    local key = Read(FF.GetFishingGamepadKey, FF)
    if button ~= "PAD3" and (type(key) ~= "string" or button ~= key:match("(PAD[%u%d]+)$")) then return true end
    state.reelInputCount = state.reelInputCount + 1
    FF:RecordControllerDebugEvent("controller " .. edge .. " " .. Token(button)
        .. " bare=" .. Binding(Read(GetBindingAction, button, true))
        .. " channel=" .. Token(FF.active == true) .. " bobberReady=" .. Token(FF.nativeBobberReady == true)
        .. " " .. RouteLine(FF, "Fishing", key, FF.gamepadPrimaryRoute) .. LootInputState())
    return true
end

local function StartReelInput(self, state)
    if Read(InCombatLockdown) ~= false or Read(self.IsFishingNativeGamepadUI, self) ~= true then return end
    state.reelInput = true
    state.reelInputStarted = self:RefreshFishingControllerInputObserver()
    state.reelInput = state.reelInputStarted or nil
end

local function StopReelInput(self, state)
    if state.reelInput then
        state.reelInput = nil
        self:RefreshFishingControllerInputObserver()
    end
end

local function Snapshot(self)
    local manager = Field(GamepadSharedUtility, "InputBindingManager")
    local controls = Field(GamepadMode, "FrameControlsManager")
    local navigator = Field(SmartNavigation, "navigationBindings")
    local focused = Field(controls, "focusedFrame")
    local page = Field(GamepadMainActionBarFrame, "PageUnit")
    local stack, windows, keys = {}, {}, {}
    local stackEntries = Field(manager, "bindingSetStack")
    if type(stackEntries) == "table" then
        for i, entry in ipairs(stackEntries) do
            if i > 8 then stack[#stack + 1] = "..."; break end
            stack[#stack + 1] = Token(Field(entry, "name")) .. (Field(entry, "treatBindsAsCore") == true and "(core)" or "")
        end
    else
        stack[1] = "?"
    end
    for _, name in ipairs(WINDOWS) do
        if Shown(_G[name]) then windows[#windows + 1] = name end
    end
    if AddonCompartmentFrame and Read(AddonCompartmentFrame.IsMenuOpen, AddonCompartmentFrame) then
        windows[#windows + 1] = "AddonCompartment"
    end
    for _, action in ipairs(SHORTCUTS) do
        local key = Read(self.GetFishingActionKey, self, action)
        if type(key) == "string" then
            keys[#keys + 1] = action .. "=" .. Token(key) .. " [" .. Binding(Read(GetBindingAction, key, true)) .. "]"
        end
    end
    local fishing = Read(self.GetFishingGamepadKey, self)
    local keyboard = Read(self.GetFishingKeyboardKey, self)
    local close = Read(self.GetFishingActionKey, self, "close")
    local allowed, blocker = Read(self.FishingGamepadInputAvailable, self)
    local focus = Read(GetCurrentKeyBoardFocus)
    local guid = Read(UnitGUID, "softinteract")
    local soft = type(guid) == "string" and (guid:match("^GameObject%-%d+%-%d+%-%d+%-%d+%-(%d+)%-") or guid:match("^(%a+)%-"))
    local context = Enum and Enum.BindingContext and Enum.BindingContext.GamepadModeInGameCore
    local bindings = {}
    for _, key in ipairs({"PAD1", "PAD2", "PAD3", "PAD4"}) do
        local core = context and Read(C_KeyBindings and C_KeyBindings.GetBindingByKey, key, context)
        bindings[#bindings + 1] = key .. "=" .. Binding(Read(GetBindingAction, key, true)) .. "/"
            .. Binding(Read(GetBindingAction, key, false)) .. "/" .. Binding(core)
    end
    local lines = {
        "session: bar=" .. Token(Read(self.IsFishingSessionOpen, self)) .. " channel=" .. Token(self.active == true)
            .. " combat=" .. Token(Read(InCombatLockdown)) .. " CleanView=" .. Token(self.fishingUIHiddenByAddon == true)
            .. " UIParent=" .. Token(Shown(UIParent)) .. " bobberReady=" .. Token(self.nativeBobberReady == true)
            .. " softTargetType/ID=" .. Token(soft),
        "input: deviceEnabled=" .. Token(Read(C_GamePad and C_GamePad.IsEnabled))
            .. " usingPad=" .. Token(Read(IsUsingGamepad)) .. " usingMouse=" .. Token(Read(IsUsingMouse))
            .. " cursorVisible=" .. Token(Read(IsCursorVisible)) .. " nativeUI=" .. Token(Read(InputUtil and InputUtil.IsGamepadUIEnabled))
            .. " FFmode=" .. Token(Read(self.IsFishingGamepadMode, self))
            .. " gate=" .. (blocker or (allowed == true and "open" or "?")) .. " textFocus=" .. Token(focus ~= nil)
            .. " HUDmodifier=" .. Token(Read(GamepadMode and GamepadMode.IsHUDBindingModifierDown))
            .. " targetModifier=" .. Token(Read(GamepadMode and GamepadMode.IsTargetingModifierDown)),
        "focus: core=" .. Token(Read(manager and manager.IsOnlyCoreBindingSetActive, manager))
            .. " top=" .. Token(Read(manager and manager.PeekName, manager))
            .. " stack=[" .. table.concat(stack, ",") .. "] nav=" .. Token(Shown(SmartNavigation))
            .. "/" .. Token(Field(navigator, "name")) .. " tracked=" .. Token(Read(controls and controls.GetShownFrameCount, controls))
            .. " activeFrame=" .. (focused and Token(Read(focused.GetName, focused)) or "(none)")
            .. " windows=[" .. table.concat(windows, ",") .. "]",
        "security: focusedFrame=" .. Security(controls, "focusedFrame") .. " uiFocus=" .. Security(controls, "isUIFocused")
            .. " bindingStack=" .. Security(manager, "bindingSetStack") .. " listeners=" .. Security(manager, "coreBindingListenerFunctions")
            .. " shownFrames=" .. Security(controls, "shownFrames") .. " coreActive=" .. Security(manager, "currentCoreBindingActive")
            .. " activeBar=" .. Security(page, "activeBar"),
        RouteLine(self, "Fishing", fishing, self.gamepadPrimaryRoute),
        "Keyboard Fishing: configured=" .. Token(keyboard) .. " effective=" .. Binding(Read(GetBindingAction, keyboard, true)),
        RouteLine(self, "Close", close, Read(self.GetFishingGamepadCloseRoute, self, close)),
        "other assignments: " .. (#keys > 0 and table.concat(keys, " ") or "(none)"),
        "face routes (effective/base/native core): " .. table.concat(bindings, "; "),
    }
    return lines, focus ~= nil
end

local function Sample(self, state)
    local held = {}
    for _, key in ipairs(BUTTONS) do
        local down = Read(self.GetFishingGamepadButtonDown, self, key)
        if down == true then
            held[key] = true
            if not state.held[key] then
                self:RecordControllerDebugEvent("sampled down " .. key .. " = " .. Binding(Read(GetBindingAction, key, true)))
            end
        elseif down == false and state.held[key] then
            self:RecordControllerDebugEvent("sampled up " .. key)
        end
    end
    state.held = held
    local now = GetTime()
    if state.sampleNeeded or now - state.lastSample >= .25 then
        local lines, chat = Snapshot(self)
        state.firstSample = state.firstSample or table.concat(lines, "\n")
        for i, line in ipairs(lines) do
            if not state.previous or line ~= state.previous[i] then self:RecordControllerDebugEvent(line) end
        end
        state.previous, state.sampleNeeded, state.lastSample = lines, false, now
        if not chat then state.lastOutsideChat = Stamp(state) .. "\n" .. table.concat(lines, "\n") end
    end
end

-- Export only addon-relative Lua locations and identifier-shaped function names.
-- Never copy BugGrabber's locals or arbitrary Lua error payloads.
local function Stack(text, limit)
    local frames = {}
    if not Public(text) or type(text) ~= "string" then return "" end
    for line in text:sub(1, 15000):gmatch("[^\r\n]+") do
        line = line:gsub("\\", "/")
        local path, number = line:match("[Ii]nterface/[Aa]dd[Oo]ns/([%w_!./%-]+%.lua)%]?:(%d+)")
        if not path then path, number = line:match("^%s*%[([%w_!./%-]+%.lua)%]:(%d+)") end
        if not path then path, number = line:match("^%s*([%w_!%-]+/[%w_!./%-]+%.lua):(%d+)") end
        local fn = line:match("in function '([%w_:%.]+)'")
        if path and #path < 150 and not path:find("..", 1, true) then
            frames[#frames + 1] = path .. ":" .. number .. (fn and " " .. fn or "")
        elseif fn and line:match("^%s*%[C%]") then frames[#frames + 1] = "[C] " .. fn end
        if #frames == limit then break end
    end
    return table.concat(frames, "\n")
end

local function BugGrabberEntries()
    local db = BugGrabber and Read(BugGrabber.GetDB, BugGrabber)
    if type(db) == "table" then return db end
    return {}
end

local function RecentLuaErrors(state)
    local lines = {}
    for _, entry in ipairs(BugGrabberEntries()) do
        local count = Field(entry, "counter")
        local message, stack = Field(entry, "message"), Field(entry, "stack")
        if type(count) == "number" and count > (state.errorsAtStart[entry] or 0) and type(message) == "string" then
            local frames = Stack(message .. "\n" .. (type(stack) == "string" and stack or ""), 14)
            if frames:match("Gamepad") or frames:match("MapCanvas") or frames:match("WorldMap")
                or frames:match("LootFrame") or frames:match("ForeverFishing") or frames:match("Controller") then
                local operation, variable, kind = message:sub(1, 800):match("attempt to ([%a ]+) on local '([%w_]+)' %(a ([%w_]+) value%)")
                local detail = operation and operation .. " on local " .. variable .. " (" .. kind .. ")"
                AddEntry(lines, 8, (detail or "Related Lua error") .. " x" .. (count - (state.errorsAtStart[entry] or 0))
                    .. "\n" .. frames)
            end
        end
    end
    return #lines > 0 and table.concat(lines, "\n\n") or "(no new related BugGrabber stack)"
end

local function ShowReport(self, report)
    self:ShowTraceWindow(report, self:LocalizedText("controller-debug.title"), self:LocalizedText("controller-debug.copy"))
end

local function Stop(self, frame)
    local state = self.controllerDebug
    self.controllerDebug = nil
    StopReelInput(self, state)
    state.ticker:Cancel()
    frame:UnregisterAllEvents()
    return state
end

local function Observe(frame, event, first, second)
    if not FF.controllerDebug then
        if event == "PLAYER_REGEN_ENABLED" and FF.controllerDebugReport and Read(InCombatLockdown) == false then
            local report = FF.controllerDebugReport
            FF.controllerDebugReport = nil
            frame:UnregisterAllEvents()
            ShowReport(FF, report)
        end
        return
    end
    if event == "PLAYER_LOGOUT" then Stop(FF, frame); return end
    local state = FF.controllerDebug
    if event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_LEAVING_WORLD"
        or (event == "INPUT_DEVICE_INTERFACE_TRANSITION" and Read(FF.IsFishingNativeGamepadUI, FF) ~= true) then
        StopReelInput(FF, state)
    end
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        local line = Stamp(state) .. event .. " addon=" .. Token(first) .. " action=" .. Token(second)
        local frames = Stack(Read(debugstack, 2, 20, 0), 14)
        local entry = line .. (frames ~= "" and "\n" .. frames or "")
        state.firstProtected = state.firstProtected or entry
        AddEntry(state.protected, 8, entry)
        FF:RecordControllerDebugEvent(event .. " " .. Token(first) .. " " .. Token(second))
    elseif event == "CVAR_UPDATE" then
        if Public(first) and type(first) == "string" and CVARS[first:lower()] then
            local cvar = C_CVar and C_CVar.GetCVar or GetCVar
            FF:RecordControllerDebugEvent(event .. " " .. Token(first) .. "=" .. Token(Read(cvar, first)))
        end
    elseif event == "UI_ERROR_MESSAGE" then
        if Public(first) and type(first) == "number" then FF:RecordControllerDebugEvent(event .. " id=" .. Token(first)) end
    elseif event == "MODIFIER_STATE_CHANGED" then
        FF:RecordControllerDebugEvent(event .. " key=" .. Token(first) .. " state=" .. Token(second) .. LootInputState())
    elseif event == "LOOT_OPENED" or event == "LOOT_READY" then
        FF:RecordControllerDebugEvent(event .. " auto=" .. (Public(first) and type(first)=="boolean" and Token(first) or "?")
            .. " fishing=" .. Token(Read(IsFishingLoot)) .. " fromItem=" .. Token(second) .. LootInputState())
    elseif event == "QUEST_LOG_UPDATE" then
        local now = GetTime()
        if not state.questSample or now - state.questSample >= 1 then
            state.questSample = now
            FF:RecordControllerDebugEvent(event)
        end
    else
        FF:RecordControllerDebugEvent(event)
    end
end

function FF:ToggleControllerDebug()
    if self.controllerDebugReport then return self:Print(self:LocalizedText("controller-debug.after-combat")) end
    local frame = self.controllerDebugFrame
    if not frame then
        frame = CreateFrame("Frame")
        frame:SetScript("OnEvent", Observe)
        self.controllerDebugFrame = frame
    end
    if self.controllerDebug then
        local state = Stop(self, frame)
        local stopLines = Snapshot(self)
        if state.firstProtected and state.firstProtected ~= state.protected[1] then
            table.insert(state.protected, 1, state.firstProtected)
        end
        local report = table.concat({
            "Forever Fishing controller debug | " .. Stamp(state) .. "(recording stopped)",
            self:BuildFishingBugReport(),
            "First sample\n" .. (state.firstSample or "(none observed)"),
            "Last sample with chat closed\n" .. (state.lastOutsideChat or "(none observed)"),
            "When recording stopped\n" .. table.concat(stopLines, "\n"),
            "Controller input callbacks: " .. (state.reelInputStarted and state.reelInputCount or "unavailable"),
            "Recent timeline (" .. state.dropped .. " earlier entries rolled off; button presses are sampled)\n"
                .. table.concat(state.timeline, "\n"),
            "Protected-action events\n" .. (#state.protected > 0 and table.concat(state.protected, "\n\n") or "(none captured)"),
            "Related Lua stacks since start\n" .. RecentLuaErrors(state),
        }, "\n\n")
        if InCombatLockdown and InCombatLockdown() then
            self.controllerDebugReport = report
            frame:RegisterEvent("PLAYER_REGEN_ENABLED")
            self:Print(self:LocalizedText("controller-debug.after-combat"))
        else
            ShowReport(self, report)
        end
        return
    end
    local state = {started=GetTime(), held={}, timeline={}, protected={}, errorsAtStart={}, dropped=0,
        sampleNeeded=true, reelInputCount=0}
    for _, entry in ipairs(BugGrabberEntries()) do
        if Public(entry) and type(entry) == "table" then
            local count = Field(entry, "counter")
            if type(count) == "number" then state.errorsAtStart[entry] = count end
        end
    end
    self.controllerDebug = state
    for _, event in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    StartReelInput(self, state)
    state.ticker = C_Timer.NewTicker(.05, function()
        if self.controllerDebug ~= state then return end
        if self.dataResetPendingReload then Stop(self, frame); return end
        Sample(self, state)
    end)
    self:Print(self:LocalizedText("controller-debug.start"))
end
