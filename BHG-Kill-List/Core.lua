--[[
BH&G Kill List: Core.lua

The list itself: saved data, names and keys, adding and removing players,
and the merge rule every copy of the list follows so that all guild
members end up with the same list (Sync.lua does the talking).

Each entry is keyed by "name-realm" in lower case. Whole guilds can go on
the list too (db.guilds, keyed by the guild's name in lower case): any
enemy player whose guild is listed counts as kill on sight. The game
never tells an addon who is in an enemy guild, so a member is only
recognised once you see them (nameplate, target, mouseover) and the
game shows their guild.

The guild Blacklist (db.black, keyed like the kill list) is a separate
list of players on our own side to keep out of groups: people who
leave dungeons early and the like. Its entries look exactly like kill
list entries and follow the same merge rule, but it never touches the
kill list: a player can be on one, the other, or both.

Removing a player keeps
a small "removed" marker instead of deleting the entry, so the removal
spreads to guildmates who were offline at the time instead of the player
coming back from their copy.

Two homes. The same code runs as the standalone BH&G Kill List addon and
as the KoS module inside K-UI: Forever (built from these files into
KoS.lua). Whoever builds it can set ns.embedded, ns.DB_NAME,
ns.SOUND_DIR, ns.FRAME_PREFIX and ns.POPUP_PREFIX before this file runs.
When both are installed, K-UI is in charge: the standalone addon sees
K-UI's KoS module running at login and stays asleep (no events, no
windows, no messages), and K-UI takes over its list and records. If
K-UI's module is turned off (/kos off), the standalone addon runs as
usual. Both speak the same guild protocol, so guild members on either
one share one list.

Forever notes (same as K-Targeter in Kain-UI Forever):
  * Names, flags and GUIDs read from units can be SECRET values in
    restricted situations (mostly instances and some combat). A secret
    can't be compared, indexed or joined, so every unit read goes through
    Plain() and a secret simply counts as "unknown".
  * The client stops showing Lua errors after 100 per session, so every
    event handler runs through Guarded().
--]]

local ADDON_NAME, ns = ...

ns.ADDON_NAME = ADDON_NAME
ns.DB_NAME = ns.DB_NAME or "BHGKillListDB"
ns.SOUND_DIR = ns.SOUND_DIR or ("Interface\\AddOns\\" .. ADDON_NAME .. "\\Sounds\\")
ns.FRAME_PREFIX = ns.FRAME_PREFIX or "BHGKillList"
ns.POPUP_PREFIX = ns.POPUP_PREFIX or "BHGKOS_"
ns.active = false -- true once this copy is the one running
ns.TITLE = "BH&G Kill List"
ns.PREFIX = "|cffe03c3cBH&G Kill List:|r "
-- The Kill List's own version. K-UI's build sets it (its toc carries K-UI's version, not this one).
ns.VERSION = ns.VERSION or (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON_NAME, "Version"))
	or (GetAddOnMetadata and GetAddOnMetadata(ADDON_NAME, "Version")) or "?"

-----------------------------------------------------------------------
-- Secret-value and error-containment helpers
-----------------------------------------------------------------------

local function IsSecret(v)
	if issecretvalue and issecretvalue(v) then return true end
	if type(v) == "table" and issecrettable and issecrettable(v) then return true end
	return false
end

-- v, or nil when v is secret.
function ns.Plain(v)
	if IsSecret(v) then return nil end
	return v
end
local Plain = ns.Plain

-- A plain, non-empty string or nil.
function ns.PlainText(v)
	v = Plain(v)
	if type(v) == "string" and v ~= "" then return v end
	return nil
end

