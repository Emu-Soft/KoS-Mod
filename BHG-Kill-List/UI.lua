--[[
BH&G Kill List: UI.lua

  * the warning banner when a listed player shows up
  * the nearby window (enemy players seen in the last minute, listed ones
    on top in red; left-click a row to target, right-click to add or
    remove)
  * the list window (/kos): search, add, edit reasons, remove, options,
    on three pages: the kill list, the guild Blacklist, Recently Seen

The nearby rows target with a click, which only secure buttons may do.
Secure buttons can't be shown, hidden, moved or changed in combat, so in
combat the rows keep the players they had and only their text updates;
anyone new is counted at the bottom and gets a row once combat ends.
The kill-on-sight warning itself works in combat either way.
--]]

local _, ns = ...

local WHITE = "Interface\\Buttons\\WHITE8X8"
local ACCENT = { 0.88, 0.24, 0.24 }

local function Backdrop(f, alpha)
	if not f.SetBackdrop then Mixin(f, BackdropTemplateMixin) end
	f:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
	f:SetBackdropColor(0.05, 0.05, 0.06, alpha or 0.9)
	f:SetBackdropBorderColor(0.25, 0.25, 0.28, 1)
end

local BACKDROP_TEMPLATE = BackdropTemplateMixin and "BackdropTemplate" or nil

-- Positions are kept by centre, or by top-left corner for a window that
-- changes height (topLeft = true) so its top edge stays put and it only
-- grows downwards.
local function SavePos(f, key, topLeft)
	if topLeft then
		local x, y = f:GetLeft(), f:GetTop()
		if x and y then ns.db.pos[key] = { left = x, top = y } end
		-- Dragging leaves the window anchored wherever the game chose;
		-- pin it by the top-left corner again.
		if x and y and not InCombatLockdown() then
			f:ClearAllPoints()
			f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
		end
		return
	end
	local x, y = f:GetCenter()
	if x and y then ns.db.pos[key] = { x = x, y = y } end
end

local function RestorePos(f, key, point, rel, relPoint, dx, dy)
	f:ClearAllPoints()
	local p = ns.db.pos[key]
	if p and p.left and p.top then
		f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p.left, p.top)
	elseif p and p.x and p.y then
		if point == "TOPLEFT" then
			-- Saved by centre (older versions): turn it into the top-left corner.
			local w, h = f:GetWidth() or 0, f:GetHeight() or 0
			f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p.x - w / 2, p.y + h / 2)
		else
			f:SetPoint("CENTER", UIParent, "BOTTOMLEFT", p.x, p.y)
		end
	else
		f:SetPoint(point, rel, relPoint, dx, dy)
	end
end

