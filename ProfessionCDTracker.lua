-- ProfessionCDTracker: remembers when each character's profession cooldowns end (account-wide)
-- and lists them all in one small movable window. /profcd (or /mooncd) toggles it.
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

local f = CreateFrame("Frame", "ProfessionCDTrackerFrame", UIParent, "BackdropTemplate")
f:SetSize(200, 40)
f:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
f:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background",
  edgeFile = "Interface/Tooltips/UI-Tooltip-Border", edgeSize = 12,
  insets = { left = 3, right = 3, top = 3, bottom = 3 } })
f:SetBackdropColor(0, 0, 0, 0.75)
f:SetMovable(true); f:EnableMouse(true); f:SetClampedToScreen(true)
f:RegisterForDrag("LeftButton")
f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing(); s:SetUserPlaced(true) end)
local text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
text:SetPoint("TOPLEFT", 8, -8); text:SetJustifyH("LEFT")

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

local function Draw()
  local now = time()
  local lines = { "|cffd0a0ffProfession cooldowns|r" }
  local function Section(title, mine)
    local first = true
    for _, char in ipairs(Sorted(db.chars)) do
      if (db.mine[char] or false) == mine and next(db.chars[char]) then
        if first then lines[#lines + 1] = "|cff999999" .. title .. "|r"; first = false end
        lines[#lines + 1] = "|cffffd100" .. char:match("^[^-]+") .. "|r"
        for _, name in ipairs(Sorted(db.chars[char])) do
          lines[#lines + 1] = "   " .. Label(name) .. ":  " .. Fmt(db.chars[char][name] - now)
        end
      end
    end
  end
  Section("This account", true)
  Section("Guild", false)
  if #lines == 1 then lines[2] = "|cff999999No cooldown seen yet|r" end
  text:SetText(table.concat(lines, "\n"))
  f:SetSize(math.max(140, text:GetStringWidth() + 16), text:GetStringHeight() + 16)
end

-- A Lua error shows in the window instead of leaving it blank (WoW hides errors by default)
local function Refresh()
  local ok, err = pcall(Draw)
  if not ok then
    text:SetText("|cffff4040ProfCD error:|r\n" .. tostring(err))
    f:SetSize(math.max(140, text:GetStringWidth() + 16), text:GetStringHeight() + 16)
  end
end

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
    if db.hidden then f:Hide() end
    local ok, err = pcall(Check)
    Refresh()
    if not ok then print("|cffd0a0ffProfCD:|r couldn't read cooldowns: " .. tostring(err)) end
    C_Timer.NewTicker(30, Refresh)
    C_Timer.NewTicker(1.1, Pump)
    C_Timer.After(10, function() -- guild roster is ready by then
      QueueAll(true)
      if IsInGuild() and not InCombatLockdown() and not IsInInstance() then Send("H") end
    end)
    local ready = {}
    for _, char in ipairs(Sorted(db.chars)) do
      for _, name in ipairs(Sorted(db.chars[char])) do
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
  if cmd == "forget" and arg ~= "" then
    for char in pairs(db.chars) do
      if char:lower() == arg:lower() then
        db.chars[char] = nil
        db.mine[char] = nil
        db.ignore[char] = true -- so guildies passing it on don't bring it back
        print("|cffd0a0ffProfCD:|r forgot " .. char)
      end
    end
    Refresh()
  elseif cmd == "sync" then
    QueueAll(true)
    if Send("H") then print("|cffd0a0ffProfCD:|r asked the guild for cooldowns") end
  elseif cmd == "reset" then
    f:ClearAllPoints(); f:SetPoint("CENTER", UIParent, "CENTER", 0, 200); f:Show()
    db.hidden = nil
  else
    f:SetShown(not f:IsShown())
    db.hidden = not f:IsShown() or nil
    print("|cffd0a0ffProfCD:|r /profcd = show/hide, /profcd sync = ask the guild again, /profcd forget <name>, /profcd reset = move back to centre")
  end
end
