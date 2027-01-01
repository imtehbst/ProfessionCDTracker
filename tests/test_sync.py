# Self-check for ProfessionCDTracker: loads the addon in two fake WoW clients (real Lua via lupa)
# and checks login migration, recording, guild sync, hello replies and forget.
# Run: python tests/test_sync.py   (needs: pip install lupa)
import os, lupa

ADDON = open(os.path.join(os.path.dirname(__file__), "..", "ProfessionCDTracker.lua"), encoding="utf-8").read()

MOCK = r"""
NOW, CLOCK = 1000000, 500
function time() return NOW end
function GetTime() return CLOCK end
outbox, timers, tickers, events = {}, {}, {}, {}
local function obj()
  local o = {}
  return setmetatable(o, { __index = function(t, k) return function(self, ...)
    if k == "RegisterEvent" or k == "RegisterUnitEvent" then events[...] = true end
    if k == "SetScript" then local name, fn = ...; rawset(t, "_" .. name, fn) end
    if k == "CreateFontString" then local o = obj(); fontstrings[#fontstrings + 1] = o; fontstring = fontstring or o; return o end
    if k == "SetShown" then rawset(t, "shown", (...)) end
    if k == "Show" then rawset(t, "shown", true) end
    if k == "Hide" then rawset(t, "shown", false) end
    if k == "CreateTexture" then return obj() end
    if k == "SetText" then rawset(t, "text", ...) end
    if k == "GetStringWidth" or k == "GetStringHeight" then return 10 end
    if k == "IsShown" then return true end
    if k == "GetWidth" then return 140 end
    if k == "AddLine" then tip[#tip + 1] = ... end
  end end })
end
UIParent = obj()
frames, tip, UISpecialFrames, fontstrings = {}, {}, {}, {}
Minimap, GameTooltip = obj(), obj()
function CreateFrame(_, name) local o = obj(); if name then frames[name] = o end; frame = frame or o; return o end
Settings = {
  RegisterCanvasLayoutCategory = function(p, n) optionsPanel = p; return { GetID = function() return n end } end,
  RegisterAddOnCategory = function() end,
  OpenToCategory = function(id) openedOptions = id end,
}
function UnitName() return PLAYER end
function GetRealmName() return "Wild Growth" end
function GetNormalizedRealmName() return "WildGrowth" end
function IsInGuild() return true end
function InCombatLockdown() return false end
function IsInInstance() return false end
CD = {}      -- spellID -> {start, duration}
ITEMCD = {}  -- itemID -> {start, duration}
NAMES = { [18560] = "Mooncloth", [17187] = "Transmute: Arcanite", [999] = "Dedicated Study" }
C_Spell = {
  GetSpellCooldown = function(id) local c = CD[id] or {0, 0}; return { startTime = c[1], duration = c[2] } end,
  GetSpellName = function(id) return NAMES[id] end,
}
C_Container = { GetItemCooldown = function(id) local c = ITEMCD[id] or {0, 0}; return c[1], c[2], 1 end }
C_Timer = {
  After = function(_, fn) timers[#timers + 1] = fn end,
  NewTicker = function(s, fn)
    local t = { s = s, fn = fn }
    t.Cancel = function(self) self.s = math.huge end
    tickers[#tickers + 1] = t
    return t
  end,
}
C_ChatInfo = {
  RegisterAddonMessagePrefix = function() end,
  SendAddonMessage = function(prefix, text, chan) outbox[#outbox + 1] = { prefix, text, chan } end,
}
SlashCmdList = {}
sounds = 0
function PlaySound() sounds = sounds + 1 end
printed = {}
function print(...) printed[#printed + 1] = table.concat({ ... }, " ") end
function fire(ev, ...) frame._OnEvent(frame, ev, ...) end
function runTimers() local t = timers; timers = {}; for _, fn in ipairs(t) do fn() end end
function pump(n) for _ = 1, n or 50 do for _, t in ipairs(tickers) do if t.s < 2 then t.fn() end end end end
"""

def client(player, saved=None):
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(MOCK)
    lua.globals().PLAYER = player
    lua.execute(ADDON)
    if saved:
        lua.execute(saved)
    lua.execute('fire("PLAYER_LOGIN")')
    return lua

def deliver(src, dst, sender):
    out = src.eval("outbox")
    msgs = [(out[i][1], out[i][2], out[i][3]) for i in range(1, len(out) + 1)]
    src.execute("outbox = {}")
    for prefix, text, chan in msgs:
        dst.globals().fire("CHAT_MSG_ADDON", prefix, text, chan, sender)
    return msgs

# --- A logs in with Mooncloth already on cooldown: picked up at login
A = client("Styles", 'CD = { [18560] = { 500, 100000 } }')
assert A.eval('ProfessionCDTrackerDB.chars["Styles"].Mooncloth') == 1100000
assert A.eval('ProfessionCDTrackerDB.mine["Styles"]') is True

# --- duplicate rows seen in game: 1.3 saved "Sy-", 1.4 saved "Sy"; they merge into one "Sy"
D = client("Sy", 'ProfessionCDTrackerDB = { chars = { ["Sy-"] = { Mooncloth = 1300000 }, ["Sy"] = { Mooncloth = 1200000, ["Dedicated Study"] = 1080000 }, ["Pal-WildGrowth"] = { Mooncloth = 1010000 } }, mine = { ["Sy-"] = true, ["Sy"] = true }, ignore = { ["Gone-WildGrowth"] = true } }')
assert D.eval('ProfessionCDTrackerDB.chars["Sy-"]') is None
assert D.eval('ProfessionCDTrackerDB.chars["Sy"].Mooncloth') == 1300000
assert D.eval('ProfessionCDTrackerDB.chars["Sy"]["Dedicated Study"]') == 1080000
assert D.eval('ProfessionCDTrackerDB.chars["Pal-WildGrowth"].Mooncloth') == 1010000  # first name + surname: kept
assert D.eval('ProfessionCDTrackerDB.mine["Sy"]') is True and D.eval('ProfessionCDTrackerDB.ignore["Gone-WildGrowth"]') is True
assert D.eval("fontstring.text").count("Sy") == 1, D.eval("fontstring.text")

# the window shows its heading and A's cooldown
assert "My characters" in A.eval("fontstring.text") and "Mooncloth" in A.eval("fontstring.text")
assert A.eval('UISpecialFrames[1]') == "ProfessionCDTrackerFrame"  # Esc closes the window
# hovering the minimap button lists the same cooldowns in the tooltip
A.execute('frames.ProfessionCDTrackerMinimapButton._OnEnter(frames.ProfessionCDTrackerMinimapButton)')
tip = A.eval('table.concat(tip, " | ")')
assert "Profession cooldowns" in tip and "Styles" in tip and "Mooncloth" in tip, tip

# --- a blank realm name at login (seen in game: window came up empty) must not break it
for setup in ['GetNormalizedRealmName = function() return "" end',
              'GetNormalizedRealmName = nil; GetRealmName = function() return "" end']:
    X = lupa.LuaRuntime(unpack_returned_tuples=True); X.execute(MOCK); X.globals().PLAYER = "Solo"
    X.execute(setup); X.execute(ADDON); X.execute('fire("PLAYER_LOGIN")')
    X.execute('CD[18560] = { CLOCK, 1000 }; fire("SPELL_UPDATE_COOLDOWN"); runTimers()')
    t = X.eval("fontstring.text")
    assert "error" not in t and "Solo" in t and "Mooncloth" in t, t

# a secret value from the cooldown API is skipped, not a Lua error
S = client("Secret", 'C_Spell.GetSpellCooldown = function() return { startTime = setmetatable({}, { __lt = function() error("secret") end }), duration = 5 } end')
S.execute('fire("SPELL_UPDATE_COOLDOWN"); runTimers()')
assert "error" not in S.eval("fontstring.text")

B = client("Guildie")

# login: after 10 s both say hello and queue their own entries
A.execute("runTimers()"); B.execute("runTimers()")
a_hello = deliver(A, B, "Styles-WildGrowth")
assert ("ProfCD", "H", "GUILD") in a_hello, a_hello
deliver(B, A, "Guildie-WildGrowth")

# A pumps its queue: B learns A's Mooncloth as a guild entry with the same end time
A.execute("pump()")
deliver(A, B, "Styles-WildGrowth")
assert B.eval('ProfessionCDTrackerDB.chars["Styles"].Mooncloth') == 1100000
assert not B.eval('ProfessionCDTrackerDB.mine["Styles"]')
text = B.eval("frame and nil") or B.eval("nil")

# --- A casts a transmute: recorded by name, ID remembered, sent to the guild
A.execute("CD[17187] = { CLOCK, 86400 }")
A.execute('fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17187)')
A.execute("runTimers()")
assert A.eval('ProfessionCDTrackerDB.ids["Transmute: Arcanite"]') == 17187
assert A.eval('ProfessionCDTrackerDB.chars["Styles"]["Transmute: Arcanite"]') == 1000000 + 86400
A.execute("pump()")
deliver(A, B, "Styles-WildGrowth")
assert B.eval('ProfessionCDTrackerDB.chars["Styles"]["Transmute: Arcanite"]') == 1000000 + 86400

