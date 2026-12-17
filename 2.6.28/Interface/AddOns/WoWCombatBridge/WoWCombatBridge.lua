-- WoW Combat Bridge 2.6.13 Infinite - independent fishing controls
-- Independent status-panel and pixel-sensor positions use normalized screen coordinates (0.0 - 1.0), shared by all characters per account/client
-- Pixel protocol:
--   GREEN (0,255,0): combat OR an attackable hostile target is selected
--   RED   (255,0,0): out of combat with no attackable hostile target
--   CYAN  (13,209,255): own fishing rod is in the post-cast bobber-wait phase
--   BLUE  (0,0,255): chat edit box focused (takes priority over all states)
--   YELLOW(255,199,0): combat GCD active; pause key sending but keep macro running
--
-- The helper uses internal key bindings to click transparent status/notice buttons.
-- The user does not need to configure these bindings manually.

local ADDON_NAME = ...

-- SavedVariables are populated after addon Lua files execute and before this
-- addon's ADDON_LOADED event. Do not cache WoWCombatBridgeSharedDB before that point:
-- doing so leaves the addon holding a temporary empty table instead of the
-- account-wide table restored by the client.
local addonLoadFrame = CreateFrame("Frame")
addonLoadFrame:RegisterEvent("ADDON_LOADED")
addonLoadFrame:SetScript("OnEvent", function(self, event, loadedAddon)
    if loadedAddon ~= ADDON_NAME then return end
    self:UnregisterEvent("ADDON_LOADED")

    WoWCombatBridgeSharedDB = type(WoWCombatBridgeSharedDB) == "table" and WoWCombatBridgeSharedDB or {}
    local db = WoWCombatBridgeSharedDB

-- Migrate the old standalone FishingSpace SavedVariables once, then use only
-- WoWCombatBridgeSharedDB for all future options and all characters.
local legacyFishingDB = type(FishingSpaceDB) == "table" and FishingSpaceDB or {}
if db.shown == nil then db.shown = true end
if db.sensorShown == nil then db.sensorShown = true end
if db.fishingEnabled == nil then db.fishingEnabled = legacyFishingDB.enabled end
if db.fishingDelay == nil then db.fishingDelay = legacyFishingDB.delay end
if db.fishingRepeatInterval == nil then db.fishingRepeatInterval = legacyFishingDB.repeatInterval end
if db.showFishingMonitorStatus == nil then db.showFishingMonitorStatus = true end
if db.fishingEnabled == nil then db.fishingEnabled = true end
if db.fishingDelay == nil then db.fishingDelay = 3 end
if db.fishingRepeatInterval == nil then db.fishingRepeatInterval = 1.0 end
FishingSpaceDB = nil -- legacy settings have been copied into the shared database
db.fishingDelay = math.max(0.5, math.min(60, tonumber(db.fishingDelay) or 3))
db.fishingRepeatInterval = math.max(0.2, math.min(60, tonumber(db.fishingRepeatInterval) or 1.0))

-- Keep a Lua global reference for diagnostics and compatibility, but create
-- the actual frame anonymously. Named movable frames are automatically saved
-- by the client in per-character layout-local.wtf after StartMoving(); that
-- cache must not compete with our account-wide SavedVariables position.
local frame = CreateFrame("Frame", nil, UIParent)
_G.WoWCombatBridgeFrame = frame
-- Compact, flat status strip. Its position is stored independently from the
-- sensor so the visible label can be placed wherever it is convenient.
frame:SetSize(96, 26)
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
if db.locked == nil then db.locked = false end
if db.panelLocked == nil then db.panelLocked = db.locked end
if db.sensorLocked == nil then db.sensorLocked = true end
-- Keep the old field in sync for compatibility with earlier builds.
db.locked = db.panelLocked

-- Migrate the saved anchor once when changing the strip dimensions. This keeps
-- the left-side pixel sensor at the same absolute screen coordinate, so the
-- Windows helper's existing pixel calibration remains valid.
local currentFrameWidth, currentFrameHeight = 96, 26
local previousFrameWidth = tonumber(db.frameWidth) or 222
local previousFrameHeight = tonumber(db.frameHeight) or 32
local anchorPoint = tostring(db.point or "CENTER"):upper()
local anchorX = tonumber(db.x) or -300
local anchorY = tonumber(db.y) or 210
if previousFrameWidth ~= currentFrameWidth or previousFrameHeight ~= currentFrameHeight then
    local widthDelta = previousFrameWidth - currentFrameWidth
    local heightDelta = previousFrameHeight - currentFrameHeight
    if anchorPoint:find("RIGHT", 1, true) then
        anchorX = anchorX - widthDelta
    elseif not anchorPoint:find("LEFT", 1, true) then
        anchorX = anchorX - widthDelta / 2
    end
    if anchorPoint:find("TOP", 1, true) then
        anchorY = anchorY - heightDelta / 2
    elseif anchorPoint:find("BOTTOM", 1, true) then
        anchorY = anchorY + heightDelta / 2
    end
    db.point = db.point or "CENTER"
    db.relativePoint = db.relativePoint or "CENTER"
    db.x, db.y = anchorX, anchorY
    db.frameWidth, db.frameHeight = currentFrameWidth, currentFrameHeight
elseif db.frameWidth == nil or db.frameHeight == nil then
    db.frameWidth, db.frameHeight = currentFrameWidth, currentFrameHeight
end

-- Convert the previous anchor/offset position to normalized BOTTOMLEFT ratios.
-- Each game client has its own SavedVariables folder, so these ratios can be
-- copied between separate clients with /wcb pos.
local function clampRatio(value)
    value = tonumber(value) or 0
    if value < 0 then return 0 end
    if value > 1 then return 1 end
    return value
end

local function defaultPositionRatios()
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    local left = parentWidth / 2 - 300 - currentFrameWidth / 2
    local bottom = parentHeight / 2 + 210 - currentFrameHeight / 2
    local maxLeft = math.max(0, parentWidth - currentFrameWidth)
    local maxBottom = math.max(0, parentHeight - currentFrameHeight)
    left = math.max(0, math.min(left, maxLeft))
    bottom = math.max(0, math.min(bottom, maxBottom))
    return left / parentWidth, bottom / parentHeight
end

if db.positionFormat ~= "percent" or tonumber(db.posX) == nil or tonumber(db.posY) == nil then
    -- Recreate the legacy anchor once, then read its actual lower-left position.
    frame:ClearAllPoints()
    frame:SetPoint(anchorPoint, UIParent, db.relativePoint or "CENTER", anchorX, anchorY)
    local left, bottom = frame:GetLeft(), frame:GetBottom()
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    if left and bottom then
        db.posX = clampRatio(left / parentWidth)
        db.posY = clampRatio(bottom / parentHeight)
    else
        db.posX, db.posY = defaultPositionRatios()
    end
    db.positionFormat = "percent"
end

-- Migrate the old combined position to an explicit status-panel position.
db.panelPosX = clampRatio(db.panelPosX ~= nil and db.panelPosX or db.posX)
db.panelPosY = clampRatio(db.panelPosY ~= nil and db.panelPosY or db.posY)
db.posX, db.posY = db.panelPosX, db.panelPosY -- legacy aliases

local function applyPanelPosition()
    if frame.SetUserPlaced then frame:SetUserPlaced(false) end
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    local maxLeft = math.max(0, parentWidth - frame:GetWidth())
    local maxBottom = math.max(0, parentHeight - frame:GetHeight())
    local left = math.max(0, math.min(clampRatio(db.panelPosX) * parentWidth, maxLeft))
    local bottom = math.max(0, math.min(clampRatio(db.panelPosY) * parentHeight, maxBottom))
    frame:ClearAllPoints()
    frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
    if frame.SetUserPlaced then frame:SetUserPlaced(false) end
end

applyPanelPosition()

local bg = frame:CreateTexture(nil, "BACKGROUND")
bg:SetAllPoints(frame)
-- Macro state is communicated by a low-saturation green/red tint, not a glossy
-- gradient or a large saturated block.
bg:SetColorTexture(0.105, 0.145, 0.16, 0.94)

-- One-pixel hairline edges create a clean, flat outline without a thick frame.
local borderColor = { 0.48, 0.58, 0.63, 0.42 }
local borderTop = frame:CreateTexture(nil, "BORDER")
borderTop:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
borderTop:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
borderTop:SetHeight(1)
borderTop:SetColorTexture(unpack(borderColor))
local borderBottom = frame:CreateTexture(nil, "BORDER")
borderBottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
borderBottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
borderBottom:SetHeight(1)
borderBottom:SetColorTexture(unpack(borderColor))
local borderLeft = frame:CreateTexture(nil, "BORDER")
borderLeft:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
borderLeft:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
borderLeft:SetWidth(1)
borderLeft:SetColorTexture(unpack(borderColor))
local borderRight = frame:CreateTexture(nil, "BORDER")
borderRight:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
borderRight:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
borderRight:SetWidth(1)
borderRight:SetColorTexture(unpack(borderColor))

-- A very thin top accent tracks macro state; it is intentionally restrained.
local accent = frame:CreateTexture(nil, "ARTWORK")
accent:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
accent:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
accent:SetHeight(1)
accent:SetColorTexture(0.48, 0.68, 0.72, 0.82)

-- Independent, anonymous pixel sensor. Both it and the status panel save only
-- account-wide ratios, not per-character layout-local.wtf frame positions.
local pixelSensor = CreateFrame("Frame", nil, UIParent)
_G.WCBPixelSensor = pixelSensor -- diagnostic handle; the helper samples its screen pixel.
pixelSensor:SetSize(9, 9)
pixelSensor:SetPoint("CENTER", frame, "LEFT", 17.5, 0) -- legacy first-use placement
pixelSensor:SetClampedToScreen(true)
pixelSensor:SetMovable(true)
pixelSensor:EnableMouse(false)
pixelSensor:RegisterForDrag("LeftButton")
pixelSensor:SetFrameStrata(frame:GetFrameStrata())
pixelSensor:SetFrameLevel(frame:GetFrameLevel() + 2)

-- On upgrade, migrate the pixel sensor's former position beside the status bar.
if tonumber(db.sensorPosX) == nil or tonumber(db.sensorPosY) == nil then
    local sensorLeft, sensorBottom = pixelSensor:GetLeft(), pixelSensor:GetBottom()
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    if sensorLeft and sensorBottom then
        db.sensorPosX = clampRatio(sensorLeft / parentWidth)
        db.sensorPosY = clampRatio(sensorBottom / parentHeight)
    else
        db.sensorPosX = clampRatio((clampRatio(db.panelPosX) * parentWidth + 13) / parentWidth)
        db.sensorPosY = clampRatio((clampRatio(db.panelPosY) * parentHeight + 8.5) / parentHeight)
    end
end

local sensorTexture = pixelSensor:CreateTexture(nil, "ARTWORK")
sensorTexture:SetAllPoints(pixelSensor)
sensorTexture:SetColorTexture(1.00, 0.10, 0.12, 1)

local function refreshSensorInteraction()
    -- Keep the sensor the same 9x9 size while dragging so its sampled center
    -- does not shift when the user locks it again.
    pixelSensor:SetSize(9, 9)
    pixelSensor:EnableMouse(not db.sensorLocked)
end
refreshSensorInteraction()

if db.autoHideSeconds == nil then db.autoHideSeconds = 30 end
local autoHideSeconds = tonumber(db.autoHideSeconds) or 30
if autoHideSeconds < 0 or autoHideSeconds > 3600 then
    autoHideSeconds = 30
    db.autoHideSeconds = 30
end
local autoHideElapsed = 0
local autoHidden = false

local statusText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
statusText:SetPoint("LEFT", frame, "LEFT", 8, 0)
-- No right anchor: let the font string retain its natural text width. The
-- status panel is resized from GetStringWidth() whenever the displayed label
-- changes, with a small horizontal inset so the text does not touch the edge.
statusText:SetJustifyH("LEFT")
statusText:SetTextColor(0.86, 0.90, 0.92, 1)
statusText:SetText("…")

local PANEL_TEXT_LEFT_PADDING = 8
local PANEL_TEXT_RIGHT_PADDING = 8
local PANEL_MIN_WIDTH = 36

local function resizePanelToText()
    local textWidth = statusText:GetStringWidth() or 0
    local newWidth = math.max(PANEL_MIN_WIDTH,
        math.ceil(textWidth + PANEL_TEXT_LEFT_PADDING + PANEL_TEXT_RIGHT_PADDING))
    local parentWidth = math.max(1, UIParent:GetWidth())
    newWidth = math.min(newWidth, parentWidth)
    if math.abs((frame:GetWidth() or 0) - newWidth) < 0.5 then
        return
    end

    -- Preserve the current lower-left position when the width changes. If the
    -- longer label would push the panel off-screen, clamp it and update the
    -- account-wide normalized position so every character gets the same result.
    local left, bottom = frame:GetLeft(), frame:GetBottom()
    frame:SetWidth(newWidth)
    local parentHeight = math.max(1, UIParent:GetHeight())
    if not left then left = clampRatio(db.panelPosX) * parentWidth end
    if not bottom then bottom = clampRatio(db.panelPosY) * parentHeight end
    local maxLeft = math.max(0, parentWidth - newWidth)
    left = math.max(0, math.min(left, maxLeft))
    bottom = math.max(0, math.min(bottom, math.max(0, parentHeight - frame:GetHeight())))
    frame:ClearAllPoints()
    frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
    if frame.SetUserPlaced then frame:SetUserPlaced(false) end

    db.panelPosX = clampRatio(left / parentWidth)
    db.panelPosY = clampRatio(bottom / parentHeight)
    db.posX, db.posY = db.panelPosX, db.panelPosY
end

local combatLabel = "…"
local macroLabel = "宏已停止"
local combatMode = "unknown"
local macroRunning = false
local fishingMonitorActive = false -- mirrored from the Windows helper via hidden status bindings
local fishingReadyForBite = false -- our own rod is cast and waiting for the bite
local fishResetIdle -- forward declaration for in-game option callbacks
local elapsed = 0
local gcdActive = false
local gcdDetectionAvailable = false
local gcdPollElapsed = 0
local GCD_PROBE_SPELL_ID = 29515 -- diagnostic only; Forever may not expose this probe in combat.
local GCD_MAX_DURATION = 1.60
local GCD_FALLBACK_DURATION = 1.50
local gcdEndTime = 0
local gcdProbeSpellID = nil
local gcdProbeSlot = nil
local gcdLastSource = "none"
local GCD_POLL_INTERVAL = 0.01

local function updateText()
    -- Macro running/stopped is communicated only by the strip background:
    -- green = running, red = stopped. Append a clear marker while the unified
    -- Windows helper is actively monitoring the selected WoW process audio.
    local label
    if combatMode == "combat" and gcdActive then
        label = "GCD"
    else
        label = combatLabel
    end
    if fishingMonitorActive and db.showFishingMonitorStatus then
        label = label .. " · 钓鱼监听"
    end
    statusText:SetText(label)
    resizePanelToText()
end

-- Set the initial width to the initial label before the first state event.
updateText()

local function isSecretValue(value)
    if type(issecretvalue) == "function" then
        local ok, secret = pcall(issecretvalue, value)
        return ok and secret == true
    end
    return false
end

-- Returns (active, available). Forever currently exposes the non-secret
-- isActive boolean for spell 29515 even though startTime/duration are secret
-- in combat. Do not compare or calculate with those secret time fields.
local function findSpellBookSlot(spellID)
    if not spellID or not GetSpellBookItemInfo then return nil end
    local maxSlots = 0
    if GetNumSpellTabs then
        local tabs = GetNumSpellTabs()
        for i = 1, tabs do
            local _, _, offset, numSpells = GetSpellTabInfo(i)
            if offset and numSpells then
                local last = offset + numSpells
                if last > maxSlots then maxSlots = last end
            end
        end
    end
    if maxSlots <= 0 then maxSlots = 300 end
    for slot = 1, maxSlots do
        local ok, slotType, slotSpellID = pcall(GetSpellBookItemInfo, slot, "spell")
        if ok and slotType == "SPELL" and tonumber(slotSpellID) == tonumber(spellID) then
            return slot
        end
    end
    return nil
end

local function readLegacySpellCooldown(slot)
    if not slot or not GetSpellCooldown then return nil, nil end
    local ok, startTime, duration = pcall(GetSpellCooldown, slot, "spell")
    if ok and type(startTime) == "number" and type(duration) == "number" then
        return startTime, duration
    end
    return nil, nil
end

local function armGCDFromSpellCast(spellID)
    if combatMode ~= "combat" then return end

    -- Best path on Forever: read the cooldown of a spellbook slot whose base
    -- cooldown is zero. The slot API exposes the shared cooldown window even
    -- when the modern spell-ID cooldown fields are secret in combat.
    local slot = findSpellBookSlot(spellID)
    if slot then
        local startTime, duration = readLegacySpellCooldown(slot)
        if duration and duration > 0 and duration <= GCD_MAX_DURATION then
            gcdEndTime = math.max(gcdEndTime, startTime + duration)
            gcdProbeSpellID = spellID
            gcdProbeSlot = slot
            gcdLastSource = "spellbook"
            return
        end
    end

    -- If the just-cast spell has its own cooldown, it is not a safe GCD probe.
    -- Fall back to the standard GCD length rather than accidentally treating a
    -- 10/30/60 second ability cooldown as GCD.
    gcdEndTime = math.max(gcdEndTime, GetTime() + GCD_FALLBACK_DURATION)
    gcdProbeSpellID = spellID
    gcdProbeSlot = slot
    gcdLastSource = "fallback"
end

local function readGCDState()
    if combatMode ~= "combat" then
        return false, true
    end
    local now = GetTime()
    if gcdEndTime > now then
        return true, true
    end
    gcdEndTime = 0
    return false, true
end

local function updateSensorColor()
    if combatMode == "chat" then
        -- BLUE: chat edit box has focus; the helper must stop immediately.
        sensorTexture:SetColorTexture(0, 0, 1, 1)
    elseif combatMode == "combat" and gcdActive then
        -- YELLOW: actual combat + GCD; pause sending without clearing macro state.
        sensorTexture:SetColorTexture(1, 0.90, 0.05, 1)
    elseif combatMode == "combat" then
        -- GREEN: actual combat; macro may start or continue.
        sensorTexture:SetColorTexture(0.10, 1.00, 0.20, 1)
    elseif combatMode == "hostile" then
        -- MAGENTA: an attackable living enemy is selected outside combat.
        -- This is distinct from real combat so the helper can stop cleanly
        -- when the hostile target is cleared or becomes invalid.
        sensorTexture:SetColorTexture(1.00, 0.05, 1.00, 1)
    elseif fishingMonitorActive and db.fishingEnabled and fishingReadyForBite and combatMode == "idle" then
        -- CYAN: our own rod is cast and waiting; sound matching is allowed only now.
        -- This replaces the old synthetic audio pulse so it cannot contaminate
        -- the fish-bite sample matcher or be confused with another player's sound.
        sensorTexture:SetColorTexture(0.05, 0.82, 1.00, 1)
    else
        -- RED: neither combat nor a valid hostile target nor fishing-wait is active.
        sensorTexture:SetColorTexture(1.00, 0.10, 0.12, 1)
    end
end

local function setFishingReadyForBite(active)
    active = active and fishingMonitorActive and db.fishingEnabled and combatMode == "idle" or false
    if active == fishingReadyForBite then return end
    fishingReadyForBite = active
    updateSensorColor()
end

local function updateGCDState()
    local detected, available = readGCDState()
    gcdDetectionAvailable = available
    -- A GCD outside combat never pauses an inactive sender; only expose the
    -- yellow sensor state while the player is in combat.
    local active = (combatMode == "combat") and detected or false
    if active ~= gcdActive then
        gcdActive = active
        updateSensorColor()
        updateText()
    end
end

local function savePanelPosition()
    local left, bottom = frame:GetLeft(), frame:GetBottom()
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    if left and bottom then
        db.panelPosX = clampRatio(left / parentWidth)
        db.panelPosY = clampRatio(bottom / parentHeight)
        db.posX, db.posY = db.panelPosX, db.panelPosY -- backwards-compatible aliases
        db.positionFormat = "percent"
        db.point, db.relativePoint = "BOTTOMLEFT", "BOTTOMLEFT"
        db.x, db.y = left, bottom
    end
end

local function saveSensorPosition()
    local left, bottom = pixelSensor:GetLeft(), pixelSensor:GetBottom()
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    if left and bottom then
        db.sensorPosX = clampRatio(left / parentWidth)
        db.sensorPosY = clampRatio(bottom / parentHeight)
    end
end

local function applySensorPosition()
    if pixelSensor.SetUserPlaced then pixelSensor:SetUserPlaced(false) end
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    local maxLeft = math.max(0, parentWidth - pixelSensor:GetWidth())
    local maxBottom = math.max(0, parentHeight - pixelSensor:GetHeight())
    local left = math.max(0, math.min(clampRatio(db.sensorPosX) * parentWidth, maxLeft))
    local bottom = math.max(0, math.min(clampRatio(db.sensorPosY) * parentHeight, maxBottom))
    pixelSensor:ClearAllPoints()
    pixelSensor:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
    if pixelSensor.SetUserPlaced then pixelSensor:SetUserPlaced(false) end
end

local function applySharedPositions()
    applyPanelPosition()
    applySensorPosition()
end

local function setPanelPositionRatios(x, y)
    db.panelPosX, db.panelPosY = clampRatio(x), clampRatio(y)
    db.posX, db.posY = db.panelPosX, db.panelPosY
    db.positionFormat = "percent"
    applyPanelPosition()
    savePanelPosition()
end

local function setSensorPositionRatios(x, y)
    db.sensorPosX, db.sensorPosY = clampRatio(x), clampRatio(y)
    applySensorPosition()
    saveSensorPosition()
end

local function defaultSensorPositionRatios()
    local parentWidth = math.max(1, UIParent:GetWidth())
    local parentHeight = math.max(1, UIParent:GetHeight())
    local panelLeft = clampRatio(db.panelPosX) * parentWidth
    local panelBottom = clampRatio(db.panelPosY) * parentHeight
    local size = pixelSensor:GetWidth()
    local left = panelLeft + 17.5 - size / 2
    local bottom = panelBottom + frame:GetHeight() / 2 - size / 2
    left = math.max(0, math.min(left, math.max(0, parentWidth - size)))
    bottom = math.max(0, math.min(bottom, math.max(0, parentHeight - size)))
    return left / parentWidth, bottom / parentHeight
end

local function setCombatMode(mode)
    if mode == combatMode then
        updateSensorColor()
        return
    end
    combatMode = mode
    if mode ~= "idle" then setFishingReadyForBite(false) end
    if mode == "combat" then
        combatLabel = "战斗"
    elseif mode == "hostile" then
        -- A hostile target permits macro activation, but is not real combat:
        -- keep GCD detection restricted to actual combat state.
        combatLabel = "敌对目标"
        gcdActive = false
    elseif mode == "chat" then
        combatLabel = "聊天"
        gcdActive = false -- chat focus takes priority over the temporary GCD pause
    else
        combatLabel = "待机"
        gcdActive = false
    end
    updateSensorColor()
    updateText()
end

local function updateMacroBackground()
    if macroRunning then
        -- Macro is actively sending keys.
        bg:SetColorTexture(0.08, 0.52, 0.20, 0.97)
        accent:SetColorTexture(0.35, 1.00, 0.48, 1.00)
    else
        -- Macro is stopped or has not yet been activated.
        bg:SetColorTexture(0.58, 0.08, 0.11, 0.97)
        accent:SetColorTexture(1.00, 0.34, 0.40, 1.00)
    end
end

function WCB_SetMacroState(running)
    local wasRunning = macroRunning
    macroRunning = running and true or false
    macroLabel = macroRunning and "宏运行中" or "宏已停止"

    if macroRunning then
        -- Restore the full strip immediately when the user starts the macro.
        autoHideElapsed = 0
        autoHidden = false
        if db.shown then frame:Show() end
        if db.sensorShown then
            refreshSensorInteraction()
            pixelSensor:Show()
        end
    elseif wasRunning then
        -- Begin a fresh auto-hide countdown only on a running -> stopped edge.
        autoHideElapsed = 0
    end

    updateMacroBackground()
    updateText()
end

-- Dedicated invisible buttons receive the helper's internal key bindings.
-- SetBindingClick dispatches an actual Button:OnClick event, avoiding custom
-- The buttons remain shown but transparent
-- so keyboard-triggered clicks work consistently in the Forever client.
local function createInternalStatusButton(globalName, running)
    local button = CreateFrame("Button", globalName, UIParent)
    button:SetSize(1, 1)
    button:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
    button:SetAlpha(0)
    button:EnableMouse(true)
    if button.RegisterForClicks then
        button:RegisterForClicks("LeftButtonUp")
    end
    button:SetScript("OnClick", function()
        WCB_SetMacroState(running)
    end)
    return button
end

local macroRunningButton = createInternalStatusButton("WCBMacroRunningButton", true)
local macroStoppedButton = createInternalStatusButton("WCBMacroStoppedButton", false)

local function setFishingMonitorState(active)
    fishingMonitorActive = active and true or false
    if not fishingMonitorActive then setFishingReadyForBite(false) end
    if fishingMonitorActive and db.shown then
        -- Keep the visible status strip present while its monitoring marker is useful.
        autoHidden = false
        autoHideElapsed = 0
        frame:Show()
    end
    updateText()
end

local function createFishingMonitorStatusButton(globalName, active)
    local button = CreateFrame("Button", globalName, UIParent)
    button:SetSize(1, 1)
    button:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
    button:SetAlpha(0)
    button:EnableMouse(true)
    if button.RegisterForClicks then button:RegisterForClicks("LeftButtonUp") end
    button:SetScript("OnClick", function() setFishingMonitorState(active) end)
    return button
end

local fishingMonitorOnButton = createFishingMonitorStatusButton("WCBFishingMonitorOnButton", true)
local fishingMonitorOffButton = createFishingMonitorStatusButton("WCBFishingMonitorOffButton", false)

-- The Windows helper sends this addon-only chord only after SendInput accepts
-- the configured in-game Toggle Autorun key. The notice is intentionally a
-- short center-screen confirmation and does not alter macro/fishing state.
local autoForwardNoticeButton = CreateFrame("Button", "WCBForwardNoticeButton", UIParent)
autoForwardNoticeButton:SetSize(1, 1)
autoForwardNoticeButton:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
autoForwardNoticeButton:SetAlpha(0)
autoForwardNoticeButton:EnableMouse(true)
if autoForwardNoticeButton.RegisterForClicks then
    autoForwardNoticeButton:RegisterForClicks("LeftButtonUp")
end
autoForwardNoticeButton:SetScript("OnClick", function()
    local message = "自动前进已开启"
    if UIErrorsFrame and UIErrorsFrame.AddMessage then
        UIErrorsFrame:AddMessage(message, 0.25, 1.00, 0.40, 1.00, 2.5)
    else
        print("|cff55ddffWoW Combat Bridge：|r " .. message)
    end
end)

-- Small right-click context menu; the status strip itself stays text-minimal.
local contextMenu = CreateFrame("Frame", "WoWCombatBridgeContextMenu", UIParent)
contextMenu:SetSize(116, 34)
contextMenu:SetFrameStrata("DIALOG")
contextMenu:SetClampedToScreen(true)
contextMenu:EnableMouse(true)
contextMenu:Hide()

local menuBg = contextMenu:CreateTexture(nil, "BACKGROUND")
menuBg:SetAllPoints(contextMenu)
menuBg:SetColorTexture(0.105, 0.135, 0.16, 0.97)

local menuItem = CreateFrame("Button", nil, contextMenu)
menuItem:SetPoint("TOPLEFT", contextMenu, "TOPLEFT", 3, -3)
menuItem:SetPoint("BOTTOMRIGHT", contextMenu, "BOTTOMRIGHT", -3, 3)
menuItem:EnableMouse(true)
local menuItemBg = menuItem:CreateTexture(nil, "BACKGROUND")
menuItemBg:SetAllPoints(menuItem)
menuItemBg:SetColorTexture(0.16, 0.20, 0.23, 0.98)
local menuItemText = menuItem:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
menuItemText:SetPoint("CENTER", menuItem, "CENTER", 0, 0)

local refreshOptionsPanel

local function refreshMenuText()
    menuItemText:SetText(db.panelLocked and "解锁状态条位置" or "锁定状态条位置")
end

menuItem:SetScript("OnEnter", function()
    menuItemBg:SetColorTexture(0.22, 0.29, 0.32, 1)
end)
menuItem:SetScript("OnLeave", function()
    menuItemBg:SetColorTexture(0.16, 0.20, 0.23, 0.98)
end)
menuItem:SetScript("OnClick", function()
    db.panelLocked = not db.panelLocked
    db.locked = db.panelLocked
    refreshMenuText()
    if refreshOptionsPanel then refreshOptionsPanel() end
    contextMenu:Hide()
    print("|cff55ddffWoW Combat Bridge:|r 状态条位置" .. (db.panelLocked and "已锁定" or "已解锁"))
end)

frame:SetScript("OnDragStart", function(self)
    if not db.panelLocked then self:StartMoving() end
end)
frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    if self.SetUserPlaced then self:SetUserPlaced(false) end
    savePanelPosition()
end)