local function Text(parent, template, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function NameColor(classFile, name)
	local r, g, b = ns.ClassColor(classFile)
	return string.format("|cff%02x%02x%02x%s|r", r * 255, g * 255, b * 255, name)
end

-----------------------------------------------------------------------
-- Pop-up boxes
-----------------------------------------------------------------------

local function EditBoxOf(dialog)
	return dialog and ((dialog.GetEditBox and dialog:GetEditBox()) or dialog.editBox)
end

-- A pop-up with a text box. onAccept(text, data) runs on the first button
-- and on Enter; start(data) gives the box's starting text.
local function TextPopup(id, def, onAccept, start)
	def.button1 = def.button1 or ACCEPT or "Accept"
	def.button2 = def.button2 or CANCEL or "Cancel"
	def.hasEditBox = 1
	def.timeout = def.timeout or 0
	def.whileDead, def.hideOnEscape = 1, 1
	if def.exclusive == nil then def.exclusive = 1 end
	def.OnShow = function(dialog, data)
		local eb = EditBoxOf(dialog)
		if eb then
			eb:SetText(start and start(data or dialog.data) or "")
			eb:SetFocus()
		end
	end
	def.OnAccept = function(dialog, data)
		local eb = EditBoxOf(dialog)
		onAccept(eb and eb:GetText() or "", data or dialog.data)
	end
	def.EditBoxOnEnterPressed = function(eb)
		local dialog = eb:GetParent()
		def.OnAccept(dialog, dialog.data)
		dialog:Hide()
	end
	def.EditBoxOnEscapePressed = function(eb) eb:GetParent():Hide() end
	StaticPopupDialogs[ns.POPUP_PREFIX .. id] = def
end

-- A name typed in a pop-up, then (a moment later, once it's closed) next(info).
local function AskName(id, text, andThen)
	TextPopup(id, { text = text, maxLetters = 60 }, function(typed)
		local name, realm = ns.SplitName(typed)
		if not name then ns.Print("that isn't a player name.") return end
		C_Timer.After(0.05, function() andThen({ name = name, realm = realm }) end)
	end)
end

AskName("ADD_NAME", "Add a player to the BH&G Kill List.\nName (or Name-Realm):", function(info) ns.AskReason(info) end)
AskName("BLACK_NAME", "Put a player on the guild Blacklist.\nName (or Name-Realm):", function(info) ns.AskBlackReason(info) end)

TextPopup("ADD_GUILD", {
	text = "Put a whole guild on the BH&G Kill List.\nEvery member you come across counts as kill on sight.\nGuild name:",
	maxLetters = 64,
}, function(typed)
	local name = ns.CleanGuildName(typed)
	if not name then ns.Print("that isn't a guild name.") return end
	C_Timer.After(0.05, function() ns.AskGuildReason(name) end)
end, function() return ns.TargetGuild() end)

TextPopup("REASON", { text = "Why is %s kill on sight? (optional)", maxLetters = 80, editBoxWidth = 300 }, function(reason, data)
	if not data then return end
	if data.guild and data.edit then
		ns.SetGuildReason(data.guild, reason)
	elseif data.guild then
		ns.AddGuildWithMessage(data.guild, reason)
	elseif data.edit then
		ns.SetReason(data.key, reason)
	else
		ns.AddWithMessage(data.info, reason)
	end
end, function(data)
	local e = data and ((data.key and ns.Get(data.key)) or (data.guild and ns.GetGuild(data.guild)))
	return e and e.w
end)

TextPopup("BLACK_REASON", { text = "Why put %s on the guild Blacklist? (optional)", maxLetters = 80, editBoxWidth = 300 }, function(reason, data)
	if not data then return end
	if data.edit then
		ns.SetBlackReason(data.key, reason)
	else
		ns.AddBlackWithMessage(data.info, reason)
	end
end, function(data)
	local e = data and data.key and ns.GetBlack(data.key)
	return e and e.w or (data and data.reason)
end)

-- Asked when someone leaves your dungeon group. Not exclusive, so it
-- never closes a box you're typing in, and it goes away by itself.
TextPopup("BLACK_LEAVER", {
	text = "%s left your dungeon group (or was removed from it).\nPut them on the guild Blacklist? Reason:",
	button1 = "Blacklist", button2 = NO or "No",
	maxLetters = 80, editBoxWidth = 300, timeout = 60, exclusive = false,
}, function(reason, data)
	if data then ns.AddBlackWithMessage(data.info, reason) end
end, function(data) return data and data.reason end)

local function YesNoPopup(id, text, onAccept)
	StaticPopupDialogs[ns.POPUP_PREFIX .. id] = {
		text = text,
		button1 = YES or "Yes",
		button2 = NO or "No",
		timeout = 0, whileDead = 1, hideOnEscape = 1, exclusive = 1,
		OnAccept = function(dialog, data) onAccept(data or dialog.data) end,
	}
end

YesNoPopup("REMOVE", "Remove %s from the BH&G Kill List?\nThis takes them off everyone's list.", function(data)
	if data and data.guild then
		ns.RemoveGuildWithMessage(data.guild)
	elseif data and data.key then
		ns.RemoveWithMessage(data.key)
	end
end)

YesNoPopup("BLACK_REMOVE", "Take %s off the guild Blacklist?\nThis takes them off everyone's.", function(data)
	if data and data.key then ns.RemoveBlackWithMessage(data.key) end
end)

function ns.AskReason(info)
	if ns.RefuseAlly(info) then return end
	local shown = NameColor(info.class, ns.FullName(info.name, info.realm))
	StaticPopup_Show(ns.POPUP_PREFIX .. "REASON", shown, nil, { info = info })
end

function ns.AskEditReason(key)
	local e = ns.Get(key)
	if not e then return end
	StaticPopup_Show(ns.POPUP_PREFIX .. "REASON", ns.ColorName(e), nil, { key = key, edit = true })
end

function ns.AskRemove(key)
	local e = ns.Get(key)
	if not e then return end
	StaticPopup_Show(ns.POPUP_PREFIX .. "REMOVE", ns.ColorName(e), nil, { key = key })
end

function ns.AskBlackEdit(key)
	local e = ns.GetBlack(key)
	if not e then return end
	StaticPopup_Show(ns.POPUP_PREFIX .. "BLACK_REASON", ns.ColorName(e), nil, { key = key, edit = true })
end

-- info: a player to add, or one already on the Blacklist (edit their reason).
function ns.AskBlackReason(info)
	local key = ns.Key(info.name, info.realm)
	if ns.GetBlack(key) then return ns.AskBlackEdit(key) end
	if ns.RefuseBlack(info) then return end
	StaticPopup_Show(ns.POPUP_PREFIX .. "BLACK_REASON", NameColor(info.class, ns.FullName(info.name, info.realm)), nil, { info = info })
end

function ns.AskBlackLeaver(info, reason)
	StaticPopup_Show(ns.POPUP_PREFIX .. "BLACK_LEAVER", NameColor(info.class, ns.FullName(info.name, info.realm)), nil, { info = info, reason = reason })
end

function ns.AskBlackRemove(key)
	local e = ns.GetBlack(key)
	if not e then return end
	StaticPopup_Show(ns.POPUP_PREFIX .. "BLACK_REMOVE", ns.ColorName(e), nil, { key = key })
end

function ns.AskBlackName()
	StaticPopup_Show(ns.POPUP_PREFIX .. "BLACK_NAME")
end

local function GuildText(name)
	return "the whole guild |cffffd200<" .. name .. ">|r"
end

function ns.AskGuildReason(name)
	name = ns.CleanGuildName(name)
	if not name or ns.RefuseAllyGuild(name) then return end
	local g = ns.GetGuild(name)
	StaticPopup_Show(ns.POPUP_PREFIX .. "REASON", GuildText(g and g.n or name), nil, { guild = name, edit = g ~= nil })
end

function ns.AskRemoveGuild(name)
	local g = ns.GetGuild(name)
	if not g then return end
	StaticPopup_Show(ns.POPUP_PREFIX .. "REMOVE", GuildText(g.n), nil, { guild = g.n })
end

function ns.AskAddGuild()
	StaticPopup_Show(ns.POPUP_PREFIX .. "ADD_GUILD")
end

function ns.AskAddName()
	StaticPopup_Show(ns.POPUP_PREFIX .. "ADD_NAME")
end

-----------------------------------------------------------------------
-- Warning banner
-----------------------------------------------------------------------

local banner = CreateFrame("Frame", ns.FRAME_PREFIX .. "Banner", UIParent, BACKDROP_TEMPLATE)
banner:SetSize(420, 74)
banner:SetFrameStrata("HIGH")
banner:Hide()
Backdrop(banner, 0.8)
banner:SetBackdropBorderColor(ACCENT[1], ACCENT[2], ACCENT[3], 1)
banner.title = Text(banner, "GameFontNormalLarge", "CENTER")
banner.title:SetPoint("TOP", 0, -8)
banner.title:SetTextColor(1, 0.15, 0.15)
banner.title:SetText("KILL ON SIGHT")
banner.name = Text(banner, "GameFontHighlightLarge", "CENTER")
banner.name:SetPoint("TOP", banner.title, "BOTTOM", 0, -4)
banner.why = Text(banner, "GameFontHighlightSmall", "CENTER")
banner.why:SetPoint("TOP", banner.name, "BOTTOM", 0, -4)
banner.why:SetWidth(400)
banner:SetMovable(true)
banner:SetClampedToScreen(true)
banner:RegisterForDrag("LeftButton")
banner:SetScript("OnDragStart", function(self) if self.unlocked then self:StartMoving() end end)
banner:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() SavePos(self, "banner") end)

local BANNER_TIME = 6
banner:SetScript("OnUpdate", function(self, elapsed)
	if self.unlocked then self:SetAlpha(1) return end
	self.left = (self.left or 0) - elapsed
	if self.left <= 0 then self:Hide() return end
	self:SetAlpha(math.min(1, self.left / 1.0))
end)

-- title and how: for a warning that isn't "kill on sight" (the Blacklist's).
function ns.ShowBanner(e, level, title, how)
	local levelText = (level and level > 0) and ("  |cffcccccc" .. level .. "|r") or ""
	local guild = e.g and ("  |cff999999<" .. e.g .. ">|r") or ""
	banner.title:SetText(title or "KILL ON SIGHT")
	if title then banner.title:SetTextColor(1, 0.6, 0.1) else banner.title:SetTextColor(1, 0.15, 0.15) end
	banner.name:SetText(ns.ColorName(e) .. (how and ("  |cffcccccc" .. how .. "|r") or "") .. levelText .. guild)
	local why = e.w or "No reason given"
	banner.why:SetText(why .. "  |cff999999- added by " .. ns.SenderName(e.b) .. "|r")
	banner.left = BANNER_TIME
	banner:SetAlpha(1)
	banner:Show()
