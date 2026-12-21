local ADDON = ...

local SECONDS_PER_TICK  = 8 * 60 * 60
local BASE_RATE         = 0.05
local BASE_CAP          = 1.50
local WR_PER_RANK       = 0.04
local WR_SPELL_ID       = 1225478
local WR_NAME           = "Well Rested"
local LEGACY_TREES      = { 1187, 1188, 1189 }
local DEFAULT_OUTSIDE   = 0.25

local db, me
local Toggle, UpdateBroker
local BROKER_NAME = "InnSight"

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffffd100InnSight|r: " .. tostring(msg))
end

local function SpellName(spellID)
    if not spellID then return nil end
    if C_Spell and C_Spell.GetSpellName then
        local ok, n = pcall(C_Spell.GetSpellName, spellID)
        if ok then return n end
    end
    if GetSpellInfo then
        local ok, n = pcall(GetSpellInfo, spellID)
        if ok then return n end
    end
end

local function SafeCall(fn, ...)
    if not fn then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
end

local function NonEmpty(v)
    if v and v ~= "" then return v end
end

local function NameKey()
    local name, realm = UnitFullName("player")
    realm = NonEmpty(realm) or GetRealmName()
    return name .. "-" .. (realm or "?")
end

local function CharKey()
    return NonEmpty(UnitGUID("player")) or NameKey()
end

local function PlainName(key, c)
    if c and c.name then
        return c.name .. (c.suffix and (" " .. c.suffix) or "")
    end
    local name, realm = key:match("^([^-]+)-(.*)$")
    name = name or key
    return name .. (NonEmpty(realm) and (" " .. realm) or "")
end

local function DisplayName(key, c)
    local cc = c and c.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[c.class]
    local col = cc and string.format("|cff%02x%02x%02x", cc.r * 255, cc.g * 255, cc.b * 255) or "|cffffffff"
    return col .. PlainName(key, c) .. "|r"
end

local function FormatDuration(sec)
    if not sec or sec <= 0 then return "full" end
    local d = math.floor(sec / 86400)
    local h = math.floor((sec % 86400) / 3600)
    local m = math.floor((sec % 3600) / 60)
    if d > 0 then return string.format("%dd %dh %dm", d, h, m) end
    if h > 0 then return string.format("%dh %dm", h, m) end
    return string.format("%dm", m)
end

local function FormatAgo(sec)
    if not sec or sec < 60 then return "just now" end
    return FormatDuration(sec) .. " ago"
end