pixelSensor:SetScript("OnDragStart", function(self)
    if not db.sensorLocked then self:StartMoving() end
end)
pixelSensor:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    if self.SetUserPlaced then self:SetUserPlaced(false) end
    saveSensorPosition()
    print("|cff55ddffWoW Combat Bridge:|r 检测点位置已保存为全角色共享；请在 Windows 辅助程序中重新校准检测点像素。")
end)
frame:SetScript("OnMouseUp", function(self, button)
    if button == "RightButton" then
        if contextMenu:IsShown() then
            contextMenu:Hide()
        else
            refreshMenuText()
            local x, y = GetCursorPosition()
            local scale = UIParent:GetEffectiveScale()
            contextMenu:ClearAllPoints()
            contextMenu:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
            contextMenu:Show()
        end
    end
end)

applySharedPositions()
if db.shown then frame:Show() else frame:Hide() end
if db.sensorShown then pixelSensor:Show() else pixelSensor:Hide() end

local function isChatInputFocused()
    -- Try current Classic/Forever and newer FrameXML chat APIs first.
    if ChatFrameUtil and ChatFrameUtil.GetActiveWindow then
        local ok, active = pcall(ChatFrameUtil.GetActiveWindow)
        if ok and active then return true end
    end
    if ChatEdit_GetActiveWindow then
        local ok, active = pcall(ChatEdit_GetActiveWindow)
        if ok and active then return true end
    end
    if ACTIVE_CHAT_EDIT_BOX then return true end

    -- Fallback: check the actual focused frame name/type.
    if GetCurrentKeyBoardFocus then
        local ok, focus = pcall(GetCurrentKeyBoardFocus)
        if ok and focus then
            local name = focus.GetName and focus:GetName() or ""
            if name and name:match("^ChatFrame%d*EditBox$") then
                return true
            end
            if focus.IsObjectType then
                local typeOK, isEditBox = pcall(focus.IsObjectType, focus, "EditBox")
                if typeOK and isEditBox and name and name:lower():find("chat", 1, true) then
                    return true
                end
            end
        end
    end

    -- Classic chat edit boxes are commonly named ChatFrame1EditBox ...
    local count = NUM_CHAT_WINDOWS or 10
    for i = 1, count do
        local editBox = _G["ChatFrame" .. i .. "EditBox"]
        if editBox and editBox.HasFocus then
            local ok, focused = pcall(editBox.HasFocus, editBox)
            if ok and focused then return true end
        end
    end
    return false