ns.errorCounts = {}
function ns.Guarded(label, fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then
			local n = (ns.errorCounts[label] or 0) + 1
			ns.errorCounts[label] = n
			if n == 1 then
				print(ns.PREFIX .. "'" .. label .. "' hit an error (further ones are counted, not printed): " .. tostring(err))
			end
		end
	end
end

function ns.Print(msg)
	print(ns.PREFIX .. msg)
end

-- Cut a string to at most n bytes without splitting a UTF-8 letter.
function ns.CutText(s, n)
	if type(s) ~= "string" or #s <= n then return s end
	s = s:sub(1, n)
	local i = #s
	while i > 0 do
		local b = s:byte(i)
		if b < 128 then break end
		if b >= 192 then
			local need = (b >= 240 and 4) or (b >= 224 and 3) or 2
			if #s - i + 1 < need then s = s:sub(1, i - 1) end
			break
		end
		i = i - 1
	end
	return s
end

-- Text that goes into the shared list: no separators the sync uses, no
-- chat escape codes, no line breaks, trimmed and capped.
function ns.Clean(s, maxBytes)
	if type(s) ~= "string" then return nil end
	s = s:gsub("[~%^|%c]", " "):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
	s = ns.CutText(s, maxBytes or 80)
	if s == "" then return nil end
	return s
end

function ns.Now()
	return (GetServerTime and GetServerTime()) or time()
end

-----------------------------------------------------------------------
-- Names and keys
-----------------------------------------------------------------------

local function StripRealm(realm)
	if type(realm) ~= "string" then return nil end
	realm = realm:gsub("[%s%-]", "")
	if realm == "" then return nil end
	return realm
end

--[[
Forever names. Every character has a surname ("Sabine Felfingers"). The
game gives it as the second half of a name, where retail WoW puts the
realm: UnitName gives other players' surnames as their "realm", the guild
roster writes "Sabine-Felfingers", and guild messages arrive from
"Sabine Felfingers-Unknown". The game's own realm functions only give an
internal server name ("CAMWOWAU1Realm2PvP") or nothing ("Unknown"), and
UnitName("player") gives your first name alone, so before 1.4.1 your
own name went out as "Kain-CAMWOWAU1Realm2PvP" and guild messages showed
as "Sabine felfingers Unknown".

Keys stay "name-<second half>" in lower case, as before, so every version
in the guild still agrees on them. Only what's shown changed: the server
name and "Unknown" are never shown as a surname, your own surname comes
from GetUnitName("player", true), and guildmates' surnames come from the
roster, their messages and the N message each copy sends with its hello.
--]]

-- The game's name for this server (internal, not a surname).
function ns.MyRealm()
	local r = Plain(GetNormalizedRealmName and GetNormalizedRealmName())
	r = StripRealm(r)
	if not r then r = StripRealm(Plain(GetRealmName and GetRealmName())) end
	return r or "Unknown"
end

-- Is this second half of a name not a real surname: missing, "Unknown",
-- the server's name, or anything with a digit in it (server names have
-- them, surnames never do)?
function ns.IsJunkRealm(r)
	r = StripRealm(r)
	if not r then return true end
	local low = r:lower()
	if low == "unknown" or r:find("%d") then return true end
	return low == ns.MyRealm():lower()
end

-- First letter up, the rest as given ("felfingers" -> "Felfingers").
local function Cap(s)
	if type(s) ~= "string" or s == "" then return s end
	local first = s:sub(1, 1)
	if first:byte() < 128 then return first:upper() .. s:sub(2) end
	return s
end

function ns.MyName()
	local n = ns.PlainText(UnitName("player"))
	return n or "Unknown"
end

