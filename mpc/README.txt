ScummVM @SCUMMVM@ (SDL @SDL@) for standalone MPCs with MPC 3.11 or later: the Live III and
other second-generation models (64-bit), and first-generation models (32-bit: One, Live, X, Key).

1. Unzip so the MPC's SD card has Launchers/ScummVM/ at its root (not a USB stick:
   USB sticks stall on every save).
2. Put each game in its own folder under Launchers/ScummVM/games/.
   Free games: https://www.scummvm.org/games/ (e.g. Beneath a Steel Sky).
3. Save your MPC project. Mode menu > launcher page > SCUMMVM.
4. In ScummVM, tap Add Game and pick the game's folder. Touch works as the mouse.
5. Right click: hold one finger still for about half a second, or hold one finger and tap
   with a second one.
6. Tap STOP in a game for ScummVM's menu: the game pauses and you can save, load or change
   options. Some games don't allow saving at every moment (e.g. during cutscenes).
7. Hold STOP for 1 second to leave a game (back to the ScummVM launcher). Hold it again
   in the launcher to quit; MPC restarts by itself. Held for 6 s it force-quits ScummVM.

Full screen: in Options > Graphics, turn off "Aspect ratio correction" (320x200 games then fill
the screen exactly), or set "Stretch mode" to "Stretch to window" for other games.

No log files are written, to spare the SD card. If something goes wrong, set LOGS=1 at the top
of run.sh, try again and send launch-log.txt and scummvm-log.txt from this folder.
If ScummVM can't start or ends by itself, PROBLEM.txt in this folder says why.
Delete scummvm.ini to reset the settings. Power-cycling the MPC always brings it back.