end

local function ensureInternalBindings()
    if not GetBindingAction or (not SetBindingClick and not SetBinding) then
        print("|cffff5555WoW Combat Bridge:|r 当前客户端缺少按键绑定 API，无法注册状态通知键。")
        return
    end
    if InCombatLockdown and InCombatLockdown() then return end

    local pairsToEnsure = {
        {
            "ALT-CTRL-SHIFT-F11",
            "WCBMacroRunningButton",
            "CLICK WCBMacroRunningButton:LeftButton",
            "WCB_MACRO_RUNNING",
        },
        {
            "ALT-CTRL-SHIFT-F10",
            "WCBMacroStoppedButton",
            "CLICK WCBMacroStoppedButton:LeftButton",
            "WCB_MACRO_STOPPED",
        },
        {
            "ALT-CTRL-SHIFT-F7",
            "WCBFishingMonitorOnButton",
            "CLICK WCBFishingMonitorOnButton:LeftButton",
            "WCB_FISHING_MONITOR_ON",
        },
        {
            "ALT-CTRL-SHIFT-F6",
            "WCBFishingMonitorOffButton",
            "CLICK WCBFishingMonitorOffButton:LeftButton",
            "WCB_FISHING_MONITOR_OFF",
        },
        {
            "ALT-CTRL-SHIFT-F8",
            "WCBForwardNoticeButton",
            "CLICK WCBForwardNoticeButton:LeftButton",
            "WCB_AUTO_FORWARD_NOTICE",
        },
    }
    local changed = false
    -- Remove only our own obsolete 2.5.2/2.5.3 stop mapping from F12.
    -- Do not disturb a user or another addon's unrelated F12 binding.
    local oldStopAction = GetBindingAction("ALT-CTRL-SHIFT-F12") or ""
    if oldStopAction == "WCB_MACRO_STOPPED" or oldStopAction == "CLICK WCBMacroStoppedButton:LeftButton" then
        if SetBinding("ALT-CTRL-SHIFT-F12") then
            changed = true
        end
    end
    for _, item in ipairs(pairsToEnsure) do
        local key, buttonName, expectedAction, legacyAction = item[1], item[2], item[3], item[4]
        local current = GetBindingAction(key) or ""
        if current ~= expectedAction then
            -- 2.5.2 may have saved the old custom action names to the user's
            -- binding set. Those two exact legacy values are safe to replace.
            if current == "" or current == legacyAction then
                local ok
                if SetBindingClick then
                    ok = SetBindingClick(key, buttonName, "LeftButton")
                else
                    ok = SetBinding(key, expectedAction)
                end
                if ok then
                    local actual = GetBindingAction(key) or ""
                    if actual == expectedAction then
                        changed = true
                    else
                        print("|cffff5555WoW Combat Bridge:|r 绑定设置后校验失败 " .. key .. "，实际动作：" .. tostring(actual))
                    end
                else
                    print("|cffff5555WoW Combat Bridge:|r 无法注册状态按钮绑定 " .. key)
                end
            else
                print("|cffffaa33WoW Combat Bridge:|r 内部状态键 " .. key .. " 已被其他动作占用：" .. tostring(current))
            end
        end
    end
    if changed and SaveBindings and GetCurrentBindingSet then
        SaveBindings(GetCurrentBindingSet())
    end
