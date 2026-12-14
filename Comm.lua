-- Quest Ketchup: addon-message transport (chunking, throttled queue, reassembly).
--
-- Messages (prefix "QuestKetchup", tab separated):
--   R                          request: "please send me your progress"
--   D <msgid> <i> <n> <data>   chunk i of n of an encoded snapshot
--   V <version>                my Quest Ketchup version, to group and guild,
--                              for the update check (older versions ignore it)
-- Guild only, between saved partners who aren't grouped (see K:SyncWithGuild).
-- New kinds, so older versions in the guild never save strangers' progress:
--   Q <guid>,<guid>,...        "these partners, please send your progress"
--                              (GUIDs without "Player-")
--   G <msgid> <i> <n> <data>   like D; only saved partners keep it
local _, ns = ...
local K = ns.K
local S = ns.Serialize
local L = ns.L

local Comm = {}
K.Comm = Comm

local PREFIX = "QuestKetchup"
-- Versions before the rename used "Ketchup": still listen there, so their
-- progress keeps arriving (they can't hear us until they update).
local LEGACY_PREFIX = "Ketchup"
local CHUNK_SIZE = 220            -- addon messages are limited to 255 bytes
local SEND_INTERVAL = 0.2
local RETRY_DELAY = 1.0
local STALE_AFTER = 120           -- seconds before an incomplete transfer is dropped

local Result = Enum and Enum.SendAddonMessageResult or {
    Success = 0, AddonMessageThrottle = 3, NotInGroup = 5, ChannelThrottle = 8, GeneralError = 9,
}

local VERSION_INTERVAL = 10       -- seconds between my version messages per channel

local queue = {}
local pumping = false
local msgCounter = 0
local incoming = {} -- [sender] = { id, n, got, parts, t }
local sentAt = {}   -- [text] = GetTime() when I sent it, to recognize the echo
local versionSentAt = {}  -- [channel] = GetTime()
local versionReplies = {} -- [channel] = timer of a pending reply

local function InLockdown()
    return C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() or false
end

local function RawSend(text, channel, target)
    local ok, res = pcall(C_ChatInfo.SendAddonMessage, PREFIX, text, channel, target)
    if not ok then return Result.GeneralError end
    if res == nil or res == true then return Result.Success end
    if res == false then return Result.GeneralError end
    return res
end

-- Echoes arrive within moments; forget older sends now and then.
local sentSincePrune = 0
local function RememberSent(text)
    local now = GetTime()
    sentAt[text] = now
    sentSincePrune = sentSincePrune + 1
    if sentSincePrune >= 100 then
        sentSincePrune = 0
        for t, at in pairs(sentAt) do
            if now - at > 30 then sentAt[t] = nil end
        end
    end
end

local function Pump()
    local m = queue[1]
    if not m then pumping = false return end
    if InLockdown() then
        C_Timer.After(2, Pump)
        return
    end
    -- group messages are pointless once we left the group
    if (m.channel == "PARTY" or m.channel == "RAID" or m.channel == "INSTANCE_CHAT") and not IsInGroup() then
        table.remove(queue, 1)
        C_Timer.After(0, Pump)
        return
    end
    local res = RawSend(m.text, m.channel, m.target)
    if res == Result.AddonMessageThrottle or res == Result.ChannelThrottle then
        C_Timer.After(RETRY_DELAY, Pump)
        return
    end
    if res == Result.Success then RememberSent(m.text) end
    table.remove(queue, 1)
    if m.onDone and (not queue[1] or queue[1].tag ~= m.tag) then m.onDone() end
    C_Timer.After(SEND_INTERVAL, Pump)
end

local function Enqueue(text, channel, target, tag, onDone)
    queue[#queue + 1] = { text = text, channel = channel, target = target, tag = tag, onDone = onDone }
    if not pumping then
        pumping = true
        Pump()
    end
end

local function DropQueued(tag)
    for i = #queue, 2, -1 do -- keep [1], it may be mid-send
        if queue[i].tag == tag then table.remove(queue, i) end
    end
end

function Comm:Init()
    if C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        C_ChatInfo.RegisterAddonMessagePrefix(LEGACY_PREFIX)
    end
    local f = CreateFrame("Frame")
    f:RegisterEvent("CHAT_MSG_ADDON")
    f:SetScript("OnEvent", function(_, _, prefix, text, channel, sender)
        if prefix == PREFIX or prefix == LEGACY_PREFIX then Comm:OnMessage(text, channel, sender) end
    end)
end

-- Sends a snapshot in chunks: "D" to my group, or with toGuild "G" to my
-- guild (guild partners, see K:SyncWithGuild).
function Comm:SendSnapshot(snapshot, toGuild)
    local channel, kind, tag = K:GroupChannel(), "D", "snapshot"
    if toGuild then
        channel, kind, tag = IsInGuild() and "GUILD" or nil, "G", "guildsnapshot"
    end
    if not channel then return false end
    local encoded, err = S.Encode(snapshot)
    if not encoded then
        K:Print(L["Could not encode progress: %s"]:format(tostring(err)))
        return false
    end
    -- a newer snapshot supersedes anything still waiting in the queue
    DropQueued(tag)
    msgCounter = (msgCounter + 1) % 10000
    local id = tostring(msgCounter)
    local n = math.ceil(#encoded / CHUNK_SIZE)
    for i = 1, n do
        local part = encoded:sub((i - 1) * CHUNK_SIZE + 1, i * CHUNK_SIZE)
        Enqueue(("%s\t%s\t%d\t%d\t%s"):format(kind, id, i, n, part), channel, nil, tag)
    end
    return true
end

-- Asks these partners (GUIDs) in my guild for their progress.
function Comm:RequestFromGuild(guids)
    if not IsInGuild() then return end
    local line = ""
    for _, guid in ipairs(guids) do
        local short = guid:gsub("^Player%-", "")
        if line ~= "" and #line + #short + 1 > 240 then
            Enqueue("Q\t" .. line, "GUILD", nil, "guildrequest")
            line = ""
        end
        line = line == "" and short or (line .. "," .. short)
    end
    if line ~= "" then Enqueue("Q\t" .. line, "GUILD", nil, "guildrequest") end
end

-- My version on a channel ("PARTY", "RAID", "INSTANCE_CHAT", "GUILD"), at
-- most every VERSION_INTERVAL seconds there.
function Comm:SendVersion(channel)
    if not channel or not K:IsReadableVersion(K.version) then return end
    local now = GetTime()
    if versionSentAt[channel] and now - versionSentAt[channel] < VERSION_INTERVAL then return end
    versionSentAt[channel] = now
    if versionReplies[channel] then
        versionReplies[channel]:Cancel()
        versionReplies[channel] = nil
    end
    Enqueue("V\t" .. K.version, channel, nil, "version")
end

-- At login: guild and group hear my version.
function Comm:AnnounceVersion()
    if IsInGuild() then self:SendVersion("GUILD") end
    self:SendVersion(K:GroupChannel())
end

-- Someone on a channel runs an older version: answer with mine after a
-- random delay, unless someone else answers with a version at least as new
-- first (then everyone there has heard it), so a guild doesn't reply in chorus.
local function ScheduleVersionReply(channel)
    if versionReplies[channel] then return end
    versionReplies[channel] = C_Timer.NewTimer(2 + math.random() * 6, function()
        versionReplies[channel] = nil
        Comm:SendVersion(channel)
    end)
end

local VERSION_CHANNELS = { PARTY = true, RAID = true, INSTANCE_CHAT = true, GUILD = true }

local function OnVersion(text, channel, key)
    local version = text:match("^V\t(%S+)$")
    local cmp = version and K:NoteVersion(version, key)
    if not cmp or not VERSION_CHANNELS[channel] then return end
    if cmp < 0 then
        ScheduleVersionReply(channel)
    elseif versionReplies[channel] then
        versionReplies[channel]:Cancel()
        versionReplies[channel] = nil
    end
end

function Comm:RequestFromGroup()
    local channel = K:GroupChannel()
    if not channel then
        K:Print(L["You are not in a group. Ask your partner for an export string instead."])
        return
    end
    Enqueue("R", channel, nil, "request")
    -- send mine along so both sides end up in sync
    K:ScheduleShare(1, true)
    K:Print(L["Requested quest progress from your group."])
end

-- A partner in my guild asks for progress; answer if my GUID is on the list.
local function OnGuildRequest(text, key)
    local list = text:match("^Q\t(.+)$")
    local me = (UnitGUID("player") or ""):gsub("^Player%-", "")
    if not list or me == "" or not K:IsPartnerName(key) then return end
    for short in list:gmatch("[^,]+") do
        if short == me then
            K:ReplyToGuildRequest()
            return
        end
    end
end

-- One chunk of a snapshot: "D" from my group, "G" from my guild.
local function ReceiveChunk(text, key, fromGuild)
    local id, i, n, data = text:match("^[DG]\t(%d+)\t(%d+)\t(%d+)\t(.*)$")
    i, n = tonumber(i), tonumber(n)
    if not id or not i or not n or n < 1 or n > 2000 or i < 1 or i > n then return end
    -- the guild hears everyone's partner sync: only rebuild my partners' progress
    if fromGuild and not K:IsPartnerName(key) then return end

    local slot = (fromGuild and "G:" or "D:") .. key
    local now = GetTime()
    local t = incoming[slot]
    if not t or t.id ~= id or now - t.t > STALE_AFTER then
        t = { id = id, n = n, got = 0, parts = {}, t = now }
        incoming[slot] = t
    end
    t.t = now
    if not t.parts[i] then
        t.parts[i] = data
        t.got = t.got + 1
    end
    if K.UI then K.UI:SetTransferProgress(key, t.got, t.n) end
    if t.got < t.n then return end

    incoming[slot] = nil
    if K.UI then K.UI:SetTransferProgress(key, nil) end
    local snapshot, err = S.Decode(table.concat(t.parts, "", 1, t.n))
    if not snapshot then
        K:Print(L["Received broken data from %s: %s"]:format(K:ShortName(key), tostring(err)))
        return
    end
    -- from the guild only a saved partner's progress counts, going by the GUID inside
    if fromGuild and not K:PartnerKeyByGuid(type(snapshot) == "table" and snapshot.g) then return end
    local prev = K.db.partners[key]
    local prevCount = prev and prev.c and #prev.c
    -- saved under the sender's key, or merged into the same character's
    -- entry under another one (see K:TidyPartners)
    local stored, why = K:StorePartnerSnapshot(snapshot, fromGuild and "guild" or "group", key)
    if not stored and why then
        if not fromGuild then K:Print(L["Ignored data from %s: %s"]:format(K:ShortName(key), why)) end
    elseif stored and prevCount ~= #(K.db.partners[stored].c or {}) then
        K:Print(L["Saved quest progress of %s (%d completed quests). /ketchup to compare."]
            :format(K:ShortName(stored), #(K.db.partners[stored].c or {})))
    end
end

function Comm:OnMessage(text, channel, sender)
    local key = K:NormalizeName(sender)
    if not key then return end
    -- WoW echoes my own addon messages back to me, which shows my surname.
    -- Only trust an echo of something I just sent: in a guild, someone else
    -- can share my first name.
    if K:IsMe(key) then
        if sentAt[text] and GetTime() - sentAt[text] < 30 then K:NoteMyName(key) end
        return
    end

    local kind = text:sub(1, 1)
    if kind == "V" then
        OnVersion(text, channel, key)
        return
    end
    if channel == "GUILD" then
        -- the guild carries versions and the partner sync, nothing else
        if kind == "Q" then
            OnGuildRequest(text, key)
        elseif kind == "G" then
            ReceiveChunk(text, key, true)
        end
        return
    end
    if kind ~= "R" and kind ~= "D" then return end

    if not K.online[key] then
        K.online[key] = true
        if K.UI then K.UI:Refresh() end
    end

    if kind == "R" then
        K:ScheduleShare(1, true)
    else
        ReceiveChunk(text, key, false)
    end
end
