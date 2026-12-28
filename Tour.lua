-- Wait For Me: the quick tour. A few short steps, each lighting up the real
-- button it talks about, with a small card beside it:
--
--   +--------------------------------------+
--   | My list                  Step 3 of 5 |
--   | Your to-do list. Drag quests to ...  |
--   | Skip tour             [Back] [Next]  |
--   +--------------------------------------+
--
-- It starts by itself the first time someone opens the window (once per
-- account). People who used Wait For Me before the tour existed get one chat
-- line about it instead (see WaitForMe.lua). "/wfm tour" or the "Take the
-- tour" button on the Dashboard shows it again any time.

local _, ns = ...
local UI = ns.UI

local Tour = {}
ns.Tour = Tour

local CARD_WIDTH = 290
local GLOW_PAD = 4 -- how far the highlight sits outside the button

local card, glow  -- built the first time the tour runs
local stepIndex   -- the step showing, or nil when the tour isn't running

---------------------------------------------------------------------------
-- The steps
---------------------------------------------------------------------------
-- Each step: the tab to open, then what to light up (a frame, two frames to
-- light up everything between them, or nil for none), a title and the text.
-- A step can say something else when what it points at isn't there yet.

local function Window()
    return UI.GetWindow()
end

-- The first tab for someone you've compared with, or nil.
local function FirstPartner()
    return ns.Compare.GetPartners()[1]
end

local function Tab(key)
    for _, tab in ipairs(Window().tabs) do
        if tab:IsShown() and tab.partner == key then
            return tab
        end
    end
end

local STEPS = {
    {
        title = "Compare with a friend",
        open = function()
            return nil -- the Dashboard
        end,
        target = function()
            local page = Window().comparePage
            for _, row in ipairs(page.memberRows) do
                if row:IsShown() then
                    return row.compare
                end
            end
            return page.note:IsShown() and page.note or page.groupLabel
        end,
        text = "Start here. Group up with a friend, then click Compare beside their name. "
            .. "They need Wait For Me too, and they'll get a popup to accept.",
    },
    {
        title = "Your progress",
        open = function()
            return nil -- the Dashboard
        end,
        target = function()
            return Window().comparePage.zoneScroll
        end,
        text = "Where you are and the zones you're partway through, with a ring showing how much you've done. "
            .. "Open Zones or Dungeons to see them all. Click any card to see its quests.",
    },
    {
        title = "Their tab",
        open = function()
            return FirstPartner() -- their tab, or stay on the Dashboard if there isn't one
        end,
        target = function()
            local partner = FirstPartner()
            return partner and Tab(partner) or Tab(nil)
        end,
        text = function()
            local lead = FirstPartner() and "Each friend you compare with gets a tab, like this one. "
                or "After you compare, each friend gets a tab up here. "
            return lead .. "It lists the quests you need to catch up on and what they need. "
                .. "Click + beside a quest to put it on My list, or Share to send them one from your log."
        end,
    },
    {
        title = "My list",
        open = function()
            return UI.MYLIST
        end,
        target = function()
            return Tab(UI.MYLIST)
        end,
        text = "Your to-do list. Drag things to put them in order, and click a flag to set a priority. "
            .. "Right-click anything for more, like Info. Quests come off by themselves when you turn them in.",
    },
    {
        title = "Find any quest",
        open = function()
            return UI.MYLIST
        end,
        target = function()
            local page = Window().myListPage
            return { page.search, page.dungeonButton }
        end,
        text = "Search for any quest in the game to add it, or click Dungeons to see every quest in a dungeon.",
    },
    {
        title = "Add your own",
        open = function()
            return UI.MYLIST
        end,
        target = function()
            return Window().myListPage.newToDo
        end,
        text = "For anything that isn't a quest, like \"Leatherworking to 115\". "
            .. "Give it steps to tick off, or a goal the game checks for you.",
    },
}

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

-- The glowing outline around what a step points at.
local function BuildGlow()
    glow = CreateFrame("Frame", nil, UIParent)
    glow:SetFrameStrata("FULLSCREEN")
    local edges = ns.Skin.Border(glow, { 1, 1, 1, 1 })
    edges.TOP:SetHeight(2) -- a bit thicker than the usual outline
    edges.BOTTOM:SetHeight(2)
    edges.LEFT:SetWidth(2)
    edges.RIGHT:SetWidth(2)
    glow.edges = edges
    -- A slow pulse, so it catches the eye without flashing.
    glow:SetScript("OnUpdate", function(self, elapsed)
        self.time = (self.time or 0) + elapsed
        self:SetAlpha(0.6 + 0.4 * math.abs(math.sin(self.time * 2.5)))
    end)
    glow:Hide()
end