end

function ns.ToggleBannerMove()
	banner.unlocked = not banner.unlocked
	banner:EnableMouse(banner.unlocked)
	if banner.unlocked then
		banner.title:SetText("KILL ON SIGHT")
		banner.title:SetTextColor(1, 0.15, 0.15)
		banner.name:SetText("Drag me where you want the warning")
		banner.why:SetText("Type /kos move again when you're done")
		banner:Show()
	else
		banner:Hide()
	end
	return banner.unlocked
end

-----------------------------------------------------------------------
-- Nearby window
-----------------------------------------------------------------------

local NEARBY_ROWS = 10
local ROW_H = 16
-- The nearby window is as wide as its longest name needs, between these.
local NEARBY_MIN_W, NEARBY_MAX_W = 210, 320
local NEARBY_W = NEARBY_MIN_W

local nearby = CreateFrame("Frame", ns.FRAME_PREFIX .. "Nearby", UIParent, BACKDROP_TEMPLATE)
nearby:SetSize(NEARBY_W, 22)
nearby:SetFrameStrata("MEDIUM")
nearby:SetClampedToScreen(true)
nearby:SetMovable(true)
nearby:EnableMouse(true)
nearby:RegisterForDrag("LeftButton")
nearby:SetScript("OnDragStart", function(self) if not InCombatLockdown() then self:StartMoving() end end)
nearby:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() SavePos(self, "nearby", true) end)
Backdrop(nearby, 0.75)
nearby:Hide()

nearby.title = Text(nearby, "GameFontNormalSmall")
nearby.title:SetPoint("TOPLEFT", 6, -5)
nearby.title:SetText("Horde Scum Nearby")
-- Hovering the window: your record against everyone so far.
nearby:SetScript("OnEnter", function(self)
	if not ns.db then return end
	local w, l, n = ns.Totals()
	GameTooltip:SetOwner(self, "ANCHOR_LEFT")
	GameTooltip:AddLine("Horde Scum Nearby")
	GameTooltip:AddLine("Your record: " .. ns.Score({ w = w, l = l }), 1, 1, 1)
	GameTooltip:AddLine(n .. " enemy player" .. (n == 1 and "" or "s") .. " seen so far", 0.6, 0.6, 0.6)
	GameTooltip:AddLine("Hover a name for your record against them. /kos to see everyone you've met.", 0.5, 0.8, 1, true)
	GameTooltip:Show()
end)
nearby:SetScript("OnLeave", function() GameTooltip:Hide() end)
nearby.footer = Text(nearby, "GameFontDisableSmall")
nearby.footer:SetPoint("BOTTOMLEFT", 6, 4)

local rows = {}

local function RowMenu(row)
	local key, info = row.key, row.info
	if not key then return end
	if MenuUtil and MenuUtil.CreateContextMenu then
		MenuUtil.CreateContextMenu(row, function(_, root)
			root:CreateTitle(info and ns.FullName(info.name, info.realm) or "?")
			if ns.Get(key) then
				root:CreateButton("Edit reason", function() ns.AskEditReason(key) end)
				root:CreateButton("|cffe03c3cRemove from kill list|r", function() ns.AskRemove(key) end)
			else
				root:CreateButton("|cffe03c3cAdd to kill list|r", function() ns.AskReason(info) end)
			end
			local guild = info and info.guild
			if guild and ns.GetGuild(guild) then
				root:CreateButton("|cffe03c3cRemove guild <" .. guild .. "> from kill list|r", function() ns.AskRemoveGuild(guild) end)
			elseif guild then
				root:CreateButton("|cffe03c3cAdd the whole guild <" .. guild .. ">|r", function() ns.AskGuildReason(guild) end)
			end
		end)
	elseif ns.Get(key) then
		ns.AskRemove(key)
	elseif info then
		ns.AskReason(info)
	end
end

