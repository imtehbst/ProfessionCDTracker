-- ProfessionCDTracker: remembers when each character's profession cooldowns end (account-wide)
-- and lists them on a minimap button's tooltip and in a window. /profcd (or /mooncd) opens it.
-- Tracks Mooncloth, the Salt Shaker, Dedicated Study (Legacy talent) and every transmute.
-- Guild sync: everyone with the addon passes on every cooldown they know (newest wins),
-- so guildies, and your other account's characters, show up even after they log off.
local MOONCLOTH = 18560
local SALT_SHAKER = 15846      -- item; its cooldown is an item cooldown
local DEFAULT_CD = { Mooncloth = 4 * 86400, ["Dedicated Study"] = 23 * 3600 }
local NO_CD = { ["Transmute: Elemental Fire"] = true }
-- Every transmute with a cooldown, by spell ID. 1.31 and older only learned a transmute's ID
-- from seeing the cast, so one cast while the addon missed it (secret spellID, reload, addon
-- off) never showed. Check() now reads these directly too.
local TRANSMUTES = {
  [17187] = "Transmute: Arcanite",
  [1317279] = "Transmute: Legionite", -- Forever only; shares Arcanite's 47h cooldown
  [11479] = "Transmute: Iron to Gold",
  [11480] = "Transmute: Mithril to Truesilver",
  [17559] = "Transmute: Air to Fire",
  [17560] = "Transmute: Fire to Earth",
  [17561] = "Transmute: Earth to Water",
  [17562] = "Transmute: Water to Air",
  [17563] = "Transmute: Undeath to Water",
  [17564] = "Transmute: Water to Undeath",
  [17565] = "Transmute: Life to Earth",
  [17566] = "Transmute: Earth to Life",
}
-- Talents' spell IDs, so a dropped talent is noticed even when this account's saved ID is gone
-- (a "Clear a cooldown" on any character forgets it account-wide).
local TALENTS = { ["Dedicated Study"] = 1225469 }
local PREFIX = "ProfCD"
local MAX_AGE = 30 * 86400     -- entries READY for longer than this are dropped
local MAX_LEFT = 7 * 86400     -- no tracked cooldown is longer (Mooncloth 4d); more = bad data, ignored
local WRAP = 2 ^ 32 / 1000     -- WoW's ms timer wraps every ~49.7 days
-- Forever characters have a first name and a surname (UnitName returns both, as RXP and
-- Questie use), and two players can share a first name, so characters are keyed
-- "First-Surname" ("Sy-Second"). A character with no surname is just "Sy".
-- upper/lower only know A-Z; accented Latin letters (UTF-8: byte 195, then capitals 32 below small ones) need a hand
local function Shift(s, letters, by)
  return (s:gsub("\195" .. letters, function(c) return "\195" .. string.char(c:byte(2) + by) end))
end
local function Cap(s)
  s = s:sub(1, 1):upper() .. Shift(s:sub(2):lower(), "[\128-\150\152-\158]", 32)
  return Shift(s:sub(1, 2), "[\160-\182\184-\190]", -32) .. s:sub(3)
end
-- What the user typed ("sy second", "Sy-Second", "Sy") as a key
local function Key(text)
  local first, last = text:match("^%s*([^%s%-]+)[%s%-]*([^%s%-]*)")
  if not first then return nil end
  return last ~= "" and Cap(first) .. "-" .. Cap(last) or Cap(first)
end
local function First(char) return char:match("^[^-]+") end
local function Display(char) return (char:gsub("%-", " ")) end
local me -- this character's name (set at login)
local db -- ProfessionCDTrackerDB
local queue, queued = {}, {}   -- entries waiting to be sent to the guild
local heard, heardN = {}, 0    -- "char;name" -> number of the message it last came in (see QueueAll)
local told = {}                -- "char;name" of ours a guildie still had: X already repeated this session

-- The window: a normal WoW panel with a title and an X, hidden until opened (minimap button
-- or /profcd). Esc closes it. Falls back to a plain dark panel if the template is missing.
local ok, f = pcall(CreateFrame, "Frame", "ProfessionCDTrackerFrame", UIParent, "BasicFrameTemplateWithInset")
local plain = not ok
if plain then
  f = CreateFrame("Frame", "ProfessionCDTrackerFrame", UIParent, "BackdropTemplate")
  f:SetBackdrop({ bgFile = "Interface/DialogFrame/UI-DialogBox-Background",
    edgeFile = "Interface/DialogFrame/UI-DialogBox-Border", edgeSize = 24,
    insets = { left = 6, right = 6, top = 6, bottom = 6 } })
end
f:SetSize(220, 80)
f:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
f:SetFrameStrata("DIALOG")
f:SetMovable(true); f:EnableMouse(true); f:SetClampedToScreen(true)
f:RegisterForDrag("LeftButton")
f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing(); s:SetUserPlaced(true) end)
f:Hide()
table.insert(UISpecialFrames, "ProfessionCDTrackerFrame")
local title = f.TitleText or f.title
local function SetTitle(s) if type(title) == "table" then title:SetText(s) end end
SetTitle("Profession cooldowns")
local TOP = plain and 12 or 32 -- room for the template's title bar
-- The list sits in a scroll frame, so a long guild list scrolls instead of running off the
-- screen. The scroll bar only shows when the list is taller than the room it gets.
local okScroll, scroll = pcall(CreateFrame, "ScrollFrame", "ProfessionCDTrackerScroll", f, "UIPanelScrollFrameTemplate")
if not okScroll then scroll = CreateFrame("ScrollFrame", "ProfessionCDTrackerScroll", f) end
scroll:SetPoint("TOPLEFT", 14, -TOP)
scroll:EnableMouseWheel(true)
scroll:SetScript("OnMouseWheel", function(s, delta)
  local range = s:GetVerticalScrollRange() or 0
  s:SetVerticalScroll(math.max(0, math.min(range, (s:GetVerticalScroll() or 0) - delta * 40)))
end)
local scrollChild = CreateFrame("Frame", nil, scroll)
scrollChild:SetSize(1, 1)
scroll:SetScrollChild(scrollChild)
local scrollBar = scroll.ScrollBar or _G.ProfessionCDTrackerScrollScrollBar
local text = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
text:SetPoint("TOPLEFT"); text:SetJustifyH("LEFT")

-- Seconds left from a (start, duration) pair, or nil when there is no real cooldown
local function Left(start, duration)
  -- pcall: Forever can hand back secret values, which error when compared
  local ok, left = pcall(function()
    if type(start) == "number" and type(duration) == "number" and start > 0 and duration > 2 then
      -- a cooldown started before the PC rebooted comes back one timer wrap in the future
      if start > GetTime() then start = start - WRAP end
      return start + duration - GetTime()
    end
  end)
  if ok then return left end
end

local function SpellLeft(id)
  if C_Spell and C_Spell.GetSpellCooldown then
    local ok, info = pcall(C_Spell.GetSpellCooldown, id)
    if ok and type(info) == "table" then return Left(info.startTime, info.duration) end
  elseif GetSpellCooldown then
    local ok, s, d = pcall(GetSpellCooldown, id)
    if ok then return Left(s, d) end
  end
end

local function ItemLeft(id)
  local fn = (C_Container and C_Container.GetItemCooldown) or (C_Item and C_Item.GetItemCooldown) or GetItemCooldown
  if not fn then return end
  local ok, s, d = pcall(fn, id)
  if ok then return Left(s, d) end
end

local function SpellName(id)
  if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
  return (GetSpellInfo(id))
end

-- Window label for a tracked spell name ("Transmute: Arcanite" -> "Arcanite")
local function Label(name) return (name:gsub("^Transmute: ", "")) end

