-- Forever Fishing
-- Copyright © 2026 Hamish336. All Rights Reserved.
-- Applies to original Forever Fishing code and assets only.
-- Blizzard-owned assets and trademarks remain property of Blizzard Entertainment.
-- Unauthorized redistribution or modification is prohibited.
local FF = _G.ForeverFishing

local pin = {}
if MapCanvasPinMixin and CreateFromMixins then pin = CreateFromMixins(MapCanvasPinMixin) end
ForeverFishingGuideMapPinMixin = pin

function pin:OnAcquired(target)
    self.target = target
    -- A single selected Journal location must remain readable on detailed maps
    -- as well as continents, including when this pin is reused from the pool.
    if self.UseFrameLevelType then self:UseFrameLevelType("PIN_FRAME_LEVEL_TOPMOST") end
    if self.SetScalingLimits then self:SetScalingLimits(1, 1, 1) end
    if self.SetAlphaLimits then self:SetAlphaLimits(nil, nil, nil) end
    if self.SetAlpha then self:SetAlpha(1) end
    if self.SetPosition then
        self:SetPosition(target.x, target.y)
    else
        MapCanvasPinMixin.SetPosition(self, target.x, target.y)
    end
end

function pin:OnReleased()
    self.target = nil
    if MapCanvasPinMixin and MapCanvasPinMixin.OnReleased then MapCanvasPinMixin.OnReleased(self) end
end

function pin:OnMouseEnter()
    if not self.target then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(FF:GetGuideMapLabel(self.target), 1, 0.82, 0.45)
    GameTooltip:AddLine(FF:FormatCoordinateDisplay((self.target.zoneX or self.target.x) * 100,
        (self.target.zoneY or self.target.y) * 100), 0.8, 0.8, 0.8)
    GameTooltip:Show()
end

function pin:OnMouseLeave()
    GameTooltip:Hide()
end

local function ParentMapID(mapID)
    if not (C_Map and C_Map.GetMapInfo) then return nil end
    local info = C_Map.GetMapInfo(mapID)
    return info and info.parentMapID and info.parentMapID > 0 and info.parentMapID or nil
end

