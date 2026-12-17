-- Forever Fishing
-- Copyright © 2026 Hamish336. All Rights Reserved.
-- Applies to original Forever Fishing code and assets only.
-- Blizzard-owned assets and trademarks remain property of Blizzard Entertainment.
-- Unauthorized redistribution or modification is prohibited.
local FF=_G.ForeverFishing
local MEDIA="Interface\\AddOns\\ForeverFishing\\Media\\"
local FISHING_WELL_FED=1249521
local COIN_FISHING_BUFF=1321323 -- The throw (1321320) applies a separate player aura.
local FOOD_BUFF_SECONDS=10
local FOOD_WAIT=13
-- The item use spell starts a different restoration aura and applies the
-- shared fishing Well Fed aura after ten seconds. Use the IDs, never names.
local FOOD_EFFECTS={
    [1249502]={bonus=3,eating=433},
    [1249505]={bonus=5,eating=434},
    [1249508]={bonus=8,eating=435},
    [1249511]={bonus=12,eating=1127},
    [1249514]={bonus=18,eating=1129},
    [1249517]={bonus=25,eating=1131},
}
local FOOD_ITEMS={
    [6316]={spell=1249502,level=5}, [5476]={spell=1249505,level=5},
    [4593]={spell=1249508,level=15}, [4594]={spell=1249511,level=25},
    [13930]={spell=1249514,level=35}, [8957]={spell=1249514,level=45},
}
local FOOD_CONTROLS={
    {foodControl="auto"},
    {foodControl="priority"},
}
FF.utilityCatalogue={
    {id=286732,name="Shiny Silver Coin"},
    {id=19979,name="Hook of the Master Angler"},
    {id=276274,name="Surfer Shoes"},
}
local function Readable(value,kind)
    return not (issecretvalue and issecretvalue(value)) and type(value)==kind
end
local function Finite(value)
    return Readable(value,"number") and value>-math.huge and value<math.huge
end
local function Count(id)
    local query=C_Item and C_Item.GetItemCount or GetItemCount
    local ok,count
    if query then ok,count=pcall(query,id,false) end
    if ok and Finite(count) and count>=0 and count%1==0 then return count end
    return 0
end
local function Name(id,fallback)
    local query=C_Item and C_Item.GetItemInfo or GetItemInfo
    if query then local ok,name=pcall(query,id); if ok and Readable(name,"string") and name~="" then return name end end
    return fallback or ("Item "..id)
end
local function ItemSpell(id)
    local query=C_Item and C_Item.GetItemSpell or GetItemSpell
    if query then
        local ok,name,spellID=pcall(query,id)
        if ok and Readable(name,"string") and name~="" then
            return name,Finite(spellID) and spellID>0 and spellID or nil
        end
    end
end
local function ReadAura(spellID)
    local query=C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
    if not query then return end
    local ok,aura=pcall(query,spellID)
    if not ok or (issecretvalue and issecretvalue(aura)) then return end
    if aura==nil then return false end
    if Readable(aura,"table") and Readable(aura.spellId,"number") and aura.spellId==spellID
        and Readable(aura.isHelpful,"boolean") and aura.isHelpful then
        local ends,duration=aura.expirationTime,aura.duration
        if not Finite(ends) or ends==0 then return true end
        if ends<=GetTime() then return false end
        if Finite(duration) and duration>0 then return true,ends-duration,duration end
        return true
    end
end

local function ReadCooldown(id)
    local query=C_Item and C_Item.GetItemCooldown or GetItemCooldown
    if not (id and query) then return end
    local ok,start,duration,enabled=pcall(query,id)
    if ok and Readable(start,"table") then duration,enabled,start=start.duration,start.isEnabled,start.startTime end
    if ok and Finite(start) and start>=0 and Finite(duration) and duration>=0
        and not (issecretvalue and issecretvalue(enabled)) and enabled~=false and enabled~=0 then
        return start>0 and duration>0 and start+duration>GetTime(),start,duration
    end
end

function FF:GetFishingFoodRecord(id)
    local known=FOOD_ITEMS[id] or self.discoveredFishingFood and self.discoveredFishingFood[id]
    if known then return known end
    if id and self.db and (id==self.db.utilityFoodItem or id==self.db.utilitySelectedItem) then
        return self:ReadAdditionalFishingFood(id)
    end
end

function FF:IsFishingCampItem(id)
    for _,entry in ipairs(self.masterChefCamps or {}) do if entry.id==id then return true end end
    return false
end

-- The bag scanner supplies only new Food & Drink candidates. The static
-- identities cover known cooked outputs even before native metadata arrives.
function FF:ReadAdditionalFishingFood(id)
    if FOOD_ITEMS[id] then return end
    local _,spell=ItemSpell(id)
    if FOOD_EFFECTS[spell] then return {spell=spell} end
end

function FF:CanAddFishingBuffConsumable(id)
    return ItemSpell(id)~=nil and not self:IsFishingUtilityExcluded(id)
end

