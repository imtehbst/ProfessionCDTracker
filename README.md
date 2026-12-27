# Profession CD Tracker

A WoW Forever addon (Interface 16001) that tracks profession cooldowns on all your characters and shares them with your guild.

It tracks:
- **Mooncloth** (4 days)
- **Salt Shaker** (for Refined Deeprock Salt)
- **Dedicated Study** from the Legacy talents
- **Every alchemy transmute**, including Arcanite and Legionite (transmutes that share one cooldown show as one line)

Nothing sits on your screen. A **minimap button** (the Grumpy Shark) shows **My characters** when you hover it, with the time left or **READY** in green. Click it for a **menu of buttons** for every command (show my cooldowns, guild list, sync, add/remove/forget a character, clear a cooldown, and more), so nothing has to be typed; the ones that need a name list the names as buttons. Esc closes it. Guildies only show when you ask: `/profcd guild` opens the full list for the whole guild. At login, chat tells you which of your own cooldowns are ready.

## Guild sync

Everyone in your guild with the addon shares what they know over hidden addon messages:

- At login the addon says hello to the guild. Anyone online with it replies with their own characters' cooldowns first. A little later they pass on other people's, skipping any that someone already sent, so each cooldown goes out about once.
- When you use a cooldown, it tells the guild straight away, and repeats your characters' cooldowns every 10 minutes in case a message got lost.
- Newest wins. Because everyone passes everything on, you see a guildie's cooldowns even if they logged off hours ago, as long as someone who saw them is online.
- Your **second account** works the same way. Put a character from it in the guild and its alts show up on your main.
- Messages are only sent out of combat, one per second. Anything new waits until you're out. A message the game refuses is tried again.
- The "ready" pop-up and its sound wait until you're out of combat.
- It stays light on the game: cooldowns aren't reread in combat, the send timer only runs while something is waiting, and a closed window isn't redrawn. A long guild list scrolls.

## Two WoW accounts on one PC

WoW keeps addon data per account, so your characters on one account can't see the other account's cooldowns (guild sync covers this only while both are online). `tools/merge_accounts.py` copies the cooldowns between every account on the PC, keeping the newest end time, and leaves each account's window/button settings alone. It never writes while `Wow.exe` is running, because WoW rewrites these files when you log out; the other account sees the change the next time WoW starts. After that, guild sync keeps your other account's characters up to date too: a newer use replaces an old READY. The character you're playing is only ever read from the game.

```
pythonw tools/merge_accounts.py "D:\World of Warcraft\_forever_\WTF"
```

Run it after you quit WoW, or let Windows run it every few minutes (it does nothing while the game is open). The previous file is kept as `ProfessionCDTracker.lua.bak`.

## Commands

- `/profcd` (or `/mooncd`) opens or closes the window (My characters).
- `/profcd guild` opens the complete list, with everyone in the guild. Drag the window by its title bar to move it.
- Drag the minimap button to move it around the minimap. `/profcd minimap` hides or shows it.
- **Always-on box:** right-click the minimap button (or `/profcd pin`) to keep **My characters** on screen as plain text (no box). Do it again to turn it off. It stays on or off across logins; drag it to move it.
- `/profcd add <name>` puts a character in **My characters**, e.g. your alt on another WoW account (it must be in the guild; its cooldowns arrive by guild sync). `/profcd remove <name>` takes it off. Everyone sets up their own list. Use the first name and surname (`/profcd add Sy Second`); a first name alone (`/profcd add Sy`) covers every character with that first name.
- `/profcd sync` asks the guild again, or says why it has to wait (in combat, not in a guild). `/profcd debug` prints every sync message sent and received.
- `/profcd forget <name>` removes a character. Gossip from guildies won't bring it back.
- A dropped talent (e.g. Dedicated Study) removes itself: when your spells change, and at login, any cooldown whose spell your character no longer knows is dropped here and for the guild. Recipes (Mooncloth, transmutes) and the Salt Shaker are not checked.
- `/profcd clear <cooldown>` drops one cooldown by hand and tells the guild to drop it too.
- `/profcd clear <name> <cooldown>` (or **Clear a cooldown... > Another character...** in the menu) drops someone else's stale cooldown on your screen only, e.g. `/profcd clear Mag Mag Dedicated Study`, for a guildie whose addon is old or off. It comes back when they next use it. For one of your own characters, the guild drops it too.
- A cleared cooldown stays cleared: a guildie who was offline when it was dropped can't pass the old copy back, and if one tries while the owner is online, the owner's addon says again that it's gone.
- `/profcd reset` puts the window and the minimap button back where they started.
- `/profcd help` lists the commands.
- `/profcd options` (or Esc > Options > AddOns > Profession CD Tracker) opens the options page: always-on box and minimap button switches, plus the full command list.

A cooldown shows up after you use it once with the addon installed. Mooncloth, the Salt Shaker, every transmute and anything already used once are also picked up at login, so a transmute cast while the addon was off still shows.

## Install

Download the ZIP, then copy `ProfessionCDTracker.lua`, `ProfessionCDTracker.toc` and `shark.tga` into a folder named `ProfessionCDTracker` in `World of Warcraft\_forever_\Interface\AddOns`. The folder must be called exactly `ProfessionCDTracker`.

## Self-check

`python tests/test_sync.py` (needs `pip install lupa`) loads the addon in fake WoW clients and checks recording, guild sync, hello replies and forget. `python tests/test_merge.py` checks the account merge on a fake WTF folder.

## Licence

MIT, see [LICENSE](LICENSE).
