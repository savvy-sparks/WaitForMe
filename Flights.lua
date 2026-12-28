-- Wait For Me: flight paths. Which flight masters serve your side (yours and
-- neutral ones), and which of them you've found, for the Dashboard.
--
-- The flight masters come from our data (Data\GameData.lua). The game only
-- tells addons which flight paths you know while a flight master's map is
-- open (and only for that continent), so each time you open one we note
-- every flight path on it, saved per character.

local addonName, ns = ...

local Flights = {}
ns.Flights = Flights

local MATCH_DISTANCE = 0.03 -- how close (on the continent map) a flight path and its master must be
local CONTINENT = 2         -- Enum.UIMapType.Continent

local function CharacterKey()
    return (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

-- This character's saved flight paths: { known = { [npcID] = true }, synced = true }.
local function Saved()
    WaitForMeDB.flights = WaitForMeDB.flights or {}
    local key = CharacterKey()
    WaitForMeDB.flights[key] = WaitForMeDB.flights[key] or { known = {} }
    return WaitForMeDB.flights[key]
end

-- True once you've opened a flight master's map with this version.
function Flights.HasSynced()
    return Saved().synced == true
end

-- The continent a map is on, as { id, name }, or nil.
local function ContinentOf(mapID)
    local info = mapID and C_Map.GetMapInfo(mapID)
    for _ = 1, 10 do
        if not info then
            return nil
        end
        if info.mapType == CONTINENT then
            return info.mapID, info.name
        end
        info = info.parentMapID and info.parentMapID > 0 and C_Map.GetMapInfo(info.parentMapID)
    end
end

-- Every flight master that serves your side (and neutral ones):
--   { id, name, title, area, x, y, map, zoneName, continent, known }
function Flights.List()
    local list = {}
    local side = UnitFactionGroup("player") == "Horde" and "H" or "A"
    local known = Saved().known
    for id, master in pairs(ns.Data and ns.Data.flights or {}) do
        if master.faction and master.faction:find(side, 1, true) then
            -- Its first spot (flight masters stand still).
            for area, points in pairs(master.where or {}) do
                local point = points[1]
                local zone = ns.Data.zones[area]
                if point and point[1] >= 0 and zone and zone.map then
                    local _, continent = ContinentOf(zone.map)
                    table.insert(list, {
                        id = id, name = master.name, title = master.title,
                        area = area, x = point[1], y = point[2], map = zone.map,
                        zoneName = zone.name or "Unknown", continent = continent,
                        known = known[id] == true,
                    })
                    break
                end
            end
        end
    end
    return list
end

-- /wfm flights: the flight paths the last flight map showed, and which
-- flight master each was matched to. For finding matching mistakes.
function Flights.PrintLast()
    local nodes = Saved().lastNodes
    if not nodes or #nodes == 0 then
        ns.Print("Open a flight master's map first, then try again.")
        return
    end
    ns.Print("Flight paths on the last flight map you opened:")
    for _, node in ipairs(nodes) do
        ns.Print("  %s  ->  %s", node.name, node.master or "|cffff6666no match|r")
    end
end

-- How many you've found, and how many there are.
function Flights.Count()
    local found, total = 0, 0
    for _, master in ipairs(Flights.List()) do
        total = total + 1
        if master.known then
            found = found + 1
        end
    end
    return found, total
end

-- The flight masters on a continent, each with where it is on that
-- continent's map (cx, cy), for matching flight paths to them.
local function MastersOn(continentID, continentName)
    local masters = {}
    for _, master in ipairs(Flights.List()) do
        if master.continent == continentName then
            local ok, minX, maxX, minY, maxY = pcall(C_Map.GetMapRectOnMap, master.map, continentID)
            if ok and minX then
                master.cx = minX + (maxX - minX) * master.x / 100
                master.cy = minY + (maxY - minY) * master.y / 100
            end
            table.insert(masters, master)
        end
    end
    return masters
end

-- "Hillsbrad" and "Hillsbrad Foothills" count as the same place.
local function SamePlace(a, b)
    return a and b and a ~= "" and b ~= "" and (a:sub(1, #b) == b or b:sub(1, #a) == a)
end

-- Which flight master a flight path ("Tarren Mill, Hillsbrad", at x, y on
-- the continent map) belongs to. Matched by the zone in its name; when a zone
-- has more than one, the nearest on the map wins. With no name match, the
-- nearest on the map counts if it's close enough. nil if none fits.
local function MatchNode(nodeName, x, y, masters)
    nodeName = nodeName or ""
    local place, zone = nodeName:match("^%s*(.-)%s*,%s*(.-)%s*$")
    place = place or nodeName
    local candidates = {}
    for _, master in ipairs(masters) do
        if SamePlace(master.zoneName, zone) or SamePlace(master.zoneName, place) then
            table.insert(candidates, master)
        end
    end
    local pool, needClose = candidates, false
    if #candidates == 0 then
        pool, needClose = masters, true
    end
    local best, bestDistance
    for _, master in ipairs(pool) do
        local distance = math.huge
        if master.cx and x then
            distance = math.sqrt((master.cx - x) ^ 2 + (master.cy - y) ^ 2)
        end
        if not best or distance < bestDistance then
            best, bestDistance = master, distance
        end
    end
    if best and needClose and bestDistance > MATCH_DISTANCE then
        return nil
    end
    return best
end

-- (We tried reading found flight paths from the world map at login, but
-- WoW Forever reports every flight path as found there, so it was removed.)

-- A flight master's map is open: note the one you're talking to, then match
-- every flight path you know on this continent to its flight master.
local function OnTaxiMapOpened()
    local saved = Saved()
    local guid = UnitGUID("npc")
    local npcID = guid and tonumber((select(6, strsplit("-", guid))))
    if npcID and ns.Data.flights[npcID] then
        saved.known[npcID] = true
    end

    if not (NumTaxiNodes and TaxiNodeGetType and TaxiNodePosition) then
        saved.synced = true
        return
    end
    local continentID, continentName = ContinentOf(C_Map.GetBestMapForUnit("player"))
    if not continentID then
        return
    end
    local masters = MastersOn(continentID, continentName)

    -- The flight map only lists this continent's flight paths.
    saved.lastNodes = {}
    for i = 1, NumTaxiNodes() do
        local kind = TaxiNodeGetType(i)
        if kind == "CURRENT" or kind == "REACHABLE" then
            local nodeName = TaxiNodeName and TaxiNodeName(i) or ""
            local x, y = TaxiNodePosition(i)
            local best = MatchNode(nodeName, x, y, masters)
            if best then
                saved.known[best.id] = true
            end
            table.insert(saved.lastNodes, { name = nodeName, master = best and (best.name .. ", " .. best.zoneName) })
        end
    end
    saved.synced = true
    if ns.UI and ns.UI.RenderDashboard then
        ns.Try(ns.UI.RenderDashboard)
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("TAXIMAP_OPENED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event)
    if not (ns.Data and ns.Data.flights and WaitForMeDB) then
        return
    end
    if event == "PLAYER_ENTERING_WORLD" then
        -- Undo the world map check that marked everything found: forget what
        -- it saved, so only flight masters' maps count again.
        for _, saved in pairs(WaitForMeDB.flights or {}) do
            if saved.mapScan then
                saved.known, saved.synced, saved.mapScan, saved.lastNodes = {}, nil, nil, nil
            end
        end
        return
    end
    ns.Try(OnTaxiMapOpened)
end)
