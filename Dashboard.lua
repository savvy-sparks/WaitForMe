-- Wait For Me: the Dashboard's zones (the group part at the top is in UI.lua).
--
-- Home:      "You're here" (the zone or dungeon you're in), your class
--            trainer (see Trainer.lua), the zones you're partway through
--            ("Keep going"), and a card for each category: Zones, Dungeons
--            and Flight paths (see Flights.lua).
-- Zones:     every zone, grouped by continent (Kalimdor, Eastern Kingdoms...),
--            your continent first. Each card has a donut showing how much of
--            it you've done. Tiny places are folded into the zone around them,
--            and any still left with only a quest or two are listed as text.
-- Dungeons:  every dungeon, in level order.
-- A zone:    click any card to see its quests: what's in your log, what you
--            can pick up now, what you can't yet, and what you've done.
-- Only quests your race and class can do are counted; repeatable ones aren't.

local addonName, ns = ...

local UI = ns.UI

local MIN_CARD_QUESTS = 3  -- places with fewer quests are listed as text, not cards
local KEEP_GOING_MAX = 6   -- zones in "Keep going" on the home page
local CARD_MIN_WIDTH = 150 -- cards get wider to fill the row, never narrower
local CARD_HEIGHT = 74
local HERE_HEIGHT = 92
local CARD_PAD = 10       -- space inside a card, above and below its text
local GAP = 8
local DONUT = 50
local BIG_DONUT = 66
local ROW_BUTTON = 52
local HEADER_HEIGHT = 24
local CARD_COLOR = { 0.12, 0.12, 0.14, 1 } -- solid, so the donut's hole matches it
local TRACK_COLOR = { 0.24, 0.24, 0.27, 1 } -- the part of a donut not done yet
-- A round white picture the game ships; tinted, it makes the donut's ring and hole.
local CIRCLE = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
local FLAT = "Interface\\Buttons\\WHITE8X8"
local EXTRA_COLOR = "|cffb0b0b0"

local page   -- the Dashboard page (UI.lua's comparePage)
-- What's shown: category ("zones", "dungeons" or nil for home), zone (a
-- zone's quests, or nil), and which closable sections are open.
local view = { category = nil, zone = nil, open = {}, spell = nil }
local PANE_MIN = 210 -- the spell details panel on the trainer page

local function Grey(text)
    return EXTRA_COLOR .. text .. "|r"
end

local function H()
    return UI.ListHelpers
end

---------------------------------------------------------------------------
-- Counting
---------------------------------------------------------------------------

-- The game's map for a place name, and the continent it's on. The game knows
-- every map, including WoW Forever's own zones, so this asks it rather than
-- keeping a list. Worked out once.
local mapByName
local function MapsByName()
    if mapByName then
        return mapByName
    end
    mapByName = {}
    if C_Map and C_Map.GetMapInfo then
        for mapID = 1, 3000 do
            local info = C_Map.GetMapInfo(mapID)
            local old = info and info.name and mapByName[info.name]
            -- Several maps can share a name (a city and its floors); prefer the zone.
            if info and info.name and (not old or (info.mapType == 3 and old.mapType ~= 3)) then
                mapByName[info.name] = info
            end
        end
    end
    -- Small places the game has no map for: our data knows which map they're on.
    for _, zone in pairs(ns.Data and ns.Data.zones or {}) do
        if zone.name and zone.map and not mapByName[zone.name] and C_Map and C_Map.GetMapInfo then
            mapByName[zone.name] = C_Map.GetMapInfo(zone.map)
        end
    end
    return mapByName
end

local CONTINENT = 2 -- Enum.UIMapType.Continent
local function ContinentOf(info)
    for _ = 1, 10 do
        if not info then
            return nil
        end
        if info.mapType == CONTINENT then
            return info.name
        end
        info = info.parentMapID and info.parentMapID > 0 and C_Map.GetMapInfo(info.parentMapID)
    end
end

-- Every zone and dungeon with quests you can do:
--   { [name] = { name, kind, ids, total, done, log, low, high, middle } }
-- low-high is the zone's usual quest levels (a few odd ones at either end
-- are left out); middle is the typical level, for "Keep going".
local function CountZones(sets)
    local zones = {}
    for id, raw in pairs(ns.Data and ns.Data.quests or {}) do
        if (raw.kind == "zone" or raw.kind == "dungeon") and raw.group and not raw.repeatable then
            local quest = ns.QuestData.Get(id)
            if quest and ns.Compare.CanIDo(quest) then
                local zone = zones[quest.group]
                if not zone then
                    zone = { name = quest.group, kind = quest.kind, ids = {}, levels = {},
                             total = 0, done = 0, log = 0 }
                    zones[quest.group] = zone
                end
                table.insert(zone.ids, id)
                zone.total = zone.total + 1
                if sets.done[id] then
                    zone.done = zone.done + 1
                elseif sets.log[id] or sets.ready[id] then
                    zone.log = zone.log + 1
                end
                if quest.level and quest.level > 0 then
                    table.insert(zone.levels, quest.level)
                end
            end
        end
    end
    -- Fold small places into the zone they're in ("Kharanos" into "Dun Morogh"),
    -- and note each zone's continent.
    local maps = MapsByName()
    for name, zone in pairs(zones) do
        if zone.kind == "zone" then
            local info = maps[name]
            local parent = info and info.name ~= name and zones[info.name]
            if parent and parent.kind == "zone" then
                for _, id in ipairs(zone.ids) do
                    table.insert(parent.ids, id)
                end
                for _, level in ipairs(zone.levels) do
                    table.insert(parent.levels, level)
                end
                parent.total, parent.done, parent.log = parent.total + zone.total, parent.done + zone.done,
                    parent.log + zone.log
                zones[name] = nil
            else
                zone.continent = ContinentOf(info)
            end
        end
    end
    for _, zone in pairs(zones) do
        local levels = zone.levels
        table.sort(levels)
        if #levels > 0 then
            zone.low = levels[math.max(1, math.floor(#levels * 0.1))]
            zone.high = levels[math.max(1, math.ceil(#levels * 0.9))]
            zone.middle = levels[math.ceil(#levels / 2)]
        end
        zone.levels = nil
    end
    return zones
end

local function LevelText(zone)
    if not zone.low then
        return ""
    end
    return zone.low == zone.high and ("Level %d"):format(zone.low) or ("Levels %d-%d"):format(zone.low, zone.high)
end

-- In the order of the levels shown on them: the first number, then the
-- second, then by name. Places with no levels go last.
local function LevelOrder(aZone, bZone, aName, bName)
    local aLow, bLow = aZone and aZone.low or 999, bZone and bZone.low or 999
    if aLow ~= bLow then
        return aLow < bLow
    end
    local aHigh, bHigh = aZone and aZone.high or 999, bZone and bZone.high or 999
    if aHigh ~= bHigh then
        return aHigh < bHigh
    end
    return aName < bName
end

local function ByLevel(a, b)
    return LevelOrder(a, b, a.name, b.name)
end

---------------------------------------------------------------------------
-- The donut
---------------------------------------------------------------------------

-- A ring that fills clockwise from the top, with the percent in the middle.
-- It's drawn with the game's cooldown sweep (the shading on a spell that's
-- cooling down), stopped at the right spot.
local function MakeDonut(parent, size)
    local donut = CreateFrame("Frame", nil, parent)
    donut:SetSize(size, size)
    donut.ring = donut:CreateTexture(nil, "BACKGROUND")
    donut.ring:SetAllPoints()
    donut.ring:SetTexture(CIRCLE)

    -- The ring underneath is the "not done" grey; the sweep on top draws the
    -- done part in the accent color. (Done on top, so no sliver of it can
    -- peek out from behind the grey.)
    donut.sweep = CreateFrame("Cooldown", nil, donut)
    donut.sweep:SetAllPoints()
    donut.sweep:SetSwipeTexture(CIRCLE)
    donut.sweep:SetReverse(true) -- draw the elapsed part, clockwise from the top
    donut.sweep:SetDrawEdge(false)
    donut.sweep:SetDrawBling(false)
    if donut.sweep.SetHideCountdownNumbers then
        donut.sweep:SetHideCountdownNumbers(true)
    end
    if donut.sweep.SetUseCircularEdge then
        donut.sweep:SetUseCircularEdge(true)
    end

    -- The hole, above the sweep, the same color as the card.
    donut.middle = CreateFrame("Frame", nil, donut)
    donut.middle:SetAllPoints()
    donut.middle:SetFrameLevel(donut.sweep:GetFrameLevel() + 2)
    donut.hole = donut.middle:CreateTexture(nil, "ARTWORK")
    donut.hole:SetTexture(CIRCLE)
    donut.hole:SetVertexColor(unpack(CARD_COLOR))
    donut.hole:SetSize(size * 0.70, size * 0.70)
    donut.hole:SetPoint("CENTER")
    donut.text = donut.middle:CreateFontString(nil, "OVERLAY",
        size >= BIG_DONUT and "GameFontHighlight" or "GameFontHighlightSmall")
    donut.text:SetPoint("CENTER", 0, 0)

    function donut:SetFraction(fraction)
        fraction = math.max(0, math.min(1, fraction or 0))
        self.text:SetText(math.floor(fraction * 100) .. "%")
        if fraction >= 1 or fraction <= 0 then
            -- All or nothing: just the ring, in one color.
            if fraction >= 1 then
                self.ring:SetVertexColor(ns.Skin.Accent())
            else
                self.ring:SetVertexColor(unpack(TRACK_COLOR))
            end
            self.sweep:Clear()
            self.sweep:Hide()
            return
        end
        self.ring:SetVertexColor(unpack(TRACK_COLOR))
        local r, g, b = ns.Skin.Accent()
        self.sweep:SetSwipeColor(r, g, b, 1)
        self.sweep:Show()
        local length = 1000 -- seconds; stopped below, so it never actually runs
        self.sweep:SetCooldown(GetTime() - fraction * length, length)
        if self.sweep.Pause then
            self.sweep:Pause()
        end
    end
    return donut
end

---------------------------------------------------------------------------
-- Cards
---------------------------------------------------------------------------

local cards, cardCount = {}, 0

local function GetCard()
    cardCount = cardCount + 1
    local card = cards[cardCount]
    if card then
        return card
    end
    card = CreateFrame("Button", nil, page.zoneContent)
    ns.Skin.Fill(card, CARD_COLOR)
    card.border = ns.Skin.Border(card)
    card.donut = MakeDonut(card, DONUT)
    card.bigDonut = MakeDonut(card, BIG_DONUT)
    card.name = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    card.name:SetJustifyH("LEFT")
    card.name:SetWordWrap(true)
    card.count = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.count:SetJustifyH("LEFT")
    card.levels = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    card.levels:SetJustifyH("LEFT")
    card.extra = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    card.extra:SetJustifyH("LEFT")
    card.glow = card:CreateTexture(nil, "BORDER")
    card.glow:SetTexture(FLAT)
    card.glow:SetAllPoints()
    card.glow:Hide()
    card:SetScript("OnClick", function(self)
        if self.zone and self.zone.category then
            view.category = self.zone.category
            UI.RenderDashboard(true)
        elseif self.zone then
            view.zone = self.zone.name
            UI.RenderDashboard(true)
        end
    end)
    card:SetScript("OnEnter", function(self)
        if not self.zone then
            return
        end
        local r, g, b = ns.Skin.Accent()
        self.glow:SetVertexColor(r, g, b, 0.10)
        self.glow:Show()
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(self.zone.name, 1, 1, 1)
        GameTooltip:AddLine(self.zone.tip or ("%d of %d quests done, %d in your log."):format(self.zone.done,
            self.zone.total, self.zone.log), 0.8, 0.8, 0.8, true)
        GameTooltip:AddLine(self.zone.category and "Click to open it." or "Click to see its quests.", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)
    card:SetScript("OnLeave", function(self)
        self.glow:Hide()
        GameTooltip:Hide()
    end)
    cards[cardCount] = card
    return card
end

-- Fills a card for a zone. big: the wide "You're here" card (also the top of
-- a zone's own page). clickable: false on a zone's own page.
local function FillCard(card, zone, big, clickable, width)
    card.zone = clickable ~= false and zone or nil
    card:SetWidth(width)
    card:EnableMouse(clickable ~= false)
    card:SetHeight(big and HERE_HEIGHT or CARD_HEIGHT)
    local donut = big and card.bigDonut or card.donut
    card.donut:SetShown(not big)
    card.bigDonut:SetShown(big)
    donut:SetFraction(zone.total > 0 and zone.done / zone.total or 0)
    local donutSize = big and BIG_DONUT or DONUT

    -- The name goes across the top of the card, wrapping as needed.
    card.name:SetFontObject(big and "GameFontNormalLarge" or "GameFontHighlight")
    -- Wide cards have room, so their numbers and details are a size larger.
    card.count:SetFontObject(big and "GameFontHighlight" or "GameFontHighlightSmall")
    card.levels:SetFontObject(big and "GameFontDisable" or "GameFontDisableSmall")
    card.extra:SetFontObject(big and "GameFontDisable" or "GameFontDisableSmall")
    if big then
        ns.Skin.Color(card.name, "accent")
    else
        ns.Skin.Color(card.name, "text")
    end
    card.name:ClearAllPoints()
    card.name:SetPoint("TOPLEFT", 12, -CARD_PAD)
    card.name:SetWidth(width - 24)
    card.name:SetJustifyH(big and "LEFT" or "CENTER") -- wide cards read left to right
    card.name:SetMaxLines(0)
    card.name:SetText((zone.kind == "dungeon" and ns.Skin.DungeonIcon() or "") .. zone.name)
    local nameHeight = math.ceil(card.name:GetStringHeight())

    -- Below it: the donut on the left, the numbers to its right, the two
    -- centered on each other.
    local below = CARD_PAD + nameHeight + 10
    local textWidth = width - donutSize - 12 - 10 - 12
    card.count:SetWidth(textWidth)
    card.levels:SetWidth(textWidth)
    card.levels:SetWordWrap(true)
    -- Small cards: "29/43 Done", so it fits on one line; wide cards spell it out.
    card.count:SetText(zone.countText or ((big and "%d/%d Completed" or "%d/%d Done"):format(zone.done, zone.total)))
    card.levels:ClearAllPoints()
    card.levels:SetPoint("TOPLEFT", card.count, "BOTTOMLEFT", 0, -2)
    card.levels:SetText(zone.subtitle or (LevelText(zone) .. (zone.kind == "dungeon" and "  ·  dungeon" or "")))

    card.extra:SetShown(big)
    if big then
        card.extra:ClearAllPoints()
        card.extra:SetPoint("TOPLEFT", card.levels, "BOTTOMLEFT", 0, -2)
        card.extra:SetWidth(textWidth)
        card.extra:SetText(zone.breakdown or "")
    end

    -- Measured from the text, so a bigger font just makes the card taller.
    local textHeight = math.ceil(card.count:GetStringHeight() + 2 + card.levels:GetStringHeight()
        + (big and (2 + card.extra:GetStringHeight()) or 0))
    local middle = math.max(donutSize, textHeight)
    donut:ClearAllPoints()
    donut:SetPoint("TOPLEFT", 12, -(below + math.floor((middle - donutSize) / 2)))
    card.count:ClearAllPoints()
    card.count:SetPoint("TOPLEFT", donutSize + 22, -(below + math.floor((middle - textHeight) / 2)))
    local height = below + middle + CARD_PAD
    card:SetHeight(height)
    card:Show()
    return height
end

---------------------------------------------------------------------------
-- Headings and quest rows
---------------------------------------------------------------------------

local headers, headerCount = {}, 0
local rows, rowCount = {}, 0

-- A section heading. key: give one to make it open and close on click.
local function Heading(text, y, key)
    headerCount = headerCount + 1
    local header = headers[headerCount]
    if not header then
        header = CreateFrame("Button", nil, page.zoneContent)
        header:SetHeight(HEADER_HEIGHT)
        header.text = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        header.text:SetPoint("TOPLEFT", 0, -5)
        header.text:SetJustifyH("LEFT")
        header.text:SetWordWrap(true)
        header:SetScript("OnClick", function(self)
            if self.key then
                view.open[self.key] = not view.open[self.key]
                UI.RenderDashboard()
            end
        end)
        headers[headerCount] = header
    end
    header.key = key
    header:EnableMouse(key ~= nil)
    if key then
        text = ("%s[%s]|r %s"):format(ns.Skin.AccentCode(), view.open[key] and "-" or "+", text)
        ns.Skin.Color(header.text, "text")
    else
        ns.Skin.Color(header.text, "accent")
    end
    header.text:SetWidth(page.zoneContent:GetWidth())
    header.text:SetText(text)
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT", 0, -y)
    header:SetPoint("RIGHT", 0, 0)
    local height = math.max(HEADER_HEIGHT, math.ceil(header.text:GetStringHeight()) + 8)
    header:SetHeight(height)
    header:Show()
    return y + height
end

local function GetRow()
    rowCount = rowCount + 1
    local row = rows[rowCount]
    if row then
        if row.hit then
            row.hit:Hide()
        end
        return row
    end
    row = CreateFrame("Frame", nil, page.zoneContent)
    row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.text:SetPoint("TOPLEFT", 8, -3)
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(true)
    row.info = ns.Skin.Button(row, ROW_BUTTON, "Info", function(self)
        ns.Try(self.action)
    end)
    row.info:SetHeight(20)
    row.info:SetPoint("TOPRIGHT", 0, 0)
    row.add = ns.Skin.Button(row, ROW_BUTTON, "Add", function(self)
        ns.Try(self.action)
    end, "accent")
    row.add:SetHeight(20)
    row.add:SetPoint("RIGHT", row.info, "LEFT", -4, 0)
    if row.add.SetMotionScriptsWhileDisabled then
        row.add:SetMotionScriptsWhileDisabled(true) -- so "On list" can say why on hover
    end
    row.add:HookScript("OnEnter", function(self)
        if self.tip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(self.tip, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    row.add:HookScript("OnLeave", function()
        GameTooltip:Hide()
    end)
    rows[rowCount] = row
    return row
end

-- What the Info window says about you, like My list does.
local function InfoStatus(quest, standing)
    local _, classFile = UnitClass("player")
    return H().StatusMarkup(standing.state) .. " " .. H().StatusSentence(
        H().ClassColoredName(UnitName("player"), classFile), standing, quest.id, true)
end

local function QuestRow(entry, y, width)
    local quest, standing = entry.quest, entry.standing
    local row = GetRow()
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, -y)
    row:SetWidth(width)
    row.text:SetWidth(width - 8 - 2 * (ROW_BUTTON + 4))
    local text = H().StatusMarkup(standing.state) .. " " .. H().LevelTag(quest.level, quest.requiredLevel)
        .. " " .. ns.Skin.DungeonMark(quest) .. quest.name
    if standing.state == "ready" then
        text = text .. Grey("  ·  ready to turn in")
    elseif standing.state == "blocked" and standing.reason then
        text = text .. "\n" .. Grey(standing.reason)
    end
    row.text:SetText(text)
    row.add:Show()
    row.info:Show()
    row.info:SetText("Info")
    row.info:SetStyle(nil)
    row.info:Enable()

    if standing.state == "done" then
        row.add:SetText("Done")
        row.add:Disable()
        row.add.tip = nil
    elseif ns.MyList.Has(quest.id) then
        row.add:SetText("On list")
        row.add:Disable()
        row.add.tip = "It's on My list already."
    else
        row.add:SetText("Add")
        row.add:Enable()
        row.add.tip = "Add it to My list. Earlier quests you need first come along with it."
        row.add.action = function()
            ns.MyList.Add(quest.id)
            UI.RefreshTabs()
            UI.RenderDashboard()
        end
    end
    row.info.action = function()
        ns.QuestData.ShowInfo(quest.id, InfoStatus(quest, standing))
    end
    local height = math.max(22, math.ceil(row.text:GetStringHeight()) + 8)
    row:SetHeight(height)
    row:Show()
    return y + height
end

-- One flight path: found or not, its zone and levels, who the flight master
-- is, and Go (a TomTom arrow).
local FOUND_ICON = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14:14|t"
local NOT_FOUND_ICON = "|TInterface\\Minimap\\Tracking\\FlightMaster:14:14:0:0:64:64:0:64:0:64:140:140:140|t"
local function FlightRow(master, zone, y, width)
    local row = GetRow()
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, -y)
    row:SetWidth(width)
    row.text:SetWidth(width - 8 - (ROW_BUTTON + 4))
    local levels = zone and LevelText(zone) or ""
    row.text:SetText((master.known and FOUND_ICON or NOT_FOUND_ICON) .. " " .. master.zoneName
        .. Grey("  ·  " .. (levels ~= "" and (levels .. "  ·  ") or "") .. master.name
        .. (master.known and "" or "  ·  not found yet")))
    row.add:Hide()
    row.info:Show()
    row.info:SetText("Go")
    row.info:SetStyle("accent")
    local canGo = ns.QuestData.CanSetArrow()
    row.info:SetEnabled(canGo)
    row.info.action = function()
        ns.QuestData.SetArrowTo({ map = master.map, x = master.x, y = master.y },
            master.name .. " (flight master), " .. master.zoneName)
        ns.Print("TomTom arrow set: %s's flight master.", master.zoneName)
    end
    local height = math.max(22, math.ceil(row.text:GetStringHeight()) + 8)
    row:SetHeight(height)
    row:Show()
    return y + height
end

-- One trainer spell, as text: "[24] Rend (Rank 3)   1g 20s".
local function SpellRow(spell, y, width)
    local row = GetRow()
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, -y)
    row:SetWidth(width)
    row.text:SetWidth(width - 8)
    local icon = spell.icon and ("|T%s:16:16:0:0|t "):format(tostring(spell.icon)) or ""
    row.text:SetText(H().LevelTag(spell.level) .. " " .. icon .. ns.Trainer.SpellName(spell)
        .. Grey("   " .. ns.Trainer.Money(spell.cost)))
    row.add:Hide()
    row.info:Hide()
    local height = math.max(20, math.ceil(row.text:GetStringHeight()) + 6)
    row:SetHeight(height)

    -- The whole row can be hovered (tooltip) and clicked (details on the right).
    if not row.hit then
        row.hit = CreateFrame("Button", nil, row)
        row.hit:SetAllPoints()
        row.hit.selected = row.hit:CreateTexture(nil, "BACKGROUND")
        row.hit.selected:SetTexture(FLAT)
        row.hit.selected:SetAllPoints()
        local glow = row.hit:CreateTexture(nil, "HIGHLIGHT")
        glow:SetTexture(FLAT)
        glow:SetAllPoints()
        glow:SetVertexColor(1, 1, 1, 0.06)
        row.hit:SetScript("OnEnter", function(self)
            UI.SpellTooltip(self, self.spell)
        end)
        row.hit:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)
        row.hit:SetScript("OnClick", function(self)
            view.spell = ns.Trainer.Key(self.spell)
            UI.RenderDashboard()
        end)
    end
    row.hit.spell = spell
    local r, g, b = ns.Skin.Accent()
    row.hit.selected:SetVertexColor(r, g, b, view.spell == ns.Trainer.Key(spell) and 0.18 or 0)
    row.hit:Show()
    row:Show()
    return y + height
end

-- What a spell needs, as a sentence: learned, ready, or the level to come back at.
local function SpellStatus(spell)
    local level = UnitLevel("player")
    if spell.known then
        return "|cff40c040Learned|r"
    elseif (spell.level or 0) <= level then
        return ns.Skin.AccentCode() .. "Ready to learn now|r"
    end
    local wait = spell.level - level
    return ("Learn at level %d %s"):format(spell.level,
        Grey(("(%d level%s to go)"):format(wait, wait == 1 and "" or "s")))
end

-- Hovering a spell: the game's own tooltip for it when we know the spell,
-- plus when you can learn it and what it costs.
function UI.SpellTooltip(owner, spell)
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    if spell.spellID and GameTooltip.SetSpellByID then
        GameTooltip:SetSpellByID(spell.spellID)
    else
        GameTooltip:SetText(ns.Trainer.SpellName(spell), 1, 1, 1)
        local description = ns.Trainer.Description(spell)
        if description then
            GameTooltip:AddLine(description, 1, 0.82, 0, true)
        end
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(SpellStatus(spell), 1, 1, 1)
    GameTooltip:AddLine("Costs " .. ns.Trainer.Money(spell.cost), 1, 1, 1)
    GameTooltip:AddLine("Click to see details on the right.", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

-- Finds the selected spell in this character's saved list.
local function SelectedSpell(summary)
    if not view.spell then
        return nil
    end
    for _, spell in ipairs(summary.ready) do
        if ns.Trainer.Key(spell) == view.spell then
            return spell
        end
    end
    for _, group in ipairs(summary.later) do
        for _, spell in ipairs(group.spells) do
            if ns.Trainer.Key(spell) == view.spell then
                return spell
            end
        end
    end
    return nil
end

-- Fills the details panel on the right of the trainer page.
local function ShowSpellDetails(spell)
    local pane = page.spellPane
    local width = pane:GetWidth() - 28
    pane.name:ClearAllPoints()
    pane.name:SetPoint("TOPLEFT", spell and spell.icon and 62 or 14, -16)
    if not spell then
        pane.icon:Hide()
        pane.name:SetWidth(width)
        pane.name:SetText(Grey("Click a spell to see what it does."))
        pane.sub:SetText("")
        pane.status:SetText("")
        pane.cost:SetText("")
        pane.divider:Hide()
        pane.description:SetText(Grey("Hovering a spell shows its tooltip too."))
        pane.description:SetWidth(width)
        return
    end
    pane.icon:SetShown(spell.icon ~= nil)
    if spell.icon then
        pane.icon:SetTexture(spell.icon)
    end
    pane.name:SetWidth(width - (spell.icon and 48 or 0))
    pane.name:SetText(ns.Trainer.SpellName(spell))
    local sub = {}
    if spell.school and spell.school ~= "" then
        table.insert(sub, spell.school)
    end
    table.insert(sub, spell.level and spell.level > 0 and ("Level %d"):format(spell.level) or "Level unknown")
    pane.sub:SetText(Grey(table.concat(sub, "  ·  ")))
    pane.status:SetText(SpellStatus(spell))
    pane.cost:SetText("Costs " .. ns.Trainer.Money(spell.cost))
    pane.divider:Show()
    pane.description:SetWidth(width)
    local description = ns.Trainer.Description(spell)
    if description then
        pane.description:SetText(description)
    else
        pane.description:SetText(Grey("No description yet. Open your class trainer again to fill it in."))
        -- The game may still be loading the spell's text. Try again when it's ready.
        if spell.spellID and Spell and Spell.CreateFromSpellID then
            local key = ns.Trainer.Key(spell)
            Spell:CreateFromSpellID(spell.spellID):ContinueOnSpellLoad(function()
                if view.spell == key and page.spellPane:IsVisible() then
                    ShowSpellDetails(spell)
                end
            end)
        end
    end
end

-- The trainer card: a donut of the spells up to your level you've learned.
local function TrainerCard()
    local summary = ns.Trainer.Summary()
    local className = UnitClass("player")
    local card = { name = (className or "Class") .. " Trainer", category = "trainer", kind = "category",
                   done = summary.learned, total = math.max(1, summary.total), log = 0 }
    if not ns.Trainer.HasVisited() then
        card.done, card.total = 0, 1
        card.countText = "Not visited yet"
        card.subtitle = "Visit your class trainer once"
        card.breakdown = "Then Wait For Me knows your spells and what's coming."
        card.tip = "Open your class trainer once, so Wait For Me can see your spells."
        return card
    end
    local nextUp = summary.later[1]
    card.countText = #summary.ready > 0
        and ("%d ready to learn  ·  %s"):format(#summary.ready, ns.Trainer.Money(summary.readyCost))
        or "Nothing to learn right now"
    card.subtitle = nextUp and ("Next: level %d, %d new"):format(nextUp.level, #nextUp.spells) or "Nothing more coming"
    card.breakdown = "Click to see what's coming at each level."
    card.tip = ("%d of %d spells up to your level learned."):format(summary.learned, summary.total)
    return card
end

-- The trainer page: what you can learn now, then each later level.
local function RenderTrainer(width)
    local y = 0
    if not ns.Trainer.HasVisited() then
        return Heading(Grey("Open your class trainer once, so Wait For Me can see your spells. "
            .. "After that, this shows what you can learn now and what's coming at each level."), y)
    end
    local summary = ns.Trainer.Summary()
    -- Start with the first spell picked, so the details panel isn't empty.
    if not SelectedSpell(summary) then
        local first = summary.ready[1] or (summary.later[1] and summary.later[1].spells[1])
        view.spell = first and ns.Trainer.Key(first) or nil
    end
    y = Heading(("Ready to Learn Now (%d)  ·  %s"):format(#summary.ready, ns.Trainer.Money(summary.readyCost)), y)
    if #summary.ready == 0 then
        y = Heading(Grey("    Nothing right now."), y)
    end
    for _, spell in ipairs(summary.ready) do
        y = SpellRow(spell, y, width)
    end
    for i, group in ipairs(summary.later) do
        local key = "trainer:" .. group.level
        if view.open[key] == nil then
            view.open[key] = i <= 3 -- the next three levels start open
        end
        local title = ("Level %d  ·  %d New  ·  %s"):format(group.level, #group.spells, ns.Trainer.Money(group.cost))
        y = Heading(title, y + 4, key)
        if view.open[key] then
            for _, spell in ipairs(group.spells) do
                y = SpellRow(spell, y, width)
            end
        end
    end
    y = Heading(Grey("Updated each time you open your class trainer."), y + 6)
    ShowSpellDetails(SelectedSpell(summary))
    return y
end

-- "Open any flight master's map in Kalimdor once...", with a Go button that
-- points TomTom at the nearest flight master there.
local function FlightHintRow(continent, list, y, width)
    local row = GetRow()
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, -y)
    row:SetWidth(width)
    row.text:SetWidth(width - 8 - (ROW_BUTTON + 4))
    row.text:SetText(Grey(("Open any flight master's map in %s once to fill these in. "
        .. "Go points you to the nearest one."):format(continent)))
    row.add:Hide()
    row.info:Show()
    row.info:SetText("Go")
    row.info:SetStyle("accent")
    row.info:SetEnabled(ns.QuestData.CanSetArrow())
    row.info.action = function()
        local places = {}
        for _, master in ipairs(list) do
            table.insert(places, { area = master.area, x = master.x, y = master.y,
                                   label = master.name .. " (flight master), " .. master.zoneName })
        end
        local place = ns.QuestData.NearestPlace(places)
        if place and ns.QuestData.SetArrowTo(place, place.label) then
            ns.Print("TomTom arrow set: %s.", place.label)
        end
    end
    local height = math.max(22, math.ceil(row.text:GetStringHeight()) + 8)
    row:SetHeight(height)
    row:Show()
    return y + height
end

-- Flight paths: grouped by continent like zones, yours first.
local function RenderFlights(zones, width)
    local y = 0
    local found, total = ns.Flights.Count()
    if not ns.Flights.HasSynced() then
        y = Heading(Grey("Talk to any flight master once, so Wait For Me can see which flight paths "
            .. "you already have."), y)
    end
    if not ns.QuestData.CanSetArrow() then
        y = Heading(Grey("Install TomTom to use Go."), y)
    end
    y = Heading(("%d/%d Found"):format(found, total), y)

    local byContinent, names = {}, {}
    for _, master in ipairs(ns.Flights.List()) do
        local continent = master.continent or "Other Places"
        if not byContinent[continent] then
            byContinent[continent] = {}
            table.insert(names, continent)
        end
        table.insert(byContinent[continent], master)
    end
    local here = MapsByName()[GetRealZoneText() or ""]
    local mine = ContinentOf(here)
    table.sort(names, function(a, b)
        if (a == mine) ~= (b == mine) then
            return a == mine
        end
        return a < b
    end)
    for _, continent in ipairs(names) do
        local list = byContinent[continent]
        table.sort(list, function(a, b)
            if a.zoneName == b.zoneName then
                return a.name < b.name
            end
            return LevelOrder(zones[a.zoneName], zones[b.zoneName], a.zoneName, b.zoneName)
        end)
        local foundHere = 0
        for _, master in ipairs(list) do
            foundHere = foundHere + (master.known and 1 or 0)
        end
        local key = "flights:" .. continent
        if view.open[key] == nil then
            view.open[key] = true
        end
        y = Heading(("%s (%d/%d Found)"):format(continent, foundHere, #list), y + 4, key)
        if view.open[key] then
            if foundHere == 0 then
                y = FlightHintRow(continent, list, y, width)
            end
            for _, master in ipairs(list) do
                y = FlightRow(master, zones[master.zoneName], y, width)
            end
        end
    end
    return y
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

local function HideUnused()
    for i = cardCount + 1, #cards do
        cards[i]:Hide()
    end
    for i = headerCount + 1, #headers do
        headers[i]:Hide()
    end
    for i = rowCount + 1, #rows do
        rows[i]:Hide()
    end
end

local function Breakdown(zone, sets)
    local canDo, notYet = 0, 0
    for _, id in ipairs(zone.ids) do
        if not (sets.done[id] or sets.log[id] or sets.ready[id]) then
            local state = ns.Compare.MyStanding(ns.QuestData.Get(id), sets).state
            if state == "available" then
                canDo = canDo + 1
            else
                notYet = notYet + 1
            end
        end
    end
    return ("%d in your log  ·  %d to pick up  ·  %d can't be picked up yet"):format(zone.log, canDo, notYet)
end

-- Lays cards out in rows that fill the width. Returns the new y.
local function CardGrid(list, y, width)
    local columns = math.max(1, math.floor((width + GAP) / (CARD_MIN_WIDTH + GAP)))
    local cardWidth = (width - (columns - 1) * GAP) / columns
    -- Every card in the grid is as tall as the tallest one, so they line up.
    local cards, tallest = {}, 0
    for _, zone in ipairs(list) do
        local card = GetCard()
        tallest = math.max(tallest, FillCard(card, zone, false, true, cardWidth))
        table.insert(cards, card)
    end
    for i, card in ipairs(cards) do
        local col, row = (i - 1) % columns, math.floor((i - 1) / columns)
        card:SetHeight(tallest)
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", col * (cardWidth + GAP), -(y + row * (tallest + GAP)))
    end
    if #cards > 0 then
        y = y + math.ceil(#cards / columns) * (tallest + GAP)
    end
    return y
end

-- The zone (or dungeon) you're standing in, if it has quests you can do.
local function HereZone(zones)
    local here = GetRealZoneText()
    return here and zones[here]
end

local function HereCard(here, sets, y, width)
    y = Heading("You're Here", y)
    here.breakdown = Breakdown(here, sets)
    local card = GetCard()
    local height = FillCard(card, here, true, true, width)
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", 0, -y)
    return y + height + 10
end

-- Adds up a kind of place for its category card.
local function CategoryCard(name, category, zones, kind)
    local card = { name = name, category = category, kind = "category", done = 0, total = 0, log = 0 }
    local count = 0
    for _, zone in pairs(zones) do
        if zone.kind == kind then
            card.done, card.total, card.log = card.done + zone.done, card.total + zone.total, card.log + zone.log
            count = count + 1
        end
    end
    card.subtitle = ("%d %s"):format(count, kind == "dungeon" and "dungeons" or "zones")
    return card
end

-- Home: where you are, what you're partway through, and the categories.
local function RenderHome(zones, sets, width)
    local y = 0
    local here = HereZone(zones)
    if here then
        y = HereCard(here, sets, y, width)
    end

    -- Your class trainer: what's ready and what's next.
    y = Heading("Your Class Trainer", y)
    local trainerCard = GetCard()
    local trainerHeight = FillCard(trainerCard, TrainerCard(), true, true, width)
    trainerCard:ClearAllPoints()
    trainerCard:SetPoint("TOPLEFT", 0, -y)
    y = y + trainerHeight + 10

    -- Keep going: zones you've started and not finished, nearest your level first.
    local level = UnitLevel("player")
    local going = {}
    for _, zone in pairs(zones) do
        if zone.kind == "zone" and zone ~= here and zone.total >= MIN_CARD_QUESTS
            and (zone.done > 0 or zone.log > 0) and zone.done < zone.total then
            table.insert(going, zone)
        end
    end
    table.sort(going, function(a, b)
        local aGap, bGap = math.abs((a.middle or 0) - level), math.abs((b.middle or 0) - level)
        if aGap ~= bGap then
            return aGap < bGap
        end
        return a.name < b.name
    end)
    for i = #going, KEEP_GOING_MAX + 1, -1 do
        going[i] = nil
    end
    if #going > 0 then
        y = Heading("Keep Going", y)
        y = CardGrid(going, y, width) + 4
    end

    y = Heading("Browse", y)
    local browse = { CategoryCard("Zones", "zones", zones, "zone"),
                     CategoryCard("Dungeons", "dungeons", zones, "dungeon") }
    local found, total = ns.Flights.Count()
    if total > 0 then
        local side = UnitFactionGroup("player") == "Horde" and "Horde" or "Alliance"
        table.insert(browse, { name = "Flight Paths", category = "flights", kind = "category",
                               done = found, total = total, log = 0,
                               countText = ("%d/%d Found"):format(found, total),
                               subtitle = side .. " and neutral",
                               tip = ("%d of %d flight paths found."):format(found, total) })
    end
    y = CardGrid(browse, y, width)
    y = Heading(Grey(("You've completed %d quests in all."):format(#ns.GetCompletedQuestIDs())), y + 6)
    return y
end

-- Places with too few quests for a card, as one line of text.
local function SmallPlaces(list, y)
    if #list == 0 then
        return y
    end
    local parts = {}
    for _, zone in ipairs(list) do
        table.insert(parts, ("%s %d/%d"):format(zone.name, zone.done, zone.total))
    end
    return Heading(Grey("Smaller places: " .. table.concat(parts, "  ·  ")), y)
end

-- Zones: grouped by continent, yours first; or every dungeon in level order.
local function RenderCategory(zones, width)
    local y = 0
    if view.category == "dungeons" then
        local list = {}
        for _, zone in pairs(zones) do
            if zone.kind == "dungeon" then
                table.insert(list, zone)
            end
        end
        table.sort(list, ByLevel)
        y = Heading(("Dungeons (%d)"):format(#list), y)
        return CardGrid(list, y, width)
    end

    local byContinent, names = {}, {}
    for _, zone in pairs(zones) do
        if zone.kind == "zone" then
            local continent = zone.continent or "Other Places"
            if not byContinent[continent] then
                byContinent[continent] = { cards = {}, small = {} }
                table.insert(names, continent)
            end
            local group = byContinent[continent]
            table.insert(zone.total >= MIN_CARD_QUESTS and group.cards or group.small, zone)
        end
    end
    local hereInfo = MapsByName()[GetRealZoneText() or ""]
    local mine = ContinentOf(hereInfo)
    table.sort(names, function(a, b)
        if (a == mine) ~= (b == mine) then
            return a == mine
        end
        if (a == "Other Places") ~= (b == "Other Places") then
            return b == "Other Places"
        end
        return a < b
    end)
    for _, continent in ipairs(names) do
        local group = byContinent[continent]
        table.sort(group.cards, ByLevel)
        table.sort(group.small, ByLevel)
        local key = "continent:" .. continent
        if view.open[key] == nil then
            view.open[key] = true -- open to start with
        end
        y = Heading(("%s (%d)"):format(continent, #group.cards + #group.small), y, key)
        if view.open[key] then
            y = CardGrid(group.cards, y, width)
            y = SmallPlaces(group.small, y) + 6
        end
    end
    return y
end

local function SortQuests(list)
    local highFirst = WaitForMeDB and WaitForMeDB.dashboardHighFirst
    table.sort(list, function(a, b)
        local aLevel, bLevel = a.quest.level or 0, b.quest.level or 0
        if aLevel ~= bLevel then
            if highFirst then
                return aLevel > bLevel
            end
            return aLevel < bLevel
        end
        return a.quest.name < b.quest.name
    end)
end

local function RenderOneZone(zone, sets, width)
    local y = 0
    zone.breakdown = Breakdown(zone, sets)
    local card = GetCard()
    local height = FillCard(card, zone, true, false, width)
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", 0, -y)
    y = y + height + 8

    local groups = { log = {}, available = {}, blocked = {}, done = {} }
    for _, id in ipairs(zone.ids) do
        local quest = ns.QuestData.Get(id)
        local standing = ns.Compare.MyStanding(quest, sets)
        local key = (standing.state == "ready" or standing.state == "log") and "log" or standing.state
        table.insert(groups[key] or groups.blocked, { quest = quest, standing = standing })
    end
    local sections = {
        { key = "log", title = "In Your Quest Log" },
        { key = "available", title = "Can Pick Up Now" },
        { key = "blocked", title = "Can't Pick Up Yet", closable = true },
        { key = "done", title = "Completed", closable = true },
    }
    for _, section in ipairs(sections) do
        local list = groups[section.key]
        SortQuests(list)
        local title = ("%s (%d)"):format(section.title, #list)
        local openKey = section.closable and ("zone:" .. section.key) or nil
        y = Heading(title, y + 4, openKey)
        if not openKey or view.open[openKey] then
            if #list == 0 then
                y = Heading(Grey("    None."), y)
            end
            for _, entry in ipairs(list) do
                y = QuestRow(entry, y, width)
            end
        end
    end
    return y
end

-- Redraws the zones, if the Dashboard is open. resetScroll: back to the top.
function UI.RenderDashboard(resetScroll)
    if not (page and page:IsVisible()) then
        return
    end
    cardCount, headerCount, rowCount = 0, 0, 0
    -- The trainer page has a details panel on the right; the list gets narrower.
    local showPane = view.category == "trainer" and not view.zone and ns.Trainer.HasVisited()
    local paneWidth = math.max(PANE_MIN, math.floor(page:GetWidth() * 0.4))
    page.spellPane:SetWidth(paneWidth)
    page.spellPane:SetShown(showPane)
    page.zoneScroll:SetPoint("BOTTOMRIGHT", showPane and -(16 + paneWidth + 24) or -26, 12)
    local sets = ns.Compare.MyQuestSets()
    local zones = CountZones(sets)
    local width = math.floor(page.zoneScroll:GetWidth())
    if width < 100 then
        -- The window has only just opened and hasn't been measured yet.
        C_Timer.After(0, function()
            ns.Try(UI.RenderDashboard, resetScroll)
        end)
        return
    end
    page.zoneContent:SetWidth(width)

    local zone = view.zone and zones[view.zone]
    if view.zone and not zone then
        view.zone = nil -- that zone has nothing you can do any more
    end
    local deeper = zone ~= nil or view.category ~= nil
    page.back:SetShown(deeper)
    if deeper then
        local backTo = (zone and view.category == "zones" and "Zones")
            or (zone and view.category == "dungeons" and "Dungeons") or "Dashboard"
        page.back:SetText("Back to " .. backTo)
        page.back:SetWidth(page.back:GetTextWidth() + 24)
    end
    page.sort:SetShown(zone ~= nil)
    page.sort:SetText(WaitForMeDB.dashboardHighFirst and "Sort: highest level first" or "Sort: lowest level first")
    page.zoneScroll:SetPoint("TOPLEFT", 16, -(page.zonesTop + (deeper and 28 or 0)))

    local y
    if zone then
        y = RenderOneZone(zone, sets, width)
    elseif view.category == "trainer" then
        y = RenderTrainer(width)
    elseif view.category == "flights" then
        y = RenderFlights(zones, width)
    elseif view.category then
        y = RenderCategory(zones, width)
    else
        y = RenderHome(zones, sets, width)
    end
    HideUnused()
    page.zoneContent:SetHeight(math.max(1, y))
    if resetScroll then
        page.zoneScroll:SetVerticalScroll(0)
    end
end

-- Where the zones start, under the group part (UI.lua calls this when the
-- group part changes size).
function UI.PlaceDashboard(top)
    page.zonesTop = top
    page.back:ClearAllPoints()
    page.back:SetPoint("TOPLEFT", 16, -top)
    page.sort:ClearAllPoints()
    page.sort:SetPoint("TOPRIGHT", -26, -top)
    page.zoneScroll:SetPoint("TOPLEFT", 16, -(top + ((view.zone or view.category) and 28 or 0)))
end

-- Builds the zones part of the Dashboard page (called from UI.lua).
function UI.BuildDashboard(dashboard)
    page = dashboard
    page.zonesTop = 120
    page.zoneScroll = ns.Skin.ScrollFrame(page)
    page.zoneScroll:SetPoint("TOPLEFT", 16, -page.zonesTop)
    page.zoneScroll:SetPoint("BOTTOMRIGHT", -26, 12)
    page.zoneContent = page.zoneScroll.content

    -- Back: from a zone to its category (or home), from a category to home.
    page.back = ns.Skin.Button(page, 130, "Back to Dashboard", function()
        if view.zone then
            view.zone = nil
        else
            view.category = nil
        end
        view.spell = nil
        UI.RenderDashboard(true)
    end)
    page.back:SetHeight(20)
    page.back:Hide()

    page.sort = ns.Skin.Button(page, 160, "Sort: lowest level first", function()
        WaitForMeDB.dashboardHighFirst = not WaitForMeDB.dashboardHighFirst or nil
        UI.RenderDashboard()
    end)
    page.sort:SetHeight(20)
    page.sort:Hide()

    -- Spell details, on the right of the trainer page.
    local pane = CreateFrame("Frame", nil, page)
    pane:SetPoint("TOPLEFT", page.zoneScroll, "TOPRIGHT", 24, 0)
    pane:SetPoint("BOTTOMRIGHT", -16, 12)
    ns.Skin.Fill(pane, CARD_COLOR)
    ns.Skin.Border(pane)
    pane.icon = pane:CreateTexture(nil, "ARTWORK")
    pane.icon:SetSize(40, 40)
    pane.icon:SetPoint("TOPLEFT", 14, -14)
    pane.name = pane:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    pane.name:SetPoint("TOPLEFT", 14, -14)
    pane.name:SetJustifyH("LEFT")
    pane.name:SetWordWrap(true)
    pane.sub = pane:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pane.sub:SetPoint("TOPLEFT", pane.name, "BOTTOMLEFT", 0, -4)
    pane.sub:SetJustifyH("LEFT")
    pane.status = pane:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    pane.status:SetPoint("TOPLEFT", 14, -66)
    pane.status:SetJustifyH("LEFT")
    pane.cost = pane:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    pane.cost:SetPoint("TOPLEFT", pane.status, "BOTTOMLEFT", 0, -6)
    pane.cost:SetJustifyH("LEFT")
    pane.divider = ns.Skin.Divider(pane, 112, 14, 14)
    pane.description = pane:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    pane.description:SetPoint("TOPLEFT", 14, -124)
    pane.description:SetJustifyH("LEFT")
    pane.description:SetWordWrap(true)
    pane.description:SetSpacing(2)
    pane:Hide()
    page.spellPane = pane

    -- Closing the window or switching tabs goes back to the home page.
    page:HookScript("OnHide", function()
        view.zone, view.category, view.spell = nil, nil, nil
    end)
    -- A wider or narrower window fits a different number of cards per row.
    page.zoneScroll:HookScript("OnSizeChanged", function()
        if page:IsVisible() then
            ns.Try(UI.RenderDashboard)
        end
    end)
end
