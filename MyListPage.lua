-- Wait For Me: the My list tab. The quests you chose to catch up on, in your
-- own order (drag them around), with a priority flag, where you stand on each,
-- and where everyone in your group stands right now. Your own to-dos sit in
-- the same list (made in ToDoEditor.lua), with steps you tick by clicking.
-- Typing in the search box finds any quest in the game to add, even ones no
-- partner has. The list itself is kept in MyList.lua; this file draws it.

local _, ns = ...
local UI = ns.UI
local H = UI.ListHelpers -- status icons, level tags and notes, shared with ListPage.lua

local LINE_HEIGHT = 18
local STATUS_HEIGHT = 18
local NOTES_HEIGHT = 16
local BUTTON_WIDTH = 52   -- Go, Info and Add
local SMALL_WIDTH = 22    -- remove
local FLAG_LEFT = 14      -- the flag column, right of the drag grip
local DONE_COLOR = "|cff808080"
local CONFIRM_TIME = 3    -- seconds "Clear all" waits for the second click
local MAX_PARTY = 4
local MAX_RESULTS = 50    -- search results shown at once
local MIN_SEARCH = 2      -- letters to type before searching
local SCROLL_EDGE = 24    -- while dragging, this close to the top or bottom scrolls
local SCROLL_STEP = 6

local FLAT = "Interface\\Buttons\\WHITE8X8"
local TICK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:12:12|t" -- finished objectives
local BOX_TICKED = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14:14|t" -- a to-do step you ticked
local BOX_EMPTY = "|TInterface\\Buttons\\UI-CheckBox-Up:16:16:0:0:32:32:3:29:3:29|t" -- one you haven't

-- Where your icon and the name start: further right when the flag column shows.
local function BadgeLeft()
    return ns.MyList.FlagsShown() and 28 or 14
end
local function TextLeft()
    return BadgeLeft() + 18
end

local page
local stepInput -- the "+ Add a step" box, built the first time it opens
local drag -- the quest being dragged: { id, row, beforeID, afterID }

---------------------------------------------------------------------------
-- Small pieces
---------------------------------------------------------------------------