# Dedicated Study with no cooldown reported falls back to 23 h
A.execute('fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 999)'); A.execute("runTimers()")
assert A.eval('ProfessionCDTrackerDB.chars["Styles"]["Dedicated Study"]') == 1000000 + 23 * 3600

# Salt Shaker item cooldown is picked up on BAG_UPDATE_COOLDOWN
A.execute("ITEMCD[15846] = { CLOCK, 3 * 86400 }"); A.execute('fire("BAG_UPDATE_COOLDOWN"); runTimers()')
assert A.eval('ProfessionCDTrackerDB.chars["Styles"]["Salt Shaker"]') == 1000000 + 3 * 86400

# --- C logs in later with nothing: B (who has A's data) answers C's hello for A
C = client("Late")
C.execute("runTimers()")
deliver(C, B, "Late-WildGrowth")      # hello reaches B
B.execute("runTimers(); pump()")
deliver(B, C, "Guildie-WildGrowth")
assert C.eval('ProfessionCDTrackerDB.chars["Styles"].Mooncloth') == 1100000

# a guildie can't overwrite your own characters
B.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Styles;Mooncloth;5", "GUILD", "Guildie-WildGrowth")
A.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Styles;Mooncloth;5", "GUILD", "Guildie-WildGrowth")
assert A.eval('ProfessionCDTrackerDB.chars["Styles"].Mooncloth') == 1100000

# --- forget: removed and not brought back by gossip
C.execute('SlashCmdList.PROFCD("forget styles")')
assert C.eval('ProfessionCDTrackerDB.chars["Styles"]') is None
C.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Styles;Mooncloth;500", "GUILD", "Guildie-WildGrowth")
assert C.eval('ProfessionCDTrackerDB.chars["Styles"]') is None

# nothing is sent in combat
A.execute("InCombatLockdown = function() return true end; outbox = {}")
A.execute('SlashCmdList.PROFCD("sync")')  # the hello itself may go; the queue must wait
A.execute("outbox = {}; pump()")
assert A.eval("#outbox") == 0

# always-on box: off by default, /profcd pin and right-click toggle it, remembered across logins
assert not A.eval('ProfessionCDTrackerDB.pinned')
A.execute('SlashCmdList.PROFCD("pin")')
assert A.eval('ProfessionCDTrackerDB.pinned') is True and A.eval('frames.ProfessionCDTrackerBox.shown') is True
assert "Mooncloth" in A.eval('fontstrings[2].text')
A.execute('frames.ProfessionCDTrackerMinimapButton._OnClick(frames.ProfessionCDTrackerMinimapButton, "RightButton")')
assert not A.eval('ProfessionCDTrackerDB.pinned') and A.eval('frames.ProfessionCDTrackerBox.shown') is False
P = client("Pinner", 'ProfessionCDTrackerDB = { pinned = true }')
assert P.eval('frames.ProfessionCDTrackerBox.shown') is True

# --- /profcd add: an alt on another account goes in My characters, filled by guild sync
H = client("Hunter")
H.execute('SlashCmdList.PROFCD("add sy")')
assert H.eval('ProfessionCDTrackerDB.linked.Sy') is True
assert "waiting for guild sync" in H.eval('fontstrings[1].text')
H.execute('outbox = {}')
H.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Sy;Mooncloth;3600", "GUILD", "Sy-WildGrowth")
H.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Pal;Mooncloth;7200", "GUILD", "Pal-WildGrowth")
assert H.eval('ProfessionCDTrackerDB.chars.Sy.Mooncloth') == 1000000 + 3600
win, box = H.eval('fontstrings[1].text'), H.eval('fontstrings[2].text')
# guildies only in /profcd guild; window, box and tooltip show My characters
assert "Sy" in win and "Pal" not in win and "Guild" not in win, win
assert "Sy" in box and "Pal" not in box and "Guild" not in box, box
H.execute('tip = {}; frames.ProfessionCDTrackerMinimapButton._OnEnter(frames.ProfessionCDTrackerMinimapButton)')
t = H.eval('table.concat(tip, " | ")')
assert "Sy" in t and "Pal" not in t, t
H.execute('SlashCmdList.PROFCD("guild")')
win = H.eval('fontstrings[1].text')
assert win.index("My characters") < win.index("Sy") < win.index("Guild") < win.index("Pal"), win
H.execute('SlashCmdList.PROFCD("remove Sy")')
assert not H.eval('ProfessionCDTrackerDB.linked.Sy')
assert H.eval('fontstrings[1].text').index("Guild") < H.eval('fontstrings[1].text').index("Sy")  # still the guild view
H.execute('SlashCmdList.PROFCD("add Hunter")')  # own character: refused, not linked
assert not H.eval('ProfessionCDTrackerDB.linked.Hunter')

# "Sy second" (name + realm) is stored as Sy, and an old bad entry is fixed at login
N = client("Hunt")
N.execute('SlashCmdList.PROFCD("add sy second")')
assert N.eval('ProfessionCDTrackerDB.linked["Sy-Second"]') is True and N.eval('ProfessionCDTrackerDB.linked.Sy') is None
N2 = client("Hunt", 'ProfessionCDTrackerDB = { linked = { ["Sy second"] = true } }')  # 1.15/1.16 save
assert N2.eval('ProfessionCDTrackerDB.linked["Sy-Second"]') is True and N2.eval('ProfessionCDTrackerDB.linked["Sy second"]') is None
N2.execute('SlashCmdList.PROFCD("remove Sy-Second")')
assert N2.eval('next(ProfessionCDTrackerDB.linked)') is None

# --- Forever surnames: Sy First and Sy Second are different players
SF = client("Sy", 'UnitName = function() return "Sy", "First" end; ProfessionCDTrackerDB = { chars = { Sy = { Mooncloth = 1200000 } }, mine = { Sy = true } }')
assert SF.eval('ProfessionCDTrackerDB.chars["Sy-First"].Mooncloth') == 1200000  # 1.17 first-name save moves to the full name
assert SF.eval('ProfessionCDTrackerDB.chars.Sy') is None and SF.eval('ProfessionCDTrackerDB.mine["Sy-First"]') is True
SF.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Sy-Second;Mooncloth;3600", "GUILD", "Sy-Second")
assert SF.eval('ProfessionCDTrackerDB.chars["Sy-Second"].Mooncloth') == 1000000 + 3600
assert SF.eval('ProfessionCDTrackerDB.chars["Sy-First"].Mooncloth') == 1200000  # not overwritten by the other Sy
SF.execute('SlashCmdList.PROFCD("guild")')
w = SF.eval('fontstrings[1].text')
assert "Sy First" in w and "Sy Second" in w and w.index("Sy First") < w.index("Guild") < w.index("Sy Second"), w

# a hunter linked to "Sy" by first name (1.17) with an old first-name copy: the full name replaces it
HL = client("Hunter", 'ProfessionCDTrackerDB = { linked = { Sy = true }, chars = { Sy = { Mooncloth = 1050000 } } }')
HL.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Sy-Second;Mooncloth;90000", "GUILD", "Sy-Second")
assert HL.eval('ProfessionCDTrackerDB.chars.Sy') is None
assert HL.eval('ProfessionCDTrackerDB.chars["Sy-Second"].Mooncloth') == 1000000 + 90000
box = HL.eval('fontstrings[2].text')
assert box.count("Sy") == 1 and "Sy Second" in box and "waiting" not in box, box  # one row, under My characters

# login chat message lists only this account's ready cooldowns, not guildies'
L = client("Me", 'ProfessionCDTrackerDB = { chars = { Me = { Mooncloth = 10 }, Pal = { Mooncloth = 10 } }, mine = { Me = true } }')
msg = " ".join(L.eval('printed')[i] for i in range(1, len(L.eval('printed')) + 1))
assert "Me Mooncloth" in msg and "Pal" not in msg, msg

# options page is registered, /profcd options opens it, /profcd help lists every command
L.execute('SlashCmdList.PROFCD("options")')
assert L.eval('openedOptions') == "Profession CD Tracker"
L.execute('printed = {}; SlashCmdList.PROFCD("help")')
helptext = " ".join(L.eval('printed')[i] for i in range(1, len(L.eval('printed')) + 1))
assert "/profcd add <name>" in helptext and "/profcd options" in helptext, helptext
L.execute('optionsPanel._OnShow()')  # checkboxes read the saved settings without erroring