end

local function readUnitBoolean(api, ...)
    if type(api) ~= "function" then return nil end
    local ok, value = pcall(api, ...)
    if not ok or isSecretValue(value) or type(value) ~= "boolean" then
        return nil
    end
    return value
end

local function readUnitReaction()
    if type(UnitReaction) ~= "function" then return nil end
    local ok, reaction = pcall(UnitReaction, "player", "target")
    if not ok or isSecretValue(reaction) or type(reaction) ~= "number" then
        return nil
    end
    return reaction
end

local function getHostileTargetInfo()
    -- Use several read-only relationship APIs. UnitCanAttack and UnitIsEnemy
    -- are preferred; UnitReaction is a fallback for Retail targets whose
    -- relationship API is unavailable/opaque. Reactions 1-3 are attack-hostile;
    -- reaction 4 is neutral and must not block automatic forward movement.
    local exists = readUnitBoolean(UnitExists, "target") == true
    local canAttack = readUnitBoolean(UnitCanAttack, "player", "target")
    local isEnemy = readUnitBoolean(UnitIsEnemy, "player", "target")
    local reaction = readUnitReaction()
    local dead = readUnitBoolean(UnitIsDeadOrGhost, "target") == true
    local reactionHostile = reaction ~= nil and reaction >= 1 and reaction <= 3
    local hostile = exists and not dead and
        (canAttack == true or isEnemy == true or reactionHostile)
    return hostile, exists, canAttack, isEnemy, dead, reaction
end

local function hasAttackableHostileTarget()
    local hostile = getHostileTargetInfo()
    return hostile
end

local function updateCombatMode()
    -- This addon only publishes eligibility (idle vs combat/chat/hostile) to the helper.
    -- It never sends the Toggle Autorun key and never turns auto-forward off.
    -- Chat focus takes priority and is detected both in and out of combat.
    if isChatInputFocused() then
        setCombatMode("chat")
        -- Chat focus itself is sufficient for the addon to mark the macro
        -- stopped. This also works while the chat edit box has focus, when
        -- game key bindings may not receive the helper's status chord.
        if macroRunning then
            WCB_SetMacroState(false)
        end
        return
    end

    local inCombat = UnitAffectingCombat and UnitAffectingCombat("player") or false
    if inCombat then
        setCombatMode("combat")
    elseif hasAttackableHostileTarget() then
        -- Allow the external helper's green-state start trigger before combat
        -- begins, as long as the selected target is a living attackable enemy.
        setCombatMode("hostile")
    else
        setCombatMode("idle")
    end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
eventFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
eventFrame:RegisterEvent("SPELL_UPDATE_COOLDOWN")
eventFrame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
eventFrame:RegisterEvent("DISPLAY_SIZE_CHANGED")
eventFrame:RegisterEvent("UI_SCALE_CHANGED")
eventFrame:SetScript("OnEvent", function(_, event, unit, castGUID, spellID)
    updateCombatMode()
    if event == "UNIT_SPELLCAST_SUCCEEDED" and unit == "player" then
        armGCDFromSpellCast(spellID)
        updateGCDState()
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        updateGCDState()
    elseif event == "PLAYER_LOGIN" then
        -- The client restores named user-placed frames from per-character
        -- layout-local.wtf before PLAYER_LOGIN. Re-apply the shared anchor now,
        -- after that restore has completed.
        applySharedPositions()
        WCB_SetMacroState(false)
        if C_Timer and C_Timer.After then
            C_Timer.After(1.0, ensureInternalBindings)
        else
            ensureInternalBindings()
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Also cover /reload and clients that finish layout restoration during
        -- PLAYER_ENTERING_WORLD rather than before PLAYER_LOGIN.
        if C_Timer and C_Timer.After then
            C_Timer.After(0.1, function() applySharedPositions() end)
            C_Timer.After(1.0, ensureInternalBindings)
        else
            applySharedPositions()
            ensureInternalBindings()
        end
    elseif event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
        -- Recalculate from ratios whenever the effective UIParent size changes.
        if C_Timer and C_Timer.After then
            C_Timer.After(0.1, function() applySharedPositions() end)
        else
            applySharedPositions()
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if C_Timer and C_Timer.After then
            C_Timer.After(0.2, ensureInternalBindings)
        else
            ensureInternalBindings()
        end
    end
end)

