#!/bin/sh
# Build am_core and am_render for iOS, build the Flutter app, and put both libraries in the app's
# Frameworks folder, where lib/core/am_core.dart and am_render.dart look.
#   build_ios.sh       a debug app for the Simulator
#   build_ios.sh ipa   an unsigned release IPA for iPhones, which sideloading tools sign (guide.md)
# Needs: rustup target aarch64-apple-ios-sim, or aarch64-apple-ios for the IPA. App assets come
# from build_android_core.sh.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
case "${1:-}" in
  "") target=aarch64-apple-ios-sim; app=build/ios/iphonesimulator/Runner.app ;;
  ipa) target=aarch64-apple-ios; app=build/ios/iphoneos/Runner.app ;;
  *) echo "usage: $0 [ipa]" >&2; exit 2 ;;
esac
# render/src/os/mac.m reads files with AVSampleCursor, iOS 16's.
export IPHONEOS_DEPLOYMENT_TARGET=16.0
# Panic messages name source files; keep this computer's user name out of them.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"
for crate in core render; do
  (cd "$root/$crate" && cargo build --release --lib --target $target)
done
cd "$root/app"
if [ "${1:-}" = ipa ]; then
  flutter build ios --release --no-codesign
else
  flutter build ios --simulator --debug
fi
for crate in core render; do
  lib="$app/Frameworks/libam_$crate.dylib"
  cp "$root/$crate/target/$target/release/libam_$crate.dylib" "$lib"
  install_name_tool -id "@rpath/libam_$crate.dylib" "$lib"
  codesign --force --sign - "$lib"
done
if [ "${1:-}" = ipa ]; then
  version=$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)
  out="$root/app/build/ios/Motive-$version-unsigned.ipa"
  tmp=$(mktemp -d)
  mkdir "$tmp/Payload"
  cp -R "$app" "$tmp/Payload/"
  rm -f "$out"
  (cd "$tmp" && zip -qry "$out" Payload)
  rm -r "$tmp"
  echo "$out"
else
  codesign --force --sign - --preserve-metadata=entitlements "$app"
  echo "$app"
fi