local function ClassColor(class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c then return string.format("|cff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255) end
    return "|cffffffff"
end

local function EnsureLegacyLoaded()
    local isLoaded = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    local load = C_AddOns and C_AddOns.LoadAddOn or LoadAddOn
    if isLoaded and load and not SafeCall(isLoaded, "Blizzard_LegacySystem") then
        SafeCall(load, "Blizzard_LegacySystem")
    end
end

local function ScanLegacy()
    if not C_Traits or not C_Traits.GetConfigIDByTreeID then return false end
    local anyConfig, found, rank, maxRank, unspent = false, false, nil, nil, nil

    for _, treeID in ipairs(LEGACY_TREES) do
        local configID = SafeCall(C_Traits.GetConfigIDByTreeID, treeID)
        if configID then
            anyConfig = true

            local cur = SafeCall(C_Traits.GetTreeCurrencyInfo, configID, treeID, false)
            if cur and cur[1] and cur[1].quantity then
                unspent = math.max(unspent or 0, cur[1].quantity)
            end

            local nodes = not found and SafeCall(C_Traits.GetTreeNodes, treeID)
            for _, nodeID in ipairs(nodes or {}) do
                local node = SafeCall(C_Traits.GetNodeInfo, configID, nodeID)
                for _, entryID in ipairs(node and node.entryIDs or {}) do
                    local entry = SafeCall(C_Traits.GetEntryInfo, configID, entryID)
                    local def = entry and entry.definitionID and SafeCall(C_Traits.GetDefinitionInfo, entry.definitionID)
                    local spellID = def and (def.spellID or def.overriddenSpellID)
                    if spellID == WR_SPELL_ID or (spellID and SpellName(spellID) == WR_NAME) then
                        found = true
                        rank = node.currentRank or node.activeRank or node.ranksPurchased or 0
                        maxRank = node.maxRanks
                        break
                    end
                end
                if found then break end
            end
        end
    end
    return anyConfig, found, rank, maxRank, unspent
end

local function UpdateLegacy(verbose)
    if not me then return end
    local anyConfig, found, rank, maxRank, unspent = ScanLegacy()
    if not anyConfig then
        if verbose then Print("Legacy data not available yet (open the Legacy panel once, then /is scan).") end
        return
    end
    me.legacyScanned = time()
    me.unspent = unspent
    if found then
        me.wrRank, me.wrMax = rank, maxRank or 5
    else
        me.wrRank, me.wrMax = nil, 5
    end
    if verbose then
        Print(string.format("Well Rested %s, unspent Legacy points: %s",
            found and (rank .. "/" .. (maxRank or 5)) or "not found in Legacy trees",
            unspent or "?"))
    end
end

local function Snapshot()
    if not me then return end
    local level = UnitLevel("player") or 0
    local maxLevel = (GetMaxLevelForPlayerExpansion and GetMaxLevelForPlayerExpansion())
        or (GetMaxPlayerLevel and GetMaxPlayerLevel()) or 60
    local atMax = level > 0 and level >= maxLevel
    local xpMax = UnitXPMax("player")
    if level <= 0 or (not atMax and (not xpMax or xpMax <= 0)) then return end

    local _, class = UnitClass("player")
    local first, second = UnitName("player")
    if NonEmpty(first) then
        me.name   = first
        me.suffix = NonEmpty(second) or NonEmpty(GetRealmName())
    end
    me.class    = class
    me.level    = level
    me.atMax    = atMax
    me.xp       = UnitXP("player")
    me.xpMax    = xpMax
    me.rested   = GetXPExhaustion() or 0
    me.resting  = IsResting() and true or false
    me.time     = time()
end

local function Estimate(c, isCurrent)
    if c.atMax or not c.xpMax or c.xpMax <= 0 then return nil end
    local mult  = 1 + WR_PER_RANK * (c.wrRank or 0)
    local capXP = BASE_CAP * mult * c.xpMax
    local factor = c.resting and 1 or (db.outsideFactor or DEFAULT_OUTSIDE)
    local perTick = BASE_RATE * mult * factor * c.xpMax
    local est = c.rested or 0
    if not isCurrent then
        est = est + (time() - (c.time or time())) / SECONDS_PER_TICK * perTick
    end
    est = math.min(capXP, est)
    local toFull = perTick > 0 and (capXP - est) / perTick * SECONDS_PER_TICK or nil
    return est, capXP, toFull
end

local COLS = {
    { "Character", 190 }, { "Lvl", 35 }, { "Rested", 150 },
    { "Full in", 90 }, { "Rested area", 100 }, { "Well Rested", 80 }, { "Unspent pts", 75 },
}
local ROW_H      = 20
local PAD        = 12
local INSET_X    = 12
local ROW_X      = 20
local TITLE_H    = 28
local HEADER_Y   = -(TITLE_H + 18)
local ROWS_Y     = HEADER_Y - 16
local CHECK_W    = 24
local SETTINGS_H = 318
local SCROLLBAR_W = 10
local ACCENT     = { 0.85, 0.85, 0.85 }
local GOOD, WARN, BAD, DIM = "|cff5ee08a", "|cfff2c94c", "|cffff6b6b", "|cff7a7f87"

local frame, rows = nil, {}
local mini, miniRows = nil, {}
local controls = {}

local function AddBorder(f, r, g, b, a)
    local function edge(p1, p2, w, h)
        local t = f:CreateTexture(nil, "BORDER")
        t:SetColorTexture(r, g, b, a)
        t:SetPoint(p1); t:SetPoint(p2)
        if w then t:SetWidth(w) else t:SetHeight(h) end
    end
    edge("TOPLEFT", "TOPRIGHT", nil, 1)
    edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
    edge("TOPLEFT", "BOTTOMLEFT", 1, nil)
    edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
end

local function ApplyAlpha(f)
    if not f then return end
    if f == mini then
        f.bg:SetColorTexture(0, 0, 0, db.bgAlpha or 0.75)
    else
        if f.bg then f.bg:SetColorTexture(0, 0, 0, 0.85) end
    end
end

local function SyncControls()
    for _, c in ipairs(controls) do c.Sync() end
end

local function SortedChars()
    local list, curKey = {}, CharKey()
    for key, c in pairs(db.chars) do
        local est, cap, toFull = Estimate(c, key == curKey)
        local full = est and est >= cap - 1 or false
        list[#list + 1] = {
            key = key, label = PlainName(key, c), c = c, est = est, cap = cap, toFull = toFull, full = full,
            pct = est and est / c.xpMax or -1,
            remain = est and (full and 0 or (toFull or math.huge)) or math.huge,
        }
    end
    local by = db.sortBy or "time"
    table.sort(list, function(a, b)
        if by == "name" and a.label ~= b.label then return a.label < b.label end
        if by == "rested" then
            if a.pct ~= b.pct then return a.pct > b.pct end
        elseif a.remain ~= b.remain then
            return a.remain < b.remain
        end
        if a.label ~= b.label then return a.label < b.label end
        return a.key < b.key
    end)
    return list
end

local function RemoveChar(key)
    local c = db.chars[key]
    if not c then return end
    if key == CharKey() then
        Print("You can't remove the character you are logged in on.")
        return
    end
    local name = DisplayName(key, c)
    db.chars[key] = nil
    Print("Removed " .. name .. ".")
    InnSight_Refresh()
end

local function ConfirmRemove(key)
    local c = db.chars[key]
    if not c then return end
    if key == CharKey() or not (StaticPopupDialogs and StaticPopup_Show) then
        RemoveChar(key)
        return
    end
    StaticPopupDialogs.INNSIGHT_REMOVE = StaticPopupDialogs.INNSIGHT_REMOVE or {
        text = "Remove %s from InnSight?\n\nIt will be added back the next time you log in on it.",
        button1 = YES or "Yes",
        button2 = NO or "No",
        OnAccept = function(_, data) RemoveChar(data) end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopup_Show("INNSIGHT_REMOVE", DisplayName(key, c), nil, key)
end

local function CharTooltip(owner, item, anchor)
    local c, isCur = item.c, item.key == CharKey()
    GameTooltip:SetOwner(owner, anchor or "ANCHOR_RIGHT")
    GameTooltip:AddLine(DisplayName(item.key, c) .. (isCur and (" " .. GOOD .. "(online)|r") or ""))
    GameTooltip:AddDoubleLine("Level", tostring(c.level or "?"), 0.8, 0.8, 0.8, 1, 1, 1)
    if item.est then
        GameTooltip:AddDoubleLine("Rested", string.format("%d%% (%.1f bubbles)",
            math.min(100, math.floor(item.est / item.cap * 100 + 0.5)), item.est / c.xpMax * 20),
            0.8, 0.8, 0.8, 1, 1, 1)
        if item.full then
            GameTooltip:AddDoubleLine("Full in", "full", 0.8, 0.8, 0.8, 0.37, 0.88, 0.54)
        else
            GameTooltip:AddDoubleLine("Full in", FormatDuration(item.toFull), 0.8, 0.8, 0.8, 1, 1, 1)
        end
    else
        GameTooltip:AddDoubleLine("Rested", "max level", 0.8, 0.8, 0.8, 0.5, 0.5, 0.5)
    end
    local where = c.resting and "inn/city" or "outside"
    if c.resting then
        GameTooltip:AddDoubleLine(isCur and "Location" or "Logged out", where, 0.8, 0.8, 0.8, 0.37, 0.88, 0.54)
    else
        GameTooltip:AddDoubleLine(isCur and "Location" or "Logged out", where, 0.8, 0.8, 0.8, 1, 0.42, 0.42)
    end
    if not isCur and c.time then
        GameTooltip:AddDoubleLine("Last seen", FormatAgo(time() - c.time), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    if c.wrRank then
        GameTooltip:AddDoubleLine("Well Rested", c.wrRank .. "/" .. (c.wrMax or 5), 0.8, 0.8, 0.8, 1, 1, 1)
    end
end

local MINI_ROW_H, MINI_TITLE_H, MINI_PAD = 16, 22, 4

local function MiniHover(self)
    local top = self:GetTop()
    if not top then return end
    local _, cy = GetCursorPosition()
    local y = top - cy / self:GetEffectiveScale()
    local idx = y < MINI_TITLE_H and 0 or (math.floor((y - MINI_TITLE_H) / MINI_ROW_H) + 1)
    local row = miniRows[idx]
    local item = row and row.name:IsShown() and row.item
    local hoverKey = item and idx or 0
    if hoverKey == self.hoverIdx then return end
    self.hoverIdx = hoverKey
    if item then
        CharTooltip(self, item, "ANCHOR_LEFT")
        GameTooltip:AddLine(" ")
    else
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("InnSight")
    end
    GameTooltip:AddLine("Click: details & settings", 0.6, 0.6, 0.6)
    if not db.miniLocked then GameTooltip:AddLine("Drag: move window", 0.6, 0.6, 0.6) end
    GameTooltip:Show()
end

local function ApplyMiniScale()
    if mini then mini:SetScale(db.textScale or 1) end
end

local function ApplyClickThrough()
    if not mini then return end
    local through = db.miniClickThrough and true or false
    mini:EnableMouse(not through)
    if through then
        mini:SetScript("OnUpdate", nil)
        mini.hoverIdx = nil
        if GameTooltip:GetOwner() == mini then GameTooltip:Hide() end
    end
end

local function BuildMini()
    local f = CreateFrame("Frame", "InnSightMini", UIParent)
    f:SetSize(160, 60)
    local p = db.miniPos
    if p then
        f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        f:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -220, -40)
    end
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:SetClipsChildren(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self)
        if db.miniLocked then return end
        self.moving = true
        self:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self)
        if not self.moving then return end
        self.moving = nil
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint()
        db.miniPos = { point, relPoint, x, y }
    end)
    f:SetScript("OnMouseDown", function(self)
        self.downX, self.downY = GetCursorPosition()
    end)
    f:SetScript("OnMouseUp", function(self, button)
        local x, y = GetCursorPosition()
        local moved = self.downX and (math.abs(x - self.downX) + math.abs(y - self.downY)) > 6
        self.downX, self.downY = nil, nil
        if moved or self.moving or button ~= "LeftButton" then return end
        Toggle()
    end)
    f:SetScript("OnEnter", function(self)
        self.hoverIdx = nil
        self:SetScript("OnUpdate", MiniHover)
    end)
    f:SetScript("OnLeave", function(self)
        self:SetScript("OnUpdate", nil)
        self.hoverIdx = nil
        GameTooltip:Hide()
    end)
    f:SetFrameStrata("MEDIUM")

    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.pureBlack = true
    AddBorder(f, 1, 1, 1, 0.08)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", MINI_PAD, -MINI_PAD)
    title:SetText("InnSight")
    title:SetTextColor(1, 0.82, 0)
    f.title = title

    f:Hide()
    f:SetScript("OnShow", function(self)
        self.ticker = C_Timer.NewTicker(5, function() InnSight_Refresh() end)
    end)
    f:SetScript("OnHide", function(self)
        if self.ticker then self.ticker:Cancel(); self.ticker = nil end
        self:SetScript("OnUpdate", nil)
        if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
    end)

    mini = f
    ApplyAlpha(f)
    ApplyMiniScale()
    ApplyClickThrough()
    return f
end

local function GetMiniRow(i)
    if miniRows[i] then return miniRows[i] end
    local y = -MINI_TITLE_H - (i - 1) * MINI_ROW_H
    local name = mini:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    name:SetPoint("TOPLEFT", MINI_PAD, y)
    name:SetJustifyH("LEFT"); name:SetWordWrap(false)
    local full = mini:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    full:SetPoint("TOPRIGHT", -MINI_PAD, y)
    full:SetJustifyH("RIGHT")
    miniRows[i] = { name = name, full = full }
    return miniRows[i]
end

local function RefreshMini()
    if not mini or not mini:IsShown() then return end
    local n, nameW, fullW = 0, 0, 0
    for _, item in ipairs(SortedChars()) do
        local isMax = not item.est
        if not item.c.hidden and (not isMax or not db.hideMaxLevel) and (not db.fullOnly or item.full) then
            n = n + 1
            local r = GetMiniRow(n)
            r.name:SetWidth(0)
            r.name:SetText(DisplayName(item.key, item.c))
            if isMax then
                r.full:SetText(DIM .. "max|r")
            else
                local pct = math.min(100, math.floor(item.est / item.cap * 100 + 0.5))
                r.full:SetText(item.full and (GOOD .. pct .. "%|r") or (pct .. "%"))
            end
            r.item = item
            r.name:Show(); r.full:Show()
            nameW = math.max(nameW, r.name:GetStringWidth())
            fullW = math.max(fullW, r.full:GetStringWidth())
        end
    end
    if n == 0 then
        n = 1
        local r = GetMiniRow(1)
        r.name:SetWidth(0)
        r.name:SetText(DIM .. (db.fullOnly and "No fully rested characters" or "No characters yet") .. "|r")
        r.full:SetText("")
        r.item = nil
        r.name:Show(); r.full:Show()
        nameW, fullW = r.name:GetStringWidth(), 0
    end
    for i = n + 1, #miniRows do miniRows[i].name:Hide(); miniRows[i].full:Hide(); miniRows[i].item = nil end
    mini.hoverIdx = nil

    local autoW = math.ceil(math.max(mini.title:GetStringWidth(), nameW + 12 + fullW) + MINI_PAD * 2)
    local autoH = MINI_TITLE_H + n * MINI_ROW_H + MINI_PAD
    local w = (db.miniWidth or 0) > 0 and db.miniWidth or autoW
    local h = (db.miniHeight or 0) > 0 and db.miniHeight or autoH
    mini:SetSize(w, h)
    if w < autoW then
        for i = 1, n do miniRows[i].name:SetWidth(math.max(20, w - MINI_PAD * 2 - fullW - 8)) end
    end
end

local function InRaid()
    local inInstance, instanceType = IsInInstance()
    return (inInstance and instanceType == "raid") or (IsInRaid and IsInRaid()) or false
end

local inCombat, inPetBattle = false, false

local function ShouldHideMini()
    if db.hideInRaid and InRaid() then return true end
    if db.hideInInstance and IsInInstance() then return true end
    if db.hideInCombat and inCombat then return true end
    if db.hideInPetBattle and inPetBattle then return true end
    return false
end

local function UpdateMiniVisibility()
    local want = db.miniShown and not ShouldHideMini()
    if want then
        if not mini then BuildMini() end
        mini:Show()
        RefreshMini()
    elseif mini then
        mini:Hide()
    end
end

local function ToggleMini()
    db.miniShown = not db.miniShown
    UpdateMiniVisibility()
    SyncControls()
end

-- LibDBIcon-1.0 when another addon provides it; nil means the built-in button is used.
local minimapIcon

local function SetMinimapShown(v)
    db.hideMinimap = not v
    if minimapIcon then
        if db.minimap then db.minimap.hide = db.hideMinimap end
        if v then minimapIcon:Show(BROKER_NAME) else minimapIcon:Hide(BROKER_NAME) end
    elseif InnSightMinimapButton then
        InnSightMinimapButton:SetShown(v)
    end
end

local function SectionHeader(parent, text, x, y)
    local h = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h:SetPoint("TOPLEFT", x, y)
    h:SetText(text)
    h:SetTextColor(1, 0.82, 0)
    return h
end

local function MakeCheck(parent, size, radio)
    local tpl = radio and "UIRadioButtonTemplate" or "UICheckButtonTemplate"
    local ok, b = pcall(CreateFrame, "CheckButton", nil, parent, tpl)
    if ok and b then
        b:SetSize(size, size)
        if b.text then b.text:SetText("") end
        if b.Text then b.Text:SetText("") end
        b.SetOn = function(self, v) self:SetChecked(v and true or false) end
        return b
    end
    b = CreateFrame("Button", nil, parent)
    b:SetSize(size, size)
    local box = b:CreateTexture(nil, "ARTWORK")
    box:SetSize(size * 0.6, size * 0.6)
    box:SetPoint("CENTER")
    box:SetColorTexture(1, 1, 1, 0.15)
    local mark = b:CreateTexture(nil, "OVERLAY")
    mark:SetSize(size * 0.35, size * 0.35)
    mark:SetPoint("CENTER")
    mark:SetColorTexture(1, 0.82, 0, 1)
    b.SetOn = function(_, v) mark:SetShown(v and true or false) end
    return b
end

local function CheckBox(parent, label, x, y, get, set, radio)
    local b = MakeCheck(parent, radio and 16 or 22, radio)
    b:SetPoint("TOPLEFT", x, y)
    local text = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("LEFT", b, "RIGHT", radio and 4 or 2, 0)
    text:SetText(label)
    b:SetHitRectInsets(0, -(text:GetStringWidth() + 6), 0, 0)
    b:SetScript("OnClick", function()
        set(not get())
        SyncControls()
        InnSight_Refresh()
    end)
    b.Sync = function() b:SetOn(get()) end
    controls[#controls + 1] = b
    return b
end

local function Slider(parent, label, x, y, w, minV, maxV, step, get, set, fmt)
    local lbl = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    lbl:SetPoint("TOPLEFT", x + 2, y)

    local ok, s = pcall(CreateFrame, "Slider", nil, parent, "OptionsSliderTemplate")
    if ok and s then
        for _, k in ipairs({ "Low", "High", "Text" }) do
            if s[k] then s[k]:Hide() end
        end
        s:SetWidth(w)
    else
        s = CreateFrame("Slider", nil, parent)
        s:SetSize(w, 12)
        local track = s:CreateTexture(nil, "BACKGROUND")
        track:SetColorTexture(1, 1, 1, 0.15)
        track:SetPoint("LEFT"); track:SetPoint("RIGHT")
        track:SetHeight(2)
        local thumb = s:CreateTexture(nil, "OVERLAY")
        thumb:SetColorTexture(1, 0.82, 0, 1)
        thumb:SetSize(6, 12)
        s:SetThumbTexture(thumb)
    end
    s:SetPoint("TOPLEFT", x, y - 16)
    s:SetOrientation("HORIZONTAL")
    s:SetMinMaxValues(minV, maxV)
    s:SetValueStep(step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    s:EnableMouse(true)
    s:EnableMouseWheel(true)

    local function show(v) lbl:SetText(label .. ": " .. fmt(v)) end
    local function snap(v) return math.floor(v / step + 0.5) * step end
    s:SetScript("OnValueChanged", function(self, v)
        if self.syncing then return end
        v = snap(v)
        set(v)
        show(v)
        InnSight_Refresh()
    end)
    s:SetScript("OnMouseWheel", function(self, delta)
        self:SetValue(math.max(minV, math.min(maxV, self:GetValue() + delta * step)))
    end)
    s.Sync = function()
        s.syncing = true
        s:SetValue(get())
        s.syncing = false
        show(get())
    end
    controls[#controls + 1] = s
    return s
end

local function RedButton(parent, label, w, h, onClick)
    local ok, b = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
    if ok and b then
        b:SetSize(w, h)
        b:SetText(label)
    else
        b = CreateFrame("Button", nil, parent)
        b:SetSize(w, h)
        local bg = b:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.45, 0.05, 0.05, 0.9)
        AddBorder(b, 0.8, 0.6, 0.1, 0.8)
        local t = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        t:SetPoint("CENTER")
        t:SetText(label)
    end
    b:SetScript("OnClick", onClick)
    return b
end

local function Pct(v) return string.format("%d%%", v * 100 + 0.5) end

local function BuildSettings(parent)
    local s = CreateFrame("Frame", nil, parent)
    s:SetPoint("BOTTOMLEFT", 1, 1)
    s:SetPoint("BOTTOMRIGHT", -1, 1)
    s:SetHeight(SETTINGS_H)

    local X = PAD
    local COLW = 250

    SectionHeader(s, "Display", X, -4)
    CheckBox(s, "Show window", X, -24,
        function() return db.miniShown end,
        function(v) db.miniShown = v; UpdateMiniVisibility() end)
    CheckBox(s, "Lock window position", X + COLW, -24,
        function() return db.miniLocked end,
        function(v) db.miniLocked = v end)
    CheckBox(s, "Show full rested only", X + COLW * 2, -24,
        function() return db.fullOnly end,
        function(v) db.fullOnly = v end)
    CheckBox(s, "Show minimap button", X, -50,
        function() return not db.hideMinimap end,
        function(v) SetMinimapShown(v) end)
    CheckBox(s, "Click-through window", X + COLW, -50,
        function() return db.miniClickThrough end,
        function(v) db.miniClickThrough = v; ApplyClickThrough() end)
    CheckBox(s, "Hide max level characters", X + COLW * 2, -50,
        function() return db.hideMaxLevel end,
        function(v) db.hideMaxLevel = v end)
    CheckBox(s, "Hide in raids", X, -76,
        function() return db.hideInRaid end,
        function(v) db.hideInRaid = v; UpdateMiniVisibility() end)
    CheckBox(s, "Hide in any instance", X + COLW, -76,
        function() return db.hideInInstance end,
        function(v) db.hideInInstance = v; UpdateMiniVisibility() end)
    CheckBox(s, "Hide in combat", X + COLW * 2, -76,
        function() return db.hideInCombat end,
        function(v) db.hideInCombat = v; UpdateMiniVisibility() end)
    CheckBox(s, "Hide in pet battles", X, -102,
        function() return db.hideInPetBattle end,
        function(v) db.hideInPetBattle = v; UpdateMiniVisibility() end)

    SectionHeader(s, "Sort by", X, -138)
    local sorts = { { "time", "Remaining time" }, { "name", "Character" }, { "rested", "Rested amount" } }
    for i, opt in ipairs(sorts) do
        CheckBox(s, opt[2], X + 3 + COLW * (i - 1), -158,
            function() return (db.sortBy or "time") == opt[1] end,
            function() db.sortBy = opt[1] end,
            true)
    end

    SectionHeader(s, "Alerts", X, -190)
    CheckBox(s, "Login summary", X, -212,
        function() return db.loginSummary end,
        function(v) db.loginSummary = v end)
    CheckBox(s, "Logout warning outside inn/city", X + COLW, -212,
        function() return db.logoutWarning end,
        function(v) db.logoutWarning = v end)
    Slider(s, "Also list alts full within", X + COLW * 2, -208, 165, 0, 48, 1,
        function() return db.soonHours or 0 end,
        function(v) db.soonHours = v end,
        function(v) return v <= 0 and "Off" or (v .. "h") end)

    local WY = -252
    SectionHeader(s, "Window", X, WY)
    local SW, SGAP = 165, 180
    Slider(s, "Background opacity", X, WY - 20, SW, 0, 1, 0.05,
        function() return db.bgAlpha or 0.75 end,
        function(v) db.bgAlpha = v; ApplyAlpha(mini) end,
        Pct)
    Slider(s, "Width", X + SGAP, WY - 20, SW, 100, 500, 10,
        function() return (db.miniWidth or 0) > 0 and db.miniWidth or 100 end,
        function(v) db.miniWidth = (v <= 100) and 0 or v end,
        function(v) return v <= 100 and "Auto" or tostring(v) end)
    Slider(s, "Height", X + SGAP * 2, WY - 20, SW, 40, 600, 10,
        function() return (db.miniHeight or 0) > 0 and db.miniHeight or 40 end,
        function(v) db.miniHeight = (v <= 40) and 0 or v end,
        function(v) return v <= 40 and "Auto" or tostring(v) end)
    Slider(s, "Text scale", X + SGAP * 3, WY - 20, SW, 0.5, 2, 0.05,
        function() return db.textScale or 1 end,
        function(v) db.textScale = v; ApplyMiniScale() end,
        Pct)

    local rescan = RedButton(s, "Rescan now", 110, 22, function()
        EnsureLegacyLoaded()
        UpdateLegacy(true)
        InnSight_Refresh()
    end)
    rescan:SetPoint("TOPRIGHT", -PAD, -2)

    return s
end

local function BuildFrame()
    local width = ROW_X * 2 + CHECK_W + SCROLLBAR_W
    for _, col in ipairs(COLS) do width = width + col[2] end

    local okF, f = pcall(CreateFrame, "Frame", "InnSightFrame", UIParent, "BackdropTemplate")
    if not okF or not f then f = InnSightFrame or CreateFrame("Frame", "InnSightFrame", UIParent) end
    f:SetSize(width, 300)
    local p = db.framePos
    if p then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p[1], p[2])
    else
        f:SetPoint("CENTER")
    end
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local left, top = self:GetLeft(), self:GetTop()
        if not left or not top then return end
        db.framePos = { left, top }
        -- Anchor by the top-left corner so the window grows downward as rows are added.
        self:ClearAllPoints()
        self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    end)
    f:SetFrameStrata("DIALOG")
    tinsert(UISpecialFrames, "InnSightFrame")

    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0, 0, 0, 0.85)
        f:SetBackdropBorderColor(0.85, 0.85, 0.85, 1)
    else
        f.bg = f:CreateTexture(nil, "BACKGROUND")
        f.bg:SetAllPoints()
        AddBorder(f, 0.85, 0.85, 0.85, 1)
    end

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", PAD, -10)
    title:SetText("InnSight")
    title:SetTextColor(1, 0.82, 0)

    local ok, close = pcall(CreateFrame, "Button", nil, f, "UIPanelCloseButton")
    if ok and close then
        close:SetSize(TITLE_H, TITLE_H)
        close:SetPoint("TOPRIGHT", -3, -3)
        close:SetScript("OnClick", function() f:Hide() end)
    end

    local okI, inset = pcall(CreateFrame, "Frame", nil, f, "BackdropTemplate")
    if not okI or not inset then inset = CreateFrame("Frame", nil, f) end
    inset:SetPoint("TOPLEFT", f, "TOPLEFT", INSET_X, HEADER_Y + 8)
    inset:SetPoint("RIGHT", f, "RIGHT", -INSET_X, 0)
    inset:SetHeight(60)
    if inset.SetBackdrop then
        inset:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        inset:SetBackdropColor(0, 0, 0, 0.35)
        inset:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
    end
    f.inset = inset

    local cx = ROW_X + CHECK_W
    for _, col in ipairs(COLS) do
        local h = inset:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        h:SetPoint("TOPLEFT", f, "TOPLEFT", cx, HEADER_Y)
        h:SetWidth(col[2] - 6); h:SetJustifyH("LEFT")
        h:SetText(col[1])
        h:SetTextColor(0.85, 0.85, 0.85)
        cx = cx + col[2]
    end

    local listW = width - ROW_X * 2 - SCROLLBAR_W
    local sf = CreateFrame("ScrollFrame", nil, f)
    sf:SetPoint("TOPLEFT", f, "TOPLEFT", ROW_X, ROWS_Y)
    sf:SetSize(listW, ROW_H)
    sf:SetFrameLevel(inset:GetFrameLevel() + 1)
    local content = CreateFrame("Frame", nil, sf)
    content:SetSize(listW, ROW_H)
    sf:SetScrollChild(content)

    local bar = CreateFrame("Slider", nil, f)
    bar:SetPoint("TOPLEFT", sf, "TOPRIGHT", 3, 0)
    bar:SetPoint("BOTTOMLEFT", sf, "BOTTOMRIGHT", 3, 0)
    bar:SetWidth(5)
    bar:SetFrameLevel(sf:GetFrameLevel() + 2)
    bar:SetOrientation("VERTICAL")
    bar:SetMinMaxValues(0, 0)
    bar:SetValueStep(1)
    bar:EnableMouse(true)
    local barTrack = bar:CreateTexture(nil, "BACKGROUND")
    barTrack:SetAllPoints()
    barTrack:SetColorTexture(1, 1, 1, 0.08)
    local thumb = bar:CreateTexture(nil, "OVERLAY")
    thumb:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.6)
    thumb:SetSize(5, 30)
    bar:SetThumbTexture(thumb)
    bar.thumb = thumb
    bar:SetValue(0)
    bar:SetScript("OnValueChanged", function(_, v) sf:SetVerticalScroll(v) end)
    bar:Hide()

    f.scrollRange = 0
    function f.ScrollBy(delta)
        local v = bar:GetValue() - delta * ROW_H * 2
        bar:SetValue(math.max(0, math.min(f.scrollRange, v)))
    end
    sf:EnableMouseWheel(true)
    sf:SetScript("OnMouseWheel", function(_, delta) f.ScrollBy(delta) end)
    bar:EnableMouseWheel(true)
    bar:SetScript("OnMouseWheel", function(_, delta) f.ScrollBy(delta) end)

    f.scroll, f.content, f.bar = sf, content, bar

    f.settings = BuildSettings(f)

    f:SetScript("OnShow", function(self)
        SyncControls()
        self.ticker = C_Timer.NewTicker(5, function() InnSight_Refresh() end)
    end)
    f:SetScript("OnHide", function(self)
        if self.ticker then self.ticker:Cancel(); self.ticker = nil end
    end)
    f:Hide()

    frame = f
    ApplyAlpha(f)
    return f