eventFrame:SetScript("OnUpdate", function(_, delta)
    -- Keep combat/chat monitoring alive even after the visible status strip hides.
    elapsed = elapsed + delta
    if elapsed >= 0.15 then
        elapsed = 0
        updateCombatMode()
    end

    -- Poll the readable GCD-active boolean frequently. The helper samples the
    -- pixel sensor independently; the two short intervals keep pause/resume
    -- latency low without relying on secret cooldown timestamps.
    gcdPollElapsed = gcdPollElapsed + delta
    if gcdPollElapsed >= GCD_POLL_INTERVAL then
        gcdPollElapsed = 0
        updateGCDState()
    end

    -- Auto-hide affects only the visible status strip; the independently-placed
    -- detector remains visible when its own visibility option is enabled.
    if db.shown and not macroRunning and not (fishingMonitorActive and db.showFishingMonitorStatus)
        and not autoHidden and autoHideSeconds > 0 then
        autoHideElapsed = autoHideElapsed + delta
        if autoHideElapsed >= autoHideSeconds then
            autoHidden = true
            frame:Hide()
            if db.sensorShown then pixelSensor:Show() end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- Fishing wait-state integration.
-- The addon exposes a cyan sensor state only while our own rod is waiting for
-- a bite. The helper then matches real process audio; no synthetic cue is played.
-- ---------------------------------------------------------------------------
local FISHING_SIGNAL_SOUND = "Interface\\AddOns\\WoWCombatBridge\\signal.ogg"
local FISHING_DEFAULT_DELAY = 3
local FISHING_MIN_DELAY, FISHING_MAX_DELAY = 0.5, 60
local FISHING_DEFAULT_REPEAT = 1.0
local FISHING_MIN_REPEAT, FISHING_MAX_REPEAT = 0.2, 60
local FISHING_SPELL_IDS = {
    [7620] = true, [131474] = true, [131476] = true, [18248] = true,
    [227511] = true, [51294] = true, [63275] = true, [158743] = true,
    [1303761] = true,
}
local fishElapsed = 0
local fishHasPole = false
local fishCasting = false
local fishLootOpen = false
local fishLootGraceUntil = 0
local fishIdleSince = nil
local fishSignalSent = false
local fishSignalCount = 0
local fishNextSignalAt = 0
local fishBlockedState = false
local fishWasInCombat = false
local fishPendingUntil = 0
local fishKnownSpellNames = {}

local function fishAddSpellName(spellID)
    local name
    if C_Spell and C_Spell.GetSpellName then name = C_Spell.GetSpellName(spellID) end
    if not name and GetSpellInfo then name = GetSpellInfo(spellID) end
    if type(name) == "string" and name ~= "" then fishKnownSpellNames[name] = true end
end

local function fishIsSpellText(value)
    if type(value) ~= "string" or value == "" then return false end
    if fishKnownSpellNames[value] then return true end
    local lower = string.lower(value)
    return string.find(lower, "fishing", 1, true) ~= nil
        or string.find(lower, "fish", 1, true) ~= nil
        or string.find(value, "钓鱼", 1, true) ~= nil
end

local function fishIsCastEvent(...)
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        if type(value) == "number" and FISHING_SPELL_IDS[value] then return true end
        if fishIsSpellText(value) then return true end
    end
    return false
end

local function fishIsFishingChannelActive()
    if type(UnitChannelInfo) ~= "function" then return false end
    local values = { UnitChannelInfo("player") }
    if #values == 0 then return false end
    for _, value in ipairs(values) do
        if type(value) == "number" and FISHING_SPELL_IDS[value] then return true end
        if fishIsSpellText(value) then return true end
    end
    return false
end

-- Fishing poles are identified by their item category, not by a fixed item ID.
-- In WoW Forever (1.60.1), fishing poles are Weapon(2) / Fishing Pole(20)
-- and are equipped in the main-hand slot. The text checks are compatibility
-- fallbacks for localized/custom item data or clients whose item cache differs.
local function fishTextLooksLikePole(value)
    if type(value) ~= "string" or value == "" then return false end
    local lower = string.lower(value)
    local terms = {
        "fishing pole", "fishing poles", "fishingpole", "fishing rod", "fishing rods",
        "鱼竿", "钓鱼竿", "渔竿", "钓竿",
    }
    for _, term in ipairs(terms) do
        if string.find(lower, string.lower(term), 1, true) then return true end
    end
    return false
end

local function fishItemIsPole(item)
    if not item then return false end

    local getInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if type(getInstant) == "function" then
        local ok, _, itemType, itemSubType, itemEquipLoc, _, classID, subClassID = pcall(getInstant, item)
        if ok then
            if tonumber(classID) == 2 and tonumber(subClassID) == 20 then return true end
            if fishTextLooksLikePole(itemSubType) then return true end
        end
    end

    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if type(getInfo) == "function" then
        local ok, itemName, itemLink, _, _, _, itemType, itemSubType, _, itemEquipLoc,
            _, _, classID, subClassID = pcall(getInfo, item)
        if ok then
            if tonumber(classID) == 2 and tonumber(subClassID) == 20 then return true end
            if fishTextLooksLikePole(itemSubType) then return true end
            -- Last-resort localized item-name/link check. Require a weapon slot so
            -- ordinary fishing-related quest items are not mistaken for a pole.
            local isWeaponSlot = itemEquipLoc == "INVTYPE_2HWEAPON"
                or itemEquipLoc == "INVTYPE_WEAPON"
                or itemEquipLoc == "INVTYPE_WEAPONMAINHAND"
                or itemEquipLoc == "INVTYPE_WEAPONOFFHAND"
            if isWeaponSlot and (fishTextLooksLikePole(itemName) or fishTextLooksLikePole(itemLink)) then
                return true
            end
        end
    end

    -- Inventory links include the localized item name in square brackets.
    if type(item) == "string" and fishTextLooksLikePole(item) then return true end
    return false
end

local function fishGetEquippedPoleSlot()
    -- All fishing poles in the current WoW Forever item list are two-handed,
    -- so slot 16 is the normal location. Slot 17 is also checked defensively
    -- for custom/server-side variants that may be one-handed.
    for _, slot in ipairs({ 16, 17 }) do
        local item = GetInventoryItemLink and GetInventoryItemLink("player", slot)
        if not item and GetInventoryItemID then
            item = GetInventoryItemID("player", slot)
        end
        if item and fishItemIsPole(item) then return slot end
    end
    return nil
end

local function fishIsPoleEquipped()
    return fishGetEquippedPoleSlot() ~= nil
end

local function fishIsCastingNonFishing()
    if type(UnitCastingInfo) == "function" then
        local values = { UnitCastingInfo("player") }
        if #values > 0 then return true end
    end
    if type(UnitChannelInfo) == "function" then
        local values = { UnitChannelInfo("player") }
        if #values > 0 then
            for _, value in ipairs(values) do
                if type(value) == "string" and value ~= "" and not fishIsSpellText(value) then return true end
                if type(value) == "number" and not FISHING_SPELL_IDS[value] then return true end
            end
        end
    end
    return false
end

local function fishIsMoving()
    if type(GetUnitSpeed) == "function" then
        local speed = GetUnitSpeed("player")
        return type(speed) == "number" and speed > 0.01
    end
    if type(UnitIsMoving) == "function" then return UnitIsMoving("player") == true end
    return false
end

local function fishIsTextInputFocused()
    if type(GetCurrentKeyBoardFocus) == "function" then
        local focus = GetCurrentKeyBoardFocus()
        if focus then
            local ok, isEditBox = pcall(function() return focus:IsObjectType("EditBox") end)
            if ok and isEditBox then return true end
            if ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow() == focus then return true end
        end
    end
    if type(ChatEdit_GetActiveWindow) == "function" then
        local active = ChatEdit_GetActiveWindow()
        if active and active.IsShown and active:IsShown() then return true end
    end
    return false
end

local function fishIsLootOpen()
    if fishLootOpen then return true end
    if LootFrame and LootFrame.IsShown then
        local ok, shown = pcall(LootFrame.IsShown, LootFrame)
        if ok and shown then return true end
    end
    return false
end

local function fishResetSignalCycle()
    fishSignalSent = false
    fishSignalCount = 0
    fishNextSignalAt = 0
end

fishResetIdle = function()
    fishIdleSince = nil
    fishResetSignalCycle()
    setFishingReadyForBite(false)
end

local function fishPlaySignal()
    fishSignalSent = true
    fishSignalCount = fishSignalCount + 1
    fishNextSignalAt = GetTime() + db.fishingRepeatInterval
    local ok, result = pcall(PlaySoundFile, FISHING_SIGNAL_SOUND, "Master")
    if not ok or result == false then
        if fishSignalCount == 1 or fishSignalCount % 5 == 0 then
            print("|cffff5555WoW Combat Bridge:|r 钓鱼专用提示音播放失败；请检查 WoWCombatBridge/signal.ogg 和游戏音效音量。")
        end
        return
    end
    if fishSignalCount == 1 then
        print("|cff55ddffWoW Combat Bridge:|r 鱼竿闲置等待时间已到；发送专用信号，Windows 程序识别后发送自定义触发按键。")
    elseif fishSignalCount == 2 or fishSignalCount % 5 == 0 then
        print("|cff55ddffWoW Combat Bridge:|r 尚未检测到开始钓鱼，已重发专用提示信号（第 " .. fishSignalCount .. " 次）。")
    end
end

local function fishCheckState()
    if not db.fishingEnabled or not fishingMonitorActive then
        setFishingReadyForBite(false)
        fishIdleSince = nil
        fishResetSignalCycle()
        fishHasPole = false
        fishCasting = false
        fishPendingUntil = 0
        return
    end

    local now = GetTime()
    local poleNow = fishIsPoleEquipped()
    local inCombat = UnitAffectingCombat and UnitAffectingCombat("player") or false
    local channelNow = fishIsFishingChannelActive()

    if not poleNow then
        fishHasPole = false
        fishCasting = false
        fishPendingUntil = 0
        fishLootGraceUntil = 0
        fishWasInCombat = inCombat and true or false
        fishResetIdle()
        return
    end

    if not fishHasPole then
        fishHasPole = true
        fishCasting = false
        fishPendingUntil = 0
        fishLootGraceUntil = 0
        fishResetIdle()
    end

    if inCombat then
        fishWasInCombat = true
        fishCasting = false
        fishPendingUntil = 0
        fishResetIdle()
        return
    elseif fishWasInCombat then
        fishWasInCombat = false
        fishResetIdle()
        fishIdleSince = now
    end

    if channelNow or fishCasting or now < fishPendingUntil then
        setFishingReadyForBite(false)
        fishCasting = true
        fishLootGraceUntil = 0
        fishIdleSince = nil
        fishResetSignalCycle()
        return
    end

    if fishIsLootOpen() then
        setFishingReadyForBite(false)
        fishBlockedState = true
        fishIdleSince = nil
        fishResetSignalCycle()
        return
    end
    if now < fishLootGraceUntil then
        setFishingReadyForBite(false)
        fishBlockedState = true
        fishIdleSince = nil
        fishResetSignalCycle()
        return
    end

    if fishIsCastingNonFishing() or fishIsMoving() or fishIsTextInputFocused() then
        setFishingReadyForBite(false)
        fishBlockedState = true
        fishIdleSince = nil
        fishResetSignalCycle()
        return
    elseif fishBlockedState then
        fishBlockedState = false
        fishIdleSince = now
        fishResetSignalCycle()
    end

    if not fishIdleSince then fishIdleSince = now end
    if (now - fishIdleSince) >= db.fishingDelay then
        setFishingReadyForBite(true)
        if not fishSignalSent or now >= fishNextSignalAt then fishPlaySignal() end
    else
        setFishingReadyForBite(false)
    end
end

local fishEventFrame = CreateFrame("Frame")
for _, event in ipairs({
    "PLAYER_EQUIPMENT_CHANGED", "UNIT_INVENTORY_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
    "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP",
    "LOOT_READY", "LOOT_OPENED", "LOOT_CLOSED",
}) do
    fishEventFrame:RegisterEvent(event)
end
for _, spellID in ipairs({ 7620, 131474, 131476, 18248, 227511, 51294, 63275, 158743, 1303761 }) do
    fishAddSpellName(spellID)
end
fishEventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "LOOT_OPENED" then
        fishLootOpen = true
        fishIdleSince = nil
    elseif event == "LOOT_CLOSED" then
        fishLootOpen = false
        fishLootGraceUntil = GetTime() + 0.25
        fishIdleSince = GetTime()
    elseif event == "LOOT_READY" then
        fishLootGraceUntil = math.max(fishLootGraceUntil, GetTime() + 0.75)
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        local unit = select(1, ...)
        if unit == "player" and fishIsCastEvent(select(2, ...)) then
            fishCasting = true
            fishPendingUntil = 0
            fishIdleSince = nil
            fishResetSignalCycle()
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_START" then
        local unit = select(1, ...)
        if unit == "player" and fishIsCastEvent(select(2, ...)) then
            fishPendingUntil = GetTime() + 1.75
            fishCasting = true
            fishIdleSince = nil
            fishResetSignalCycle()
        end
    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        local unit = select(1, ...)
        if unit == "player" then
            local wasFishing = fishCasting or fishIsCastEvent(select(2, ...))
            fishCasting = false
            if wasFishing then
                fishPendingUntil = 0
                fishIdleSince = GetTime()
                fishLootGraceUntil = math.max(fishLootGraceUntil, GetTime() + 1.0)
            end
        end
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        local unit = select(1, ...)
        if unit == "player" and fishIsCastEvent(select(2, ...)) then
            fishPendingUntil = 0
            fishCasting = false
            fishIdleSince = GetTime()
            fishLootGraceUntil = math.max(fishLootGraceUntil, GetTime() + 1.0)
        end
    end
end)

