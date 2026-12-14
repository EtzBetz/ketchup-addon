-- Quest Ketchup screenshot run. Dev tool, never shipped: installed by
-- tools\screenshots.ps1 -Install next to the addon.
--
-- /ketchupshots stages every view the CurseForge page shows, takes a PNG
-- screenshot of each and records where the view sits on screen. Partners and
-- group members show invented names meanwhile, and the rest of the game UI is
-- invisible. Afterwards /reload (writes
-- the records to SavedVariables) and run tools\screenshots.ps1, which crops
-- the shots into dist\screenshots.
local K = QuestKetchup
if not K then return end

local DEMO_KEY = "Tomato Redbeard" -- the made-up partner the shots show
local ALIASES = { "Basil Greenleaf", "Pepper Saltmane", "Mustard Goldhorn", "Chili Emberfoot" }

-- Well-known classic quests the made-up partner has done. On an English
-- client the run checks each ID against its name and reports mismatches.
local FAMOUS = {
    Horde = {
        { 4641, "Your Place in the World" }, { 5441, "Lazy Peons" }, { 4921, "Lost in Battle" },
        { 869, "Raptor Thieves" }, { 844, "Plainstrider Menace" }, { 6383, "The Ashenvale Hunt" },
        { 2, "Sharptalon's Claw" }, { 5726, "Hidden Enemies" }, { 1048, "Into The Scarlet Monastery" },
        { 5561, "Kodo Roundup" },
    },
    Alliance = {
        { 783, "A Threat Within" }, { 7, "Kobold Camp Cleanup" }, { 176, "Wanted: Hogger" },
        { 2158, "Rest and Relaxation" }, { 1249, "The Missing Diplomat" }, { 166, "The Defias Brotherhood" },
    },
    Both = { { 338, "The Green Hills of Stranglethorn" }, { 5944, "In Dreams" }, { 2882, "Cuergo's Gold" } },
}

-- More made-up partners, only to fill the partner list: name, class, level
-- difference to mine, hours since their data, and how it came.
local FRIENDS = {
    Horde = {
        { "Grukka Stonehoof", "SHAMAN", 2, 26, "group" },
        { "Vexa Shadowmend", "WARLOCK", -3, 50, "import" },
        { "Rak'zan Bloodtusk", "ROGUE", -9, 96, "group" },
    },
    Alliance = {
        { "Elara Dawnwhisper", "PRIEST", 2, 26, "group" },
        { "Bram Stoutforge", "PALADIN", -3, 50, "import" },
        { "Lyria Moonbrook", "DRUID", -9, 96, "group" },
    },
}

-- How the made-up partner stands on the quests in my log, handed out in
-- quest log order so the first rows show every state:
--   together  they have it, same progress        (green check, "Do it together")
--   done      they turned it in                  (">>", "Do it to catch up")
--   none      they don't have it                 (red cross)
--   ready     every objective done               (">>")
--   behind    they're further along              (green check, "You're behind on" tab)
--   ahead     I'm further along                  (green check, "Wait for them")
local STATES = { "together", "done", "none", "ready", "behind", "ahead" }
local SETTLE = 0.8   -- seconds for frames and tooltips to lay out before a shot
local GAP = 1.1      -- between shots: file names only have seconds
local PREPARE = 0.15 -- from opening a tooltip to its shot
local TIMEOUT = 6    -- seconds to wait for the game to write a screenshot

local run -- the run in progress

local function Print(msg)
    print("|cffe8463aQuest Ketchup shots|r: " .. msg)
end

-- Printed, and saved with the run: tools\screenshots.ps1 lists the notes.
local function Note(msg)
    Print(msg)
    local db = QuestKetchupShotsDB and QuestKetchupShotsDB.run
    if db and db.notes then table.insert(db.notes, "note: " .. msg:gsub('"', "'")) end
end

------------------------------------------------------------------------
-- Staging helpers
------------------------------------------------------------------------
local function CloseMap()
    if WorldMapFrame and WorldMapFrame:IsShown() then HideUIPanel(WorldMapFrame) end
