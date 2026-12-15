S3GM: Skate 3 in Garry's Mod
============================

Skate 3's real skating in Garry's Mod: its own physics, flick-it tricks,
grinds, manuals and bails, on any map, with any playermodel.

Free forever. Unofficial fan project, not affiliated with EA or Facepunch.
Nothing from Skate 3 is in this download: the setup reads what the mod needs
from YOUR OWN Skate 3 (Xbox 360) disc image, on your own computer.


What you need
-------------
- Your own Skate 3 for Xbox 360, as a disc image (.iso) or an extracted
  folder with default.xex in it.
- 64-bit Garry's Mod: Steam > Garry's Mod > Properties > Betas > x86-64.
- A controller (recommended). On Steam Deck / SteamOS, Garry's Mod's
  controller layout must be a "Gamepad" template, not keyboard and mouse.
  Keyboard and mouse also works, but it's early: WASD, Space pushes,
  E gets on and off, flick the mouse for tricks, click to grab. Keys are in
  Utilities > Skate 3 > Settings.
- Internet the first time (setup fetches its own helpers).


Install
-------
Video walkthrough of this whole install: https://youtu.be/oGdIwMNwp14

1. Extract this zip anywhere. You get one folder, S3GM-setup. Updating?
   Extract the new zip into a fresh place (or delete the old S3GM-setup
   folder first), don't extract it over the old one.
2. Open S3GM-setup and double-click the setup for your computer. That's the
   only thing to click: the setup-files folder is what the setup itself uses,
   nothing in there needs opening.
     Windows:          S3GM-setup-Windows.bat (if Windows blocks it, e.g.
                       Smart App Control or "Windows protected your PC":
                       delete the extracted folder, right-click the
                       downloaded .zip > Properties > tick Unblock > OK,
                       then extract it again)
     Linux / SteamOS:  S3GM-setup-Linux.sh (Desktop Mode; pick Execute/Run
                       if it asks. If it only opens as text: right-click >
                       Properties > Permissions > Is executable, or run
                       "bash S3GM-setup-Linux.sh" in a terminal)
     Mac:              S3GM-setup-Mac.command (in the Mac download, the
                       zip ending in -Mac.zip. The first time macOS
                       blocks it: System Settings >
                       Privacy & Security > Open Anyway, or run
                       "bash S3GM-setup-Mac.command" in Terminal)
3. A window shows your garrysmod folder and your Skate 3 disc. Fix either
   with Browse, press Install, and wait for "All set". It shows the S3GM
   version it installed. The first run takes a few minutes.
   Leave "Skate 3's own sound engine" ticked (beta): setup also prepares
   the game's own sounds from your disc. It needs a few GB of free space and
   a few more minutes. If a step gets skipped, a pop-up says which.
   The Gmod folder is the lowercase "garrysmod" folder INSIDE "GarrysMod":
     ...\steamapps\common\GarrysMod\garrysmod
   (picking GarrysMod itself works too, setup uses the garrysmod inside it).
4. Start Garry's Mod, load a map, and equip the Skateboard
   (spawn menu > Weapons > Skate 3).

Setup installs everything: the addon (replacing any older copy), the skate
engine, and what it converts from your disc. Updating = do the same with the
new zip. Subscribed to S3GM on the Steam Workshop? Keep it, as long as the
Workshop copy is the same version; if the game ever seems older than what
setup said it installed, unsubscribe from the Workshop one.

Joining someone's server? You need this setup too: everyone's skating runs
from their own disc.


Controls
--------
Skate 3's own: A pushes, Y gets on and off the board, the right stick flicks
tricks, triggers grab. B (R1) is the attack button: a board smack when the
board is in your hand, punches without it. Hold L1 (Shift on keyboard) for the quick menu: D-pad
down drops a session marker, hold D-pad up to go back to it, left interacts
with what you're next to, Y opens the games list and X opens settings (D-pad up
and down pick a row, left and right change a setting, B goes back). Tap the
D-pad without L1 for Skate 3's own gestures on whichever hand is free (hold
to loop; pick yours in the menu's Settings). Switch weapons to leave skate
mode.