end

local function GetRow(i)
    if rows[i] then return rows[i] end
    local content = frame.content
    local row = CreateFrame("Frame", nil, content)
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(i - 1) * ROW_H)
    row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
    row:SetHeight(ROW_H)
    row:EnableMouse(true)
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", function(_, delta) frame.ScrollBy(delta) end)

    local r, x = { row = row }, CHECK_W

    local stripe = row:CreateTexture(nil, "BACKGROUND")
    stripe:SetAllPoints()
    stripe:SetColorTexture(1, 1, 1, (i % 2 == 0) and 0.03 or 0)
    local hover = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    hover:SetAllPoints()
    hover:SetColorTexture(1, 1, 1, 0.06)
    hover:Hide()
    row:SetScript("OnEnter", function(self)
        hover:Show()
        local c = r.key and db.chars[r.key]
        if not c then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(DisplayName(r.key, c))
        if r.key == CharKey() then
            GameTooltip:AddLine("Currently logged in", 0.6, 0.6, 0.6)
        else
            if c.time then
                GameTooltip:AddDoubleLine("Last seen", FormatAgo(time() - c.time), 0.8, 0.8, 0.8, 1, 1, 1)
            end
            GameTooltip:AddLine("Right-click: remove from list", 0.6, 0.6, 0.6)
        end
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() hover:Hide(); GameTooltip:Hide() end)
    row:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and r.key then ConfirmRemove(r.key) end
    end)

    for c, col in ipairs(COLS) do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("LEFT", row, "LEFT", x, (c == 3) and 2 or 0)
        fs:SetWidth(col[2] - 6); fs:SetJustifyH("LEFT"); fs:SetWordWrap(false)
        r[c] = fs
        x = x + col[2]
    end

    local cb = MakeCheck(row, 20, false)
    cb:SetPoint("LEFT", row, "LEFT", 0, 0)
    cb:SetScript("OnEnter", function(self)
        hover:Show()
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Show in overlay")
        GameTooltip:Show()
    end)
    cb:SetScript("OnLeave", function() hover:Hide(); GameTooltip:Hide() end)
    cb:EnableMouseWheel(true)
    cb:SetScript("OnMouseWheel", function(_, delta) frame.ScrollBy(delta) end)
    cb:SetScript("OnClick", function()
        local c = r.key and db.chars[r.key]
        if c then c.hidden = not c.hidden or nil end
        InnSight_Refresh()
    end)
    r.check = cb

    local restedX = CHECK_W + COLS[1][2] + COLS[2][2]
    local track = row:CreateTexture(nil, "ARTWORK")
    track:SetColorTexture(1, 1, 1, 0.08)
    track:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", restedX, 3)
    track:SetSize(COLS[3][2] - 14, 2)
    local fill = row:CreateTexture(nil, "ARTWORK", nil, 1)
    fill:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.9)
    fill:SetPoint("TOPLEFT", track, "TOPLEFT")
    fill:SetHeight(2)
    r.track, r.fill = track, fill

    rows[i] = r
    return r