-- Shows a button's hover text (button.tip), if it has one.
local function AddTip(button)
    button:HookScript("OnEnter", function(self)
        if self.tip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(self.tip, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    button:HookScript("OnLeave", function()
        GameTooltip:Hide()
    end)
end

-- A status icon you can hover for its explanation (badge.tip), with an
-- optional name beside it.
local function MakeBadge(parent)
    local badge = CreateFrame("Frame", nil, parent)
    badge:SetSize(16, STATUS_HEIGHT)
    badge.icon = badge:CreateTexture(nil, "ARTWORK")
    badge.icon:SetSize(14, 14)
    badge.icon:SetPoint("LEFT")
    badge.name = badge:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    badge.name:SetPoint("LEFT", badge.icon, "RIGHT", 4, 0)
    badge:EnableMouse(true)
    badge:SetScript("OnEnter", H.ShowStatusTip)
    badge:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
    return badge
end

-- The drag grip: three short lines, like a handle.
local function MakeGrip(parent)
    local grip = CreateFrame("Frame", nil, parent)
    grip:SetSize(10, 12)
    for i = 1, 3 do
        local line = grip:CreateTexture(nil, "ARTWORK")
        line:SetTexture(FLAT)
        line:SetVertexColor(1, 1, 1, 0.35)
        line:SetSize(10, 2)
        line:SetPoint("TOPLEFT", 0, -(i - 1) * 4 - 1)
    end
    return grip
end

-- A little flag, drawn flat: a pole and a cloth. flag:SetPriority("high")
-- colors it; faint draws "normal" dimly, so the list isn't full of flags.
local function MakeFlag(parent, isButton)
    local flag = CreateFrame(isButton and "Button" or "Frame", nil, parent)
    flag:SetSize(12, 14)
    flag.pole = flag:CreateTexture(nil, "ARTWORK")
    flag.pole:SetTexture(FLAT)
    flag.pole:SetSize(2, 13)
    flag.pole:SetPoint("TOPLEFT", 1, -1)
    flag.cloth = flag:CreateTexture(nil, "ARTWORK")
    flag.cloth:SetTexture(FLAT)
    flag.cloth:SetSize(8, 6)
    flag.cloth:SetPoint("TOPLEFT", flag.pole, "TOPRIGHT", 0, 0)
    function flag:SetPriority(key, faint)
        local r, g, b = unpack(ns.MyList.PriorityInfo(key).rgb)
        local alpha = (faint and key == "normal") and 0.22 or 1
        self.pole:SetVertexColor(r, g, b, alpha * 0.9)
        self.cloth:SetVertexColor(r, g, b, alpha)
    end
    return flag
end

-- The right-click menu items for picking a priority, with a tick on the
-- current one.
local function PriorityItems(item)
    local items = {}
    local current = ns.MyList.GetPriority(item)
    for _, priority in ipairs(ns.MyList.PRIORITIES) do
        local label = "Priority: " .. priority.code .. priority.label .. "|r"
        if priority.key == current then
            label = label .. " " .. TICK
        end
        table.insert(items, { label = label, action = function()
            ns.MyList.SetPriority(item.id, priority.key)
            UI.RenderMyList()
        end })
    end
    return items
end

---------------------------------------------------------------------------
-- Building the page
---------------------------------------------------------------------------

function UI.BuildMyListPage(f)
    page = CreateFrame("Frame", nil, f)
    page:SetAllPoints()
    page:Hide()

    page.header = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    page.header:SetPoint("TOPLEFT", 18, -62)
    page.header:SetPoint("TOPRIGHT", -18, -62)
    page.header:SetJustifyH("LEFT")
    page.header:SetText("Search for any quest to add, or click \"+ Add your own\" for anything else.")

    -- "3 of 12 done"  [?]          [New to-do] [Hide flags] [Clear done] [Clear all]
    page.title = page:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    page.title:SetPoint("TOPLEFT", 18, -89)
    ns.Skin.Color(page.title, "muted")

    page.legendButton = UI.MakeButton(page, 22, "?", function() end)
    page.legendButton:SetHeight(20)
    page.legendButton:SetPoint("LEFT", page.title, "RIGHT", 10, 0)
    page.legend = H.BuildLegend(page.legendButton)
    page.legendButton:HookScript("OnEnter", function()
        page.legend:Show()
    end)
    page.legendButton:HookScript("OnLeave", function()
        page.legend:Hide()
    end)

    -- Clear all asks for a second click, so one slip doesn't empty your list.
    page.clearAll = UI.MakeButton(page, 70, "Clear all", function(self)
        if self.armedAt and GetTime() - self.armedAt < CONFIRM_TIME then
            self.armedAt = nil
            self:SetText("Clear all")
            ns.MyList.ClearAll()
            ns.Print("My list is empty now.")
            UI.RenderMyList(true)
            UI.RefreshTabs()
            return
        end
        local armedAt = GetTime()
        self.armedAt = armedAt
        self:SetText("Click again")
        C_Timer.After(CONFIRM_TIME, function()
            if self.armedAt == armedAt then
                self.armedAt = nil
                self:SetText("Clear all")
            end
        end)
    end)
    page.clearAll:SetPoint("TOPRIGHT", -18, -84)
    page.clearAll.tip = "Takes everything off My list, your own tasks too. Click twice to be sure."
    AddTip(page.clearAll)

    page.clearDone = UI.MakeButton(page, 78, "Clear done", function()
        local removed = ns.MyList.ClearDone()
        ns.Print(removed > 0 and ("Took %d done %s off My list."):format(removed,
            removed == 1 and "thing" or "things") or "Nothing done to clear.")
        UI.RenderMyList()
        UI.RefreshTabs()
    end)
    page.clearDone:SetPoint("RIGHT", page.clearAll, "LEFT", -4, 0)
    page.clearDone.tip = "Takes your own tasks that you've finished off My list."
    AddTip(page.clearDone)

    -- Shows or hides the flag column. The priorities stay; only the flags hide.
    page.flagsButton = UI.MakeButton(page, 78, "Hide flags", function()
        ns.MyList.SetFlagsShown(not ns.MyList.FlagsShown())
        UI.RenderMyList()
    end)
    page.flagsButton:SetPoint("RIGHT", page.clearDone, "LEFT", -4, 0)
    AddTip(page.flagsButton)

    page.newToDo = UI.MakeButton(page, 104, "+ Add your own", function()
        UI.ShowToDoEditor()
    end, "accent")
    page.newToDo:SetPoint("RIGHT", page.flagsButton, "LEFT", -4, 0)
    page.newToDo.tip = "Add something that isn't a quest, like \"Leatherworking to 115\", with steps to tick off and a goal "
        .. "the game can check for you."
    AddTip(page.newToDo)

    -- Show [All (12)] [High (3)] [Normal (8)] [Low (1)]
    page.showLabel = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    page.showLabel:SetPoint("TOPLEFT", 18, -118)
    page.showLabel:SetText("Show")
    ns.Skin.Color(page.showLabel, "muted")
    page.chips = {}
    local filters = { { key = "all", label = "All" } }
    for _, priority in ipairs(ns.MyList.PRIORITIES) do
        table.insert(filters, priority)
    end
    for i, filter in ipairs(filters) do
        local chip = UI.MakeButton(page, 60, filter.label, function(self)
            ns.MyList.SetFilter(self.filter)
            UI.RenderMyList(true)
        end)
        chip:SetHeight(20)
        chip.filter = filter.key
        chip.label = filter.label
        -- High, Normal and Low each show their flag before the name.
        if filter.key ~= "all" then
            chip.flag = MakeFlag(chip)
            chip.flag:SetPoint("LEFT", 6, 0)
            chip.flag:SetPriority(filter.key)
            local text = chip:GetFontString()
            text:ClearAllPoints()
            text:SetPoint("LEFT", chip.flag, "RIGHT", 3, 0)
        end
        if i == 1 then
            chip:SetPoint("LEFT", page.showLabel, "RIGHT", 10, 0)
        else
            chip:SetPoint("LEFT", page.chips[i - 1], "RIGHT", 4, 0)
        end
        page.chips[i] = chip
    end

    -- Its own row, so nothing overlaps in a narrow window:
    -- [Search quests to add      x] [Dungeons] [x]
    -- Search: find any quest in the game and add it.
    local search = ns.Skin.EditBox(page, 220, "Search quests to add")
    search:SetPoint("TOPLEFT", 18, -141)
    search:HookScript("OnTextChanged", function()
        ns.Try(UI.RenderMyList, true)
    end)
    search:HookScript("OnEnterPressed", search.ClearFocus)
    search:HookScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)
    ns.Skin.AddClearButton(search)
    page.search = search

    -- Quest log: every quest in your log, each with Info. Click again for My list.
    page.logButton = UI.MakeButton(page, 90, "Quest log", function()
        ns.Try(UI.ToggleQuestLog)
    end)
    page.logButton:SetHeight(20)
    page.logButton:SetPoint("LEFT", search, "RIGHT", 6, 0)
    page.logButton.tip = "See every quest in your quest log. Click again to go back to My list."
    AddTip(page.logButton)

    -- Dungeons: pick one to see all its quests.
    page.dungeonButton = UI.MakeButton(page, 110, "Dungeons", function()
        ns.Try(UI.ShowDungeonMenu)
    end)
    page.dungeonButton:SetHeight(20)
    page.dungeonButton:SetPoint("LEFT", page.logButton, "RIGHT", 4, 0)
    page.dungeonButton.tip = "Pick a dungeon to see all its quests."
    AddTip(page.dungeonButton)
    -- The x beside a picked dungeon: back to My list.
    page.dungeonClear = UI.MakeButton(page, 22, "×", function()
        UI.ClearDungeon()
    end)
    page.dungeonClear:SetHeight(20)
    page.dungeonClear:SetPoint("LEFT", page.dungeonButton, "RIGHT", 4, 0)
    page.dungeonClear.tip = "Back to My list."
    AddTip(page.dungeonClear)
    page.dungeonClear:Hide()

    ns.Skin.Divider(page, 168, 10, 10)
    page.scroll = ns.Skin.ScrollFrame(page)
    page.scroll:SetPoint("TOPLEFT", 16, -176)
    page.scroll:SetPoint("BOTTOMRIGHT", -28, 40)
    page.content = page.scroll.content
    -- A wider or narrower window: redraw, so the rows and their buttons fit.
    local lastWidth
    page.scroll:HookScript("OnSizeChanged", function(self)
        local width = math.floor(self:GetWidth())
        if page:IsVisible() and width ~= lastWidth then
            lastWidth = width
            ns.Try(UI.RenderMyList)
        end
    end)
    local bottomLine = ns.Skin.Divider(page, 0)
    bottomLine:ClearAllPoints()
    bottomLine:SetPoint("BOTTOMLEFT", 10, 34)
    bottomLine:SetPoint("BOTTOMRIGHT", -10, 34)
    page.rows = {}
    page.results = {}

    -- While dragging: a line in the accent color shows where the quest will land.
    page.dropLine = page.content:CreateTexture(nil, "OVERLAY")
    page.dropLine:SetTexture(FLAT)
    page.dropLine:SetHeight(2)
    page.dropLine:Hide()

    page.footer = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    page.footer:SetPoint("BOTTOMLEFT", 18, 14)
    page.footer:SetPoint("BOTTOMRIGHT", -24, 14)
    page.footer:SetJustifyH("LEFT")

    page:SetScript("OnHide", function()
        -- Closing the window (or another tab) leaves the dungeon: My list
        -- shows again next time.
        UI.ClearDungeon(true)
        UI.HideMenu()
        if stepInput then
            stepInput:Hide()
        end
    end)
    return page
end

---------------------------------------------------------------------------
-- Dragging quests to put them in order
---------------------------------------------------------------------------

-- Where the mouse is: pixels down from the top of the list, and its height
-- on screen.
local function CursorOffset()
    local _, y = GetCursorPosition()
    y = y / page.content:GetEffectiveScale()
    return page.content:GetTop() - y, y
end

-- Runs every frame while dragging: moves the drop line, and scrolls when the
-- mouse is near the top or bottom of the list.
local function DragUpdate(drag)
    local offset, y = CursorOffset()
    local rows = page.visible or {}
    local target -- the quest the dragged one will go in front of
    for _, row in ipairs(rows) do
        if offset < row.top + row.height / 2 then
            target = row
            break
        end
    end
    local lineY
    if target then
        drag.beforeID, drag.afterID = target.id, nil
        lineY = target.top - 5
    else
        local last = rows[#rows]
        drag.beforeID, drag.afterID = nil, last and last.id
        lineY = last and (last.top + last.height + 3) or 0
    end
    page.dropLine:ClearAllPoints()
    page.dropLine:SetPoint("TOPLEFT", page.content, "TOPLEFT", 0, -math.max(0, lineY))
    page.dropLine:SetPoint("RIGHT", page.content, "RIGHT")
    page.dropLine:SetVertexColor(ns.Skin.Accent())
    page.dropLine:Show()

    -- Near the edges, scroll so you can drag past what's on screen.
    local bar = page.scroll.bar
    local _, max = bar:GetMinMaxValues()
    if y > page.scroll:GetTop() - SCROLL_EDGE then
        bar:SetValue(math.max(0, bar:GetValue() - SCROLL_STEP))
    elseif y < page.scroll:GetBottom() + SCROLL_EDGE then
        bar:SetValue(math.min(max, bar:GetValue() + SCROLL_STEP))
    end
end

local dragger = CreateFrame("Frame")

local function StartDrag(row)
    if not row.itemID or drag then
        return
    end
    drag = { id = row.itemID, row = row }
    row:SetAlpha(0.4)
    UI.HideMenu()
    GameTooltip:Hide()
    dragger:SetScript("OnUpdate", function()
        if drag then
            ns.Try(DragUpdate, drag)
        end
    end)
end

local function StopDrag()
    if not drag then
        return
    end
    dragger:SetScript("OnUpdate", nil)
    page.dropLine:Hide()
    drag.row:SetAlpha(1)
    local moved = drag
    drag = nil
    if moved.beforeID then
        ns.MyList.MoveBefore(moved.id, moved.beforeID)
    elseif moved.afterID then
        ns.MyList.MoveAfter(moved.id, moved.afterID)
    end
    UI.RenderMyList()
end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------

-- Clicking a step (of a to-do or a quest), or the box on a to-do itself,
-- ticks it, and says so in chat when that finishes the to-do.
local function TickItem(id, step)
    local index = ns.MyList.Find(id)
    local item = index and ns.MyList.Get()[index]
    if not item then
        return
    end
    if not item.todo then
        -- A quest's step: just a checklist, the quest itself isn't touched.
        if step then
            ns.MyList.ToggleStep(id, step)
            UI.RenderMyList()
        end
        return
    end
    local wasDone = ns.MyList.IsDone(item)
    if step then
        ns.MyList.ToggleStep(id, step)
    elseif wasDone and not item.todo.checked then
        -- Finished by itself (goal reached, every step ticked): unticking the
        -- box can't undo that.
        ns.Print("%s finished by itself: the goal is reached and every step is ticked. "
            .. "Untick a step to open it again.", item.todo.title or "This task")
        return
    else
        ns.MyList.ToggleChecked(id)
    end
    if not wasDone and ns.MyList.IsDone(item) then
        local count, total = ns.MyList.Progress()
        ns.Print("Done: %s (%d of %d on My list).", item.todo.title or "task", count, total)
    end
    UI.RenderMyList()
    UI.RefreshTabs()
end

-- The little box that opens when you click "+ Add a step":
--   Add a step to Leatherworking to 115              [x]
--   [Get 40 hides                      ] [Add]
-- Enter adds the step and keeps the box open for the next one.
function UI.ShowStepInput(id)
    local index = ns.MyList.Find(id)
    local item = index and ns.MyList.Get()[index]
    if not item then
        return
    end
    if not stepInput then
        stepInput = CreateFrame("Frame", "WaitForMeStepInput", UIParent)
        stepInput:SetSize(300, 64)
        stepInput:SetFrameStrata("FULLSCREEN_DIALOG")
        stepInput:SetClampedToScreen(true)
        stepInput:EnableMouse(true)
        ns.Skin.Panel(stepInput, ns.Skin.colors.panel)
        tinsert(UISpecialFrames, "WaitForMeStepInput") -- Escape closes it
        stepInput.title = stepInput:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        stepInput.title:SetPoint("TOPLEFT", 8, -8)
        stepInput.title:SetPoint("RIGHT", -26, 0)
        stepInput.title:SetJustifyH("LEFT")
        stepInput.title:SetWordWrap(false)
        ns.Skin.Color(stepInput.title, "accent")
        local close = ns.Skin.CloseButton(stepInput)
        close:SetPoint("TOPRIGHT", -3, -3)
        stepInput.box = ns.Skin.EditBox(stepInput, 230, "Like \"Get 40 hides\"")
        stepInput.box:SetMaxLetters(80)
        stepInput.box:SetPoint("BOTTOMLEFT", 8, 8)
        local function Add()
            local cleaned = (stepInput.box:GetText() or ""):gsub("|", "/")
            local text = strtrim(cleaned)
            if text == "" then
                return
            end
            if ns.MyList.AddStep(stepInput.id, text) then
                stepInput.box:SetText("")
            else
                ns.Print("That's the most steps you can have (%d).", ns.MyList.MAX_STEPS)
                stepInput:Hide()
            end
            UI.RenderMyList()
            UI.RefreshTabs()
        end
        stepInput.box:HookScript("OnEnterPressed", function()
            ns.Try(Add)
        end)
        stepInput.box:HookScript("OnEscapePressed", function()
            stepInput:Hide()
        end)
        stepInput.add = UI.MakeButton(stepInput, 50, "Add", Add, "accent")
        stepInput.add:SetPoint("LEFT", stepInput.box, "RIGHT", 4, 0)
        stepInput:SetScript("OnHide", function(self)
            self.box:ClearFocus()
        end)
    end
    stepInput.id = id
    local itemName = item.todo and (item.todo.title or "your task")
        or ns.QuestData.GetName(item.id) or "this quest"
    stepInput.title:SetText("Add a Step to " .. itemName)
    stepInput.box:SetText("")
    -- Open just below the mouse.
    local x, y = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    stepInput:ClearAllPoints()
    stepInput:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale - 20, y / scale - 8)
    stepInput:Show()
    stepInput.box:SetFocus()
end

-- Returns row number i, making it if needed:
--   = [flag] [your icon] 3. [24] Gann's Reclamation           [Go][Info][x]
--       Party Members' Status: [icon] Divinley  [icon] Bob
--       Can pick it up · The Barrens · from Divinley
--       • objectives / Pick it up from ... / Needed first for ...
-- A to-do uses the same row, with its goal and steps as the lines under it.
local function GetRow(i)
    local row = page.rows[i]
    if row then
        return row
    end
    row = CreateFrame("Frame", nil, page.content)

    row.grip = MakeGrip(row)
    row.grip:SetPoint("TOPLEFT", 0, -2)
    -- The priority flag: click it to change the priority.
    row.flag = MakeFlag(row, true)
    row.flag:SetPoint("TOPLEFT", FLAG_LEFT, -1)
    row.flag:SetScript("OnClick", function(self)
        if self.item then
            ns.Try(function()
                UI.ShowMenu("Priority", PriorityItems(self.item))
            end)
        end
    end)
    row.flag:SetScript("OnEnter", function(self)
        if self.item then
            local info = ns.MyList.PriorityInfo(ns.MyList.GetPriority(self.item))
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(info.label .. " priority", unpack(info.rgb))
            GameTooltip:AddLine("Click to change it.", 0.7, 0.7, 0.7)
            GameTooltip:Show()
        end
    end)
    row.flag:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
    -- Your own status icon, left of the name.
    row.myBadge = MakeBadge(row)
    row.myBadge:SetHeight(LINE_HEIGHT)
    row.myBadge:SetPoint("TOPLEFT", BadgeLeft(), 1)
    row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.text:SetPoint("TOPLEFT", TextLeft(), 0)
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(true)

    -- Everyone in your group, each with their icon for this quest, right now.
    row.status = CreateFrame("Frame", nil, row)
    row.status:SetHeight(STATUS_HEIGHT)
    row.status:SetPoint("TOPLEFT", row.text, "BOTTOMLEFT", 0, -2)
    row.status:SetPoint("RIGHT")
    row.partyLabel = row.status:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.partyLabel:SetPoint("LEFT")
    row.partyLabel:SetText("Party Members' Status:")
    row.party = {}
    for b = 1, MAX_PARTY do
        local badge = MakeBadge(row.status)
        if b == 1 then
            badge:SetPoint("LEFT", row.partyLabel, "RIGHT", 8, 0)
        else
            badge:SetPoint("LEFT", row.party[b - 1], "RIGHT", 14, 0)
        end
        row.party[b] = badge
    end

    row.notes = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.notes:SetJustifyH("LEFT")
    row.notes:SetWordWrap(true)

    -- The magnifying glass in notes opens that quest in the Info window.
    row:EnableMouse(true)
    if row.SetHyperlinksEnabled then
        row:SetHyperlinksEnabled(true)
    end
    row:SetScript("OnHyperlinkEnter", function(self, link)
        local id = tonumber(link:match("^wfmquest:(%d+)"))
        if id then
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:AddLine(ns.QuestData.GetName(id) or "Quest", 1, 1, 1)
            GameTooltip:AddLine("Click to open it in the Info window: where to pick it up and what to do.",
                0.7, 0.7, 0.7, true)
            GameTooltip:Show()
        elseif link:match("^wfmstep:") or link:match("^wfmcheck:") then
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:AddLine("Click to tick it off, or to untick it.", 1, 1, 1)
            GameTooltip:Show()
        elseif link:match("^wfmaddstep:") then
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:AddLine("Click to add a step, like \"Get 40 hides\".", 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnHyperlinkLeave", function()
        GameTooltip:Hide()
    end)
    row:SetScript("OnHyperlinkClick", function(_, link)
        local id = tonumber(link:match("^wfmquest:(%d+)"))
        if id then
            ns.Try(ns.QuestData.ShowInfo, id)
            return
        end
        -- Steps: "wfmstep:todo3:2" is step 2 of a to-do, "wfmstep:783:1" step 1
        -- of quest 783. "wfmcheck:todo3" is the box on the to-do itself.
        -- A quest's id is a number; a to-do's is text.
        local itemID, step = link:match("^wfmstep:(%w+):(%d+)")
        if itemID then
            ns.Try(TickItem, tonumber(itemID) or itemID, tonumber(step))
            return
        end
        itemID = link:match("^wfmcheck:(%w+)")
        if itemID then
            ns.Try(TickItem, itemID)
            return
        end
        itemID = link:match("^wfmaddstep:(%w+)")
        if itemID then
            ns.Try(UI.ShowStepInput, tonumber(itemID) or itemID)
        end
    end)
    -- Right-click for the menu; drag to move.
    row:SetScript("OnMouseUp", function(self, mouseButton)
        if mouseButton == "RightButton" and self.menu then
            ns.Try(function()
                UI.ShowMenu(self.menu())
            end)
        end
    end)
    row:RegisterForDrag("LeftButton")
    row:SetScript("OnDragStart", function(self)
        ns.Try(StartDrag, self)
    end)
    row:SetScript("OnDragStop", function()
        ns.Try(StopDrag)
    end)

    -- Right to left: remove, Info, Go.
    local function Run(self)
        if self.action then
            self.action()
        end
    end
    row.remove = UI.MakeButton(row, SMALL_WIDTH, "×", Run)
    row.info = UI.MakeButton(row, BUTTON_WIDTH, "Info", Run)
    row.go = UI.MakeButton(row, BUTTON_WIDTH, "Go", Run, "accent")
    row.remove.tip = "Take it off My list."
    local previous
    for _, button in ipairs({ row.remove, row.info, row.go }) do
        button:SetHeight(20)
        if previous then
            button:SetPoint("RIGHT", previous, "LEFT", -2, 0)
        else
            button:SetPoint("TOPRIGHT")
        end
        AddTip(button)
        previous = button
    end

    page.rows[i] = row
    return row
end

-- Returns search result row number i, making it if needed:
--   [icon] [24] Gann's Reclamation · The Barrens          [Info][Add]
local function GetResultRow(i)
    local row = page.results[i]
    if row then
        return row
    end
    row = CreateFrame("Frame", nil, page.content)
    row:SetHeight(LINE_HEIGHT + 6)
    row.myBadge = MakeBadge(row)
    row.myBadge:SetHeight(LINE_HEIGHT)
    row.myBadge:SetPoint("TOPLEFT", 0, 1)
    row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.text:SetPoint("TOPLEFT", 20, 0)
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(false)
    local function Run(self)
        if self.action then
            self.action()
        end
    end
    row.add = UI.MakeButton(row, BUTTON_WIDTH, "Add", Run, "accent")
    row.add:SetHeight(20)
    row.add:SetPoint("TOPRIGHT")
    AddTip(row.add)
    row.info = UI.MakeButton(row, BUTTON_WIDTH, "Info", Run)
    row.info:SetHeight(20)
    row.info:SetPoint("RIGHT", row.add, "LEFT", -2, 0)
    page.results[i] = row
    return row
end

---------------------------------------------------------------------------
-- What goes in a row
---------------------------------------------------------------------------

-- "from Divinley, Bob", in their class colors, A to Z.
local function FromText(from)
    local names = {}
    for name in pairs(from or {}) do
        table.insert(names, name)
    end
    if #names == 0 then
        return nil
    end
    table.sort(names)
    for i, name in ipairs(names) do
        local classFile = from[name]
        names[i] = H.ClassColoredName(name, type(classFile) == "string" and classFile or nil)
    end
    return "from " .. table.concat(names, ", ")
end

-- The people in your group right now (not you), up to four:
--   { name, classFile, unit, sets }
-- sets is what you know about their quests (see Compare.PartnerSets), or nil if
-- you've never compared with them. In a raid, only people you've compared with.
local function GroupMembers()
    local members = {}
    local inRaid = IsInRaid()
    local count = inRaid and GetNumGroupMembers() or GetNumSubgroupMembers()
    local me = UnitName("player")
    for i = 1, count do
        local unit = (inRaid and "raid" or "party") .. i
        local full = GetUnitName(unit, true)
        local name = full and Ambiguate(full, "none")
        if name and name ~= me then
            local sets = ns.Compare.PartnerSets(name)
            if sets or not inRaid then
                local _, classFile = UnitClass(unit)
                table.insert(members, { name = name, classFile = classFile, unit = unit, sets = sets })
            end
        end
        if #members >= MAX_PARTY then
            break
        end
    end
    return members
end

-- True if the game says this group member has the quest in their log. (The
-- game only tells us that much about people we haven't compared with.)
local function UnitHasQuest(unit, id)
    if C_QuestLog and C_QuestLog.IsUnitOnQuest then
        local ok, onQuest = pcall(C_QuestLog.IsUnitOnQuest, unit, id)
        return ok and onQuest == true
    end
    return false
end

-- Where a group member stands on a quest, and the hover text for their icon.
-- mine is your own standing, for hints like "Ask them to share it".
local function MemberStatus(member, quest, mine)
    if member.sets then
        local standing = ns.Compare.PartnerStanding(quest, member.sets)
        return standing.state, H.StatusSentence(member.name, standing, quest.id, false, mine)
    end
    if UnitHasQuest(member.unit, quest.id) then
        return "log", ("%s has this quest in their log. Compare with them to see more, like whether "
            .. "they've finished it."):format(member.name)
    end
    return "unknown", ("Wait For Me doesn't know where %s stands yet. Compare with them once (you both "
        .. "need Wait For Me) and it stays up to date while you're grouped."):format(member.name)
end

-- The Info window shows your group too.
UI.GroupMembers = GroupMembers
UI.UnitHasQuest = UnitHasQuest

-- Adds the steps of a to-do or quest to lines, each with a box you click to
-- tick, then "+ Add a step" to add one without opening a form.
--   [x] Farm Thick Leather
--   [ ] Craft 20 Heavy Armor Kits
--   + Add a step
local function AddStepLines(lines, item)
    local steps = ns.MyList.Steps(item)
    for n, step in ipairs(steps) do
        local box = step.done and BOX_TICKED or BOX_EMPTY
        local text = step.done and H.Extra(step.text) or step.text
        table.insert(lines, ("|Hwfmstep:%s:%d|h%s %s|h"):format(item.id, n, box, text))
    end
    if #steps < ns.MyList.MAX_STEPS then
        table.insert(lines, ("|Hwfmaddstep:%s|h%s+ Add a step|r|h"):format(item.id, ns.Skin.AccentCode()))
    end
end

-- The lines under a quest:
--   Can pick it up · The Barrens · from Divinley
--   your objectives, if it's in your log ("Razormane Backstabber slain: 2/5")
--   • what to do next, and why it's on the list
local function Notes(item, quest, standing, done)
    local state = standing.state

    -- What your icon means, where, and who it came from.
    local info = H.STATUS[state].label
    local extra = {}
    if quest and quest.group then
        table.insert(extra, quest.group)
    end
    table.insert(extra, FromText(item.from))
    if #extra > 0 then
        info = info .. H.Extra("  ·  " .. table.concat(extra, "  ·  "))
    end
    if state == "done" then
        -- All grey once it's done: drop the other colors (names, the grey dots).
        local plain = info:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        return DONE_COLOR .. plain .. "|r"
    end
    if not quest then
        return info
    end
    local lines = { info }

    -- How far along you are, live from your quest log.
    if (state == "log" or state == "ready") and C_QuestLog and C_QuestLog.GetQuestObjectives then
        for _, objective in ipairs(C_QuestLog.GetQuestObjectives(quest.id) or {}) do
            if objective.text and objective.text ~= "" then
                if objective.finished then
                    table.insert(lines, TICK .. " " .. H.Extra(objective.text))
                else
                    table.insert(lines, "• " .. objective.text)
                end
            end
        end
    end

    -- What to do next, and why it's on the list.
    local notes = {}
    if state == "blocked" then
        table.insert(notes, { text = standing.reason, questID = standing.reasonID })
    elseif state == "available" then
        local giver = ns.QuestData.GiverText(quest.id)
        if giver then
            table.insert(notes, ("Pick it up from %s."):format(giver))
        end
    elseif state == "ready" then
        local ender = ns.QuestData.EnderText(quest.id)
        if ender then
            table.insert(notes, ("Turn it in to %s."):format(ender))
        end
    end
    -- Came along as an earlier step: say which quest it unlocks.
    if item.neededFor and not done[item.neededFor] then
        local name = ns.QuestData.GetName(item.neededFor)
        if name then
            table.insert(notes, { text = ("Needed first for %s."):format(name), questID = item.neededFor })
        end
    end
    local more = H.NotesText({ notes = notes })
    if more then
        table.insert(lines, more)
    end
    -- Your own steps for this quest, ticked by you.
    AddStepLines(lines, item)
    return table.concat(lines, "\n")
end

-- The lines under a to-do: its goal, live from the game, then its steps.
--   Goal: Leatherworking 87 / 125
--   [x] Farm Thick Leather
local function ToDoNotes(item, isDone)
    local todo = item.todo
    local lines = {}
    if todo.goal then
        local have, target, text = ns.MyList.GoalProgress(todo.goal)
        if have >= target then
            table.insert(lines, TICK .. " " .. H.Extra("Goal: " .. text))
        else
            table.insert(lines, "Goal: " .. text)
        end
    end
    AddStepLines(lines, item)
    if #lines == 0 then
        return ""
    end
    local notes = table.concat(lines, "\n")
    if isDone then
        -- All grey once it's done (the boxes stay clickable, to untick).
        notes = DONE_COLOR .. notes:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "|r"
    end
    return notes
end

-- The text at the top of the Info window: where you stand.
local function InfoStatus(quest, standing)
    local _, classFile = UnitClass("player")
    return H.StatusMarkup(standing.state) .. " " .. H.StatusSentence(
        H.ClassColoredName(UnitName("player"), classFile), standing, quest.id, true)
end

local function Removed()
    UI.RenderMyList()
    UI.RefreshTabs()
end

-- The right-click menu for a quest on My list.
local function RowMenu(item, name, quest, standing)
    local id = item.id
    return function()
        -- Priority: High / Normal / Low, with a tick on the current one.
        local items = PriorityItems(item)
        if item.todo then
            table.insert(items, { label = "Edit", action = function()
                UI.ShowToDoEditor(id)
            end })
        end
        table.insert(items, { label = "Move to top", action = function()
            ns.MyList.MoveTo(id, "top")
            UI.RenderMyList()
        end })
        table.insert(items, { label = "Move to bottom", action = function()
            ns.MyList.MoveTo(id, "bottom")
            UI.RenderMyList()
        end })
        table.insert(items, { label = "Remove from My list", action = function()
            ns.MyList.Remove(id)
            Removed()
        end })
        if quest then
            table.insert(items, { label = "Info", action = function()
                ns.QuestData.ShowInfo(id, InfoStatus(quest, standing))
            end })
            if #ns.MyList.Steps(item) > 0 then
                table.insert(items, { label = "Remove ticked steps", action = function()
                    ns.MyList.RemoveTickedSteps(id)
                    UI.RenderMyList()
                end })
            end
            if ns.IsInQuestLog(id) then
                table.insert(items, { label = "Abandon quest", action = function()
                    ns.AbandonQuest(id, name)
                end })
            end
        end
        return name, items
    end
end

-- Fills in the group line: an icon and name for each group member, as they
-- stand right now. Returns true if anyone is shown.
local function SetPartyLine(row, members, quest, mine)
    for b, badge in ipairs(row.party) do
        local member = members[b]
        if member and quest then
            local state, tip = MemberStatus(member, quest, mine)
            H.SetStatusIcon(badge.icon, state)
            badge.name:SetText(H.ClassColoredName(member.name, member.classFile))
            badge:SetWidth(18 + badge.name:GetStringWidth())
            badge.tip = { state = state, text = tip }
            badge:Show()
        else
            badge:Hide()
        end
    end
    local shown = quest ~= nil and #members > 0
    row.status:SetShown(shown)
    if shown then
        row.partyLabel:SetTextColor(ns.Skin.Accent())
    end
    return shown
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

-- Shows a message in the list area (an empty list, no search results, ...),
-- y pixels down. Returns the height used so far.
local function ShowMessage(text, y)
    if not page.message then
        page.message = page.content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        page.message:SetJustifyH("LEFT")
        ns.Skin.Color(page.message, "muted")
    end
    page.message:ClearAllPoints()
    page.message:SetPoint("TOPLEFT", 4, -(y + 4))
    page.message:SetWidth(page.content:GetWidth() - 8)
    page.message:SetText(text)
    page.message:Show()
    return y + page.message:GetStringHeight() + 12
end

local DrawResults, SearchMessages

-- Draws a list of quests to add (search results, or a dungeon's quests): the
-- ones in ids your race and class can do. Quests you haven't done come first,
-- then by level. query is what you typed, for the messages (nil for a dungeon).
local function RenderSearch(ids, query, listWidth, sets)
    local found = {}
    for _, id in ipairs(ids) do
        local quest = ns.QuestData.Get(id)
        if quest and ns.Compare.CanIDo(quest) then
            table.insert(found, { quest = quest, standing = ns.Compare.MyStanding(quest, sets) })
        end
    end
    table.sort(found, function(a, b)
        local aDone, bDone = a.standing.state == "done", b.standing.state == "done"
        if aDone ~= bDone then
            return bDone
        end
        if (a.quest.level or 0) ~= (b.quest.level or 0) then
            return (a.quest.level or 0) < (b.quest.level or 0)
        end
        return a.quest.name < b.quest.name
    end)

    local y, shown = DrawResults(found, listWidth)
    return SearchMessages(found, shown, query, y)
end

-- Draws rows of quests: { quest, standing } each, with Info and Add. An
-- entry with a title but no quest is one Wait For Me has no details for.
-- Returns the height used and how many rows were drawn.
-- startY, first: where to start, and the first row to use (the quest log
-- draws a zone at a time); keep: don't hide the rows after these.
DrawResults = function(found, listWidth, startY, first, keep)
    local y = startY or 0
    first = first or 1
    local shown = math.min(#found, MAX_RESULTS)
    for i = 1, shown do
        local quest, standing = found[i].quest, found[i].standing
        local row = GetResultRow(first + i - 1)
        if not quest then
            -- In your log, but not in Wait For Me's quest data.
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -y)
            row:SetWidth(listWidth)
            H.SetStatusIcon(row.myBadge.icon, standing.state)
            row.myBadge.tip = nil
            row.text:SetWidth(listWidth - 20 - 2 * (BUTTON_WIDTH + 2) - 4)
            row.text:SetText(found[i].title .. (found[i].zone and H.Extra("  ·  " .. found[i].zone) or ""))
            row.add:SetText("Add")
            row.add:SetEnabled(false)
            row.add.tip = nil
            row.info:SetEnabled(false)
            row:Show()
            y = y + LINE_HEIGHT + 6
        else
        row.info:SetEnabled(true)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -y)
        row:SetWidth(listWidth)
        H.SetStatusIcon(row.myBadge.icon, standing.state)
        row.myBadge.tip = { state = standing.state,
                            text = H.StatusSentence(UnitName("player"), standing, quest.id, true) }
        row.text:SetWidth(listWidth - 20 - 2 * (BUTTON_WIDTH + 2) - 4)
        row.text:SetText(H.LevelTag(quest.level, quest.requiredLevel) .. " " .. ns.Skin.DungeonMark(quest) .. quest.name
            .. ((quest.group or "") ~= "" and H.Extra("  ·  " .. quest.group) or ""))

        if standing.state == "done" then
            row.add:SetText("Done")
            row.add:SetEnabled(false)
            row.add.tip = nil
        elseif ns.MyList.Has(quest.id) then
            row.add:SetText("On list")
            row.add:SetEnabled(false)
            row.add.tip = nil
        else
            row.add:SetText("Add")
            row.add:SetEnabled(true)
            row.add.tip = "Add it to My list. Earlier quests you need first come along with it."
            row.add.action = function()
                ns.MyList.Add(quest.id)
                UI.RenderMyList()
                UI.RefreshTabs()
            end
        end
        row.info.action = function()
            ns.QuestData.ShowInfo(quest.id, InfoStatus(quest, standing))
        end
        row:Show()
        y = y + LINE_HEIGHT + 6
        end
    end
    if not keep then
        for i = first + shown, #page.results do
            page.results[i]:Hide()
        end
    end
    return y, shown
end

-- The messages under search results or a dungeon's quests.
SearchMessages = function(found, shown, query, y)
    if not query then
        if #found == 0 then
            y = ShowMessage("None of this dungeon's quests are for your race and class.", y)
        end
        page.footer:SetText(("%d quests for %s that your race and class can do. "
            .. "Click × beside its name to go back to My list."):format(#found, page.dungeon))
        return y
    end
    if #found == 0 then
        y = ShowMessage(("No quests found for \"%s\"."):format(query), y)
    elseif #found > shown then
        y = ShowMessage(("Showing %d of %d. Type more of the name to narrow it down."):format(shown, #found), y)
    end
    page.footer:SetText("Search covers every quest your race and class can do. Clear the box to see My list.")
    return y
end

-- A zone heading in the quest log view: "[-] The Barrens (3)". Click to
-- close or open it.
local function LogHeader(index, text, y, listWidth, onClick)
    page.logHeaders = page.logHeaders or {}
    local header = page.logHeaders[index]
    if not header then
        header = CreateFrame("Button", nil, page.content)
        header.text = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        header.text:SetPoint("LEFT", 4, 0)
        header.text:SetJustifyH("LEFT")
        local glow = header:CreateTexture(nil, "HIGHLIGHT")
        glow:SetTexture(FLAT)
        glow:SetAllPoints()
        glow:SetVertexColor(1, 1, 1, 0.06)
        header.line = header:CreateTexture(nil, "ARTWORK")
        header.line:SetTexture(FLAT)
        header.line:SetHeight(1)
        header.line:SetPoint("BOTTOMLEFT")
        header.line:SetPoint("BOTTOMRIGHT")
        header:SetScript("OnClick", function(self)
            ns.Try(self.onClick)
        end)
        page.logHeaders[index] = header
    end
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT", 0, -y)
    header:SetSize(listWidth, 22)
    header.text:SetWidth(listWidth - 8)
    header.text:SetText(text)
    local r, g, b = ns.Skin.Accent()
    header.line:SetVertexColor(r, g, b, 0.35)
    header.onClick = onClick
    header:Show()
    return y + 26
end

-- Your quest log as rows, grouped by the zones the game's quest log uses.
-- The zone you're in comes first, then the rest A to Z; inside each zone,
-- easiest first. Each zone can be closed.
local function RenderQuestLog(listWidth, sets)
    local zones, byName = {}, {}
    local total, ready = 0, 0
    local zone = "Other"
    for i = 1, MAX_QUEST_LOG_LINES or 75 do
        local title, isHeader, questID, _
        if C_QuestLog and C_QuestLog.GetInfo then
            local info = C_QuestLog.GetInfo(i)
            if not info then
                break
            end
            title, isHeader, questID = info.title, info.isHeader, info.questID
        elseif GetQuestLogTitle then
            local header, id
            title, _, _, header, _, _, _, id = GetQuestLogTitle(i)
            if not title then
                break
            end
            isHeader, questID = header, id
        else
            break
        end
        if isHeader then
            zone = title or "Other"
        elseif questID and questID > 0 then
            local quest = ns.QuestData.Get(questID)
            -- No zone on the row itself: the heading above it says it.
            local entry = { quest = quest, title = title }
            if quest then
                entry.standing = ns.Compare.MyStanding(quest, sets)
                entry.quest = setmetatable({ group = "" }, { __index = quest })
            else
                entry.standing = { state = sets.ready[questID] and "ready" or "log" }
            end
            if not byName[zone] then
                byName[zone] = { name = zone, quests = {} }
                table.insert(zones, byName[zone])
            end
            table.insert(byName[zone].quests, entry)
            total = total + 1
            if entry.standing.state == "ready" then
                ready = ready + 1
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
    local function Level(entry)
        return entry.quest and entry.quest.level or 999
    end
    for _, group in ipairs(zones) do
        table.sort(group.quests, function(a, b)
            if Level(a) ~= Level(b) then
                return Level(a) < Level(b)
            end
            return (a.title or "") < (b.title or "")
        end)
    end

    page.logClosed = page.logClosed or {}
    local y, nextRow = 0, 1
    for index, group in ipairs(zones) do
        local closed = page.logClosed[group.name]
        local text = ("%s[%s]|r %s %s"):format(ns.Skin.AccentCode(), closed and "+" or "-", group.name,
            H.Extra(("(%d)"):format(#group.quests)))
        if IsHere(group.name) then
            text = text .. H.Extra("  ·  you're here")
        end
        y = LogHeader(index, text, y, listWidth, function()
            page.logClosed[group.name] = not page.logClosed[group.name] or nil
            UI.RenderMyList()
        end)
        if not closed then
            local shown
            y, shown = DrawResults(group.quests, listWidth, y, nextRow, true)
            nextRow = nextRow + shown
            y = y + 4
        end
    end
    for i = nextRow, #page.results do
        page.results[i]:Hide()
    end
    for i = #zones + 1, #(page.logHeaders or {}) do
        page.logHeaders[i]:Hide()
    end
    if total == 0 then
        y = ShowMessage("Your quest log is empty.", y)
    end
    page.footer:SetText(("%d quests in your log, %d ready to turn in. Click Quest log or × to go back to My list.")
        :format(total, ready))
    return y
end

-- Hides the quest log's zone headings (when showing anything else).
local function HideLogHeaders()
    for _, header in ipairs(page.logHeaders or {}) do
        header:Hide()
    end
end

-- Remembers the picked dungeon (nil for none) and shows it on its button,
-- with the x beside it while one is picked.
local function SetDungeon(name)
    page.dungeon = name
    local button = page.dungeonButton
    button:SetText(name or "Dungeons")
    button:SetWidth(math.max(110, button:GetFontString():GetStringWidth() + 20))
    button:SetStyle(name and "accent" or nil)
    if name then
        page.questLog = nil
    end
    page.logButton:SetStyle(page.questLog and "accent" or nil)
    page.dungeonClear:SetShown(name ~= nil or page.questLog == true)
end

-- Shows your quest log in place of My list, or My list again.
function UI.ToggleQuestLog()
    local on = not page.questLog
    SetDungeon(nil)
    page.questLog = on or nil
    SetDungeon(nil) -- updates the buttons
    if on and (page.search:GetText() or "") ~= "" then
        page.search:SetText("") -- redraws by itself
    else
        UI.RenderMyList(true)
    end
end

-- Shows a dungeon's quests in place of My list, or My list again with nil.
local function ShowDungeon(name)
    SetDungeon(name)
    if name and (page.search:GetText() or "") ~= "" then
        page.search:SetText("") -- redraws by itself
    else
        UI.RenderMyList(true)
    end
end

-- Back to My list. quiet: only forget the dungeon, don't redraw (the page
-- is closing).
function UI.ClearDungeon(quiet)
    if not (page and (page.dungeon or page.questLog)) then
        return
    end
    page.questLog = nil
    if quiet then
        SetDungeon(nil)
    else
        ShowDungeon(nil)
    end
end

-- The dungeon menu: every dungeon with quests your race and class can do,
-- easiest first, with its quests' level range. "Back to My list" on top while
-- one is showing.
function UI.ShowDungeonMenu()
    local list = {}
    for name, ids in pairs(ns.QuestData.Dungeons()) do
        local low, high, count = nil, nil, 0
        for _, id in ipairs(ids) do
            local quest = ns.QuestData.Get(id)
            if quest and ns.Compare.CanIDo(quest) then
                count = count + 1
                local level = quest.level
                if level and level > 0 then
                    low = math.min(low or level, level)
                    high = math.max(high or level, level)
                end
            end
        end
        if count > 0 then
            table.insert(list, { name = name, low = low or 0, high = high or 0 })
        end
    end
    table.sort(list, function(a, b)
        if a.low ~= b.low then
            return a.low < b.low
        end
        return a.name < b.name
    end)
    local items = {}
    if page.dungeon then
        table.insert(items, { label = "Back to My list", action = function()
            ShowDungeon(nil)
        end })
    end
    for _, dungeon in ipairs(list) do
        local range = ""
        if dungeon.low > 0 then
            range = dungeon.low == dungeon.high and ("  (%d)"):format(dungeon.low)
                or ("  (%d-%d)"):format(dungeon.low, dungeon.high)
        end
        table.insert(items, { label = ns.Skin.DungeonIcon() .. dungeon.name .. range, action = function()
            ShowDungeon(dungeon.name)
        end })
    end
    UI.ShowMenu("Pick a dungeon", items)
end

function UI.RenderMyList(resetScroll)
    local window = UI.GetWindow()
    if not (window and window:IsShown() and UI.selected == UI.MYLIST and page) then
        return
    end
    if drag then
        return -- redrawn when the drag ends
    end

    local sets = ns.Compare.MyQuestSets()
    -- Quests you've already turned in come off the list (say, ones you finished
    -- before this version, or while the window was closed).
    local removed = ns.MyList.RemoveDoneQuests(sets.done)
    if #removed > 0 then
        ns.Print("Took %s off My list: you've turned %s in.", table.concat(removed, ", "),
            #removed == 1 and "it" or "them")
        UI.RefreshTabs()
    end
    local list = ns.MyList.Get()
    local doneCount, total = ns.MyList.Progress(sets.done)
    -- "12 to do", or "12 to do · 2 done" with finished to-dos still on it.
    if doneCount > 0 then
        page.title:SetFormattedText("%d to do  ·  %d done", total - doneCount, doneCount)
    else
        page.title:SetFormattedText("%d to do", total)
    end
    page.clearDone:SetEnabled(doneCount > 0)
    page.clearAll:SetEnabled(total > 0)

    -- The priority chips: "High (3)", the chosen one highlighted.
    local filter = ns.MyList.GetFilter()
    local counts = { all = #list }
    for _, item in ipairs(list) do
        local key = ns.MyList.GetPriority(item)
        counts[key] = (counts[key] or 0) + 1
    end
    for _, chip in ipairs(page.chips) do
        chip:SetText(("%s (%d)"):format(chip.label, counts[chip.filter] or 0))
        chip:SetWidth(math.ceil(chip:GetFontString():GetStringWidth()) + (chip.flag and 31 or 16))
        chip:SetStyle(chip.filter == filter and "accent" or nil)
    end

    local listWidth = page.scroll:GetWidth()
    if listWidth < 100 then
        listWidth = window:GetWidth() - 52
    end
    page.content:SetWidth(listWidth)
    if page.message then
        page.message:Hide()
    end

    -- Typing in the search box shows search results instead of the list;
    -- picking a dungeon shows its quests. Typing a search leaves the dungeon.
    local query = strtrim(page.search:GetText() or "")
    if query ~= "" and (page.dungeon or page.questLog) then
        page.questLog = nil
        SetDungeon(nil)
    end
    if not page.questLog then
        HideLogHeaders()
    end
    if page.questLog then
        for _, row in ipairs(page.rows) do
            row:Hide()
        end
        local y = RenderQuestLog(listWidth, sets)
        page.content:SetHeight(math.max(1, y))
        if resetScroll then
            page.scroll:ScrollToTop()
        end
        return
    end
    if page.dungeon then
        for _, row in ipairs(page.rows) do
            row:Hide()
        end
        local y = RenderSearch(ns.QuestData.Dungeons()[page.dungeon] or {}, nil, listWidth, sets)
        page.content:SetHeight(math.max(1, y))
        if resetScroll then
            page.scroll:ScrollToTop()
        end
        return
    end
    if query ~= "" then
        for _, row in ipairs(page.rows) do
            row:Hide()
        end
        local y
        if #query < MIN_SEARCH then
            for _, row in ipairs(page.results) do
                row:Hide()
            end
            y = ShowMessage("Keep typing a quest's name...", 0)
        else
            y = RenderSearch(ns.QuestData.Search(query), query, listWidth, sets)
        end
        page.content:SetHeight(math.max(1, y))
        if resetScroll then
            page.scroll:ScrollToTop()
        end
        return
    end
    for _, row in ipairs(page.results) do
        row:Hide()
    end
    page.footer:SetText("Drag to move things around. Click a flag, or right-click, for its priority.")
    page.flagsButton:SetText(ns.MyList.FlagsShown() and "Hide flags" or "Show flags")
    page.flagsButton.tip = ns.MyList.FlagsShown()
        and "Hides the flag column. Your priorities stay, and the Show buttons still work."
        or "Shows each quest's priority flag again."

    local members = GroupMembers()
    local canGo = ns.QuestData.CanSetArrow()
    local me = UnitName("player")
    local showFlags = ns.MyList.FlagsShown()
    local textLeft = TextLeft()
    local y, n = 0, 0
    page.visible = {} -- where each shown quest is, for dragging

    for position, item in ipairs(list) do
        if filter == "all" or ns.MyList.GetPriority(item) == filter then
            n = n + 1
            local row = GetRow(n)
            local id = item.id
            local todo = item.todo
            local quest = not todo and ns.QuestData.Get(id) or nil
            local name, standing, isDone
            if todo then
                name = todo.title or "Task"
                isDone = ns.MyList.IsDone(item, sets.done)
                standing = { state = isDone and "done" or "todo" }
            else
                name = (quest and quest.name) or ns.QuestData.GetName(id) or ("Quest " .. id)
                standing = quest and ns.Compare.MyStanding(quest, sets)
                    or { state = sets.done[id] and "done" or "available" }
                isDone = standing.state == "done"
            end
            row.itemID = id

            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -y)
            row:SetWidth(listWidth)
            row:SetAlpha(1)

            -- The flag column (unless you hid it), then your icon and the name.
            row.flag.item = item
            row.flag:SetPriority(ns.MyList.GetPriority(item), true)
            row.flag:SetAlpha(isDone and 0.5 or 1)
            row.flag:SetShown(showFlags)
            row.myBadge:SetPoint("TOPLEFT", BadgeLeft(), 1)
            row.text:SetPoint("TOPLEFT", textLeft, 0)

            -- Buttons. A quest: Go only while it's still to do (and with
            -- TomTom), Info for quests we know. A to-do: Edit.
            local buttonSpace = SMALL_WIDTH + 2
            row.go:SetShown(canGo and quest ~= nil and not isDone)
            row.info:SetShown(quest ~= nil or todo ~= nil)
            row.info:SetText(todo and "Edit" or "Info")
            row.info.tip = todo and "Change its name, goal or steps." or nil
            for _, button in ipairs({ row.info, row.go }) do
                if button:IsShown() then
                    buttonSpace = buttonSpace + BUTTON_WIDTH + 2
                end
            end
            buttonSpace = buttonSpace + 4
            row.remove.action = function()
                ns.MyList.Remove(id)
                Removed()
            end
            row.info.action = function()
                if todo then
                    UI.ShowToDoEditor(id)
                else
                    ns.QuestData.ShowInfo(id, InfoStatus(quest, standing))
                end
            end
            row.go.action = function()
                UI.GoToQuest(quest, standing.state)
            end
            row.menu = RowMenu(item, name, quest, standing)

            -- [your icon] "3. [24] Gann's Reclamation", grey once it's done.
            -- The number is its place in the whole list, even when filtered.
            H.SetStatusIcon(row.myBadge.icon, standing.state)
            local tip
            if todo then
                tip = isDone and "You've finished this. Click the box beside the name to untick it."
                    or "Your own task. Click the box beside the name when you're done, or tick off the steps as you go."
            elseif quest then
                tip = H.StatusSentence(me, standing, id, true)
            else
                tip = H.STATUS[standing.state].label
            end
            row.myBadge.tip = { state = standing.state, text = tip }
            row.text:SetWidth(listWidth - textLeft - buttonSpace)
            if todo then
                -- "[box] 3. Leatherworking to 115": click the box (or the name)
                -- to tick the whole task off.
                row.text:SetText(("|Hwfmcheck:%s|h%s %s%d. %s%s|h"):format(id, isDone and BOX_TICKED or BOX_EMPTY,
                    isDone and DONE_COLOR or "", position, name, isDone and "|r" or ""))
            elseif isDone then
                row.text:SetText(("%s%d. [%s] %s|r"):format(DONE_COLOR, position,
                    (quest and quest.level and quest.level > 0) and quest.level or "?", name))
            else
                row.text:SetText(("%d. %s %s%s"):format(position,
                    H.LevelTag(quest and quest.level, quest and quest.requiredLevel), ns.Skin.DungeonMark(quest), name))
            end

            -- Your group, as they stand right now (quests only); then the notes.
            local hasParty = SetPartyLine(row, members, quest, standing)
            local notes
            if todo then
                notes = ToDoNotes(item, isDone)
            else
                notes = Notes(item, quest, standing, sets.done)
            end
            row.notes:ClearAllPoints()
            if hasParty then
                row.notes:SetPoint("TOPLEFT", row.status, "BOTTOMLEFT", 0, -1)
            else
                row.notes:SetPoint("TOPLEFT", row.text, "BOTTOMLEFT", 0, -2)
            end
            row.notes:SetWidth(listWidth - textLeft - buttonSpace)
            row.notes:SetText(notes)
            row:Show()

            local height = math.max(LINE_HEIGHT, math.ceil(row.text:GetStringHeight()) + 4)
            if hasParty then
                height = height + STATUS_HEIGHT
            end
            if notes ~= "" then
                height = height + math.max(NOTES_HEIGHT, math.ceil(row.notes:GetStringHeight()) + 4)
            end
            row:SetHeight(height)
            table.insert(page.visible, { id = id, top = y, height = height })
            y = y + height + 10 -- a little space between quests
        end
    end

    for i = n + 1, #page.rows do
        page.rows[i]:Hide()
    end

    -- Nothing to show: say why, and how to add quests.
    if #list == 0 then
        y = ShowMessage("Nothing on My list yet.\n\nOpen a partner's tab and click the + beside a quest, "
            .. "or one of the \"Add all\" buttons. Or type in \"Search quests to add\" above to add any quest "
            .. "in the game. Quests you need to do first come along by themselves.\n\n"
            .. "Click \"+ Add your own\" for anything that isn't a quest, like leveling a profession.", 0)
    elseif n == 0 then
        y = ShowMessage("Nothing with this priority. Click a flag to change a priority, or click All.", 0)
    end

    page.content:SetHeight(math.max(1, y))
    if resetScroll then
        page.scroll:ScrollToTop()
    end
end