end

local function ShowQuestLog()
    CloseMap()
    if _G.OpenQuestLog then _G.OpenQuestLog() elseif _G.ToggleQuestLog then _G.ToggleQuestLog() end
end

local GetCV = (C_CVar and C_CVar.GetCVar) or GetCVar
local SetCV = (C_CVar and C_CVar.SetCVar) or SetCVar

local copy, copyOwner -- the shots' own tooltip, see FreezeTooltip

local function HideTooltips()
    GameTooltip:Hide()
    if copy then copy:Hide() end
end

local function OpenWindow(tab)
    CloseMap()
    HideTooltips()
    K.UI:Open()
    K.UI:Refresh() -- an already open window still shows the names from before the run
    if K.UI.search then K.UI.search:SetText("") end
    local b = K.UI.tabButtons and K.UI.tabButtons[tab]
    if b then b:Click() end
end

-- Zone headers in the quest log: expanded for the run (the quest log shots
-- need quest rows), collapsed again afterwards, found by title.
local function QuestLogHeaders(collapsed)
    local out = {}
    for i = 1, C_QuestLog.GetNumQuestLogEntries() do
        local info = C_QuestLog.GetInfo(i)
        if info and info.isHeader and (info.isCollapsed and true or false) == collapsed then
            out[#out + 1] = { index = i, title = info.title }
        end
    end
    return out
end

local function ExpandQuestLog()
    if not ExpandQuestHeader then return end
    run.collapsed = run.collapsed or {}
    -- one at a time: expanding shifts the indexes of everything below
    for _ = 1, 60 do
        local h
        for _, c in ipairs(QuestLogHeaders(true)) do
            if not run.collapsed[c.title] then h = c break end
        end
        if not h then return end
        run.collapsed[h.title] = true
        pcall(ExpandQuestHeader, h.index)
    end
end

local function CollapseQuestLogAgain()
    if not (CollapseQuestHeader and run.collapsed) then return end
    for _ = 1, 60 do
        local h
        for _, c in ipairs(QuestLogHeaders(false)) do
            if run.collapsed[c.title] then h = c break end
        end
        if not h then return end
        run.collapsed[h.title] = nil
        pcall(CollapseQuestHeader, h.index)
    end
end

local function ByTop(a, b)
    return (a:GetTop() or 0) > (b:GetTop() or 0)
end

-- Visible rows of the Quest Ketchup quest list, top to bottom.
local function WindowRows()
    local rows, box = {}, K.UI.questBox
    if box and box.ForEachFrame then
        box:ForEachFrame(function(f) if f:IsVisible() then rows[#rows + 1] = f end end)
    end
    table.sort(rows, ByTop)
    return rows
end

-- The topmost quest row whose giver Questie can place on the map.
local function GiverRow()
    for _, row in ipairs(WindowRows()) do
        local e = row.data and not row.data.header and row.data.entry
        if e and not e.inMyLog and e.status ~= "done" then
            local giver = K:GetQuestGiver(e.id)
            if giver and K:GiverSpot(giver) then return row end
        end
    end
end

-- A quest log row with sync information, preferring "do it to catch up".
local function QuestLogRow()
    local pool = QuestScrollFrame and QuestScrollFrame.titleFramePool
    if not (pool and pool.EnumerateActive) then return nil end
    local rows = {}
    for row in pool:EnumerateActive() do
        if row.questID and row:IsVisible() then rows[#rows + 1] = row end
    end
    table.sort(rows, ByTop)
    for _, wanted in ipairs({ "catchup", "together", "ahead", "none" }) do
        for _, row in ipairs(rows) do
            if K:GetSyncStatus(row.questID) == wanted then return row end
        end
    end
end

-- The tooltip a shot shows: a copy of the game tooltip's lines in a tooltip
-- of our own. The game tooltip doesn't hold still long enough: other code
-- (whatever sits under the mouse, invisible UI included) hides it or takes
-- it over within a fraction of a second, at random. Nothing else uses ours.
local function FreezeTooltip()
    if not GameTooltip:IsShown() then return false end
    if not copy then
        copyOwner = CreateFrame("Frame", nil, UIParent)
        copy = CreateFrame("GameTooltip", "QuestKetchupShotsTooltip", UIParent, "GameTooltipTemplate")
    end
    copyOwner:Show()
    copy:SetOwner(copyOwner, "ANCHOR_NONE")
    copy:ClearLines()
    for i = 1, GameTooltip:NumLines() do
        local left, right = _G["GameTooltipTextLeft" .. i], _G["GameTooltipTextRight" .. i]
        local lt = left and left:GetText() or " "
        local lr, lg, lb = left:GetTextColor()
        local rt = right and right:IsShown() and right:GetText()
        if rt and rt ~= "" then
            local rr, rg, rb = right:GetTextColor()
            copy:AddDoubleLine(lt, rt, lr, lg, lb, rr, rg, rb)
        else
            copy:AddLine(lt, lr, lg, lb, left:CanWordWrap())
        end
    end
    -- where the game tooltip stood, in UIParent's units
    local k = GameTooltip:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local left, top = GameTooltip:GetLeft(), GameTooltip:GetTop()
    copy:ClearAllPoints()
    if left and top then
        copy:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * k, top * k)
    else
        copy:SetPoint("CENTER")
    end
    copy:SetIgnoreParentAlpha(true) -- UIParent is faded out
    copy:Show()
    GameTooltip:Hide()
    return true
end

local function ShotTooltip()
    return copy and copy:IsShown() and copy or nil
end

-- Hover a quest log row: the client's tooltip plus Quest Ketchup's lines.
-- The tooltip belongs to a stand-in laid over the row, not to the row: the
-- quest log keeps rebuilding its rows, and a tooltip closes with its owner.
local standIn
local function HoverQuestLogRow(row)
    if not standIn then
        standIn = K.UI.CreateDetached("Frame", nil, WorldMapFrame)
    end
    standIn:ClearAllPoints()
    standIn:SetPoint("TOPLEFT", row, "TOPLEFT")
    standIn:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT")
    standIn:Show()
    -- the row's fields (questID, questLogIndex, its regions) for the client's handler
    for k, v in pairs(row) do
        if k ~= 0 then standIn[k] = v end
    end
    -- the row's script includes Quest Ketchup's own hook (HookScript), so
    -- its lines usually come with it: add them only when they're missing
    local onEnter = row:GetScript("OnEnter")
    if onEnter then pcall(onEnter, standIn) end
    local has = false
    for i = 1, GameTooltip:IsShown() and GameTooltip:NumLines() or 0 do
        local fs = _G["GameTooltipTextLeft" .. i]
        if fs and fs:GetText() == K.NAME then has = true break end
    end
    if not has and K.UI.OnQuestRowEnter then K.UI.OnQuestRowEnter(standIn) end
end

------------------------------------------------------------------------
-- The views, in order. setup stages one, frames() says what to crop to.
------------------------------------------------------------------------
local scenes = {
    {
        name = "01-done-by-them",
        setup = function() OpenWindow(1) end,
        frames = function() return { K.UI.frame } end,
    },
    {
        name = "02-their-quest-log",
        setup = function() OpenWindow(2) end,
        frames = function() return { K.UI.frame } end,
    },
    {
        name = "03-behind-on",
        setup = function() OpenWindow(3) end,
        frames = function() return { K.UI.frame } end,
    },
    {
        name = "04-quest-giver-tooltip",
        setup = function() OpenWindow(1) end,
        -- right before the shot: any refresh in between replaces the row
        -- the tooltip belongs to, and the tooltip closes with it
        prepare = function()
            local row = GiverRow()
            if row then
                run.giverEntry = row.data.entry
                K.UI:ShowQuestTooltip(row, row.data)
            else
                Note("04: no quest with a known quest giver in view")
            end
        end,
        tooltip = true,
        frames = function() return { K.UI.frame, ShotTooltip() } end,
    },
    {
        name = "05-quest-log",
        settle = 1.5,
        setup = function()
            HideTooltips()
            if K.UI.frame then K.UI.frame:Hide() end
            ExpandQuestLog()
            ShowQuestLog()
        end,
        frames = function() return { WorldMapFrame } end,
    },
    {
        name = "06-quest-log-tooltip",
        setup = function() end,
        -- right before the shot: the quest log rebuilds its rows on every
        -- quest log update, closing the tooltip of a replaced row
        prepare = function()
            local row = QuestLogRow()
            if row then HoverQuestLogRow(row) else Note("06: no quest log row with sync information") end
        end,
        tooltip = true,
        frames = function() return { WorldMapFrame, ShotTooltip() } end,
    },
    {
        name = "07-quest-giver-map",
        settle = 1.5,
        setup = function()
            HideTooltips()
            CloseMap()
            if run.giverEntry then K.UI:ShowQuestGiver(run.giverEntry) end
        end,
        frames = function() return { WorldMapFrame } end,
    },
}

------------------------------------------------------------------------
-- Invented names while the run lasts
------------------------------------------------------------------------
local function Alias(name)
    if not run or not name or name == "?" or name == "" or (run.madeUp and run.madeUp[name]) then return name end
    local a = run.aliases[name]
    if not a then
        run.aliasCount = run.aliasCount + 1
        a = ALIASES[(run.aliasCount - 1) % #ALIASES + 1]
        run.aliases[name] = a
    end
    return a
end

local function UseAliases()
    local shortName, otherProgress = K.ShortName, K.OtherGroupProgress
    run.restore.ShortName, run.restore.OtherGroupProgress = shortName, otherProgress
    -- no automatic window refreshes meanwhile (quest log updates trigger
    -- them): the views change only when a scene says so
    run.restore.QueueUIRefresh = K.QueueUIRefresh
    K.QueueUIRefresh = function() end
    K.ShortName = function(self, key) return Alias(shortName(self, key)) end
    K.OtherGroupProgress = function(self, ...)
        local rows = otherProgress(self, ...)
        for _, r in ipairs(rows or {}) do r.name = Alias(r.name) end
        return rows
    end
end

------------------------------------------------------------------------
-- The made-up partner: built against my own quest log and progress, saved
-- as a partner for the run only (and dropped at the next login should the
-- run ever be cut short), and the only partner the window lists meanwhile.
------------------------------------------------------------------------
-- An objective at h of n, its text ("Kodo Horn: 0/10") following along.
local function AtCount(o, h)
    local text = (o.t or ""):gsub("%d+%s*/%s*%d+", h .. "/" .. o.n, 1)
    return { t = text, h = h, n = o.n, f = (o.n > 0 and h >= o.n or o.f == 1 and h == o.h) and 1 or 0 }
end

local function CopyQuest(q, state)
    local c = { id = q.id, t = q.t, l = q.l, c = q.c, o = {} }
    local raised = false
    for j, o in ipairs(q.o or {}) do
        if state == "ready" then
            c.o[j] = AtCount(o, o.n)
        elseif state == "ahead" then
            c.o[j] = AtCount(o, 0)
            c.o[j].f = 0
        elseif state == "behind" and not raised and o.n > 1 and o.h < o.n - 1 then
            c.o[j] = AtCount(o, math.min(o.n - 1, o.h + math.max(1, math.ceil(o.n / 2))))
            raised = true
        else
            c.o[j] = AtCount(o, o.h)
        end
    end
    if state == "ready" then c.c = 1 elseif state == "ahead" then c.c = 0 end
    return c
end

-- My quest log's quest IDs in the order the quest log lists them.
local function MyLogOrder()
    local ids = {}
    for i = 1, C_QuestLog.GetNumQuestLogEntries() do
        local info = C_QuestLog.GetInfo(i)
        if info and not info.isHeader and not info.isHidden and info.questID and info.questID > 0 then
            ids[#ids + 1] = info.questID
        end
    end
    return ids
end

local function CheckFamous(list)
    local loc = GetLocale()
    if loc ~= "enUS" and loc ~= "enGB" then return end
    for _, f in ipairs(list) do
        local title = K:GetQuestMeta(f[1]).title
        if title ~= f[2] then
            Note(("quest %d is %s here, not %s - fix FAMOUS in Shots.lua"):format(f[1], tostring(title), f[2]))
        end
    end
end

local function BuildDemoPartner()
    local me = K:BuildSnapshot()
    local mine = {}
    for _, q in ipairs(me.q) do mine[q.id] = q end

    -- they did what I did, plus well-known quests I haven't
    local completed, seen = {}, {}
    local function done(id)
        if not seen[id] then seen[id] = true; completed[#completed + 1] = id end
    end
    for _, id in ipairs(me.c) do done(id) end
    local famous = {}
    for _, list in ipairs({ FAMOUS[me.fa] or {}, FAMOUS.Both }) do
        for _, f in ipairs(list) do famous[#famous + 1] = f end
    end
    CheckFamous(famous)
    for _, f in ipairs(famous) do
        if not mine[f[1]] and not K:IsCompletedByMe(f[1]) then done(f[1]) end
    end

    -- every state across my quest log
    local log = {}
    for i, id in ipairs(MyLogOrder()) do
        local q = mine[id]
        local state = STATES[(i - 1) % #STATES + 1]
        if q and state == "done" then
            done(id)
        elseif q and state ~= "none" then
            log[#log + 1] = CopyQuest(q, state)
        end
    end
    -- and, from the real partner, a few quests they're on that I'm not
    local real = run.restore.selected and K.db.partners[run.restore.selected]
    local extra = 0
    for _, pq in ipairs(real and real.q or {}) do
        if extra < 3 and not mine[pq.id] and not K:IsCompletedByMe(pq.id) then
            log[#log + 1] = pq
            extra = extra + 1
        end
    end

    local _, myClass = UnitClass("player")
    return {
        v = K.PROTOCOL, n = "Tomato", fn = DEMO_KEY, r = "",
        cl = myClass == "HUNTER" and "MAGE" or "HUNTER",
        lv = UnitLevel("player") + 1, fa = me.fa, g = "Player-0-DEMO",
        ts = time() - 3600, received = time(), source = "group",
        c = completed, q = log, demo = true,
    }
end

-- The other names in the partner list: just enough for a row each, never saved.
local function FriendRows(faction)
    local rows, now, myLevel = {}, time(), UnitLevel("player")
    for i, f in ipairs(FRIENDS[faction] or FRIENDS.Horde) do
        rows[f[1]] = {
            n = f[1]:match("^(%S+)"), fn = f[1], r = "", cl = f[2],
            lv = math.max(1, math.min(60, myLevel + f[3])), fa = faction,
            g = "Player-0-DEMO" .. i, ts = now - f[4] * 3600, source = f[5],
            c = {}, q = {}, demo = true,
        }
    end
    return rows
end

local function UseDemoPartner()
    run.restore.selected = K.db.selected
    run.restore.VisiblePartners = K.VisiblePartners
    local demo = BuildDemoPartner()
    K.db.partners[DEMO_KEY] = demo
    K.partnerCache[DEMO_KEY] = nil
    K.db.selected = DEMO_KEY
    local friends = FriendRows(demo.fa)
    run.madeUp = { [DEMO_KEY] = true } -- names the alias swap leaves alone
    for key in pairs(friends) do run.madeUp[key] = true end
    K.VisiblePartners = function()
        local list = { [DEMO_KEY] = K.db.partners[DEMO_KEY] }
        for key, p in pairs(friends) do list[key] = p end
        return list
    end
end

local function DropDemoPartner()
    local p = K.db and K.db.partners[DEMO_KEY]
    if p and p.demo then K.db.partners[DEMO_KEY] = nil end
    if K.partnerCache then K.partnerCache[DEMO_KEY] = nil end
    if K.db and K.db.selected == DEMO_KEY then K.db.selected = nil end
end

------------------------------------------------------------------------
-- The rest of the game UI (chat, bars, minimap, other addons) goes
-- invisible while the run lasts, so the margin around a view shows only the
-- game world. Alpha, not Hide: protected frames allow it out of combat, and
-- combat ends the run before lockdown (PLAYER_REGEN_DISABLED).
------------------------------------------------------------------------
-- The frames a view needs; they ignore UIParent's alpha meanwhile.
local function Kept()
    return { K.UI.frame, GameTooltip, WorldMapFrame, copy }
end

local function IsKept(f)
    for _, k in ipairs(Kept()) do
        if f == k then return true end
    end
    return f == UIParent or f == WorldFrame
end

-- UIParent fades out as a whole: some frames set their own alpha back
-- (EllesmereUI's chat on new messages, Spoken's map panel every frame), but
-- not their parent's. Frames outside UIParent (no parent) go one by one,
-- again before every shot.
local function HideGameUI()
    if not run.uiAlpha then
        run.uiAlpha, run.ignoring = UIParent:GetAlpha(), {}
        for _, f in ipairs(Kept()) do
            run.ignoring[f] = f:IsIgnoringParentAlpha()
            f:SetIgnoreParentAlpha(true)
        end
        UIParent:SetAlpha(0)
    end
    run.hidden = run.hidden or {}
    local function hide(f)
        if run.hidden[f] == nil then run.hidden[f] = f:GetAlpha() end
        if f:GetAlpha() > 0 then f:SetAlpha(0) end
    end
    local f = EnumerateFrames()
    while f do
        if not f:IsForbidden() and f:GetParent() == nil and not IsKept(f) and f:IsShown() then hide(f) end
        f = EnumerateFrames(f)
    end
    -- the map is kept, so are its children: also the panels other addons dock
    -- beside it (Spoken's "Place Story"). Hide the ones entirely outside it.
    if WorldMapFrame and WorldMapFrame:IsVisible() and WorldMapFrame:GetLeft() then
        local s = WorldMapFrame:GetEffectiveScale()
        local ml, mr = WorldMapFrame:GetLeft() * s, WorldMapFrame:GetRight() * s
        local mt, mb = WorldMapFrame:GetTop() * s, WorldMapFrame:GetBottom() * s
        for _, c in ipairs({ WorldMapFrame:GetChildren() }) do
            if not c:IsForbidden() and c:IsVisible() and c:GetLeft() then
                local cs = c:GetEffectiveScale()
                local cl, cr, ct, cb = c:GetLeft() * cs, c:GetRight() * cs, c:GetTop() * cs, c:GetBottom() * cs
                if cl >= mr - 1 or cr <= ml + 1 or cb >= mt - 1 or ct <= mb + 1 then hide(c) end
            end
        end
    end
end

local function ShowGameUI()
    if run.uiAlpha then UIParent:SetAlpha(run.uiAlpha) end
    for f, was in pairs(run.ignoring or {}) do pcall(f.SetIgnoreParentAlpha, f, was) end
    for f, alpha in pairs(run.hidden or {}) do pcall(f.SetAlpha, f, alpha) end
    run.uiAlpha, run.ignoring, run.hidden = nil, nil, nil
end

-- Names and nameplates above characters, and chat bubbles, are drawn in the
-- game world, not in the UI: switched off by setting for the run.
local WORLD_TEXT_CVARS = {
    "nameplateShowAll", "nameplateShowFriends", "nameplateShowEnemies", "nameplateShowFriendlyNPCs",
    "UnitNameOwn", "UnitNameNPC", "UnitNameNonCombatCreatureName", "UnitNameFriendlySpecialNPCName",
    "UnitNameHostleNPC", "UnitNameInteractiveNPC", "UnitNameFriendlyPlayerName", "UnitNameEnemyPlayerName",
    "UnitNameFriendlyPetName", "UnitNameEnemyPetName", "UnitNameFriendlyGuardianName",
    "UnitNameEnemyGuardianName", "UnitNameFriendlyTotemName", "UnitNameEnemyTotemName",
    "UnitNameFriendlyMinionName", "UnitNameEnemyMinionName", "UnitNamePlayerGuild",
    "UnitNamePlayerPVPTitle", "UnitNameGuildTitle", "chatBubbles", "chatBubblesParty",
}

local function HideWorldText()
    run.cvars = {}
    for _, name in ipairs(WORLD_TEXT_CVARS) do
        local ok, value = pcall(GetCV, name)
        if ok and value ~= nil and value ~= "0" then
            run.cvars[name] = value
            pcall(SetCV, name, "0")
        end
    end
end

local function ShowWorldText()
    for name, value in pairs(run.cvars or {}) do pcall(SetCV, name, value) end
    run.cvars = nil
end

------------------------------------------------------------------------
-- Pixel rectangle covering frames: left, top (from the top edge), width, height
------------------------------------------------------------------------
local function PixelRect(frames)
    local _, physH = GetPhysicalScreenSize()
    local perUnit = physH / (UIParent:GetHeight() * UIParent:GetEffectiveScale())
    local l, t, r, b
    for _, f in ipairs(frames) do
        if f and f:IsVisible() and f:GetLeft() then
            local s = f:GetEffectiveScale() * perUnit
            local fl, fr = f:GetLeft() * s, f:GetRight() * s
            local ft, fb = physH - f:GetTop() * s, physH - f:GetBottom() * s
            l, r = math.min(l or fl, fl), math.max(r or fr, fr)
            t, b = math.min(t or ft, ft), math.max(b or fb, fb)
        end
    end
    if not l then return nil end
    return math.floor(l), math.floor(t), math.ceil(r - l), math.ceil(b - t)
end

------------------------------------------------------------------------
-- The run
------------------------------------------------------------------------
local Shoot

local function Finish(reason)
    if not run then return end
    ShowGameUI()
    ShowWorldText()
    CollapseQuestLogAgain()
    local R = run.restore
    if R.ShortName then K.ShortName = R.ShortName end
    if R.OtherGroupProgress then K.OtherGroupProgress = R.OtherGroupProgress end
    if R.VisiblePartners then K.VisiblePartners = R.VisiblePartners end
    if R.QueueUIRefresh then K.QueueUIRefresh = R.QueueUIRefresh end
    DropDemoPartner()
    K.db.selected = R.selected
    K.UI:Refresh() -- real partners and names again
    if R.format then SetCV("screenshotFormat", R.format) end
    if R.quality then SetCV("screenshotQuality", R.quality) end
    if ActionStatus and R.actionAlpha then ActionStatus:SetAlpha(R.actionAlpha) end
    -- give back the waypoint the quest giver shot replaced
    if C_Map.ClearUserWaypoint then
        if R.waypoint then C_Map.SetUserWaypoint(R.waypoint) else C_Map.ClearUserWaypoint() end
        if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
            C_SuperTrack.SetSuperTrackedUserWaypoint(R.tracking and true or false)
        end
    end
    HideTooltips()
    if standIn then standIn:Hide() end
    CloseMap()
    local taken = #QuestKetchupShotsDB.run.shots
    run = nil
    if reason then
        Print("stopped: " .. reason .. " (" .. taken .. " screenshots taken)")
    else
        StaticPopup_Show("QUESTKETCHUP_SHOTS_RELOAD", taken)
    end
end

local function Next(i)
    C_Timer.After(GAP, function() Shoot(i + 1) end)
end

Shoot = function(i)
    if not run then return end
    local scene = scenes[i]
    if not scene then return Finish() end
    if InCombatLockdown() then return Finish("combat") end
    local ok, err = pcall(scene.setup)
    if not ok then Print(scene.name .. ": " .. tostring(err)) end
    local function shoot()
        if not run then return end
        HideGameUI()
        if scene.tooltip and not ShotTooltip() then
            Note(scene.name .. ": no tooltip in the shot")
        end
        local l, t, w, h = PixelRect(scene.frames())
        if not l then
            Print(scene.name .. ": nothing on screen, skipped")
            return Next(i)
        end
        run.waiting = { index = i, record = ("%s|%d|%d|%d|%d"):format(scene.name, l, t, w, h) }
        run.timeout = C_Timer.NewTimer(TIMEOUT, function()
            if run and run.waiting then
                Print(scene.name .. ": the game didn't save a screenshot, skipped")
                run.waiting = nil
                Next(i)
            end
        end)
        Screenshot()
    end
    C_Timer.After(scene.settle or SETTLE, function()
        if not run then return end
        if not scene.prepare then return shoot() end
        local okPrep, errPrep = pcall(scene.prepare)
        if not okPrep then Print(scene.name .. ": " .. tostring(errPrep)) end
        -- copied at once, before anything can close the game tooltip
        if scene.tooltip then
            local okF, frozen = pcall(FreezeTooltip)
            if not okF then Note(scene.name .. ": copying the tooltip failed: " .. tostring(frozen))
            elseif not frozen then Note(scene.name .. ": the tooltip didn't open") end
        end
        C_Timer.After(PREPARE, shoot) -- one or two frames for the copy to lay out
    end)
end

local events = CreateFrame("Frame")
events:RegisterEvent("SCREENSHOT_SUCCEEDED")
events:RegisterEvent("SCREENSHOT_FAILED")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event)
    -- fires just before combat lockdown: the hidden UI can still come back
    if event == "PLAYER_REGEN_DISABLED" then return Finish("combat") end
    -- a run cut short by a reload or crash left its made-up partner behind
    if event == "PLAYER_LOGIN" then return DropDemoPartner() end
    local waiting = run and run.waiting
    if not waiting then return end
    run.waiting = nil
    if run.timeout then run.timeout:Cancel() end
    if event == "SCREENSHOT_SUCCEEDED" then
        table.insert(QuestKetchupShotsDB.run.shots, waiting.record)
    else
        Print(scenes[waiting.index].name .. ": screenshot failed, skipped")
    end
    Next(waiting.index)
end)

local function Start()
    if run then return Print("already running") end
    if InCombatLockdown() then return Print("not in combat") end
    if not K.db then return Print("Quest Ketchup isn't loaded") end
    local w, h = GetPhysicalScreenSize()
    run = { aliases = {}, aliasCount = 0, restore = {} }
    local R = run.restore
    R.format, R.quality = GetCV("screenshotFormat"), GetCV("screenshotQuality")
    SetCV("screenshotFormat", "png") -- lossless, so text stays crisp
    SetCV("screenshotQuality", "10")
    if ActionStatus then R.actionAlpha = ActionStatus:GetAlpha(); ActionStatus:SetAlpha(0) end
    if C_Map.HasUserWaypoint and C_Map.HasUserWaypoint() then R.waypoint = C_Map.GetUserWaypoint() end
    R.tracking = C_SuperTrack and C_SuperTrack.IsSuperTrackingUserWaypoint and C_SuperTrack.IsSuperTrackingUserWaypoint()
    QuestKetchupShotsDB = { run = { started = date("%m%d%y_%H%M%S"), screen = w .. "x" .. h, shots = {}, notes = {} } }
    UseAliases()
    ExpandQuestLog() -- before the made-up partner: it follows the quest log's order
    UseDemoPartner()
    K.UI:Create() -- exists before the rest of the UI is hidden, so it stays visible
    HideGameUI()
    HideWorldText()
    Print(("taking %d screenshots - move the mouse to an empty corner and leave it there."):format(#scenes))
    C_Timer.After(2, function() Shoot(1) end)
end

StaticPopupDialogs["QUESTKETCHUP_SHOTS_RELOAD"] = {
    text = "Quest Ketchup took %d screenshots.\nReload the UI to save where they are, then run tools\\screenshots.ps1.",
    button1 = RELOADUI or "Reload",
    button2 = LATER or "Later",
    OnAccept = function() ReloadUI() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

SLASH_QUESTKETCHUPSHOTS1 = "/ketchupshots"
SlashCmdList.QUESTKETCHUPSHOTS = function(msg)
    if (msg or ""):lower():match("stop") then return Finish("stopped by hand") end
    Start()
end
