-- Forever Fishing
-- Copyright © 2026 Hamish336. All Rights Reserved.
-- Applies to original Forever Fishing code and assets only.
-- Blizzard-owned assets and trademarks remain property of Blizzard Entertainment.
-- Unauthorized redistribution or modification is prohibited.
local FF = _G.ForeverFishing

-- Input-transparent controller feedback. Blizzard owns every HUD
-- slot, icon, action and binding stack; never draw over or update its buttons.
local function Read(fn,...)
    if type(fn)~="function" then return end
    local ok,value=pcall(fn,...)
    if ok and not (issecretvalue and issecretvalue(value)) then return value end
end

local function HasVisibleNativeWindow(self)
    local compartment = AddonCompartmentFrame
    if (compartment and Read(compartment.IsMenuOpen, compartment) == true) or self:HasOpenFishingNativeMenu(true)
        or Read(self.BlizzardPanelOpen, self, true, LootFrame) == true then return true end
    local controls = GamepadMode and GamepadMode.FrameControlsManager
    local active = controls and Read(controls.GetActiveFrame, controls)
    if type(active) == "table" and active ~= LootFrame
        and Read(active.IsVisible or active.IsShown, active) == true then return true end
    return Read(self.FishingOtherControllerPanelOpen, self, true) == true
end

local function RouteWarning(route)
    if not route then return end
    local effective = Read(GetBindingAction, route.key, true)
    if type(effective) ~= "string" then return end
    if effective == "" then return "gamepad.fishing-key-no-active-binding" end
    if effective ~= route.action and effective .. ":LeftButton" ~= route.action then
        return "gamepad.fishing-key-in-use"
    end
end

local function FishingGamepadWarning(self)
    local key, closeKey = self:GetFishingInputKey(), self:GetFishingActionKey("close")
    if (not key and not closeKey) or self.journalInputFocus or self.settingsKeyboardFocus or self.fishingResetInput
        or self.captureCommitPending or self.fishingLauncherBindingHandoff or (self.capture and self.capture:IsShown())
        or (self.FishingKeyReelLootPending and self:FishingKeyReelLootPending())
        or (LootFrame and Read(LootFrame.IsShown, LootFrame) == true) then return end
    if GetCurrentKeyBoardFocus then
        local ok, focus = pcall(GetCurrentKeyBoardFocus)
        if not ok or (issecretvalue and issecretvalue(focus)) or focus then return end
    end

    local available, reason = self:FishingGamepadInputAvailable()
    if not available then
        if (reason == "native controller binding set active" or reason == "native menu open"
            or reason == "native panel or loot window") and HasVisibleNativeWindow(self) then
            return "gamepad.fishing-controls-paused"
        end
        return
    end
    local route = self.gamepadPrimaryRoute
    if key and route and route.key == self:GetFishingPrimaryBindingKey(key) then
        local warning = RouteWarning(route)
        if warning then return warning, key end
    end
    local warning = RouteWarning(self:GetFishingGamepadCloseRoute(closeKey))
    if warning then return warning, closeKey end
end

function FF:StopFishingGamepadWarning()
    local watcher = self.gamepadWarningWatcher
    if not watcher or not watcher:GetScript("OnUpdate") then return end
    watcher:SetScript("OnUpdate", nil)
    self:SetFishingGamepadWarning(nil)
end

local function CanWatchFishingGamepadWarning(self)
    return not (self.fishingStartupFailed or self.gamepadHUDLeavingWorld or self.gamepadInputLeavingWorld
        or self.dataResetPendingReload or (InCombatLockdown and InCombatLockdown()))
        and self:IsFishingSessionOpen() and self:IsFishingGamepadMode() and self.castButton and self.castButton.hint
end

function FF:WatchFishingGamepadWarning()
    if not CanWatchFishingGamepadWarning(self) then self:StopFishingGamepadWarning(); return end
    if not self.gamepadWarningWatcher then self.gamepadWarningWatcher = CreateFrame("Frame", nil, WorldFrame) end
    local watcher = self.gamepadWarningWatcher
    if watcher:GetScript("OnUpdate") then return end
    local elapsed, pending, pendingKey, since, shown = .15
    watcher:SetScript("OnUpdate", function(_, delta)
        elapsed = elapsed + delta
        if elapsed < .15 then return end
        elapsed = 0
        if not CanWatchFishingGamepadWarning(self) then self:StopFishingGamepadWarning(); return end
        local warning, key = FishingGamepadWarning(self)
        if warning and self.GetFishingInformationOptions and not self:GetFishingInformationOptions().enabled then
            warning, key = nil, nil
        end
        if warning ~= pending or key ~= pendingKey then
            pending, pendingKey, since, shown = warning, key, GetTime(), nil
            self:SetFishingGamepadWarning(nil)
        elseif warning and not shown and GetTime() - since >= .35 then
            shown = true
            local text = key and self:LocalizedText(warning, self:GetFishingBindingLabel(key)) or self:LocalizedText(warning)
            self:SetFishingGamepadWarning(text)
        end
    end)