fishEventFrame:SetScript("OnUpdate", function(_, delta)
    fishElapsed = fishElapsed + delta
    if fishElapsed >= 0.10 then
        fishElapsed = 0
        fishCheckState()
    end
end)

local function printHelp()
    print("|cff55ddffWoW Combat Bridge 帮助（2.6.28 无限服版）|r")
    print("|cffffdd66界面与位置：|r")
    print("/wcb show  - 显示状态条并重置隐藏倒计时")
    print("/wcb hide  - 手动隐藏状态条和检测点")
    print("/wcb lock / unlock - 锁定/解锁状态条位置（也可右键状态条切换）")
    print("/wcb reset - 恢复状态条默认位置")
    print("/wcb pos - 查看状态条屏幕比例坐标")
    print("/wcb pos 0.3000 0.7000 - 设置状态条坐标")
    print("/wcb sensor show / hide - 显示/隐藏检测点（隐藏后辅助程序无法检测）")
    print("/wcb sensor lock / unlock - 锁定/解锁独立检测点位置")
    print("/wcb sensor reset - 恢复检测点默认位置")
    print("/wcb sensorpos - 查看检测点屏幕比例坐标")
    print("/wcb sensorpos 0.3000 0.7000 - 设置检测点坐标")
    print("/wcb config - 打开游戏设置选项中的 WoWCombatBridge 面板")
    print("/wcb config - 打开游戏设置中的 WoWCombatBridge 选项")
    print("/wcb status - 查看战斗、宏和自动隐藏状态")
    print("|cffffdd66自动隐藏：|r")
    print("/wcb autohide - 查看当前自动隐藏时间")
    print("/wcb autohide 30 - 设置停止后 30 秒自动隐藏（范围 1～3600 秒）")
    print("/wcb autohide off - 关闭自动隐藏")
    print("|cffffdd66诊断与测试：|r")
    print("/wcb bindings - 查看插件内部状态按键绑定")
    print("/wcb button on  - 测试运行按钮回调（只改变插件显示状态）")
    print("/wcb button off - 测试停止按钮回调（只改变插件显示状态）")
    print("/wcb macro on / off - 测试绿色/红色背景（不启动实际连发）")
    print("/wcb testcolor on / off - 上述背景颜色测试的别名")
    print("/wcb chat - 检查插件是否识别到聊天输入框焦点")
    print("/wcb target - 输出目标存在/敌对/可攻击/死亡诊断")
    print("/wcb gcd - 查看当前 GCD 检测状态（基于实际施法事件）")
    print("/wcb fishing status - 查看自动提示与 Windows 监听状态")
    print("/wcb fishing on / off - 启用或停用鱼漂等待状态")
    print("提示：宏启停仍只使用你在 Windows 辅助程序中设置的一个自定义快捷键。")
    print("提示：处于战斗中，或当前选中可攻击的存活敌对目标时，按快捷键均可启动连发。")
end

-- Blizzard Interface Options panel (Options -> AddOns -> WoWCombatBridge).
-- Uses classic InterfaceOptions_AddCategory when present (Infinite client),
-- with a modern Settings API fallback for newer clients.
local optionsParent = InterfaceOptionsFramePanelContainer or UIParent
local optionsPanel = CreateFrame("Frame", "WoWCombatBridgeOptionsPanel", optionsParent)
optionsPanel:SetSize(620, 620)
optionsPanel.name = "WoWCombatBridge"
local optionsTitle = optionsPanel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
optionsTitle:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", 16, -16)
optionsTitle:SetText("WoWCombatBridge 设置")
local optionsDesc = optionsPanel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
optionsDesc:SetPoint("TOPLEFT", optionsTitle, "BOTTOMLEFT", 0, -8)
optionsDesc:SetText("状态条和像素检测点分别定位；设置保存到账号级共享变量，同一账号下所有角色通用。")

