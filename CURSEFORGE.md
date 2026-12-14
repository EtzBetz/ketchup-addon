Ever played with friends, had to miss one evening for something in real life, and came back to find they had quested on without you, with no idea how to catch up?

**Quest Ketchup** compares your quest progress with a friend's and shows you exactly what they did that you didn't: right in your quest log, in the quest tooltips and in its own window. Made for **WoW Forever**. Both of you need the addon.

## Features

### Icons in your quest log

Every quest in your quest log gets an icon for the friend you selected:

- **Green check:** they have this quest too
- **Orange double arrow:** they turned it in or have every objective done, so do it to catch up
- **Red cross:** they don't have it

### Quest tooltips

Hover a quest in your quest log to see:

- what to do: "Do it to catch up", "Do it together", "Wait for them to catch up" or "Doing it puts you ahead of them"
- their objectives next to yours, and how old their data is
- the progress of everyone in your group on that quest, including members without Quest Ketchup: their objectives if they run Questie, otherwise whether they have the quest
- with Questie: how far your friend got along the quest chain after this quest

### Catch-up window

Open it with `/ketchup`, the minimap button, the addon compartment or the button on the world map.

- **Done by them, not you:** every quest they turned in that you haven't, grouped by zone
- **Their quest log:** their current quests and how you compare
- **You're behind on:** quests you both have where they're further along
- Hover a quest for its zone, level, required level, quest giver and both your objectives
- Click a quest you haven't picked up yet to find its quest giver: the world map opens on their zone with a waypoint, and the on-screen arrow leads you there (needs Questie)
- Search by name, zone or quest ID
- Filters: only quests you can pick up right now (needs Questie), hide quests already in your log
- Right-click a quest to ignore it (class quests you can't do, for example), Shift-click to link it in chat
- Save as many friends as you like and switch between them

### "Stop and do it together" warning

When you make progress on a quest your friend also has active while you're not questing together (they're not in your group, offline or in another zone), you get an on-screen warning with a sound, so you don't accidentally run ahead of them.

### Syncing

- **In a group:** progress syncs automatically whenever your quests change, in parties and raids, also cross-realm. Or click **Sync with group**.
- **In your guild:** friends you've been in a group with before (or imported) sync while they're online in your guild but not in your group: at login, and at most every 10 minutes after your quests change. Or click **Sync with guild**.
- **Not online at the same time:** click **Export my progress**, send the string over Discord, WhatsApp or any other messenger, and your friend pastes it into **Import string**. Line breaks or spaces the messenger adds don't matter.
- Your friend's data is saved and stays available after they log off.
- **Update notice:** when someone in your group or guild runs a newer Quest Ketchup, you get a note in chat and the window shows the new version.

### Looks and languages

- Matches your EllesmereUI theme if you use it, otherwise a flat dark look of its own.
- English, German, French, Spanish, Italian, Portuguese, Russian, Korean, Simplified and Traditional Chinese.

Auto-sync with group, auto-sync with guild, the quest log icons and the warning can each be turned off in the window.

## Commands

- `/ketchup` (also `/questketchup` or `/ketch`): open or close the window
- `/ketchup sync`: ask your group for their progress
- `/ketchup share`: send your progress to the group now
- `/ketchup guild`: sync with partners online in your guild
- `/ketchup export` / `/ketchup import`: share progress via string
- `/ketchup minimap`: show or hide the minimap button
- `/ketchup version`: your version and the ones heard from others
- `/ketchup help`: list these commands

Minimap button: left-click opens the window, right-click syncs with your group, drag to move it.

## What gets shared

Your progress goes to your group, to whoever you give an export string, and, with guild sync on, over your guild's hidden addon channel while a saved partner of yours is online there (only your partners keep it). It contains your character's name, realm, class, level and faction, the quests you turned in, and your current quest log with objective progress. Your guild and group also get your Quest Ketchup version number, for the update notice. Addons have no internet access, so nothing leaves the game except what you copy out yourself.

## Upgrading from "Ketchup" 1.0

The addon was renamed to Quest Ketchup in version 1.1.0.

- If you installed it by hand, delete the old `Ketchup` folder in `Interface\AddOns`, otherwise both versions load.
- Saved friend data starts fresh: group up once or import their string again.
- Newer versions still understand group sync and export strings from 1.0, but not the other way round, so both of you should update.

## About the code

The addon code is AI-generated, since I deem AI to be able to do such tasks these days and while I had a need for this addon, I am not particularly experienced with WoW addons and had little interest in week-long programming for such a little task.