# --- timer wrap (seen in game: Friend Mag's Mooncloth showed 49d 16h)
# a cooldown started before the PC rebooted comes back with start one wrap (2^32 ms) ahead of GetTime()
W = client("Mag", 'CD = { [18560] = { 500 - 1000 + 2^32/1000, 4 * 86400 } }')  # really cast 1000 s ago
assert W.eval('ProfessionCDTrackerDB.chars["Mag"].Mooncloth') == 1000000 - 1000 + 4 * 86400
# a guildie still on 1.19 sends the bad 49d value: ignored, and an old saved 49d entry is dropped at login
G = client("Me", 'ProfessionCDTrackerDB = { chars = { Mag = { Mooncloth = 1000000 + 49 * 86400 } } }')
assert G.eval('(ProfessionCDTrackerDB.chars.Mag or {}).Mooncloth') is None
G.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Mooncloth;%d" % (49 * 86400), "GUILD", "Mag")
assert G.eval('(ProfessionCDTrackerDB.chars.Mag or {}).Mooncloth') is None
G.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Mooncloth;%d" % (3 * 86400), "GUILD", "Mag")
assert G.eval('ProfessionCDTrackerDB.chars.Mag.Mooncloth') == 1000000 + 3 * 86400

# --- a lost update (seen in game: hunter showed Sy's Dedicated Study READY, Sy showed 18h)
# Sy's send is dropped; the 10-minute repeat sends it again and the hunter catches up
SY = client("Sy", 'UnitName = function() return "Sy", "Second" end')
HU = client("Hunter", 'ProfessionCDTrackerDB = { linked = { Sy = true }, chars = { ["Sy-Second"] = { ["Dedicated Study"] = 999000 } } }')
SY.execute('CD[999] = { CLOCK, 23 * 3600 }; fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 999); runTimers(); pump()')
assert SY.eval('#outbox') > 0
SY.execute('outbox = {}')  # lost
SY.execute('for _, t in ipairs(tickers) do if t.s == 600 then t.fn() end end; pump()')
deliver(SY, HU, "Sy-Second")
assert HU.eval('ProfessionCDTrackerDB.chars["Sy-Second"]["Dedicated Study"]') == 1000000 + 23 * 3600

# /profcd sync says why it waits; a refused send (result code, no error) is reported, not "asked"
# inside an instance it still sends (seen in game: Sy in a dungeon held its update for hours)
SY.execute('printed = {}; outbox = {}; IsInInstance = function() return true end; SlashCmdList.PROFCD("sync"); pump()')
assert "sending" in SY.eval('printed[1]'), SY.eval('printed[1]')
deliver(SY, HU, "Sy-Second")
assert HU.eval('ProfessionCDTrackerDB.chars["Sy-Second"]["Dedicated Study"]') == 1000000 + 23 * 3600
SY.execute('printed = {}; real = C_ChatInfo.SendAddonMessage; C_ChatInfo.SendAddonMessage = function() return 3 end; SlashCmdList.PROFCD("sync")')
assert "refused" in SY.eval('printed[1]'), SY.eval('printed[1]')
SY.execute('printed = {}; SlashCmdList.PROFCD("debug"); SlashCmdList.PROFCD("sync")')
assert any("FAILED 3" in SY.eval('printed')[i] for i in range(1, len(SY.eval('printed')) + 1))
# a refused cooldown stays queued and goes out once the game accepts again
SY.execute('pump(5); C_ChatInfo.SendAddonMessage = real; outbox = {}; pump()')
assert any("Dedicated Study" in SY.eval('outbox')[i][2] for i in range(1, len(SY.eval('outbox')) + 1))

# --- /profcd clear (seen in game: Dedicated Study talent dropped, addon still said READY)
SY.execute('ProfessionCDTrackerDB.debug = nil; outbox = {}; printed = {}; SlashCmdList.PROFCD("clear dedicated study")')
assert SY.eval('ProfessionCDTrackerDB.chars["Sy-Second"]["Dedicated Study"]') is None
assert SY.eval('ProfessionCDTrackerDB.ids["Dedicated Study"]') is None
assert "cleared" in SY.eval('printed[1]'), SY.eval('printed[1]')
deliver(SY, HU, "Sy-Second")  # the X message removes it on the other account too
assert HU.eval('ProfessionCDTrackerDB.chars["Sy-Second"]["Dedicated Study"]') is None
SY.execute('for _, t in ipairs(tickers) do if t.s == 600 then t.fn() end end; pump()')
assert not any("Dedicated Study" in SY.eval('outbox')[i][2] for i in range(1, len(SY.eval('outbox')) + 1))
SY.execute('printed = {}; SlashCmdList.PROFCD("clear nonsense")')
assert "no cooldown" in SY.eval('printed[1]')

# --- 1.25 command menu: left-click the minimap button, every command is a labelled button
M = client("Styles", 'CD = { [18560] = { 500, 100000 } }')
M.execute('''
frames.ProfessionCDTrackerMenu.IsShown = function() return false end
function labels() local t = {}; for i = 1, 30 do local b = frames["ProfessionCDTrackerMenuButton" .. i]; if b and b.text then t[#t + 1] = b.text end end; return table.concat(t, " | ") end
function press(label) for i = 1, 30 do local b = frames["ProfessionCDTrackerMenuButton" .. i]; if b and b.text == label then b._OnClick(b); return true end end; error("no button " .. label .. " in " .. labels()) end
frames.ProfessionCDTrackerMinimapButton._OnClick(frames.ProfessionCDTrackerMinimapButton, "LeftButton")
''')
main = M.eval('labels()')
for want in ["Show my cooldowns", "Show the guild's cooldowns", "Ask the guild to sync now",
             "Show the always-on box", "Add a character...", "Clear a cooldown...", "Open options"]:
    assert want in main, main
M.execute('press("Clear a cooldown..."); printed = {}')
assert "Clear Mooncloth" in M.eval('labels()') and "< Back" in M.eval('labels()'), M.eval('labels()')
M.execute('press("Clear Mooncloth")')
assert M.eval('ProfessionCDTrackerDB.chars["Styles"].Mooncloth') is None
assert "cleared" in M.eval('printed[1]'), M.eval('printed[1]')
# a page with nothing to pick says so, and Back returns to the main list
M.execute('frames.ProfessionCDTrackerMinimapButton._OnClick(frames.ProfessionCDTrackerMinimapButton, "LeftButton"); press("Remove a character...")')
assert "Nobody added yet" in M.eval('labels()')
M.execute('press("< Back")')
assert "Show my cooldowns" in M.eval('labels()')
# 1.29: the menu can be dragged; it reopens there, and Reset positions puts it back in the middle
M.execute('local m = frames.ProfessionCDTrackerMenu; m.GetPoint = function() return "TOPLEFT", UIParent, "BOTTOMLEFT", 50, 600 end; m._OnDragStop(m)')
assert M.eval('ProfessionCDTrackerDB.menuPoint[4]') == 600
M.execute('SlashCmdList.PROFCD("reset")')
assert M.eval('ProfessionCDTrackerDB.menuPoint') is None
# right-click still turns the always-on box on
M.execute('frames.ProfessionCDTrackerMinimapButton._OnClick(frames.ProfessionCDTrackerMinimapButton, "RightButton")')
assert M.eval('ProfessionCDTrackerDB.pinned') is True

# --- 1.26 ready popup: one of My characters' cooldowns comes up -> big icon + sound, once
saved = 'ProfessionCDTrackerDB = { chars = { Me = { Mooncloth = 10, ["Salt Shaker"] = 1000000 + 60 }, Pal = { Mooncloth = 10 } }, mine = { Me = true } }'
R = client("Me", saved)
pop = 'frames.ProfessionCDTrackerPopup'
assert not R.eval(pop + '.shown')
R.execute('runTimers()')  # 5 s after login
POPTEXT = 'function poptext() for _, f in ipairs(fontstrings) do if type(rawget(f, "text")) == "string" and f.text:find("ready!") then return f.text end end end'
for c in (R,): c.execute(POPTEXT)
txt = R.eval('poptext()')
assert R.eval(pop + '.shown') is True and R.eval('sounds') == 1
assert "Me: Mooncloth" in txt and "Pal" not in txt and "Salt Shaker" not in txt, txt  # guildie and not-yet-ready left out
R.execute(pop + '._OnClick(' + pop + ')')
assert R.eval(pop + '.shown') is False
def tick(c): c.execute('for _, t in ipairs(tickers) do if t.s == 30 then t.fn() end end')
tick(R)
assert R.eval(pop + '.shown') is False and R.eval('sounds') == 1  # not again for the same cooldown
R.execute('NOW = NOW + 120'); tick(R)  # Salt Shaker comes up
assert R.eval(pop + '.shown') is True and R.eval('sounds') == 2
assert "Salt Shaker" in R.eval('poptext()') and "Mooncloth" not in R.eval('poptext()'), R.eval('poptext()')
# mid-fight it waits, and shows once when the fight ends
R.execute(pop + '._OnClick(' + pop + '); fighting = true; InCombatLockdown = function() return fighting end')
R.execute('ProfessionCDTrackerDB.chars.Me.Mooncloth = NOW + 30; NOW = NOW + 60'); tick(R); tick(R)
assert R.eval(pop + '.shown') is False and R.eval('sounds') == 2
R.execute('fighting = false; fire("PLAYER_REGEN_ENABLED")')
assert R.eval(pop + '.shown') is True and R.eval('sounds') == 3 and "Mooncloth" in R.eval('poptext()')
R.execute(pop + '._OnClick(' + pop + '); fire("PLAYER_REGEN_ENABLED")'); tick(R)
assert R.eval(pop + '.shown') is False and R.eval('sounds') == 3
# next login with the same save: already shown, no popup
R2 = client("Me", 'ProfessionCDTrackerDB = { chars = { Me = { Mooncloth = 10 } }, mine = { Me = true }, alerted = { ["Me;Mooncloth"] = 10 } }')
R2.execute('runTimers()')
assert not R2.eval(pop + '.shown')
# a new Mooncloth cast that comes up later pops again
R2.execute('ProfessionCDTrackerDB.chars.Me.Mooncloth = NOW + 30; NOW = NOW + 60'); tick(R2)
assert R2.eval(pop + '.shown') is True
# switched off in options: nothing; /profcd test shows it anyway
R3 = client("Me", saved.replace('mine = { Me = true }', 'mine = { Me = true }, noPopup = true'))
R3.execute('runTimers()'); tick(R3)
assert not R3.eval(pop + '.shown') and R3.eval('sounds') == 0
R3.execute('SlashCmdList.PROFCD("test")')
assert R3.eval(pop + '.shown') is True