-- Any written name ("Sabine-Felfingers", "Sabine Felfingers-Unknown",
-- "Kain-CAMWOWAU1Realm2PvP", "Sabine felfingers Unknown", "Sabine") ->
-- "Sabine", "Felfingers" (or nil when there's no real surname in it).
function ns.ParseName(s)
	s = ns.PlainText(s)
	if type(s) ~= "string" then return nil end
	local words = {}
	for w in s:gsub("%-", " "):gmatch("%S+") do words[#words + 1] = w end
	if not words[1] then return nil end
	local surname
	for i = 2, #words do
		if not ns.IsJunkRealm(words[i]) then surname = Cap(words[i]) break end
	end
	return ns.ProperName(words[1]), surname
end

-- Surnames of the people on our side (you, your guild), by first name in
-- lower case; false when two different people share a first name.
function ns.LearnSurname(name, surname)
	local db = ns.db
	if not db or type(db.people) ~= "table" then return end
	if type(name) ~= "string" or name == "" or ns.IsJunkRealm(surname) then return end
	surname = Cap(StripRealm(surname))
	local k = name:lower()
	local had = db.people[k]
	if had == nil then
		db.people[k] = surname
	elseif had and had:lower() ~= surname:lower() then
		db.people[k] = false
	end
end

function ns.KnownSurname(name)
	local db = ns.db
	if not db or type(db.people) ~= "table" or type(name) ~= "string" then return nil end
	return db.people[name:lower()] or nil
end

-- Your own surname, from the game ("Kain Mercer" -> "Mercer").
local mySurname
function ns.MySurname()
	if mySurname then return mySurname end
	local me = ns.MyName()
	if GetUnitName then
		local ok, full = pcall(GetUnitName, "player", true)
		local n, s = ns.ParseName(ok and full or nil)
		if n and s and n:lower() == me:lower() then
			mySurname = s
			ns.LearnSurname(me, s)
			return s
		end
	end
	return nil
end

-- You, as everyone else writes you: "Kain-Mercer" (the server's name in
-- place of the surname only while the game hasn't given it yet).
function ns.MyFullName()
	return ns.MyName() .. "-" .. (ns.MySurname() or ns.MyRealm())
end

-- Is this name you? A missing or junk surname counts as yours.
function ns.IsMe(name, surname)
	if type(name) ~= "string" or name:lower() ~= ns.MyName():lower() then return false end
	local mine = ns.MySurname()
	if not mine or ns.IsJunkRealm(surname) then return true end
	return StripRealm(surname):lower() == mine:lower()
end

function ns.IsMyKey(key)
	if type(key) ~= "string" then return false end
	local name, rest = key:match("^([^%-]+)%-(.*)$")
	return ns.IsMe(name or key, rest)
end

-- "bob" -> "Bob" (first letter up, rest down; letters beyond plain ASCII
-- are left as typed, which matches how the game spells them anyway).
function ns.ProperName(name)
	if type(name) ~= "string" or name == "" then return name end
	local first, rest = name:sub(1, 1), name:sub(2)
	if first:byte() < 128 then
		return first:upper() .. rest:lower()
	end
	return name
end

-- "Name-Surname", "Name Surname" (how Forever shows it) or "Name" ->
-- name, surname (the server's name when there's none).
function ns.SplitName(full)
	if type(full) ~= "string" then return nil end
	full = full:gsub("^%s+", ""):gsub("%s+$", "")
	local name, realm = full:match("^([^%-]+)%-(.+)$")
	if not name then name, realm = full:match("^(%S+)%s+(%S+)$") end
	if not name then name = full end
	name = ns.Clean(name, 48)
	if not name or name:find(" ") then return nil end
	return ns.ProperName(name), Cap(StripRealm(realm)) or ns.MyRealm()
end

-- (Keys are made exactly as in every earlier version, junk and all, so
-- all copies in the guild keep filing a player under the same key.)
function ns.Key(name, realm)
	return (name .. "-" .. (StripRealm(realm) or ns.MyRealm())):lower()
end

-- An entry for this player on a list (get = ns.Get or ns.GetBlack), and
-- its key. Someone added by first name only (no surname known then) is
-- keyed by the server's name; they're still found once seen in full.
function ns.LookUp(get, name, realm)
	local key = ns.Key(name, realm)
	local e = get(key)
	if e or ns.IsJunkRealm(realm) then return e, key end
	for _, other in ipairs({ ns.Key(name, nil), (name .. "-unknown"):lower() }) do
		e = get(other)
		if e then return e, other end
	end
	return nil, key
end

-- A player's full name the way Forever writes it: "Name Surname", or just
-- "Name" when the surname isn't known (never the server's name).
function ns.FullName(name, realm)
	if type(name) ~= "string" then return "?" end
	if ns.IsJunkRealm(realm) then return ns.ProperName(name) end
	return ns.ProperName(name) .. " " .. Cap(StripRealm(realm))
end

-- How a player is shown everywhere in the addon.
function ns.DisplayName(e)
	if not e then return "?" end
	return ns.FullName(e.n, e.r)
end

-- What /targetexact needs: "Name Surname", or "Name" when the surname
-- isn't known. With a hyphen ("Xal-Thorn"), /targetexact finds no one.
function ns.TargetName(e)
	if not ns.IsJunkRealm(e.r) then
		return e.n .. " " .. e.r
	end
	return e.n
end

function ns.ClassColor(classFile)
	local c = classFile and ((CUSTOM_CLASS_COLORS and CUSTOM_CLASS_COLORS[classFile]) or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]))
	if c then return c.r, c.g, c.b end
	return 0.85, 0.85, 0.85
end

function ns.ColorName(e)
	local r, g, b = ns.ClassColor(e and e.c)
	return string.format("|cff%02x%02x%02x%s|r", r * 255, g * 255, b * 255, ns.DisplayName(e))
end

-- Someone on our side (a guild sender, who added an entry, who saw
-- someone), however it was written -> "Name Surname", the surname filled
-- in from what we know when the text doesn't have it.
function ns.SenderName(sender)
	if type(sender) ~= "string" then return "?" end
	local name, surname = ns.ParseName(sender)
	if not name then return "?" end
	surname = surname or (ns.IsMe(name) and ns.MySurname()) or ns.KnownSurname(name)
	return surname and (name .. " " .. surname) or name
end

function ns.Ago(t)
	if not t then return "never" end
	local d = ns.Now() - t
	if d < 0 then d = 0 end
	if d < 60 then return "just now" end
	if d < 3600 then return math.floor(d / 60) .. "m ago" end
	if d < 86400 then return math.floor(d / 3600) .. "h ago" end
	return math.floor(d / 86400) .. "d ago"
end

-----------------------------------------------------------------------
-- Saved data
-----------------------------------------------------------------------

ns.DEFAULTS = {
	sound = true,          -- play a warning when a listed player shows up
	nearbySound = true,    -- play a sound for every new enemy player nearby
	farPlates = true,      -- show enemy nameplates as far away as the game allows
	banner = true,         -- big on-screen warning
	chat = true,           -- line in chat
	shareSightings = true, -- tell the guild when you spot a listed player
	guildSightings = true, -- show the guild's sightings in your chat
	nearby = true,         -- show the nearby enemies window
	hideInDungeons = true, -- put the nearby window away in dungeons and raids
	nearbyAll = true,      -- list every enemy player nearby, not only listed ones
	nearbyTime = 60,       -- seconds an enemy stays in the nearby window
	alertCooldown = 60,    -- seconds before the same player warns again
	blackWarn = true,      -- warn when a Blacklist player is in your group or invites you
	blackChat = true,      -- point out Blacklist players who whisper you or talk in chat channels
	leavePrompt = true,    -- offer to blacklist someone who leaves your dungeon group
}

