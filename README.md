# Profession CD Tracker

A WoW Forever addon (Interface 16001) that tracks profession cooldowns on all your characters and shares them with your guild.

It tracks:
- **Mooncloth** (4 days)
- **Salt Shaker** (for Refined Deeprock Salt)
- **Dedicated Study** from the Legacy talents
- **Every alchemy transmute** (each gets its own line)

Nothing sits on your screen. A **minimap button** (the Grumpy Shark) shows the list when you hover it: your characters under **This account**, everyone else's under **Guild**, with the time left or **READY** in green. Click it to open the same list in a window (Esc or the X closes it). At login, chat tells you which of your own cooldowns are ready.

## Guild sync

Everyone in your guild with the addon shares what they know over hidden addon messages:

- At login the addon says hello to the guild. Anyone online with it replies with every cooldown they know about, including other people's.
- When you use a cooldown, it tells the guild straight away.
- Newest wins. Because everyone passes everything on, you see a guildie's cooldowns even if they logged off hours ago, as long as someone who saw them is online.
- Your **second account** works the same way. Put a character from it in the guild and its alts show up on your main.
- Messages are only sent out of combat and outside dungeons/raids, one per second. Anything new waits until you're out.

## Commands

- `/profcd` (or `/mooncd`) opens or closes the window. Drag the window by its title bar to move it.
- Drag the minimap button to move it around the minimap. `/profcd minimap` hides or shows it.
- **Always-on box:** right-click the minimap button (or `/profcd pin`) to keep the list on screen as plain text (no box). Do it again to turn it off. It stays on or off across logins; drag it to move it.
- `/profcd sync` asks the guild again.
- `/profcd forget <name>` removes a character. Gossip from guildies won't bring it back.
- `/profcd reset` puts the window and the minimap button back where they started.
- `/profcd help` lists the commands.

A cooldown shows up after you use it once with the addon installed. Mooncloth, the Salt Shaker and anything already used once are also picked up at login.

## Install

Download the ZIP, then copy `ProfessionCDTracker.lua`, `ProfessionCDTracker.toc` and `shark.tga` into a folder named `ProfessionCDTracker` in `World of Warcraft\_forever_\Interface\AddOns`. The folder must be called exactly `ProfessionCDTracker`.

## Self-check

`python tests/test_sync.py` (needs `pip install lupa`) loads the addon in fake WoW clients and checks recording, guild sync, hello replies and forget.