end

local function MaxListHeight()
    local screenH = (UIParent and UIParent:GetHeight()) or 768
    local chrome = -ROWS_Y + 8 + 16 + SETTINGS_H
    local fit = math.floor((screenH * 0.9 - chrome) / ROW_H)
    return math.max(5, fit) * ROW_H
end

function InnSight_Refresh()
    if not db then return end
    if me then Snapshot() end
    RefreshMini()
    UpdateBroker()
    if not frame or not frame:IsShown() then return end
    local curKey = CharKey()
    local list = {}
    for _, item in ipairs(SortedChars()) do
        if item.est or not db.hideMaxLevel then list[#list + 1] = item end
    end

    for i, item in ipairs(list) do
        local r, c = GetRow(i), item.c
        local isCur = item.key == curKey
        local est, cap, toFull = item.est, item.cap, item.toFull

        r[1]:SetText(DisplayName(item.key, c) .. (isCur and (" " .. GOOD .. "(online)|r") or ""))
        r[2]:SetText(DIM .. (c.level or "?") .. "|r")
        if est then
            r[3]:SetText(string.format("%d%%  " .. DIM .. "%.1f bubbles|r", math.min(100, math.floor(est / cap * 100 + 0.5)), est / c.xpMax * 20))
            r[4]:SetText(item.full and (GOOD .. "full|r") or FormatDuration(toFull))
            r.fill:SetWidth(math.max(1, r.track:GetWidth() * math.min(1, est / cap)))
            r.track:Show(); r.fill:Show()
        else
            r[3]:SetText(DIM .. "max level|r"); r[4]:SetText("")
            r.track:Hide(); r.fill:Hide()
        end
        if isCur then
            r[5]:SetText(c.resting and (GOOD .. "Online: resting|r") or (WARN .. "Online: not resting|r"))
        else
            r[5]:SetText(c.resting and (GOOD .. "Logout: inn/city|r") or (BAD .. "Logout: outside|r"))
        end
        if c.wrRank == nil then
            r[6]:SetText(DIM .. "?|r")
        else
            local max = c.wrMax or 5
            local col = c.wrRank >= max and GOOD or (c.wrRank > 0 and WARN or BAD)
            r[6]:SetText(col .. c.wrRank .. "/" .. max .. "|r")
        end
        if c.unspent == nil then
            r[7]:SetText(DIM .. "?|r")
        elseif c.unspent > 0 then
            r[7]:SetText(WARN .. c.unspent .. " unspent|r")
        else
            r[7]:SetText(DIM .. "none|r")
        end
        r.key = item.key
        r.item = item
        r.check:SetOn(not c.hidden)
        r.row:SetAlpha(c.hidden and 0.45 or 1)
        r.row:Show()
    end
    for i = #list + 1, #rows do
        rows[i].row:Hide()
    end
    local listH = math.max(1, #list) * ROW_H
    local viewH = math.min(listH, MaxListHeight())
    frame.content:SetHeight(listH)
    frame.scroll:SetHeight(viewH)
    if frame.scroll.UpdateScrollChildRect then frame.scroll:UpdateScrollChildRect() end
    local range = listH - viewH
    local bar = frame.bar
    frame.scrollRange = math.max(0, range)
    bar:SetMinMaxValues(0, frame.scrollRange)
    if range > 0 then
        bar.thumb:SetHeight(math.max(16, viewH * viewH / listH))
        bar:SetValue(math.min(bar:GetValue(), range))
        bar:Show()
    else
        bar:SetValue(0)
        bar:Hide()
    end
    frame.inset:SetHeight((HEADER_Y + 8 - ROWS_Y) + viewH + 8)
    frame:SetHeight(-ROWS_Y + viewH + 8 + 16 + SETTINGS_H)
end

function Toggle()
    if not frame then BuildFrame() end
    if frame:IsShown() then frame:Hide() else frame:Show(); InnSight_Refresh() end
end

local function ResetPositions()
    db.framePos, db.miniPos = nil, nil
    if frame then
        frame:ClearAllPoints()
        frame:SetPoint("CENTER")
    end
    if mini then
        mini:ClearAllPoints()
        mini:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -220, -40)
    end
    Print("Window positions reset.")
end

function InnSight_OnCompartmentClick()
    Toggle()
end

local function Metadata(field)
    local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    return get and get(ADDON, field)
end

local function OpenFromOptions()
    if SettingsPanel and SettingsPanel:IsShown() then
        if not pcall(HideUIPanel, SettingsPanel) then pcall(SettingsPanel.Hide, SettingsPanel) end
    end
    if InterfaceOptionsFrame and InterfaceOptionsFrame:IsShown() then pcall(HideUIPanel, InterfaceOptionsFrame) end
    if GameMenuFrame and GameMenuFrame:IsShown() then pcall(HideUIPanel, GameMenuFrame) end
    if not frame then BuildFrame() end
    frame:Show()
    InnSight_Refresh()
end

local function CreateOptionsPanel()
    local p = CreateFrame("Frame")
    p.name = "InnSight"

    local icon = p:CreateTexture(nil, "ARTWORK")
    icon:SetSize(32, 32)
    icon:SetPoint("TOPLEFT", 16, -16)
    icon:SetTexture("Interface\\AddOns\\InnSight\\InnSight")

    local title = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 1)
    title:SetText("InnSight")

    local ver = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ver:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    ver:SetText("v" .. (Metadata("Version") or "?"))

    local line = p:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 1, 1, 0.15)
    line:SetHeight(1)
    line:SetPoint("TOPLEFT", icon, "BOTTOMLEFT", 0, -10)
    line:SetPoint("RIGHT", p, "RIGHT", -16, 0)

    local notes = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    notes:SetPoint("TOPLEFT", line, "BOTTOMLEFT", 0, -12)
    notes:SetPoint("RIGHT", p, "RIGHT", -16, 0)
    notes:SetJustifyH("LEFT")
    notes:SetText(Metadata("Notes") or "")

    local btn = RedButton(p, "Open Settings", 220, 26, OpenFromOptions)
    btn:SetPoint("TOPLEFT", notes, "BOTTOMLEFT", 0, -16)

    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(p, p.name)
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(p)
    end