# --- 1.30 a dropped talent clears itself (seen in game twice: Mag Mag's Dedicated Study stayed READY)
saved = 'ProfessionCDTrackerDB = { chars = { Mag = { ["Dedicated Study"] = 10, Mooncloth = 10 } }, mine = { Mag = true }, ids = { ["Dedicated Study"] = 999 } }'
MAG = client("Mag", saved + '; KNOWN = { [999] = true }; function IsPlayerSpell(id) return KNOWN[id] == true end')
OTHER = client("Pal", 'ProfessionCDTrackerDB = { chars = { Mag = { ["Dedicated Study"] = 10, Mooncloth = 10 } } }')
MAG.execute('runTimers(); fire("SPELLS_CHANGED"); runTimers()')
assert MAG.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') == 10  # still known: kept
MAG.execute('outbox = {}; KNOWN[999] = nil; fire("SPELLS_CHANGED"); fire("SPELLS_CHANGED"); runTimers(); pump()')
assert MAG.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
assert MAG.eval('ProfessionCDTrackerDB.chars.Mag.Mooncloth') == 10  # recipe: never auto-cleared
assert MAG.eval('ProfessionCDTrackerDB.ids["Dedicated Study"]') == 999  # alts on this account still read it
assert any("no longer has" in MAG.eval('printed')[i] for i in range(1, len(MAG.eval('printed')) + 1))
deliver(MAG, OTHER, "Mag")
assert OTHER.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
assert OTHER.eval('ProfessionCDTrackerDB.chars.Mag.Mooncloth') == 10
# without a spell API answer nothing is cleared (other tests' clients have no IsPlayerSpell)

# --- 1.31 seen in game: Sy dropped Dedicated Study but the game still reports its old cooldown,
# so the cooldown reader put it straight back after the auto-clear removed it
MAG.execute('outbox = {}; CD[999] = { GetTime(), 86400 }; fire("SPELL_UPDATE_COOLDOWN"); runTimers(); pump()')
assert MAG.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
assert not any("Dedicated Study" in MAG.eval('outbox')[i] for i in range(1, len(MAG.eval('outbox')) + 1))
# relearned: the running cooldown is read again
MAG.execute('KNOWN[999] = true; fire("SPELL_UPDATE_COOLDOWN"); runTimers()')
assert MAG.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is not None

print("ProfessionCDTracker self-check: all passed")

# --- 1.33: lighter on the client and on guild traffic
# cooldown events in combat (every global cooldown) read nothing until combat ends
Q = client("Quiet")
Q.execute('runTimers(); timers = {}; InCombatLockdown = function() return true end')
Q.execute('CD[18560] = { CLOCK, 1000 }; for _ = 1, 20 do fire("SPELL_UPDATE_COOLDOWN") end')
assert Q.eval('#timers') == 0 and Q.eval('ProfessionCDTrackerDB.chars.Quiet') is None
Q.execute('InCombatLockdown = function() return false end; fire("PLAYER_REGEN_ENABLED")')
assert Q.eval('#timers') == 1  # one read for the whole fight
Q.execute('runTimers()')
assert Q.eval('ProfessionCDTrackerDB.chars.Quiet.Mooncloth') is not None
# out of combat, a burst of events is one read
Q.execute('for _ = 1, 20 do fire("SPELL_UPDATE_COOLDOWN") end')
assert Q.eval('#timers') == 1
Q.execute('runTimers()')
# the send timer stops once the queue is empty
Q.execute('pump()')
assert not any(Q.eval('tickers')[i].s < 2 for i in range(1, len(Q.eval('tickers')) + 1))
# a closed window and box are not redrawn
Q.execute('frames.ProfessionCDTrackerFrame.IsShown = function() return false end; frames.ProfessionCDTrackerBox.IsShown = function() return false end; fontstrings[1].text = "untouched"')
Q.execute('for _, t in ipairs(tickers) do if t.s == 30 then t.fn() end end')
assert Q.eval('fontstrings[1].text') == "untouched"

# a hello is answered with own characters first; another player's cooldown that its owner
# (or anyone) already sent after the hello isn't sent again
G1 = client("Gone", 'CD = { [18560] = { 500, 100000 } }')
G2 = client("Here", 'ProfessionCDTrackerDB = { chars = { Gone = { Mooncloth = 1100000 }, Online = { Mooncloth = 1050000 } } }; CD = { [18560] = { 500, 50000 } }')
G2.execute('runTimers(); pump(); outbox = {}')
G2.globals().fire("CHAT_MSG_ADDON", "ProfCD", "H", "GUILD", "New")
G2.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Online;Mooncloth;50000", "GUILD", "Online")  # Online answers for itself
G2.execute('runTimers(); pump()')
sent = [G2.eval('outbox')[i][2] for i in range(1, len(G2.eval('outbox')) + 1)]
assert sent[0].startswith("D;Here;"), sent
assert any(m.startswith("D;Gone;") for m in sent), sent
assert not any(m.startswith("D;Online;") for m in sent), sent

print("1.33 checks: all passed")

# --- 1.34 seen in game: Mag Mag's Dedicated Study READY for days, though Mag no longer has it
def msgs(c): o = c.eval('outbox'); return [o[i][2] for i in range(1, len(o) + 1)]
# a guildie offline for the X keeps the old copy and passes it on: the cleared one stays gone
P1 = client("Pal", 'ProfessionCDTrackerDB = { chars = { Mag = { ["Dedicated Study"] = 900000, Mooncloth = 1100000 } } }')
P1.globals().fire("CHAT_MSG_ADDON", "ProfCD", "X;Mag;Dedicated Study", "GUILD", "Mag")
assert P1.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
P1.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;-100000", "GUILD", "Late")
assert P1.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
# ...and remembered across a relog
P1b = client("Pal", 'ProfessionCDTrackerDB = { chars = {}, gone = { ["Mag;Dedicated Study"] = 1000000 } }')
P1b.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;-100000", "GUILD", "Late")
assert P1b.eval('ProfessionCDTrackerDB.chars.Mag') is None or P1b.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
# a real new use (later end time) comes through
P1.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;80000", "GUILD", "Mag")
assert P1.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') == 1080000
assert P1.eval('ProfessionCDTrackerDB.gone["Mag;Dedicated Study"]') is None

# the owner answers a stale copy with X when the game says the talent is gone, even with no saved ID
OWN = client("Mag", 'ProfessionCDTrackerDB = { chars = {}, mine = { Mag = true } }; function IsPlayerSpell(id) return false end')
OWN.execute('runTimers(); pump(); outbox = {}')
OWN.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;-100000", "GUILD", "Pal")
OWN.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;-100000", "GUILD", "Bnt")
assert msgs(OWN) == ["X;Mag;Dedicated Study"], msgs(OWN)  # once, not per copy
# recipes are never contradicted (another PC may know a newer cast), nor talents the game can't vouch for
OWN.execute('outbox = {}')
OWN.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Mooncloth;5000", "GUILD", "Pal")
assert msgs(OWN) == [], msgs(OWN)
OWN2 = client("Mag", 'ProfessionCDTrackerDB = { chars = {}, mine = { Mag = true } }')
OWN2.execute('runTimers(); pump(); outbox = {}')
OWN2.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;-100000", "GUILD", "Pal")
assert msgs(OWN2) == [], msgs(OWN2)
# with no saved ID, the auto-clear still finds the dropped talent by its known ID
OWN3 = client("Mag", 'ProfessionCDTrackerDB = { chars = { Mag = { ["Dedicated Study"] = 900000 } }, mine = { Mag = true } }; function IsPlayerSpell(id) return false end')
OWN3.execute('runTimers()')
assert OWN3.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
assert "X;Mag;Dedicated Study" in msgs(OWN3), msgs(OWN3)