local optionControls = {}
local function createOptionCheck(name, label, x, y, getter, setter)
    local button = CreateFrame("Button", name, optionsPanel)
    button:SetSize(580, 24)
    button:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", x, y)
    local box = button:CreateTexture(nil, "ARTWORK")
    box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
    box:SetSize(18, 18)
    box:SetPoint("LEFT", button, "LEFT", 0, 0)
    local tick = button:CreateTexture(nil, "OVERLAY")
    tick:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    tick:SetSize(18, 18)
    tick:SetPoint("CENTER", box, "CENTER", 0, 0)
    local text = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("LEFT", box, "RIGHT", 6, 0)
    text:SetText(label)
    button:SetScript("OnClick", function()
        setter(not getter())
        if refreshOptionsPanel then refreshOptionsPanel() end
    end)
    optionControls[#optionControls + 1] = function()
        if getter() == true then tick:Show() else tick:Hide() end
    end
    return button
end

local function createOptionButton(name, label, x, y, width, callback)
    local button = CreateFrame("Button", name, optionsPanel, "UIPanelButtonTemplate")
    button:SetSize(width or 180, 24)
    button:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", x, y)
    button:SetText(label)
    button:SetScript("OnClick", callback)
    return button
end

local function createOptionLabel(text, x, y)
    local label = optionsPanel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", x, y)
    label:SetText(text)
    return label
end

createOptionCheck("WCBOptionsShowPanel", "显示状态条", 20, -72,
    function() return db.shown end,
    function(value)
        db.shown = value
        autoHidden = false
        if value then
            autoHideElapsed = 0
            frame:Show()
        else
            frame:Hide()
        end
    end)

createOptionCheck("WCBOptionsSensorShown", "显示检测点（关闭后 Windows 辅助程序无法识别状态）", 20, -104,
    function() return db.sensorShown end,
    function(value)
        db.sensorShown = value
        if value then
            refreshSensorInteraction()
            pixelSensor:Show()
        else
            pixelSensor:Hide()
        end
    end)

createOptionCheck("WCBOptionsPanelLocked", "锁定状态条位置（取消勾选后可拖动状态条）", 20, -136,
    function() return db.panelLocked end,
    function(value)
        db.panelLocked = value
        db.locked = value
    end)

createOptionCheck("WCBOptionsSensorLocked", "锁定检测点位置（取消勾选后可拖动检测点）", 20, -168,
    function() return db.sensorLocked end,
    function(value)
        db.sensorLocked = value
        refreshSensorInteraction()
    end)

createOptionCheck("WCBOptionsAutoHide", "停止后自动隐藏状态条", 20, -200,
    function() return autoHideSeconds > 0 end,
    function(value)
        if value then
            autoHideSeconds = math.max(1, tonumber(db.autoHideLastSeconds) or 30)
        else
            if autoHideSeconds > 0 then db.autoHideLastSeconds = autoHideSeconds end
            autoHideSeconds = 0
        end
        db.autoHideSeconds = autoHideSeconds
        autoHideElapsed = 0
        if autoHidden and db.shown then
            autoHidden = false
            frame:Show()
        end
    end)

createOptionLabel("停止后自动隐藏延迟（秒）", 40, -236)
createOptionLabel("0=关闭；有效范围 0–3600", 310, -236)
local autoHideEdit = CreateFrame("EditBox", "WCBOptionsAutoHideSeconds", optionsPanel, "InputBoxTemplate")
autoHideEdit:SetSize(70, 22)
autoHideEdit:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", 220, -230)
autoHideEdit:SetAutoFocus(false)
autoHideEdit:SetNumeric(true)
autoHideEdit:SetMaxLetters(4)
autoHideEdit:SetText(tostring(autoHideSeconds))
autoHideEdit:SetScript("OnEnterPressed", function(self)
    local value = tonumber(self:GetText())
    if value and value >= 0 and value <= 3600 then
        value = math.floor(value)
        autoHideSeconds = value
        db.autoHideSeconds = value
        if value > 0 then db.autoHideLastSeconds = value end
        autoHideElapsed = 0
        if autoHidden and db.shown then
            autoHidden = false
            frame:Show()
        end
        self:ClearFocus()
        if refreshOptionsPanel then refreshOptionsPanel() end
    else
        self:SetText(tostring(autoHideSeconds))
        self:ClearFocus()
        print("|cffff5555WoW Combat Bridge:|r 自动隐藏秒数必须是 0 到 3600 的整数。")
    end
end)
autoHideEdit:SetScript("OnEditFocusLost", function(self)
    if self:GetText() == "" then self:SetText(tostring(autoHideSeconds)) end
end)

createOptionButton("WCBOptionsShowNow", "立即显示状态条", 20, -276, 150, function()
    db.shown = true
    autoHidden = false
    autoHideElapsed = 0
    frame:Show()
    if db.sensorShown then
        pixelSensor:Show()
        refreshSensorInteraction()
    end
    if refreshOptionsPanel then refreshOptionsPanel() end
end)
createOptionButton("WCBOptionsResetPanel", "重置状态条位置", 184, -276, 150, function()
    local x, y = defaultPositionRatios()
    setPanelPositionRatios(x, y)
    print("|cff55ddffWoW Combat Bridge:|r 状态条位置已重置。")
end)
createOptionButton("WCBOptionsResetSensor", "重置检测点位置", 348, -276, 150, function()
    local x, y = defaultSensorPositionRatios()
    setSensorPositionRatios(x, y)
    print("|cff55ddffWoW Combat Bridge:|r 检测点位置已重置；请重新校准辅助程序像素位置。")
end)

createOptionLabel("钓鱼 / 声音监控（由统一 Windows 辅助程序启停）", 20, -322)
createOptionCheck("WCBOptionsFishingEnabled", "启用鱼竿闲置超时信号 + 真实上钩音效识别", 20, -352,
    function() return db.fishingEnabled end,
    function(value)
        db.fishingEnabled = value
        fishResetIdle()
        print("|cff55ddffWoW Combat Bridge:|r 鱼漂等待状态检测" .. (value and "已启用。" or "已停用。"))
    end)
createOptionCheck("WCBOptionsFishingStatus", "Windows 钓鱼监控运行时，在状态条显示‘钓鱼监听’", 20, -384,
    function() return db.showFishingMonitorStatus end,
    function(value)
        db.showFishingMonitorStatus = value
        updateText()
    end)

createOptionLabel("首次等待时间（秒）", 40, -422)
createOptionLabel("鱼竿抛出并完成后等待识别（0.5–60）", 310, -422)
local fishingDelayEdit = CreateFrame("EditBox", "WCBOptionsFishingDelay", optionsPanel, "InputBoxTemplate")
fishingDelayEdit:SetSize(70, 22)
fishingDelayEdit:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", 220, -416)
fishingDelayEdit:SetAutoFocus(false)
fishingDelayEdit:SetMaxLetters(8)
fishingDelayEdit:SetText(string.format("%.1f", db.fishingDelay))
fishingDelayEdit:SetScript("OnEnterPressed", function(self)
    local value = tonumber(self:GetText())
    if value and value >= 0.5 and value <= 60 then
        db.fishingDelay = value
        fishResetIdle()
        self:ClearFocus()
        print("|cff55ddffWoW Combat Bridge:|r 钓鱼首次等待时间已设为 " .. string.format("%.1f", value) .. " 秒。")
        if refreshOptionsPanel then refreshOptionsPanel() end
    else
        self:SetText(string.format("%.1f", db.fishingDelay))
        self:ClearFocus()
        print("|cffff5555WoW Combat Bridge:|r 首次等待时间必须在 0.5 到 60 秒之间。")
    end
end)
fishingDelayEdit:SetScript("OnEditFocusLost", function(self)
    if self:GetText() == "" then self:SetText(string.format("%.1f", db.fishingDelay)) end
end)

createOptionLabel("专用提示信号重发间隔（秒，0.2–60）", 40, -458)
local fishingRepeatEdit = CreateFrame("EditBox", "WCBOptionsFishingRepeat", optionsPanel, "InputBoxTemplate")
fishingRepeatEdit:SetSize(70, 22)
fishingRepeatEdit:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", 440, -452)
fishingRepeatEdit:SetAutoFocus(false)
fishingRepeatEdit:SetMaxLetters(8)
fishingRepeatEdit:SetText(string.format("%.1f", db.fishingRepeatInterval))
fishingRepeatEdit:SetScript("OnEnterPressed", function(self)
    local value = tonumber(self:GetText())
    if value and value >= FISHING_MIN_REPEAT and value <= FISHING_MAX_REPEAT then
        db.fishingRepeatInterval = value
        fishResetIdle()
        self:ClearFocus()
        print("|cff55ddffWoW Combat Bridge:|r 钓鱼专用提示信号重发间隔已设为 " .. string.format("%.1f", value) .. " 秒。")
        if refreshOptionsPanel then refreshOptionsPanel() end
    else
        self:SetText(string.format("%.1f", db.fishingRepeatInterval))
        self:ClearFocus()
        print("|cffff5555WoW Combat Bridge:|r 信号重发间隔必须在 0.2 到 60 秒之间。")
    end
end)
fishingRepeatEdit:SetScript("OnEditFocusLost", function(self)
    if self:GetText() == "" then self:SetText(string.format("%.1f", db.fishingRepeatInterval)) end
end)

local optionsHint = optionsPanel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
optionsHint:SetPoint("TOPLEFT", optionsPanel, "TOPLEFT", 20, -500)
optionsHint:SetWidth(570)
optionsHint:SetWordWrap(true)
optionsHint:SetJustifyH("LEFT")
optionsHint:SetText("移动状态条或检测点：取消对应锁定选项后，使用鼠标左键拖动。检测点移动后需在 Windows 程序中重新校准像素位置。\n钓鱼监控：Windows 程序按 F9（默认，可自定义）启动/停止进程音频监听；鱼竿闲置达到首次等待时间后，插件重复播放专用三段提示信号，Windows 程序识别后发送 SPACE；同时保留 Forever Fishing 真实上钩音效包络匹配，两种检测并行。移动、施法、战斗、文字输入或拾取期间暂停。\n位置与钓鱼设置均保存在账号级共享变量 WoWCombatBridgeSharedDB，同一客户端账号下所有角色通用。")

refreshOptionsPanel = function()
    for _, refresh in ipairs(optionControls) do refresh() end
    autoHideEdit:SetText(tostring(autoHideSeconds))
    fishingDelayEdit:SetText(string.format("%.1f", db.fishingDelay))
    fishingRepeatEdit:SetText(string.format("%.1f", db.fishingRepeatInterval))
end
optionsPanel:SetScript("OnShow", function()
    if refreshOptionsPanel then refreshOptionsPanel() end
end)

local optionsCategory
if InterfaceOptions_AddCategory then
    InterfaceOptions_AddCategory(optionsPanel)
elseif Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
    optionsCategory = Settings.RegisterCanvasLayoutCategory(optionsPanel, optionsPanel.name)
    Settings.RegisterAddOnCategory(optionsCategory)
end
optionsPanel:Hide()

function WCB_OpenOptions()
    if InterfaceOptionsFrame_OpenToCategory then
        InterfaceOptionsFrame_OpenToCategory(optionsPanel)
        -- Some Classic clients require a second call to scroll to the category.
        InterfaceOptionsFrame_OpenToCategory(optionsPanel)
    elseif Settings and Settings.OpenToCategory and optionsCategory then
        Settings.OpenToCategory(optionsCategory:GetID())
    else
        print("|cffff5555WoW Combat Bridge:|r 当前客户端未提供插件设置面板 API；请使用 /wcb help 中的命令。")
    end
end

-- SLASH_WCB1 is the command alias. SlashCmdList is created and owned by Blizzard.
-- Do not reassign the global table here: assigning it from addon code taints the
-- global SlashCmdList reference used by Blizzard chat/macro parsing.
SLASH_WCB1 = "/wcb"
SlashCmdList.WCB = function(message)
    local cmd = (message or ""):lower():match("^%s*(.-)%s*$")
    if cmd == "help" then
        printHelp()
    elseif cmd == "hide" then
        db.shown = false
        autoHidden = false
        frame:Hide()
        if refreshOptionsPanel then refreshOptionsPanel() end
    elseif cmd == "show" then
        db.shown = true
        autoHidden = false
        autoHideElapsed = 0
        frame:Show()
        if db.sensorShown then
            refreshSensorInteraction()
            pixelSensor:Show()
        end
        if refreshOptionsPanel then refreshOptionsPanel() end
    elseif cmd == "autohide" then
        print("|cff55ddffWoW Combat Bridge:|r 自动隐藏=" .. tostring(autoHideSeconds) .. " 秒。使用 /wcb autohide 30 修改秒数，/wcb autohide off 关闭。")
    elseif cmd:match("^autohide%s+") then
        local value = cmd:match("^autohide%s+(%S+)$")
        if value == "off" or value == "0" then
            autoHideSeconds = 0
            db.autoHideSeconds = 0
            autoHideElapsed = 0
            if autoHidden and db.shown then
                autoHidden = false
                frame:Show()
            end
            if refreshOptionsPanel then refreshOptionsPanel() end
            print("|cff55ddffWoW Combat Bridge:|r 已关闭状态条自动隐藏。")
        else
            local seconds = tonumber(value)
            if seconds and seconds >= 1 and seconds <= 3600 and seconds == math.floor(seconds) then
                autoHideSeconds = seconds
                db.autoHideSeconds = seconds
                autoHideElapsed = 0
                if autoHidden and db.shown then
                    autoHidden = false
                    frame:Show()
                    if db.sensorShown then
                        refreshSensorInteraction()
                        pixelSensor:Show()
                    end
                end
                if refreshOptionsPanel then refreshOptionsPanel() end
                print("|cff55ddffWoW Combat Bridge:|r 状态条将在宏停止 " .. seconds .. " 秒后自动隐藏。")
            else
                print("|cffff5555WoW Combat Bridge:|r 请输入 1 到 3600 的整数秒，或输入 off。")
            end
        end
    elseif cmd == "reset" then
        local x, y = defaultPositionRatios()
        setPanelPositionRatios(x, y)
        print("|cff55ddffWoW Combat Bridge:|r 状态条已恢复默认位置（屏幕比例坐标）。")
    elseif cmd == "pos" or cmd == "position" then
        print(string.format("|cff55ddffWoW Combat Bridge 状态条位置：|r X=%.4f  Y=%.4f", tonumber(db.panelPosX) or 0, tonumber(db.panelPosY) or 0))
        print(string.format("复制到另一个客户端执行：/wcb pos %.4f %.4f", tonumber(db.panelPosX) or 0, tonumber(db.panelPosY) or 0))
    elseif cmd:match("^pos%s+") or cmd:match("^position%s+") then
        local x, y = cmd:match("^%S+%s+([%d%.]+)%s+([%d%.]+)$")
        x, y = tonumber(x), tonumber(y)
        if x and y and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
            setPanelPositionRatios(x, y)
            print("|cff55ddffWoW Combat Bridge:|r 已应用状态条屏幕比例坐标。")
        else
            print("|cffff5555WoW Combat Bridge:|r 坐标必须是 0.0000 到 1.0000 之间的两个数字，例如 /wcb pos 0.3000 0.7000")
        end
    elseif cmd == "sensor" then
        print(string.format("|cff55ddffWoW Combat Bridge 检测点位置：|r X=%.4f Y=%.4f；%s", tonumber(db.sensorPosX) or 0, tonumber(db.sensorPosY) or 0, db.sensorLocked and "已锁定" or "已解锁"))
        print("使用 /wcb sensor unlock 解锁后拖动检测点；移动后请重新校准 Windows 辅助程序的像素位置。")
    elseif cmd == "sensor show" then
        db.sensorShown = true
        refreshSensorInteraction()
        pixelSensor:Show()
        if refreshOptionsPanel then refreshOptionsPanel() end
        print("|cff55ddffWoW Combat Bridge:|r 检测点已显示。")
    elseif cmd == "sensor hide" then
        db.sensorShown = false
        pixelSensor:Hide()
        if refreshOptionsPanel then refreshOptionsPanel() end
        print("|cffffaa33WoW Combat Bridge:|r 检测点已隐藏；Windows 辅助程序将无法读取状态。")
    elseif cmd == "sensor lock" then
        db.sensorLocked = true
        refreshSensorInteraction()
        if refreshOptionsPanel then refreshOptionsPanel() end
        print("|cff55ddffWoW Combat Bridge:|r 检测点位置已锁定。")
    elseif cmd == "sensor unlock" then
        db.sensorLocked = false
        refreshSensorInteraction()
        if refreshOptionsPanel then refreshOptionsPanel() end
        print("|cff55ddffWoW Combat Bridge:|r 检测点位置已解锁；可以拖动检测点。")
    elseif cmd == "sensor reset" then
        local x, y = defaultSensorPositionRatios()
        setSensorPositionRatios(x, y)
        print("|cff55ddffWoW Combat Bridge:|r 检测点已恢复到状态条左侧的默认位置。")
    elseif cmd == "sensorpos" or cmd == "sensorposition" then
        print(string.format("|cff55ddffWoW Combat Bridge 检测点位置：|r X=%.4f Y=%.4f", tonumber(db.sensorPosX) or 0, tonumber(db.sensorPosY) or 0))
        print(string.format("复制到另一个客户端执行：/wcb sensorpos %.4f %.4f", tonumber(db.sensorPosX) or 0, tonumber(db.sensorPosY) or 0))
    elseif cmd:match("^sensorpos%s+") or cmd:match("^sensorposition%s+") then
        local x, y = cmd:match("^%S+%s+([%d%.]+)%s+([%d%.]+)$")
        x, y = tonumber(x), tonumber(y)
        if x and y and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
            setSensorPositionRatios(x, y)
            print("|cff55ddffWoW Combat Bridge:|r 已应用检测点屏幕比例坐标；请重新校准辅助程序像素位置。")
        else
            print("|cffff5555WoW Combat Bridge:|r 检测点坐标需为 0.0000 到 1.0000，例如 /wcb sensorpos 0.3000 0.7000")
        end
    elseif cmd == "lock" then
        db.panelLocked = true
        db.locked = true
        if refreshOptionsPanel then refreshOptionsPanel() end
        print("|cff55ddffWoW Combat Bridge:|r 状态条位置已锁定")
    elseif cmd == "unlock" then
        db.panelLocked = false
        db.locked = false
        if refreshOptionsPanel then refreshOptionsPanel() end
        print("|cff55ddffWoW Combat Bridge:|r 状态条位置已解锁")
    elseif cmd == "config" or cmd == "options" then
        if WCB_OpenOptions then WCB_OpenOptions() else print("|cffff5555WoW Combat Bridge:|r 设置面板尚未初始化。") end
    elseif cmd == "target" then
        local hostile, exists, canAttack, isEnemy, dead, reaction = getHostileTargetInfo()
        print("|cff55ddffWoW Combat Bridge 目标诊断：|r")
        print("目标存在=" .. tostring(exists) .. "；可攻击=" .. tostring(canAttack) .. "；敌对关系=" .. tostring(isEnemy) .. "；阵营反应=" .. tostring(reaction) .. "；死亡=" .. tostring(dead))
        print("敌对目标判定=" .. tostring(hostile) .. "；当前模式=" .. tostring(combatMode) .. "；检测点应为=" .. (combatMode == "hostile" and "紫红色" or combatMode == "combat" and "绿色" or combatMode == "chat" and "蓝色" or "红色/黄色"))
        print("期望：存在=true、死亡=false，且可攻击=true 或敌对关系=true 时，检测点应为绿色。")
    elseif cmd == "status" then
        local gcdText = gcdActive and "GCD暂停发送" or (combatMode == "combat" and "GCD未触发" or "GCD不适用")
        local targetText = hasAttackableHostileTarget() and "可攻击敌对目标" or "无可攻击敌对目标"
        print("|cff55ddffWoW Combat Bridge:|r " .. combatLabel .. " · " .. targetText .. " · " .. macroLabel .. " · " .. gcdText .. " · 自动隐藏=" .. tostring(autoHideSeconds) .. "秒")
    elseif cmd == "fishing on" then
        db.fishingEnabled = true
        fishResetIdle()
        print("|cff55ddffWoW Combat Bridge:|r 鱼漂等待状态检测已启用。")
    elseif cmd == "fishing off" then
        db.fishingEnabled = false
        fishResetIdle()
        print("|cff55ddffWoW Combat Bridge:|r 鱼漂等待状态检测已停用。")
    elseif cmd == "fishing status" then
        local poleSlot = fishGetEquippedPoleSlot()
        local poleText = poleSlot == 16 and "已识别（主手）" or (poleSlot == 17 and "已识别（副手）" or "未识别/未装备")
        print("|cff55ddffWoW Combat Bridge 钓鱼：|r 鱼竿=" .. poleText
            .. "；等待状态检测=" .. (db.fishingEnabled and "启用" or "停用")
            .. "；监控状态=" .. (fishingMonitorActive and "运行中" or "未运行")
            .. "；鱼竿抛出后等待=" .. string.format("%.1f", db.fishingDelay) .. "秒")
    elseif cmd == "gcd" then
        updateGCDState()
        local stateText = gcdActive and "正在GCD（黄点，辅助程序暂停发送）" or "当前未处于GCD"
        local apiText = gcdDetectionAvailable and "施法事件检测可用" or "检测接口暂不可用"
        print("|cff55ddffWoW Combat Bridge GCD：|r " .. stateText .. "；" .. apiText .. "；来源=" .. tostring(gcdLastSource) .. "；探测技能=" .. tostring(gcdProbeSpellID or "尚未学习"))
    elseif cmd == "macro on" or cmd == "testcolor on" then
        WCB_SetMacroState(true)
        print("|cff55ddffWoW Combat Bridge:|r 测试颜色已切换为绿色（宏运行中）。")
    elseif cmd == "macro off" or cmd == "testcolor off" then
        WCB_SetMacroState(false)
        print("|cff55ddffWoW Combat Bridge:|r 测试颜色已切换为红色（宏已停止）。")
    elseif cmd == "bindings" then
        local runAction = GetBindingAction and GetBindingAction("ALT-CTRL-SHIFT-F11") or "API不可用"
        local stopAction = GetBindingAction and GetBindingAction("ALT-CTRL-SHIFT-F10") or "API不可用"
        local oldStopAction = GetBindingAction and GetBindingAction("ALT-CTRL-SHIFT-F12") or "API不可用"
        local forwardNoticeAction = GetBindingAction and GetBindingAction("ALT-CTRL-SHIFT-F8") or "API不可用"
        print("|cff55ddffWoW Combat Bridge 绑定诊断：|r")
        print("启动 Ctrl+Alt+Shift+F11 = " .. tostring(runAction))
        print("停止 Ctrl+Alt+Shift+F10 = " .. tostring(stopAction))
        print("旧停止键 Ctrl+Alt+Shift+F12 = " .. tostring(oldStopAction))
        print("自动前进提示 Ctrl+Alt+Shift+F8 = " .. tostring(forwardNoticeAction))
        print("自动前进提示按钮存在 = " .. tostring(_G.WCBForwardNoticeButton ~= nil))
        print("运行按钮存在 = " .. tostring(_G.WCBMacroRunningButton ~= nil))
        print("停止按钮存在 = " .. tostring(_G.WCBMacroStoppedButton ~= nil))
        print("预期动作：CLICK WCBMacroRunningButton:LeftButton / CLICK WCBMacroStoppedButton:LeftButton")
    elseif cmd == "button on" then
        macroRunningButton:Click()
        print("|cff55ddffWoW Combat Bridge:|r 已执行运行按钮点击测试。")
    elseif cmd == "button off" then
        macroStoppedButton:Click()
        print("|cff55ddffWoW Combat Bridge:|r 已执行停止按钮点击测试。")
    elseif cmd == "chat" then
        print("|cff55ddffWoW Combat Bridge:|r 聊天输入焦点 = " .. tostring(isChatInputFocused()))
    else
        if cmd ~= "" then
            print("|cffff5555WoW Combat Bridge：未知命令。|r 输入 /wcb help 查看全部命令。")
        else
            printHelp()
        end
    end
end
end) -- addonLoadFrame: initialize only after account SavedVariables are loaded

-- 2.6.22: the helper notifies WCBForwardNoticeButton after successfully sending
-- the configured Toggle Autorun key; the addon then shows a brief in-game notice.
