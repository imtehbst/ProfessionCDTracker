-- luacheck config for ProfessionCDTracker (WoW addon, Lua 5.1).
-- Run: luacheck ProfessionCDTracker.lua
std = "lua51"
max_line_length = 140
globals = { "ProfessionCDTrackerDB", "SlashCmdList", "SLASH_PROFCD1", "SLASH_PROFCD2" }
read_globals = {
  "C_AddOns", "C_ChatInfo", "C_Container", "C_Item", "C_Spell", "C_SpellBook", "C_Timer",
  "CreateFrame", "GameTooltip", "GetAddOnMetadata", "GetCursorPosition", "GetItemCooldown",
  "GetItemIcon", "GetRealmName", "GetNormalizedRealmName", "GetSpellCooldown", "GetSpellInfo",
  "GetSpellTexture", "GetTime", "InCombatLockdown", "InterfaceOptionsFrame_OpenToCategory",
  "InterfaceOptions_AddCategory", "IsInGuild", "IsInInstance", "IsPlayerSpell", "IsShiftKeyDown",
  "IsSpellKnown", "issecretvalue", "Minimap", "PlaySound", "SOUNDKIT", "SendAddonMessage", "SetPortraitToTexture",
  "Settings", "UIParent", "UISpecialFrames", "UnitName", "time",
}