-- The rows are made the first time they're needed out of combat: a
-- secure button can't be set up in combat (a /reload mid-fight would
-- otherwise leave them broken).
local function MakeRow(i)
	local row = CreateFrame("Button", ns.FRAME_PREFIX .. "NearbyRow" .. i, nearby, "SecureActionButtonTemplate")
	row:SetSize(NEARBY_W - 8, ROW_H)
	row:SetPoint("TOPLEFT", nearby, "TOPLEFT", 4, -20 - (i - 1) * ROW_H)
	-- Set up the way Spy sets up its rows, which target on Forever: press
	-- and release both registered (the game's "cast on key down" setting
	-- decides which one acts), and the macro in "macrotext".
	row:RegisterForClicks("AnyDown", "AnyUp")
	row:SetAttribute("type1", "macro")
	local hl = row:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.08)
	row.bg = row:CreateTexture(nil, "BACKGROUND")
	row.bg:SetAllPoints()
	row.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.25)
	row.name = Text(row, "GameFontHighlightSmall")
	row.name:SetPoint("LEFT", 3, 0)
	row.name:SetWidth(NEARBY_W - 60)
	row.info = nil
	row.right = Text(row, "GameFontDisableSmall", "RIGHT")
	row.right:SetPoint("RIGHT", -3, 0)
	row:SetScript("PostClick", function(self, button, down)
		if ns.clickDebug then
			local get = (C_CVar and C_CVar.GetCVar) or GetCVar
			local ok, keyDown = pcall(get, "ActionButtonUseKeyDown")
			ns.Print(string.format("click: %s %s | cast on key down: %s | type1 %s | macro %s | in combat: %s",
				tostring(button), down and "press" or "release", ok and tostring(keyDown) or "?",
				tostring(self:GetAttribute("type1")), tostring(self:GetAttribute("macrotext")),
				InCombatLockdown() and "yes" or "no"))
			C_Timer.After(0.3, function()
				ns.Print("target now: " .. tostring(ns.PlainText(UnitName("target")) or "none"))
			end)
		end
		if button == "RightButton" and not down then RowMenu(self) end
	end)
	row:SetScript("OnEnter", function(self)
		if not self.key then return end
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		local n = ns.nearby[self.key]
		local e = ns.Get(self.key)
		GameTooltip:AddLine(e and ns.ColorName(e) or (n and NameColor(n.class, ns.FullName(n.name, n.realm))) or "?")
		if n then
			local bits = {}
			if n.level and n.level > 0 then bits[#bits + 1] = "Level " .. n.level end
			if n.race then bits[#bits + 1] = n.race end
			if #bits > 0 then GameTooltip:AddLine(table.concat(bits, " "), 1, 1, 1) end
			if n.guild then GameTooltip:AddLine("<" .. n.guild .. ">", 0.7, 0.7, 0.7) end
		end
		local g = not e and n and ns.GetGuild(n.guild)
		if e then
			GameTooltip:AddLine("Kill on sight" .. (e.w and (": " .. e.w) or ""), 1, 0.2, 0.2, true)
			GameTooltip:AddLine("Added by " .. ns.SenderName(e.b) .. ", " .. ns.Ago(e.a), 0.6, 0.6, 0.6)
		elseif g then
			GameTooltip:AddLine("Kill on sight: the whole guild" .. (g.w and (": " .. g.w) or ""), 1, 0.2, 0.2, true)
			GameTooltip:AddLine("Guild added by " .. ns.SenderName(g.b) .. ", " .. ns.Ago(g.a), 0.6, 0.6, 0.6)
		end
		ns.AddStatsLines(GameTooltip, self.key)
		GameTooltip:AddLine("Left-click: target   Right-click: kill list", 0.5, 0.8, 1)
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)
	row:Hide()
	rows[i] = row
end

local function EnsureRows()
	if #rows == NEARBY_ROWS then return true end
	if InCombatLockdown() then return false end
	for i = #rows + 1, NEARBY_ROWS do MakeRow(i) end
	return true
end

local function FillRowText(row, item)
	local n, e = item.n, item.e
	local listed = e or item.g
	local level = (n.level and n.level > 0) and (" |cffaaaaaa" .. n.level .. "|r") or ""
	row.name:SetText(NameColor(n.class, ns.FullName(n.name, n.realm)) .. level)
	local age = math.floor(GetTime() - n.seen)
	local rec = ns.Enemy(item.key)
	local score = (rec and ((rec.w or 0) + (rec.l or 0)) > 0) and ("|cff40ff40" .. rec.w .. "|r-|cffff4040" .. rec.l .. "|r ") or ""
	row.right:SetText(score .. (listed and "|cffff3030KOS|r" or (age < 5 and "now" or (age .. "s"))))
	row.bg:SetShown(listed ~= nil)
end

-- Dungeons and raids have no enemy players to spot (names are hidden
-- there too), so the nearby window gets out of the way. Battlegrounds,
-- arenas and the open world keep it.
local HIDE_IN = { party = true, raid = true, scenario = true }
function ns.InDungeon()
	if not IsInInstance then return false end
	local ok, inside, kind = pcall(IsInInstance)
	return ok and ns.Plain(inside) and HIDE_IN[ns.Plain(kind)] == true or false
end

local function NearbyWanted()
	return ns.Setting("nearby") and not (ns.Setting("hideInDungeons") and ns.InDungeon())
end

local layoutPending = false

-- How wide a name's text is, whatever width its font string is set to.
local function TextWidth(fs)
	if fs.GetUnboundedStringWidth then return fs:GetUnboundedStringWidth() or 0 end
	local set = fs:GetWidth()
	fs:SetWidth(0)
	local w = fs:GetStringWidth() or 0
	fs:SetWidth(set or 0)
	return w
end

-- Out of combat only: the rows are secure buttons.
local function FitNearbyWidth(count)
	local longest = 0
	for i = 1, count do longest = math.max(longest, TextWidth(rows[i].name)) end
	local w = math.max(NEARBY_MIN_W, math.min(NEARBY_MAX_W, math.ceil(longest) + 60))
	if w == NEARBY_W then return end
	NEARBY_W = w
	nearby:SetWidth(w)
	for _, row in ipairs(rows) do
		row:SetSize(w - 8, ROW_H)
		row.name:SetWidth(w - 60)
	end
end

local function LayoutNearby()
	local list = ns.NearbyList()
	if InCombatLockdown() or not EnsureRows() then
		-- Rows keep their players; just refresh their text.
		layoutPending = true
		local byKey, extra = {}, 0
		for _, item in ipairs(list) do byKey[item.key] = item end
		local shownKeys = {}
		for _, row in ipairs(rows) do
			if row.key then
				shownKeys[row.key] = true
				local item = byKey[row.key]
				if item then FillRowText(row, item) else row.right:SetText("gone") end
			end
		end
		for _, item in ipairs(list) do
			if not shownKeys[item.key] then extra = extra + 1 end
		end
		nearby.footer:SetText(extra > 0 and ("+" .. extra .. " more after combat") or "")
		return
	end
	layoutPending = false
	local count = math.min(#list, NEARBY_ROWS)
	for i, row in ipairs(rows) do
		local item = list[i]
		if item and i <= count then
			row.key = item.key
			row.info = { name = item.n.name, realm = item.n.realm, class = item.n.class, guild = item.n.guild, level = item.n.level }
			row:SetAttribute("macrotext", "/targetexact " .. ns.TargetName({ n = item.n.name, r = item.n.realm }))
			FillRowText(row, item)
			row:Show()
		else
			row.key, row.info = nil, nil
			row:SetAttribute("macrotext", nil)
			row:Hide()
		end
	end
	local more = #list - count
	nearby.footer:SetText(more > 0 and ("+" .. more .. " more") or (#list == 0 and "No enemies nearby" or ""))
	nearby:SetHeight(20 + count * ROW_H + 16)
	FitNearbyWidth(count)
	nearby.title:SetText("Horde Scum Nearby" .. (#list > 0 and (" (" .. #list .. ")") or ""))
	local want = NearbyWanted()
	if want and not nearby:IsShown() then nearby:Show() elseif not want and nearby:IsShown() then nearby:Hide() end
end

ns.Listen("TICK", LayoutNearby)
ns.Listen("LIST_CHANGED", function() if nearby:IsShown() then LayoutNearby() end end)
ns.Listen("SETTINGS_CHANGED", function() LayoutNearby() end)
ns.On("PLAYER_REGEN_ENABLED", function() if layoutPending then LayoutNearby() end end)
-- Every way in or out of a dungeon goes through a loading screen.
ns.On("PLAYER_ENTERING_WORLD", function() LayoutNearby() end)

function ns.ToggleNearby()
	if InCombatLockdown() then
		ns.Print("the nearby window can't be shown or hidden in combat.")
		return
	end
	ns.SetSetting("nearby", not ns.Setting("nearby"))
	ns.Print("nearby window " .. (ns.Setting("nearby") and "on." or "off.")
		.. ((ns.Setting("nearby") and not NearbyWanted()) and " It comes back when you leave this dungeon (or turn off \"Hide the nearby window in dungeons and raids\" in /kos options)." or ""))
end

-----------------------------------------------------------------------
-- List window
-----------------------------------------------------------------------

local LIST_ROWS = 10
local LROW_H = 36
local WIN_W, WIN_H = 640, 20 + 34 + LIST_ROWS * LROW_H + 40

local win = CreateFrame("Frame", ns.FRAME_PREFIX .. "Window", UIParent, BACKDROP_TEMPLATE)
win:SetSize(WIN_W, WIN_H)
win:SetFrameStrata("DIALOG")
win:SetClampedToScreen(true)
win:SetMovable(true)
win:EnableMouse(true)
win:RegisterForDrag("LeftButton")
win:SetScript("OnDragStart", win.StartMoving)
win:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() SavePos(self, "window") end)
Backdrop(win, 0.94)
win:Hide()
tinsert(UISpecialFrames, ns.FRAME_PREFIX .. "Window")

win.title = Text(win, "GameFontNormal")
win.title:SetPoint("TOPLEFT", 10, -8)

-- Three pages: the guild's kill list ("kos"), the guild Blacklist
-- ("black"), and everyone you've seen ("seen", with your wins and losses
-- against them).
local mode = "kos"

local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", 2, 2)

local search = CreateFrame("EditBox", ns.FRAME_PREFIX .. "Search", win, "InputBoxTemplate")
search:SetSize(118, 20)
search:SetPoint("TOPLEFT", 16, -30)
search:SetAutoFocus(false)
search.hint = Text(search, "GameFontDisableSmall")
search.hint:SetPoint("LEFT", 2, 0)
search.hint:SetText("Search")

local function Button(label, width, onClick)
	local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(label)
	b:SetScript("OnClick", onClick)
	return b
end

local addTarget = Button("Add target", 90, function()
	local info = ns.TargetInfo()
	if mode == "black" then
		if not info then ns.Print("target a player first.") return end
		ns.AskBlackReason(info)
		return
	end
	if not info then ns.Print("target an enemy player first.") return end
	if ns.GetByName(info.name, info.realm) then ns.AskEditReason(ns.Key(info.name, info.realm)) return end
	ns.AskReason(info)
end)
addTarget:SetPoint("LEFT", search, "RIGHT", 10, 0)
local addName = Button("Add by name", 96, function()
	if mode == "black" then ns.AskBlackName() else ns.AskAddName() end
end)
addName:SetPoint("LEFT", addTarget, "RIGHT", 4, 0)
local addGuild = Button("Add guild", 84, function() ns.AskAddGuild() end)
addGuild:SetPoint("LEFT", addName, "RIGHT", 4, 0)
addGuild:SetScript("OnEnter", function(self)
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:AddLine("Add a whole guild")
	GameTooltip:AddLine("Every member of the guild you come across counts as kill on sight. Target one of them first and their guild is filled in for you.", 1, 1, 1, true)
	GameTooltip:Show()
end)
addGuild:SetScript("OnLeave", function() GameTooltip:Hide() end)
local optionsBtn = Button("Options", 76, function() ns.ToggleOptions() end)
optionsBtn:SetPoint("LEFT", addGuild, "RIGHT", 4, 0)

local RefreshList
local tabSeen = Button("Recently Seen", 110, function() ns.ShowPage("seen") end)
tabSeen:SetPoint("TOPRIGHT", -28, -5)
local tabBlack = Button("Blacklist", 80, function() ns.ShowPage("black") end)
tabBlack:SetPoint("RIGHT", tabSeen, "LEFT", -4, 0)
tabBlack:SetScript("OnEnter", function(self)
	GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
	GameTooltip:AddLine("Guild Blacklist")
	GameTooltip:AddLine("Players on our side to keep out of your groups, shared with the guild. You're warned when one is in your group, invites you or talks in chat.", 1, 1, 1, true)
	GameTooltip:Show()
end)
tabBlack:SetScript("OnLeave", function() GameTooltip:Hide() end)
local tabKos = Button("Kill List", 80, function() ns.ShowPage("kos") end)
tabKos:SetPoint("RIGHT", tabBlack, "LEFT", -4, 0)

local listArea = CreateFrame("Frame", nil, win)
listArea:SetPoint("TOPLEFT", 6, -56)
listArea:SetPoint("BOTTOMRIGHT", -6, 34)

local status = Text(win, "GameFontDisableSmall")
status:SetPoint("BOTTOMLEFT", 10, 12)
status:SetWidth(WIN_W - 120)

local syncBtn = Button("Sync now", 90, function()
	if ns.SyncNow() then
		ns.Print("asked the guild to compare lists. Anything missing on either side is sent over in the next few seconds.")
	else
		ns.Print("you need to be in a guild to sync.")
	end
end)
syncBtn:SetPoint("BOTTOMRIGHT", -8, 8)

local offset = 0
local filtered = {}
local lrows = {}

local function Matches(fields, q)
	if q == "" then return true end
	for _, f in ipairs(fields) do
		if type(f) == "string" and f:lower():find(q, 1, true) then return true end
	end
	return false
end

for i = 1, LIST_ROWS do
	local row = CreateFrame("Button", nil, listArea)
	row:SetHeight(LROW_H)
	row:SetPoint("TOPLEFT", 0, -(i - 1) * LROW_H)
	row:SetPoint("TOPRIGHT", 0, -(i - 1) * LROW_H)
	local stripe = row:CreateTexture(nil, "BACKGROUND")
	stripe:SetAllPoints()
	stripe:SetColorTexture(1, 1, 1, (i % 2 == 0) and 0.03 or 0)
	local hl = row:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.06)
	row.name = Text(row, "GameFontHighlight")
	row.name:SetPoint("TOPLEFT", 6, -4)
	row.name:SetWidth(250)
	row.why = Text(row, "GameFontHighlightSmall")
	row.why:SetPoint("TOPLEFT", 6, -20)
	row.why:SetWidth(250)
	row.why:SetTextColor(1, 0.75, 0.75)
	row.by = Text(row, "GameFontDisableSmall", "RIGHT")
	row.by:SetPoint("TOPRIGHT", -112, -5)
	row.by:SetWidth(140)
	row.seen = Text(row, "GameFontDisableSmall", "RIGHT")
	row.seen:SetPoint("TOPRIGHT", -112, -21)
	row.seen:SetWidth(140)
	row.edit = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
	row.edit:SetSize(50, 20)
	row.edit:SetPoint("RIGHT", -56, 0)
	row.edit:SetText("Edit")
	row.edit:SetScript("OnClick", function()
		if row.guild then ns.AskGuildReason(row.guild) return end
		if not row.key then return end
		if row.black then ns.AskBlackEdit(row.key) return end
		if ns.Get(row.key) then ns.AskEditReason(row.key) return end
		local rec = ns.Enemy(row.key)
		if rec then ns.AskReason({ name = rec.n, realm = rec.r, class = rec.c, guild = rec.g, level = rec.lv }) end
	end)
	row.remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
	row.remove:SetSize(52, 20)
	row.remove:SetPoint("RIGHT", -2, 0)
	row.remove:SetText("Remove")
	row.remove:SetScript("OnClick", function()
		if row.guild then
			ns.AskRemoveGuild(row.guild)
		elseif row.black then
			ns.AskBlackRemove(row.key)
		elseif row.key then
			ns.AskRemove(row.key)
		end
	end)
	row:SetScript("OnEnter", function(self)
		if self.guild then
			local g = ns.GetGuild(self.guild)
			if not g then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:AddLine("|cffffd200<" .. g.n .. ">|r  whole guild")
			GameTooltip:AddLine(g.w or "No reason given", 1, 0.75, 0.75, true)
			GameTooltip:AddLine("Added by " .. ns.SenderName(g.b) .. ", " .. ns.Ago(g.a), 0.6, 0.6, 0.6)
			GameTooltip:AddLine("Every member you come across counts as kill on sight. The game doesn't tell addons who is in a guild, so a member is only recognised once you see them.", 1, 1, 1, true)
			GameTooltip:Show()
			return
		end
		if not self.key then return end
		if self.black then
			local b = ns.GetBlack(self.key)
			if not b then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:AddLine(ns.ColorName(b) .. "  |cffff9900guild Blacklist|r")
			if b.g then GameTooltip:AddLine("<" .. b.g .. ">", 0.7, 0.7, 0.7) end
			GameTooltip:AddLine(b.w or "No reason given", 1, 0.8, 0.5, true)
			GameTooltip:AddLine("Added by " .. ns.SenderName(b.b) .. ", " .. ns.Ago(b.a), 0.6, 0.6, 0.6)
			if b.gs then GameTooltip:AddLine("Last in your group " .. ns.Ago(b.gs), 0.6, 0.6, 0.6) end
			GameTooltip:AddLine("You're warned when they're in your group, invite you or talk in chat.", 1, 1, 1, true)
			GameTooltip:Show()
			return
		end
		local e = ns.Get(self.key)
		if mode == "seen" then
			local rec = ns.Enemy(self.key)
			if not rec then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:AddLine(ns.ColorName({ n = rec.n, r = rec.r, c = rec.c }))
			if rec.g then GameTooltip:AddLine("<" .. rec.g .. ">", 0.7, 0.7, 0.7) end
			if rec.lv or rec.race then GameTooltip:AddLine(((rec.lv and rec.lv > 0 and ("Level " .. rec.lv .. " ")) or "") .. (rec.race or ""), 1, 1, 1) end
			ns.AddStatsLines(GameTooltip, self.key)
			GameTooltip:AddLine("Last seen " .. ns.Ago(rec.last) .. (rec.zone and rec.zone ~= "" and (" in " .. rec.zone) or ""), 0.6, 0.6, 0.6, true)
			if rec.lastWin then GameTooltip:AddLine("Last killed them " .. ns.Ago(rec.lastWin), 0.4, 1, 0.4) end
			if rec.lastLoss then GameTooltip:AddLine("Last killed by them " .. ns.Ago(rec.lastLoss), 1, 0.4, 0.4) end
			if e then GameTooltip:AddLine("On the kill list" .. (e.w and (": " .. e.w) or ""), 1, 0.2, 0.2, true) end
			GameTooltip:Show()
			return
		end
		if not e then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine(ns.ColorName(e))
		if e.g then GameTooltip:AddLine("<" .. e.g .. ">", 0.7, 0.7, 0.7) end
		if e.lv or e.race then GameTooltip:AddLine(((e.lv and ("Level " .. e.lv .. " ")) or "") .. (e.race or ""), 1, 1, 1) end
		GameTooltip:AddLine(e.w or "No reason given", 1, 0.75, 0.75, true)
		GameTooltip:AddLine("Added by " .. ns.SenderName(e.b) .. ", " .. ns.Ago(e.a), 0.6, 0.6, 0.6)
		if e.seen then
			GameTooltip:AddLine("Last seen " .. ns.Ago(e.seen) .. (e.sz and e.sz ~= "" and (" in " .. e.sz) or "") .. (e.sb and (" by " .. ns.SenderName(e.sb)) or ""), 0.6, 0.6, 0.6, true)
		end
		ns.AddStatsLines(GameTooltip, self.key)
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)
	lrows[i] = row
end

listArea:EnableMouseWheel(true)
listArea:SetScript("OnMouseWheel", function(_, delta)
	local maxOffset = math.max(0, #filtered - LIST_ROWS)
	offset = math.max(0, math.min(maxOffset, offset - delta * 3))
	RefreshList()
end)

local emptyText = Text(listArea, "GameFontDisable", "CENTER")
emptyText:SetPoint("CENTER")
emptyText:SetWidth(400)
emptyText:SetWordWrap(true)

-- Members of a listed guild seen so far (from the Recently Seen records).
local function MembersSeen(g)
	local key, n = g.n:lower(), 0
	for _, rec in pairs(ns.Enemies()) do
		if rec.g and rec.g:lower() == key then n = n + 1 end
	end
	return n
end

local function FillGuildRow(row, g)
	row.key, row.guild, row.black = nil, g.n, nil
	row.name:SetText("|cffffd200<" .. g.n .. ">|r  |cffaaaaaawhole guild|r")
	row.why:SetText(g.w or "|cff777777No reason given|r")
	row.why:SetTextColor(1, 0.75, 0.75)
	row.by:SetText("by " .. ns.SenderName(g.b) .. ", " .. ns.Ago(g.a))
	local seen = MembersSeen(g)
	row.seen:SetText(seen > 0 and (seen .. " member" .. (seen == 1 and "" or "s") .. " seen") or "no members seen yet")
	row.edit:SetText("Edit")
	row.edit:Show()
	row.remove:Show()
end

local function FillKosRow(row, e)
	if e.isGuildRow then FillGuildRow(row, e.g) return end
	row.guild, row.black = nil, nil
	row.key = ns.Key(e.n, e.r)
	local level = e.lv and e.lv > 0 and ("  |cffaaaaaa" .. e.lv .. "|r") or ""
	local guild = e.g and ("  |cff888888<" .. e.g .. ">|r") or ""
	row.name:SetText(ns.ColorName(e) .. level .. guild)
	row.why:SetText(e.w or "|cff777777No reason given|r")
	row.why:SetTextColor(1, 0.75, 0.75)
	local rec = ns.Enemy(row.key)
	local score = (rec and ((rec.w or 0) + (rec.l or 0)) > 0) and (ns.Score(rec) .. "  ") or ""
	row.by:SetText(score .. "by " .. ns.SenderName(e.b) .. ", " .. ns.Ago(e.a))
	row.seen:SetText(e.seen and ("seen " .. ns.Ago(e.seen)) or "not seen yet")
	row.edit:SetText("Edit")
	row.edit:Show()
	row.remove:Show()
end

local function FillSeenRow(row, item)
	local rec = item.rec
	row.key, row.guild, row.black = item.key, nil, nil
	local level = rec.lv and rec.lv > 0 and ("  |cffaaaaaa" .. rec.lv .. "|r") or ""
	local guild = rec.g and ("  |cff888888<" .. rec.g .. ">|r") or ""
	row.name:SetText(ns.ColorName({ n = rec.n, r = rec.r, c = rec.c }) .. level .. guild)
	local times = rec.times or 1
	row.why:SetText((rec.zone and rec.zone ~= "" and rec.zone or "Somewhere") .. "  |cff888888(seen " .. times .. " time" .. (times == 1 and "" or "s") .. ")|r")
	row.why:SetTextColor(0.85, 0.85, 0.85)
	row.by:SetText(ns.Score(rec))
	row.seen:SetText("seen " .. ns.Ago(rec.last))
	local listed = ns.Get(item.key) ~= nil
	row.edit:SetText(listed and "Edit" or "KoS")
	row.edit:Show()
	row.remove:SetShown(listed)
end

local function FillBlackRow(row, e)
	row.key, row.guild, row.black = ns.Key(e.n, e.r), nil, true
	local guild = e.g and ("  |cff888888<" .. e.g .. ">|r") or ""
	row.name:SetText(ns.ColorName(e) .. guild)
	row.why:SetText(e.w or "|cff777777No reason given|r")
	row.why:SetTextColor(1, 0.8, 0.5)
	row.by:SetText("by " .. ns.SenderName(e.b) .. ", " .. ns.Ago(e.a))
	row.seen:SetText(e.gs and ("in your group " .. ns.Ago(e.gs)) or "")
	row.edit:SetText("Edit")
	row.edit:Show()
	row.remove:Show()
end

-- A small, dim version number after the title, e.g. "v1.3.0".
local function VersionTag()
	local v = ns.VERSION
	if type(v) ~= "string" or v == "" or v == "?" then return "" end
	return "  |cff666666v" .. v .. "|r"
end

RefreshList = function()
	if not win:IsShown() or not ns.db then return end
	local q = (search:GetText() or ""):lower()
	search.hint:SetShown(q == "" and not search:HasFocus())
	filtered = {}
	if mode == "seen" then
		for _, item in ipairs(ns.EnemyList()) do
			local r = item.rec
			if Matches({ ns.DisplayName(r), r.g, r.c, r.race, r.zone }, q) then filtered[#filtered + 1] = item end
		end
	elseif mode == "black" then
		for _, e in ipairs(ns.BlackList()) do
			if Matches({ ns.DisplayName(e), e.g, e.w, e.b, e.c }, q) then filtered[#filtered + 1] = e end
		end
	else
		for _, g in ipairs(ns.GuildList()) do
			if Matches({ g.n, g.w, g.b }, q) then filtered[#filtered + 1] = { isGuildRow = true, g = g } end
		end
		for _, e in ipairs(ns.List()) do
			if Matches({ ns.DisplayName(e), e.g, e.w, e.b, e.c }, q) then filtered[#filtered + 1] = e end
		end
	end
	offset = math.max(0, math.min(offset, math.max(0, #filtered - LIST_ROWS)))
	for i, row in ipairs(lrows) do
		local item = filtered[offset + i]
		if item then
			if mode == "seen" then
				FillSeenRow(row, item)
			elseif mode == "black" then
				FillBlackRow(row, item)
			else
				FillKosRow(row, item)
			end
			row:Show()
		else
			row.key, row.guild, row.black = nil, nil, nil
			row:Hide()
		end
	end
	tabKos:SetEnabled(mode ~= "kos")
	tabSeen:SetEnabled(mode ~= "seen")
	tabBlack:SetEnabled(mode ~= "black")
	addGuild:SetShown(mode ~= "black")
	local total
	if mode == "black" then
		total = ns.BlackCount()
		win.title:SetText("|cffff9900Guild Blacklist|r  |cffaaaaaa" .. total .. " player" .. (total == 1 and "" or "s") .. "|r" .. VersionTag())
	elseif mode == "seen" then
		local w, l, n = ns.Totals()
		total = n
		win.title:SetText("|cffe03c3cRecently Seen|r  |cffaaaaaa" .. n .. " enemies|r  " .. ns.Score({ w = w, l = l }) .. VersionTag())
	else
		local guilds = ns.GuildCount()
		total = ns.Count() + guilds
		win.title:SetText("|cffe03c3cBH&G Kill List|r  |cffaaaaaa" .. ns.Count() .. " player" .. (ns.Count() == 1 and "" or "s")
			.. (guilds > 0 and (", " .. guilds .. " guild" .. (guilds == 1 and "" or "s")) or "") .. "|r" .. VersionTag())
	end
	if total == 0 then
		emptyText:SetText(mode == "seen" and "No enemy players seen yet. Everyone you come across is kept here, with your wins and losses against them."
			or mode == "black" and "Nobody on the guild Blacklist yet.\nIt's for players on our side to keep out of groups. Right-click a player or their name in chat, or target them and click Add target. When someone leaves your dungeon group you're asked too."
			or "Nobody on the list yet.\nTarget an enemy and click Add target, or right-click a player's name.\nAdd guild puts a whole guild on the list.")
	elseif #filtered == 0 then
		emptyText:SetText("No one matches \"" .. q .. "\".")
	else
		emptyText:SetText("")
	end
	local first, last = math.min(#filtered, offset + 1), math.min(#filtered, offset + LIST_ROWS)
	local range = (#filtered > LIST_ROWS) and (first .. "-" .. last .. " of " .. #filtered .. ", scroll for more.  ") or ""
	if mode == "seen" then
		status:SetText(range .. "Kept on this PC. Wins and losses are worked out from what the game shows addons.")
		return
	end
	if mode == "black" then
		status:SetText(range .. (IsInGuild() and "Shared with the guild. You're warned when one of them is in your group, invites you or talks in chat." or "Not in a guild: nothing is shared"))
		return
	end
	local peers = 0
	for _, t in pairs(ns.sync.peers) do if GetTime() - t < 3600 then peers = peers + 1 end end
	status:SetText(range .. (IsInGuild() and ("Shared with the guild" .. (peers > 0 and (" (" .. peers .. " heard from)") or "")) or "Not in a guild: nothing is shared"))
end

function ns.ShowPage(page)
	mode = page
	offset = 0
	if ns.CloseOptions then ns.CloseOptions() end
	if not win:IsShown() then win:Show() else RefreshList() end
end

search:SetScript("OnTextChanged", function() offset = 0 RefreshList() end)
search:SetScript("OnEditFocusGained", function(self) self.hint:Hide() end)
search:SetScript("OnEditFocusLost", function() RefreshList() end)
search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
search:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
win:SetScript("OnShow", function() RefreshList() end)

ns.Listen("LIST_CHANGED", function() RefreshList() end)
ns.Listen("SEEN", function() RefreshList() end)
ns.Listen("STATS_CHANGED", function() RefreshList() end)
local lastSeenRefresh = 0
ns.Listen("TICK", function()
	-- The seen page changes as enemies come and go; keep it fresh.
	if mode == "seen" and GetTime() - lastSeenRefresh > 2 then
		lastSeenRefresh = GetTime()
		RefreshList()
	end
end)

-----------------------------------------------------------------------
-- Options (inside the list window)
-----------------------------------------------------------------------

local opts = CreateFrame("Frame", nil, win)
opts:SetPoint("TOPLEFT", listArea, "TOPLEFT")
opts:SetPoint("BOTTOMRIGHT", listArea, "BOTTOMRIGHT")
opts:Hide()

local OPTIONS = {
	{ "banner", "Show a big warning when a listed player shows up" },
	{ "sound", "Play the warning sounds (kill list, adding and removing)" },
	{ "nearbySound", "Play a sound for every new enemy player nearby" },
	{ "chat", "Write the warning in chat" },
	{ "shareSightings", "Tell the guild when I spot a listed player" },
	{ "guildSightings", "Show the guild's sightings in my chat" },
	{ "nearby", "Show the nearby enemies window" },
	{ "hideInDungeons", "Hide the nearby window in dungeons and raids" },
	{ "nearbyAll", "List every enemy player nearby, not only listed ones" },
	{ "farPlates", "Show nameplates as far away as the game allows (spots enemies sooner)" },
	{ "blackWarn", "Warn me when someone on the guild Blacklist is in my group or invites me" },
	{ "blackChat", "Point out guild Blacklist players who whisper me or talk in chat channels" },
	{ "leavePrompt", "Offer to blacklist someone who leaves my dungeon group" },
}
local OPTION_H = 22

local checks = {}
for i, o in ipairs(OPTIONS) do
	local cb = CreateFrame("CheckButton", nil, opts)
	cb:SetSize(24, 24)
	cb:SetPoint("TOPLEFT", 14, -8 - (i - 1) * OPTION_H)
	cb:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
	cb:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
	cb:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
	cb:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
	cb.label = Text(opts, "GameFontHighlight")
	cb.label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
	cb.label:SetText(o[2])
	cb:SetScript("OnClick", function(self)
		if o[1] == "nearby" and InCombatLockdown() then
			self:SetChecked(ns.Setting("nearby"))
			ns.Print("the nearby window can't be shown or hidden in combat.")
			return
		end
		ns.SetSetting(o[1], self:GetChecked() and true or false)
	end)
	cb.key = o[1]
	checks[#checks + 1] = cb
end

local testBtn = CreateFrame("Button", nil, opts, "UIPanelButtonTemplate")
testBtn:SetSize(120, 22)
testBtn:SetPoint("TOPLEFT", 16, -8 - #OPTIONS * OPTION_H - 8)
testBtn:SetText("Test warning")
testBtn:SetScript("OnClick", function() ns.TestAlert() end)

local moveBtn = CreateFrame("Button", nil, opts, "UIPanelButtonTemplate")
moveBtn:SetSize(120, 22)
moveBtn:SetPoint("LEFT", testBtn, "RIGHT", 6, 0)
moveBtn:SetText("Move warning")
moveBtn:SetScript("OnClick", function() ns.ToggleBannerMove() end)

local platesBtn = CreateFrame("Button", nil, opts, "UIPanelButtonTemplate")
platesBtn:SetSize(170, 22)
platesBtn:SetPoint("LEFT", moveBtn, "RIGHT", 6, 0)
platesBtn:SetText("Turn on enemy nameplates")
platesBtn:SetScript("OnClick", function() ns.TurnOnEnemyPlates() end)
platesBtn:SetScript("OnEnter", function(self)
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:AddLine("Enemy nameplates")
	GameTooltip:AddLine("With enemy nameplates on, enemies are spotted the moment they come into range. With them off, only when you target or mouse over them.", 1, 1, 1, true)
	GameTooltip:Show()
end)
platesBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

local optsNote = Text(opts, "GameFontDisableSmall")
optsNote:SetPoint("TOPLEFT", testBtn, "BOTTOMLEFT", 0, -10)
optsNote:SetWidth(WIN_W - 60)
optsNote:SetWordWrap(true)
optsNote:SetText("Drag the nearby window by its edge to move it. The kill list and the Blacklist are shared with every guild member who has the addon; anyone offline catches up when they log in.")

function ns.ToggleOptions()
	local show = not opts:IsShown()
	opts:SetShown(show)
	listArea:SetShown(not show)
	optionsBtn:SetText(show and "List" or "Options")
	for _, cb in ipairs(checks) do cb:SetChecked(ns.Setting(cb.key)) end
	platesBtn:SetEnabled(ns.EnemyPlatesOn() ~= true)
	if not win:IsShown() then win:Show() end
end

function ns.CloseOptions()
	if opts:IsShown() then ns.ToggleOptions() end
end

function ns.ToggleWindow(showOptions)
	if win:IsShown() and not showOptions then
		win:Hide()
		return
	end
	win:Show()
	if showOptions and not opts:IsShown() then ns.ToggleOptions() end
end

function ns.TestAlert()
	ns.Alert({ n = "Testplayer", r = ns.MyRealm(), c = "ROGUE", w = "This is what a warning looks like", b = ns.MyFullName(), g = "Some Horde Guild", lv = 60 }, { level = 60 }, true)
end

-----------------------------------------------------------------------
-- Positions
-----------------------------------------------------------------------

ns.Listen("DB_READY", function()
	RestorePos(banner, "banner", "TOP", UIParent, "TOP", 0, -140)
	RestorePos(nearby, "nearby", "TOPLEFT", UIParent, "LEFT", 20, 230)
	RestorePos(win, "window", "CENTER", UIParent, "CENTER", 0, 40)
	if not InCombatLockdown() then LayoutNearby() end
end)