function ns.InitDB()
	if type(_G[ns.DB_NAME]) ~= "table" then _G[ns.DB_NAME] = {} end
	local db = _G[ns.DB_NAME]
	ns.loadedWithData = type(db.entries) == "table" and next(db.entries) ~= nil
	if type(db.entries) ~= "table" then db.entries = {} end
	if type(db.guilds) ~= "table" then db.guilds = {} end
	if type(db.black) ~= "table" then db.black = {} end
	if type(db.settings) ~= "table" then db.settings = {} end
	if type(db.pos) ~= "table" then db.pos = {} end
	if type(db.people) ~= "table" then db.people = {} end
	for k, v in pairs(ns.DEFAULTS) do
		if db.settings[k] == nil then db.settings[k] = v end
	end
	db.schema = 1
	ns.db = db
	-- Drop anything that doesn't look like an entry (hand edits, old data).
	for _, list in ipairs({ db.entries, db.black }) do
		for key, e in pairs(list) do
			if type(e) ~= "table" or type(e.n) ~= "string" or type(e.t) ~= "number" then
				list[key] = nil
			end
		end
	end
	for key, g in pairs(db.guilds) do
		if type(g) ~= "table" or type(g.n) ~= "string" or type(g.t) ~= "number" then
			db.guilds[key] = nil
		end
	end
	-- 1.4.1: "last seen by" names saved as "Sabine felfingers Unknown" or
	-- "Kain CAMWOWAU1Realm2PvP" lose the server name and get their capital
	-- back. (Only this PC keeps these; the shared fields are left as they
	-- are and shown tidied instead, so every copy keeps the same list.)
	if (tonumber(db.namesFixed) or 0) < 1 then
		for _, list in ipairs({ db.entries, db.black }) do
			for _, e in pairs(list) do
				if type(e.sb) == "string" then e.sb = ns.SenderName(e.sb) end
			end
		end
		db.namesFixed = 1
	end
	ns.InvalidateHashes()
end

function ns.Setting(k)
	local s = ns.db and ns.db.settings
	if s and s[k] ~= nil then return s[k] end
	return ns.DEFAULTS[k]
end

function ns.SetSetting(k, v)
	ns.db.settings[k] = v
	ns.Fire("SETTINGS_CHANGED", k, v)
end

-----------------------------------------------------------------------
-- Tiny internal event bus (UI listens to list changes this way)
-----------------------------------------------------------------------

local listeners = {}
function ns.Listen(name, fn)
	listeners[name] = listeners[name] or {}
	table.insert(listeners[name], fn)
end
function ns.Fire(name, ...)
	for _, fn in ipairs(listeners[name] or {}) do
		local ok, err = pcall(fn, ...)
		if not ok then
			ns.errorCounts["listener " .. name] = (ns.errorCounts["listener " .. name] or 0) + 1
			if ns.errorCounts["listener " .. name] == 1 then ns.Print("error in " .. name .. ": " .. tostring(err)) end
		end
	end
end

-----------------------------------------------------------------------
-- Wire format and the merge rule
--
-- Shared fields, in order: n name, r realm, c class file, g guild,
-- w reason, b added by, a added at, t changed at, x removed ("1"),
-- y removed by. Numbers in base 36 to keep messages short. Everything
-- else on an entry (level, race, last seen...) stays on this PC.
--
-- A listed guild shares n guild name, w, b, a, t, x and y the same way.
-- A Blacklist entry has the same fields as a kill list entry.
-----------------------------------------------------------------------

local SHARED = { "n", "r", "c", "g", "w", "b", "a", "t", "x", "y" }
local GUILD_SHARED = { "n", "w", "b", "a", "t", "x", "y" }
local NUMERIC = { a = true, t = true }
ns.SHARED_FIELDS = SHARED

local function ToB36(n)
	n = math.floor(tonumber(n) or 0)
	if n <= 0 then return "0" end
	local digits, s = "0123456789abcdefghijklmnopqrstuvwxyz", ""
	while n > 0 do
		local d = n % 36
		s = digits:sub(d + 1, d + 1) .. s
		n = (n - d) / 36
	end
	return s
end
ns.ToB36 = ToB36

local function SerializeWith(fields, e)
	local parts = {}
	for i, f in ipairs(fields) do
		local v = e[f]
		if NUMERIC[f] then
			parts[i] = ToB36(v)
		elseif f == "x" then
			parts[i] = v and "1" or ""
		else
			parts[i] = v or ""
		end
	end
	return table.concat(parts, "~")
end

function ns.Serialize(e) return SerializeWith(SHARED, e) end
function ns.SerializeGuild(g) return SerializeWith(GUILD_SHARED, g) end

local LIMITS = { n = 48, r = 64, c = 20, g = 64, w = 80, b = 80, y = 80 }
local GUILD_LIMITS = { n = 64, w = 80, b = 80, y = 80 }

