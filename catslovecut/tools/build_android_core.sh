#!/bin/sh
# Build am_core and am_render for Android and place the .so files where Gradle packages them,
# then copy Alight Motion's effect and shape XML and the text fonts (from the git-ignored re/ folder)
# into the app.
# Needs: rustup target aarch64-linux-android (arm64 phones, and emulators on Apple silicon),
# cargo-ndk, and libclang on the host (rquickjs generates its Android bindings with bindgen).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
: "${ANDROID_NDK_HOME:=$(ls -d "$HOME"/Library/Android/sdk/ndk/* 2>/dev/null | sort -V | tail -1)}"
export ANDROID_NDK_HOME
# Panic messages name source files; keep this computer's user name out of them.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"
export CFLAGS="-ffile-prefix-map=$HOME=~"
for crate in core render; do
  (cd "$root/$crate" && cargo ndk -P 26 -t arm64-v8a \
    -o "$root/app/android/app/src/main/jniLibs" build --release --lib)
done
src="$root/re/extracted/assets"
dst="$root/app/assets/am"
# CI has no re/ and brings the finished assets (.github/workflows/release.yml).
if [ -n "${CI:-}" ] && [ -d "$dst/effects" ]; then exit 0; fi
[ -d "$src/effects" ] || { echo "missing $src: extract the AM APK first" >&2; exit 1; }
rm -rf "$dst"
[ -d "$root/re/res-out/res" ] || apktool d -s -f "$(ls "$root"/re/apk/*/base.apk | tail -1)" -o "$root/re/res-out"
for d in effects shapes; do
  mkdir -p "$dst/$d"
  cp "$src/$d"/*.xml "$dst/$d/"
done
# Images effects sample (`<texture src>`), at their paths under effects/.
grep -ho '<texture[^>]* src="[^"]*"' "$src/effects"/*.xml | sed -E 's/.* src="([^"]*)".*/\1/' | sort -u |
  while read -r f; do
    mkdir -p "$dst/effects/$(dirname "$f")"
    cp "$src/effects/$f" "$dst/effects/$f"
  done
# The names and labels effects and shapes use (`@am:string/…`), for the Effects and Edit Shape
# panels (render/src/effects.rs `catalog`).
python3 - "$root/re/res-out/res/values/strings.xml" "$dst/effects" <<'PY'
import json, pathlib, re, sys, xml.etree.ElementTree as ET
used = set()
for f in [*pathlib.Path(sys.argv[2]).glob('*.xml'), *pathlib.Path(sys.argv[2], '../shapes').glob('*.xml')]:
    used |= set(re.findall(r'@(?:am:)?string/([A-Za-z0-9_]+)', f.read_text()))
strings = {e.get('name'): ''.join(e.itertext()).replace("\\'", "'")
           for e in ET.parse(sys.argv[1]).getroot().iter('string') if e.get('name') in used}
(pathlib.Path(sys.argv[2]) / 'strings.json').write_text(json.dumps(strings, ensure_ascii=False))
PY
# The effect browser's thumbnails (assets/effects/thumb in the APK), outside effects/ so the app
# does not extract them to disk.
mkdir -p "$dst/thumb"
unzip -q -o -j "$(ls "$root"/re/apk/*/base.apk | tail -1)" 'assets/effects/thumb/*' -d "$dst/thumb"
# AM's font catalog (res/raw/fontdb.json) and the Font Browser's bundled previews
# (assets/fontthumb), outside effects/ so the app does not extract them to disk.
cp "$root/re/res-out/res/raw/fontdb.json" "$dst/fontdb.json"
mkdir -p "$dst/fontthumb"
cp "$root"/re/res-out/assets/fontthumb/*.webp "$dst/fontthumb/"
# Fonts text layers name (AM's default Roboto); see render/src/text.rs `font_file`.
mkdir -p "$dst/fonts"
cp "$src/fonts"/*.ttf "$dst/fonts/"
# A hash of what the app extracts, so it extracts again when any of it changes (am_render.dart).
find "$dst/effects" "$dst/shapes" "$dst/fonts" -type f | LC_ALL=C sort | xargs cat | shasum | cut -c1-16 > "$dst/effects/version.txt"
# AM's own icons, only those the app's Dart code names: quoted ic_, ac_, cap_, join_ and gradation_ names and
# add_layer_button and icon_add_color. Resources come from apktool's decode of the base APK.
names=$(grep -rhoE "'((ic|ac|cap|join|gradation)_[a-z0-9_]+|add_layer_button|icon_add_color)'" "$root/app/lib" | tr -d "'" | sort -u | paste -sd, -)
python3 "$root/tools/am_icons.py" --only "$names" "$root/re/res-out/res" "$dst/icons"
# Space Grotesk, the face of AM's project list, for the app's own start screen (pubspec fonts).
mkdir -p "$dst/ui-fonts"
cp "$root"/re/res-out/res/font/spacegrotesk_*.ttf "$dst/ui-fonts/"
