#!/bin/bash
# Runs the finished 32-bit package in an emulator (qemu) with its real run.sh, on a pretend MPC One: a home-made test game, STOP
# tapped and held, a failed start. No real display, sound or touch: only an MPC can show whether those work.
# usage, as root in the 32-bit build container: ci/smoke-test-gen1.sh <folder with Launchers/>
set -uo pipefail
PKG=$(realpath "$1"); HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d); mkdir "$W/fake" "$W/real" "$W/frames" "$W/shots"
cp -r "$PKG/Launchers" "$W/"; L="$W/Launchers/ScummVM"; cp "$L/bin32/"* "$W/real/"
fail() { echo "FAIL: $1"; for f in "$L/launch-log.txt" "$L/scummvm-log.txt" "$L/PROBLEM.txt" "$W/systemctl.log"; do [ ! -f "$f" ] || { echo "--- $f"; tail -n 60 "$f"; }; done; exit 1; }

echo "== libraries"
QEMU=qemu-arm-static
LD_LIBRARY_PATH="$L/lib32" $QEMU /lib/ld-linux-armhf.so.3 --list "$W/real/scummvm" | tee "$W/ldd"
! grep -q "not found" "$W/ldd" || fail "missing library"
LD_LIBRARY_PATH="$L/lib32" $QEMU "$W/real/scummvm" --version | tee "$W/version" || fail "--version"
echo "engines: $(LD_LIBRARY_PATH="$L/lib32" $QEMU "$W/real/scummvm" --list-engines | tail -n +3 | wc -l)"

echo "== run.sh on a pretend MPC One"
printf '#!/bin/sh\necho "$*" >> %s/systemctl.log\n' "$W" > "$W/fake/systemctl"
printf '#!/bin/sh\necho "splash $*" >> %s/systemctl.log\n' "$W" > "$W/fake/az0x-splashctl"
printf '#!/bin/sh\ncase "$1" in -m) echo armv7l ;; -*) echo "Linux mpc-one armv7l" ;; *) exec /bin/uname ;; esac\n' > "$W/fake/uname"
printf '01-00: ACVA PCM : ACVA PCM : playback 1 : capture 1\n' > "$W/pcm"   # the MPC One's sound cards
cat > "$L/bin32/scummvm" <<EOF
#!/bin/sh
echo "\$AUDIODEV \$SDL_VIDEODRIVER" > $W/sound
export SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy SDL_VIDEO_DUMMY_SAVE_FRAMES=1
cd $W/frames
exec $(command -v $QEMU) $W/real/scummvm "\$@" \$(cat $W/args)
EOF
printf '#!/bin/sh\nexec %s %s "$@"\n' "$(command -v $QEMU)" "$W/real/mpc-exit-button" > "$L/bin32/mpc-exit-button"
chmod 755 "$W/fake/"* "$L/bin32/"*
# only in this copy: logs on; the sound cards from above; the loader check can't read the stand-ins made above
sed -i 's/^LOGS=0/LOGS=1/; s#-e /lib/ld-linux-armhf.so.3 #-e /none #; '"s#/proc/asound/pcm#$W/pcm#" "$L/run.sh"
export PATH="$W/fake:$PATH" AZ0X_SCRIPT_SRCDIR="$L"

# STOP button: without a sequencer the helper reads raw MIDI from here
mkdir -p /dev/snd; [ -e /dev/snd/midiC0D0 ] || mkfifo /dev/snd/midiC0D0
[ -p /dev/snd/midiC0D0 ] || { echo "real MIDI device here: not running this test"; exit 1; }
exec 9<> /dev/snd/midiC0D0
stop() { printf '\x90\x51\x7f' >&9; sleep "$1"; printf '\x90\x51\x00' >&9; }
# keep only the newest pictures
( while sleep 0.2; do ls "$W/frames" | sort -t- -k2 | head -n -3 | (cd "$W/frames" && xargs -r rm -f); done ) & JANITOR=$!
trap 'kill $JANITOR 2>/dev/null' EXIT
running() { kill -0 "$(cat /tmp/mpc-test.pid)" 2>/dev/null; }
settle() { # wait until the picture has not changed for 4 s (at most 120 s), then keep it as $1
  local old= new= f= same=0 i
  for i in $(seq 240); do
    sleep 0.5; f=$(ls "$W/frames" | sort -t- -k2 | tail -n 1)
    [ -z "$f" ] || new=$(md5sum < "$W/frames/$f" 2>/dev/null)   # menus are drawn again all the time: compare contents
    if [ -n "$new" ] && [ "$new" = "$old" ]; then same=$((same+1)); else same=0; fi
    [ $same -lt 8 ] || break; old=$new
    running || fail "ScummVM is not running ($1)"
  done
  [ -n "$new" ] || fail "no picture ($1)"
  f=$(ls "$W/frames" | sort -t- -k2 | tail -n 2 | head -n 1); cp "$W/frames/$f" "$W/shots/$1.bmp"; echo "picture $1: $f"
}
start() { : > "$W/systemctl.log"; rm -f "$W/frames/"*; sh "$L/run.sh" & echo $! > /tmp/mpc-test.pid; }
ended() { local i; for i in $(seq 120); do running || return 0; sleep 0.5; done; return 1; }

echo "--path=$HERE/test-game --auto-detect" > "$W/args"
start; settle game
[ "$(cat "$W/sound")" = "plughw:1,0 kmsdrm" ] || fail "sound card: $(cat "$W/sound")"
stop 0.2; settle menu; running || fail "tapping STOP ended ScummVM"
cmp -s "$W/shots/game.bmp" "$W/shots/menu.bmp" && fail "tapping STOP did nothing"
stop 1.6; settle launcher; running || fail "holding STOP in a game did not go back to the launcher"
cmp -s "$W/shots/menu.bmp" "$W/shots/launcher.bmp" && fail "holding STOP did nothing"
stop 1.6; ended || fail "holding STOP in the launcher did not quit"
grep -q "scummvm exit code: 0" "$L/launch-log.txt" || fail "exit code"
[ "$(cat "$W/systemctl.log")" = "$(printf 'stop acvs\nsplash drop-display\nstart acvs')" ] || fail "MPC software not stopped and restarted"
[ ! -e "$L/PROBLEM.txt" ] && [ ! -e /tmp/mpc-scummvm.lock ] && [ ! -e /tmp/scummvm-run ] || fail "left something behind"
grep -E '^(rotation_mode|gui_return)' "$L/scummvm.ini"

echo "== a start that fails, without logs"
sed -i 's/^LOGS=1/LOGS=0/' "$L/run.sh"
printf '#!/bin/sh\necho "pretend crash"\nexit 3\n' > "$L/bin32/scummvm"
start; ended || fail "hangs after a failed start"
cat "$L/PROBLEM.txt" || fail "no PROBLEM.txt"
grep -q "code 3" "$L/PROBLEM.txt" && grep -q "pretend crash" "$L/PROBLEM.txt" || fail "PROBLEM.txt"
[ "$(tail -n 1 "$W/systemctl.log")" = "start acvs" ] || fail "MPC software not restarted after a failed start"
for s in game menu launcher; do echo "PICTURE $s"; python3 -I "$HERE/bmp2png.py" "$W/shots/$s.bmp" | base64 -w 200; echo "END $s"; done
echo "gen 1 smoke test passed"
