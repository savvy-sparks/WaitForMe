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

-- "Rend (Rank 3)"
function Trainer.SpellName(spell)
    return spell.rank and spell.rank ~= "" and ("%s (%s)"):format(spell.name, spell.rank) or spell.name
end

---------------------------------------------------------------------------
-- Reading the trainer
---------------------------------------------------------------------------

-- True if the trainer you're talking to is your class's (not a profession,
-- and the same class as you).
local function IsMyClassTrainer()
    if IsTradeskillTrainer and IsTradeskillTrainer() then
        return false
    end
    local _, npcClass = UnitClass("npc")
    local _, myClass = UnitClass("player")
    return npcClass ~= nil and npcClass == myClass
end

local reading = false
local lastRead = 0

-- Notes every spell the trainer has. The trainer window can hide spells for
-- later levels or ones you know, so we show all of them for a moment, read
-- the list, and put your filter choices back.
local function ReadTrainer()
    if reading or not (GetNumTrainerServices and GetTrainerServiceInfo) or not IsMyClassTrainer() then
        return
    end
    reading = true
    local before = {}
    if GetTrainerServiceTypeFilter and SetTrainerServiceTypeFilter then
        for _, filter in ipairs(FILTERS) do
            before[filter] = GetTrainerServiceTypeFilter(filter)
            if not before[filter] then
                SetTrainerServiceTypeFilter(filter, 1)
            end
        end
    end

    local spells = {}
    for i = 1, GetNumTrainerServices() do
        local name, rank, category = GetTrainerServiceInfo(i)
        if name and category ~= "header" then
            local level = GetTrainerServiceLevelReq and GetTrainerServiceLevelReq(i) or 0
            local cost = GetTrainerServiceCost and GetTrainerServiceCost(i) or 0
            spells[name .. "|" .. (rank or "")] = {
                name = name, rank = rank, level = level, cost = cost, known = category == "used",
            }
        end
    end

    for filter, wasOn in pairs(before) do
        if not wasOn then
            SetTrainerServiceTypeFilter(filter, 0)
        end
    end
    reading = false
    lastRead = GetTime()

    if next(spells) then
        local saved = Saved()
        saved.spells = spells
        saved.visited = time()
        if ns.UI and ns.UI.RenderDashboard then
            ns.Try(ns.UI.RenderDashboard)
        end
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