end

-- Which quadrants of each minimap shape are round, in the order
-- bottom-right, bottom-left, top-right, top-left. On square parts the button
-- follows the edge instead of floating inside or outside the map.
local MINIMAP_SHAPES = {
    ROUND = { true, true, true, true },
    SQUARE = { false, false, false, false },
    ["CORNER-TOPLEFT"] = { false, false, false, true },
    ["CORNER-TOPRIGHT"] = { false, false, true, false },
    ["CORNER-BOTTOMLEFT"] = { false, true, false, false },
    ["CORNER-BOTTOMRIGHT"] = { true, false, false, false },
    ["SIDE-LEFT"] = { false, true, false, true },
    ["SIDE-RIGHT"] = { true, false, true, false },
    ["SIDE-TOP"] = { false, false, true, true },
    ["SIDE-BOTTOM"] = { true, true, false, false },
    ["TRICORNER-TOPLEFT"] = { false, true, true, true },
    ["TRICORNER-TOPRIGHT"] = { true, false, true, true },
    ["TRICORNER-BOTTOMLEFT"] = { true, true, false, true },
    ["TRICORNER-BOTTOMRIGHT"] = { true, true, true, false },
}

local function MinimapOffset(angle)
    local a = math.rad(angle)
    local x, y = math.cos(a), math.sin(a)
    local q = 1
    if x < 0 then q = q + 1 end
    if y > 0 then q = q + 2 end
    local shape = SafeCall(GetMinimapShape) or "ROUND"
    local round = (MINIMAP_SHAPES[shape] or MINIMAP_SHAPES.ROUND)[q]
    local w = Minimap:GetWidth() / 2 + 5
    local h = Minimap:GetHeight() / 2 + 5
    if round then return x * w, y * h end
    local dw, dh = math.sqrt(2 * w * w) - 10, math.sqrt(2 * h * h) - 10
    return math.max(-w, math.min(x * dw, w)), math.max(-h, math.min(y * dh, h))
