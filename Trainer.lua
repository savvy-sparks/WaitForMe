-- Wait For Me: your class trainer. What you can learn now, what's coming at
-- later levels and what it costs, so a trip to the trainer is never wasted.
--
-- The game only tells addons a trainer's spells while the trainer window is
-- open, so each time you open your class trainer we note everything on it
-- (including spells for later levels), saved per character. Until you've
-- visited once, we don't know your spells yet.
--
-- On level-up, chat says what's new at your trainer (only when there's
-- something to learn).

local addonName, ns = ...

local Trainer = {}
ns.Trainer = Trainer

local FILTERS = { "available", "unavailable", "used" }

local function CharacterKey()
    return (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

-- This character's saved trainer spells:
--   { spells = { [key] = { name, rank, level, cost, known } }, visited = time }
local function Saved()
    WaitForMeDB.trainer = WaitForMeDB.trainer or {}
    local key = CharacterKey()
    WaitForMeDB.trainer[key] = WaitForMeDB.trainer[key] or { spells = {} }
    return WaitForMeDB.trainer[key]
end

function Trainer.HasVisited()
    return Saved().visited ~= nil
end

-- "1g 20s" with coin icons.
function Trainer.Money(copper)
    if GetCoinTextureString then
        return GetCoinTextureString(copper or 0)
    end
    return ("%.2fg"):format((copper or 0) / 10000)
end

-- The spells, sorted by level then name:
--   ready  - learnable now (your level or below, not learned)
--   later  - for higher levels: { { level, spells = {...} }, ... }
--   learned, total - for the donut (spells up to your level)
--   readyCost
function Trainer.Summary()
    local level = UnitLevel("player")
    local summary = { ready = {}, later = {}, learned = 0, total = 0, readyCost = 0 }
    local byLevel = {}
    for _, spell in pairs(Saved().spells) do
        local need = spell.level or 0
        if need <= level then
            summary.total = summary.total + 1
            if spell.known then
                summary.learned = summary.learned + 1
            else
                table.insert(summary.ready, spell)
                summary.readyCost = summary.readyCost + (spell.cost or 0)
            end
        elseif not spell.known then
            byLevel[need] = byLevel[need] or { level = need, spells = {}, cost = 0 }
            table.insert(byLevel[need].spells, spell)
            byLevel[need].cost = byLevel[need].cost + (spell.cost or 0)
        end
    end
    local function ByName(a, b)
        if (a.level or 0) ~= (b.level or 0) then
            return (a.level or 0) < (b.level or 0)
        end
        return a.name < b.name
    end
    table.sort(summary.ready, ByName)
    for _, group in pairs(byLevel) do
        table.sort(group.spells, ByName)
        table.insert(summary.later, group)
    end
    table.sort(summary.later, function(a, b)
        return a.level < b.level
    end)
    return summary
end

-- A key that stays the same between visits, for remembering a selection.
function Trainer.Key(spell)
    return spell.name .. "|" .. (spell.rank or "") .. "|" .. (spell.level or 0)
end

-- What a spell does, from the trainer or the game's spell data.
function Trainer.Description(spell)
    local text = spell.description
    if (not text or text == "") and spell.spellID then
        if C_Spell and C_Spell.GetSpellDescription then
            text = C_Spell.GetSpellDescription(spell.spellID)
        elseif GetSpellDescription then
            text = GetSpellDescription(spell.spellID)
        end
    end
    return text ~= "" and text or nil
end

-- "Rend (Rank 3)"
function Trainer.SpellName(spell)
    return spell.rank and spell.rank ~= "" and ("%s (%s)"):format(spell.name, spell.rank) or spell.name
end

---------------------------------------------------------------------------
-- Reading the trainer
---------------------------------------------------------------------------

local CATEGORIES = { available = true, unavailable = true, used = true, header = true }

-- One line of the trainer's list as { name, rank, category, level, cost }.
-- Game versions return these in two orders:
--   older: name, rank, category, icon, level
--   newer: name, category, icon, level (no rank)
-- so we look at which slot holds "used"/"available"/... to tell them apart.
-- The spell's ID, read from a hidden tooltip, so we can show its full
-- tooltip later, away from the trainer.
local scanTip
local function ServiceSpellID(i)
    if not (GameTooltip and GameTooltip.SetTrainerService and GameTooltip.GetSpell) then
        return nil
    end
    scanTip = scanTip or CreateFrame("GameTooltip", "WaitForMeTrainerScan", nil, "GameTooltipTemplate")
    scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
    local ok, spellID = pcall(function()
        scanTip:SetTrainerService(i)
        return select(2, scanTip:GetSpell())
    end)
    scanTip:Hide()
    return ok and type(spellID) == "number" and spellID or nil
end

local function ServiceInfo(i)
    local a, b, c, d, e = GetTrainerServiceInfo(i)
    local service = { name = a }
    if CATEGORIES[b] then
        service.category, service.icon, service.level = b, c, d
    else
        service.rank, service.category, service.icon, service.level = b, c, d, e
    end
    if type(service.level) ~= "number" or service.level <= 0 then
        local req = GetTrainerServiceLevelReq and GetTrainerServiceLevelReq(i)
        service.level = type(req) == "number" and req or 0
    end
    if service.rank == "" then
        service.rank = nil
    end
    service.cost = GetTrainerServiceCost and GetTrainerServiceCost(i) or 0
    return service
end

-- The names of your spellbook tabs ("Fire", "Frost", "Affliction"...), not
-- counting General. A class trainer sorts its spells under the same names.
local function MySpellTabs()
    local tabs = {}
    if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and C_SpellBook.GetSpellBookSkillLineInfo then
        for i = 2, C_SpellBook.GetNumSpellBookSkillLines() do
            local info = C_SpellBook.GetSpellBookSkillLineInfo(i)
            if info and info.name then
                tabs[info.name] = true
            end
        end
    elseif GetNumSpellTabs and GetSpellTabInfo then
        for i = 2, GetNumSpellTabs() do
            local name = GetSpellTabInfo(i)
            if name then
                tabs[name] = true
            end
        end
    end
    return tabs
end

-- True if the trainer you're talking to is your class's trainer (not a
-- profession, riding or weapon trainer). NPCs often have the wrong class
-- behind the scenes, so we also check whether the trainer's spells are
-- sorted under your own spellbook tabs. Also returns a reason, for
-- /wfm trainer.
local function IsMyClassTrainer()
    if IsTradeskillTrainer and IsTradeskillTrainer() then
        return false, "a profession trainer"
    end
    local _, npcClass = UnitClass("npc")
    local _, myClass = UnitClass("player")
    if npcClass and npcClass == myClass then
        return true, "same class as you"
    end
    local tabs = MySpellTabs()
    for i = 1, GetNumTrainerServices() do
        local service = ServiceInfo(i)
        if service.category == "header" and service.name and tabs[service.name] then
            return true, "teaches " .. service.name
        end
        local line = GetTrainerServiceSkillLine and GetTrainerServiceSkillLine(i)
        if line and tabs[line] then
            return true, "teaches " .. line
        end
    end
    return false, "doesn't teach your class's spells"
end

local reading = false
local lastRead = 0
local lastCheck -- what happened at the last trainer, for /wfm trainer

-- Notes every spell the trainer has. The trainer window can hide spells for
-- later levels or ones you know, so we show all of them for a moment, read
-- the list, and put your filter choices back.
local function ReadTrainer()
    if reading or not (GetNumTrainerServices and GetTrainerServiceInfo) then
        return
    end
    reading = true
    local before = {}
    if GetTrainerServiceTypeFilter and SetTrainerServiceTypeFilter then
        for _, filter in ipairs(FILTERS) do
            before[filter] = GetTrainerServiceTypeFilter(filter) and true or false
            if not before[filter] then
                SetTrainerServiceTypeFilter(filter, true)
            end
        end
    end

    local mine, reason = IsMyClassTrainer()
    local spells, count = {}, 0
    if mine then
        for i = 1, GetNumTrainerServices() do
            local service = ServiceInfo(i)
            if service.name and service.category ~= "header" then
                local description = GetTrainerServiceDescription and GetTrainerServiceDescription(i)
                spells[service.name .. "|" .. (service.rank or "") .. "|" .. service.level] = {
                    name = service.name, rank = service.rank, level = service.level,
                    cost = service.cost, known = service.category == "used",
                    icon = service.icon, spellID = ServiceSpellID(i),
                    school = GetTrainerServiceSkillLine and GetTrainerServiceSkillLine(i) or nil,
                    description = description ~= "" and description or nil,
                }
                count = count + 1
            end
        end
    end

    for filter, wasOn in pairs(before) do
        if not wasOn then
            SetTrainerServiceTypeFilter(filter, false)
        end
    end
    reading = false
    lastRead = GetTime()
    lastCheck = ("%s: %s, %d spells read."):format(UnitName("npc") or "This trainer",
        mine and ("your class trainer (" .. reason .. ")") or ("not your class trainer (" .. reason .. ")"),
        count)

    if count > 0 then
        local saved = Saved()
        local firstVisit = not saved.visited
        saved.spells = spells
        saved.visited = time()
        if firstVisit then
            ns.Print("Noted your class trainer's spells. See them on the Dashboard.")
        end
        if ns.UI and ns.UI.RenderDashboard then
            ns.Try(ns.UI.RenderDashboard)
        end
    end
end

-- /wfm trainer: what happened at the last trainer you opened.
function Trainer.PrintLast()
    if lastCheck then
        ns.Print(lastCheck)
    else
        ns.Print("No trainer opened since you logged in. Open your class trainer, then try again.")
    end
end

-- On level-up: what's new at your trainer, if anything.
local function TellNewSpells(newLevel)
    if not Trainer.HasVisited() then
        return
    end
    local new, cost = {}, 0
    for _, spell in pairs(Saved().spells) do
        if not spell.known and spell.level == newLevel then
            table.insert(new, Trainer.SpellName(spell))
            cost = cost + (spell.cost or 0)
        end
    end
    if #new == 0 then
        local summary = Trainer.Summary()
        local nextUp = summary.later[1]
        if nextUp then
            ns.Print("Nothing new at your class trainer this level. Next new spells at level %d (%d).",
                nextUp.level, #nextUp.spells)
        end
        return
    end
    table.sort(new)
    ns.Print("New at your class trainer: %s (%s).", table.concat(new, ", "), Trainer.Money(cost))
end

local pending = false
local events = CreateFrame("Frame")
events:RegisterEvent("TRAINER_SHOW")
events:RegisterEvent("TRAINER_UPDATE") -- also fires after you learn something
events:RegisterEvent("PLAYER_LEVEL_UP")
events:SetScript("OnEvent", function(_, event, newLevel)
    if not WaitForMeDB then
        return
    end
    if event == "PLAYER_LEVEL_UP" then
        ns.Try(TellNewSpells, newLevel)
        return
    end
    -- Read once things settle. Changing the filters sends TRAINER_UPDATE too,
    -- so updates right after a read are our own echo and are skipped.
    if reading or pending or (event == "TRAINER_UPDATE" and GetTime() - lastRead < 1) then
        return
    end
    pending = true
    C_Timer.After(0.3, function()
        pending = false
        ns.Try(ReadTrainer)
    end)
end)
