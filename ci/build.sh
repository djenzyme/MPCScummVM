#!/bin/bash
# Builds SDL, ScummVM (with patches/) and the STOP button helper, inside debian:bookworm.
# 64-bit on an ARM machine; 32-bit, for first-generation MPCs, after ci/cross-arm32.sh.
# usage: SCUMMVM_REF=v2.9.1 SDL_REF=release-2.32.10 ci/build.sh <output dir>
#   -> <output dir>/{bin,lib} or {bin32,lib32,lib32-spare}, and share/ (themes, engine data; the same for both)
set -euxo pipefail
ROOT=$(pwd); OUT=$(realpath -m "$1"); W=$(mktemp -d); SDL=/opt/sdl2
BITS=; HOST=(); HELPER=(); MACHINE=AArch64
if [ -n "${MPC_ARM32:-}" ]; then
  BITS=32; MACHINE=ARM
  # RK3288: Cortex-A17 with NEON. 64-bit file sizes and inode numbers, which 32-bit programs must ask for.
  export CFLAGS="-mcpu=cortex-a17 -mfpu=neon-vfpv4 -mfloat-abi=hard -D_FILE_OFFSET_BITS=64"
  export CXXFLAGS="$CFLAGS"
  HOST=(--host=arm-linux-gnueabihf --enable-ext-neon)
  HELPER=(-marm -mcpu=cortex-a17)
fi
MA=$(gcc -print-multiarch)

# --- SDL: KMS/DRM video, ALSA sound, no desktop window systems. The MPC's own graphics and sound libraries
# (libdrm, libgbm, libEGL, libGLESv2, libasound, libudev) are loaded at run time (*_SHARED), so they match its GPU driver.
git clone -q --depth 1 --branch "$SDL_REF" https://github.com/libsdl-org/SDL "$W/sdl"
cmake -S "$W/sdl" -B "$W/sdl/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$SDL -DCMAKE_INSTALL_LIBDIR=lib \
  -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TEST=OFF -DSDL_TESTS=OFF \
  -DSDL_KMSDRM=ON -DSDL_KMSDRM_SHARED=ON -DSDL_OPENGLES=ON -DSDL_OPENGL=OFF \
  -DSDL_X11=OFF -DSDL_WAYLAND=OFF -DSDL_VULKAN=OFF -DSDL_DIRECTFB=OFF -DSDL_RPI=OFF \
  -DSDL_ALSA=ON -DSDL_ALSA_SHARED=ON -DSDL_PULSEAUDIO=OFF -DSDL_PIPEWIRE=OFF \
  -DSDL_JACK=OFF -DSDL_SNDIO=OFF -DSDL_LIBUDEV=ON -DSDL_DBUS=OFF -DSDL_IBUS=OFF
cmake --build "$W/sdl/build" -j"$(nproc)" > /dev/null
cmake --install "$W/sdl/build" > /dev/null
for d in VIDEO_DRIVER_KMSDRM AUDIO_DRIVER_ALSA INPUT_LINUXEV; do grep -E "#define SDL_$d " $SDL/include/SDL2/SDL_config.h; done

# --- ScummVM
git clone -q --depth 1 --branch "$SCUMMVM_REF" https://github.com/scummvm/scummvm "$W/scummvm"
cd "$W/scummvm"
# Made for v2.9.1; the build stops here if another version doesn't accept it.
git apply --verbose "$ROOT/patches/scummvm-2.9.1-mpc.patch"
export PATH=$SDL/bin:$PATH PKG_CONFIG_PATH=$SDL/lib/pkgconfig
./configure "${HOST[@]}" --enable-release --disable-debug || { tail -n 80 config.log; exit 1; }
make -j"$(nproc)" > "$W/make.log" 2>&1 || { grep -nE -A5 'error:|Error [0-9]' "$W/make.log" | head -n 80; exit 1; }

# --- package
B="$OUT/bin$BITS"; L="$OUT/lib$BITS"
mkdir -p "$B" "$L" "$OUT/share/themes" "$OUT/share/engine-data"
strip -o "$B/scummvm" scummvm
gcc -O2 -Wall -ffreestanding -nostdlib -static -no-pie -fno-stack-protector "${HELPER[@]}" \
  -o "$B/mpc-exit-button" "$ROOT/mpc/mpc-exit-button.c"
strip "$B/mpc-exit-button"
cp gui/themes/*.zip gui/themes/*.dat "$OUT/share/themes/" 2>/dev/null || true
cp -r dists/engine-data/. "$OUT/share/engine-data/"
cp -L $SDL/lib/libSDL2-2.0.so.0 "$L/"

# Every library ScummVM needs, except those the MPC has. (Read from the files: ldd can't run 32-bit programs here.)
CORE='^(ld-linux.*|libc\.so.*|libm\.so.*|libmvec.*|libpthread.*|libdl\.so.*|librt\.so.*|libresolv.*|libstdc\+\+.*|libgcc_s.*|libasound.*|libdrm.*|libgbm.*|libEGL.*|libGLES.*|libudev.*|libSDL2.*)$'
# Seen in the Live III's system. Not checked on first-generation MPCs: carried along there, used only if missing (run.sh).
SPARE='^(libz\.so.*|libpng16.*|libfreetype.*|liblzma.*|libzstd.*)$'
needed() { readelf -d "$1" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'; }
declare -A seen=()
queue=("$B/scummvm")
while [ ${#queue[@]} -gt 0 ]; do
  f=${queue[0]}; queue=("${queue[@]:1}")
  for n in $(needed "$f"); do
    [ -z "${seen[$n]:-}" ] || continue
    seen[$n]=1
    if [[ $n =~ $CORE ]]; then echo "using the MPC's: $n"; continue; fi
    p=; for d in "/lib/$MA" "/usr/lib/$MA"; do [ ! -e "$d/$n" ] || { p="$d/$n"; break; }; done
    [ -n "$p" ] || { echo "library not found: $n (for $f)"; exit 1; }
    queue+=("$p")
    if [[ $n =~ $SPARE ]]; then
      echo "using the MPC's: $n"
      [ -z "$BITS" ] || { mkdir -p "$OUT/lib32-spare"; cp -L "$p" "$OUT/lib32-spare/$n"; }
    else
      cp -L "$p" "$L/$n"; echo "bundled: $n"
    fi
  done
done
for d in "$L" "$OUT/lib32-spare"; do [ ! -d "$d" ] || strip --strip-unneeded "$d"/*; done

# Refuse to package the wrong kind of program, or anything that needs a newer glibc or libstdc++ than the MPC has.
all=("$B"/* "$L"/*); [ -z "$BITS" ] || all+=("$OUT/lib32-spare"/*)
for f in "${all[@]}"; do readelf -h "$f" | grep -qE "Machine: +$MACHINE\$" || { echo "wrong processor: $f"; exit 1; }; done
maxver() { for f in "${all[@]}"; do objdump -T "$f" 2>/dev/null || true; done | grep -oE "$1"'_[0-9.]+' | sed "s/$1_//" | sort -uV | tail -n 1; }
G=$(maxver GLIBC); X=$(maxver GLIBCXX)
echo "needs glibc $G (MPC has 2.39), libstdc++ GLIBCXX $X (MPC has 3.4.32)"
[ "$(printf '%s\n2.39\n' "$G" | sort -V | tail -n 1)" = 2.39 ]
[ "$(printf '%s\n3.4.32\n' "$X" | sort -V | tail -n 1)" = 3.4.32 ]
ls -la "$B" "$L"; du -sh "$OUT"
rm -rf "$W"