end

local function AddButtonHints(tt, canDrag)
    tt:AddLine("InnSight")
    tt:AddLine("Left-click: details & settings", 1, 1, 1)
    tt:AddLine("Right-click: show/hide window", 1, 1, 1)
    if canDrag then tt:AddLine("Drag: move button", 0.6, 0.6, 0.6) end
end

local broker

local function BrokerText()
    local curKey, full, nextItem = CharKey(), 0, nil
    for _, item in ipairs(SortedChars()) do
        if item.key ~= curKey and item.est and not item.c.hidden then
            if item.full then
                full = full + 1
            elseif not nextItem or item.remain < nextItem.remain then
                nextItem = item
            end
        end
    end
    if full > 0 then return GOOD .. full .. " fully rested|r" end
    if nextItem then return "next in " .. FormatDuration(nextItem.remain) end
    return DIM .. "no alts|r"
end

function UpdateBroker()
    if broker and db then broker.text = BrokerText() end
end

-- Publishes a LibDataBroker feed (Titan Panel, ElvUI, Bazooka, ...) and, when
-- LibDBIcon is loaded, lets it own the minimap button so button collectors and
-- square minimaps work. Neither library is bundled: they are used only when
-- another addon has loaded them. Returns true when LibDBIcon took the button.
local function SetupBroker()
    local stub = _G.LibStub
    local ldb = stub and stub("LibDataBroker-1.1", true)
    if not ldb then return false end
    broker = ldb:GetDataObjectByName(BROKER_NAME) or ldb:NewDataObject(BROKER_NAME, {
        type = "data source",
        label = "InnSight",
        text = "InnSight",
        icon = "Interface\\AddOns\\InnSight\\InnSight",
        OnClick = function(_, button)
            if button == "RightButton" then ToggleMini() else Toggle() end
        end,
        OnTooltipShow = function(tt)
            if tt and tt.AddLine then AddButtonHints(tt, false) end
        end,
    })
    if not broker then return false end
    UpdateBroker()
    C_Timer.NewTicker(30, UpdateBroker)

    local dbi = stub("LibDBIcon-1.0", true)
    if not dbi then return false end
    db.minimap = db.minimap or {}
    if db.minimap.minimapPos == nil then db.minimap.minimapPos = db.minimapAngle or 220 end
    db.minimap.hide = db.hideMinimap and true or false
    dbi:Register(BROKER_NAME, broker, db.minimap)
    minimapIcon = dbi
    return true
