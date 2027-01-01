-- Wait For Me: our own on-screen quest tracker.
--
-- Friendly with any map, tracker or UI addon, because it touches none of
-- them: it only reads your quest log. (It doesn't hide other trackers; the
-- player turns those off in their own addon's settings.)
--
--   - Every quest in your log, grouped by zone: the zone you're in first, then
--     A to Z, easiest first inside each zone. Zones and the whole tracker
--     collapse.
--   - The icon left of a quest focuses it: the icon turns gold and the game's
--     gold arrow points to it (super tracking). One focused quest at a time.
--   - Pin to top keeps quests above the zones.
--   - Hover a quest for a card with its objectives, rewards and your group.
--   - Left-click a quest: opens it in your normal quest log.
--   - Right-click: Wait For Me details, focus, pin, TomTom, share, link,
--     untrack, abandon, lock.
--
-- Turned on with /wfm tracker for now (the first-time choice and Settings
-- come later). Position, lock and collapse are account-wide; untracked,
-- pinned and closed zones are per character, since each has its own quests.

local addonName, ns = ...

local Tracker = {}
ns.Tracker = Tracker

local WIDTH = 300       -- default size; drag the bottom edge or corner to change it
local HEADER = 28
local MAX_BODY = 420     -- taller than this, the list scrolls
local MIN_WIDTH, MAX_WIDTH = 180, 500
local MIN_BODY, MAX_BODY_LIMIT = 80, 900
local ICON = 20
local TEXT_LEFT = 32     -- quest names start here, right of the icon
local OBJECTIVE_LEFT = 40
local FLAT = "Interface\\Buttons\\WHITE8X8"
-- The game's own quest icons (as on the map and in other trackers): a disc,
-- with the ring of three dots on it while in progress, or the turn-in mark
-- when ready. The disc turns gold when focused.
local DISC, DISC_FOCUSED = "UI-QuestPoi-QuestNumber", "UI-QuestPoi-QuestNumber-SuperTracked"
local MARK, MARK_FOCUSED = "Quest-In-Progress-Icon-yellow", "Quest-In-Progress-Icon-Brown"
local MARK_READY = "UI-QuestIcon-TurnIn-Normal"
-- For a game version without those: plain icons.
local OLD_IN_PROGRESS = "Interface\\GossipFrame\\IncompleteQuestIcon"
local OLD_READY = "Interface\\GossipFrame\\ActiveQuestIcon"
local GOLD = { 1, 0.82, 0 }
local GREY = "|cff9d9d9d"
local DONE_COLOR = "|cff7a7a7a"

local frame -- the tracker, built the first time it's shown
local Render -- draws the tracker (further down; used before that point)

---------------------------------------------------------------------------
-- Saved settings
---------------------------------------------------------------------------

local function CharacterKey()
    return (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

-- Account-wide: { enabled, point = { x, y }, locked, collapsed, chars = {} }
local function Saved()
    WaitForMeDB.tracker = WaitForMeDB.tracker or {}
    local saved = WaitForMeDB.tracker
    saved.chars = saved.chars or {}
    return saved
end

-- This character's: { untracked = { [id] = true }, pinned = { [id] = order },
--   zoneOpen = { [zone] = true/false }, zonesFor = zone name }
-- Zones start closed except the one you're in. zoneOpen holds the ones you
-- opened or closed yourself, and is forgotten when you move to a new zone.
local function Mine()
    local chars = Saved().chars
    local key = CharacterKey()
    chars[key] = chars[key] or {}
    local mine = chars[key]
    mine.untracked = mine.untracked or {}
    mine.pinned = mine.pinned or {}
    mine.zoneOpen = mine.zoneOpen or {}
    mine.closed = nil -- replaced by zoneOpen
    return mine
end

function Tracker.IsEnabled()
    return WaitForMeDB ~= nil and Saved().enabled == true
end

---------------------------------------------------------------------------
-- Reading the quest log
---------------------------------------------------------------------------

-- The quest's objectives: { { text, finished }, ... }
local function Objectives(questID, logIndex)
    local list = {}
    if C_QuestLog and C_QuestLog.GetQuestObjectives then
        for _, objective in ipairs(C_QuestLog.GetQuestObjectives(questID) or {}) do
            if objective.text and objective.text ~= "" then
                table.insert(list, { text = objective.text, finished = objective.finished })
            end
        end
    elseif GetNumQuestLeaderBoards and GetQuestLogLeaderBoard and logIndex then
        for i = 1, GetNumQuestLeaderBoards(logIndex) or 0 do
            local text, _, finished = GetQuestLogLeaderBoard(i, logIndex)
            if text and text ~= "" then
                table.insert(list, { text = text, finished = finished })
            end
        end
    end
    return list
end

-- Every quest in your log: { id, title, level, zone, logIndex, ready, failed, objectives }
local function ReadLog()
    local quests = {}
    local zone = OTHER or "Other"
    for i = 1, MAX_QUEST_LOG_LINES or 75 do
        local title, level, isHeader, questID, complete, _
        if C_QuestLog and C_QuestLog.GetInfo then
            local info = C_QuestLog.GetInfo(i)
            if not info then
                break
            end
            title, level, isHeader, questID = info.title, info.level, info.isHeader, info.questID
        elseif GetQuestLogTitle then
            local header, id
            title, level, _, header, _, complete, _, id = GetQuestLogTitle(i)
            if not title then
                break
            end
            isHeader, questID = header, id
        else
            break
        end
        if isHeader then
            zone = title or zone
        elseif questID and questID > 0 then
            local ready = complete == 1
            if C_QuestLog and C_QuestLog.IsComplete then
                ready = C_QuestLog.IsComplete(questID)
            end
            local failed = complete == -1
            if C_QuestLog and C_QuestLog.IsFailed then
                failed = C_QuestLog.IsFailed(questID)
            end
            table.insert(quests, {
                id = questID, title = title, level = level, zone = zone, logIndex = i,
                ready = ready and not failed, failed = failed,
                objectives = Objectives(questID, i),
            })
        end
    end
    return quests
end

local function MaxQuests()
    if C_QuestLog and C_QuestLog.GetMaxNumQuestsCanAccept then
        return C_QuestLog.GetMaxNumQuestsCanAccept()
    end
    return MAX_QUESTS or 25
end

---------------------------------------------------------------------------
-- Focus (the game's gold arrow) and the quest log
---------------------------------------------------------------------------

local ownFocus -- used only if this game version has no super tracking

function Tracker.FocusedID()
    if C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID then
        return C_SuperTrack.GetSuperTrackedQuestID() or 0
    end
    return ownFocus or 0
end

-- Focuses a quest (or stops focusing with 0): the game's gold arrow points to it.
function Tracker.SetFocus(id)
    id = id or 0
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
        C_SuperTrack.SetSuperTrackedQuestID(id)
    else
        ownFocus = id
    end
    Tracker.Refresh()
end

function Tracker.ToggleFocus(id)
    Tracker.SetFocus(Tracker.FocusedID() == id and 0 or id)
end

-- Opens the quest in your normal quest log, whatever you use for it.
local function OpenInQuestLog(quest)
    if InCombatLockdown() then
        ns.Print("The quest log can't be opened during combat. Try again after the fight.")
        return
    end
    if QuestMapFrame_OpenToQuestDetails then
        QuestMapFrame_OpenToQuestDetails(quest.id)
    elseif QuestLogFrame and ShowUIPanel then
        ShowUIPanel(QuestLogFrame)
        if SelectQuestLogEntry and quest.logIndex then
            SelectQuestLogEntry(quest.logIndex)
        end
        if QuestLog_Update then
            QuestLog_Update()
        end
    elseif ToggleQuestLog then
        ToggleQuestLog()
    end
end

local function LinkToChat(quest)
    local link = GetQuestLink and GetQuestLink(quest.id)
    if not link then
        ns.Print("The game didn't give a link for %s.", quest.title)
        return
    end
    if not (ChatEdit_InsertLink and ChatEdit_InsertLink(link)) and ChatFrame_OpenChat then
        ChatFrame_OpenChat(link)
    end
end

---------------------------------------------------------------------------
-- Your group
---------------------------------------------------------------------------

-- Who in your group is on this quest right now: { { member, state, label }, ... }
-- for everyone in the group, and how many of them have it.
local function GroupOnQuest(quest)
    local members = ns.UI.GroupMembers and ns.UI.GroupMembers() or {}
    local list, count = {}, 0
    local data = ns.QuestData.Get(quest.id)
    local H = ns.UI.ListHelpers
    for _, member in ipairs(members) do
        local state, label
        if member.sets and data then
            state = ns.Compare.PartnerStanding(data, member.sets).state
            label = H.STATUS[state] and H.STATUS[state].label or state
        elseif ns.UI.UnitHasQuest(member.unit, quest.id) then
            state, label = "log", "In their quest log"
        else
            state, label = "unknown", "Not in their quest log"
        end
        if state == "log" or state == "ready" then
            count = count + 1
        end
        table.insert(list, { member = member, state = state, label = label })
    end
    return list, count
end

---------------------------------------------------------------------------
-- The hover card
---------------------------------------------------------------------------

local function LevelColor(level)
    local _, code = ns.Compare.LevelColor(level)
    return code or "|cffffffff"
end

local function ShowCard(row)
    local quest = row.quest
    if not quest then
        return
    end
    -- Open toward the middle of the screen.
    local x = row:GetCenter()
    local onRight = x and x > (UIParent:GetWidth() / 2)
    GameTooltip:SetOwner(row, onRight and "ANCHOR_LEFT" or "ANCHOR_RIGHT")
    GameTooltip:SetText(quest.title, 1, 1, 1, 1, true)
    local data = ns.QuestData.Get(quest.id)
    local levelLine = ("Level %s"):format(quest.level and quest.level > 0 and quest.level or "?")
    if data and data.kind == "dungeon" then
        levelLine = levelLine .. "  ·  Dungeon"
    end
    GameTooltip:AddLine(LevelColor(quest.level) .. levelLine .. "|r")
    GameTooltip:AddLine(" ")
    if quest.ready then
        GameTooltip:AddLine("Ready to turn in", GOLD[1], GOLD[2], GOLD[3])
    elseif quest.failed then
        GameTooltip:AddLine("Failed", 1, 0.3, 0.3)
    end
    for _, objective in ipairs(quest.objectives) do
        if objective.finished then
            GameTooltip:AddLine("  " .. objective.text, 0.5, 0.5, 0.5, true)
        else
            GameTooltip:AddLine("  " .. objective.text, 1, 1, 1, true)
        end
    end

    local group = GroupOnQuest(quest)
    if #group > 0 then
        local r, g, b = ns.Skin.Accent()
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Your Group", r, g, b)
        local H = ns.UI.ListHelpers
        for _, entry in ipairs(group) do
            GameTooltip:AddDoubleLine("  " .. H.ClassColoredName(entry.member.name, entry.member.classFile),
                entry.label, 1, 1, 1, 0.8, 0.8, 0.8)
        end
    end

    -- Rewards the game tells us about without opening the quest.
    local xp = GetQuestLogRewardXP and select(2, pcall(GetQuestLogRewardXP, quest.id))
    local money = GetQuestLogRewardMoney and select(2, pcall(GetQuestLogRewardMoney, quest.id))
    if (type(xp) == "number" and xp > 0) or (type(money) == "number" and money > 0) then
        local r, g, b = ns.Skin.Accent()
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Rewards", r, g, b)
        if type(xp) == "number" and xp > 0 then
            GameTooltip:AddLine(("  %s XP"):format(BreakUpLargeNumbers and BreakUpLargeNumbers(xp) or xp), 1, 1, 1)
        end
        if type(money) == "number" and money > 0 then
            GameTooltip:AddLine("  " .. (GetCoinTextureString and GetCoinTextureString(money) or money), 1, 1, 1)
        end
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Click: open in your quest log. Right-click for more.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
end

---------------------------------------------------------------------------
-- Menus
---------------------------------------------------------------------------

local function ShowDetails(quest)
    local data = ns.QuestData.Get(quest.id)
    if not data then
        ns.Print("Wait For Me doesn't have details for %s.", quest.title)
        return
    end
    local window = ns.UI.GetWindow and ns.UI.GetWindow()
    if not (window and window:IsShown()) then
        ns.UI.Toggle()
    end
    local H = ns.UI.ListHelpers
    local standing = ns.Compare.MyStanding(data, ns.Compare.MyQuestSets())
    local _, classFile = UnitClass("player")
    ns.QuestData.ShowInfo(quest.id, H.StatusMarkup(standing.state) .. " " .. H.StatusSentence(
        H.ClassColoredName(UnitName("player"), classFile), standing, quest.id, true))
end

local function QuestMenu(quest)
    local mine = Mine()
    local focused = Tracker.FocusedID() == quest.id
    local items = {
        { label = ns.Skin.AccentCode() .. "Wait For Me details|r", action = function()
            ShowDetails(quest)
        end },
        { label = "Open in quest log", action = function()
            OpenInQuestLog(quest)
        end },
        { label = focused and "Stop focusing" or "Focus", action = function()
            Tracker.ToggleFocus(quest.id)
        end },
        { label = mine.pinned[quest.id] and "Unpin" or "Pin to top", action = function()
            mine.pinned[quest.id] = not mine.pinned[quest.id] and time() or nil
            Tracker.Refresh()
        end },
    }
    if ns.QuestData.Get(quest.id) and ns.QuestData.CanSetArrow() then
        table.insert(items, { label = "Set TomTom arrow", action = function()
            local ok, label = ns.QuestData.SetArrow(quest.id, quest.ready and "turnin" or "doing")
            if ok then
                ns.Print("TomTom arrow set: %s.", label or quest.title)
            else
                ns.Print("Wait For Me doesn't know where to point for %s.", quest.title)
            end
        end })
    end
    if IsInGroup() and ns.IsQuestShareable(quest.id) then
        table.insert(items, { label = "Share with group", action = function()
            ns.ShareQuest(quest.id, quest.title)
        end })
    end
    table.insert(items, { label = "Link to chat", action = function()
        LinkToChat(quest)
    end })
    table.insert(items, { label = "Untrack", action = function()
        mine.untracked[quest.id] = true
        if focused then
            Tracker.SetFocus(0)
        end
        ns.Print("%s is off the tracker. Right-click the tracker's title to show untracked quests again.",
            quest.title)
        Tracker.Refresh()
    end })
    table.insert(items, { label = "Abandon", action = function()
        ns.AbandonQuest(quest.id, quest.title)
    end })
    table.insert(items, { label = Saved().locked and "Unlock tracker" or "Lock tracker", action = function()
        Tracker.ToggleLock()
    end })
    ns.UI.ShowMenu(quest.title, items, { bigTitle = true })
end

local function HeaderMenu()
    local mine = Mine()
    local untracked = 0
    for _ in pairs(mine.untracked) do
        untracked = untracked + 1
    end
    local items = {
        { label = Saved().locked and "Unlock tracker" or "Lock tracker", action = Tracker.ToggleLock },
    }
    if untracked > 0 then
        table.insert(items, { label = ("Show untracked quests (%d)"):format(untracked), action = function()
            wipe(mine.untracked)
            Tracker.Refresh()
        end })
    end
    table.insert(items, { label = "Close all zones", action = function()
        for _, quest in ipairs(ReadLog()) do
            mine.zoneOpen[quest.zone] = false
        end
        Tracker.Refresh()
    end })
    table.insert(items, { label = "Open all zones", action = function()
        for _, quest in ipairs(ReadLog()) do
            mine.zoneOpen[quest.zone] = true
        end
        Tracker.Refresh()
    end })
    table.insert(items, { label = "Hide tracker", action = function()
        Tracker.SetEnabled(false)
        ns.Print("Tracker hidden. Type /wfm tracker to bring it back.")
    end })
    ns.UI.ShowMenu("Wait For Me tracker", items)
end

---------------------------------------------------------------------------
-- Building the frame
---------------------------------------------------------------------------

local function Width()
    return Saved().width or WIDTH
end

local function MaxBody()
    return Saved().body or MAX_BODY
end

local function SavePosition()
    local right, top = frame:GetRight(), frame:GetTop()
    if not (right and top) then
        return
    end
    local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
    Saved().point = {
        x = right * scale - UIParent:GetRight(),
        y = top * scale - UIParent:GetTop(),
    }
    frame:ClearAllPoints()
    frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", Saved().point.x / scale, Saved().point.y / scale)
end

local function PlaceFrame()
    local point = Saved().point
    frame:ClearAllPoints()
    if point then
        frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", point.x, point.y)
    else
        frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -90, -240)
    end
end

local function Build()
    frame = CreateFrame("Frame", "WaitForMeTracker", UIParent)
    frame:SetWidth(Width())
    frame:SetHeight(HEADER)
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    ns.Skin.Fill(frame, { 0.05, 0.05, 0.06, 0.72 })
    ns.Skin.Border(frame)

    -- The title bar: click to collapse, drag to move (when unlocked),
    -- right-click for the tracker's menu.
    local header = CreateFrame("Button", nil, frame)
    header:SetPoint("TOPLEFT")
    header:SetPoint("TOPRIGHT")
    header:SetHeight(HEADER)
    header:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    header:RegisterForDrag("LeftButton")
    header.title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    header.title:SetPoint("LEFT", 8, 0)
    header.title:SetText("Quests")
    ns.Skin.Color(header.title, "accent")
    header.count = header:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    header.count:SetPoint("RIGHT", -24, 0)
    header.toggle = header:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    header.toggle:SetPoint("RIGHT", -9, 0)
    header.line = ns.Skin.Divider(frame, HEADER, 1, 1)
    header:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            ns.Try(HeaderMenu)
        elseif GetTime() - (frame.movedAt or 0) > 0.3 then -- not the end of a drag
            Saved().collapsed = not Saved().collapsed or nil
            Tracker.Refresh()
        end
    end)
    header:SetScript("OnDragStart", function()
        if not Saved().locked then
            frame.moving = true
            frame:StartMoving()
        end
    end)
    header:SetScript("OnDragStop", function()
        if frame.moving then
            frame.moving = nil
            frame:StopMovingOrSizing()
            frame.movedAt = GetTime()
            SavePosition()
        end
    end)
    header:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Wait For Me tracker", 1, 1, 1)
        GameTooltip:AddLine("Click to collapse or open.", 0.8, 0.8, 0.8)
        GameTooltip:AddLine(Saved().locked and "Locked. Right-click to unlock it, or for more."
            or "Drag to move it. Right-click to lock it, or for more.", 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    header:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
    frame.header = header

    frame.scroll = ns.Skin.ScrollFrame(frame)
    frame.scroll:SetPoint("TOPLEFT", 0, -(HEADER + 4))
    frame.scroll:SetPoint("BOTTOMRIGHT", -10, 4)
    frame.content = frame.scroll.content
    frame.content:SetWidth(Width() - 10)
    frame.scroll:EnableMouseWheel(true)

    frame.empty = frame.content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    frame.empty:SetPoint("TOPLEFT", 8, -4)
    frame.empty:SetText("No quests in your log.")

    -- Resizing: drag the bottom edge for height, a bottom corner for width too.
    frame:SetResizable(true)
    if frame.SetResizeBounds then
        frame:SetResizeBounds(MIN_WIDTH, HEADER + MIN_BODY, MAX_WIDTH, HEADER + MAX_BODY_LIMIT)
    elseif frame.SetMinResize then
        frame:SetMinResize(MIN_WIDTH, HEADER + MIN_BODY)
        frame:SetMaxResize(MAX_WIDTH, HEADER + MAX_BODY_LIMIT)
    end
    local function StartSizing(how)
        if Saved().locked or Saved().collapsed then
            return
        end
        frame.sizing = true
        frame:StartSizing(how)
    end
    local function StopSizing()
        if not frame.sizing then
            return
        end
        frame:StopMovingOrSizing()
        frame.sizing = nil
        Saved().width = math.floor(frame:GetWidth() + 0.5)
        Saved().body = math.floor(frame:GetHeight() - HEADER - 8 + 0.5)
        SavePosition()
        Tracker.Refresh()
    end
    local function Handle(point, how, w, h)
        local handle = CreateFrame("Frame", nil, frame)
        handle:SetPoint(point)
        if w then
            handle:SetWidth(w)
        else
            handle:SetPoint("BOTTOMLEFT", 12, 0)
            handle:SetPoint("BOTTOMRIGHT", -12, 0)
        end
        handle:SetHeight(h)
        handle:SetFrameLevel(frame:GetFrameLevel() + 10)
        handle:EnableMouse(true)
        local glow = handle:CreateTexture(nil, "OVERLAY")
        glow:SetTexture(FLAT)
        glow:SetPoint("BOTTOMLEFT")
        glow:SetPoint("BOTTOMRIGHT")
        glow:SetHeight(2)
        glow:Hide()
        handle:SetScript("OnEnter", function()
            if not Saved().locked then
                glow:SetVertexColor(ns.Skin.Accent())
                glow:Show()
            end
        end)
        handle:SetScript("OnLeave", function()
            glow:Hide()
        end)
        handle:SetScript("OnMouseDown", function()
            StartSizing(how)
        end)
        handle:SetScript("OnMouseUp", StopSizing)
        return handle
    end
    frame.handles = {
        Handle("BOTTOM", "BOTTOM", nil, 6),
        Handle("BOTTOMLEFT", "BOTTOMLEFT", 12, 12),
        Handle("BOTTOMRIGHT", "BOTTOMRIGHT", 12, 12),
    }
    -- While dragging, redraw so the text wraps to the new width.
    frame:SetScript("OnSizeChanged", function()
        if frame.sizing then
            ns.Try(Render)
        end
    end)

    frame.zones, frame.rows = {}, {}
    PlaceFrame()
end

-- A zone heading: "[-] The Barrens (3)". Click to close or open it.
local function GetZoneRow(i)
    local row = frame.zones[i]
    if row then
        return row
    end
    row = CreateFrame("Button", nil, frame.content)
    row:SetHeight(22)
    row.text = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.text:SetPoint("LEFT", 6, 0)
    row.text:SetJustifyH("LEFT")
    local glow = row:CreateTexture(nil, "HIGHLIGHT")
    glow:SetTexture(FLAT)
    glow:SetAllPoints()
    glow:SetVertexColor(1, 1, 1, 0.05)
    row:SetScript("OnClick", function(self)
        if self.onClick then -- the "Pinned" heading doesn't do anything
            ns.Try(self.onClick)
        end
    end)
    frame.zones[i] = row
    return row
end

-- A quest: its focus icon, its name, and its objectives under it.
local function GetQuestRow(i)
    local row = frame.rows[i]
    if row then
        return row
    end
    row = CreateFrame("Button", nil, frame.content)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetTexture(FLAT)
    row.bg:SetAllPoints()
    row.bar = row:CreateTexture(nil, "ARTWORK")
    row.bar:SetTexture(FLAT)
    row.bar:SetPoint("TOPLEFT")
    row.bar:SetPoint("BOTTOMLEFT")
    row.bar:SetWidth(2)
    local glow = row:CreateTexture(nil, "HIGHLIGHT")
    glow:SetTexture(FLAT)
    glow:SetAllPoints()
    glow:SetVertexColor(1, 1, 1, 0.05)

    row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.title:SetPoint("TOPLEFT", TEXT_LEFT, -5)
    row.title:SetJustifyH("LEFT")
    row.title:SetWordWrap(true)
    row.objectives = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.objectives:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", OBJECTIVE_LEFT - TEXT_LEFT, -3)
    row.objectives:SetJustifyH("LEFT")
    row.objectives:SetWordWrap(true)
    row.objectives:SetSpacing(2)

    -- The focus icon: one click focuses (gold arrow), again stops.
    row.icon = CreateFrame("Button", nil, row)
    row.icon:SetSize(ICON, ICON)
    row.icon:SetPoint("TOPLEFT", 6, -3)
    row.icon.disc = row.icon:CreateTexture(nil, "ARTWORK")
    row.icon.disc:SetAllPoints()
    row.icon.mark = row.icon:CreateTexture(nil, "OVERLAY")
    row.icon.mark:SetAllPoints()
    row.icon:SetScript("OnClick", function(self)
        Tracker.ToggleFocus(self:GetParent().quest.id)
    end)

    row:SetScript("OnClick", function(self, button)
        if button == "RightButton" then
            ns.Try(QuestMenu, self.quest)
        else
            ns.Try(OpenInQuestLog, self.quest)
        end
    end)
    row:SetScript("OnEnter", function(self)
        ns.Try(ShowCard, self)
    end)
    row:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
    frame.rows[i] = row
    return row
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

local groupIcon
local function GroupMark(count)
    if count == 0 then
        return ""
    end
    if groupIcon == nil then
        groupIcon = C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo("socialqueuing-icon-group")
            and "|A:socialqueuing-icon-group:12:12|a" or false
    end
    return "  " .. ns.Skin.AccentCode() .. (groupIcon or "+") .. count .. "|r"
end

local hasAtlas, SetQuestIcon
local function AtlasExists(name)
    return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(name) ~= nil
end

-- The game's quest icon: the ring of dots while in progress, the turn-in mark
-- when ready, on a disc that turns gold when focused.
SetQuestIcon = function(icon, ready, focused)
    if hasAtlas == nil then
        hasAtlas = AtlasExists(DISC) and AtlasExists(MARK) and AtlasExists(MARK_READY)
    end
    if hasAtlas then
        icon.disc:SetAtlas(focused and DISC_FOCUSED or DISC)
        icon.disc:SetShown(focused or not ready) -- a ready quest is just the ?, like other trackers
        icon.mark:SetAtlas(ready and MARK_READY or (focused and MARK_FOCUSED or MARK))
        icon.mark:SetVertexColor(1, 1, 1)
        return
    end
    icon.disc:Hide()
    icon.mark:SetTexture(ready and OLD_READY or OLD_IN_PROGRESS)
    if focused or ready then
        icon.mark:SetVertexColor(GOLD[1], GOLD[2], GOLD[3])
    else
        icon.mark:SetVertexColor(0.75, 0.75, 0.75)
    end
end

local function FillQuestRow(row, quest, y, width)
    row.quest = quest
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, -y)
    row:SetWidth(width)

    local focused = Tracker.FocusedID() == quest.id
    local data = ns.QuestData.Get(quest.id)
    local _, groupCount = GroupOnQuest(quest)
    local level = quest.level and quest.level > 0 and quest.level or "?"
    local dungeon = data and data.kind == "dungeon" and " (Dungeon)" or ""
    row.title:SetWidth(width - TEXT_LEFT - 6)
    row.title:SetText(LevelColor(quest.level) .. ("[%s] %s%s|r"):format(level, quest.title, dungeon)
        .. GroupMark(groupCount))

    -- Objectives: finished ones greyed; a ready quest just says so.
    local lines = {}
    if quest.ready then
        table.insert(lines, "|cffffd100Ready to turn in|r")
    elseif quest.failed then
        table.insert(lines, "|cffff4d4dFailed|r")
    else
        for _, objective in ipairs(quest.objectives) do
            table.insert(lines, (objective.finished and DONE_COLOR or "|cffd8d8d8") .. "- " .. objective.text .. "|r")
        end
    end
    row.objectives:SetWidth(width - OBJECTIVE_LEFT - 6)
    row.objectives:SetText(table.concat(lines, "\n"))
    row.objectives:SetShown(#lines > 0)

    SetQuestIcon(row.icon, quest.ready, focused)

    local r, g, b = ns.Skin.Accent()
    row.bg:SetVertexColor(r, g, b, focused and 0.14 or 0)
    row.bar:SetVertexColor(r, g, b, 1)
    row.bar:SetShown(focused)

    local height = 5 + row.title:GetStringHeight()
        + (#lines > 0 and (3 + row.objectives:GetStringHeight()) or 0) + 7
    height = math.max(ICON + 6, math.ceil(height))
    row:SetHeight(height)
    row:Show()
    return y + height
end

Render = function()
    if not (frame and frame:IsShown()) then
        return
    end
    local saved, mine = Saved(), Mine()
    local quests = ReadLog()
    frame.header.count:SetText(("%d/%d"):format(#quests, MaxQuests()))
    frame.header.toggle:SetText(saved.collapsed and "+" or "-")

    for _, handle in ipairs(frame.handles) do
        handle:SetShown(not saved.collapsed)
    end
    if not frame.sizing then
        frame:SetWidth(Width())
    end
    if saved.collapsed then
        frame.scroll:Hide()
        frame:SetHeight(HEADER)
        return
    end
    frame.scroll:Show()

    -- Forget untracked and pinned quests that have left your log.
    local inLog = {}
    for _, quest in ipairs(quests) do
        inLog[quest.id] = true
    end
    for id in pairs(mine.untracked) do
        if not inLog[id] then
            mine.untracked[id] = nil
        end
    end
    for id in pairs(mine.pinned) do
        if not inLog[id] then
            mine.pinned[id] = nil
        end
    end

    -- Pinned quests first, then zones: yours first, then A to Z.
    local pinned, zones, byName = {}, {}, {}
    for _, quest in ipairs(quests) do
        if not mine.untracked[quest.id] then
            if mine.pinned[quest.id] then
                table.insert(pinned, quest)
            else
                if not byName[quest.zone] then
                    byName[quest.zone] = { name = quest.zone, quests = {} }
                    table.insert(zones, byName[quest.zone])
                end
                table.insert(byName[quest.zone].quests, quest)
            end
        end
    end
    local here = GetRealZoneText and GetRealZoneText() or ""
    local function IsHere(name)
        return name == here or (GetZoneText and name == GetZoneText())
    end
    table.sort(zones, function(a, b)
        local aHere, bHere = IsHere(a.name), IsHere(b.name)
        if aHere ~= bHere then
            return aHere
        end
        return a.name < b.name
    end)
    local function ByLevel(a, b)
        local aLevel, bLevel = a.level or 0, b.level or 0
        if aLevel ~= bLevel then
            return aLevel < bLevel
        end
        return (a.title or "") < (b.title or "")
    end
    table.sort(pinned, function(a, b)
        return mine.pinned[a.id] < mine.pinned[b.id]
    end)
    for _, zone in ipairs(zones) do
        table.sort(zone.quests, ByLevel)
    end

    local width = math.floor(frame:GetWidth()) - 10
    frame.content:SetWidth(width)
    local y, zoneCount, rowCount = 2, 0, 0
    local function ZoneHeading(text, onClick)
        zoneCount = zoneCount + 1
        local row = GetZoneRow(zoneCount)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -y)
        row:SetWidth(width)
        row.text:SetWidth(width - 12)
        row.text:SetText(text)
        row.onClick = onClick
        row:Show()
        y = y + 24
    end
    local function Quest(quest)
        rowCount = rowCount + 1
        y = FillQuestRow(GetQuestRow(rowCount), quest, y, width)
    end

    local accent = ns.Skin.AccentCode()
    if #pinned > 0 then
        ZoneHeading(accent .. "Pinned|r", nil)
        for _, quest in ipairs(pinned) do
            Quest(quest)
        end
        y = y + 4
    end
    -- A new zone: forget what was opened or closed by hand, so the zone
    -- you're in now opens and the rest close.
    if mine.zonesFor ~= here then
        wipe(mine.zoneOpen)
        mine.zonesFor = here
    end
    for _, zone in ipairs(zones) do
        local open = mine.zoneOpen[zone.name]
        if open == nil then
            open = IsHere(zone.name)
        end
        local closed = not open
        local text = ("%s[%s]|r %s"):format(accent, closed and "+" or "-", zone.name)
        if closed then
            text = text .. GREY .. (" (%d)"):format(#zone.quests) .. "|r"
        end
        ZoneHeading(text, function()
            mine.zoneOpen[zone.name] = closed
            Tracker.Refresh()
        end)
        if not closed then
            for _, quest in ipairs(zone.quests) do
                Quest(quest)
            end
        end
        y = y + 2
    end
    for i = zoneCount + 1, #frame.zones do
        frame.zones[i]:Hide()
    end
    for i = rowCount + 1, #frame.rows do
        frame.rows[i]:Hide()
    end
    frame.empty:SetShown(#quests == 0)
    if #quests == 0 then
        y = 22
    end

    frame.content:SetHeight(math.max(1, y))
    if not frame.sizing then
        frame:SetHeight(HEADER + 4 + math.min(y, MaxBody()) + 4)
    end
end

-- Redraws soon (many quest events come at once, so they're gathered up).
local pending = false
function Tracker.Refresh()
    if not frame or pending then
        return
    end
    pending = true
    C_Timer.After(0.1, function()
        pending = false
        ns.Try(Render)
    end)
end

function Tracker.ToggleLock()
    Saved().locked = not Saved().locked or nil
    ns.Print(Saved().locked and "Tracker locked." or "Tracker unlocked. Drag its title to move it.")
end

-- Turns the tracker on or off (saved).
function Tracker.SetEnabled(on)
    Saved().enabled = on and true or nil
    if on then
        if not frame then
            Build()
        end
        frame:Show()
        Tracker.Refresh()
    elseif frame then
        frame:Hide()
    end
end

-- /wfm tracker
function Tracker.Toggle()
    Tracker.SetEnabled(not Tracker.IsEnabled())
    if Tracker.IsEnabled() then
        ns.Print("Tracker on. Drag its title to move it; right-click a quest for more. "
            .. "Type /wfm tracker again to hide it.")
    else
        ns.Print("Tracker hidden. Type /wfm tracker to bring it back.")
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("QUEST_LOG_UPDATE")
events:RegisterEvent("QUEST_ACCEPTED")
events:RegisterEvent("QUEST_REMOVED")
events:RegisterEvent("QUEST_TURNED_IN")
events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("UNIT_QUEST_LOG_CHANGED") -- a party member's quests changed
pcall(events.RegisterEvent, events, "SUPER_TRACKING_CHANGED")
events:SetScript("OnEvent", function(_, event)
    if not WaitForMeDB then
        return
    end
    if event == "PLAYER_ENTERING_WORLD" then
        if Tracker.IsEnabled() and not frame then
            Build()
            frame:Show()
        end
    end
    Tracker.Refresh()
end)
