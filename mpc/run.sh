#!/bin/sh
# ScummVM launcher for standalone MPCs of both generations. Stops MPC, runs ScummVM, starts MPC again on exit.
# SAVE YOUR PROJECT FIRST: stopping MPC discards unsaved changes.
#
# STOP BUTTON, tapped in a game: ScummVM's main menu (game paused; Save, Load, Options).
# STOP BUTTON, held for 1 second:
#   In a game          -> back to the ScummVM launcher (unsaved game progress is lost).
#   In the launcher    -> ScummVM quits and the MPC software starts again.
#   Still held at 6 s  -> ScummVM is force-quit (for a game that has hung).
# RIGHT CLICK: hold one finger still, or hold one finger and tap with a second.
DIR="${AZ0X_SCRIPT_SRCDIR:-$(pwd)}"
LOCK=/tmp/mpc-scummvm.lock
RUN=/tmp/scummvm-run
# On the card: bin/ and lib/ are for the Live III and other 64-bit MPCs, bin32/ and lib32/ for
# first-generation ones (One, Live, Live II, X, Key). Everything else is shared.

# Settings you can change.
ROTATION=270          # screen rotation; 90 shows the picture upside down
EXIT_NOTE=0x51        # button note on channel 1 (0x51 = STOP); see launch-log.txt for others
EXIT_HOLD_MS=1000     # how long to hold it (shorter = tap = main menu)
RIGHT_CLICK_MS=600    # hold a finger still this long for a right click (0 = off)
LOGS=0                # 1 = write launch-log.txt and scummvm-log.txt (troubleshooting);
                      # 0 = no logs, to spare the SD card

if ! mkdir "$LOCK" 2>/dev/null; then exit 0; fi
if [ "$LOGS" = 1 ]; then
  LOG="$DIR/launch-log.txt"; SVMLOG="$DIR/scummvm-log.txt"
  : > "$LOG" 2>/dev/null || LOG=/tmp/scummvm-launch-log.txt
else
  LOG=/dev/null; SVMLOG=/dev/null
fi

MPC_STOPPED=0
SVM=""
HELPER=""
rm -f "$DIR/PROBLEM.txt"
# What went wrong, in a file on the card that can be read on a computer.
problem() {
  echo "PROBLEM: $1" >> "$LOG"
  { echo "$(date): $1"; echo "$(uname -nrm)"; [ ! -f "$RUN/detail.txt" ] || cat "$RUN/detail.txt"; } > "$DIR/PROBLEM.txt"
}
finish() {
  [ -n "$HELPER" ] && kill "$HELPER" 2>/dev/null
  [ -n "$SVM" ] && kill "$SVM" 2>/dev/null
  if [ "$MPC_STOPPED" = 1 ]; then echo "== restarting MPC ==" >> "$LOG"; systemctl start acvs >> "$LOG" 2>&1; fi
  rm -rf "$RUN"
  echo "== done $(date 2>/dev/null) ==" >> "$LOG"
  sync
  rmdir "$LOCK" 2>/dev/null
}
trap finish EXIT INT TERM HUP

# Set key=value in the [scummvm] section of an ini file (adds the key or section if missing).
# Works in RAM and only rewrites the file on the card when something changed.
set_ini() {
  awk -v k="$1" -v v="$2" '
    BEGIN { done = 0; insec = 0 }
    /^\[/ { if (insec && !done) { print k "=" v; done = 1 } insec = ($0 == "[scummvm]"); print; next }
    insec && index($0, k "=") == 1 { if (!done) { print k "=" v; done = 1 } next }
    { print }
    END { if (!done) { if (!insec) print "[scummvm]"; print k "=" v } }
  ' "$3" > /tmp/scummvm-ini.new || return
  cmp -s /tmp/scummvm-ini.new "$3" || cp /tmp/scummvm-ini.new "$3"
  rm -f /tmp/scummvm-ini.new
}

case "$(uname -m)" in
  aarch64) BITS= ;;
  *) BITS=32 ;;
esac
echo "ScummVM launch $(date 2>/dev/null), $(uname -nrm)" >> "$LOG"
# USB drives and SD cards are mounted noexec: run the program and its libraries from /tmp (RAM).
rm -rf "$RUN"; mkdir -p "$RUN"
if ! cp -r "$DIR/bin$BITS" "$RUN/bin" 2>> "$LOG" || ! cp -r "$DIR/lib$BITS" "$RUN/lib" 2>> "$LOG"; then
  problem "Could not copy ScummVM to the MPC's memory. Is the whole ScummVM folder on the card?"; exit 1