-- An entry table, or nil when the text isn't a valid one.
local function DeserializeWith(fields, limits, s)
	if type(s) ~= "string" then return nil end
	local parts, i = {}, 1
	for field in (s .. "~"):gmatch("([^~]*)~") do
		parts[i] = field
		i = i + 1
	end
	if #parts ~= #fields then return nil end
	local e = {}
	for idx, f in ipairs(fields) do
		local v = parts[idx]
		if NUMERIC[f] then
			e[f] = tonumber(v, 36)
			if not e[f] then return nil end
		elseif f == "x" then
			e[f] = (v == "1") or nil
		elseif v ~= "" then
			if #v > limits[f] then return nil end
			e[f] = v
		end
	end
	if not e.n or e.n:find("[~%^|]") then return nil end
	-- A change stamped more than a day in the future is a broken clock;
	-- accepting it would make that version impossible to change.
	if e.t > ns.Now() + 86400 then return nil end
	return e
end

function ns.Deserialize(s)
	local e = DeserializeWith(SHARED, LIMITS, s)
	if not e or not e.r or e.n:find("%s") then return nil end
	return e
end

function ns.DeserializeGuild(s)
	return DeserializeWith(GUILD_SHARED, GUILD_LIMITS, s)
end

-- Is a newer than b? Later change wins; a tie is broken the same way on
-- every PC (by the shared text), so everyone settles on the same version.
function ns.IsNewer(a, b, serialize)
	if not b then return true end
	if a.t ~= b.t then return a.t > b.t end
	serialize = serialize or ns.Serialize
	return serialize(a) > serialize(b)
end

-----------------------------------------------------------------------
-- Digests. The list is split into 16 buckets by key; each bucket's
-- digest is the sum of its entries' hashes, so the order entries were
-- added in doesn't matter. Two players with the same bucket digest have
-- the same entries in it, and sync only sends buckets that differ.
-----------------------------------------------------------------------

ns.BUCKETS = 16
ns.BLACK_BUCKETS = 4 -- the Blacklist has buckets of its own (see Sync.lua)

local function Hash(s)
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + s:byte(i)) % 4294967296
	end
	return h
end
ns.Hash = Hash

function ns.BucketOf(key, buckets)
	return (Hash(key) % (buckets or ns.BUCKETS)) + 1
end

local hashCache, blackCache, guildDigest
function ns.InvalidateHashes()
	hashCache, blackCache, guildDigest = nil, nil, nil
end

-- The listed guilds are few, so they share one digest of their own,
-- sent apart from the player buckets (see Sync.lua).
function ns.GuildDigest()
	if guildDigest then return guildDigest end
	local sum = 0
	for key, g in pairs(ns.db.guilds) do
		sum = (sum + Hash(key .. "=" .. ns.SerializeGuild(g))) % 4294967296
	end
	guildDigest = sum
	return sum
end