end

function FF:ClearFishingGamepadHUD()
    self.gamepadHUDPending=nil
    self.gamepadHUDLease=nil
    if self.gamepadHUDListener then self.gamepadHUDListener:SetScript("OnUpdate",nil) end
    if self.gamepadHUDLegend then self.gamepadHUDLegend:Hide() end
end

function FF:PositionFishingGamepadHUDLegend()
    local legend=self.gamepadHUDLegend
    if not legend then return end
    local scale=Read(UIParent.GetEffectiveScale,UIParent)
    local rootScale=Read(WorldFrame.GetEffectiveScale,WorldFrame)
    scale=type(scale)=="number" and scale>0 and scale or 1
    rootScale=type(rootScale)=="number" and rootScale>0 and rootScale or 1
    -- Numeric screen geometry avoids anchoring our frame to protected native
    -- frames. Follow both visible XP/reputation containers, including scaling.
    local bottom=Read(WorldFrame.GetBottom,WorldFrame) or 0
    local offset=8
    local manager=StatusTrackingBarManager
    for _,bar in pairs(manager and manager.barContainers or {}) do
        if Read(bar.IsVisible,bar)==true then
            local top=Read(bar.GetTop,bar);local barScale=Read(bar.GetEffectiveScale,bar)
            if type(top)=="number" and type(barScale)=="number" then
                offset=math.max(offset,(top*barScale-bottom*rootScale)/scale+6)
            end
        end
    end
    local screenWidth=Read(WorldFrame.GetWidth,WorldFrame)
    local width=math.min(1000,math.max(200,(type(screenWidth)=="number" and screenWidth*rootScale/scale or 1024)-32))
    if legend.displayScale==scale/rootScale and legend.displayWidth==width and legend.bottomOffset==offset then return end
    legend.displayScale,legend.displayWidth,legend.bottomOffset=scale/rootScale,width,offset
    legend:SetScale(scale/rootScale)
    legend:ClearAllPoints();legend:SetPoint("BOTTOM",WorldFrame,"BOTTOM",0,offset)
    legend.text:SetWidth(width-16)
    local height=math.max(18,math.ceil(legend.text:GetStringHeight()))
    legend.text:SetHeight(height);legend:SetSize(width,height+8)
end

function FF:UpdateFishingGamepadHUDPresentation()
    local lease=self.gamepadHUDLease
    if not lease or lease.db~=self.db or lease.bar~=self.bar or not self.db.gamepadMode
        or self.gamepadHUDLeavingWorld or not self:IsFishingSessionOpen()
        or not UIParent:IsVisible() or (InCombatLockdown and InCombatLockdown()) then
        self:ClearFishingGamepadHUD();return
    end
    -- Visual geometry/alpha only: no binding refresh, gameplay or cast scan.
    self:PositionFishingGamepadHUDLegend()
    local alpha=Read(UIParent.GetEffectiveAlpha,UIParent)
    self.gamepadHUDLegend:SetAlpha(type(alpha)=="number" and alpha or 1)
end

