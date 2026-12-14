-- Quest Ketchup: core state, quest snapshots, diffing and events.
local ADDON, ns = ...
local L = ns.L

local K = {}
ns.K = K
_G.QuestKetchup = K

K.ADDON = ADDON -- folder name ("QuestKetchup")
K.NAME = "Quest Ketchup" -- displayed name
K.PROTOCOL = 1
K.version = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version"))
    or (GetAddOnMetadata and GetAddOnMetadata(ADDON, "Version")) or "?"

local DEFAULTS = {
    partners = {},  -- [ "Name[ Surname][-Realm]" ] = snapshot (see BuildSnapshot) + meta
    myNames = {},   -- [ my character's GUID ] = "Name Surname" (see NoteMyName)
    -- newestVersion = "1.2.0": newest Quest Ketchup version seen above mine (see NoteVersion)
    ignored = {},   -- [ questID ] = true, hidden from all lists unless "show ignored"
    selected = nil, -- currently selected partner key
    settings = {
        autoShare = true,        -- broadcast my progress to group members running Quest Ketchup
        onlyDoable = false,      -- Questie: only show quests I can currently pick up
        hideInMyLog = false,     -- hide "completed" entries that are already in my log
        showIgnored = false,
        minimap = { hide = false, angle = 215 },
        questLogButton = true,
        questLogMarkers = true,  -- sync status icons in the quest log
        warnProgress = true,     -- warn when I progress a quest my partner has active
        guildSync = true,        -- trade progress with partners online in my guild (see SyncWithGuild)
    },
}

local function ApplyDefaults(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            ApplyDefaults(dst[k], v)
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

function K:Print(...)
    print("|cffe8463a" .. K.NAME .. "|r:", ...)
end

------------------------------------------------------------------------
-- Identity helpers
------------------------------------------------------------------------
-- Partner keys are "Name[ Surname][-Realm]". WoW Forever names are unusual:
--  * characters carry a surname: UnitName() says "Tarokk", addon messages
--    arrive from "Tarokk Ligro-Realm";
--  * realms used to be internal ids ("CAMWOWEU4Realm3PvE"); since late 2026
--    the realm APIs return "" and senders end in a bare "-";
--  * an export string only knows the first name unless the exporter learned
--    their surname (see NoteMyName).
-- So keys never end in "-", names are shown without the realm, characters are
-- matched by GUID first, and otherwise by first name with an unknown realm
-- matching any realm.
local function NormRealm(r)
    return ((r or ""):gsub("[%s%-']", "")):lower()
end

-- Realms match when they're equal or one of them is unknown.
local function SameRealm(a, b)
    a, b = NormRealm(a), NormRealm(b)
    return a == "" or b == "" or a == b
end

-- "Name Surname-Realm" -> "Name Surname", "Realm"; the realm is nil when
-- missing or empty.
local function SplitKey(key)
    local name, realm = key:match("^(.-)%-([^%-]*)$")
    if not name then return key, nil end
    return name, realm ~= "" and realm or nil
end

local function FirstName(name)
    return (name or ""):match("^(%S+)") or name
end

local function MakeKey(name, realm)
    name = name and name:match("^%s*(.-)%s*$")
    if not name or name == "" then return nil end
    if realm and realm ~= "" then return name .. "-" .. realm end
    return name
end

-- A key in today's format ("Norrich-" -> "Norrich").
local function CleanKey(key)
    return MakeKey(SplitKey(key)) or key
end

function K:MyRealm()
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    if not realm or realm == "" then realm = (GetRealmName() or ""):gsub("%s+", "") end
    return realm or ""
end

-- Key for a name as WoW reports it ("Name", "Name-Realm", "Name Surname-").
function K:NormalizeName(name)
    if not name or name == "" then return nil end
    local n, realm = SplitKey(name)
    if not name:find("-", 1, true) then realm = self:MyRealm() end
    return MakeKey(n, realm)
end

function K:PlayerKey()
    local name, realm = UnitFullName("player")
    if not realm or realm == "" then realm = self:MyRealm() end
    return MakeKey(name, realm)
end

-- Display name: the name with surname, never the realm.
function K:ShortName(key)
    if not key then return "?" end
    return (SplitKey(key))
end

-- My name with surname, learned from my own addon messages, or nil.
function K:MyFullName()
    local names = self.db and self.db.myNames
    return names and names[UnitGUID("player")]
end

-- WoW echoes my own addon messages back to me, sent from my full name: the
-- only place my surname shows up. Saved so export strings can carry it.
function K:NoteMyName(senderKey)
    local name = SplitKey(senderKey)
    local guid = UnitGUID("player")
    if guid and FirstName(name) == FirstName(UnitName("player")) then
        self.db.myNames[guid] = name
    end
end

-- Does this "Name[ Surname][-Realm]" key belong to the character name/realm?
function K:KeyIsName(key, name, realm)
    if not key or not name then return false end
    local kname, krealm = SplitKey(key)
    if FirstName(kname) ~= FirstName(name) then return false end
    return SameRealm(krealm, realm)
end

-- Is this key (and/or stored snapshot) the character I'm playing right now?
function K:IsMe(key, snap)
    if snap then
        if snap.g then return snap.g == UnitGUID("player") end
        if snap.n and snap.n ~= "" and FirstName(snap.n) == FirstName(UnitName("player"))
            and SameRealm(snap.r, self:MyRealm()) then
            return true
        end
    end
    if not key then return false end
    if key == self:PlayerKey() then return true end
    -- with my surname known, a same first name with another surname isn't me
    local kname = SplitKey(key)
    local full = self:MyFullName()
    if full and kname:find(" ", 1, true) and kname ~= full then return false end
    return self:KeyIsName(key, UnitName("player"), self:MyRealm())
end

-- Is this group member the saved partner (by their own reported name/realm)?
function K:UnitNameMatchesPartner(key, name, realm)
    local p = self.db and self.db.partners[key]
    if p and p.n and p.n ~= "" and FirstName(p.n) == FirstName(name) and SameRealm(p.r, realm) then
        return true
    end
    return self:KeyIsName(key, name, realm)
end

function K:ClassColored(text, classFile)
    local c = classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if c then
        return ("|cff%02x%02x%02x%s|r"):format(c.r * 255, c.g * 255, c.b * 255, text)
    end
    return text
end

------------------------------------------------------------------------
-- Snapshot of my own quest state
------------------------------------------------------------------------
local function GetMyCompletedList()
    local list = {}
    if C_QuestLog.GetAllCompletedQuestIDs then
        for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs() or {}) do
            list[#list + 1] = id
        end
    elseif GetQuestsCompleted then
        for id in pairs(GetQuestsCompleted() or {}) do
            list[#list + 1] = id
        end
    end
    table.sort(list)
    return list
end

function K:IsCompletedByMe(id)
    if C_QuestLog.IsQuestFlaggedCompleted then
        return C_QuestLog.IsQuestFlaggedCompleted(id) and true or false
    end
    return IsQuestFlaggedCompleted and IsQuestFlaggedCompleted(id) and true or false
end

-- Returns { [questID] = { id, t = title, l = level, c = 0/1, o = { {t,h,n,f}, ... } } }
function K:GetMyLog()
    local log = {}
    for i = 1, C_QuestLog.GetNumQuestLogEntries() do
        local info = C_QuestLog.GetInfo(i)
        if info and not info.isHeader and not info.isHidden and info.questID and info.questID > 0 then
            local id = info.questID
            local q = { id = id, t = info.title or "", l = info.level or 0, c = C_QuestLog.IsComplete(id) and 1 or 0, o = {} }
            for j, obj in ipairs(C_QuestLog.GetQuestObjectives(id) or {}) do
                q.o[j] = {
                    t = obj.text or "",
                    h = tonumber(obj.numFulfilled) or 0,
                    n = tonumber(obj.numRequired) or 0,
                    f = obj.finished and 1 or 0,
                }
            end
            log[id] = q
        end
    end
    return log
end

-- Compact, serializable snapshot of my progress.
function K:BuildSnapshot()
    local name = UnitName("player")
    local _, class = UnitClass("player")
    local completed = GetMyCompletedList()
    local logMap = self:GetMyLog()
    local log = {}
    for _, q in pairs(logMap) do log[#log + 1] = q end
    table.sort(log, function(a, b) return a.id < b.id end)

    -- signature excludes the timestamp so we can detect "nothing changed"
    local sig = { #completed, completed[#completed] or 0 }
    for _, q in ipairs(log) do
        sig[#sig + 1] = q.id .. ":" .. q.c
        for _, o in ipairs(q.o) do sig[#sig + 1] = o.h end
    end

    return {
        v = K.PROTOCOL,
        n = name,
        fn = self:MyFullName(), -- with surname, when known (older versions ignore it)
        av = self.version, -- Quest Ketchup version, for the update check (older versions ignore it)
        r = self:MyRealm(),
        cl = class,
        lv = UnitLevel("player"),
        fa = UnitFactionGroup("player"),
        g = UnitGUID("player"), -- lets the partner find me in their group reliably
        ts = time(),
        c = completed,
        q = log,
    }, table.concat(sig, ",")
end

------------------------------------------------------------------------
-- Partner storage
------------------------------------------------------------------------
local function SanitizeSnapshot(s)
    if type(s) ~= "table" or type(s.n) ~= "string" or type(s.c) ~= "table" then
        return nil, L["malformed snapshot"]
    end
    if tonumber(s.v) ~= K.PROTOCOL then
        return nil, L["incompatible Quest Ketchup version (protocol %s)"]:format(tostring(s.v))
    end
    local out = {
        v = K.PROTOCOL,
        n = s.n:sub(1, 48),
        fn = type(s.fn) == "string" and s.fn ~= "" and s.fn:sub(1, 64) or nil,
        av = type(s.av) == "string" and s.av:sub(1, 20) or nil,
        r = type(s.r) == "string" and s.r:sub(1, 64) or "",
        cl = type(s.cl) == "string" and s.cl or nil,
        lv = tonumber(s.lv) or 0,
        fa = type(s.fa) == "string" and s.fa or nil,
        g = type(s.g) == "string" and s.g:sub(1, 64) or nil,
        ts = tonumber(s.ts) or 0,
        c = {},
        q = {},
    }
    for _, id in ipairs(s.c) do
        id = tonumber(id)
        if id and id > 0 then out.c[#out.c + 1] = id end
    end
    if type(s.q) == "table" then
        for _, q in ipairs(s.q) do
            if type(q) == "table" and tonumber(q.id) then
                local nq = { id = tonumber(q.id), t = tostring(q.t or ""):sub(1, 128), l = tonumber(q.l) or 0, c = tonumber(q.c) or 0, o = {} }
                if type(q.o) == "table" then
                    for _, o in ipairs(q.o) do
                        if type(o) == "table" then
                            nq.o[#nq.o + 1] = {
                                t = tostring(o.t or ""):sub(1, 160),
                                h = tonumber(o.h) or 0,
                                n = tonumber(o.n) or 0,
                                f = tonumber(o.f) or 0,
                            }
                        end
                    end
                end
                out.q[#out.q + 1] = nq
            end
        end
    end
    return out
end

-- source: "group" or "import". Returns the key it's saved under, or nil, reason.
function K:StorePartnerSnapshot(snapshot, source, senderKey)
    local s, err = SanitizeSnapshot(snapshot)
    if not s then return nil, err end
    local key = senderKey or MakeKey(s.fn or s.n, s.r)
    if not key then return nil, L["malformed snapshot"] end
    if self:IsMe(key, s) then
        return nil, L["that is your own progress"]
    end
    if s.av then self:NoteVersion(s.av, key) end
    -- the newest data saved for this character, under this key or another
    -- one (same GUID, see TidyPartners)
    local newest = self.db.partners[key]
    if s.g then
        for _, p in pairs(self.db.partners) do
            if p.g == s.g and (not newest or (p.ts or 0) > (newest.ts or 0)) then newest = p end
        end
    end
    if newest and (newest.ts or 0) > s.ts then
        return nil, L["older than the data already stored for %s"]:format(self:ShortName(key))
    end
    s.source = source
    s.received = time()
    self.db.partners[key] = s
    self.partnerCache[key] = nil
    key = self:TidyPartners(key)
    if not self.db.selected or not self.db.partners[self.db.selected] then
        self.db.selected = key
    end
    if self.UI then self.UI:Refresh() end
    return key
end

-- How much of the name a key has: "Norrich Lichthand" beats "Norrich".
local function NameWeight(key)
    return #(SplitKey(key))
end

-- One entry per character. The same character can end up under several
-- keys: an import may only know the first name while group sync adds the
-- surname, WoW Forever's realm suffix comes and goes, and 1.1.0 saved keys
-- with a dangling "-". Entries with the same GUID (or the same cleaned key)
-- are merged: the newest data, under the most complete name.
-- Returns the key that trackKey ended up under.
function K:TidyPartners(trackKey)
    local groups = {}
    for key, p in pairs(self.db.partners) do
        local id = p.g or ("key:" .. CleanKey(key))
        groups[id] = groups[id] or {}
        table.insert(groups[id], { key = key, p = p })
    end
    local merged, moved, changed = {}, {}, false
    for _, entries in pairs(groups) do
        local newest, best
        for _, e in ipairs(entries) do
            if not newest or (e.p.ts or 0) > (newest.p.ts or 0) then newest = e end
        end
        for _, e in ipairs(entries) do
            if not best then
                best = e
            else
                local w, bw = NameWeight(e.key), NameWeight(best.key)
                if w > bw or (w == bw and e == newest) then best = e end
            end
        end
        local dest = CleanKey(best.key)
        local taken = merged[dest] -- an older save without GUID under the same name
        if not taken or (newest.p.ts or 0) > (taken.ts or 0) then merged[dest] = newest.p end
        for _, e in ipairs(entries) do
            moved[e.key] = dest
            if e.key ~= dest or e ~= newest then changed = true end
        end
        if taken then changed = true end
    end
    if changed then
        wipe(self.db.partners)
        for key, p in pairs(merged) do self.db.partners[key] = p end
        wipe(self.partnerCache)
        local sel = self.db.selected
        if sel and moved[sel] then self.db.selected = moved[sel] end
    end
    return trackKey and moved[trackKey] or trackKey
end

function K:RemovePartner(key)
    self.db.partners[key] = nil
    self.partnerCache[key] = nil
    if self.db.selected == key then self.db.selected = nil end
    self:ValidateSelection()
    if self.UI then self.UI:Refresh() end
end

-- Saved partners except the character I'm playing (the saved data is
-- account-wide, so my own character can be in there from older versions).
function K:VisiblePartners()
    local out = {}
    for key, p in pairs(self.db.partners) do
        if not self:IsMe(key, p) then out[key] = p end
    end
    return out
end

-- Make sure the selected partner exists and isn't me.
function K:ValidateSelection()
    local sel = self.db.selected
    if sel and self.db.partners[sel] and not self:IsMe(sel, self.db.partners[sel]) then return end
    local best, bestTs
    for key, p in pairs(self:VisiblePartners()) do
        if not bestTs or (p.ts or 0) > bestTs then best, bestTs = key, p.ts or 0 end
    end
    self.db.selected = best
end

function K:GetPartner(key)
    return key and self.db.partners[key]
end

------------------------------------------------------------------------
-- Quest metadata (Questie if available, Blizzard API otherwise)
------------------------------------------------------------------------
K.metaCache = {}
K.partnerCache = {} -- [key] = { completed = set, log = map }

function K:GetQuestieDB()
    if not QuestieLoader or not QuestieLoader.ImportModule then return nil end
    local ok, db = pcall(QuestieLoader.ImportModule, QuestieLoader, "QuestieDB")
    if ok and type(db) == "table" and db.GetQuest then return db end
    return nil
end

function K:HasQuestie()
    local db = self:GetQuestieDB()
    if not db then return false end
    local ok, q = pcall(db.GetQuest, 2) -- probe; Questie may still be initializing
    return ok and q ~= nil
end

local OTHER_ZONE = L["Other / Class / Profession"]
local UNKNOWN_ZONE = L["Unknown zone"]

function K:GetQuestMeta(id, fallbackTitle, fallbackLevel)
    local cached = self.metaCache[id]
    if cached then return cached end

    local meta = { id = id }
    local qdb = self:GetQuestieDB()
    if qdb then
        local ok, q = pcall(qdb.GetQuest, id)
        if ok and type(q) == "table" then
            meta.title = q.name
            meta.level = q.questLevel
            meta.reqLevel = q.requiredLevel
            local z = q.zoneOrSort
            if type(z) == "number" and z > 0 and C_Map and C_Map.GetAreaInfo then
                meta.zone = C_Map.GetAreaInfo(z)
            elseif type(z) == "number" and z < 0 then
                meta.zone = OTHER_ZONE
            end
            meta.questie = true
        end
    end
    if not meta.title then
        meta.title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(id)
        if not meta.title and fallbackTitle and fallbackTitle ~= "" then meta.title = fallbackTitle end
    end
    meta.level = meta.level or fallbackLevel
    meta.zone = meta.zone or UNKNOWN_ZONE

    if meta.title then
        self.metaCache[id] = meta
    else
        meta.title = L["Quest #%d"]:format(id)
        if C_QuestLog.RequestLoadQuestByID then C_QuestLog.RequestLoadQuestByID(id) end
    end
    return meta
end

-- true / false, or nil when unknown (no Questie)
function K:IsDoable(id)
    local qdb = self:GetQuestieDB()
    if not qdb or not qdb.IsDoable then return nil end
    local ok, res = pcall(qdb.IsDoable, id)
    if not ok then return nil end
    return res and true or false
end

------------------------------------------------------------------------
-- Quest givers (Questie): who starts a quest and where they stand
------------------------------------------------------------------------
K.giverCache = {} -- [questID] = giver, or false when Questie has none

-- obj:method(...) without letting Questie errors through
local function SafeCall(obj, method, ...)
    local fn = obj and obj[method]
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, obj, ...)
    if ok then return v end
end

-- Questie's single-field queries are dot-calls: QueryNPCSingle(id, field)
local function SafeQuery(fn, id, field)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, id, field)
    if ok then return v end
end

-- Spawns { [areaID] = { {x, y}, ... } } (Questie area IDs, map percent) as
-- spots { mapID, x, y, dungeon } on game maps. Spawns inside a dungeon point
-- at its entrance.
local function SpawnSpots(spawns, zdb)
    local spots = {}
    if type(spawns) ~= "table" or not zdb then return spots end
    local areas = {}
    for areaID in pairs(spawns) do areas[#areas + 1] = areaID end
    table.sort(areas)
    for _, areaID in ipairs(areas) do
        local entrances = SafeCall(zdb, "GetDungeonLocation", areaID)
        if type(entrances) == "table" and entrances[1] then
            for _, en in ipairs(entrances) do
                local mapID = type(en) == "table" and SafeCall(zdb, "GetUiMapIdByAreaId", en[1])
                if mapID and tonumber(en[2]) and en[2] >= 0 and tonumber(en[3]) and en[3] >= 0 then
                    spots[#spots + 1] = { mapID = mapID, x = en[2], y = en[3], dungeon = areaID }
                end
            end
        else
            local mapID = SafeCall(zdb, "GetUiMapIdByAreaId", areaID)
            if mapID and type(spawns[areaID]) == "table" then
                for _, c in ipairs(spawns[areaID]) do
                    if type(c) == "table" and tonumber(c[1]) and c[1] >= 0 and tonumber(c[2]) and c[2] >= 0 then
                        spots[#spots + 1] = { mapID = mapID, x = c[1], y = c[2] }
                    end
                end
            end
        end
    end
    return spots
end

local FACTION_LETTER = { Alliance = "A", Horde = "H" }

-- The best of a quest's starters (NPC or object IDs): one with a known
-- location first, then one friendly to my faction.
local function PickStarter(ids, query, kind, zdb)
    if type(ids) ~= "table" then return nil end
    local mine = FACTION_LETTER[UnitFactionGroup("player") or ""]
    local best, bestScore
    for _, id in ipairs(ids) do
        local name = SafeQuery(query, id, "name")
        if type(name) == "string" and name ~= "" then
            local spots = SpawnSpots(SafeQuery(query, id, "spawns"), zdb)
            local score = #spots > 0 and 2 or 0
            local friendly = kind == "npc" and SafeQuery(query, id, "friendlyToFaction")
            if mine and type(friendly) == "string" and friendly:find(mine, 1, true) then score = score + 1 end
            if not bestScore or score > bestScore then
                best, bestScore = { kind = kind, id = id, name = name, spots = spots }, score
            end
        end
    end
    return best
end

-- Who starts a quest: { kind = "npc" | "object", id, name, spots } or, for
-- quests that start from an item, { kind = "item", id, name, spots = {} }.
-- nil without Questie (it may still be loading) or when it doesn't know.
function K:GetQuestGiver(questID)
    local cached = self.giverCache[questID]
    if cached ~= nil then return cached or nil end
    if not self:HasQuestie() then return nil end
    local qdb = self:GetQuestieDB()
    local ok, zdb = pcall(QuestieLoader.ImportModule, QuestieLoader, "ZoneDB")
    if not ok or type(zdb) ~= "table" then zdb = nil end
    local giver
    local startedBy = SafeQuery(qdb.QueryQuestSingle, questID, "startedBy")
    if type(startedBy) == "table" then
        giver = PickStarter(startedBy[1], qdb.QueryNPCSingle, "npc", zdb)
            or PickStarter(startedBy[2], qdb.QueryObjectSingle, "object", zdb)
        local item = not giver and type(startedBy[3]) == "table" and startedBy[3][1]
        if item then
            local name = SafeQuery(qdb.QueryItemSingle, item, "name")
                or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(item))
            if type(name) == "string" then giver = { kind = "item", id = item, name = name, spots = {} } end
        end
    end
    self.giverCache[questID] = giver or false
    return giver
end

-- The giver's spot closest to me: on the map I'm on if they have one there,
-- otherwise their first one. nil when Questie has no location.
function K:GiverSpot(giver)
    local spots = giver and giver.spots
    if not spots or #spots == 0 then return nil end
    local myMap = C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local pos = myMap and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(myMap, "player")
    local best, bestDist
    if pos then
        local px, py = pos:GetXY()
        for _, s in ipairs(spots) do
            if s.mapID == myMap then
                local d = (s.x / 100 - px) ^ 2 + (s.y / 100 - py) ^ 2
                if not bestDist or d < bestDist then best, bestDist = s, d end
            end
        end
    end
    return best or spots[1]
end

------------------------------------------------------------------------
-- Diff: what is the partner ahead on?
------------------------------------------------------------------------
-- Returns { completed = {...}, log = {...}, ahead = {...} }, each a list of entries:
-- { id, title, level, zone, inMyLog, partnerQuest, myQuest }
function K:ComputeDiff(key)
    local p = self:GetPartner(key)
    local result = { completed = {}, log = {}, ahead = {} }
    if not p then return result end

    local myLog = self:GetMyLog()
    local partnerLogged = {}
    for _, q in ipairs(p.q or {}) do partnerLogged[q.id] = q end

    local function entry(id, pq)
        local meta = self:GetQuestMeta(id, pq and pq.t, pq and pq.l)
        return {
            id = id,
            title = meta.title,
            level = meta.level,
            reqLevel = meta.reqLevel,
            zone = meta.zone,
            inMyLog = myLog[id] ~= nil,
            partnerQuest = pq,
            myQuest = myLog[id],
            ignored = self.db.ignored[id] and true or false,
        }
    end

    -- 1) quests the partner has turned in that I have not
    result.completedTotal = #(p.c or {})
    for _, id in ipairs(p.c or {}) do
        if not self:IsCompletedByMe(id) then
            result.completed[#result.completed + 1] = entry(id)
        end
    end
    result.completedShared = result.completedTotal - #result.completed

    -- 2) the partner's complete quest log, each with a status relative to me:
    --    missing  = not in my log, not completed by me
    --    behind   = in both logs, partner is further along (also listed in "ahead")
    --    even     = in both logs, same progress
    --    myahead  = in both logs, I'm further along
    --    done     = I already turned it in
    -- 3) "ahead" = the "behind" subset, for a focused view
    for id, pq in pairs(partnerLogged) do
        local e = entry(id, pq)
        local mine = myLog[id]
        if self:IsCompletedByMe(id) then
            e.status = "done"
        elseif not mine then
            e.status = "missing"
        else
            local theyAhead = (pq.c == 1 and mine.c ~= 1)
            local meAhead = (mine.c == 1 and pq.c ~= 1)
            for j, po in ipairs(pq.o or {}) do
                local mo = mine.o[j]
                if mo then
                    if po.h > mo.h or (po.f == 1 and mo.f ~= 1) then theyAhead = true end
                    if mo.h > po.h or (mo.f == 1 and po.f ~= 1) then meAhead = true end
                end
            end
            if theyAhead then
                e.status = "behind"
                result.ahead[#result.ahead + 1] = e
            elseif meAhead then
                e.status = "myahead"
            else
                e.status = "even"
            end
        end
        result.log[#result.log + 1] = e
    end

    local function sorter(a, b)
        if a.zone ~= b.zone then
            if a.zone == OTHER_ZONE or a.zone == UNKNOWN_ZONE then return false end
            if b.zone == OTHER_ZONE or b.zone == UNKNOWN_ZONE then return true end
            return a.zone < b.zone
        end
        local la, lb = a.level or 0, b.level or 0
        if la ~= lb then return la < lb end
        return a.title < b.title
    end
    table.sort(result.completed, sorter)
    table.sort(result.log, sorter)
    table.sort(result.ahead, sorter)
    return result
end

------------------------------------------------------------------------
-- Per-quest sync status (for the quest log markers and progress warnings)
------------------------------------------------------------------------
function K:GetPartnerSets(key)
    local cached = self.partnerCache[key]
    if cached then return cached end
    local p = self:GetPartner(key)
    if not p then return nil end
    cached = { completed = {}, log = {} }
    for _, id in ipairs(p.c or {}) do cached.completed[id] = true end
    for _, q in ipairs(p.q or {}) do cached.log[q.id] = q end
    self.partnerCache[key] = cached
    return cached
end

-- Compare one quest in my log against the selected partner.
-- Returns status, partnerQuest, myQuest, partnerKey. Status is one of:
--   "catchup"  partner already turned it in, or has every objective done
--              (not turned in yet) -> do it to catch up
--   "together" partner has it active, same progress or ahead of me -> do it together
--   "ahead"    partner has it active, I'm further along -> stop
--   "none"     partner neither has it nor completed it
-- or nil when there is no partner / no data.
function K:GetSyncStatus(questID)
    local key = self.db.selected
    local sets = key and self:GetPartnerSets(key)
    if not sets then return nil end
    if sets.completed[questID] then return "catchup", nil, nil, key end
    local pq = sets.log[questID]
    if not pq then return "none", nil, nil, key end
    local mine = (self.lastMyLog or self:GetMyLog())[questID]
    -- every objective done, just not turned in yet: as good as done for the
    -- partner, so it's mine to catch up on (unless mine is complete as well)
    if pq.c == 1 and not (mine and mine.c == 1) then return "catchup", pq, mine, key end
    if mine then
        local meAhead = (mine.c == 1 and pq.c ~= 1)
        local theyAhead = (pq.c == 1 and mine.c ~= 1)
        for j, po in ipairs(pq.o or {}) do
            local mo = mine.o[j]
            if mo then
                if mo.h > po.h or (mo.f == 1 and po.f ~= 1) then meAhead = true end
                if po.h > mo.h or (po.f == 1 and mo.f ~= 1) then theyAhead = true end
            end
        end
        if meAhead and not theyAhead then return "ahead", pq, mine, key end
    end
    return "together", pq, mine, key
end

local function Progressed(old, new)
    if new.c == 1 and old.c ~= 1 then return true end
    for j, o in ipairs(new.o) do
        local prev = old.o[j]
        if prev and (o.h > prev.h or (o.f == 1 and prev.f ~= 1)) then return true end
    end
    return false
end

K.warnedAt = {}
local WARN_COOLDOWN = 45

function K:WarnStop(questID, title, partnerKey, pq, reason)
    local now = GetTime()
    if (self.warnedAt[questID] or 0) + WARN_COOLDOWN > now then return end
    self.warnedAt[questID] = now

    local who = self:ShortName(partnerKey)
    local detail = ""
    for _, o in ipairs(pq and pq.o or {}) do
        if o.n > 0 then
            detail = L[" (they're at %d/%d)"]:format(o.h, o.n)
            break
        end
    end
    local msg = L["%s has \"%s\" active%s - stop and do it together!"]:format(who, title, detail)
    if RaidNotice_AddMessage and RaidWarningFrame then
        RaidNotice_AddMessage(RaidWarningFrame, K.NAME .. ": " .. msg, ChatTypeInfo and ChatTypeInfo.RAID_WARNING or { r = 1, g = 0.3, b = 0.1 })
    end
    PlaySound(SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959, "Master")
    self:Print("|cffff6633" .. msg .. "|r" .. (reason and (" |cff999999(" .. reason:format(who) .. ")|r") or ""))
end

-- Snapshot my log, compare with the previous one, warn about progress on
-- quests the partner has active - unless we're questing together right now
-- (partner in my group, online and in the same zone).
function K:CheckProgress()
    local now = self:GetMyLog()
    local before = self.lastMyLog
    self.lastMyLog = now
    if self.UI then self.UI:UpdateQuestLogMarkers() end
    if not before or not self.db.settings.warnProgress then return end

    local key = self.db.selected
    if not key or not self:GetPartner(key) then return end

    for id, q in pairs(now) do
        local old = before[id]
        if old and Progressed(old, q) then
            local status, pq = self:GetSyncStatus(id)
            if status == "together" or status == "ahead" then
                local together, reason = self:IsQuestingTogether(key, id)
                if not together then
                    self:WarnStop(id, q.t ~= "" and q.t or L["Quest #%d"]:format(id), key, pq, reason)
                end
            end
        end
    end
end

local progressTimer
function K:ScheduleProgressCheck()
    if progressTimer then return end
    progressTimer = C_Timer.NewTimer(0.3, function()
        progressTimer = nil
        self:CheckProgress()
    end)
end

------------------------------------------------------------------------
-- Group helpers
------------------------------------------------------------------------
function K:GroupChannel()
    if IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
    if IsInRaid() then return "RAID" end
    if IsInGroup() then return "PARTY" end
    return nil
end

function K:GetGroupMembers()
    local members = {}
    if not IsInGroup() then return members end
    local prefix, count = "party", GetNumSubgroupMembers()
    if IsInRaid() then prefix, count = "raid", GetNumGroupMembers() end
    for i = 1, count do
        local unit = prefix .. i
        local name, realm = UnitName(unit)
        if name and name ~= UNKNOWNOBJECT then
            local key = (realm and realm ~= "") and (name .. "-" .. realm) or self:NormalizeName(name)
            if key ~= self:PlayerKey() then members[key] = unit end
        end
    end
    return members
end

-- Group unit token ("party2", "raid7") of a partner key, or nil if they're
-- not in my group. Matches by GUID (from their snapshot) first, then by
-- name-realm, allowing for WoW Forever surnames (see KeyIsName).
function K:FindGroupUnit(key)
    if not key or not IsInGroup() then return nil end
    local p = self:GetPartner(key)
    local guid = p and p.g
    local prefix, count = "party", GetNumSubgroupMembers()
    if IsInRaid() then prefix, count = "raid", GetNumGroupMembers() end
    local byName
    for i = 1, count do
        local unit = prefix .. i
        if UnitExists(unit) and not UnitIsUnit(unit, "player") then
            if guid and UnitGUID(unit) == guid then return unit end
            local name, realm = UnitName(unit)
            if name and name ~= UNKNOWNOBJECT then
                realm = (realm and realm ~= "") and realm or self:MyRealm()
                if MakeKey(name, realm) == key then return unit end
                if not byName and self:UnitNameMatchesPartner(key, name, realm) then byName = unit end
            end
        end
    end
    return byName
end

-- Collapse caves and other micro maps into their zone, so standing in a
-- cave of the same zone still counts as "same map".
local function ZoneMapID(mapID)
    local guard = 0
    while mapID and guard < 8 do
        local info = C_Map.GetMapInfo(mapID)
        if not info then break end
        local micro = Enum and Enum.UIMapType and info.mapType == Enum.UIMapType.Micro
        local orphan = Enum and Enum.UIMapType and info.mapType == Enum.UIMapType.Orphan
        if not (micro or orphan) or not info.parentMapID or info.parentMapID == 0 then break end
        mapID = info.parentMapID
        guard = guard + 1
    end
    return mapID
end

-- Near enough that the client sees them (~100 yards) or within group range.
local function Nearby(unit)
    if UnitIsVisible and UnitIsVisible(unit) then return true end
    if UnitInRange then
        local inRange, checked = UnitInRange(unit)
        if inRange and checked then return true end
    end
    return false
end

local function SameArea(unit)
    if Nearby(unit) then return true end
    if not (C_Map and C_Map.GetBestMapForUnit) then return true end -- can't tell: don't nag
    local mine, theirs = C_Map.GetBestMapForUnit("player"), C_Map.GetBestMapForUnit(unit)
    if not mine or not theirs then return false end -- e.g. they're in another instance
    mine, theirs = ZoneMapID(mine), ZoneMapID(theirs)
    if mine == theirs then return true end
    -- different floors of the same dungeon
    local a, b = C_Map.GetMapInfo(mine), C_Map.GetMapInfo(theirs)
    local dungeon = Enum and Enum.UIMapType and Enum.UIMapType.Dungeon
    return a and b and dungeon and a.mapType == dungeon and b.mapType == dungeon
        and a.parentMapID == b.parentMapID or false
end

-- Are we questing together right now? In my group, online and in the same zone.
-- With a questID, the game's own party check counts too: it only reports a
-- group member on the quest while they share my map instance (it drives the
-- "[N]" party count in the quest log).
-- Returns together (bool), reason (format string taking the partner name, when not together).
function K:IsQuestingTogether(key, questID)
    local unit = self:FindGroupUnit(key)
    if not unit then return false, L["%s is not in your group"] end
    if not UnitIsConnected(unit) then return false, L["%s is offline"] end
    if questID and C_QuestLog and C_QuestLog.IsUnitOnQuest
        and C_QuestLog.IsUnitOnQuest(unit, questID) then
        return true
    end
    if not SameArea(unit) then return false, L["%s is in another zone"] end
    return true
end

-- Partners currently in my group that run Quest Ketchup (seen a message from them)
K.online = {}

function K:IsPartnerOnline(key)
    return self.online[key] and self:FindGroupUnit(key) ~= nil
end

-- Group members whose Quest Ketchup data I have, as { key, unit, p }, in group
-- order. One entry per member (older saves can hold the same character under
-- two keys: the newest wins). excludeKey (the selected partner) is left out.
function K:GroupPartners(excludeKey)
    local list = {}
    if not IsInGroup() then return list end
    local skip = excludeKey and self:FindGroupUnit(excludeKey)
    local byUnit = {}
    for key, p in pairs(self:VisiblePartners()) do
        local unit = self:FindGroupUnit(key)
        if unit and unit ~= skip and (not byUnit[unit] or (p.ts or 0) > (byUnit[unit].p.ts or 0)) then
            byUnit[unit] = { key = key, unit = unit, p = p }
        end
    end
    for _, e in pairs(byUnit) do list[#list + 1] = e end
    table.sort(list, function(a, b)
        return (tonumber(a.unit:match("%d+")) or 0) < (tonumber(b.unit:match("%d+")) or 0)
    end)
    return list
end

-- One partner's state for a quest: "done" (turned in), "active" plus their
-- quest entry, or "none".
function K:PartnerQuestState(key, questID)
    local sets = self:GetPartnerSets(key)
    if not sets then return "none" end
    if sets.completed[questID] then return "done" end
    local pq = sets.log[questID]
    if pq then return "active", pq end
    return "none"
end

-- Questie shares each group member's quest progress with the group:
-- remoteQuestLogs[questID][senderName] = { { fulfilled, required, finished }, ... }
local function QuestieRemoteLog(questID)
    if not (QuestieLoader and QuestieLoader.ImportModule) then return nil end
    local ok, comms = pcall(QuestieLoader.ImportModule, QuestieLoader, "QuestieComms")
    local logs = ok and type(comms) == "table" and comms.remoteQuestLogs
    return type(logs) == "table" and logs[questID] or nil
end

-- Questie's entry for a group unit. Sender names can carry a surname and a
-- realm that differs from the roster's (WoW Forever), so fall back to the
-- first name.
local function QuestieEntryFor(remote, unit)
    local name = UnitName(unit)
    for sender, objectives in pairs(remote) do
        local ok, same = pcall(UnitIsUnit, sender, unit)
        if (ok and same) or (name and FirstName(SplitKey(sender)) == FirstName(name)) then
            return objectives
        end
    end
end

-- Objective text for someone else's progress: my own objective text with
-- their counts ("Kluftmoosei: 0/15" -> "Kluftmoosei: 4/15").
local function ObjectiveText(mine, have, need)
    local text = mine and mine.t or ""
    if text == "" then return have .. "/" .. need end
    local replaced, n = text:gsub("%d+%s*/%s*%d+", have .. "/" .. need, 1)
    if n == 0 and need > 1 then replaced = text .. " " .. have .. "/" .. need end
    return replaced
end

-- Group members without Quest Ketchup data (units not in skipUnits) that I know to
-- be on this quest: Questie's shared progress if they run Questie, else the
-- game's own check, which only works on my map instance and has no counts.
-- Returns { name, cl, state = "ready" | "progress" | "onquest", o = { { t, f } } }.
function K:OtherGroupProgress(questID, skipUnits)
    local list = {}
    if not IsInGroup() then return list end
    local remote = QuestieRemoteLog(questID)
    local mine = (self.lastMyLog or self:GetMyLog())[questID]
    local prefix, count = "party", GetNumSubgroupMembers()
    if IsInRaid() then prefix, count = "raid", GetNumGroupMembers() end
    for i = 1, count do
        local unit = prefix .. i
        if UnitExists(unit) and not UnitIsUnit(unit, "player") and not skipUnits[unit] then
            local entry = remote and QuestieEntryFor(remote, unit)
            local row
            if type(entry) == "table" and #entry > 0 then
                row = { state = "ready", o = {} }
                for j, o in ipairs(entry) do
                    local have, need = tonumber(o.fulfilled) or 0, tonumber(o.required) or 0
                    local done = o.finished and true or (need > 0 and have >= need)
                    if not done then row.state = "progress" end
                    row.o[j] = { t = ObjectiveText(mine and mine.o[j], have, need), f = done }
                end
            elseif C_QuestLog.IsUnitOnQuest and C_QuestLog.IsUnitOnQuest(unit, questID) then
                row = { state = "onquest", o = {} }
            end
            if row then
                local _, class = UnitClass(unit)
                row.name, row.cl = UnitName(unit) or "?", class
                list[#list + 1] = row
            end
        end
    end
    return list
end

------------------------------------------------------------------------
-- Quest chains (Questie): how far past one of my quests the partner is
------------------------------------------------------------------------
local MAX_CHAIN = 40

local function QueryQuest(db, id, field)
    local ok, value = pcall(db.QueryQuestSingle, id, field)
    if ok then return value end
end

-- [quest] = { follow-ups } among the partner's turned-in and active quests,
-- from Questie's prerequisites. Catches follow-ups that Questie's
-- nextQuestInChain doesn't name. Cached with the partner's data.
local function PartnerFollowUps(sets, db)
    if sets.follow then return sets.follow end
    local follow = {}
    local function index(id)
        for _, field in ipairs({ "preQuestSingle", "preQuestGroup" }) do
            local pres = QueryQuest(db, id, field)
            if type(pres) == "table" then
                for _, pre in ipairs(pres) do
                    pre = math.abs(tonumber(pre) or 0) -- negative = "skip exclusiveTo check"
                    if pre > 0 and pre ~= id then
                        follow[pre] = follow[pre] or {}
                        table.insert(follow[pre], id)
                    end
                end
            end
        end
    end
    for id in pairs(sets.completed) do index(id) end
    for id in pairs(sets.log) do index(id) end
    sets.follow = follow
    return follow
end

-- The partner's way through a quest chain past one of my quests, when they
-- turned that quest in: { questID, follow-up, ..., last }. Everything is
-- turned in by them except possibly the last, which can be active for them.
-- Where the chain branches, the branch leading to a quest they're on now
-- wins, else the longest. nil without Questie or when they're not past it.
function K:PartnerChain(questID, key)
    local sets = self:GetPartnerSets(key)
    if not sets or not sets.completed[questID] then return nil end
    sets.chains = sets.chains or {}
    if sets.chains[questID] ~= nil then return sets.chains[questID] or nil end
    if not self:HasQuestie() then return nil end -- not cached: Questie may still be loading
    local db = self:GetQuestieDB()
    if not db.QueryQuestSingle then return nil end
    local follow = PartnerFollowUps(sets, db)

    local function candidates(cur)
        local list, seen = {}, {}
        local nextID = tonumber(QueryQuest(db, cur, "nextQuestInChain"))
        if nextID and nextID > 0 then list[1], seen[nextID] = nextID, true end
        for _, id in ipairs(follow[cur] or {}) do
            if not seen[id] then list[#list + 1], seen[id] = id, true end
        end
        return list
    end

    -- best path after cur: list of quest IDs and a score (+1 per quest,
    -- +1000 when it ends at a quest they're on now)
    local onPath, memo = { [questID] = true }, {}
    local function walk(cur, depth)
        if memo[cur] then return memo[cur][1], memo[cur][2] end
        local best, bestScore = {}, 0
        if depth < MAX_CHAIN then
            for _, id in ipairs(candidates(cur)) do
                local path, score
                if onPath[id] then
                    -- cycle in the data: ignore
                elseif sets.completed[id] then
                    onPath[id] = true
                    local rest, restScore = walk(id, depth + 1)
                    onPath[id] = nil
                    path, score = { id }, restScore + 1
                    for _, r in ipairs(rest) do path[#path + 1] = r end
                elseif sets.log[id] then
                    path, score = { id }, 1000
                end
                if path and score > bestScore then best, bestScore = path, score end
            end
        end
        memo[cur] = { best, bestScore }
        return best, bestScore
    end

    local rest = walk(questID, 1)
    local chain = false
    if #rest > 0 then
        chain = { questID }
        for _, id in ipairs(rest) do chain[#chain + 1] = id end
    end
    sets.chains[questID] = chain
    return chain or nil
end

------------------------------------------------------------------------
-- Auto-sharing
------------------------------------------------------------------------
K.lastSentSig = nil
local shareTimer

function K:ScheduleShare(delay, force)
    if force then self.lastSentSig = nil end
    -- QUEST_LOG_UPDATE fires constantly; don't keep pushing an existing timer back.
    if shareTimer and not force then return end
    if shareTimer then shareTimer:Cancel() end
    shareTimer = C_Timer.NewTimer(delay or 5, function()
        shareTimer = nil
        self:ShareNow(false)
    end)
end

-- manual = true when the user clicked a button (bypasses autoShare and sig check)
function K:ShareNow(manual)
    if not manual and not self.db.settings.autoShare then return end
    if not self:GetGroupChannel() then
        if manual then self:Print(L["You are not in a group. Use Export to share via string instead."]) end
        return
    end
    local snapshot, sig = self:BuildSnapshot()
    if not manual and sig == self.lastSentSig then return end
    self.lastSentSig = sig
    self.Comm:SendSnapshot(snapshot)
end

function K:GetGroupChannel() return self:GroupChannel() end

------------------------------------------------------------------------
-- Version check: other players' versions (addon messages, see Comm.lua,
-- and the av field of their progress) tell me when a newer one is out
------------------------------------------------------------------------
K.seenVersions = {} -- [display name] = version, this session

-- "1.10.2" -> { 1, 10, 2 }; nil for anything that isn't a plain release
local function ParseVersion(v)
    if type(v) ~= "string" or #v > 20 then return nil end
    local a, b, c = v:match("^v?(%d+)%.(%d+)%.?(%d*)$")
    if not a then return nil end
    return { tonumber(a), tonumber(b), tonumber(c) or 0 }
end

function K:IsReadableVersion(v)
    return ParseVersion(v) ~= nil
end

-- > 0 when a is newer than b, 0 when equal, < 0 when older; nil if either
-- can't be read
function K:CompareVersions(a, b)
    local pa, pb = ParseVersion(a), ParseVersion(b)
    if not pa or not pb then return nil end
    for i = 1, 3 do
        if pa[i] ~= pb[i] then return pa[i] - pb[i] end
    end
    return 0
end

-- The newest version above mine that anyone was seen running, or nil.
-- Saved, so the hint stays until I update.
function K:UpdateAvailable()
    local v = self.db and self.db.newestVersion
    if v and (self:CompareVersions(v, self.version) or 0) > 0 then return v end
end

-- Someone runs this version. Returns how it compares to mine (see
-- CompareVersions), nil when it can't be read.
function K:NoteVersion(version, who)
    local cmp = self:CompareVersions(version, self.version)
    if not cmp then return nil end
    if who then self.seenVersions[self:ShortName(who)] = version end
    if cmp > 0 then
        local newest = self.db.newestVersion
        if not newest or (self:CompareVersions(version, newest) or 1) > 0 then
            self.db.newestVersion = version
        end
        self:NotifyUpdate()
    end
    return cmp
end

-- Chat line, once per session and newer version.
function K:NotifyUpdate()
    local v = self:UpdateAvailable()
    if not v or self.notifiedVersion == v then return end
    self.notifiedVersion = v
    self:Print("|cffffa526" .. L["Version %s is available, you have %s. Get it on CurseForge."]:format(v, self.version) .. "|r")
    if self.UI then self.UI:UpdateVersionLabel() end
end

function K:PrintVersions()
    self:Print(L["Your version: %s"]:format(self.version))
    local v = self:UpdateAvailable()
    if v then self:Print("|cffffa526" .. L["Update available: %s"]:format(v) .. "|r") end
    local names = {}
    for name in pairs(self.seenVersions) do names[#names + 1] = name end
    table.sort(names)
    for i, name in ipairs(names) do names[i] = name .. " " .. self.seenVersions[name] end
    self:Print(L["Versions heard this session:"] .. " " .. (#names > 0 and table.concat(names, ", ") or L["none yet"]))
end

------------------------------------------------------------------------
-- Guild sync: saved partners who are online in my guild but not in my group
-- trade progress over the guild's hidden addon channel ("Q" / "G", see
-- Comm.lua). By hand from the window; automatically (setting guildSync) at
-- login, as an answer to a partner's request, and at most every
-- GUILD_SHARE_INTERVAL seconds after my quests change.
------------------------------------------------------------------------
local GUILD_SHARE_INTERVAL = 600
local GUILD_REPLY_INTERVAL = 20
local GUILD_LOGIN_DELAY = 30

-- Is this addon-message sender one of my saved partners, going by name?
-- (From the guild, the GUID inside their data decides in the end.)
function K:IsPartnerName(senderKey)
    local name, realm = SplitKey(senderKey)
    for key, p in pairs(self.db.partners) do
        if (key == senderKey or self:KeyIsName(key, name, realm)) and not self:IsMe(key, p) then
            return true
        end
    end
    return false
end

function K:PartnerKeyByGuid(guid)
    if type(guid) ~= "string" then return nil end
    for key, p in pairs(self.db.partners) do
        if p.g == guid and not self:IsMe(key, p) then return key end
    end
end

-- Saved partners online in my guild and not in my group, as a set of keys.
-- Scans the guild roster, so it's cached for a few seconds.
local guildOnline, guildOnlineAt
function K:GuildPartnersOnline()
    local now = GetTime()
    if guildOnline and now - guildOnlineAt < 5 then return guildOnline end
    local set = {}
    if IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
        local byGuid, byFirst, haveGuids = {}, {}, false
        for i = 1, GetNumGuildMembers() do
            local name, _, _, _, _, _, _, _, online, _, _, _, _, _, _, _, guid = GetGuildRosterInfo(i)
            if name and online then
                if guid then byGuid[guid], haveGuids = true, true end
                byFirst[FirstName((SplitKey(name)))] = true
            end
        end
        for key, p in pairs(self:VisiblePartners()) do
            local on
            if p.g and haveGuids then on = byGuid[p.g] else on = byFirst[FirstName((SplitKey(key)))] end
            if on and not self:FindGroupUnit(key) then set[key] = true end
        end
    end
    guildOnline, guildOnlineAt = set, now
    return set
end

function K:OnGuildRosterChanged()
    guildOnline = nil
    self:QueueUIRefresh()
end

local lastGuildShare, lastGuildSig = -math.huge, nil

-- My progress to the guild, if a partner there can use it. force: even
-- when nothing changed since the last guild share.
function K:GuildShareNow(force)
    if not IsInGuild() or not next(self:GuildPartnersOnline()) then return false end
    local snapshot, sig = self:BuildSnapshot()
    if not force and sig == lastGuildSig then return false end
    lastGuildSig, lastGuildShare = sig, GetTime()
    return self.Comm:SendSnapshot(snapshot, true)
end

-- Ask my partners in the guild for their progress and send mine.
-- manual: clicked in the window (says what happened, ignores the setting).
function K:SyncWithGuild(manual)
    if not manual and not self.db.settings.guildSync then return end
    if not IsInGuild() then
        if manual then self:Print(L["You are not in a guild."]) end
        return
    end
    local guids, names = {}, {}
    for key in pairs(self:GuildPartnersOnline()) do
        local p = self:GetPartner(key)
        if p and p.g then guids[#guids + 1] = p.g end
        names[#names + 1] = self:ShortName(key)
    end
    if #names == 0 then
        if manual then self:Print(L["None of your partners is online in your guild, outside your group."]) end
        return
    end
    if #guids > 0 then self.Comm:RequestFromGuild(guids) end
    self:GuildShareNow(true)
    if manual then
        table.sort(names)
        self:Print(L["Syncing with %s over the guild channel."]:format(table.concat(names, ", ")))
    end
end

-- A partner in the guild asked for my progress (see Comm.lua).
local guildReplyPending = false
function K:ReplyToGuildRequest()
    if not self.db.settings.guildSync or guildReplyPending then return end
    if GetTime() - lastGuildShare < GUILD_REPLY_INTERVAL then return end -- they just got it
    guildReplyPending = true
    C_Timer.After(2 + math.random() * 3, function()
        guildReplyPending = false
        self:GuildShareNow(true)
    end)
end

-- After my quests changed: share with guild partners, but rarely.
local guildTimer
function K:ScheduleGuildShare()
    if guildTimer or not self.db.settings.guildSync or not IsInGuild() then return end
    local delay = math.max(60, lastGuildShare + GUILD_SHARE_INTERVAL - GetTime())
    guildTimer = C_Timer.NewTimer(delay, function()
        guildTimer = nil
        self:GuildShareNow(false)
    end)
end

local knownMembers = {}
function K:OnRosterChanged()
    local members = self:GetGroupMembers()
    local newcomer = false
    for key in pairs(members) do
        if not knownMembers[key] then newcomer = true end
    end
    for key in pairs(self.online) do
        -- online keys come from addon-message senders ("Name Surname-Realm"),
        -- which don't match roster names 1:1 on WoW Forever
        if not self:FindGroupUnit(key) then self.online[key] = nil end
    end
    knownMembers = members
    if newcomer then
        -- Someone new joined: make sure they get my current state and version.
        self:ScheduleShare(3, true)
        C_Timer.After(3, function() self.Comm:SendVersion(self:GroupChannel()) end)
    end
    if self.UI then self.UI:Refresh() end
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------
local frame = CreateFrame("Frame")
K.eventFrame = frame

local uiRefreshTimer
function K:QueueUIRefresh()
    if not self.UI or not self.UI:IsShown() then return end
    if uiRefreshTimer then return end
    uiRefreshTimer = C_Timer.NewTimer(0.5, function()
        uiRefreshTimer = nil
        if self.UI then self.UI:Refresh() end
    end)
end

local handlers = {}

function handlers.ADDON_LOADED(name)
    if name ~= ADDON then return end
    QuestKetchupDB = QuestKetchupDB or {}
    ApplyDefaults(QuestKetchupDB, DEFAULTS)
    K.db = QuestKetchupDB
end

function handlers.PLAYER_LOGIN()
    if not ns.Serialize.IsAvailable() then
        K:Print("|cffff5555" .. L["C_EncodingUtil is missing on this client, syncing will not work."] .. "|r")
    end
    K.Comm:Init()
    K:TidyPartners() -- merge characters saved twice by older versions
    K:ValidateSelection() -- never compare against my own character
    if K.UI then K.UI:Init() end
    -- updated since a newer version was seen: forget it
    if not K:UpdateAvailable() then K.db.newestVersion = nil end
    -- after the login chat flood: tell guild and group my version, and
    -- remind me of an update seen in an earlier session
    C_Timer.After(10, function()
        K.Comm:AnnounceVersion()
        K:NotifyUpdate()
    end)
    -- the guild roster loads after login; then trade progress with partners there
    if IsInGuild() then
        if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() elseif GuildRoster then GuildRoster() end
    end
    C_Timer.After(GUILD_LOGIN_DELAY, function() K:SyncWithGuild(false) end)
end

function handlers.GUILD_ROSTER_UPDATE()
    K:OnGuildRosterChanged()
end

function handlers.PLAYER_ENTERING_WORLD(isLogin, isReload)
    knownMembers = K:GetGroupMembers()
    if IsInGroup() and (isLogin or isReload) then
        K:ScheduleShare(6, true)
    end
end

function handlers.GROUP_ROSTER_UPDATE()
    K:OnRosterChanged()
end

local function QuestChanged()
    K:QueueUIRefresh()
    K:ScheduleProgressCheck()
    if IsInGroup() then K:ScheduleShare(5) end
    K:ScheduleGuildShare()
end
handlers.QUEST_TURNED_IN = QuestChanged
handlers.QUEST_ACCEPTED = QuestChanged
handlers.QUEST_REMOVED = QuestChanged
handlers.QUEST_LOG_UPDATE = QuestChanged

function handlers.QUEST_DATA_LOAD_RESULT()
    K:QueueUIRefresh()
end

frame:SetScript("OnEvent", function(_, event, ...)
    local h = handlers[event]
    if h then h(...) end
end)
for event in pairs(handlers) do
    pcall(frame.RegisterEvent, frame, event)
end

------------------------------------------------------------------------
-- Slash command
------------------------------------------------------------------------
SLASH_QUESTKETCHUP1 = "/ketchup"
SLASH_QUESTKETCHUP2 = "/questketchup"
SLASH_QUESTKETCHUP3 = "/ketch"
SlashCmdList.QUESTKETCHUP = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "sync" or msg == "request" then
        K.Comm:RequestFromGroup()
    elseif msg == "share" or msg == "send" then
        K:ShareNow(true)
    elseif msg == "export" then
        K.UI:ShowExport()
    elseif msg == "import" then
        K.UI:ShowImport()
    elseif msg == "minimap" then
        K.db.settings.minimap.hide = not K.db.settings.minimap.hide
        K.UI:UpdateMinimapButton()
    elseif msg == "version" or msg == "ver" then
        K:PrintVersions()
    elseif msg == "guild" then
        K:SyncWithGuild(true)
    elseif msg == "help" then
        K:Print("/ketchup - " .. L["toggle window"])
        K:Print("/ketchup sync - " .. L["ask group members for their progress"])
        K:Print("/ketchup share - " .. L["send your progress to the group now"])
        K:Print("/ketchup guild - " .. L["sync with partners online in your guild"])
        K:Print("/ketchup export | import - " .. L["share progress via string"])
        K:Print("/ketchup minimap - " .. L["toggle the minimap button"])
        K:Print("/ketchup version - " .. L["show your version and the ones heard from others"])
    else
        K.UI:Toggle()
    end
end