-- Every guild entry, removed ones too (for sync), in key order.
function ns.AllGuildEntries()
	local list = {}
	for _, g in pairs(ns.db.guilds) do list[#list + 1] = g end
	table.sort(list, function(a, b) return a.n:lower() < b.n:lower() end)
	return list
end

local function Sums(entries, buckets)
	local sums = {}
	for i = 1, buckets do sums[i] = 0 end
	for key, e in pairs(entries) do
		local b = ns.BucketOf(key, buckets)
		sums[b] = (sums[b] + Hash(key .. "=" .. ns.Serialize(e))) % 4294967296
	end
	return sums
end

local function InBucket(entries, buckets, i)
	local list = {}
	for key, e in pairs(entries) do
		if ns.BucketOf(key, buckets) == i then list[#list + 1] = e end
	end
	table.sort(list, function(a, b) return ns.Key(a.n, a.r) < ns.Key(b.n, b.r) end)
	return list
end

function ns.BucketHashes()
	hashCache = hashCache or Sums(ns.db.entries, ns.BUCKETS)
	return hashCache
end

function ns.BlackHashes()
	blackCache = blackCache or Sums(ns.db.black, ns.BLACK_BUCKETS)
	return blackCache
end

function ns.EntriesInBucket(i)
	return InBucket(ns.db.entries, ns.BUCKETS, i)
end

function ns.BlackInBucket(i)
	return InBucket(ns.db.black, ns.BLACK_BUCKETS, i)
end

-----------------------------------------------------------------------
-- The list (and the Blacklist, which works the same way)
-----------------------------------------------------------------------

-- The two player lists. Each names its table in the saved data, what
-- sends a change to the guild, and the events a guildmate's change fires.
local KILL = { field = "entries", send = "SendUpdate", added = "ADDED_BY_GUILD", removed = "REMOVED_BY_GUILD" }
local BLACK = { field = "black", send = "SendBlackUpdate", added = "BLACK_ADDED_BY_GUILD", removed = "BLACK_REMOVED_BY_GUILD" }

local function GetIn(list, key)
	local e = key and ns.db and ns.db[list.field][key]
	if e and not e.x then return e end
	return nil
end

-- Every listed (not removed) entry, sorted by name.
local function ListOf(list)
	local out = {}
	for _, e in pairs(ns.db[list.field]) do
		if not e.x then out[#out + 1] = e end
	end
	table.sort(out, function(a, b) return ns.DisplayName(a):lower() < ns.DisplayName(b):lower() end)
	return out
end

-- The entry for key while it's on the list (not removed), else nil.
function ns.Get(key) return GetIn(KILL, key) end
function ns.GetBlack(key) return GetIn(BLACK, key) end

function ns.GetByName(name, realm)
	return ns.Get(ns.Key(name, realm))
end

function ns.List() return ListOf(KILL) end
function ns.BlackList() return ListOf(BLACK) end
local function CountIn(list)
	local n = 0
	for _, e in pairs(ns.db[list.field]) do
		if not e.x then n = n + 1 end
	end
	return n
end

function ns.Count() return CountIn(KILL) end
function ns.BlackCount() return CountIn(BLACK) end

-- A new change stamp: now, but always after the entry's last one.
local function Stamp(old)
	local t = ns.Now()
	if old and old.t and t <= old.t then t = old.t + 1 end
	return t
end

local function Commit(list, key, e, fromSync)
	local old = ns.db[list.field][key]
	-- Keep what this PC knows that isn't shared (level, last seen...).
	if old then
		for k, v in pairs(old) do
			if e[k] == nil and not ns.IsSharedField(k) then e[k] = v end
		end
	end
	ns.db[list.field][key] = e
	ns.InvalidateHashes()
	ns.Fire("LIST_CHANGED", key, e, fromSync)
	if not fromSync and ns[list.send] then ns[list.send](e) end
end

local sharedSet = {}
for _, f in ipairs(SHARED) do sharedSet[f] = true end
function ns.IsSharedField(k) return sharedSet[k] or false end

local function CopyShared(e)
	local c = {}
	for _, f in ipairs(SHARED) do c[f] = e[f] end
	return c
end

-- Same shared fields, apart from the change stamp?
local function SameShared(a, b)
	for _, f in ipairs(SHARED) do
		if f ~= "t" and a[f] ~= b[f] then return false end
	end
	return true
end

-- Adds or updates a player. info: { name, realm, class, guild, level, race }.
-- Returns the entry and whether it was newly added.
local function AddTo(list, info, reason)
	local name, realm = info.name, info.realm or ns.MyRealm()
	if type(name) ~= "string" or name == "" then return nil end
	local key = ns.Key(name, realm)
	local old = ns.db[list.field][key]
	local e = old and CopyShared(old) or {}
	local wasListed = old and not old.x
	e.n = ns.Clean(name, LIMITS.n)
	e.r = StripRealm(realm) or ns.MyRealm()
	e.c = ns.Clean(info.class, LIMITS.c) or e.c
	e.g = ns.Clean(info.guild, LIMITS.g) or e.g
	if reason ~= nil then e.w = ns.Clean(reason, LIMITS.w) end
	if not wasListed then
		e.b = ns.Clean(ns.MyFullName(), LIMITS.b)
		e.a = ns.Now()
	end
	e.x, e.y = nil, nil
	e.t = Stamp(old)
	if wasListed and SameShared(old, e) then
		-- Nothing changed (same reason, class, guild): don't send anything.
		return old, false
	end
	local localInfo = { lv = info.level, race = info.race }
	for k, v in pairs(localInfo) do e[k] = v end
	Commit(list, key, e)
	return e, not wasListed
end

local function SetReasonIn(list, key, reason)
	local old = GetIn(list, key)
	if not old then return end
	local e = CopyShared(old)
	e.w = ns.Clean(reason, LIMITS.w)
	if e.w == old.w then return end
	e.t = Stamp(old)
	Commit(list, key, e)
end

local function RemoveFrom(list, key)
	local old = GetIn(list, key)
	if not old then return nil end
	local e = CopyShared(old)
	e.x = true
	e.y = ns.Clean(ns.MyFullName(), LIMITS.y)
	e.t = Stamp(old)
	Commit(list, key, e)
	return e
end

-- An entry that came from a guildmate. Returns true when it changed ours.
local function MergeInto(list, e)
	local key = ns.Key(e.n, e.r)
	local old = ns.db[list.field][key]
	if old and not ns.IsNewer(e, old) then return false end
	local wasListed = old and not old.x
	Commit(list, key, e, true)
	if not e.x and not wasListed then
		ns.Fire(list.added, key, e)
	elseif e.x and wasListed then
		ns.Fire(list.removed, key, e)
	end
	return true
end

function ns.Add(info, reason) return AddTo(KILL, info, reason) end
function ns.SetReason(key, reason) return SetReasonIn(KILL, key, reason) end
function ns.Remove(key) return RemoveFrom(KILL, key) end
function ns.MergeIncoming(e) return MergeInto(KILL, e) end

function ns.AddBlack(info, reason) return AddTo(BLACK, info, reason) end
function ns.SetBlackReason(key, reason) return SetReasonIn(BLACK, key, reason) end
function ns.RemoveBlack(key) return RemoveFrom(BLACK, key) end
function ns.MergeIncomingBlack(e) return MergeInto(BLACK, e) end

-- Fill in the class or guild of a listed player once we see them, so a
-- name typed by hand gets its class colour for everyone.
function ns.LearnDetails(key, class, guild)
	local old = ns.Get(key)
	if not old then return end
	class, guild = ns.Clean(class, LIMITS.c), ns.Clean(guild, LIMITS.g)
	local needClass = class and old.c ~= class
	local needGuild = guild and old.g ~= guild
	if not (needClass or needGuild) then return end
	local e = CopyShared(old)
	if needClass then e.c = class end
	if needGuild then e.g = guild end
	e.t = Stamp(old)
	Commit(KILL, key, e)
end

-----------------------------------------------------------------------
-- Whole guilds
-----------------------------------------------------------------------

-- "<Red Hand>" or " red hand " -> "Red Hand"-style text and its key.
function ns.CleanGuildName(name)
	if type(name) ~= "string" then return nil end
	name = name:gsub("^%s*<", ""):gsub(">%s*$", "")
	return ns.Clean(name, GUILD_LIMITS.n)
end

function ns.GuildKey(name)
	name = ns.CleanGuildName(name)
	return name and name:lower()
end

-- The entry for a guild while it's on the list, else nil.
function ns.GetGuild(name)
	local key = ns.GuildKey(name)
	local g = key and ns.db and ns.db.guilds[key]
	if g and not g.x then return g end
	return nil
end

-- Every listed guild, sorted by name.
function ns.GuildList()
	local list = {}
	for _, g in ipairs(ns.AllGuildEntries()) do
		if not g.x then list[#list + 1] = g end
	end
	return list
end

function ns.GuildCount()
	return #ns.GuildList()
end

local function CopyGuild(g)
	local c = {}
	for _, f in ipairs(GUILD_SHARED) do c[f] = g[f] end
	return c
end

local function CommitGuild(key, g, fromSync)
	ns.db.guilds[key] = g
	ns.InvalidateHashes()
	ns.Fire("LIST_CHANGED", nil, nil, fromSync)
	if not fromSync and ns.SendGuildUpdate then ns.SendGuildUpdate(g) end
end

-- Puts a whole guild on the list. Returns the entry and whether it was
-- newly added.
function ns.AddGuild(name, reason)
	name = ns.CleanGuildName(name)
	if not name then return nil end
	local key = name:lower()
	local old = ns.db.guilds[key]
	local wasListed = old and not old.x
	local g = old and CopyGuild(old) or {}
	g.n = (wasListed and old.n) or name
	if reason ~= nil then g.w = ns.Clean(reason, GUILD_LIMITS.w) end
	if not wasListed then
		g.b = ns.Clean(ns.MyFullName(), GUILD_LIMITS.b)
		g.a = ns.Now()
	end
	g.x, g.y = nil, nil
	if wasListed and g.w == old.w then return old, false end
	g.t = Stamp(old)
	CommitGuild(key, g)
	return g, not wasListed
end

function ns.SetGuildReason(name, reason)
	local old = ns.GetGuild(name)
	if not old then return end
	local g = CopyGuild(old)
	g.w = ns.Clean(reason, GUILD_LIMITS.w)
	if g.w == old.w then return end
	g.t = Stamp(old)
	CommitGuild(old.n:lower(), g)
end

function ns.RemoveGuild(name)
	local old = ns.GetGuild(name)
	if not old then return nil end
	local g = CopyGuild(old)
	g.x = true
	g.y = ns.Clean(ns.MyFullName(), GUILD_LIMITS.y)
	g.t = Stamp(old)
	CommitGuild(old.n:lower(), g)
	return g
end

-- A guild typed in lower case gets the game's own spelling once one of
-- its members is seen.
function ns.LearnGuildSpelling(name)
	local old = ns.GetGuild(name)
	name = ns.CleanGuildName(name)
	if not old or not name or old.n == name then return end
	local g = CopyGuild(old)
	g.n = name
	g.t = Stamp(old)
	CommitGuild(name:lower(), g)
end

-- A guild entry that came from a guildmate. Returns true when it changed ours.
function ns.MergeIncomingGuild(g)
	local key = g.n:lower()
	local old = ns.db.guilds[key]
	if old and not ns.IsNewer(g, old, ns.SerializeGuild) then return false end
	local wasListed = old and not old.x
	CommitGuild(key, g, true)
	if not g.x and not wasListed then
		ns.Fire("GUILD_ADDED_BY_GUILD", key, g)
	elseif g.x and wasListed then
		ns.Fire("GUILD_REMOVED_BY_GUILD", key, g)
	end
	return true
end

-----------------------------------------------------------------------
-- Events
-----------------------------------------------------------------------

local frame = CreateFrame("Frame")
ns.frame = frame
local handlers = {}

function ns.On(event, fn)
	if not handlers[event] then
		handlers[event] = {}
		pcall(frame.RegisterEvent, frame, event)
	end
	table.insert(handlers[event], ns.Guarded(event, fn))
end

-- Only ADDON_LOADED and PLAYER_LOGIN reach a copy that isn't running
-- (asleep under K-UI, or K-UI's module turned off).
local STARTUP_EVENTS = { ADDON_LOADED = true, PLAYER_LOGIN = true }
frame:SetScript("OnEvent", function(_, event, ...)
	if not ns.active and not STARTUP_EVENTS[event] then return end
	for _, fn in ipairs(handlers[event] or {}) do fn(...) end
end)

local function Start()
	if ns.active then return end
	ns.InitDB()
	ns.active = true
	ns.Fire("DB_READY")
end

-- K-UI's copy reads its on/off switch from its own saved table.
local function EmbeddedEnabled()
	local saved = _G[ns.DB_NAME]
	return not (type(saved) == "table" and saved.enabled == false)
end

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON_NAME then return end
	if ns.embedded then
		_G.KainUIForeverKoS = ns
		if EmbeddedEnabled() then Start() else ns.disabled = true end
	end
end)

-- Every addon and its saved data is loaded by PLAYER_LOGIN, so this is
-- where the standalone copy decides whether K-UI is in charge.
ns.On("PLAYER_LOGIN", function()
	if ns.embedded then
		if ns.active then ns.ImportStandalone() end
		ns.Fire("LOGIN")
		return
	end
	_G.BHGKillListStandalone = ns
	local master = _G.KainUIForeverKoS
	if master and master.active then
		ns.slaved = true -- K-UI's KoS module runs the show
		return
	end
	Start()
	ns.Fire("LOGIN")
end)

-- K-UI turns its module on or off for the next session.
function ns.SetEnabled(on)
	if not ns.embedded then return end
	if type(_G[ns.DB_NAME]) ~= "table" then _G[ns.DB_NAME] = {} end
	_G[ns.DB_NAME].enabled = on and true or false
	ns.Print("K-UI's kill list is " .. (on and "on" or "off") .. " from your next /reload or login."
		.. (on and "" or " If the standalone BH&G Kill List addon is installed, it takes over then."))
end

-- K-UI's copy: bring in the standalone addon's list, records and settings
-- (when that addon is installed, its saved data is loaded too). Safe to
-- repeat: the list merges by the usual newest-change rule, records keep
-- the higher counts.
function ns.ImportStandalone()
	local old = _G.BHGKillListDB
	if type(old) ~= "table" or old == ns.db then return end
	local db = ns.db
	if type(old.entries) == "table" then
		ns.syncQuiet = true
		for field, merge in pairs({ entries = ns.MergeIncoming, black = ns.MergeIncomingBlack }) do
			for _, e in pairs(type(old[field]) == "table" and old[field] or {}) do
				local copy = type(e) == "table" and type(e.n) == "string" and type(e.t) == "number"
					and ns.Deserialize(ns.Serialize(e))
				if copy then
					for k, v in pairs(e) do
						if copy[k] == nil and not ns.IsSharedField(k) then copy[k] = v end
					end
					merge(copy)
				end
			end
		end
		if type(old.guilds) == "table" then
			for _, g in pairs(old.guilds) do
				local copy = type(g) == "table" and type(g.n) == "string" and type(g.t) == "number"
					and ns.DeserializeGuild(ns.SerializeGuild(g))
				if copy then ns.MergeIncomingGuild(copy) end
			end
		end
		ns.syncQuiet = false
	end
	if type(old.enemies) == "table" then
		db.enemies = db.enemies or {}
		for key, rec in pairs(old.enemies) do
			if type(rec) == "table" and type(rec.n) == "string" then
				local mine = db.enemies[key]
				if not mine then
					mine = {}
					for k, v in pairs(rec) do mine[k] = v end
					db.enemies[key] = mine
				else
					for _, f in ipairs({ "w", "l", "times", "last", "lastWin", "lastLoss" }) do
						if type(rec[f]) == "number" and (mine[f] or 0) < rec[f] then mine[f] = rec[f] end
					end
					if type(rec.first) == "number" and (not mine.first or rec.first < mine.first) then mine.first = rec.first end
					for _, f in ipairs({ "c", "lv", "race", "g", "zone" }) do
						if mine[f] == nil then mine[f] = rec[f] end
					end
				end
			end
		end
	end
	-- Settings and window spots only the first time.
	if not db.imported then
		db.imported = true
		if type(old.settings) == "table" then
			for k, v in pairs(old.settings) do db.settings[k] = v end
		end
		if type(old.pos) == "table" then
			for k, v in pairs(old.pos) do db.pos[k] = v end
		end
	end
	ns.Fire("LIST_CHANGED")
end