function FF:GetFishingGamepadHUDPlan()
    local plan={};local needed,jump=self:GetFishingJumpState()
    local primaryAlias=false
    local assigned={}
    for _,action in ipairs(self.fishingActionOrder) do
        local definition=self.fishingActions[action]
        local key
        if action=="jump" then key=needed and jump or nil else key=self:GetFishingActionKey(action) end
        if key and definition.scope~="always" and not self:FishingActionBindingConflict(action,key) then
            assigned[action]=key
        end
        if assigned[action] and action~="fishing" then
            local alias=self:GetFishingNativeGamepadChordKey(key)
            if alias and alias==self:GetFishingInputKey() then
                local command=action=="jump" and "JUMP" or "CLICK "..definition.target..":LeftButton"
                primaryAlias=primaryAlias or Read(GetBindingAction,alias,true)==command
            end
        end
    end
    for _,action in ipairs(self.fishingActionOrder) do
        local definition=self.fishingActions[action]
        local key=assigned[action]
        if key then
            local effectiveKey,chordOwner=self:GetFishingTriggerBindingKey(key)
            local binding=effectiveKey and Read(GetBindingAction,effectiveKey,true)
            local expected=definition.target and ("CLICK "..definition.target..":LeftButton")
            local owns=action=="jump" and binding=="JUMP" or expected and binding==expected
            local alias=self:GetFishingNativeGamepadChordKey(key)
            if chordOwner and not effectiveKey then owns=true
            elseif alias and Read(GetBindingAction,alias,true)~=binding then owns=false end
            local waiting
            if action=="fishing" then
                -- A valid native chord only owns the face button while its
                -- triggers are held. Show the assigned chord so players know what to press.
                local route=self.gamepadPrimaryRoute
                local ownsRoute=route and route.key==effectiveKey and route.action==binding
                owns=(chordOwner and not effectiveKey) or primaryAlias or ownsRoute
                waiting=ownsRoute and route.button=="ForeverFishingGuardButton"
            end
            if self:IsFishingGamepadKey(key) and owns then
                local title=action=="fishing" and self:LocalizedText("settings.fishing-key") or definition.label
                plan[#plan+1]={action=action,key=key,title=title,waiting=waiting}
            end
        end
    end
    return plan
end


function FF:RefreshFishingGamepadHUD()
    if self.fishingStartupFailed or self.gamepadHUDStartupFailed then return end
    self:WatchFishingGamepadWarning()
    self:ClearFishingGamepadHUD()
    if self.gamepadHUDLeavingWorld or not self.db or not self.db.gamepadMode or not self:IsFishingSessionOpen()
        or (InCombatLockdown and InCombatLockdown()) or not UIParent:IsVisible()
        or not self:FishingGamepadInputAvailable() or self.journalInputFocus or self.settingsKeyboardFocus
        or self.fishingResetInput or self.captureCommitPending or (self.capture and self.capture:IsShown()) then return end
    local captions={}
    for _,item in ipairs(self:GetFishingGamepadHUDPlan()) do
        captions[#captions+1]=self:GetFishingBindingLabel(item.key).." · "..item.title
    end
    if #captions==0 then return end
    if not self.gamepadHUDLegend then
        local legend=CreateFrame("Frame",nil,WorldFrame);legend:EnableMouse(false)
        legend:SetFrameStrata("HIGH");legend:SetFrameLevel(10);legend:SetClampedToScreen(true)
        local text=legend:CreateFontString(nil,"OVERLAY")
        self:SetDisplayFont(text,"Fonts\\2002.TTF",13,"")
        text:SetTextColor(1,.84,.39);text:SetWordWrap(true);text:SetJustifyH("CENTER")
        text:SetPoint("TOPLEFT",legend,"TOPLEFT",8,-4);legend.text=text
        self.gamepadHUDLegend=legend
    end
    local legend=self.gamepadHUDLegend
    legend.text:SetText(table.concat(captions,"   •   "))
    legend.displayWidth=nil -- Re-measure when binding text/language changes.
    self.gamepadHUDLease={db=self.db,bar=self.bar}
    self:UpdateFishingGamepadHUDPresentation();legend:Show()
    local elapsed=0
    self.gamepadHUDListener:SetScript("OnUpdate",function(_,delta)
        elapsed=elapsed+delta
        if elapsed<.1 then return end
        elapsed=0;self:UpdateFishingGamepadHUDPresentation()
    end)
end

function FF:QueueFishingGamepadHUD()
    if self.fishingStartupFailed or self.gamepadHUDStartupFailed or self.gamepadHUDPending then return end
    local request={};self.gamepadHUDPending=request
    C_Timer.After(0,function()
        if self.gamepadHUDPending~=request then return end
        self:RefreshFishingGamepadHUD()
    end)
end

function FF:InitializeFishingGamepadHUD()
    if self.gamepadHUDListener or type(hooksecurefunc)~="function" then return end
    local listener=CreateFrame("Frame",nil,WorldFrame);self.gamepadHUDListener=listener
    hooksecurefunc(self,"ApplyBindings",function() self:RefreshFishingGamepadHUD() end)
    -- Only root visibility, not native action-bar pages/buttons/overrides. A
    -- dungeon or a changed native crossbar layout cannot veto a valid legend.
    UIParent:HookScript("OnShow",function() self:QueueFishingGamepadHUD() end)
    UIParent:HookScript("OnHide",function() self:ClearFishingGamepadHUD() end)
    for _,event in ipairs({"ADDON_LOADED","PLAYER_REGEN_DISABLED","PLAYER_REGEN_ENABLED","PLAYER_LEAVING_WORLD","PLAYER_LOGOUT",
        "PLAYER_ENTERING_WORLD","INPUT_DEVICE_INTERFACE_TRANSITION","GAME_PAD_CONNECTED","GAME_PAD_DISCONNECTED","UPDATE_BINDINGS","CVAR_UPDATE"}) do
        listener:RegisterEvent(event)
    end
    listener:SetScript("OnEvent",function(_,event,name)
        if event=="CVAR_UPDATE" and (issecretvalue and issecretvalue(name) or type(name)~="string"
            or not (name:lower():match("^gamepad") or name:lower()=="inputdeviceinterfacestyle")) then return end
        if event=="PLAYER_LEAVING_WORLD" or event=="PLAYER_LOGOUT" then self.gamepadHUDLeavingWorld=true end
        if event=="PLAYER_ENTERING_WORLD" then self.gamepadHUDLeavingWorld=nil end
        if event=="PLAYER_REGEN_DISABLED" or self.gamepadHUDLeavingWorld then
            self:StopFishingGamepadWarning();self:ClearFishingGamepadHUD();return
        end
        self:QueueFishingGamepadHUD()
    end)
    self:QueueFishingGamepadHUD()
end