# clearing someone else's stale cooldown by hand: here only, gossip can't bring it back
V = client("Styles", 'ProfessionCDTrackerDB = { chars = { ["Mag-Mag"] = { ["Dedicated Study"] = 900000, Mooncloth = 1100000 }, ["Mag-One"] = { Mooncloth = 1000000 } } }')
V.execute('runTimers(); pump(); outbox = {}; printed = {}; SlashCmdList.PROFCD("clear mag mag dedicated study")')
assert V.eval('ProfessionCDTrackerDB.chars["Mag-Mag"]["Dedicated Study"]') is None
assert V.eval('ProfessionCDTrackerDB.chars["Mag-Mag"].Mooncloth') == 1100000
assert "cleared Dedicated Study from Mag Mag" in V.eval('printed[1]'), V.eval('printed[1]')
assert msgs(V) == []  # not the owner: nothing sent
V.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag-Mag;Dedicated Study;-100000", "GUILD", "Late")
assert V.eval('ProfessionCDTrackerDB.chars["Mag-Mag"]["Dedicated Study"]') is None
V.execute('printed = {}; SlashCmdList.PROFCD("clear Mag-One Arcanite")')
assert "Mag One has no cooldown called Arcanite" in V.eval('printed[1]'), V.eval('printed[1]')
# the menu reaches it too: Clear a cooldown... > Another character... > Mag Mag > Clear Mooncloth
V.execute('''
frames.ProfessionCDTrackerMenu.IsShown = function() return false end
function labels() local t = {}; for i = 1, 30 do local b = frames["ProfessionCDTrackerMenuButton" .. i]; if b and b.text and b.shown ~= false then t[#t + 1] = b.text end end; return table.concat(t, " | ") end
function press(label) for i = 1, 30 do local b = frames["ProfessionCDTrackerMenuButton" .. i]; if b and b.text == label and b.shown ~= false then b._OnClick(b); return true end end; error("no button " .. label .. " in " .. labels()) end
frames.ProfessionCDTrackerMinimapButton._OnClick(frames.ProfessionCDTrackerMinimapButton, "LeftButton")
press("Clear a cooldown..."); press("Another character..."); press("Mag Mag"); press("Clear Mooncloth")
''')
assert V.eval('ProfessionCDTrackerDB.chars["Mag-Mag"].Mooncloth') is None

# the page says who loses it: only you for a guildie, the guild as well for your own alt (it does get told)
for owner, want in (("", "here only"), ("mine = { [\"Mag-Mag\"] = true }, ", "tells the guild")):
    V = client("Styles", 'ProfessionCDTrackerDB = { ' + owner + 'chars = { ["Mag-Mag"] = { Mooncloth = 1100000 } } }')
    V.execute('''
frames.ProfessionCDTrackerMenu.IsShown = function() return false end
function press(label) for i = 1, 30 do local b = frames["ProfessionCDTrackerMenuButton" .. i]; if b and b.text == label and b.shown ~= false then b._OnClick(b); return true end end; error("no button " .. label) end
frames.ProfessionCDTrackerMinimapButton._OnClick(frames.ProfessionCDTrackerMinimapButton, "LeftButton")
press("Clear a cooldown..."); press("Another character..."); press("Mag Mag")
''')
    said = [t.text for t in V.eval("fontstrings").values() if isinstance(t.text, str) and "Removes it" in t.text]
    assert len(said) == 1 and want in said[0], (owner, said)

print("1.34 checks: all passed")

# --- 1.35: less work per cast and per sync message
C = client("Caster")
C.execute('runTimers(); timers = {}; InCombatLockdown = function() return true end')
C.execute('for _ = 1, 20 do fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17187) end')
assert C.eval('#timers') == 0  # casts in combat are skipped outright
C.execute('InCombatLockdown = function() return false end; fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17187); runTimers()')
assert C.eval('ProfessionCDTrackerDB.chars.Caster["Transmute: Arcanite"]') is not None  # out of combat it still records
# debug off: sends and receives print nothing; debug on: they do
C.execute('printed = {}; pump()')
C.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Other;Mooncloth;5000", "GUILD", "Other")
assert C.eval('#printed') == 0
C.execute('ProfessionCDTrackerDB.debug = true')
C.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Other2;Mooncloth;5000", "GUILD", "Other2")
assert C.eval('#printed') == 1

# a guild message with WoW escape codes ("|c", "|T", "|H") is ignored, so it can't put them in the list
C.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;|cffff0000Evil|r;Mooncloth;5000", "GUILD", "Evil")
C.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;Evil2;|TInterface\\Icons\\x:0|t;5000", "GUILD", "Evil2")
assert C.eval('ProfessionCDTrackerDB.chars["|cffff0000Evil|r"]') is None
assert C.eval('ProfessionCDTrackerDB.chars.Evil2') is None

print("1.35 checks: all passed")

# --- 1.36 checks: bad or foreign guild messages are dropped, edge values are kept
W = client("Watcher")
def guild(text, sender="Zed-WildGrowth", prefix="ProfCD", chan="GUILD"):
    W.globals().fire("CHAT_MSG_ADDON", prefix, text, chan, sender)
# not a number, empty, or too big a time left (over 7 days) are ignored
guild("D;Bad1;Mooncloth;abc")
guild("D;Bad2;Mooncloth;")
guild("D;Bad3;Mooncloth;%d" % (8 * 86400))
# too long READY (over MAX_AGE, 30 days) is ignored too
guild("D;Bad4;Mooncloth;-%d" % (30 * 86400 + 1))
# a truncated X or a message with extra fields is ignored and does not error
guild("X;OnlyName")
guild("D;Bad5;Mooncloth;5;extra")
assert W.eval('ProfessionCDTrackerDB.chars.Bad1') is None
assert W.eval('ProfessionCDTrackerDB.chars.Bad2') is None
assert W.eval('ProfessionCDTrackerDB.chars.Bad3') is None
assert W.eval('ProfessionCDTrackerDB.chars.Bad4') is None
assert W.eval('ProfessionCDTrackerDB.chars.Bad5') is None
# another addon's prefix, a whisper, or a message from ourselves is not taken
guild("D;Other1;Mooncloth;5000", prefix="SomeOtherAddon")
guild("D;Other2;Mooncloth;5000", chan="WHISPER")
guild("D;Other3;Mooncloth;5000", sender="Watcher")
assert W.eval('ProfessionCDTrackerDB.chars.Other1') is None
assert W.eval('ProfessionCDTrackerDB.chars.Other2') is None
assert W.eval('ProfessionCDTrackerDB.chars.Other3') is None
# the exact limits are kept: 7 days left, and READY for 30 days minus a second
guild("D;Edge1;Mooncloth;%d" % (7 * 86400))
guild("D;Edge2;Mooncloth;-%d" % (30 * 86400 - 1))
assert W.eval('ProfessionCDTrackerDB.chars.Edge1.Mooncloth') == 1000000 + 7 * 86400
assert W.eval('ProfessionCDTrackerDB.chars.Edge2.Mooncloth') == 1000000 - (30 * 86400 - 1)
# a time left of zero (ready right now) is kept
guild("D;Edge3;Mooncloth;0")
assert W.eval('ProfessionCDTrackerDB.chars.Edge3.Mooncloth') == 1000000

print("1.36 checks: all passed")

# --- login hello in combat: held back, then sent once when the fight ends
L = client("Fighter", 'InCombatLockdown = function() return true end')
hellos = 'local n = 0; for _, m in ipairs(outbox) do if m[2] == "H" then n = n + 1 end end; return n'
L.execute('runTimers()')
assert L.execute(hellos) == 0
L.execute('InCombatLockdown = function() return false end; fire("PLAYER_REGEN_ENABLED")')
assert L.execute(hellos) == 1
L.execute('fire("PLAYER_REGEN_ENABLED")')  # later fights don't say it again
assert L.execute(hellos) == 1
# not in a guild: nothing is sent after the fight
L = client("Loner", 'InCombatLockdown = function() return true end; IsInGuild = function() return false end')
L.execute('runTimers(); InCombatLockdown = function() return false end; fire("PLAYER_REGEN_ENABLED")')
assert L.execute(hellos) == 0

# Each check below runs on its own, so on older code every broken one is named, not just the first.
failed = []
def check(fn):
    try: fn()
    except AssertionError as e: failed.append("%s %s" % (fn.__name__, e))

# mode: what the game answers to a send. nil / true / 0 = sent, false / 3 / an error = refused
GAME = """real = C_ChatInfo.SendAddonMessage; tries = 0; fighting = false; guilded = true
C_ChatInfo.SendAddonMessage = function(p, text, c)
  if text == "H" then tries = tries + 1 end
  if mode == "error" then error("blocked") end
  if mode == nil or mode == true or mode == 0 then real(p, text, c) end
  return mode
end
InCombatLockdown = function() return fighting end; IsInGuild = function() return guilded end; """
def game(mode, player="Refused", extra=""):
    return client(player, GAME + "mode = " + mode + "; " + extra)
