--[[
GuildMap.lua -- guild members' live positions on the world map and minimap.

Kain (30 Nov 2026): "Live player coordinates to guild through kos stand
alone and k:ui core (so we can always see each other on the map) update
this only once per second".

One file, two homes. This exact file runs inside K-UI: Forever (Dev
source/GuildMap.lua, its one home) and is copied byte for byte into the
standalone BH&G Kill List (KoS-Mod BHG-Kill-List/GuildMap.lua). It needs
nothing from either addon: it works out which addon it is in from the
addon name the game passes in.

Both installed: no double sending. Each copy adds itself to the shared
table _G.BHGGuildMap when it loads; at PLAYER_LOGIN the copy with the
highest rank (K-UI 2, Kill List 1) is in charge and every other copy
stays asleep (no events, no ticker, no pins). /gmap always talks to the
copy in charge. This is the same "K-UI is in charge" rule KoS uses.

Messages, prefix "BHGMap", GUILD channel only, one line each:

  P:1:<uiMapID>:<x>:<y>:<CLASS>   "I am here": x and y are the map
                                  position times 10000 (0..10000) on the
                                  map C_Map.GetBestMapForUnit gives;
                                  CLASS is UnitClass's file name, for the
                                  pin's colour (may be empty)
  X:1                             "I've stopped sharing": guildmates drop
                                  my pin straight away

The 1 is the protocol version; a copy ignores any other version, so a
later format can't confuse an older client.

Sending (once a second at most, as Kain asked): a 1 s ticker sends one
message per tick at most. P goes out only when the map or the rounded
position changed, or every KEEPALIVE seconds standing still so
guildmates know we are still there. Nothing is queued: a position is out
of date a second later, so a throttled send is just skipped and the next
tick sends the newer one. When the game answers with a lockdown or
restriction, sending waits 5 s (the client's own "restricted" checks are
not trusted: on Forever they say "yes" in the open world while sending
works; the answer from each send decides, as in KoS and K-Targeter).

Paused (one X goes out, then nothing) while: sharing is off, not in a
guild, inside any instance (dungeon, raid, battleground, arena; IsInInstance,
and an unreadable answer counts as inside), or the game gives no plain
position (C_Map gives none in instances, and a secret value counts as
none). Positions and names are never compared or indexed while secret:
every read goes through Plain().

Receiving: a guildmate's pin is kept until STALE seconds after their
last message (two keep-alives missed) or until their X. Our own messages
come back to us on GUILD and are skipped (our name in its Name,
Name-Surname and Name-Realm forms; Forever names carry a surname, so a
first name alone only counts as us when the text is the one we just sent).

Drawing (guildmates in our party or raid get no dot: the game's own group
dots follow them more closely; see "your group" below):
  * World map: small class-coloured dots on WorldMapFrame's canvas,
    re-placed five times a second while the map is open (so zooming and
    changing maps follow) and straight away when a message arrives. A
    member on another map is converted through world coordinates
    (C_Map.GetWorldPosFromMapPos then GetMapPosFromWorldPos), so a zone
    pin also shows on its continent. Hover a dot for the name.
  * Minimap: the same dots, placed by distance in yards (map size from
    C_Map.GetMapWorldSize, else measured with GetWorldPosFromMapPos),
    over the minimap's view radius (C_Minimap.GetViewRadius, else the
    usual outdoor radius per zoom), turned with the player when the
    minimap rotates. Dots outside a round minimap (or outside a square
    one, per GetMinimapShape, which K-UI's Square Minimap answers) are
    hidden.

Settings: on by default, account-wide. Off is saved as guildMapOff = true
in KainUIForeverAccountDB (K-UI) or BHGKillListDB (Kill List). /gmap on,
/gmap off, /gmap status. K-UI also has a box in its options.
]]

local ADDON_NAME, host = ...

local IS_KUI = ADDON_NAME == "Kain-UI-Forever"
local RANK = IS_KUI and 2 or 1
local DB_NAME = IS_KUI and "KainUIForeverAccountDB" or "BHGKillListDB"
local TITLE = IS_KUI and "K-UI: Forever" or "BH&G Kill List"