local function BuildCard()
    card = CreateFrame("Frame", "WaitForMeTour", UIParent)
    card:SetWidth(CARD_WIDTH)
    card:SetFrameStrata("FULLSCREEN_DIALOG")
    card:SetClampedToScreen(true)
    card:EnableMouse(true)
    ns.Skin.Panel(card, ns.Skin.colors.panel)
    tinsert(UISpecialFrames, "WaitForMeTour") -- Escape ends the tour

    card.title = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    card.title:SetPoint("TOPLEFT", 12, -10)
    card.title:SetJustifyH("LEFT")
    ns.Skin.Color(card.title, "accent")

    card.count = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.count:SetPoint("TOPRIGHT", -12, -11)
    ns.Skin.Color(card.count, "muted")

    card.text = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    card.text:SetPoint("TOPLEFT", card.title, "BOTTOMLEFT", 0, -6)
    card.text:SetWidth(CARD_WIDTH - 24)
    card.text:SetJustifyH("LEFT")
    card.text:SetSpacing(2)

    card.next = UI.MakeButton(card, 64, "Next", function()
        Tour.Show(stepIndex + 1)
    end, "accent")
    card.next:SetPoint("BOTTOMRIGHT", -10, 10)
    card.back = UI.MakeButton(card, 64, "Back", function()
        Tour.Show(stepIndex - 1)
    end)
    card.back:SetPoint("RIGHT", card.next, "LEFT", -4, 0)

    card.skip = UI.MakeButton(card, 74, "Skip tour", function()
        Tour.Stop()
    end)
    card.skip:SetPoint("BOTTOMLEFT", 10, 10)

    -- However it closes (Skip, Escape, the window closing), the tour is over.
    card:SetScript("OnHide", function()
        if stepIndex then
            Tour.Stop()
        end
    end)
    card:Hide()
end

-- Lights up target (a frame, or { first, last } for everything between),
-- and puts the card under it, or over it if there's no room below.
-- With no target, the card sits in the middle of the window.
local function Place(target)
    local window = Window()
    local first, last = target, target
    if type(target) == "table" and not target.GetObjectType then
        first, last = target[1], target[2]
    end
    card:ClearAllPoints()
    if not (first and last and first:IsVisible() and last:IsVisible()) then
        glow:Hide()
        card:SetPoint("CENTER", window, "CENTER")
        return
    end
    glow:ClearAllPoints()
    glow:SetPoint("TOPLEFT", first, "TOPLEFT", -GLOW_PAD, GLOW_PAD)
    glow:SetPoint("BOTTOMRIGHT", last, "BOTTOMRIGHT", GLOW_PAD, -GLOW_PAD)
    local r, g, b = ns.Skin.Accent()
    for _, edge in pairs(glow.edges) do
        edge:SetVertexColor(r, g, b, 1)
    end
    glow:Show()

    local bottom = last:GetBottom() or 0
    local scale = last:GetEffectiveScale() / UIParent:GetEffectiveScale()
    if bottom * scale > card:GetHeight() + 40 then
        card:SetPoint("TOPLEFT", first, "BOTTOMLEFT", 0, -(GLOW_PAD + 10))
    else
        card:SetPoint("BOTTOMLEFT", first, "TOPLEFT", 0, GLOW_PAD + 10)
    end
end

---------------------------------------------------------------------------
-- Running it
---------------------------------------------------------------------------

-- Shows step i (past the last one ends the tour).
function Tour.Show(i)
    if i > #STEPS then
        Tour.Stop(true)
        return
    end
    i = math.max(1, i)
    local step = STEPS[i]
    stepIndex = i

    -- Open the step's tab first, so what it points at is on screen.
    local tab = step.open()
    if UI.selected ~= tab then
        UI.selected = tab
        UI.ShowPage()
    end

    card.title:SetText(step.title)
    card.count:SetFormattedText("Step %d of %d", i, #STEPS)
    card.text:SetText(type(step.text) == "function" and step.text() or step.text)
    card.back:SetShown(i > 1)
    card.next:SetText(i == #STEPS and "Done" or "Next")
    card:SetHeight(10 + card.title:GetStringHeight() + 6 + card.text:GetStringHeight() + 14 + 22 + 10)
    card:Show()
    Place(step.target())
end

-- Starts the tour from the first step, opening the window if it's closed.
function Tour.Start()
    local window = Window()
    if not (window and window:IsShown()) then
        UI.Toggle()
        window = Window()
    end
    if not card then
        BuildCard()
        BuildGlow()
        -- Closing the window ends the tour too.
        window:HookScript("OnHide", function()
            if stepIndex then
                Tour.Stop()
            end
        end)
    end
    Tour.Show(1)
end

-- Ends the tour. finished: they went through every step (vs skipping).
function Tour.Stop(finished)
    stepIndex = nil
    WaitForMeDB.tourSeen = true
    if glow then
        glow:Hide()
    end
    if card and card:IsShown() then
        card:Hide()
    end
    if finished then
        ns.Print("That's the tour! Type /wfm tour to see it again.")
    else
        ns.Print("Tour skipped. Type /wfm tour any time to see it.")
    end
end

-- Called when the window opens: starts the tour the very first time.
function Tour.MaybeStart()
    if not WaitForMeDB.tourSeen and not stepIndex then
        -- A moment later, so the window has finished drawing.
        C_Timer.After(0.1, function()
            local window = Window()
            if window and window:IsShown() and not WaitForMeDB.tourSeen and not stepIndex then
                ns.Try(Tour.Start)
            end
        end)
    end
end