def said(L, n, why=""): assert L.execute(hellos) == n, (why, "hellos", L.execute(hellos), "want", n)
def rounds(L, n=1): L.execute("for _ = 1, %d do runTimers() end" % n)

@check
def refused_hello_is_said_again():
    for no in ("3", "false", '"error"'):
        for yes in ("nil", "true", "0"):
            L = game(no); rounds(L, 2); said(L, 0, no)
            L.execute("mode = " + yes); rounds(L, 4); said(L, 1, (no, yes))
@check
def refused_for_good_tries_once_a_round():  # one timer: one try per 30 s, however often it is asked for
    L = game("3"); rounds(L)
    L.execute('for i = 1, 5 do SlashCmdList.PROFCD("add New" .. i) end; tries = 0'); rounds(L, 20)
    assert L.eval("tries") == 20, L.eval("tries")
@check
def refused_then_a_fight():
    L = game("3"); rounds(L)
    L.execute("fighting = true; mode = 0"); rounds(L, 3); said(L, 0, "in combat")
    L.execute('fighting = false; fire("PLAYER_REGEN_ENABLED")'); said(L, 1, "after")
    L.execute('fire("PLAYER_REGEN_ENABLED")'); rounds(L, 3); said(L, 1, "later")
@check
def retry_is_dropped_once_another_hello_went_out():
    for other in ('SlashCmdList.PROFCD("add Sy")', 'SlashCmdList.PROFCD("sync")',
                  'fighting = true; SlashCmdList.PROFCD("add Sy"); fighting = false; fire("PLAYER_REGEN_ENABLED")'):
        L = game("3"); rounds(L)
        L.execute("mode = 0; " + other); said(L, 1, other)
        rounds(L, 3); said(L, 1, "twice: " + other)
@check
def guild_left_or_joined_while_waiting():
    L = game("3"); rounds(L)
    L.execute("guilded = false; mode = 0; tries = 0"); rounds(L, 3)
    assert L.eval("tries") == 0, "tried without a guild"
    L = game("3"); rounds(L)
    L.execute("guilded = false; guilded = true; mode = 0"); rounds(L, 3); said(L, 1, "new guild")
@check
def add_in_combat_waits():
    L = game("0"); rounds(L)
    L.execute('outbox = {}; fighting = true; SlashCmdList.PROFCD("add Sy"); SlashCmdList.PROFCD("add Pal")'); said(L, 0)
    L.execute('fighting = false; fire("PLAYER_REGEN_ENABLED")'); said(L, 1)

# "I no longer have that talent": one that couldn't go out is said at the next old copy, then never again
OLDCOPY = 'fire("CHAT_MSG_ADDON", "ProfCD", "D;Mag;Dedicated Study;-100000", "GUILD", "Pal"); '
def mag():
    L = game("0", "Mag", 'ProfessionCDTrackerDB = { chars = {}, mine = { Mag = true } }; function IsPlayerSpell(id) return false end')
    L.execute("runTimers(); pump(); outbox = {}")
    return L
@check
def talent_reply_waits_out_combat():
    L = mag(); L.execute("fighting = true; " + OLDCOPY); assert msgs(L) == [], msgs(L)
    L.execute("fighting = false; " + OLDCOPY * 2); assert msgs(L) == ["X;Mag;Dedicated Study"], msgs(L)
@check
def refused_talent_reply_is_said_later():
    L = mag(); L.execute("mode = 3; " + OLDCOPY + "mode = 0; " + OLDCOPY * 2)
    assert msgs(L) == ["X;Mag;Dedicated Study"], msgs(L)
@check
def two_talents_dropped_in_one_fight():
    L = game("0", "Mag", 'known = true; function IsPlayerSpell() return known end; ProfessionCDTrackerDB = { chars = { Mag = '
        '{ ["Dedicated Study"] = 1050000, ["Other Study"] = 1050000 } }, ids = { ["Other Study"] = 1234 }, mine = { Mag = true } }')
    L.execute('runTimers(); pump(); outbox = {}; known = false; fighting = true; fire("SPELLS_CHANGED"); fire("SPELLS_CHANGED"); runTimers(); pump()')
    assert msgs(L) == [], msgs(L)
    L.execute('fighting = false; fire("PLAYER_REGEN_ENABLED"); pump()')
    assert sorted(msgs(L)) == ["X;Mag;Dedicated Study", "X;Mag;Other Study"], msgs(L)

assert not failed, "\n".join([""] + failed)
print("login hello checks: all passed")

# --- after tools/merge_accounts.py both accounts' characters are "mine" on both: guild news about
# the ones not being played still gets in (it was ignored, so an old READY stayed)
DS = "Dedicated Study"
def merged(extra="", me="Hunter"):
    c = client(me, 'ProfessionCDTrackerDB = { chars = { Hunter = { Mooncloth = 1200000 }, ["Sy-Second"] = '
        '{ Mooncloth = 900000, ["Dedicated Study"] = 1050000 } }, mine = { Hunter = true, ["Sy-Second"] = true } }; ' + extra)
    c.execute(POPTEXT + '; runTimers(); pump(); outbox = {}')
    return c
def say(c, text, sender): c.globals().fire("CHAT_MSG_ADDON", "ProfCD", text, "GUILD", sender)
def cd(c, name, char="Sy-Second"): return c.eval('ProfessionCDTrackerDB.chars["%s"]["%s"]' % (char, name))

T = merged()
assert T.eval('sounds') == 1  # the old READY popped at login
say(T, "D;Sy-Second;Mooncloth;5000", "Sy-Second")  # used on the other account
assert cd(T, "Mooncloth") == 1005000
T.execute('pump()')
assert msgs(T) == [], msgs(T)  # taking it in sends nothing: no echo
tick(T); assert T.eval('sounds') == 1  # not ready yet
T.execute('NOW = NOW + 5001'); tick(T); tick(T)
assert T.eval('sounds') == 2 and "Sy Second: Mooncloth" in T.eval('poptext()')  # ready again: pops once
# a guildie passing it on works as well (the other account may be offline by now)
T = merged(); say(T, "D;Sy-Second;Mooncloth;5000", "Pal"); assert cd(T, "Mooncloth") == 1005000

# older, equal or clock-shifted copies change nothing, and don't pop READY again
T = merged()
for left in (-200000, -100000, -100000 + 1800): say(T, "D;Sy-Second;Mooncloth;%d" % left, "Pal")
for left in (-5, 100, 49000, 50000, 50000 + 1800): say(T, "D;Sy-Second;Dedicated Study;%d" % left, "Pal")
tick(T)
assert cd(T, "Mooncloth") == 900000 and cd(T, DS) == 1050000 and T.eval('sounds') == 1
# nor does an older copy stop our newer one going out
T.execute('for _, t in ipairs(tickers) do if t.s == 600 then t.fn() end end')
say(T, "D;Sy-Second;Dedicated Study;100", "Pal")
T.execute('pump()')
assert "D;Sy-Second;Dedicated Study;50000" in msgs(T), msgs(T)
# limits still hold: over 7 days left is bad data
say(T, "D;Sy-Second;Mooncloth;%d" % (8 * 86400), "Sy-Second"); assert cd(T, "Mooncloth") == 900000
# the character being played is read from the game only, whoever says otherwise
for who in ("Pal", "Sy-Second"):
    say(T, "D;Hunter;Mooncloth;400000", who); say(T, "X;Hunter;Mooncloth", who)
assert cd(T, "Mooncloth", "Hunter") == 1200000

# a drop is believed from our own characters only, touches that one cooldown, and stays dropped
T = merged()
for who in ("Pal", "Sy-Other", "Sy", "Sy-Second-Fake", ""): say(T, "X;Sy-Second;Dedicated Study", who)
T.globals().fire("CHAT_MSG_ADDON", "ProfCD", "X;Sy-Second;Dedicated Study", "GUILD")  # no sender at all
assert cd(T, DS) == 1050000
say(T, "X;Sy-Second;Dedicated Study", "Sy-Second-WildGrowth")
assert cd(T, DS) is None and cd(T, "Mooncloth") == 900000 and cd(T, "Mooncloth", "Hunter") == 1200000
say(T, "D;Sy-Second;Dedicated Study;50000", "Pal"); assert cd(T, DS) is None  # old copy passed back
say(T, "D;Sy-Second;Dedicated Study;80000", "Sy-Second"); assert cd(T, DS) == 1080000  # used again
# relearned with the same time left: the character itself says so, and is believed; a guildie saying it is not
say(T, "X;Sy-Second;Dedicated Study", "Sy-Second-WildGrowth")
say(T, "D;Sy-Second;Dedicated Study;80000", "Pal"); assert cd(T, DS) is None
say(T, "D;Sy-Second;Dedicated Study;80000", "Sy-Second-WildGrowth"); assert cd(T, DS) == 1080000