local function FindFishingFood(self,worst,pinned,coolingOnly)
    local query=C_Item and C_Item.IsUsableItem or IsUsableItem
    local level=UnitLevel and UnitLevel("player")
    local chosen,bonus
    local function Consider(id,food)
        if self.db.utilityHidden and self.db.utilityHidden[id] or Count(id)==0 then return end
        if food.level and Finite(level) and level<food.level then return end
        if query then
            local ok,usable=pcall(query,id)
            if ok and Readable(usable,"boolean") and not usable then return end
        end
        local strength=FOOD_EFFECTS[food.spell].bonus
        if not chosen or strength==bonus and id<chosen or (worst and strength<bonus) or (not worst and strength>bonus) then
            local _,spell=ItemSpell(id)
            if spell==food.spell then
                local cooling=ReadCooldown(id)
                if cooling==(coolingOnly==true) then chosen,bonus=id,strength end
            end
        end
    end
    if pinned then
        local food=self:GetFishingFoodRecord(pinned)
        if food then Consider(pinned,food) end
    else
        for id,food in pairs(FOOD_ITEMS) do Consider(id,food) end
        for id,food in pairs(self.discoveredFishingFood or {}) do Consider(id,food) end
    end
    return chosen
end

local function PreferredFishingFood(self,coolingOnly)
    return FindFishingFood(self,self.db.utilityFoodWorst==true,self.db.utilityFoodItem,coolingOnly)
end

local function UsesFishingFoodPriority(self)
    local db=self.db
    local selected=db.utilitySelectedItem
    return db.utilityUseFoodPriority==true or db.utilityAutoEat==true
        and (not selected or not db.utilityFoodItem and self:GetFishingFoodRecord(selected)~=nil)
end

function FF:ClearFishingFoodAttempt()
    if not self.fishingFoodAttempt then return end
    self.fishingFoodAttempt=nil
    if self.fishingFoodWatch then
        self.fishingFoodWatch:UnregisterAllEvents()
        self.fishingFoodWatch:SetScript("OnEvent",nil)
    end
end

local function RememberFoodBuff(self,meal,start)
    self.fishingFoodBuff={db=meal.db,item=meal.item,start=start}
end

function FF:GetFishingFoodPending()
    local attempt=self.fishingFoodAttempt
    if not attempt then return end
    local age=GetTime()-attempt.started
    if attempt.db~=self.db or attempt.bar~=self.bar or not self:IsFishingSessionOpen()
        or InCombatLockdown and InCombatLockdown() or age>=FOOD_WAIT then
        self:ClearFishingFoodAttempt()
        return
    end
    local fed,start=ReadAura(FISHING_WELL_FED)
    if fed then
        RememberFoodBuff(self,attempt,start)
        self:ClearFishingFoodAttempt()
        return
    end
    local eating=ReadAura(attempt.eating)
    if eating then attempt.sawEating=true end
    if eating==false and (not attempt.sawEating and age>=2 or attempt.sawEating and age<FOOD_BUFF_SECONDS-.5) then
        self:ClearFishingFoodAttempt()
        return
    end
    return attempt
end

function FF:GetFishingFoodAction()
    if self:GetFishingFoodPending() then return "wait" end
    if self.db.utilityAutoEat~=true or self.active or not self:IsFishingSessionOpen()
        or InCombatLockdown and InCombatLockdown() or ReadAura(FISHING_WELL_FED)~=false then return end
    for _,effect in pairs(FOOD_EFFECTS) do
        if ReadAura(effect.eating)==true then return "wait" end
    end
    local id=PreferredFishingFood(self)
    if id then return "food",id end
end

function FF:BeginFishingFoodAttempt(id)
    local food=self:GetFishingFoodRecord(id)
    if not food then return end
    local attempt={db=self.db,bar=self.bar,item=id,started=GetTime(),spell=food.spell,eating=FOOD_EFFECTS[food.spell].eating}
    self.fishingFoodAttempt=attempt
    local function RefreshIfFinished()
        if self.fishingFoodAttempt==attempt and not self:GetFishingFoodPending() then self:RefreshUI() end
    end
    local watch=self.fishingFoodWatch or CreateFrame("Frame")
    self.fishingFoodWatch=watch
    watch:SetScript("OnEvent",function(_,event,unit,_,spell)
        if self.fishingFoodAttempt~=attempt then return end
        if event=="PLAYER_REGEN_DISABLED" or event=="PLAYER_LEAVING_WORLD" then
            self:ClearFishingFoodAttempt()
        elseif event=="PLAYER_STARTED_MOVING" then
            self:ClearFishingFoodAttempt()
            self:RefreshUI()
        elseif Readable(unit,"string") and unit=="player" then
            if event~="UNIT_AURA" and Readable(spell,"number") and spell==attempt.spell
                and ReadAura(attempt.eating)~=true then
                self:ClearFishingFoodAttempt()
                self:RefreshUI()
            else RefreshIfFinished() end
        end
    end)
    if watch.RegisterUnitEvent then watch:RegisterUnitEvent("UNIT_AURA","player")
    else watch:RegisterEvent("UNIT_AURA") end
    for _,event in ipairs({"UNIT_SPELLCAST_FAILED","UNIT_SPELLCAST_FAILED_QUIET","UNIT_SPELLCAST_INTERRUPTED","PLAYER_STARTED_MOVING",
        "PLAYER_REGEN_DISABLED","PLAYER_LEAVING_WORLD"}) do watch:RegisterEvent(event) end
    if C_Timer and C_Timer.After then
        C_Timer.After(2,RefreshIfFinished)
        C_Timer.After(FOOD_WAIT,RefreshIfFinished)
    end
    return true
end
function FF:IsFishingUtilityExcluded(id)
    if self:IsFishingCampItem(id) then return true end
    if self:GetFishingFoodRecord(id) then return false end
    for _,entry in ipairs(self.masterChefMeals or {}) do if entry.id==id then return true end end
    for _,entry in ipairs(self.availableLures or {}) do if entry.id==id then return true end end
    if self.IsKnownFishingLure and self:IsKnownFishingLure(id) then return true end
    local query=C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
    if query then
        local ok,_,_,_,_,_,class,subclass=pcall(query,id)
        if ok and class==2 and subclass==20 then return true end
    end
    return false
