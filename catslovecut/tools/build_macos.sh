#!/bin/sh
# Build am_core and am_render for the Mac, build the Flutter app, and put both libraries in the
# app bundle's Frameworks folder, where lib/core/am_core.dart and am_render.dart look first.
# Args go to `flutter build macos` (default --release). App assets come from build_android_core.sh.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
# Panic messages name source files; keep this computer's user name out of them.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"
for crate in core render; do
  (cd "$root/$crate" && cargo build --release --lib)
done
cd "$root/app"
flutter build macos "${@:---release}"
case " $* " in *" --debug "*) mode=Debug ;; *" --profile "*) mode=Profile ;; *) mode=Release ;; esac
for app in "build/macos/Build/Products/$mode/motive.app"; do
  mkdir -p "$app/Contents/Frameworks"
  for crate in core render; do
    lib="$app/Contents/Frameworks/libam_$crate.dylib"
    cp "$root/$crate/target/release/libam_$crate.dylib" "$lib"
    install_name_tool -id "@rpath/libam_$crate.dylib" "$lib"
    codesign --force --sign - "$lib"
  done
  # The bundle's seal must cover the new files.
  codesign --force --sign - --preserve-metadata=entitlements "$app"
  echo "$app"
done