fi
if [ -n "$BITS" ]; then
  # Libraries the Live III has in its system: only used if this MPC lacks them.
  for f in "$DIR/lib32-spare/"*; do
    n=$(basename "$f")
    [ -e "/lib/$n" ] || [ -e "/usr/lib/$n" ] || { echo "not on this MPC: $n" >> "$LOG"; cp "$f" "$RUN/lib/"; }
  done
fi
chmod -R 755 "$RUN"
if [ -n "$BITS" ] && [ -e /lib/ld-linux-armhf.so.3 ]; then
  # Can everything be loaded? If not, leave the MPC software alone.
  if ! LD_LIBRARY_PATH="$RUN/lib" /lib/ld-linux-armhf.so.3 --list "$RUN/bin/scummvm" > "$RUN/detail.txt" 2>&1 \
    || grep -q "not found" "$RUN/detail.txt"; then
    problem "ScummVM can't be loaded on this MPC. The MPC software was not stopped."; exit 1
  fi
  cat "$RUN/detail.txt" >> "$LOG"; rm -f "$RUN/detail.txt"
fi
mkdir -p "$DIR/saves" "$DIR/games"

INI="$DIR/scummvm.ini"
if [ ! -f "$INI" ]; then
  printf '[scummvm]\nfullscreen=true\nbrowser_lastpath=%s\n' "$DIR/games" > "$INI"
fi
set_ini rotation_mode "$ROTATION" "$INI"
# Makes a quit request (the exit button) return to the launcher instead of closing ScummVM.
set_ini gui_return_to_launcher_at_exit true "$INI"
set_ini mpc_right_click_hold_ms "$RIGHT_CLICK_MS" "$INI"

sync
MPC_STOPPED=1
systemctl stop acvs >> "$LOG" 2>&1
sleep 1
# First-generation MPCs: take the start picture off the display.
[ -n "$BITS" ] && command -v az0x-splashctl > /dev/null && az0x-splashctl drop-display >> "$LOG" 2>&1

# The first sound card with an output: 0 on the Live III, 1 on the MPC One (its buttons are card 0).
SND=$(awk -F'[-:]' '/playback/ { print $1 + 0 "," $2 + 0; exit }' /proc/asound/pcm 2>/dev/null)

export HOME="$DIR" LD_LIBRARY_PATH="$RUN/lib"
export SDL_VIDEODRIVER=kmsdrm SDL_AUDIODRIVER=alsa AUDIODEV="plughw:${SND:-0,0}"
echo "sound: $AUDIODEV" >> "$LOG"
# STOP taps send USR1: ignore it until ScummVM is ready for it (otherwise it would end ScummVM).
trap '' USR1
# Without logs, keep the last lines in memory, for PROBLEM.txt if it ends by itself.
OUT="$LOG"; KEEP=""
if [ "$LOGS" != 1 ] && mkfifo "$RUN/out" 2>/dev/null; then
  tail -n 100 < "$RUN/out" > "$RUN/detail.txt" &
  KEEP=$!; OUT="$RUN/out"
fi
"$RUN/bin/scummvm" --config="$INI" --logfile="$SVMLOG" \
  --savepath="$DIR/saves" --themepath="$DIR/share/themes" --extrapath="$DIR/share/engine-data" \
  --fullscreen >> "$OUT" 2>&1 &
SVM=$!

if [ -x "$RUN/bin/mpc-exit-button" ]; then
  "$RUN/bin/mpc-exit-button" "$SVM" "$EXIT_NOTE" "$EXIT_HOLD_MS" >> "$LOG" 2>&1 &
  HELPER=$!
else
  echo "bin/mpc-exit-button missing: no exit button" >> "$LOG"
fi

wait "$SVM"
STATUS=$?
echo "scummvm exit code: $STATUS" >> "$LOG"
SVM=""
[ -z "$KEEP" ] || wait "$KEEP"
# 137: force-quit by holding STOP
[ "$STATUS" = 0 ] || [ "$STATUS" = 137 ] || problem "ScummVM ended by itself (code $STATUS)."
exit 0