end

local function CreateMinimapButton()
    if not Minimap then return end
    local b = CreateFrame("Button", "InnSightMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local overlay = b:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetPoint("TOPLEFT")
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    local background = b:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", 7, -5)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(17, 17)
    icon:SetPoint("TOPLEFT", 7, -6)
    icon:SetTexture("Interface\\AddOns\\InnSight\\InnSight")

    local function UpdatePos()
        b:ClearAllPoints()
        b:SetPoint("CENTER", Minimap, "CENTER", MinimapOffset(db.minimapAngle or 220))
    end

    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local s = Minimap:GetEffectiveScale()
            db.minimapAngle = math.deg(math.atan2(cy / s - my, cx / s - mx))
            UpdatePos()
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then ToggleMini() else Toggle() end
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        AddButtonHints(GameTooltip, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)

    UpdatePos()
    if db.hideMinimap then b:Hide() end
end

local function LoginSummary(always)
    local curKey = CharKey()
    local within = (db.soonHours or 0) * 3600
    local full, soon, nextItem = {}, {}, nil
    for _, item in ipairs(SortedChars()) do
        if item.key ~= curKey and item.est and not item.c.hidden then
            local name = DisplayName(item.key, item.c)
            if item.full then
                full[#full + 1] = name
            elseif within > 0 and item.remain <= within then
                soon[#soon + 1] = name .. " " .. DIM .. FormatDuration(item.remain) .. "|r"
            elseif not nextItem or item.remain < nextItem.remain then
                nextItem = item
            end
        end
    end
    if #full > 0 then
        Print(GOOD .. "Fully rested:|r " .. table.concat(full, ", "))
    end
    if #soon > 0 then
        Print(WARN .. "Full within " .. db.soonHours .. "h:|r " .. table.concat(soon, ", "))
    end
    if #full == 0 and #soon == 0 and (nextItem or always) then
        if nextItem then
            Print("No alts fully rested yet. Next: " .. DisplayName(nextItem.key, nextItem.c)
                .. " in " .. FormatDuration(nextItem.remain))
        else
            Print("No alts to report.")
        end
    end
end

local lastWarn
local function LogoutWarning()
    if not db.logoutWarning or not me or IsResting() then return end
    if lastWarn and GetTime() - lastWarn < 10 then return end
    Snapshot()
    local est, cap, toFull = Estimate(me, true)
    if not est or not toFull or est >= cap - 1 then return end
    lastWarn = GetTime()
    local factor = db.outsideFactor or DEFAULT_OUTSIDE
    Print(BAD .. "You are logging out outside an inn or city.|r Rest builds at "
        .. Pct(factor) .. " speed here: full in " .. FormatDuration(toFull)
        .. " instead of " .. FormatDuration(toFull * factor) .. " in a rested area.")
    if UIErrorsFrame then
        UIErrorsFrame:AddMessage("Not in a rested area: rest will build slowly", 1, 0.42, 0.42)
    end
end

local HELP = {
    { "/is", "open details & settings" },
    { "/is list", "list all characters in chat" },
    { "/is summary", "show the rested summary" },
    { "/is scan", "rescan Well Rested and Legacy points" },
    { "/is minimap", "show/hide the minimap button" },
    { "/is remove <name> [realm]", "remove a character" },
    { "/is reset", "reset window positions" },
    { "/is help", "show this list" },
}

local function PrintHelp()
    Print("commands (/innsight works too):")
    for _, h in ipairs(HELP) do
        DEFAULT_CHAT_FRAME:AddMessage("  |cffffff00" .. h[1] .. "|r - " .. h[2])
    end
end

SLASH_INNSIGHT1, SLASH_INNSIGHT2 = "/is", "/innsight"
SlashCmdList.INNSIGHT = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()
    rest = rest or ""
    if cmd == "" or cmd == "show" then
        Toggle()
    elseif cmd == "help" or cmd == "?" then
        PrintHelp()
    elseif cmd == "list" then
        for _, item in ipairs(SortedChars()) do
            local c = item.c
            local est = item.est
            Print(string.format("%s L%s  %s  %s  WR %s",
                item.label, c.level or "?",
                est and string.format("%.1f bubbles", est / c.xpMax * 20) or "max level",
                c.resting and "inn" or "outside",
                c.wrRank and (c.wrRank .. "/" .. (c.wrMax or 5)) or "?"))
        end
    elseif cmd == "scan" then
        EnsureLegacyLoaded()
        UpdateLegacy(true)
        InnSight_Refresh()
    elseif cmd == "summary" then
        LoginSummary(true)
    elseif cmd == "minimap" then
        SetMinimapShown(db.hideMinimap)
        SyncControls()
        Print("Minimap button " .. (db.hideMinimap and "hidden" or "shown"))
    elseif cmd == "reset" then
        ResetPositions()
    elseif cmd == "remove" then
        local want = rest:lower()
        if want == "" then
            Print("Usage: /is remove <name> [realm]")
            return
        end
        local hits = {}
        for key, c in pairs(db.chars) do
            if (c.name and c.name:lower() == want) or PlainName(key, c):lower() == want or key:lower() == want then
                hits[#hits + 1] = key
            end
        end
        if #hits == 0 then
            Print("No character named '" .. rest .. "'.")
        elseif #hits > 1 then
            local names = {}
            for i, key in ipairs(hits) do names[i] = DisplayName(key, db.chars[key]) end
            Print("Several characters match, add the realm: " .. table.concat(names, ", "))
        else
            ConfirmRemove(hits[1])
        end
    else
        Print("Unknown command '" .. cmd .. "'.")
        PrintHelp()
    end
end

local VISIBILITY_EVENTS = {
    PLAYER_ENTERING_WORLD = true, GROUP_ROSTER_UPDATE = true, ZONE_CHANGED_NEW_AREA = true,
}

local ev = CreateFrame("Frame")
ev:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_LOGIN" then
        InnSightDB = InnSightDB or {}
        db = InnSightDB
        db.chars = db.chars or {}
        db.outsideFactor = db.outsideFactor or DEFAULT_OUTSIDE
        db.sortBy = db.sortBy or "time"
        if db.hideMaxLevel == nil then db.hideMaxLevel = true end
        if db.loginSummary == nil then db.loginSummary = true end
        if db.logoutWarning == nil then db.logoutWarning = true end
        db.soonHours = db.soonHours or 0
        local key, old = CharKey(), NameKey()
        if key ~= old and db.chars[old] and not db.chars[key] then
            db.chars[key], db.chars[old] = db.chars[old], nil
        end
        db.chars[key] = db.chars[key] or {}
        me = db.chars[key]
        Snapshot()
        inCombat = UnitAffectingCombat and UnitAffectingCombat("player") and true or false
        inPetBattle = C_PetBattles and SafeCall(C_PetBattles.IsInBattle) and true or false
        local ok, iconTookOver = pcall(SetupBroker)
        if not (ok and iconTookOver) then
            minimapIcon = nil
            CreateMinimapButton()
        end
        pcall(CreateOptionsPanel)
        UpdateMiniVisibility()
        C_Timer.NewTicker(60, Snapshot)
        Print("loaded. Type |cffffff00/is|r or click the minimap button.")
        EnsureLegacyLoaded()
        C_Timer.After(3, function()
            UpdateLegacy(false)
            UpdateMiniVisibility()
            InnSight_Refresh()
        end)
    elseif not me then
        return
    elseif event == "TRAIT_CONFIG_UPDATED" or event == "TRAIT_TREE_CURRENCY_INFO_UPDATED" then
        UpdateLegacy(false)
        Snapshot()
        InnSight_Refresh()
    elseif event == "GROUP_ROSTER_UPDATE" or event == "ZONE_CHANGED_NEW_AREA" then
        UpdateMiniVisibility()
    elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
        inCombat = event == "PLAYER_REGEN_DISABLED"
        UpdateMiniVisibility()
    elseif event == "PET_BATTLE_OPENING_START" or event == "PET_BATTLE_CLOSE" then
        inPetBattle = event == "PET_BATTLE_OPENING_START"
        UpdateMiniVisibility()
    elseif event == "PLAYER_CAMPING" or event == "PLAYER_QUITING" then
        LogoutWarning()
    else
        if event == "PLAYER_ENTERING_WORLD" and arg1 and db.loginSummary then
            C_Timer.After(5, function() LoginSummary(false) end)
        end
        Snapshot()
        if VISIBILITY_EVENTS[event] then UpdateMiniVisibility() end
        if event ~= "PLAYER_LOGOUT" then InnSight_Refresh() end
    end
end)

for _, e in ipairs({
    "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_XP_UPDATE", "UPDATE_EXHAUSTION",
    "PLAYER_UPDATE_RESTING", "PLAYER_LEVEL_UP", "PLAYER_LOGOUT",
    "TRAIT_CONFIG_UPDATED", "TRAIT_TREE_CURRENCY_INFO_UPDATED",
    "GROUP_ROSTER_UPDATE", "ZONE_CHANGED_NEW_AREA", "PLAYER_CAMPING", "PLAYER_QUITING",
    "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PET_BATTLE_OPENING_START", "PET_BATTLE_CLOSE",
}) do
    pcall(ev.RegisterEvent, ev, e)
end

for _, fn in ipairs({ "Logout", "Quit" }) do
    if _G[fn] then
        pcall(hooksecurefunc, fn, function() if db and me then LogoutWarning() end end)
    end
end
