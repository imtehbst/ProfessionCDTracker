-- ProfessionCDTracker: remembers when each character's profession cooldowns end (account-wide)
-- and lists them on a minimap button's tooltip and in a window. /profcd (or /mooncd) opens it.
-- Tracks Mooncloth, the Salt Shaker, Dedicated Study (Legacy talent) and every transmute.
-- Guild sync: everyone with the addon passes on every cooldown they know (newest wins),
-- so guildies, and your other account's characters, show up even after they log off.
local MOONCLOTH = 18560
local SALT_SHAKER = 15846      -- item; its cooldown is an item cooldown
local DEFAULT_CD = { Mooncloth = 4 * 86400, ["Dedicated Study"] = 23 * 3600 }
local NO_CD = { ["Transmute: Elemental Fire"] = true }
local PREFIX = "ProfCD"
local MAX_AGE = 30 * 86400     -- entries READY for longer than this are dropped
-- Characters are keyed by name alone: Forever's realm name is sometimes blank, which
-- made the same character show twice ("Sy-" and "Sy").
-- shortcut: two guildies with the same name on different realms would share a row; key by realm again if that ever happens.
local function Short(name) return name and name:match("^[^-]+") end
local me -- this character's name (set at login)
local db -- ProfessionCDTrackerDB
local queue, queued = {}, {}   -- entries waiting to be sent to the guild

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
local text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
text:SetPoint("TOPLEFT", 14, -TOP); text:SetJustifyH("LEFT")