local function Finite(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function OnMap(x, y)
    return Finite(x) and Finite(y) and x >= 0 and x <= 1 and y >= 0 and y <= 1
end

local function MapRect(mapID, topMapID)
    if not (C_Map and C_Map.GetMapRectOnMap) then return nil end
    local ok, minX, maxX, minY, maxY = pcall(C_Map.GetMapRectOnMap, mapID, topMapID)
    if not ok or not Finite(minX) or not Finite(maxX) or not Finite(minY) or not Finite(maxY)
        or maxX <= minX or maxY <= minY then return nil end
    return minX, maxX, minY, maxY
end

local function RectPosition(mapID, topMapID, x, y)
    local minX, maxX, minY, maxY = MapRect(mapID, topMapID)
    if not minX then return nil end
    return minX + (maxX - minX) * x, minY + (maxY - minY) * y
end

local function ProjectPoint(target, mapID)
    if target.mapID == mapID then return target end
    local x, y = RectPosition(target.mapID, mapID, target.x, target.y)
    if not OnMap(x, y) then x, y = nil, nil end
    if not x and C_Map and C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos then
        local position = CreateVector2D and CreateVector2D(target.x, target.y) or {x=target.x,y=target.y}
        local worldOK, continentID, worldPosition = pcall(C_Map.GetWorldPosFromMapPos,
            target.mapID, position)
        if worldOK and continentID and worldPosition then
            local mapOK, projectedMapID, position = pcall(C_Map.GetMapPosFromWorldPos,
                continentID, worldPosition, mapID)
            if mapOK and projectedMapID == mapID and position then
                if position.GetXY then x, y = position:GetXY() else x, y = position.x, position.y end
                if not OnMap(x, y) then x, y = nil, nil end
            end
        end
    end
    -- Some city/overlapping maps lack a world-position override. Invert their
    -- verified rectangle on the source map, rather than treating zone coords
    -- as city coords or showing a fabricated point when projection is absent.
    if not x then
        local minX, maxX, minY, maxY = MapRect(mapID, target.mapID)
        if minX then
            x, y = (target.x-minX)/(maxX-minX), (target.y-minY)/(maxY-minY)
            if not OnMap(x, y) then x, y = nil, nil end
        end
    end
    if not x then
        local child, seen = target.mapID, {}
        x, y = target.x, target.y
        while child and child ~= mapID and not seen[child] do
            seen[child] = true
            local parent = ParentMapID(child)
            if not parent then return nil end
            x, y = RectPosition(child, parent, x, y)
            if not x then return nil end
            child = parent
        end
        if child ~= mapID then return nil end
    end
    if not OnMap(x, y) then return nil end
    return { label = target.label, mapID = target.mapID, x = x, y = y,
        zoneX = target.x, zoneY = target.y }
end

local function UseNativeMapControls()
    local query = InputUtil and InputUtil.IsGamepadUIEnabled
    if type(query) ~= "function" then return false end
    local ok, enabled = pcall(query)
    return not ok or (issecretvalue and issecretvalue(enabled)) or enabled ~= false
end

local function ReadPreviewArt(mapID)
    if not (C_Map and C_Map.GetMapArtLayers and C_Map.GetMapArtLayerTextures) then return end
    local ok, layers = pcall(C_Map.GetMapArtLayers, mapID)
    local layer = ok and type(layers) == "table" and layers[1]
    if not (type(layer) == "table" and Finite(layer.layerWidth) and layer.layerWidth > 0
        and Finite(layer.layerHeight) and layer.layerHeight > 0
        and Finite(layer.tileWidth) and layer.tileWidth > 0
        and Finite(layer.tileHeight) and layer.tileHeight > 0) then return end
    local columns = math.ceil(layer.layerWidth / layer.tileWidth)
    local count = columns * math.ceil(layer.layerHeight / layer.tileHeight)
    if count > 64 then return end
    local read, files = pcall(C_Map.GetMapArtLayerTextures, mapID, 1)
    if not read or type(files) ~= "table" then return end
    for index = 1, count do
        if not Finite(files[index]) or files[index] <= 0 then return end
    end
    return layer, files, columns, count
end

local function CreateMapPreview(self, root)
    local panel = CreateFrame("Frame", "ForeverFishingGuideMapPreview", root, "BackdropTemplate")
    panel:Hide()
    panel:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
        edgeSize = 16, insets = { left=4, right=4, top=4, bottom=4 },
    })
    panel:SetBackdropColor(0.095, 0.057, 0.028, 0.98)
    local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -3, -3)
    close:SetScript("OnClick", function() panel:Hide() end)
    panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    panel.title:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, -13)
    panel.title:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -35, -13)
    panel.title:SetJustifyH("LEFT")
    panel.title:SetWordWrap(false)
    panel.subtitle = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    panel.subtitle:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, -40)
    panel.subtitle:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -14, -40)
    panel.subtitle:SetJustifyH("LEFT")
    panel.subtitle:SetWordWrap(false)
    local art = CreateFrame("Frame", nil, panel)
    art:SetPoint("TOP", panel, "TOP", 0, -66)
    art:EnableMouse(false)
    panel.art, panel.tiles = art, {}
    panel.marker = art:CreateTexture(nil, "OVERLAY")
    panel.marker:SetSize(24, 24)
    panel.marker:SetTexture("Interface\\AddOns\\ForeverFishing\\Media\\Round")
    panel.unavailable = art:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    panel.unavailable:SetPoint("CENTER")
    panel.unavailable:SetText(self:LocalizedText("journal.link.map-art-unavailable"))
    panel:SetScript("OnHide", function() self:RefreshFishingLayer() end)
    if UISpecialFrames then UISpecialFrames[#UISpecialFrames + 1] = panel:GetName() end
    return panel
end

function FF:CloseJournalMapPreview()
    if self.journalMapPreview then self.journalMapPreview:Hide() end
end

local function ShowMapPreview(self, target)
    if self.dataResetPendingReload or (InCombatLockdown and InCombatLockdown()) then return end
    local root = self:EnsureFishingVisibilityRoot()
    local panel = self.journalMapPreview or CreateMapPreview(self, root)
    self.journalMapPreview = panel
    local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(target.mapID)
    local mapName = info and info.name
    local label = target.label and self:GetGuideMapLabel(target) or mapName
    panel.title:SetText(label or self:LocalizedText("journal.link.verified-map"))
    local coordinates = self:FormatCoordinateDisplay(target.x * 100, target.y * 100)
    panel.subtitle:SetText(mapName and mapName ~= label and (mapName .. "  •  " .. coordinates) or coordinates)

    local layer, files, columns, count = ReadPreviewArt(target.mapID)
    local width = math.max(1, math.min(660, root:GetWidth() - 48))
    local height = math.max(1, math.min(440, root:GetHeight() - 100))
    if layer then
        local scale = math.min(width / layer.layerWidth, height / layer.layerHeight)
        width, height = layer.layerWidth * scale, layer.layerHeight * scale
        for index = 1, count do
            local tile = panel.tiles[index]
            if not tile then
                tile = panel.art:CreateTexture(nil, "ARTWORK")
                panel.tiles[index] = tile
            end
            local x = ((index - 1) % columns) * layer.tileWidth
            local y = math.floor((index - 1) / columns) * layer.tileHeight
            local tileWidth = math.min(layer.tileWidth, layer.layerWidth - x)
            local tileHeight = math.min(layer.tileHeight, layer.layerHeight - y)
            tile:SetTexture(files[index])
            tile:SetTexCoord(0, tileWidth / layer.tileWidth, 0, tileHeight / layer.tileHeight)
            tile:SetSize(tileWidth * scale, tileHeight * scale)
            tile:ClearAllPoints()
            tile:SetPoint("TOPLEFT", panel.art, "TOPLEFT", x * scale, -y * scale)
            tile:Show()
        end
        panel.marker:ClearAllPoints()
        panel.marker:SetPoint("CENTER", panel.art, "TOPLEFT", width * target.x, -height * target.y)
    else
        width, height = math.min(width, 460), math.min(height, 68)
    end
    for index = (count or 0) + 1, #panel.tiles do
        panel.tiles[index]:Hide()
        panel.tiles[index]:SetTexture(nil)
    end
    panel.art:SetSize(width, height)
    panel:SetSize(width + 24, height + 78)
    panel.marker:SetShown(layer ~= nil)
    panel.unavailable:SetShown(layer == nil)
    if not panel.floatingLayoutKey then
        -- The preview owns both the drag events and movement over its display.
        self:PrepareFloatingWindow(panel, "journalMapPreview", panel, true)
    end
    self:ShowFloatingWindow(panel)
end

local map = { registered = false }
function map:Register()
    if self.registered then return true end
    if not (WorldMapFrame and WorldMapFrame.AddDataProvider
        and MapCanvasDataProviderMixin and MapCanvasPinMixin and CreateFromMixins) then return false end
    if not pin.SetPosition then
        for key, value in pairs(MapCanvasPinMixin) do
            if pin[key] == nil then pin[key] = value end
        end
    end
    local provider = CreateFromMixins(MapCanvasDataProviderMixin)
    function provider:RefreshAllData()
        local canvas = self:GetMap()
        if not canvas then return end
        if UseNativeMapControls() then
            map.target = nil
            if map.pin then map.pin:Hide() end
            return
        end
        canvas:RemoveAllPinsByTemplate("ForeverFishingGuideMapPinTemplate")
        map.pin = nil
        if map.target then
            local mapID = canvas:GetMapID()
            local projected = ProjectPoint(map.target, mapID)
            if projected then map.pin = canvas:AcquirePin("ForeverFishingGuideMapPinTemplate", projected) end
        end
    end
    function provider:OnMapChanged()
        self:RefreshAllData()
    end
    self.provider = provider
    WorldMapFrame:AddDataProvider(provider)
    if WorldMapFrame.HookScript then
        WorldMapFrame:HookScript("OnHide", function()
            map.target = nil
            provider:RefreshAllData()
            if FF.ScheduleFishingTemporaryPanelSync then FF:ScheduleFishingTemporaryPanelSync() end
        end)
    end
    self.registered = true
    return true
end

function FF:OpenGuideMapPoint(target)
    if not (target and Finite(target.mapID) and target.mapID > 0 and OnMap(target.x, target.y)) then return end
    if UseNativeMapControls() then
        -- Picking a destination must leave Blizzard's map and focus untouched.
        map.target = nil
        if map.pin then map.pin:Hide() end
        ShowMapPreview(self, target)
        return
    end
    self:CloseJournalMapPreview()
    if self.RevealFishingUIForTemporaryPanel then self:RevealFishingUIForTemporaryPanel() end
    local mapID = target.mapID
    local visible = WorldMapFrame and WorldMapFrame.IsShown and WorldMapFrame:IsShown()
    if not visible then
        if OpenWorldMap then
            pcall(OpenWorldMap, mapID)
        elseif ToggleWorldMap then
            pcall(ToggleWorldMap)
        end
    end
    if WorldMapFrame then
        if WorldMapFrame.IsShown and not WorldMapFrame:IsShown() and ShowUIPanel then
            pcall(ShowUIPanel, WorldMapFrame)
        end
        -- Opening can hide/rebuild map panels. Commit after those transitions
        -- so their OnHide cleanup cannot discard the newly selected location.
        map.target = target
        if WorldMapFrame.SetMapID then pcall(WorldMapFrame.SetMapID, WorldMapFrame, mapID) end
        if WorldMapFrame.ResetZoom then WorldMapFrame:ResetZoom() end
    end
    -- Keep the journal underneath the map so it is ready when the map closes.
    if self.InstallBlizzardPanelHooks then self:InstallBlizzardPanelHooks()
    elseif self.RefreshFishingLayer then self:RefreshFishingLayer() end
    if map:Register() then map.provider:RefreshAllData() end
    if self.ScheduleFishingTemporaryPanelSync then self:ScheduleFishingTemporaryPanelSync() end
end