local function Fmt(sec)
  if sec <= 0 then return "|cff40ff40READY|r" end
  local d, h, m = math.floor(sec / 86400), math.floor(sec % 86400 / 3600), math.floor(sec % 3600 / 60)
  if d > 0 then return string.format("%dd %dh", d, h) end
  if h > 0 then return string.format("%dh %dm", h, m) end
  return string.format("%dm", math.max(m, 1))
end

local function Sorted(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys)
  return keys
end

-- "My characters" = this account's plus the ones added with /profcd add (e.g. alts on
-- another account; their cooldowns arrive by guild sync)
-- (a link by first name only, "Sy", covers every Sy)
local function IsMine(char) return db.mine[char] or db.linked[char] or db.linked[First(char)] end

-- The list as text lines; used by the window, the tooltip and (onlyMine) the always-on box
local function Lines(onlyMine)
  local now = time()
  local lines = {}
  local function Section(title, mine)
    local names = {}
    for char in pairs(db.chars) do names[char] = true end
    if mine then -- linked characters with no cooldowns yet still show, as "waiting"
      for link in pairs(db.linked) do
        local seen = false
        for char, cds in pairs(db.chars) do
          if next(cds) and (char == link or First(char) == link) then seen = true end
        end
        if not seen then names[link] = true end
      end
    end
    local first = true
    for _, char in ipairs(Sorted(names)) do
      local cds = db.chars[char] or {}
      if (IsMine(char) and true or false) == mine and (next(cds) or db.linked[char]) then
        if first then lines[#lines + 1] = "|cff999999" .. title .. "|r"; first = false end
        lines[#lines + 1] = "|cffffd100" .. Display(char) .. "|r"
        for _, name in ipairs(Sorted(cds)) do
          lines[#lines + 1] = "   " .. Label(name) .. ":  " .. Fmt(cds[name] - now)
        end
        if not next(cds) then lines[#lines + 1] = "   |cff999999waiting for guild sync|r" end
      end
    end
  end
  Section("My characters", true)
  if not onlyMine then Section("Guild", false) end
  if #lines == 0 then lines[1] = "|cff999999No cooldown seen yet|r" end
  return lines
end

local function Show(str)
  text:SetText(str)
  local w, h = text:GetStringWidth() or 0, text:GetStringHeight() or 0
  local room = math.max(200, (UIParent:GetHeight() or 768) * 0.7 - TOP - 14)
  local scrolls = h > room
  scrollChild:SetSize(math.max(1, w), math.max(1, h))
  scroll:SetSize(math.max(1, w), math.min(h, room))
  if type(scrollBar) == "table" then scrollBar:SetShown(scrolls) end
  if not scrolls then scroll:SetVerticalScroll(0) end
  f:SetSize(math.max(220, w + 28 + (scrolls and 24 or 0)), math.min(h, room) + TOP + 14)
end

-- Optional always-on box (the original look): only My characters, so guildies don't crowd the screen.
-- Draggable, remembered across logins.
-- Right-click the minimap button or /profcd pin turns it on/off.
-- Just text, no background or border (user asked); the text's shadow keeps it readable.
local box = CreateFrame("Frame", "ProfessionCDTrackerBox", UIParent)
box:SetSize(200, 40)
box:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
box:SetMovable(true); box:EnableMouse(true); box:SetClampedToScreen(true)
box:RegisterForDrag("LeftButton")
box:SetScript("OnDragStart", box.StartMoving)
box:SetScript("OnDragStop", function(s) s:StopMovingOrSizing(); s:SetUserPlaced(true) end)
box:Hide()
local boxText = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
boxText:SetPoint("TOPLEFT", 8, -8); boxText:SetJustifyH("LEFT")

-- A Lua error shows in the window instead of a blank one (WoW hides errors by default)
local function Text(onlyMine)
  local ok, lines = pcall(Lines, onlyMine)
  return ok and table.concat(lines, "\n") or ("|cffff4040ProfCD error:|r\n" .. tostring(lines))
end

-- Guildies only show in the window opened by /profcd guild; everywhere else is My characters
local guildView = false
-- Only what's on screen is redrawn; a closed window or box costs nothing.
local function Refresh()
  if f:IsShown() then Show(Text(not guildView)) end
  if box:IsShown() then
    boxText:SetText("|cffd0a0ffProfession cooldowns|r\n" .. Text(true))
    box:SetSize(math.max(140, boxText:GetStringWidth() + 16), boxText:GetStringHeight() + 16)
  end
end

-- Open/close the window; guild = true shows everyone, false only My characters.
-- Asking for the other view while it's open switches instead of closing.
local function Toggle(guild)
  if f:IsShown() and guildView == guild then f:Hide() return end
  guildView = guild
  SetTitle(guild and "Guild cooldowns" or "Profession cooldowns")
  f:Show()
  Refresh()
end

local function SetPinned(on)
  db.pinned = on or nil
  box:SetShown(on)
  if on then Refresh() end
end

-- Minimap button: hover for the list, click for the command menu, drag to move it round the edge
local ToggleMenu -- the command menu, built after the slash commands
local btn = CreateFrame("Button", "ProfessionCDTrackerMinimapButton", Minimap)
btn:SetSize(31, 31)
btn:SetFrameStrata("MEDIUM"); btn:SetFrameLevel(8)
btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
btn:RegisterForDrag("LeftButton")
btn:SetHighlightTexture("Interface/Minimap/UI-Minimap-ZoomButton-Highlight")
local bg = btn:CreateTexture(nil, "BACKGROUND")
-- the ring texture sits in the top-left of its canvas, so bg/icon use the usual
-- minimap-button offsets (as LibDBIcon does) instead of CENTER
-- ring centre, measured from two in-game screenshots (matches LibDBIcon's background spot)
local RX, RY = 17, -17 -- user: 2 px lower looks centred
bg:SetTexture("Interface/Minimap/UI-Minimap-Background"); bg:SetSize(24, 24); bg:SetPoint("CENTER", btn, "TOPLEFT", RX, RY)
local icon = btn:CreateTexture(nil, "ARTWORK")
-- shark.tga is centred between the eyes, so the face sits in the middle of the ring;
-- the round mask tucks the fin/hood edges under the ring
icon:SetSize(24, 24); icon:SetPoint("CENTER", btn, "TOPLEFT", RX, RY)
if icon.SetMask then pcall(icon.SetMask, icon, "Interface/CharacterFrame/TempPortraitAlphaMask") end
icon:SetTexture("Interface/AddOns/ProfessionCDTracker/shark") -- the Grumpy Shark (shark.tga, 64x64)
local border = btn:CreateTexture(nil, "OVERLAY")
border:SetTexture("Interface/Minimap/MiniMap-TrackingBorder"); border:SetSize(53, 53); border:SetPoint("TOPLEFT")

local function PlaceButton()
  local a, r = math.rad(db.angle or 200), (Minimap:GetWidth() or 140) / 2 + 5
  btn:ClearAllPoints()
  btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

btn:SetScript("OnDragStart", function(s)
  s:SetScript("OnUpdate", function()
    local mx, my = Minimap:GetCenter()
    local scale = Minimap:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    db.angle = math.deg((math.atan2 or math.atan)(cy / scale - my, cx / scale - mx))
    PlaceButton()
  end)
end)
btn:SetScript("OnDragStop", function(s) s:SetScript("OnUpdate", nil) end)
btn:SetScript("OnClick", function(_, button)
  if button == "RightButton" then SetPinned(not db.pinned)
  else ToggleMenu() end
end)
btn:SetScript("OnEnter", function(s)
  GameTooltip:SetOwner(s, "ANCHOR_LEFT")
  GameTooltip:AddLine("|cffd0a0ffProfession cooldowns|r")
  local ok, lines = pcall(Lines, true)
  for _, line in ipairs(ok and lines or { tostring(lines) }) do GameTooltip:AddLine(line, 1, 1, 1) end
  GameTooltip:AddLine("|cff999999Click: menu   Right-click: always-on box on/off   Drag: move|r")
  GameTooltip:AddLine("|cff999999/profcd guild: everyone in the guild   /profcd options: options + commands|r")
  GameTooltip:Show()
end)
btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Ready popup (like ThornsNag): big icon mid-screen + raid warning sound when one of My
-- characters' cooldowns comes up. Once per cooldown (db.alerted remembers it across logins).
-- Click to close, shift-drag to move.
local pop = CreateFrame("Button", "ProfessionCDTrackerPopup", UIParent)
pop:SetSize(64, 64)
pop:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
pop:SetFrameStrata("HIGH")
pop:SetMovable(true); pop:SetClampedToScreen(true)
pop:RegisterForDrag("LeftButton")
pop:Hide()
local popIcon = pop:CreateTexture(nil, "ARTWORK")
popIcon:SetAllPoints()
pop:SetHighlightTexture("Interface/Buttons/ButtonHilight-Square", "ADD")
local popText = pop:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
popText:SetPoint("TOP", pop, "BOTTOM", 0, -4)
pop:SetScript("OnDragStart", function(s) if IsShiftKeyDown() then s:StartMoving() end end)
pop:SetScript("OnDragStop", function(s)
  s:StopMovingOrSizing()
  local p, _, rp, x, y = s:GetPoint()
  db.popPoint = { p, rp, x, y }
end)
pop:SetScript("OnClick", function(s) s:Hide() end)

local function PlacePopup()
  local pt = db.popPoint
  pop:ClearAllPoints()
  if pt then pop:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4])
  else pop:SetPoint("CENTER", UIParent, "CENTER", 0, 180) end
end

local function Icon(name)
  local ok, tex = pcall(function()
    if name == "Salt Shaker" then return (C_Item and C_Item.GetItemIconByID or GetItemIcon)(SALT_SHAKER) end
    local id = db.ids[name] or (name == "Mooncloth" and MOONCLOTH)
    if id then return C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(id) or GetSpellTexture(id) end
  end)
  return ok and tex or "Interface/AddOns/ProfessionCDTracker/shark"
end

-- lines = { "Sy Second: Mooncloth", ... }; icon = the first one's
local function Popup(lines, icon)
  popIcon:SetTexture(icon)
  popText:SetText(table.concat(lines, "\n") .. "\n|cff40ff40ready!|r  |cff999999(click to close)|r")
  pop:Show()
  PlaySound((SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959)
end

local popAfterCombat -- a cooldown came up (or may have) mid-fight: the popup waits until it ends
local function CheckReady()
  if not db or db.noPopup then return end
  if InCombatLockdown() then popAfterCombat = true return end
  local now, lines, icon = time(), {}, nil
  for _, char in ipairs(Sorted(db.chars)) do
    if IsMine(char) then
      for _, name in ipairs(Sorted(db.chars[char])) do
        local ready, key = db.chars[char][name], char .. ";" .. name
        -- 120 s slack: guild sync can nudge the same ready time by up to a minute
        if ready <= now and not (db.alerted[key] and ready <= db.alerted[key] + 120) then
          db.alerted[key] = ready
          lines[#lines + 1] = Display(char) .. ": " .. Label(name)
          icon = icon or Icon(name)
        end
      end
    end
  end
  if #lines > 0 then Popup(lines, icon) end
end

-- true / false when the game can say, nil when it can't (then nothing gets cleared)
local function KnowsSpell(id)
  local answered
  local fns = { IsPlayerSpell, IsSpellKnown, C_SpellBook and C_SpellBook.IsSpellKnown }
  for i = 1, 3 do -- not ipairs: it stops at the first one this client doesn't have
    local ok, v = pcall(fns[i], id)
    if ok and v then return true end
    if ok and v ~= nil then answered = false end
  end
  return answered
end

-- A talent (Dedicated Study) this character no longer has.
-- shortcut: recipes (Mooncloth, Transmute*) and the Salt Shaker item are never "dropped", because the
-- spell APIs may not see tradeskill recipes and a banked shaker looks missing; dropping a
-- profession still needs "Clear a cooldown".
local function Dropped(name, id)
  return id and name ~= "Mooncloth" and name ~= "Salt Shaker" and not name:find("^Transmute")
    and KnowsSpell(id) == false
end

-- Guild sync ------------------------------------------------------------------------
local Pump, pumper -- the send timer runs only while something is waiting to go out
local function Queue(char, name)
  local key = char .. ";" .. name
  if not queued[key] then queued[key] = true; queue[#queue + 1] = key end
  if not pumper then pumper = C_Timer.NewTicker(1.1, function() Pump() end) end
end

-- which: "mine" = this account's characters, "others" = everyone else's, nil = all.
-- since: with "others", skip what someone else has sent since message number `since`
-- (a hello), as the guild, the new player included, has just heard it.
local function QueueAll(which, since)
  for char, cds in pairs(db.chars) do
    local mine = db.mine[char] and true or false
    if which == nil or mine == (which == "mine") then
      for name in pairs(cds) do
        local key = char .. ";" .. name
        if mine or not (since and heard[key] and heard[key] > since) then Queue(char, name) end
      end
    end
  end
end

-- callers check Debugging() first, so the message string is only built while debug is on
local function Debugging() return db and db.debug end
local function Debug(s) print("|cffd0a0ffProfCD debug:|r " .. s) end

-- Newer clients return a result code (0 = sent) instead of raising an error, so check both
local function Send(text)
  local fn = C_ChatInfo and C_ChatInfo.SendAddonMessage or SendAddonMessage
  local ok, result = pcall(fn, PREFIX, text, "GUILD")
  local sent = ok and (result == nil or result == true or result == 0)
  if Debugging() then Debug("send " .. text .. " -> " .. (sent and "ok" or ("FAILED " .. tostring(result)))) end
  return sent
end

-- Why the queue isn't going out right now, or nil if it can
local function Blocked()
  if not IsInGuild() then return "not in a guild" end
  if InCombatLockdown() then return "in combat" end
  -- no instance check: seen in game, guild addon messages work inside instances, and a send the
  -- game refuses (result code) goes back in the queue
end

-- Ask the guild what it knows. In combat it waits for the end of the fight; one the game
-- refuses (rate limit) is tried again, or this login would never hear about offline guildies.
-- helloOwed: refused and not said since. Another hello may get out before the retry comes up
-- (after a fight, /profcd add or sync); saying it twice would make the whole guild answer twice.
local helloAfterCombat, helloOwed, helloTimer
local function Hello()
  helloOwed, helloAfterCombat = nil, nil
  if Blocked() then
    if InCombatLockdown() then helloAfterCombat = true end
  elseif not Send("H") then
    helloOwed = true
    if helloTimer then return end
    helloTimer = true
    C_Timer.After(30, function() helloTimer = nil; if helloOwed then Hello() end end)
  end
end

-- One message a second keeps us under the game's addon-message rate limit.
-- Forever may block addon messages in combat, so wait until it ends.
Pump = function()
  if #queue == 0 then
    if pumper then pumper:Cancel(); pumper = nil end
    return
  end
  if Blocked() then return end
  local key = table.remove(queue, 1)
  queued[key] = nil
  local char, name = key:match("^(.-);(.+)$")
  local ready = db.chars[char] and db.chars[char][name]
  local msg = ready and "D;" .. key .. ";" .. (ready - time()) or db.mine[char] and db.gone[key] and "X;" .. key
  if msg and not Send(msg) then Queue(char, name) end -- refused: retry later
end

local function Unqueue(key)
  if not queued[key] then return end
  queued[key] = nil
  for i, k in ipairs(queue) do if k == key then table.remove(queue, i) break end end
end

-- Sent by one of this account's characters (after tools/merge_accounts.py: any of your accounts')?
-- The game fills in the sender, so a guildie can't pretend. Some clients add "-Realm" to it.
local function Bare(sender)
  if type(sender) ~= "string" then return nil end
  local realm = GetNormalizedRealmName and GetNormalizedRealmName()
  local tail = "-" .. (realm or "")
  if #tail > 1 and sender:sub(-#tail) == tail then sender = sender:sub(1, -#tail - 1) end
  return sender
end
local function FromMine(sender) return db.mine[Bare(sender) or ""] == true end

local function Receive(text, sender)
  if Debugging() then Debug("got " .. text .. " from " .. tostring(sender)) end
  if Bare(sender) == me then -- the guild channel plays our own messages back to us: only note what has been said
    local key = text:match("^D;([^;]+;[^;]+);%-?%d+$")
    if key then heardN = heardN + 1; heard[key] = heardN end
    return
  end
  -- longer than any real name + cooldown: passed on it could go over the 255 the game takes, and be retried forever
  if #text > 200 then return end
  -- names and cooldowns never hold "|": a message that does would put colour codes or links in our list
  if text:find("|", 1, true) then return end
  if text == "H" then
    -- answer a hello after a random pause so a whole guild doesn't reply at once.
    -- Own characters first; other people's only later, so anyone online has sent their own
    -- by then and our copy is dropped (Receive unqueues what someone else already said).
    -- Only offline players' cooldowns get passed on, once.
    C_Timer.After(1 + math.random() * 4, function() QueueAll("mine") end)
    local since = heardN
    C_Timer.After(10 + math.random() * 10, function() QueueAll("others", since) end)
    return
  end
  local gone, goneName = text:match("^X;([^;]+);([^;]+)$") -- a character dropped a cooldown (/profcd clear)
  if gone then
    -- ours: never the character being played, and the others only when one of ours says so
    if db.mine[gone] and (gone == me or not FromMine(sender)) then return end
    if db.chars[gone] and db.chars[gone][goneName] then
      -- remember it: a guildie who was offline for the X would otherwise pass the old copy back
      local key = gone .. ";" .. goneName
      db.gone[key] = math.max(db.chars[gone][goneName], time())
      db.goneByX[key] = db.gone[key] -- cleared by a message, not by this player's hand
      db.chars[gone][goneName] = nil
      Unqueue(gone .. ";" .. goneName)
      Refresh()
    end
    return
  end
  local char, name, left = text:match("^D;([^;]+);([^;]+);(%-?%d+)$")
  left = tonumber(left)
  if not left then return end
  local key = char .. ";" .. name
  local mine = db.mine[char]
  if mine and char == me then
    -- seen in game: Mag Mag's dropped Dedicated Study kept coming back READY from guildies
    -- who missed the X. The owner says it again, once per session, when the game confirms
    -- this character doesn't know the talent (never for recipes: another PC may have the newer data).
    if not (db.chars[me] and db.chars[me][name]) and not told[key]
      and Dropped(name, db.ids[name] or TALENTS[name]) then
      -- in combat, or refused: the next old copy that comes in gets the answer
      if not Blocked() and Send("X;" .. char .. ";" .. name) then told[key] = true end
    end
    return
  end
  if db.ignore[char] or left < -MAX_AGE or left > MAX_LEFT then return end
  -- time left, not a clock time: each PC's clock can be a little off
  local ready = time() + left
  -- Our other characters may be played on another account, so a new use is news. That ends
  -- hours after the last one; a smaller step is a guildie's clock being off.
  local slack = mine and 3600 or 60
  -- cleared (X or a hand clear): only a newer use brings it back, not someone's old copy. The owner's own
  -- word beats an X, as any guildie can send a false one, but not a clear this player made by hand.
  local gone = db.gone[key]
  if gone and ready <= gone + slack and not (Bare(sender) == char and (mine or db.goneByX[key] == gone)) then
    if not mine then Unqueue(key) end -- our own X may still be waiting to go out
    return
  end
  -- ours, READY and nothing saved here: most likely an old copy of something we cleared
  local have = db.chars[char] and db.chars[char][name]
  if mine and not have and left <= 0 then return end
  db.gone[key], db.goneByX[key] = nil, nil
  -- versions before 1.18 sent first names only ("Sy"); fold that old copy into the full name
  -- shortcut: if a character really has no surname and shares the first name, its row merges in; key it apart if seen.
  local old = First(char)
  if not mine and old ~= char and db.chars[old] and not db.mine[old] then
    db.chars[char] = db.chars[char] or {}
    for name, t in pairs(db.chars[old]) do db.chars[char][name] = math.max(db.chars[char][name] or 0, t) end
    db.chars[old] = nil
  end
  db.chars[char] = db.chars[char] or {}
  heardN = heardN + 1
  heard[key] = heardN
  have = db.chars[char][name] -- again: the fold above may have filled it
  if not have or ready > have + slack then
    db.chars[char][name] = ready
    Unqueue(char .. ";" .. name) -- ours was older; theirs is now the news
    Refresh()
  elseif ready >= have - 60 then
    Unqueue(char .. ";" .. name) -- someone else already said what we were going to say
  end
end
-- --------------------------------------------------------------------------------------

local function Record(name, left)
  db.chars[me] = db.chars[me] or {}
  db.mine[me] = true
  db.ignore[me] = nil
  local ready = time() + math.floor(left)
  db.gone[me .. ";" .. name] = nil -- in use again after a clear
  local changed = math.abs((db.chars[me][name] or 0) - ready) > 60
  db.chars[me][name] = ready
  if changed then Queue(me, name); Refresh() end
end

-- Drop one of this character's cooldowns here and tell the guild (X message).
-- keepId: leave db.ids alone so another character on this account who still has it keeps reading it.
local function ClearMine(name, keepId)
  local cds = db.chars[me]
  if not (cds and cds[name]) then return end
  -- remember it: while another of our characters is played, a guildie could pass the old copy back
  db.gone[me .. ";" .. name] = math.max(cds[name], time())
  cds[name] = nil
  if not keepId then db.ids[name] = nil end
  Unqueue(me .. ";" .. name)
  if Blocked() or not Send("X;" .. me .. ";" .. name) then Queue(me, name) end -- Pump repeats the X
  Refresh()
end

-- Several transmutes can share one cooldown, and the game then reports the very same time left for
-- each of them: keep one line, or casting Arcanite one time and Legionite the next shows both.
-- The line kept is one already saved with this end time (what was cast), else any saved one, else
-- Arcanite, else the first by name. The others' old lines go, here and for the guild, as they
-- would turn READY while the shared cooldown is still running.
local lastTransmute -- the one last cast this session: its line wins
local function CheckTransmutes()
  local found, seen = {}, {}
  local function Add(name, id)
    local left = SpellLeft(id)
    if not (left and left > 0) then return end
    if not name then
      local ok, known = pcall(SpellName, id)
      name = (ok and type(known) == "string" and known:find("^Transmute")) and known or TRANSMUTES[id]
    end
    if seen[name] then return end
    seen[name] = true
    found[#found + 1] = { name = name, left = left, arcanite = id == 17187 }
  end
  for name, id in pairs(db.ids) do if name:find("^Transmute") then Add(name, id) end end
  for id in pairs(TRANSMUTES) do Add(nil, id) end -- also the ones never cast with the addon watching
  table.sort(found, function(a, b)
    if a.arcanite ~= b.arcanite then return a.arcanite end
    return a.name < b.name
  end)
  local now, done = time(), {}
  for i, t in ipairs(found) do
    if not done[i] then
      local mine = db.chars[me] or {}
      local ready = now + math.floor(t.left)
      local group, keep, kept = {}, nil, 0
      for j = i, #found do
        local o = found[j]
        if not done[j] and math.abs(o.left - t.left) < 1 then
          done[j] = true
          group[#group + 1] = o
          local have = mine[o.name]
          local rank = o.name == lastTransmute and 4 or have and (math.abs(have - ready) <= 60 and 3 or 2) or 1
          if rank > kept then keep, kept = o, rank end
        end
      end
      -- none of these is saved, but another transmute with this end time is: that one covers it
      local covered = false
      if kept == 1 then
        for name, r in pairs(mine) do
          if name:find("^Transmute") and math.abs(r - ready) <= 60 then covered = true end
        end
      end
      if not covered then
        Record(keep.name, keep.left)
        for _, o in ipairs(group) do
          if o ~= keep then ClearMine(o.name, true) end -- does nothing if it has no line
        end
      end
    end
  end
end

-- Read every cooldown this character can report: known spell IDs plus the Salt Shaker
local function Check()
  for name, id in pairs(db.ids) do
    -- a dropped talent's old cooldown keeps running in the game; reading it would undo DropUnknown
    local left = not name:find("^Transmute") and not Dropped(name, id) and SpellLeft(id)
    if left and left > 0 then Record(name, left) end
  end
  local left = ItemLeft(SALT_SHAKER)
  if left and left > 0 then Record("Salt Shaker", left) end
  CheckTransmutes()
end

-- one shared function (not a new one per cast) for the pcall in the cast handler
local function TransmuteFor(id) return TRANSMUTES[id] end

local function Tracked(name)
  return name and not NO_CD[name] and (name == "Mooncloth" or name == "Dedicated Study" or name:find("^Transmute") ~= nil)
end

-- A dropped talent (Dedicated Study) kept showing READY. After spells change, any of this
-- character's cooldowns whose spell it no longer knows is cleared, here and for the guild.
local function DropUnknown()
  for _, name in ipairs(Sorted(db.chars[me] or {})) do
    if Dropped(name, db.ids[name] or TALENTS[name]) then
      ClearMine(name, true)
      print("|cffd0a0ffProfCD:|r " .. Display(me) .. " no longer has " .. Label(name) .. ", removed it (and told the guild)")
    end
  end
end
local dropPending
local function DropUnknownSoon() -- spells settle a moment after the event; many events -> one check
  if dropPending then return end
  dropPending = true
  C_Timer.After(3, function() dropPending = nil; DropUnknown() end)
end

f:RegisterEvent("PLAYER_LOGIN")
f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
f:RegisterEvent("SPELL_UPDATE_COOLDOWN")
f:RegisterEvent("BAG_UPDATE_COOLDOWN")
f:RegisterEvent("CHAT_MSG_ADDON")
pcall(f.RegisterEvent, f, "SPELLS_CHANGED") -- talents learned / unlearned
f:RegisterEvent("PLAYER_REGEN_ENABLED")

-- SPELL_UPDATE_COOLDOWN fires on every global cooldown, so a fight would reread every
-- cooldown many times a second. Nothing tracked can be used in combat: wait until it ends,
-- and out of combat read at most once every 2 seconds however many events come in.
local checkPending, checkAfterCombat
local function CheckSoon()
  if InCombatLockdown() then checkAfterCombat = true return end
  if checkPending then return end
  checkPending = true
  C_Timer.After(2, function()
    checkPending = nil
    if db and me then Check() end
  end)
end
f:SetScript("OnEvent", function(_, event, a1, a2, a3, a4)
  local spellID = a3
  if event == "SPELLS_CHANGED" then
    if db and me then DropUnknownSoon() end
  elseif event == "CHAT_MSG_ADDON" then
    if db and a1 == PREFIX and a3 == "GUILD" then Receive(a2, a4) end
  elseif event == "PLAYER_LOGIN" then
    local firstName, surname = UnitName("player")
    me = (type(surname) == "string" and surname ~= "") and firstName .. "-" .. surname or firstName
    ProfessionCDTrackerDB = ProfessionCDTrackerDB or {}
    db = ProfessionCDTrackerDB
    db.chars = db.chars or {}
    db.ids = db.ids or {}
    db.ignore = db.ignore or {}
    db.gone = db.gone or {}
    db.goneByX = db.goneByX or {} -- "char;name" -> the same time as in db.gone when an X did it; anything else counts as by hand
    for key, t in pairs(db.gone) do -- older copies are refused anyway; further ahead than any cooldown = the PC's clock was wrong
      if t < time() - MAX_AGE or t > time() + MAX_LEFT then db.gone[key] = nil end
    end
    for key, t in pairs(db.goneByX) do if db.gone[key] ~= t then db.goneByX[key] = nil end end
    db.ids.Mooncloth = MOONCLOTH
    db.mine = db.mine or {}
    db.linked = db.linked or {}
    -- Old saves: 1.15/1.16 linked "Sy second" -> "Sy-Second"; 1.3/1.4 saved "Sy-" -> "Sy";
    -- 1.5-1.17 saved this character by first name only -> "Sy-Second". Loops use a copy of the keys.
    for _, key in ipairs(Sorted(db.linked)) do
      local fixed = Key(key)
      if fixed and fixed ~= key then db.linked[key] = nil; db.linked[fixed] = true end
    end
    local function Rekey(t, old, new)
      if t == db.chars then
        local into = t[new] or {}
        for name, ready in pairs(t[old]) do into[name] = math.max(into[name] or 0, ready) end
        t[new] = into
      else
        t[new] = t[new] or t[old]
      end
      t[old] = nil
    end
    local wasMe = db.mine[firstName] and me ~= firstName
    for _, t in ipairs({ db.chars, db.mine, db.ignore }) do
      for _, key in ipairs(Sorted(t)) do
        if key:sub(-1) == "-" then Rekey(t, key, key:sub(1, -2)) end
      end
      if wasMe and t[firstName] ~= nil then Rekey(t, firstName, me) end
    end
    for char, cds in pairs(db.chars) do -- drop long-stale entries so gossip doesn't grow forever
      for name, ready in pairs(cds) do
        if ready < time() - MAX_AGE or ready > time() + MAX_LEFT then cds[name] = nil end -- 1.19 and older saved timer-wrap values (49d)
      end
      if not next(cds) and not db.mine[char] then db.chars[char] = nil end
    end
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    db.hidden = nil -- 1.x always-on box setting; the window now starts closed
    PlaceButton()
    btn:SetShown(not db.hideButton)
    box:SetShown(db.pinned == true)
    local ok, err = pcall(Check)
    Refresh()
    if not ok then print("|cffd0a0ffProfCD:|r couldn't read cooldowns: " .. tostring(err)) end
    db.alerted = db.alerted or {}
    for key, t in pairs(db.alerted) do -- "already shown" from the future (wrong PC clock) would mute the popup until then
      if t > time() + 3600 then db.alerted[key] = nil end
    end
    PlacePopup()
    -- joined a guild since login: share ours and ask for theirs now. The guild state can flicker
    -- (loading screens), so not again within 5 minutes of the last time we asked.
    local inGuild, askedAt
    local misses = 0 -- checks in a row that said "no guild": one alone is a flicker
    local function AskGuild()
      askedAt = GetTime()
      QueueAll("mine")
      Hello()
    end
    C_Timer.NewTicker(30, function()
      Refresh(); CheckReady() -- Refresh skips what's hidden
      if inGuild == nil then return end -- the login check below hasn't run yet
      local now = IsInGuild() and true or false
      if now and not inGuild and not (askedAt and GetTime() - askedAt < 300) then AskGuild() end
      misses = now and 0 or misses + 1
      if now then inGuild = true elseif misses >= 2 then inGuild = false end
    end)
    C_Timer.After(5, CheckReady) -- one that came up while logged off pops once the UI is up
    C_Timer.After(15, DropUnknown) -- a talent dropped while this addon was old / off
    -- each update goes out once; a dropped send (throttle, other client on a loading screen)
    -- left the hunter showing Sy's Dedicated Study READY for hours. Repeat ours every 10 min.
    C_Timer.NewTicker(600, function() QueueAll("mine") end)
    C_Timer.After(10, function() -- guild roster is ready by then
      inGuild = IsInGuild() and true or false
      if inGuild then AskGuild() else QueueAll("mine") end
    end)
    local ready = {} -- login message: My characters only
    for _, char in ipairs(Sorted(db.chars)) do
      for _, name in ipairs(IsMine(char) and Sorted(db.chars[char]) or {}) do
        if db.chars[char][name] <= time() then ready[#ready + 1] = Display(char) .. " " .. Label(name) end
      end
    end
    if #ready > 0 then print("|cffd0a0ffProfCD:|r ready: " .. table.concat(ready, ", ")) end
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    -- nothing tracked can be cast in combat, so skip every in-combat cast without a lookup
    if InCombatLockdown() then return end
    -- spellID, and the name it gives, can be secret values on Forever: they error when compared, and must
    -- not be saved. Nothing to go by then; CheckSoon reads the cooldown itself.
    local ok, name = pcall(SpellName, spellID)
    if issecretvalue and (issecretvalue(spellID) or ok and issecretvalue(name)) then return end
    if not (ok and type(name) == "string" and Tracked(name)) then
      -- a known transmute whose name didn't come back as "Transmute: ..." still counts
      local okId, tname = pcall(TransmuteFor, spellID)
      ok, name = okId and tname ~= nil, tname
    end
    if ok and type(name) == "string" and Tracked(name) then
      if name:find("^Transmute") then lastTransmute = name end
      db.ids[name] = spellID -- remembered so later logins can read its cooldown
      C_Timer.After(0.5, function() -- the cooldown starts just after the cast event
        Record(name, SpellLeft(spellID) or DEFAULT_CD[name] or 86400)
      end)
    end
  elseif event == "PLAYER_REGEN_ENABLED" then
    if popAfterCombat then popAfterCombat = nil; CheckReady() end
    if checkAfterCombat and db then checkAfterCombat = nil; CheckSoon() end
    if helloAfterCombat and not Blocked() then helloAfterCombat = nil; Hello() end
  elseif db then
    CheckSoon()
  end
end)

-- Options page: Esc > Options > AddOns > Profession CD Tracker (or /profcd options).
-- Two switches plus the command list, shared with /profcd help.
local COMMANDS = {
  { "/profcd", "open/close the window (My characters)" },
  { "/profcd guild", "everyone in the guild" },
  { "/profcd add <name>", "put a character in My characters, e.g. /profcd add Sy Second" },
  { "/profcd remove <name>", "take it off again" },
  { "/profcd forget <name>", "delete a character's cooldowns for good" },
  { "/profcd clear <cooldown>", "drop one cooldown this character no longer has, e.g. /profcd clear Dedicated Study" },
  { "/profcd clear <name> <cooldown>", "drop someone else's stale one here, e.g. /profcd clear Mag Mag Dedicated Study" },
  { "/profcd sync", "ask the guild for cooldowns now (says why if it has to wait)" },
  { "/profcd debug", "print every sync message sent and received" },
  { "/profcd pin", "always-on box on/off (or right-click the minimap button)" },
  { "/profcd minimap", "hide/show the minimap button" },
  { "/profcd test", "show the ready popup now, to see it / move it (shift-drag)" },
  { "/profcd reset", "move the window, box and button back" },
  { "/profcd options", "open this options page" },
  { "/profcd help", "this list in chat" },
}
local panel = CreateFrame("Frame")
panel.name = "Profession CD Tracker"
local logo = panel:CreateTexture(nil, "ARTWORK")
logo:SetSize(48, 48); logo:SetPoint("TOPLEFT", 16, -14)
logo:SetTexture("Interface/AddOns/ProfessionCDTracker/shark")
local head = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
head:SetPoint("TOPLEFT", logo, "TOPRIGHT", 12, -4); head:SetText("Profession CD Tracker")
local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
local ver = meta and meta("ProfessionCDTracker", "Version")
local sub = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
sub:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -6)
sub:SetText((ver and ("|cff999999v" .. ver .. "|r   ") or "")
  .. "Mooncloth, Salt Shaker, Dedicated Study and transmutes on all your characters.")
-- Centred gold section title between two thin lines (like RestedXP / Questie).
local function Section(text, y)
  local t = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  t:SetPoint("TOP", panel, "TOP", 0, y); t:SetText(text)
  -- both ends hang 9px below the title's top, so the lines sit at its middle
  local l = panel:CreateTexture(nil, "ARTWORK")
  l:SetHeight(1); l:SetColorTexture(0.6, 0.6, 0.6, 0.6)
  l:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, y - 9); l:SetPoint("TOPRIGHT", t, "TOPLEFT", -10, -9)
  local r = panel:CreateTexture(nil, "ARTWORK")
  r:SetHeight(1); r:SetColorTexture(0.6, 0.6, 0.6, 0.6)
  r:SetPoint("TOPLEFT", t, "TOPRIGHT", 10, -9); r:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -16, y - 9)
end
-- Gold name, white explanation under it (like LayerSwap).
local function CheckBox(label, desc, y, get, set)
  local c = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
  c:SetPoint("TOPLEFT", 20, y)
  local t = c.Text or c.text
  if type(t) == "table" then t:SetFontObject("GameFontNormal"); t:SetText(label) end
  local d = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  if type(t) == "table" then d:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -3)
  else d:SetPoint("TOPLEFT", c, "BOTTOMLEFT", 30, 6) end
  d:SetText(desc)
  c:SetScript("OnClick", function(s) set(s:GetChecked() and true or false) end)
  c.get = get
  return c
end
Section("Display", -82)
local checks = {
  CheckBox("Always-on box on screen", "A see-through list of My characters' cooldowns. Drag to move it.",
    -108, function() return db.pinned end, SetPinned),
  CheckBox("Minimap button", "Left-click for the menu, right-click toggles the box.",
    -152, function() return not db.hideButton end,
    function(on) db.hideButton = not on or nil; btn:SetShown(on) end),
  CheckBox("Ready popup + sound", "Big icon in the middle of the screen when one of My characters' cooldowns is ready.",
    -196, function() return not db.noPopup end,
    function(on) db.noPopup = not on or nil end),
}
panel:SetScript("OnShow", function() for _, c in ipairs(checks) do c:SetChecked(db and c.get() and true or false) end end)
Section("Quick actions", -254)
local x = 20
for _, b in ipairs({ { "My cooldowns", "" }, { "Guild cooldowns", "guild" }, { "Sync now", "sync" },
    { "Test popup", "test" }, { "Reset positions", "reset" } }) do
  local w = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  w:SetSize(124, 24); w:SetPoint("TOPLEFT", x, -284); w:SetText(b[1])
  w:SetScript("OnClick", function() SlashCmdList.PROFCD(b[2]) end)
  x = x + 130
end
Section("Commands", -326)
-- Two columns so the descriptions line up; light row stripes for readability.
local y = -356
for i, row in ipairs(COMMANDS) do
  if i % 2 == 1 then
    local bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetColorTexture(1, 1, 1, 0.04); bg:SetHeight(20)
    bg:SetPoint("TOPLEFT", 16, y + 3); bg:SetPoint("RIGHT", panel, "RIGHT", -16, 0)
  end
  local c = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  c:SetPoint("TOPLEFT", 24, y); c:SetText(row[1])
  local d = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  d:SetPoint("TOPLEFT", 214, y); d:SetPoint("RIGHT", panel, "RIGHT", -24, 0)
  d:SetJustifyH("LEFT"); d:SetWordWrap(false); d:SetText(row[2])
  y = y - 20
end
local category
if Settings and Settings.RegisterCanvasLayoutCategory then
  category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
  Settings.RegisterAddOnCategory(category)
elseif InterfaceOptions_AddCategory then
  InterfaceOptions_AddCategory(panel)
end
local function OpenOptions()
  if category and Settings.OpenToCategory then Settings.OpenToCategory(category:GetID())
  elseif InterfaceOptionsFrame_OpenToCategory then InterfaceOptionsFrame_OpenToCategory(panel) end
end

SLASH_PROFCD1 = "/profcd"
SLASH_PROFCD2 = "/mooncd"
SlashCmdList.PROFCD = function(msg)
  local cmd, arg = msg:match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()
  local key = Key(arg) -- "Sy Second" / "sy-second" -> "Sy-Second"; "Sy" stays "Sy"
  if key then -- use the saved spelling if we know the character
    for char in pairs(db.chars) do if char:lower() == key:lower() then key = char end end
  end
  if (cmd == "add" or cmd == "remove") and key then
    if cmd == "add" then
      if db.mine[key] or key:lower() == me:lower() then print("|cffd0a0ffProfCD:|r " .. Display(key) .. " is already on this account") return end
      db.linked[key] = true
      db.ignore[key] = nil
      print("|cffd0a0ffProfCD:|r added " .. Display(key) .. " to My characters; cooldowns arrive by guild sync")
      if not key:find("-", 1, true) then
        print("|cffd0a0ffProfCD:|r (that covers every " .. key .. "; add the surname too, e.g. /profcd add " .. key .. " Second, if two share the name)")
      end
      if not db.chars[key] and IsInGuild() then Hello() end -- ask now instead of at next login
    else
      -- "Sy" alone removes every Sy link; "Sy Second" only that one
      for link in pairs(db.linked) do
        if link:lower() == key:lower() or (not key:find("-", 1, true) and First(link):lower() == key:lower()) then
          db.linked[link] = nil
          print("|cffd0a0ffProfCD:|r removed " .. Display(link) .. " from My characters")
        end
      end
    end
    Refresh()
  elseif cmd == "forget" and key then
    local hit
    for char in pairs(db.chars) do
      if char:lower() == key:lower() then
        db.chars[char] = nil
        db.mine[char] = nil
        db.linked[char] = nil
        db.ignore[char] = true -- so guildies passing it on don't bring it back
        print("|cffd0a0ffProfCD:|r forgot " .. char)
        hit = true
      end
    end
    if not hit then print("|cffd0a0ffProfCD:|r no saved character called " .. Display(key) .. " (use the first name and surname)") end
    Refresh()
  elseif cmd == "clear" and arg ~= "" then
    -- "/profcd clear Mag Mag Dedicated Study": someone else's cooldown, here only (their own
    -- addon may be old or off). Kept off until they use it again; gossip can't bring it back.
    local low, who, what = arg:lower(), nil, arg
    for char in pairs(db.chars) do
      for _, n in ipairs({ Display(char):lower() .. " ", char:lower() .. " " }) do
        if char ~= me and low:sub(1, #n) == n and (not who or #char > #who) then who, what = char, arg:sub(#n + 1) end
      end
    end
    if who then
      local hit
      for name in pairs(db.chars[who]) do
        if name:lower() == what:lower() or Label(name):lower() == what:lower() then hit = name end
      end
      if not hit then print("|cffd0a0ffProfCD:|r " .. Display(who) .. " has no cooldown called " .. what) return end
      local key = who .. ";" .. hit
      db.gone[key], db.goneByX[key] = math.max(db.chars[who][hit], time()), nil
      db.chars[who][hit] = nil
      Unqueue(key)
      -- this account's own alt: the guild can drop it too (Pump repeats the X if it can't go now)
      if db.mine[who] and (Blocked() or not Send("X;" .. key)) then Queue(who, hit) end
      Refresh()
      print("|cffd0a0ffProfCD:|r cleared " .. Label(hit) .. " from " .. Display(who) .. "; it shows again when they next use it")
      return
    end
    local cds, hit = db.chars[me] or {}, nil
    for name in pairs(cds) do
      if name:lower() == arg:lower() or Label(name):lower() == arg:lower() then hit = name end
    end
    if not hit then print("|cffd0a0ffProfCD:|r " .. Display(me) .. " has no cooldown called " .. arg) return end
    ClearMine(hit) -- also forgets the ID: don't read it back at login; casting it again starts tracking again
    print("|cffd0a0ffProfCD:|r cleared " .. Label(hit) .. " from " .. Display(me) .. " (and told the guild)")
  elseif cmd == "guild" then
    Toggle(true)
  elseif cmd == "sync" then
    QueueAll("mine")
    local why = Blocked()
    if why then print("|cffd0a0ffProfCD:|r " .. #queue .. " cooldowns waiting: " .. why) return end
    if Send("H") then
      helloOwed = nil
      print("|cffd0a0ffProfCD:|r asked the guild and sending " .. #queue .. " cooldowns")
    else print("|cffd0a0ffProfCD:|r the game refused the message (/profcd debug shows the code)") end
  elseif cmd == "debug" then
    db.debug = not db.debug or nil
    print("|cffd0a0ffProfCD:|r debug " .. (db.debug and "on: prints every message sent and received" or "off"))
  elseif cmd == "test" then
    Popup({ Display(me) .. ": Mooncloth (test)" }, Icon("Mooncloth"))
  elseif cmd == "pin" then
    SetPinned(not db.pinned)
  elseif cmd == "reset" then
    f:ClearAllPoints(); f:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
    box:ClearAllPoints(); box:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
    db.angle = nil; PlaceButton()
    db.popPoint = nil; PlacePopup()
    db.menuPoint = nil -- the menu opens in the middle again next time
  elseif cmd == "minimap" then
    db.hideButton = not db.hideButton or nil
    btn:SetShown(not db.hideButton)
  elseif cmd == "help" then
    print("|cffd0a0ffProfCD commands:|r")
    for _, row in ipairs(COMMANDS) do print("  |cffffd100" .. row[1] .. "|r  " .. row[2]) end
  elseif cmd == "options" then
    OpenOptions()
  else
    Toggle(false)
  end
end

-- Command menu: left-click the minimap button. Every command is a button that says what it
-- does; the ones that need a name list the names as buttons, so nothing has to be typed.
-- Each button runs the same code as the slash command.
-- Looks like Questie's window: round portrait (the shark), buttons grouped in bordered boxes.
-- Falls back to the plain templates if this client lacks PortraitFrameTemplate.
local SHARK = "Interface/AddOns/ProfessionCDTracker/shark"
local menu, portrait
for _, tpl in ipairs({ "PortraitFrameTemplate", "BasicFrameTemplateWithInset", "BackdropTemplate" }) do
  local ok, f = pcall(CreateFrame, "Frame", "ProfessionCDTrackerMenu", UIParent, tpl)
  if ok and f then menu = f; portrait = tpl == "PortraitFrameTemplate"; break end
end
if not menu.TitleText and menu.SetBackdrop then -- BackdropTemplate fallback
  menu:SetBackdrop({ bgFile = "Interface/DialogFrame/UI-DialogBox-Background",
    edgeFile = "Interface/DialogFrame/UI-DialogBox-Border", edgeSize = 24,
    insets = { left = 6, right = 6, top = 6, bottom = 6 } })
end
if portrait then
  if type(menu.SetPortraitToAsset) == "function" then menu:SetPortraitToAsset(SHARK)
  elseif type(menu.portrait) == "table" and SetPortraitToTexture then SetPortraitToTexture(menu.portrait, SHARK) end
end
menu:SetFrameStrata("DIALOG")
menu:SetClampedToScreen(true); menu:EnableMouse(true)
-- drag it anywhere by its background; it opens where you left it (middle of the screen at first)
menu:SetMovable(true); menu:RegisterForDrag("LeftButton")
menu:SetScript("OnDragStart", menu.StartMoving)
menu:SetScript("OnDragStop", function(s)
  s:StopMovingOrSizing()
  local p, _, rp, x, y = s:GetPoint()
  db.menuPoint = { p, rp, x, y }
end)
menu:Hide()
table.insert(UISpecialFrames, "ProfessionCDTrackerMenu")
local menuTitle = menu.TitleText or menu.title
local function SetHeading(t)
  if portrait and type(menu.SetTitle) == "function" then menu:SetTitle(t)
  elseif type(menuTitle) == "table" then menuTitle:SetText(t) end
end
local PAD, BW, BH, GAP = 16, 210, 24, 8
local INNER = 2 * BW + GAP -- width of the buttons area inside a box
local note = menu:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
note:SetJustifyH("LEFT")
local pool, heads, boxes = {}, {}, {}
local BOX = { bgFile = "Interface/Tooltips/UI-Tooltip-Background",
  edgeFile = "Interface/Tooltips/UI-Tooltip-Border", edgeSize = 14,
  insets = { left = 3, right = 3, top = 3, bottom = 3 } }

local function Run(cmd) menu:Hide(); SlashCmdList.PROFCD(cmd) end

-- items: { label, fn } buttons (fn = nil greys it out) and { header = "Title" } rows that start
-- a new box. cols = 2 puts buttons side by side. Pages other than the main one get Back.
local ShowMain
local function ShowPage(heading, items, text, back, cols)
  cols = cols or 1
  SetHeading(heading)
  if back then items[#items + 1] = { "< Back", ShowMain } end
  local left = portrait and 70 or 14 -- room for the round portrait
  local y = portrait and 64 or 34
  note:SetShown(text ~= nil)
  if text then
    note:ClearAllPoints(); note:SetPoint("TOPLEFT", left, -32)
    note:SetWidth(INNER + 2 * PAD + 24 - left - 16); note:SetText(text)
    y = math.max(y, 32 + (note:GetStringHeight() or 0) + 14)
  end
  local groups, cur = {}, nil
  for _, it in ipairs(items) do
    if it.header or not cur then cur = { title = it.header, rows = {} }; groups[#groups + 1] = cur end
    if not it.header then cur.rows[#cur.rows + 1] = it end
  end
  local n, nh = 0, 0
  local bw = cols == 2 and BW or INNER
  for gi, g in ipairs(groups) do
    if g.title then
      nh = nh + 1
      local h = heads[nh] or menu:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      heads[nh] = h
      h:ClearAllPoints(); h:SetPoint("TOPLEFT", PAD + 6, -y); h:SetText(g.title); h:Show()
      y = y + 18
    end
    local box = boxes[gi]
    if not box then
      box = CreateFrame("Frame", nil, menu, "BackdropTemplate")
      if box.SetBackdrop then
        box:SetBackdrop(BOX); box:SetBackdropColor(0, 0, 0, 0.35); box:SetBackdropBorderColor(0.6, 0.6, 0.6, 0.8)
      end
      boxes[gi] = box
    end
    local rows = math.ceil(#g.rows / cols)
    local bh = 20 + rows * (BH + 4) - 4
    box:ClearAllPoints(); box:SetPoint("TOPLEFT", PAD, -y); box:SetSize(INNER + 24, bh); box:Show()
    for j, item in ipairs(g.rows) do
      n = n + 1
      local b = pool[n]
      if not b then
        b = CreateFrame("Button", "ProfessionCDTrackerMenuButton" .. n, menu, "UIPanelButtonTemplate")
        pool[n] = b
      end
      local col, row = (j - 1) % cols, math.floor((j - 1) / cols)
      b:SetSize(bw, BH); b:SetFrameLevel((box:GetFrameLevel() or 1) + 2)
      b:ClearAllPoints(); b:SetPoint("TOPLEFT", PAD + 12 + col * (BW + GAP), -(y + 10 + row * (BH + 4)))
      b:SetText(item[1]); b.fn = item[2]
      b:SetScript("OnClick", function(s) if s.fn then s.fn() end end)
      if item[2] then b:Enable() else b:Disable() end
      b:Show()
    end
    y = y + bh + 12
  end
  for i = n + 1, #pool do pool[i]:Hide() end
  for i = nh + 1, #heads do heads[i]:Hide() end
  for i = #groups + 1, #boxes do boxes[i]:Hide() end
  menu:SetSize(INNER + 24 + 2 * PAD, y + 4)
  menu:Show()
end

-- one button per name, or a greyed row saying why there are none
local function NamePage(heading, names, label, cmd, none, text)
  local items = {}
  for _, n in ipairs(names) do items[#items + 1] = { label(n), function() cmd(n) end } end
  if #items == 0 then items[1] = { none } end
  ShowPage(heading, items, text, true)
end

ShowMain = function()
  ShowPage("Profession CD Tracker", {
    { header = "Cooldowns" },
    { "Show my cooldowns", function() Run("") end },
    { "Show the guild's cooldowns", function() Run("guild") end },
    { "Ask the guild to sync now", function() Run("sync") end },
    { header = "My characters" },
    { "Add a character...", function()
      local names = {}
      for _, c in ipairs(Sorted(db.chars)) do if c ~= me and not IsMine(c) then names[#names + 1] = c end end
      NamePage("Add to My characters", names, function(c) return "Add " .. Display(c) end,
        function(c) Run("add " .. Display(c)) end, "No other characters known yet",
        "For your characters on another account.\nNames show up here once guild sync has seen them.")
    end },
    { "Remove a character...", function()
      NamePage("Remove from My characters", Sorted(db.linked), function(c) return "Remove " .. Display(c) end,
        function(c) Run("remove " .. Display(c)) end, "Nobody added yet")
    end },
    { "Clear a cooldown...", function()
      local items = {}
      for _, n in ipairs(Sorted(db.chars[me] or {})) do items[#items + 1] = { "Clear " .. Label(n), function() Run("clear " .. n) end } end
      if #items == 0 then items[1] = { Display(me) .. " has no cooldowns saved" } end
      items[#items + 1] = { header = "Someone else" }
      items[#items + 1] = { "Another character...", function()
        local names = {}
        for _, c in ipairs(Sorted(db.chars)) do if c ~= me and next(db.chars[c]) then names[#names + 1] = c end end
        NamePage("Clear whose cooldown?", names, Display, function(c)
          NamePage("Clear a cooldown", Sorted(db.chars[c]), function(n) return "Clear " .. Label(n) end,
            function(n) Run("clear " .. Display(c) .. " " .. n) end, Display(c) .. " has no cooldowns saved",
            (db.mine[c] and "Removes it here and tells the guild. It shows again\nwhen " or "Removes it here only. It shows again\nwhen ") .. Display(c) .. " next uses it.")
        end, "No other characters saved")
      end }
      ShowPage("Clear a cooldown", items,
        "For one a character no longer has (e.g. a dropped talent).\nIt comes back next time it is used.", true)
    end },
    { "Forget a character...", function()
      local names = {}
      for _, c in ipairs(Sorted(db.chars)) do if c ~= me then names[#names + 1] = c end end
      NamePage("Forget a character", names, function(c) return "Forget " .. Display(c) end, function(c)
        ShowPage("Forget " .. Display(c) .. "?", { { "Yes, forget " .. Display(c) .. " for good", function() Run("forget " .. c) end } },
          "Deletes their cooldowns here, and stops guildies\nsending them back.", true)
      end, "No other characters saved")
    end },
    { header = "Display" },
    { db.pinned and "Hide the always-on box" or "Show the always-on box", function() Run("pin") end },
    { "Test the ready popup", function() Run("test") end },
    { "Reset positions", function() Run("reset") end },
    { "Hide minimap button", function() Run("minimap") end },
    { header = "More" },
    { db.debug and "Stop sync messages" or "Print sync messages", function() Run("debug") end },
    { "Open options", function() Run("options") end },
  }, "Click a button below. Right-click the minimap button\nfor the always-on box.", nil, 2)
  local pt = db.menuPoint
  menu:ClearAllPoints()
  if pt then menu:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4])
  else menu:SetPoint("CENTER", UIParent, "CENTER", 0, 0) end
end

ToggleMenu = function()
  if menu:IsShown() then menu:Hide() else ShowMain() end
end