Settings
--------
Spawn menu > Utilities > Skate 3: stance, camera, Skate 3's own sound engine
(beta; it shows whether it's running; the older sounds, bail sounds and
footsteps choices are the fallback), volume, the trick
score's look (Skate 3's own, minimal, or Half-Life 2's; on screen or in the
world), the button pictures (Xbox or PlayStation; Automatic goes by your
controller's name, and Steam Input can hide a PlayStation pad behind an Xbox
name, so pick PlayStation yourself then), and a button to reset them all to the
defaults.
Sharp text: setup also installs the disc's own Futura as a real font
(garrysmod/resource/fonts/s3gm_futura_b.ttf) so the Skate 3 look's text stays
sharp at any resolution; restart the game once after running setup.
PlayStation buttons: drawn by the mod. If setup finds a decrypted PS3 copy of Skate 3
(the folder with PS3_GAME in it, next to the setup or in Downloads or Desktop)
it makes the game's own PlayStation button pictures from it instead.
Update notices (on by default; Utilities > Skate 3, the menu's Settings, or skate3_update_notices):
shortly after you join a game S3GM asks GitHub (api.github.com, about once every six hours)
what the newest release is. If it's newer than your install you get a small card once per
version, and an "Update available" line at the top of the menu's Settings (press right on it
to open the releases page). Nothing is downloaded or installed for you. Off means no check at
all; skate3_update_check checks right now and says what it found in the console.
Hall of Meat (on by default; Utilities > Skate 3, or skate3_hall_of_meat_toggle): bails
score, in red, with a skeleton showing fractured bones yellow and broken ones
red. Bail on purpose: hold both triggers and click both sticks.
Fixing a map: the Skate 3 Surface tool (tool gun > Skate 3) flattens a bumpy
floor, smooths a ramp, ignores clutter, draws a grind rail, or makes a ramp
prop use its visible shape. Flags are saved per map in
garrysmod/data/skate3/surfaces/<map>.json.
Console help: skate3_audio_status says what the sound engine is doing,
skate3_debug_sounds 1 prints each sound, and every bail prints its reason.
Servers: skate3_bail_damage turns bail damage on or off (fractures and breaks
cost extra: skate3_bail_damage_fracture, skate3_bail_damage_break),
skate3_blood 0 turns off blood splats, skate3_spawned_props 0 makes spawned
props passable to the board again, skate3_enabled 0 turns the mode off.


Uninstall
---------
Run setup again and press Uninstall... (bottom left on Windows, right of
Install on Linux and Mac). It lists exactly what it will delete from your
garrysmod folder and asks first: only S3GM's own files (the addon, the skate
module, what setup converted from your disc, your S3GM settings and Surface
tool flags), never your other addons. Tick the box to also delete setup's own
downloads (Python, the converters, vgmstream). Close Garry's Mod first. Then
unsubscribe from S3GM on the Steam Workshop, if you subscribed:
https://steamcommunity.com/sharedfiles/filedetails/?id=3814357793


Credits
-------
- Skate 3 engine and converters: SK8-ENGINE/skate-3-rust-engine (dumbad,
  Chasm and contributors), used with their permission on the condition
  that this mod stays free. It always will be.
- Headless host, collision handoff and grind-rail finder:
  chasmlol/2010-rust-rewrite-mashup (Apache-2.0, see setup-files/LICENSES
  and setup-files/NOTICE).
- Module architecture inspired by ckosmic/g64. No code taken.
- Skate 3's sound engine: becaring/SK8V (Apache-2.0), ported for this mod.
- Sound bank research: doriangironde/skate-3-rust-macos and Hailey-Ross's
  audio work on SK8-ENGINE. Sounds are decoded on your machine by vgmstream.
- undead_corporation: the multiplayer board fix. gumballegal: map testing.


License
-------
GPL-3.0 (setup-files/LICENSE). Code ported from chasmlol's project stays
under Apache-2.0 as setup-files/NOTICE describes. The source code is in the S3GM release post
next to this download. Skate 3 and its assets belong to Electronic Arts.