# one account: clear a cooldown, relog to an alt, and a guildie who missed the X passes it back
O = client("Sy", 'UnitName = function() return "Sy", "Second" end; ProfessionCDTrackerDB = { chars = { ["Sy-Second"] = { ["Dedicated Study"] = 1050000 } }, mine = { ["Sy-Second"] = true } }')
O.execute('SlashCmdList.PROFCD("clear dedicated study")')
gone = O.eval('ProfessionCDTrackerDB.gone["Sy-Second;Dedicated Study"]')
assert gone == 1050000
O2 = client("Alt", 'ProfessionCDTrackerDB = { chars = { ["Sy-Second"] = {} }, mine = { ["Sy-Second"] = true }, gone = { ["Sy-Second;Dedicated Study"] = %d } }' % gone)
for left in (50000, 50000 + 1800): say(O2, "D;Sy-Second;Dedicated Study;%d" % left, "Pal"); assert cd(O2, DS) is None
# cleared by an older version (nothing remembered): an old READY copy still doesn't come back
say(O2, "D;Sy-Second;Mooncloth;-100000", "Pal"); assert cd(O2, "Mooncloth") is None
# casting it again on the character itself forgets the clear
O.execute('CD[999] = { CLOCK, 23 * 3600 }; fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 999); runTimers()')
assert cd(O, DS) == 1000000 + 23 * 3600 and O.eval('ProfessionCDTrackerDB.gone["Sy-Second;Dedicated Study"]') is None
# another player's first-name row is not folded into our own character
F = merged('ProfessionCDTrackerDB.chars.Sy = { ["Salt Shaker"] = 1100000 }')
say(F, "D;Sy-Second;Mooncloth;5000", "Pal")
assert cd(F, "Salt Shaker") is None and cd(F, "Salt Shaker", "Sy") == 1100000

print("two-account checks: all passed")

# --- transmutes that share one cooldown stay one line, whichever was cast --------------------
ARC, LEG = "Transmute: Arcanite", "Transmute: Legionite"
def cast(L, spell, left=169200):  # the game puts both on the same cooldown
    L.execute('CD[17187] = { CLOCK, %d }; CD[1317279] = { CLOCK, %d }; fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", %d); runTimers(); fire("SPELL_UPDATE_COOLDOWN"); runTimers()' % (left, left, spell))
def out(L): return [L.eval('outbox')[i][2] for i in range(1, len(L.eval('outbox')) + 1)]
def row(L, name): return L.eval('ProfessionCDTrackerDB.chars.Al["%s"]' % name)
S = client("Al", 'NAMES[1317279] = "Transmute: Legionite"')
cast(S, 17187)
assert row(S, ARC) and row(S, LEG) is None
S.execute('NOW = NOW + 200000; CLOCK = CLOCK + 200000; outbox = {}')
cast(S, 1317279)
assert row(S, LEG) == 1000000 + 200000 + 169200 and row(S, ARC) is None
assert "X;Al;Transmute: Arcanite" in out(S), out(S)  # the guild drops the old line too
S.execute('outbox = {}; for i = 1, 5 do fire("SPELL_UPDATE_COOLDOWN"); runTimers() end')
assert row(S, LEG) and row(S, ARC) is None and not any(m.startswith("X;") for m in out(S)), out(S)  # settled
S.execute('NOW = NOW + 200000; CLOCK = CLOCK + 200000')
cast(S, 17187)  # and back again
assert row(S, ARC) == 1000000 + 400000 + 169200 and row(S, LEG) is None
# a save that already holds both lines is tidied at login
S = client("Al", 'NAMES[1317279] = "Transmute: Legionite"; CD = { [17187] = { 500, 100000 }, [1317279] = { 500, 100000 } }; ProfessionCDTrackerDB = { ids = { ["%s"] = 17187, ["%s"] = 1317279 }, chars = { Al = { ["%s"] = 5, ["%s"] = 5 } }, mine = { Al = true } }' % (ARC, LEG, ARC, LEG))
assert (row(S, ARC) is None) != (row(S, LEG) is None)
# transmutes with cooldowns of their own keep their own lines
S = client("Al", 'NAMES[1317279] = "Transmute: Legionite"; CD = { [17187] = { 500, 100000 }, [1317279] = { 500, 50000 } }; ProfessionCDTrackerDB = { ids = { ["%s"] = 17187, ["%s"] = 1317279 } }' % (ARC, LEG))
assert row(S, ARC) and row(S, LEG)
# the game refuses the X (or a fight starts first): it goes out once it can
S = client("Al", 'NAMES[1317279] = "Transmute: Legionite"')
cast(S, 17187)
S.execute('NOW = NOW + 200000; CLOCK = CLOCK + 200000; outbox = {}; real = C_ChatInfo.SendAddonMessage; C_ChatInfo.SendAddonMessage = function() return 3 end')
cast(S, 1317279)
S.execute('pump(5); C_ChatInfo.SendAddonMessage = real; pump()')
assert out(S).count("X;Al;Transmute: Arcanite") == 1, out(S)
# cooldowns read between the cast and its 0.5 s wait: the one cast still wins
S = client("Al", 'NAMES[1317279] = "Transmute: Legionite"')
cast(S, 17187)
S.execute('NOW = NOW + 200000; CLOCK = CLOCK + 200000; CD[17187] = { CLOCK, 169200 }; CD[1317279] = { CLOCK, 169200 }; fire("SPELL_UPDATE_COOLDOWN"); fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 1317279); runTimers(); fire("SPELL_UPDATE_COOLDOWN"); runTimers()')
assert row(S, LEG) and row(S, ARC) is None
# --- your own alt's cooldown cleared in combat: the guild still hears about it after the fight
Z = client("Main", 'ProfessionCDTrackerDB = { chars = { ["Alt-Two"] = { ["Dedicated Study"] = NOW - 50 } }, mine = { ["Alt-Two"] = true } }')
Z.execute('fighting = true; InCombatLockdown = function() return fighting end; SlashCmdList.PROFCD("clear Alt Two Dedicated Study")')
assert len(Z.eval("outbox")) == 0
Z.execute("fighting = false; pump()")
assert "X;Alt-Two;Dedicated Study" in [m[2] for m in Z.eval("outbox").values()]
# a guildie's old copy arriving before that X goes out doesn't cancel it
Z = client("Main", 'ProfessionCDTrackerDB = { chars = { ["Alt-Two"] = { ["Dedicated Study"] = NOW - 50 } }, mine = { ["Alt-Two"] = true } }')
Z.execute('fighting = true; InCombatLockdown = function() return fighting end; SlashCmdList.PROFCD("clear Alt Two Dedicated Study")')
Z.execute('fire("CHAT_MSG_ADDON", "ProfCD", "D;Alt-Two;Dedicated Study;-50", "GUILD", "Guildie"); fighting = false; pump()')
assert "X;Alt-Two;Dedicated Study" in [m[2] for m in Z.eval("outbox").values()]
# forgetting a name nobody has says so
Z.execute('printed = {}; SlashCmdList.PROFCD("forget Nobody")')
assert "no saved character" in Z.eval("printed[1]")

print("shared transmute checks: all passed")

# --- deep review, Jan 1, 2027 ---------------------------------------------------------------
# the game plays our own hello back with "-Realm" on our name: it must not make us answer ourselves
E = client("Me", 'ProfessionCDTrackerDB = { chars = { ["Zed-One"] = { Mooncloth = NOW + 5000 } } }')
E.execute('fire("CHAT_MSG_ADDON", "ProfCD", "H", "GUILD", "Me-WildGrowth"); outbox = {}; runTimers(); pump()')
assert not any("Zed-One" in m for m in out(E)), out(E)
# five hellos close together, answered one after the other: each offline guildie's row still goes out once, as our own echo marks it said
E = client("Me", 'ProfessionCDTrackerDB = { chars = { ["Zed-One"] = { Mooncloth = NOW + 5000 }, ["Zed-Two"] = { Mooncloth = NOW + 5000 } } }')
E.execute("""runTimers(); pump(); outbox, timers, sent = {}, {}, 0
for _ = 1, 5 do fire("CHAT_MSG_ADDON", "ProfCD", "H", "GUILD", "New-WildGrowth") end
local wait = timers; timers = {}
for _, fn in ipairs(wait) do
  fn(); pump()
  local said = outbox; outbox = {}
  for _, m in ipairs(said) do sent = sent + 1; fire("CHAT_MSG_ADDON", m[1], m[2], m[3], "Me-WildGrowth") end
end""")
assert E.eval("sent") == 2, E.eval("sent")
# a client without the old IsPlayerSpell still has an answer from the newer functions
E = client("Mag", 'C_SpellBook = { IsSpellKnown = function() return false end }; ProfessionCDTrackerDB = { chars = { Mag = { ["Dedicated Study"] = NOW - 5 } }, mine = { Mag = true } }')
E.execute("runTimers()")
assert E.eval('ProfessionCDTrackerDB.chars.Mag["Dedicated Study"]') is None
# a secret spell ID / name on a cast: no error, and the secret isn't saved
E = client("Sec", 'issecretvalue = function(v) return v == "hidden" or v == 4242 end; '
           'NAMES[4242] = "Transmute: Arcanite"; NAMES[17188] = "hidden"; local find = string.find; string.find = function(s, ...) if s == "hidden" then error("secret value") end return find(s, ...) end')