local PREFIX = "BHGMap"
local PROTO = "1"
local SEND_EVERY = 1     -- seconds between sends, at most
local KEEPALIVE = 5      -- resend an unchanged position this often
local STALE = 12         -- drop a guildmate this long after their last message
local SCALE = 10000      -- map position 0..1 is sent as 0..10000
local MAX_MEMBERS = 300
local WORLD_PIN = 14     -- dot size on screen, world map
local MINI_PIN = 10      -- dot size, minimap
local DOT = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
-- Outdoor minimap view diameter in yards per zoom level, for clients
-- without C_Minimap.GetViewRadius.
local MINIMAP_YARDS = { [0] = 466 + 2 / 3, 400, 333 + 1 / 3, 266 + 2 / 3, 200, 133 + 1 / 3 }

local GM = { stats = { sent = 0, failed = 0, throttled = 0, received = 0, lastResult = "none", zmapSent = 0, zmapReceived = 0 } }
if type(host) == "table" then host.GuildMap = GM end

local registry = _G.BHGGuildMap
if type(registry) ~= "table" then
	registry = { copies = {} }
	_G.BHGGuildMap = registry
end
registry.copies[#registry.copies + 1] = { rank = RANK, addon = ADDON_NAME, title = TITLE, gm = GM }

local stats = GM.stats
local members = {}   -- sender -> { name, map, x, y, class, at, conv }
GM.members = members

-- ---- small helpers ----------------------------------------------------------

local function Plain(v)
	if issecretvalue then
		local ok, secret = pcall(issecretvalue, v)
		if not ok or secret then return nil end
	end
	return v
end

local function Pack(ok, ...)
	if ok then return ... end
	return nil
end

-- Call fn safely: its results, or nil when it is missing or errors.
local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	return Pack(pcall(fn, ...))
end

local function Now() return GetTime() end

local function Print(text)
	print("|cff4fc3f7Guild map:|r " .. text)
end

-- Every handler runs through Guard: an error is kept for /gmap status
-- instead of adding to the client's error count.
local function Guard(label, fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then GM.lastError = label .. ": " .. tostring(err) end
	end
end

local function DB()
	local db = _G[DB_NAME]
	if type(db) ~= "table" then
		db = {}
		_G[DB_NAME] = db
	end
	return db
end

function GM:IsEnabled()
	return DB().guildMapOff ~= true
end

local function InGuild()
	return Plain(Call(IsInGuild)) == true
end

local function InInstance()
	if not IsInInstance then return false end
	local inside, kind = Call(IsInInstance)
	inside, kind = Plain(inside), Plain(kind)
	if inside == nil and kind == nil then return true end -- unreadable: treat as inside
	return inside == true or (type(kind) == "string" and kind ~= "none")
end

local function Vector(x, y)
	return CreateVector2D and Call(CreateVector2D, x, y)
end

local function XY(vec)
	vec = Plain(vec)
	if type(vec) ~= "table" and type(vec) ~= "userdata" then return nil end
	local x, y = Call(vec.GetXY, vec)
	x, y = Plain(x), Plain(y)
	if type(x) ~= "number" or type(y) ~= "number" then return nil end
	return x, y
end

-- Our own map and position (0..1), or nil when the game gives none.
local function MyPosition()
	if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then return nil end
	local mapID = Plain(Call(C_Map.GetBestMapForUnit, "player"))
	if type(mapID) ~= "number" or mapID <= 0 then return nil end
	local x, y = XY(Call(C_Map.GetPlayerMapPosition, mapID, "player"))
	if not x or x < 0 or x > 1 or y < 0 or y > 1 or (x == 0 and y == 0) then return nil end
	return mapID, x, y
end
GM.MyPosition = MyPosition

local function MapName(mapID)
	local info = Plain(C_Map and Call(C_Map.GetMapInfo, mapID))
	local name = type(info) == "table" and Plain(info.name)
	return type(name) == "string" and name or ("map " .. tostring(mapID))
end

local myClass = ""
local myNames, myFirst = {}, nil

local function LearnMe()
	local first = Plain(Call(UnitName, "player"))
	if type(first) ~= "string" or first == "" then return end
	myFirst = first
	myNames[first] = true
	local full = Plain(Call(GetUnitName, "player", true))
	if type(full) == "string" and full ~= "" then
		myNames[full] = true
		myNames[(full:gsub(" ", "-"))] = true
	end
	local realm = Plain(Call(GetNormalizedRealmName)) or Plain(Call(GetRealmName))
	if type(realm) == "string" and realm ~= "" then myNames[first .. "-" .. realm:gsub(" ", "")] = true end
	local _, classFile = Call(UnitClass, "player")
	classFile = Plain(classFile)
	myClass = (type(classFile) == "string" and classFile:match("^%u+$")) or ""
end

-- ---- sending ----------------------------------------------------------------

local function ResultName(result)
	if result == nil or result == true or result == 0 then return "Success" end -- 0 is Enum.SendAddonMessageResult.Success
	if result == false then return "Failed" end
	local results = Enum and Enum.SendAddonMessageResult
	if results then
		for k, v in pairs(results) do
			if v == result then return k end
		end
	end
	return tostring(result)
end

local blockedUntil = 0
local lastSentText, lastSentAt = nil, -math.huge

local function Send(text, prefix)
	local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
	if not send or Now() < blockedUntil then return false end
	local ok, result = pcall(send, prefix or PREFIX, text, "GUILD")
	local name = ok and ResultName(Plain(result)) or "Error"
	stats.lastResult = name
	if name == "Success" then
		if prefix then
			stats.zmapSent = stats.zmapSent + 1
		else
			stats.sent = stats.sent + 1
			lastSentText, lastSentAt = text, Now()
		end
		return true
	end
	if name:find("Throttle") then
		stats.throttled = stats.throttled + 1
		return false
	end
	if name:find("Lockdown") or name:find("Restrict") or name:find("Disallow") then
		blockedUntil = Now() + 5
	end
	stats.failed = stats.failed + 1
	return false
end

local last = { map = nil, x = nil, y = nil, at = -math.huge }
local shared = false -- guildmates hold a pin for us (a P since our last X)

-- Why we aren't sending right now, or nil.
local function PauseReason()
	if not GM:IsEnabled() then return "sharing is off (/gmap on)" end
	if not InGuild() then return "not in a guild" end
	if InInstance() then return "inside an instance" end
	if not MyPosition() then return "the game gives no map position here" end
	return nil
end
GM.PauseReason = PauseReason

local function SendGone()
	if shared and InGuild() and Send("X:" .. PROTO) then
		shared = false
		last.map = nil
	end
	if not InGuild() then shared = false end
end

-- Zmap (Rev 291). Kain sent Zmap 1.7.12 (Forever) after OpenMap: Zmap
-- draws its own map window with no API for other addons, but it shows any
-- guildmate who sends its own position message: prefix "Zmap", GUILD,
-- tab-separated "P <uiMapID> <x %.4f> <y %.4f> <level> <CLASS>" on a zone
-- or city map (it walks up parent maps the same way), kept 75 s; "Q" is a
-- Zmap user logging in and asking everyone where they are. So guildmates
-- with K-UI or the Kill List show on Zmap when we also send that line,
-- and Zmap users show on our dots when we read it. We only speak its
-- message format; none of its code (GPL-3.0) is used.
-- The Zmap line goes out only while a Zmap user in the guild has been heard
-- from in the last ZMAP_LISTEN seconds (or asked with Q), on the same
-- 1 s tick (its own prefix, so its own budget), when we moved or every
-- ZMAP_KEEPALIVE seconds. Zmap has no "gone" message: when we pause, its
-- pin stays until its own 75 s runs out, as with Zmap's own users.
local ZMAP_PREFIX = "Zmap"
local ZMAP_LISTEN = 10 * 60
local ZMAP_KEEPALIVE = 30
local ZMAP_STALE = 75
local zmapHeardAt, zmapAsked = -math.huge, false
local zmapLast = { map = nil, x = nil, y = nil, at = -math.huge }

-- Our position on the zone (or city) map Zmap knows: walks up from the
-- best map as Zmap does. mapID, x, y or nil.
local function ZonePosition(mapID)
	local zoneType = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3
	local found = false
	for _ = 1, 6 do
		local info = Plain(Call(C_Map.GetMapInfo, mapID))
		if type(info) ~= "table" then return nil end
		local kind = Plain(info.mapType)
		if kind == nil or kind == zoneType then
			found = true
			break
		end
		if type(kind) == "number" and kind < zoneType then return nil end -- a continent or the world: no zone
		mapID = Plain(info.parentMapID)
		if type(mapID) ~= "number" or mapID <= 0 then return nil end
	end
	if not found then return nil end
	local x, y = XY(Call(C_Map.GetPlayerMapPosition, mapID, "player"))
	if not x or (x == 0 and y == 0) then return nil end
	return mapID, x, y
end

local function SendZmap(mapID)
	if Now() - zmapHeardAt > ZMAP_LISTEN then return end
	local zm, zx, zy = ZonePosition(mapID)
	if not zm then return end
	local now = Now()
	local moved = zm ~= zmapLast.map or math.abs(zx - (zmapLast.x or 0)) > 0.0005 or math.abs(zy - (zmapLast.y or 0)) > 0.0005
	if not (moved or zmapAsked or now - zmapLast.at >= ZMAP_KEEPALIVE - 0.01) then return end
	local level = Plain(Call(UnitLevel, "player"))
	if type(level) ~= "number" then level = 0 end
	local text = string.format("P\t%d\t%.4f\t%.4f\t%d\t%s", zm, zx, zy, level, myClass)
	if Send(text, ZMAP_PREFIX) then
		zmapLast.map, zmapLast.x, zmapLast.y, zmapLast.at = zm, zx, zy, now
		zmapAsked = false
	end
end

local Prune -- below

local function Tick()
	Prune()
	local reason = PauseReason()
	GM.paused = reason
	if reason then
		SendGone()
		return
	end
	local mapID, x, y = MyPosition()
	local xi, yi = math.floor(x * SCALE + 0.5), math.floor(y * SCALE + 0.5)
	local now = Now()
	SendZmap(mapID)
	if mapID == last.map and xi == last.x and yi == last.y and now - last.at < KEEPALIVE - 0.01 then return end
	if Send(string.format("P:%s:%d:%d:%d:%s", PROTO, mapID, xi, yi, myClass)) then
		last.map, last.x, last.y, last.at = mapID, xi, yi, now
		shared = true
	end
end
GM.Tick = Tick

-- ---- receiving --------------------------------------------------------------

local dirtyWorld, dirtyMini = true, true -- pins need placing again

local function IsMe(sender, text)
	if myNames[sender] then return true end
	local first = sender:match("^([^%-]+)")
	return first ~= nil and first == myFirst and text == lastSentText and Now() - lastSentAt < 5
end

function Prune()
	local now = Now()
	for who, e in pairs(members) do
		if now - e.at > (e.ttl or STALE) then
			members[who] = nil
			dirtyWorld, dirtyMini = true, true
		end
	end
end

local function CountMembers()
	local n = 0
	for _ in pairs(members) do n = n + 1 end
	return n
end

-- A Zmap user's line (see ZMAP_PREFIX above).
local function OnZmap(text, sender)
	local kind, rest = text:match("^(%u)\t?(.*)$")
	if kind == "Q" then
		zmapHeardAt, zmapAsked = Now(), true
		return
	end
	if kind ~= "P" then return end
	local m, xs, ys, cls = rest:match("^(%d+)\t([%d%.]+)\t([%d%.]+)\t%d*\t?(%u*)")
	m, xs, ys = tonumber(m), tonumber(xs), tonumber(ys)
	if not (m and xs and ys) or m < 1 or m >= 1000000 or xs > 1 or ys > 1 then return end
	zmapHeardAt = Now()
	stats.zmapReceived = stats.zmapReceived + 1
	local e = members[sender]
	if e and e.ttl == nil and Now() - e.at <= STALE then return end -- our own message from them is newer and finer
	if not e then
		if CountMembers() >= MAX_MEMBERS then return end
		e = { name = (sender:gsub("%-", " ")) }
		members[sender] = e
	end
	e.map, e.x, e.y, e.at, e.conv, e.ttl = m, xs, ys, Now(), nil, ZMAP_STALE
	e.class = cls ~= "" and cls or nil
	dirtyWorld, dirtyMini = true, true
end

function GM:OnMessage(prefix, text, channel, sender)
	prefix = Plain(prefix)
	if (prefix ~= PREFIX and prefix ~= ZMAP_PREFIX) or Plain(channel) ~= "GUILD" then return end
	text, sender = Plain(text), Plain(sender)
	if type(text) ~= "string" or type(sender) ~= "string" or sender == "" then return end
	if prefix == ZMAP_PREFIX then
		if not myNames[sender] and not myNames[(sender:gsub(" ", "-"))] then OnZmap(text, sender) end
		return
	end
	if IsMe(sender, text) then return end
	local kind, proto, rest = text:match("^(%u):(%d+):?(.*)$")
	if proto ~= PROTO then return end
	if kind == "X" then
		stats.received = stats.received + 1
		if members[sender] then
			members[sender] = nil
			dirtyWorld, dirtyMini = true, true
		end
		return
	end
	if kind ~= "P" then return end
	local m, xs, ys, cls = rest:match("^(%d+):(%d+):(%d+):(%u*)$")
	m, xs, ys = tonumber(m), tonumber(xs), tonumber(ys)
	if not (m and xs and ys) or m < 1 or m >= 1000000 or xs > SCALE or ys > SCALE then return end
	stats.received = stats.received + 1
	local e = members[sender]
	if not e then
		if CountMembers() >= MAX_MEMBERS then return end
		e = { name = (sender:gsub("%-", " ")) }
		members[sender] = e
	end
	e.map, e.x, e.y, e.at, e.conv, e.ttl = m, xs / SCALE, ys / SCALE, Now(), nil, nil
	e.class = cls ~= "" and cls or nil
	dirtyWorld, dirtyMini = true, true
end

-- ---- your group -------------------------------------------------------------
-- Rev 293. Kain: "can we change it so it's disabled for party members? the
-- blizzard version for party members updates more frequently, so we can
-- defer to that. We should continue to show this for all other guildies
-- as usual". Guildmates in our party or raid get no dot of ours (world map,
-- OpenMap and minimap alike: the game's own group dots, and OpenMap's and
-- Zmap's, follow them more closely); everyone else keeps theirs. We still
-- send and still keep their positions (sending is what lets guildmates
-- outside the group see us; /gmap status marks them "in your group"), and
-- the dot comes back the moment they leave the group.
-- The group's names are gathered on GROUP_ROSTER_UPDATE (and at login and
-- each loading screen) in every form a sender can carry: Name-Surname
-- (GetUnitName's "Name Surname" with a hyphen), Name-Realm, and the name
-- alone. A name read as secret (inside instances, where we don't draw
-- anyway) is simply skipped.
local grouped = {}

local function AddName(set, name)
	name = Plain(name)
	if type(name) ~= "string" or name == "" then return end
	set[name] = true
	set[(name:gsub(" ", "-"))] = true
end

local function ReadGroup()
	local set = {}
	local raid = Plain(Call(IsInRaid)) == true
	local count = raid and (Plain(Call(GetNumGroupMembers)) or 0) or 4
	if type(count) ~= "number" then count = 0 end
	for i = 1, math.min(count, 40) do
		local unit = (raid and "raid" or "party") .. i
		if Plain(Call(UnitExists, unit)) == true then
			AddName(set, Call(GetUnitName, unit, true))
			local name, realm = Call(UnitName, unit)
			name, realm = Plain(name), Plain(realm)
			if type(name) == "string" and name ~= "" then
				AddName(set, name)
				if type(realm) == "string" and realm ~= "" then AddName(set, name .. "-" .. realm:gsub(" ", "")) end
			end
		end
	end
	grouped = set
	dirtyWorld, dirtyMini = true, true
end
GM.ReadGroup = ReadGroup

local function InMyGroup(sender)
	return grouped[sender] == true or grouped[(sender:gsub(" ", "-"))] == true
end
GM.InMyGroup = InMyGroup

-- ---- map maths --------------------------------------------------------------

-- A member's position on another map (0..1, may fall outside), or nil.
local function OnMap(e, mapID)
	if e.map == mapID then return e.x, e.y end
	e.conv = e.conv or {}
	local c = e.conv[mapID]
	if c == nil then
		c = false
		local v = Vector(e.x, e.y)
		if v and C_Map and C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos then
			local instance, world = Call(C_Map.GetWorldPosFromMapPos, e.map, v)
			instance, world = Plain(instance), Plain(world)
			if instance and world then
				local _, pos = Call(C_Map.GetMapPosFromWorldPos, instance, world, mapID)
				local x, y = XY(pos)
				if x then c = { x, y } end
			end
		end
		e.conv[mapID] = c
	end
	if c then return c[1], c[2] end
	return nil
end

local sizes = {}

-- A map's width and height in yards, or nil.
local function MapYards(mapID)
	local s = sizes[mapID]
	if s == nil then
		s = false
		local w, h
		if C_Map and C_Map.GetMapWorldSize then
			w, h = Call(C_Map.GetMapWorldSize, mapID)
			w, h = Plain(w), Plain(h)
		end
		if not (type(w) == "number" and type(h) == "number" and w > 0 and h > 0) and C_Map and C_Map.GetWorldPosFromMapPos then
			local function World(x, y)
				local v = Vector(x, y)
				if not v then return nil end
				local _, world = Call(C_Map.GetWorldPosFromMapPos, mapID, v)
				return XY(world)
			end
			local ax, ay = World(0, 0)
			local bx, by = World(1, 0)
			local cx, cy = World(0, 1)
			if ax and bx and cx then
				w = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
				h = math.sqrt((cx - ax) ^ 2 + (cy - ay) ^ 2)
			end
		end
		if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then s = { w, h } end
		sizes[mapID] = s
	end
	if s then return s[1], s[2] end
	return nil
end
GM.MapYards = MapYards

-- ---- pins -------------------------------------------------------------------

local function ClassColor(class)
	local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	if type(c) == "table" and type(c.r) == "number" then return c.r, c.g, c.b end
	return 0.25, 0.9, 0.35 -- guild green when the class is unknown
end

local function PinEnter(self)
	if not (self.member and GameTooltip) then return end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:SetText(self.member.name, ClassColor(self.member.class))
	GameTooltip:AddLine(MapName(self.member.map), 1, 1, 1)
	GameTooltip:Show()
end

local function PinLeave()
	if GameTooltip then GameTooltip:Hide() end
end

local function NewPin(parent, levelAbove)
	local pin = CreateFrame("Frame", nil, parent)
	if not (InCombatLockdown and InCombatLockdown()) then
		pcall(pin.SetFrameLevel, pin, (parent:GetFrameLevel() or 0) + levelAbove)
	end
	pin.ring = pin:CreateTexture(nil, "OVERLAY", nil, 6)
	pin.ring:SetAllPoints(pin)
	pin.ring:SetTexture(DOT)
	pin.ring:SetVertexColor(0, 0, 0, 1)
	pin.dot = pin:CreateTexture(nil, "OVERLAY", nil, 7)
	pin.dot:SetPoint("CENTER", pin, "CENTER", 0, 0)
	pin.dot:SetTexture(DOT)
	pin:EnableMouse(true)
	if pin.SetMouseClickEnabled then pcall(pin.SetMouseClickEnabled, pin, false) end
	pin:SetScript("OnEnter", PinEnter)
	pin:SetScript("OnLeave", PinLeave)
	pin:Hide()
	return pin
end

local function ShowPin(pin, e, size)
	pin.member = e
	pin:SetSize(size, size)
	pin.dot:SetSize(size * 0.7, size * 0.7)
	pin.dot:SetVertexColor(ClassColor(e.class))
	pin:Show()
end

-- World map ---------------------------------------------------------------------

local worldPins, worldUpdater = {}, nil

-- OpenMap (Rev 290). Kain: "mods like OpenMap & Z-Map will block this ...
-- can you inspect their code to see how we can pass through our live
-- coords to their modified map?" OpenMap keeps WorldMapFrame and its
-- canvas but draws its stitched world over it: its art reaches frame
-- level OpenMapAPI.ArtTopLevel() on the canvas (our dots at canvas + 500
-- were under it), and the view shows past the map underneath (the host
-- map, WorldMapFrame:GetMapID()), so a dot outside 0..1 on it is still on
-- screen. Its public API (OpenMap's API.lua, major 1) gives what we need:
-- IsStitched(), WorldFromMap(uiMapID, x, y) -> u, v on the stitched world,
-- and MapFromWorld(host, u, v) -> x, y on the canvas. Frame levels on the
-- map can't change in combat on Forever (OpenMap's Compat.lua waits for
-- combat to end for the same reason), so dots are lifted out of combat.
local function OpenMapStitched()
	local api = _G.OpenMapAPI
	return type(api) == "table" and api.major == 1 and type(api.IsStitched) == "function"
		and Call(api.IsStitched) == true and api or nil
end

-- A member's spot on OpenMap's canvas, or nil.
local function OnOpenMap(api, e, hostMap)
	local u, v = Call(api.WorldFromMap, e.map, e.x, e.y)
	if type(u) ~= "number" or type(v) ~= "number" then return nil end
	local x, y = Call(api.MapFromWorld, hostMap, u, v)
	if type(x) ~= "number" or type(y) ~= "number" then return nil end
	return x, y
end

-- Keep a dot above OpenMap's art (out of combat only).
local function Lift(pin, level)
	if level and pin:GetFrameLevel() <= level and not (InCombatLockdown and InCombatLockdown()) then
		pcall(pin.SetFrameLevel, pin, level + 5)
	end
end

local function PlaceWorld()
	local map = WorldMapFrame
	local canvas = map and Call(map.GetCanvas, map)
	local shown = map and Plain(Call(map.GetMapID, map))
	local used = 0
	if canvas and type(shown) == "number" then
		local w, h = canvas:GetWidth(), canvas:GetHeight()
		local scale = Plain(Call(map.GetCanvasScale, map))
		if type(scale) ~= "number" or scale <= 0 then scale = 1 end
		local openMap = OpenMapStitched()
		local artTop = openMap and Call(openMap.ArtTopLevel)
		if type(artTop) ~= "number" then artTop = nil end
		for who, e in pairs(members) do
			local x, y, inView
			if InMyGroup(who) then
				inView = false
			elseif openMap then
				x, y = OnOpenMap(openMap, e, shown)
				inView = x and x >= -4 and x <= 5 and y >= -4 and y <= 5 -- the canvas clips the rest
			else
				x, y = OnMap(e, shown)
				inView = x and x >= 0 and x <= 1 and y >= 0 and y <= 1
			end
			if inView then
				used = used + 1
				local pin = worldPins[used]
				if not pin then
					pin = NewPin(canvas, 500)
					worldPins[used] = pin
				end
				Lift(pin, artTop)
				pin:ClearAllPoints()
				pin:SetPoint("CENTER", canvas, "TOPLEFT", x * w, -y * h)
				ShowPin(pin, e, WORLD_PIN / scale)
			end
		end
	end
	for i = used + 1, #worldPins do worldPins[i]:Hide() end
end

local function SetUpWorldMap()
	if worldUpdater or not (WorldMapFrame and WorldMapFrame.GetCanvas) then return end
	worldUpdater = CreateFrame("Frame", nil, WorldMapFrame)
	local wait = 0
	worldUpdater:SetScript("OnUpdate", Guard("world map", function(_, elapsed)
		wait = wait - elapsed
		if wait > 0 and not dirtyWorld then return end
		wait, dirtyWorld = 0.2, false
		PlaceWorld()
	end))
end

-- Minimap -----------------------------------------------------------------------

local miniPins, miniUpdater = {}, nil

local function ViewRadius()
	local r = C_Minimap and Plain(Call(C_Minimap.GetViewRadius))
	if type(r) == "number" and r > 0 then return r end
	local zoom = Plain(Call(Minimap.GetZoom, Minimap)) or 0
	return (MINIMAP_YARDS[zoom] or MINIMAP_YARDS[0]) / 2
end

local function PlaceMini()
	local used = 0
	local pm, px, py, ww, wh
	if next(members) and not InInstance() then pm, px, py = MyPosition() end
	if pm then ww, wh = MapYards(pm) end
	if ww then
		local radius = ViewRadius()
		local halfW, halfH = Minimap:GetWidth() / 2, Minimap:GetHeight() / 2
		local square = Plain(Call(GetMinimapShape)) == "SQUARE"
		local facing
		if GetCVar and Plain(Call(GetCVar, "rotateMinimap")) == "1" then
			facing = Plain(Call(GetPlayerFacing))
			if type(facing) ~= "number" then radius = nil end -- can't turn the dots: hide them
		end
		for who, e in pairs(members) do
			local x, y
			if radius and not InMyGroup(who) then x, y = OnMap(e, pm) end
			if x then
				local east, north = (x - px) * ww, (py - y) * wh
				if facing then
					local c, s = math.cos(facing), math.sin(facing)
					east, north = east * c + north * s, north * c - east * s
				end
				local dx, dy = east / radius * halfW, north / radius * halfH
				local inside
				if square then
					inside = math.abs(dx) <= halfW and math.abs(dy) <= halfH
				else
					inside = (dx / halfW) ^ 2 + (dy / halfH) ^ 2 <= 1
				end
				if inside then
					used = used + 1
					local pin = miniPins[used]
					if not pin then
						pin = NewPin(Minimap, 5)
						miniPins[used] = pin
					end
					pin:ClearAllPoints()
					pin:SetPoint("CENTER", Minimap, "CENTER", dx, dy)
					ShowPin(pin, e, MINI_PIN)
				end
			end
		end
	end
	for i = used + 1, #miniPins do miniPins[i]:Hide() end
end

local function SetUpMinimap()
	if miniUpdater or not Minimap then return end
	miniUpdater = CreateFrame("Frame", nil, Minimap)
	local wait = 0
	miniUpdater:SetScript("OnUpdate", Guard("minimap", function(_, elapsed)
		wait = wait - elapsed
		if wait > 0 and not dirtyMini then return end
		wait, dirtyMini = 0.1, false
		PlaceMini()
	end))
end

local function Redraw()
	dirtyWorld, dirtyMini = false, false
	if WorldMapFrame and WorldMapFrame:IsShown() then pcall(PlaceWorld) end
	if Minimap then pcall(PlaceMini) end
end
GM.Redraw = Redraw

-- ---- on / off, status --------------------------------------------------------

function GM:SetEnabled(on)
	if on then
		DB().guildMapOff = nil
	else
		DB().guildMapOff = true
		SendGone()
		for who in pairs(members) do members[who] = nil end
		Redraw()
	end
end

local function Ago(t)
	return string.format("%ds ago", math.max(0, math.floor(Now() - t + 0.5)))
end

function GM:Status()
	local others = {}
	for _, c in ipairs(registry.copies) do
		if c.gm ~= GM then others[#others + 1] = c.title .. " (asleep)" end
	end
	Print("running from " .. TITLE .. (#others > 0 and (", also installed: " .. table.concat(others, ", ")) or "") .. ".")
	local reason = PauseReason()
	if reason then
		Print("not sharing: " .. reason .. ".")
	else
		local mapID, x, y = MyPosition()
		Print(string.format("sharing your position (%s %.1f, %.1f) at most once a second.", MapName(mapID), x * 100, y * 100))
	end
	Print(string.format("sent %d, throttled %d, failed %d, received %d; last send: %s.",
		stats.sent, stats.throttled, stats.failed, stats.received, stats.lastResult))
	if Now() - zmapHeardAt <= ZMAP_LISTEN or stats.zmapSent > 0 then
		Print(string.format("Zmap users in the guild: also sending Zmap's line (%d sent, %d received).", stats.zmapSent, stats.zmapReceived))
	end
	local list = {}
	for who, e in pairs(members) do
		list[#list + 1] = string.format("%s (%s, %s%s)", e.name, MapName(e.map), Ago(e.at),
			InMyGroup(who) and ", in your group" or "")
	end
	table.sort(list)
	Print(#list > 0 and ("guildmates on the map: " .. table.concat(list, ", ")) or "no guildmates sharing right now.")
	if GM.lastError then Print("last error: " .. GM.lastError) end
end

function GM:Slash(msg)
	local cmd = type(msg) == "string" and msg:lower():match("^%s*(%S*)") or ""
	if cmd == "on" then
		self:SetEnabled(true)
		Print("on. Guildmates who share show on your map and minimap, and they see you.")
	elseif cmd == "off" then
		self:SetEnabled(false)
		Print("off. Your position is no longer shared and guildmates are hidden. /gmap on turns it back on.")
	else
		self:Status()
		Print("/gmap on | off | status")
	end
end

SLASH_BHGGUILDMAP1 = "/gmap"
SLASH_BHGGUILDMAP2 = "/guildmap"
SlashCmdList.BHGGUILDMAP = function(msg)
	local owner = registry.owner
	if owner and owner.gm and owner.gm.Slash then owner.gm:Slash(msg) end
end

-- ---- start-up: the copy in charge runs -----------------------------------------

local function Owner()
	if not registry.owner then
		local best
		for _, c in ipairs(registry.copies) do
			if not best or c.rank > best.rank then best = c end
		end
		registry.owner = best
	end
	return registry.owner
end

local events = CreateFrame("Frame")

local function Register(event)
	return pcall(events.RegisterEvent, events, event)
end

local function Start()
	GM.running = true
	LearnMe()
	if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
		pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
		pcall(C_ChatInfo.RegisterAddonMessagePrefix, ZMAP_PREFIX)
	end
	Register("CHAT_MSG_ADDON")
	Register("ADDON_LOADED") -- the world map may load later
	Register("GROUP_ROSTER_UPDATE")
	Register("PLAYER_ENTERING_WORLD")
	ReadGroup()
	SetUpWorldMap()
	SetUpMinimap()
	if C_Timer and C_Timer.NewTicker then
		C_Timer.NewTicker(SEND_EVERY, Guard("tick", Tick))
	end
end

events:SetScript("OnEvent", Guard("event", function(_, event, ...)
	if event == "PLAYER_LOGIN" then
		if Owner().gm == GM then Start() end
	elseif event == "CHAT_MSG_ADDON" then
		GM:OnMessage(...)
	elseif event == "ADDON_LOADED" then
		SetUpWorldMap()
	elseif event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
		ReadGroup()
	end
end))
Register("PLAYER_LOGIN")