end
function FF:AddFishingUtility(id)
    id=tonumber(id)
    if not id or id%1~=0 or id<1 or id>10000000 or not self.db or InCombatLockdown and InCombatLockdown() then return false end
    if self:IsFishingUtilityExcluded(id) then self:Print(FF:LocalizedText("utility.excluded")); return false end
    if not ItemSpell(id) then
        if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
        self:Print(FF:LocalizedText("utility.unready"))
        return false
    end
    if type(self.db.utilityItems)~="table" then self.db.utilityItems={} end
    self.db.utilityItems[id]=true
    if self.db.utilityHidden then self.db.utilityHidden[id]=nil end
    if self.utilityPicker then self.utilityPicker.flyoutEntries=nil; self.utilityPicker.flyoutGeometryLocked=nil end
    self:RefreshUtilityPicker()
    return true
end
function FF:SetFishingUtilitiesShown(shown)
    self.db.showUtilityButton=shown==true
    if not shown and self.utilityPicker and not (InCombatLockdown and InCombatLockdown()) then self.utilityPicker:Hide() end
    self:ApplyIconBarSpacing()
    if self.settingsPanel and self.settingsPanel.RefreshFlyoutControls then self.settingsPanel:RefreshFlyoutControls() end
end
function FF:GetFishingUtilityEntries()
    local entries,foods,seen={},{},{}
    local hidden=self.db.utilityHidden or {}
    local function ReadEntry(id,fallback)
        if not seen[id] and not hidden[id] and not self:IsFishingUtilityExcluded(id) then
            seen[id]=true
            local count=Count(id)
            if count>0 then
                return {id=id,name=Name(id,fallback),count=count}
            end
        end
    end
    local function AddFood(id,food)
        local entry=ReadEntry(id)
        if entry then
            entry.foodBonus=FOOD_EFFECTS[food.spell].bonus
            foods[#foods+1]=entry
        end
    end
    for id,food in pairs(FOOD_ITEMS) do AddFood(id,food) end
    for id,food in pairs(self.discoveredFishingFood or {}) do AddFood(id,food) end
    table.sort(foods,function(a,b)
        if a.foodBonus==b.foodBonus then return a.id<b.id end
        return a.foodBonus>b.foodBonus
    end)
    for _,entry in ipairs(self.utilityCatalogue) do
        local item=ReadEntry(entry.id,entry.name)
        if item then entries[#entries+1]=item end
    end
    local custom={}
    for id in pairs(self.discoveredFishingBuffItems or {}) do
        local entry=ReadEntry(id)
        if entry then
            entry.sortName=self:FoldSearchText(entry.name)
            custom[#custom+1]=entry
        end
    end
    for id,enabled in pairs(self.db.utilityItems or {}) do
        if enabled and type(id)=="number" then
            local entry=ReadEntry(id)
            if entry then
                entry.sortName=self:FoldSearchText(entry.name)
                custom[#custom+1]=entry
            end
        end
    end
    table.sort(custom,function(a,b)
        if a.sortName==b.sortName then return a.id<b.id end
        return a.sortName<b.sortName
    end)
    for _,entry in ipairs(custom) do entries[#entries+1]=entry end
    for index,entry in ipairs(entries) do
        if entry.id==self.db.utilitySelectedItem then
            table.insert(entries,1,table.remove(entries,index))
            break
        end
    end
    local rows={}
    for _,control in ipairs(FOOD_CONTROLS) do rows[#rows+1]=control end
    for _,entry in ipairs(foods) do rows[#rows+1]=entry end
    for _,entry in ipairs(entries) do rows[#rows+1]=entry end
    rows[#rows+1]={add=true}
    return rows
end
local function RefreshCooldown(button,id)
    local active,start,duration=ReadCooldown(id)
    if button.utilityPickerTile then
        if active then
            if start~=button.utilityCooldownStart or duration~=button.utilityCooldownDuration then
                button.cooldown:SetCooldown(start,duration)
            end
            button.cooldown:Show()
        else
            button.cooldown:Hide()
        end
    end
    button.utilityCooldownStart,button.utilityCooldownDuration=active and start or false,active and duration or false
    local status=active~=nil and (active and "utility.cooldown-active" or "utility.cooldown-clear") or nil
    local changed=status~=button.utilityCooldown
    button.utilityCooldown,button.utilityCooldownItem=status,id
    return changed
end

local function FoodIcon()
    local query=C_Spell and C_Spell.GetSpellTexture or GetSpellTexture
    local ok,texture
    if query then ok,texture=pcall(query,FISHING_WELL_FED) end
    if ok and (Readable(texture,"number") or Readable(texture,"string")) then return texture end
    return 136000 -- Blizzard's Well Fed icon
end

local function Icon(self,id)
    local query=C_Item and C_Item.GetItemIconByID or GetItemIcon
    if id and query then
        local ok,texture=pcall(query,id)
        if ok and (Finite(texture) and texture>0 or Readable(texture,"string") and texture~="") then return texture end
    end
    return id and self:GetFishingFoodRecord(id) and FoodIcon() or self.utilitiesIcon
end

local function ReadToolbarMeal(button,now)
    local meal=FF.fishingFoodAttempt or button.utilityMealPress
    if meal and meal.db==FF.db and meal.bar==FF.bar and now<meal.started+FOOD_WAIT
        and FF:IsFishingSessionOpen() and not (InCombatLockdown and InCombatLockdown()) then
        return meal
    end
end

local function RefreshBuff(button)
    local spellID=button.utilitySpellID
    local active,start,duration
    button.utilityFoodStart,button.utilityFoodDuration=false,false
    button.utilityWellFed=false
    if not (InCombatLockdown and InCombatLockdown()) then
        if spellID then active,start,duration=ReadAura(spellID) end
        if not button.utilityPickerTile then
            local meal=ReadToolbarMeal(button,GetTime())
            local showFood=button.utilityFood or not button.utilityItem or meal
            if showFood or FF.fishingFoodBuff then
                local fed,foodStart,foodDuration=active,start,duration
                if not button.utilityFood then fed,foodStart,foodDuration=ReadAura(FISHING_WELL_FED) end
                local source=FF.fishingFoodBuff
                if source and (source.db~=FF.db or fed==false or source.start and foodStart and source.start~=foodStart) then
                    FF.fishingFoodBuff=nil
                end
                if showFood then
                    button.utilityWellFed=fed==true
                    button.utilityFoodStart,button.utilityFoodDuration=foodStart or false,foodDuration or false
                    if fed then
                        if meal and meal==button.utilityMealPress and meal.displayStarted then RememberFoodBuff(FF,meal,foodStart) end
                        button.utilityMealPress=false
                    end
                end
            end
        end
    end
    active=active==true
    local changed=button.utilityBuffActive~=active
    button.utilityBuffActive=active
    button.utilityBuffStart,button.utilityBuffDuration=start or false,duration or false
    if button.utilityPickerTile then button.utilityBuff:SetShown(active and not button.utilityFood) end
    return changed
end

local function ReadMealCountdown(meal,now)
    local active,start=ReadAura(meal.eating)
    if active==true then
        -- The same restoration aura can accompany unrelated food. Match its start to this press.
        if start and math.abs(start-meal.started)>2 then return end
        meal.displayStarted=meal.displayStarted or start or now
    elseif not meal.displayStarted or now-meal.displayStarted<FOOD_BUFF_SECONDS-.5 then
        return
    end
    return meal.displayStarted,FOOD_BUFF_SECONDS,meal.started+FOOD_WAIT
end

local function RefreshUtilityDuration(button)
    if button.utilityPickerTile then return end
    local now=GetTime()
    local item=button.utilityItem
    local foodSurface=button.utilityFood or not item
    local meal=ReadToolbarMeal(button,now)
    if button.utilityWellFed and not foodSurface then meal=nil end
    local start,duration,waitUntil
    if meal and not button.utilityWellFed then
        start,duration,waitUntil=ReadMealCountdown(meal,now)
        if meal==button.utilityMealPress and not waitUntil and (meal.displayStarted or now-meal.started>=2) then
            button.utilityMealPress=false
            meal=nil
        end
    end
    local source=foodSurface and button.utilityWellFed and FF.fishingFoodBuff
    local food=(meal and meal.item) or (source and source.item)
    if not food and not item then food=button.utilityCoolingFood end
    button.utilityDisplayFood=food
    button.utilityMealWaiting=meal~=nil and not button.utilityWellFed

    local id=food or item and item.id
    local texture=not id and button.utilityWellFed and FoodIcon() or Icon(FF,id)
    if button.utilityIconTexture~=texture then
        button.icon:SetTexture(texture)
        button.utilityIconTexture=texture
    end
    local cropped=id~=nil
    if button.utilityIconCropped~=cropped then
        button.icon:SetTexCoord(cropped and .07 or 0,cropped and .93 or 1,cropped and .07 or 0,cropped and .93 or 1)
        button.utilityIconCropped=cropped
    end
    local shade=(not item or item.count>0 or meal or source) and 1 or .45
    if button.utilityIconShade~=shade then
        button.icon:SetVertexColor(shade,shade,shade)
        button.utilityIconShade=shade
    end

    if not waitUntil and not button.utilityMealWaiting then
        if foodSurface then start,duration=button.utilityFoodStart,button.utilityFoodDuration end
        if not start or start+duration<=now then start,duration=button.utilityBuffStart,button.utilityBuffDuration end
        if not start or start+duration<=now then start,duration=button.utilityCooldownStart,button.utilityCooldownDuration end
    end
    FF:SetFishingToolbarDuration(button,start,duration,waitUntil)
    button.utilityBuff:SetShown(button.utilityBuffActive and not button.utilityMealWaiting and not button.cooldown:IsShown())
end

local function RefreshHoveredTooltip(owner)
    if owner:IsVisible() and GameTooltip:GetOwner()==owner then
        owner.RenderFishingUtilityTooltip(owner)
    end
end

local function InitializeStatus(button,isPickerTile)
    button.utilityPickerTile=isPickerTile==true
    if isPickerTile then
        button.cooldown=CreateFrame("Cooldown",nil,button,"CooldownFrameTemplate")
        button.cooldown:SetAllPoints(button)
        button.cooldown:EnableMouse(false)
        if button.cooldown.SetHideCountdownNumbers then button.cooldown:SetHideCountdownNumbers(false) end
        if button.cooldown.HasScript and button.cooldown:HasScript("OnCooldownDone") then
            button.cooldown:HookScript("OnCooldownDone",function() RefreshHoveredTooltip(button) end)
        end
    else
        button.utilityMealPress,button.utilityCoolingFood=false,false
        button.cooldown=FF:InitializeFishingToolbarDuration(button,function()
            local item=button.utilityItem
            RefreshCooldown(button,item and item.count>0 and item.id or button.utilityCoolingFood or nil)
            RefreshBuff(button)
            RefreshUtilityDuration(button)
            RefreshHoveredTooltip(button)
        end)
    end
    local overlay=CreateFrame("Frame",nil,button)
    overlay:SetAllPoints(button)
    overlay:SetFrameLevel(button.cooldown:GetFrameLevel()+1)
    overlay:EnableMouse(false)
    button.utilityBuff=overlay:CreateTexture(nil,"OVERLAY")
    button.utilityBuff:SetSize(14,14)
    button.utilityBuff:SetPoint("TOPLEFT",1,-1)
    button.utilityBuff:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    button.utilityBuff:Hide()
end

local function RefreshStatus(button,id,available)
    button.utilityFood=id and FF:GetFishingFoodRecord(id)~=nil
    if button.utilityFood then
        button.utilitySpellID=FISHING_WELL_FED
    elseif id==286732 then
        button.utilitySpellID=COIN_FISHING_BUFF
    elseif id and C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
        local _,spellID=ItemSpell(id)
        button.utilitySpellID=spellID
    else button.utilitySpellID=nil end
    RefreshCooldown(button,available and id or button.utilityCoolingFood or nil)
    RefreshBuff(button)
    RefreshUtilityDuration(button)
end

local function AddStatusTooltip(owner,count)
    GameTooltip:AddLine(FF:LocalizedText("utility.owned-count",count),.76,.82,.8,true)
    if count>0 and owner.utilityCooldown and not owner.utilityMealWaiting
        and (not owner.utilityDisplayFood or owner.utilityDisplayFood==owner.utilityCooldownItem) then
        GameTooltip:AddLine(FF:LocalizedText(owner.utilityCooldown),.76,.82,.8,true)
    end
    if owner.utilityBuffActive or owner.utilityDisplayFood and owner.utilityWellFed then
        GameTooltip:AddLine(FF:LocalizedText((owner.utilityFood or owner.utilityDisplayFood) and "utility.food-buff-active" or "utility.buff-active"),.52,.9,.61,true)
    end
end

local function RegisterUtilityEvents(owner)
    for _,event in ipairs({"BAG_UPDATE_DELAYED","PLAYER_EQUIPMENT_CHANGED","SPELL_UPDATE_COOLDOWN","BAG_UPDATE_COOLDOWN","GET_ITEM_INFO_RECEIVED"}) do
        owner:RegisterEvent(event)
    end
    if owner.RegisterUnitEvent then owner:RegisterUnitEvent("UNIT_AURA","player")
    else owner:RegisterEvent("UNIT_AURA") end
end

local function RefreshUtilityEvent(owner,item,event,unit)
    local changed
    local previous=owner.utilityDisplayFood
    if event=="UNIT_AURA" then
        if not Readable(unit,"string") or unit~="player" then return end
        changed=RefreshBuff(owner)
    else
        changed=RefreshCooldown(owner,item and item.count>0 and item.id or nil)
    end
    RefreshUtilityDuration(owner)
    if changed or previous~=owner.utilityDisplayFood then RefreshHoveredTooltip(owner) end
end
local function GetUtility(self,id)
    if type(id)~="number" or id%1~=0 or id<1 or id>10000000
        or self.db.utilityHidden and self.db.utilityHidden[id] or self:IsFishingUtilityExcluded(id) then return end
    local known=self:GetFishingFoodRecord(id) or self.db.utilityItems and self.db.utilityItems[id]
        or self.discoveredFishingBuffItems and self.discoveredFishingBuffItems[id]
    local fallback
    for _,entry in ipairs(self.utilityCatalogue) do
        if entry.id==id then known=true; fallback=entry.name; break end
    end
    if known then return {id=id,name=Name(id,fallback),count=Count(id)} end
end
function FF:GetSelectedFishingUtility()
    if not self.db then return end
    local id=self.db.utilitySelectedItem
    if UsesFishingFoodPriority(self) then
        if InCombatLockdown and InCombatLockdown() then
            local current=self.utilityButton and self.utilityButton.utilityItem
            id=type(current)=="table" and current.id or nil
        else
            id=PreferredFishingFood(self)
            if not id then return nil,PreferredFishingFood(self,true) end
        end
    end
    return GetUtility(self,id)
end
function FF:SetSelectedFishingUtility(id)
    if not self.db or InCombatLockdown and InCombatLockdown() then return false end
    local item=GetUtility(self,id)
    if not item or item.count==0 then return false end
    self.db.utilitySelectedItem=id
    self.db.utilityUseFoodPriority=nil
    self.fishingFoodBuff=nil
    if self.utilityButton then self.utilityButton.utilityMealPress=false end
    if self:GetFishingFoodRecord(id) then self.db.utilityFoodItem=id end
    if self.discoveredFishingBuffItems and self.discoveredFishingBuffItems[id] then
        if type(self.db.utilityItems)~="table" then self.db.utilityItems={} end
        self.db.utilityItems[id]=true
    end
    self:RefreshFishingUtilityButton()
    if self.db.utilityAutoEat and self.RefreshUI then self:RefreshUI() end
    return true
end
function FF:RefreshFishingUtilityButton()
    local button=self.utilityButton
    if not button or not self.db then return end
    local item,cooling=self:GetSelectedFishingUtility()
    button.utilityItem,button.utilityCoolingFood=item,cooling or false
    local available=item and item.count>0
    RefreshStatus(button,item and item.id,available)
    -- A status icon can show a cooling food or the actual meal. Only arm a
    -- matching eligible item for the toolbar's next deliberate press.
    if not (InCombatLockdown and InCombatLockdown()) then
        local armed=available and not button.utilityMealWaiting
            and (not button.utilityDisplayFood or button.utilityDisplayFood==item.id)
        local action=armed and "item" or nil
        local payload=armed and "item:"..item.id or nil
        if button:GetAttribute("type1")~=action then button:SetAttribute("type1",action) end
        if button:GetAttribute("item1")~=payload then button:SetAttribute("item1",payload) end
    end
    RefreshHoveredTooltip(button)
    return item
end
function FF:InitializeFishingUtilityButton(button)
    button:RegisterForClicks("LeftButtonDown","LeftButtonUp")
    button:SetAttribute("useOnKeyDown",false)
    InitializeStatus(button)
    button:SetScript("PreClick",function(owner,mouse,down)
        local item=self:RefreshFishingUtilityButton()
        owner.utilityChooseOnRelease=not item and not owner.utilityDisplayFood
            and not owner.utilityMealWaiting and mouse=="LeftButton" and not down
        if item and owner:GetAttribute("type1")=="item" and mouse=="LeftButton" and not down
            and not (InCombatLockdown and InCombatLockdown()) then
            local food=self:GetFishingFoodRecord(item.id)
            if food and not owner.utilityWellFed and ReadAura(FOOD_EFFECTS[food.spell].eating)~=true then
                owner.utilityMealPress={db=self.db,bar=self.bar,item=item.id,started=GetTime(),eating=FOOD_EFFECTS[food.spell].eating}
            end
        end
    end)
    button:SetScript("PostClick",function(owner,_,down)
        if down then return end
        local choose=owner.utilityChooseOnRelease
        owner.utilityChooseOnRelease=nil
        local item=self:RefreshFishingUtilityButton()
        if choose and not item then self:ShowUtilityPicker() end
    end)
    button.RenderFishingUtilityTooltip=function(owner)
        local selected=owner.utilityItem
        local id=owner.utilityDisplayFood
        local item=id and (not selected or id~=selected.id) and GetUtility(self,id) or selected
        if item then
            local canUse=selected and selected.id==item.id and selected.count>0 and not owner.utilityMealWaiting
            self:BeginJournalItemTooltip(owner,item.id,item.name)
            if GameTooltip:GetOwner()~=owner then return end
            if canUse then GameTooltip:AddLine(self:LocalizedText("utility.use-selected"),.83,.72,.52,true)
            else GameTooltip:AddLine(self:LocalizedText("utility.selected-unavailable"),.83,.72,.52,true) end
            AddStatusTooltip(owner,item.count)
            GameTooltip:AddLine(self:LocalizedText("utility.owner-tooltip"),.76,.82,.8,true)
            if canUse then GameTooltip:AddLine(self:LocalizedText("utility.requirements"),.76,.82,.8,true) end
            self:FinishJournalItemTooltip(owner)
        else
            if self.journalItemTooltipOwner==owner then self:HideJournalItemTooltip(owner) end
            GameTooltip:SetOwner(owner,"ANCHOR_RIGHT"); GameTooltip:SetText(self:LocalizedText("utility.title"),1,.82,.45)
            GameTooltip:AddLine(self:LocalizedText("utility.no-selection"),.76,.82,.8,true); GameTooltip:Show()
        end
    end
    button:SetScript("OnEnter",button.RenderFishingUtilityTooltip)
    button:SetScript("OnLeave",function(owner) self:HideJournalItemTooltip(owner) end)
    local function Shown(owner)
        RegisterUtilityEvents(owner)
        owner:RegisterEvent("PLAYER_REGEN_ENABLED")
        owner:RegisterEvent("PLAYER_REGEN_DISABLED")
        owner:RegisterEvent("PLAYER_STARTED_MOVING")
        owner:RegisterEvent("PLAYER_LEVEL_UP")
        self:RefreshFishingUtilityButton()
    end
    button:SetScript("OnEvent",function(owner,event,unit)
        local item=owner.utilityItem
        if event=="PLAYER_REGEN_DISABLED" then
            owner.utilityMealPress=false
            local changed=RefreshBuff(owner)
            RefreshUtilityDuration(owner)
            if changed then RefreshHoveredTooltip(owner) end
        elseif event=="PLAYER_STARTED_MOVING" then
            owner.utilityMealPress=false
            -- The Fishing Key's attempt owns its separate movement cancellation.
            RefreshUtilityDuration(owner)
        elseif event=="UNIT_AURA" then
            RefreshUtilityEvent(owner,item,event,unit)
        elseif event=="SPELL_UPDATE_COOLDOWN" or event=="BAG_UPDATE_COOLDOWN" then
            if UsesFishingFoodPriority(self) then self:RefreshFishingUtilityButton()
            else RefreshUtilityEvent(owner,item,event,unit) end
        elseif event~="GET_ITEM_INFO_RECEIVED" or Readable(unit,"number") and (item and item.id==unit
            or owner.utilityDisplayFood==unit or UsesFishingFoodPriority(self) and self:GetFishingFoodRecord(unit)) then
            self:RefreshFishingUtilityButton()
        end
    end)
    button:HookScript("OnShow",Shown)
    button:HookScript("OnHide",function(owner) owner:UnregisterAllEvents(); self:HideJournalItemTooltip(owner) end)
    if button:IsShown() then Shown(button) end
end

local function ShowFoodControlTooltip(self,button,entry)
    GameTooltip:SetOwner(button,"ANCHOR_RIGHT")
    if entry.foodControl=="auto" then
        GameTooltip:SetText(self:LocalizedText("utility.food-auto"),1,.82,.45)
        GameTooltip:AddLine(self:LocalizedText(self.db.utilityAutoEat and "utility.food-auto-on" or "utility.food-auto-off"),.76,.82,.8,true)
    else
        local worst=self.db.utilityFoodWorst==true
        GameTooltip:SetText(self:LocalizedText(worst and "utility.food-worst" or "utility.food-best"),1,.82,.45)
        local id=FindFishingFood(self,worst)
        local line=id and self:LocalizedText("utility.food-uses",Name(id)) or self:LocalizedText("utility.food-none")
        GameTooltip:AddLine(line,.76,.82,.8,true)
        GameTooltip:AddLine(self:LocalizedText("utility.food-priority-toggle"),.76,.82,.8,true)
    end
    GameTooltip:Show()
end

function FF:SelectFishingFoodControl(control,panel,switchPriority)
    if InCombatLockdown and InCombatLockdown() then return end
    if control=="auto" then
        self.db.utilityAutoEat=not self.db.utilityAutoEat
        if self.db.utilityAutoEat and self.RefreshFishingFoodInventory then self:RefreshFishingFoodInventory() end
    else
        if switchPriority then self.db.utilityFoodWorst=self.db.utilityFoodWorst~=true end
        self.db.utilityFoodItem,self.db.utilitySelectedItem=nil,nil
        self.db.utilityUseFoodPriority=true
        self.fishingFoodBuff=nil
        if self.utilityButton then self.utilityButton.utilityMealPress=false end
        if not switchPriority then self:FinishFishingFlyoutSelection(panel) end
    end
    self:RefreshFishingUtilityButton()
    self:RefreshUtilityPicker()
    if self.RefreshUI then self:RefreshUI() end
end

function FF:RefreshUtilityPicker()
    local panel=self.utilityPicker
    if not panel or not panel:IsShown() or InCombatLockdown and InCombatLockdown() then return end
    local entries=self:ResolveFishingFlyoutEntries(panel,self:GetFishingUtilityEntries())
    panel.rows={}
    for index,entry in ipairs(entries) do
        local row=entry.add and panel.utilityAddButton or panel.utilityItemButtons[index]
        if not row then
            row=CreateFrame("Button",nil,panel.content)
            row:RegisterForClicks("LeftButtonUp","RightButtonUp"); row:SetAttribute("useOnKeyDown",false)
            self:StyleFishingFlyoutIcon(row,panel)
            if entry.add then self:StyleFishingFlyoutAddButton(row) end
            if entry.foodControl then
                row.utilityControlOverlay=row:CreateTexture(nil,"ARTWORK",nil,1)
                row.utilityControlOverlay:SetAllPoints(row.icon)
                if entry.foodControl=="auto" then row.utilityOffOverlay=self:CreateFishingFlyoutOffOverlay(row,2) end
            end
            row.count=row:CreateFontString(nil,"OVERLAY","NumberFontNormalSmall"); row.count:SetPoint("BOTTOMRIGHT",row,"BOTTOMRIGHT",-3,3)
            InitializeStatus(row,true)
            row.RenderFishingUtilityTooltip=function(button)
                local item=button.entry
                if item.foodControl then
                    ShowFoodControlTooltip(self,button,item)
                elseif item.add then
                    GameTooltip:SetOwner(button,"ANCHOR_RIGHT"); GameTooltip:SetText(FF:LocalizedText("utility.add"),1,.82,.45)
                    GameTooltip:AddLine(FF:LocalizedText("utility.add-tooltip"),.76,.82,.8,true)
                    if panel.rowCount==#FOOD_CONTROLS+1 then GameTooltip:AddLine(FF:LocalizedText("utility.empty"),.76,.82,.8,true) end
                    GameTooltip:Show()
                else
                    local available=button.utilityAvailable
                    RefreshCooldown(button,available and item.id or nil)
                    self:BeginJournalItemTooltip(button,item.id,item.name)
                    if GameTooltip:GetOwner()~=button then return end
                    local actionKey=item.foodBonus and "utility.food-action-tooltip" or "utility.action-tooltip"
                    GameTooltip:AddLine(FF:LocalizedText(available and actionKey or "utility.unavailable"),.83,.72,.52,true)
                    if item.foodBonus then
                        GameTooltip:AddLine(FF:LocalizedText("utility.food-bonus",item.foodBonus),.76,.82,.8,true)
                        if available and item.id==self.db.utilityFoodItem then
                            GameTooltip:AddLine(FF:LocalizedText("utility.food-selected"),1,.82,.45,true)
                        end
                    end
                    if available and item.id==self.db.utilitySelectedItem then
                        GameTooltip:AddLine(FF:LocalizedText("utility.selected"),1,.82,.45,true)
                    end
                    AddStatusTooltip(button,available and item.count or 0)
                    self:FinishJournalItemTooltip(button)
                end
            end
            row:SetScript("OnEnter",row.RenderFishingUtilityTooltip)
            row:SetScript("OnLeave",function(button) self:HideJournalItemTooltip(button) end)
            if entry.add or entry.foodControl then row:HookScript("OnHide",row:GetScript("OnLeave")) end
            local function AddDropped()
                local kind,id=GetCursorInfo()
                if kind=="item" and self:AddFishingUtility(id) then ClearCursor() end
            end
            row:SetScript("OnReceiveDrag",function(button) if button.entry.add then AddDropped() end end)
            if entry.add then
                row:SetScript("OnClick",function(_,mouse) if mouse=="LeftButton" then AddDropped() end end)
                panel.utilityAddButton=row
            else
                -- Plain selection controls have no secure use attributes. The
                -- opener arrow and choosing an item can never activate it.
                row:SetScript("OnClick",function(button,mouse)
                    if InCombatLockdown and InCombatLockdown() then return end
                    if button.entry.foodControl then
                        if mouse=="LeftButton" then
                            self:SelectFishingFoodControl(button.entry.foodControl,panel,IsShiftKeyDown and IsShiftKeyDown())
                        end
                        return
                    end
                    if mouse=="RightButton" then
                        if type(self.db.utilityHidden)~="table" then self.db.utilityHidden={} end
                        self.db.utilityHidden[button.entry.id]=true
                        if self.db.utilityItems then self.db.utilityItems[button.entry.id]=nil end
                        if self.db.utilitySelectedItem==button.entry.id then self.db.utilitySelectedItem=nil end
                        if self.db.utilityFoodItem==button.entry.id then self.db.utilityFoodItem=nil end
                        self:RefreshFishingUtilityButton(); self:RefreshUtilityPicker()
                    elseif mouse=="LeftButton" then
                        if self:SetSelectedFishingUtility(button.entry.id) then self:FinishFishingFlyoutSelection(panel)
                        else self:RefreshUtilityPicker() end
                    end
                end)
                panel.utilityItemButtons[index]=row
            end
        end
        panel.rows[index]=row
        row.entry=entry
        local available=not entry.flyoutUnavailable and (entry.add or entry.foodControl or entry.count>0)
        row.utilityAvailable=available
        row:SetEnabled(available and true or false); row:SetAlpha(available and 1 or .35)
        row.icon:SetTexture(entry.foodControl and FoodIcon() or not entry.add and Icon(self,entry.id) or nil)
        if entry.foodControl then row.icon:SetTexCoord(0,1,0,1)
        else row.icon:SetTexCoord(.07,.93,.07,.93) end
        row.icon:SetShown(not entry.add)
        row.count:SetText(entry.id and tostring(available and entry.count or 0) or "")
        RefreshStatus(row,entry.id,available)
        local selected
        if entry.foodControl=="auto" then
            selected=self.db.utilityAutoEat==true
            row.utilityControlOverlay:SetTexture(MEDIA.."TC02_Auto_Eat_Food_Overlay")
            row.utilityOffOverlay:SetShown(not selected)
        elseif entry.foodControl=="priority" then
            selected=not self.db.utilityFoodItem
            row.utilityControlOverlay:SetTexture(MEDIA..(self.db.utilityFoodWorst==true and "TC04_Use_Worst_Food_Overlay" or "TC03_Use_Best_Food_Overlay"))
        elseif entry.foodBonus then selected=entry.id==self.db.utilityFoodItem
        else selected=entry.id and entry.id==self.db.utilitySelectedItem end
        self:SetFishingFlyoutEdgeSelected(row,selected)
        self:SetFishingFlyoutSelectionGlow(row,selected)
        row:Show()
        RefreshHoveredTooltip(row)
    end
    for _,button in pairs(panel.utilityItemButtons) do
        local used=false
        for _,visible in ipairs(panel.rows) do if button==visible then used=true; break end end
        if not used then button:Hide() end
    end
    panel.flyoutFixedButton=panel.rows[#entries]
    if not panel.flyoutGeometryLocked then panel:SizeForRows(#entries) end
    self:PositionFishingFlyout(panel,self.utilityButton)
end
function FF:ShowUtilityPicker()
    if InCombatLockdown and InCombatLockdown() then return end
    if not self:GetFishingUtilitiesShown() or not self.toolBar or not self.toolBar:IsShown()
        or self.IsCameraSearchPending and self:IsCameraSearchPending() then return end
    self:EnsureFishingBarExpanded()
    if self.utilityPicker and self.utilityPicker:IsShown() then
        self.utilityPicker:Hide()
        return
    end
    self:CloseFishingFlyouts()
    if not self.utilityPicker then
        self.utilityPicker=self:CreateFishingQuickTray("ForeverFishingUtilitiesPicker",nil,"utility")
        self.utilityPicker.rows={}; self.utilityPicker.utilityItemButtons={}; self:BindFishingFlyoutOwner(self.utilityPicker)
        self.utilityPicker:SetScript("OnEvent",function(frame,event,unit)
            if event=="UNIT_AURA" or event=="SPELL_UPDATE_COOLDOWN" or event=="BAG_UPDATE_COOLDOWN" then
                for _,row in ipairs(frame.rows) do
                    if row.entry.id then
                        RefreshUtilityEvent(row,row.utilityAvailable and row.entry or nil,event,unit)
                    end
                end
            elseif event=="GET_ITEM_INFO_RECEIVED" then
                for _,row in ipairs(frame.rows) do
                    if row.entry.id==unit then self:RefreshUtilityPicker(); return end
                end
            else self:RefreshUtilityPicker() end
        end)
        self.utilityPicker:HookScript("OnShow",RegisterUtilityEvents)
        self.utilityPicker:HookScript("OnHide",function(frame) frame:UnregisterAllEvents() end)
    end
    if self.RefreshFishingFoodInventory then self:RefreshFishingFoodInventory() end
    self.utilityPicker:Show(); self:RefreshUtilityPicker()
end