E.execute('fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 17188); fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 4242); runTimers()')
assert E.eval('ProfessionCDTrackerDB.ids["Transmute: Arcanite"]') is None
# saved data doesn't pile up: a guildie whose last cooldown is long past goes, your own characters stay
E = client("Me", 'ProfessionCDTrackerDB = { chars = { ["Old-Guildie"] = { Mooncloth = 5 }, ["My-Alt"] = { Mooncloth = 5 }, ["Now-Guildie"] = { Mooncloth = NOW } }, mine = { ["My-Alt"] = true } }; NOW = NOW + 31 * 86400; '
           'ProfessionCDTrackerDB.chars["Now-Guildie"].Mooncloth = NOW')
assert E.eval('ProfessionCDTrackerDB.chars["Old-Guildie"]') is None
assert E.eval('ProfessionCDTrackerDB.chars["My-Alt"]') is not None and E.eval('ProfessionCDTrackerDB.chars["Now-Guildie"].Mooncloth') is not None
# the PC's clock was a year ahead once: neither "cleared" nor "popup already shown" sticks for that year
E = client("Me", 'local y = NOW + 365 * 86400; ProfessionCDTrackerDB = { chars = { ["My-Alt"] = { Mooncloth = NOW - 60 } }, mine = { ["My-Alt"] = true }, gone = { ["Zed-One;Mooncloth"] = y }, alerted = { ["My-Alt;Mooncloth"] = y } }')
E.execute('sounds = 0; runTimers(); fire("CHAT_MSG_ADDON", "ProfCD", "D;Zed-One;Mooncloth;5000", "GUILD", "Zed-One-WildGrowth")')
assert E.eval("sounds") == 1 and E.eval('ProfessionCDTrackerDB.chars["Zed-One"].Mooncloth') == 1005000
# a forged, overlong name isn't taken: passing it on would go over the 255 characters the game allows
E = client("Me")
E.execute('fire("CHAT_MSG_ADDON", "ProfCD", "D;" .. ("x"):rep(240) .. ";Mooncloth;5", "GUILD", "Zed-One"); ')
assert E.eval("next(ProfessionCDTrackerDB.chars)") is None
E.globals().fire("CHAT_MSG_ADDON", "ProfCD", "D;" + "\u00c9" * 12 + "-" + "\u00c9" * 12 + ";Transmute: Mithril to Truesilver;604800", "GUILD", "Zed-One")
assert E.eval("next(ProfessionCDTrackerDB.chars)") is not None  # the longest real one fits
# names with accents, typed in small letters, find the character
for typed in ("\u00e9lan \u00f8rn", "\u00c9LAN-\u00d8RN", "\u00c9lan \u00d8rn"):
    E = client("Me")
    E.globals().SlashCmdList.PROFCD("add " + typed)
    assert E.eval("(next(ProfessionCDTrackerDB.linked))") == "\u00c9lan-\u00d8rn", E.eval("(next(ProfessionCDTrackerDB.linked))")
E = client("Me"); E.globals().SlashCmdList.PROFCD("add \u0416\u0443\u043a"); assert E.eval("(next(ProfessionCDTrackerDB.linked))") == "\u0416\u0443\u043a"
# a false "clear" from a guildie: the owner's own next message puts the row back, a relayed copy doesn't
def told(L, text, sender): L.globals().fire("CHAT_MSG_ADDON", "ProfCD", text, "GUILD", sender)
ZED = 'ProfessionCDTrackerDB.chars["Zed-One"].Mooncloth'
E = client("Me")
told(E, "D;Zed-One;Mooncloth;5000", "Zed-One-WildGrowth"); told(E, "X;Zed-One;Mooncloth", "Troll-WildGrowth")
told(E, "D;Zed-One;Mooncloth;5000", "Pal-WildGrowth")
assert E.eval(ZED) is None
told(E, "D;Zed-One;Mooncloth;5000", "Zed-One-WildGrowth")
assert E.eval(ZED) == 1005000
# ...but a row this player cleared by hand stays cleared, whoever says it; also one cleared by 1.36 or older, or
# brought in by merge_accounts.py with a later time than the X we heard
E.execute('SlashCmdList.PROFCD("clear Zed One Mooncloth")')
for who in ("Pal", "Zed-One"):
    told(E, "D;Zed-One;Mooncloth;5000", who + "-WildGrowth")
    assert E.eval(ZED) is None, who
for saved in ('', 'goneByX = { ["Zed-One;Mooncloth"] = 1004000 }'):
    E = client("Me", 'ProfessionCDTrackerDB = { gone = { ["Zed-One;Mooncloth"] = 1005000 }, %s }' % saved)
    told(E, "D;Zed-One;Mooncloth;5000", "Zed-One-WildGrowth")
    assert E.eval('ProfessionCDTrackerDB.chars["Zed-One"]') is None, saved
# a real new use still comes through after a clear by hand
told(E, "D;Zed-One;Mooncloth;90000", "Pal-WildGrowth"); assert E.eval(ZED) == 1090000
# the same after merge_accounts.py, on both accounts: a false X on one is undone by the owner, a clear by hand on either stays
import sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
import merge_accounts
def saved(L): return merge_accounts.parse("ProfessionCDTrackerDB = " + merge_accounts.dump(to_py(L.eval("ProfessionCDTrackerDB"))))
def to_py(t): return {k: to_py(v) for k, v in t.items()} if lupa.lua_type(t) == "table" else t
for by_hand in (False, True):
    A1, B1 = client("Me"), client("Other")
    for L in (A1, B1): told(L, "D;Zed-One;Mooncloth;5000", "Zed-One-WildGrowth")
    told(A1, "X;Zed-One;Mooncloth", "Troll-WildGrowth")
    if by_hand: B1.execute('SlashCmdList.PROFCD("clear Zed One Mooncloth")')
    dbs = [saved(A1), saved(B1)]
    both = merge_accounts.merge(dbs)
    for name, db in zip(("Me", "Other"), dbs):
        E = client(name, "ProfessionCDTrackerDB = " + merge_accounts.dump(dict(db, **both)))
        assert E.eval('(ProfessionCDTrackerDB.chars["Zed-One"] or {}).Mooncloth') is None
        told(E, "D;Zed-One;Mooncloth;5000", "Zed-One-WildGrowth")
        assert E.eval('(ProfessionCDTrackerDB.chars["Zed-One"] or {}).Mooncloth') == (None if by_hand else 1005000), (by_hand, name)
# joining a guild while logged in asks it once; a guild state that flickers doesn't ask again
def secs30(L, member):
    L.execute("GUILDED = %s; CLOCK = CLOCK + 30; NOW = NOW + 30; for _, t in ipairs(tickers) do if t.s == 30 then t.fn() end end; pump()" % member)
def hellos(L): return out(L).count("H")
E = client("Me", 'GUILDED = false; IsInGuild = function() return GUILDED end; CD = { [18560] = { 500, 100000 } }')
secs30(E, "false"); E.execute("runTimers()"); secs30(E, "false")
assert out(E) == []
secs30(E, "true")
assert hellos(E) == 1 and any(m.startswith("D;Me;Mooncloth;") for m in out(E)), out(E)
for member in ("true", "false", "true", "false", "true"): secs30(E, member)
assert hellos(E) == 1, out(E)
for _ in range(10): secs30(E, "false")
secs30(E, "true")
assert hellos(E) == 2, out(E)  # left, and joined one later
# in a guild at login: the login hello only, flicker or not
E = client("Me", 'GUILDED = true; IsInGuild = function() return GUILDED end')
E.execute("runTimers()")
for member in ("true", "false", "true"): secs30(E, member)
assert hellos(E) == 1, out(E)
# one "not in a guild" reading every 6 minutes for an hour is a flicker, not leaving and joining
E = client("Me", 'GUILDED = true; IsInGuild = function() return GUILDED end')
E.execute("runTimers()")
for i in range(120): secs30(E, "false" if i % 12 == 11 else "true")
assert hellos(E) == 1, hellos(E)
# joined in a fight: one hello, when it ends
E = client("Me", 'GUILDED = false; IsInGuild = function() return GUILDED end; FIGHT = true; InCombatLockdown = function() return FIGHT end')
E.execute("runTimers()"); secs30(E, "true"); assert out(E) == []
E.execute('FIGHT = false; fire("PLAYER_REGEN_ENABLED")'); secs30(E, "true"); assert hellos(E) == 1, out(E)

print("deep review checks: all passed")