-- Seconds left from a (start, duration) pair, or nil when there is no real cooldown
local function Left(start, duration)
  -- pcall: Forever can hand back secret values, which error when compared
  local ok, left = pcall(function()
    if type(start) == "number" and type(duration) == "number" and start > 0 and duration > 2 then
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
local function IsMine(char) return db.mine[char] or db.linked[char] end

-- The list as text lines; used by the window, the tooltip and (onlyMine) the always-on box
local function Lines(onlyMine)
  local now = time()
  local lines = {}
  local function Section(title, mine)
    local names = {}
    for char in pairs(db.chars) do names[char] = true end
    if mine then for char in pairs(db.linked) do names[char] = true end end
    local first = true
    for _, char in ipairs(Sorted(names)) do
      local cds = db.chars[char] or {}
      if (IsMine(char) and true or false) == mine and (next(cds) or db.linked[char]) then
        if first then lines[#lines + 1] = "|cff999999" .. title .. "|r"; first = false end
        lines[#lines + 1] = "|cffffd100" .. char:match("^[^-]+") .. "|r"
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

-- shortcut: no scroll bar; a very long guild list makes a tall window. Add a ScrollFrame if that happens.
local function Show(str)
  text:SetText(str)
  f:SetSize(math.max(220, text:GetStringWidth() + 28), text:GetStringHeight() + TOP + 14)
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
local function Refresh()
  Show(Text(not guildView))
  boxText:SetText("|cffd0a0ffProfession cooldowns|r\n" .. Text(true))
  box:SetSize(math.max(140, boxText:GetStringWidth() + 16), boxText:GetStringHeight() + 16)
end

-- Open/close the window; guild = true shows everyone, false only My characters.
-- Asking for the other view while it's open switches instead of closing.
local function Toggle(guild)
  if f:IsShown() and guildView == guild then f:Hide() return end
  guildView = guild
  SetTitle(guild and "Guild cooldowns" or "Profession cooldowns")
  Refresh()
  f:Show()
end

local function SetPinned(on)
  db.pinned = on or nil
  box:SetShown(on)
  if on then Refresh() end
end

-- Minimap button: hover for the list, click to open the window, drag to move it round the edge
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
  else Toggle(false) end
end)
btn:SetScript("OnEnter", function(s)
  GameTooltip:SetOwner(s, "ANCHOR_LEFT")
  GameTooltip:AddLine("|cffd0a0ffProfession cooldowns|r")
  local ok, lines = pcall(Lines, true)
  for _, line in ipairs(ok and lines or { tostring(lines) }) do GameTooltip:AddLine(line, 1, 1, 1) end
  GameTooltip:AddLine("|cff999999Click: open window   Right-click: always-on box on/off   Drag: move|r")
  GameTooltip:AddLine("|cff999999/profcd guild: everyone in the guild|r")
  GameTooltip:Show()
end)
btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Guild sync ------------------------------------------------------------------------
local function Queue(char, name)
  local key = char .. ";" .. name
  if not queued[key] then queued[key] = true; queue[#queue + 1] = key end
end

local function QueueAll(onlyMine)
  for char, cds in pairs(db.chars) do
    if not onlyMine or db.mine[char] then
      for name in pairs(cds) do Queue(char, name) end
    end
  end
end

local function Send(text)
  local fn = C_ChatInfo and C_ChatInfo.SendAddonMessage or SendAddonMessage
  return pcall(fn, PREFIX, text, "GUILD")
end

-- One message a second keeps us under the game's addon-message rate limit.
-- Forever may block addon messages in combat or instances, so wait until out.
local function Pump()
  if #queue == 0 or not IsInGuild() or InCombatLockdown() or IsInInstance() then return end
  local key = table.remove(queue, 1)
  queued[key] = nil
  local char, name = key:match("^(.-);(.+)$")
  local ready = db.chars[char] and db.chars[char][name]
  if ready then Send("D;" .. char .. ";" .. name .. ";" .. (ready - time())) end
end

local function Unqueue(key)
  if not queued[key] then return end
  queued[key] = nil
  for i, k in ipairs(queue) do if k == key then table.remove(queue, i) break end end
end

local function Receive(text, sender)
  if Short(sender) == me then return end
  if text == "H" then
    -- answer a hello after a random pause so a whole guild doesn't reply at once
    C_Timer.After(1 + math.random() * 4, function() QueueAll(false) end)
    return
  end
  local char, name, left = text:match("^D;([^;]+);([^;]+);(%-?%d+)$")
  left, char = tonumber(left), Short(char)
  if not left or db.mine[char] or db.ignore[char] or left < -MAX_AGE then return end
  -- time left, not a clock time: each PC's clock can be a little off
  local ready = time() + left
  db.chars[char] = db.chars[char] or {}
  local have = db.chars[char][name]
  if not have or ready > have + 60 then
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
  local changed = math.abs((db.chars[me][name] or 0) - ready) > 60
  db.chars[me][name] = ready
  if changed then Queue(me, name) end
  Refresh()
end

-- Read every cooldown this character can report: known spell IDs plus the Salt Shaker
local function Check()
  for name, id in pairs(db.ids) do
    local left = SpellLeft(id)
    if left and left > 0 then Record(name, left) end
  end
  local left = ItemLeft(SALT_SHAKER)
  if left and left > 0 then Record("Salt Shaker", left) end
end

local function Tracked(name)
  return name and not NO_CD[name] and (name == "Mooncloth" or name == "Dedicated Study" or name:find("^Transmute") ~= nil)
end

f:RegisterEvent("PLAYER_LOGIN")
f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
f:RegisterEvent("SPELL_UPDATE_COOLDOWN")
f:RegisterEvent("BAG_UPDATE_COOLDOWN")
f:RegisterEvent("CHAT_MSG_ADDON")
f:SetScript("OnEvent", function(_, event, a1, a2, a3, a4)
  local spellID = a3
  if event == "CHAT_MSG_ADDON" then
    if db and a1 == PREFIX and a3 == "GUILD" then Receive(a2, a4) end
  elseif event == "PLAYER_LOGIN" then
    me = UnitName("player")
    ProfessionCDTrackerDB = ProfessionCDTrackerDB or {}
    db = ProfessionCDTrackerDB
    db.chars = db.chars or {}
    db.ids = db.ids or {}
    db.ignore = db.ignore or {}
    db.ids.Mooncloth = MOONCLOTH
    db.mine = db.mine or {}
    db.linked = db.linked or {}
    for _, key in ipairs(Sorted(db.linked)) do -- (a copy of the keys) 1.15/1.16 kept "Sy second" whole; fix to the first word
      local name = key:match("^[^%s%-]+")
      if name and name ~= key then
        db.linked[key] = nil
        db.linked[name:sub(1, 1):upper() .. name:sub(2):lower()] = true
      end
    end
    -- 1.3/1.4 saved "Name-Realm" or "Name-": merge into plain names, keeping the later end time
    for _, t in ipairs({ db.chars, db.mine, db.ignore }) do
      for _, key in ipairs(Sorted(t)) do -- a copy of the keys: we add keys while looping
        local short = Short(key)
        if short ~= key then
          if t == db.chars then
            local into = t[short] or {}
            for name, ready in pairs(t[key]) do into[name] = math.max(into[name] or 0, ready) end
            t[short] = into
          else
            t[short] = t[short] or t[key]
          end
          t[key] = nil
        end
      end
    end
    for _, cds in pairs(db.chars) do -- drop long-stale entries so gossip doesn't grow forever
      for name, ready in pairs(cds) do if ready < time() - MAX_AGE then cds[name] = nil end end
    end
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    db.hidden = nil -- 1.x always-on box setting; the window now starts closed
    PlaceButton()
    btn:SetShown(not db.hideButton)
    box:SetShown(db.pinned == true)
    local ok, err = pcall(Check)
    Refresh()
    if not ok then print("|cffd0a0ffProfCD:|r couldn't read cooldowns: " .. tostring(err)) end
    C_Timer.NewTicker(30, Refresh)
    C_Timer.NewTicker(1.1, Pump)
    C_Timer.After(10, function() -- guild roster is ready by then
      QueueAll(true)
      if IsInGuild() and not InCombatLockdown() and not IsInInstance() then Send("H") end
    end)
    local ready = {} -- login message: My characters only
    for _, char in ipairs(Sorted(db.chars)) do
      for _, name in ipairs(IsMine(char) and Sorted(db.chars[char]) or {}) do
        if db.chars[char][name] <= time() then ready[#ready + 1] = char:match("^[^-]+") .. " " .. Label(name) end
      end
    end
    if #ready > 0 then print("|cffd0a0ffProfCD:|r ready: " .. table.concat(ready, ", ")) end
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    -- spellID can be a secret value in combat on Forever; pcall keeps it safe
    local ok, name = pcall(SpellName, spellID)
    if ok and type(name) == "string" and Tracked(name) then
      db.ids[name] = spellID -- remembered so later logins can read its cooldown
      C_Timer.After(0.5, function() -- the cooldown starts just after the cast event
        Record(name, SpellLeft(spellID) or DEFAULT_CD[name] or 86400)
      end)
    end
  elseif db then
    Check()
  end
end)

SLASH_PROFCD1 = "/profcd"
SLASH_PROFCD2 = "/mooncd"
SlashCmdList.PROFCD = function(msg)
  local cmd, arg = msg:match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()
  if cmd == "add" or cmd == "remove" then
    arg = arg:match("^[^%s%-]+") or "" -- "Sy Second" / "Sy-Second": the name is the first word
  end
  if (cmd == "add" or cmd == "remove") and arg ~= "" then
    -- use the saved spelling if we know the character, else "Name" capitalised like WoW does
    local key = arg:sub(1, 1):upper() .. arg:sub(2):lower()
    for char in pairs(db.chars) do if char:lower() == arg:lower() then key = char end end
    if cmd == "add" then
      if db.mine[key] or key:lower() == me:lower() then print("|cffd0a0ffProfCD:|r " .. key .. " is already on this account") return end
      db.linked[key] = true
      db.ignore[key] = nil
      print("|cffd0a0ffProfCD:|r added " .. key .. " to My characters; cooldowns arrive by guild sync")
      if not db.chars[key] and IsInGuild() then Send("H") end -- ask now instead of at next login
    else
      db.linked[key] = nil
      print("|cffd0a0ffProfCD:|r removed " .. key .. " from My characters")
    end
    Refresh()
  elseif cmd == "forget" and arg ~= "" then
    for char in pairs(db.chars) do
      if char:lower() == arg:lower() then
        db.chars[char] = nil
        db.mine[char] = nil
        db.linked[char] = nil
        db.ignore[char] = true -- so guildies passing it on don't bring it back
        print("|cffd0a0ffProfCD:|r forgot " .. char)
      end
    end
    Refresh()
  elseif cmd == "guild" then
    Toggle(true)
  elseif cmd == "sync" then
    QueueAll(true)
    if Send("H") then print("|cffd0a0ffProfCD:|r asked the guild for cooldowns") end
  elseif cmd == "pin" then
    SetPinned(not db.pinned)
  elseif cmd == "reset" then
    f:ClearAllPoints(); f:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
    box:ClearAllPoints(); box:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
    db.angle = nil; PlaceButton()
  elseif cmd == "minimap" then
    db.hideButton = not db.hideButton or nil
    btn:SetShown(not db.hideButton)
  elseif cmd == "help" then
    print("|cffd0a0ffProfCD:|r /profcd = open/close (My characters), /profcd guild = everyone in the guild, /profcd add <name> / remove <name> = put a character (e.g. an alt on another account) in My characters, /profcd sync = ask the guild again, /profcd forget <name>, /profcd pin = always-on box on/off, /profcd minimap = hide/show the minimap button, /profcd reset = move window, box + button back")
  else
    Toggle(false)
  end
end
