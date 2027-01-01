#!/bin/sh
# Packs the Mac app build_macos.sh made into a DMG with a link to Applications: make_dmg.sh out.dmg
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
# ditto keeps the app's links and signature.
ditto "$root/app/build/macos/Build/Products/Release/motive.app" "$tmp/Motive.app"
ln -s /Applications "$tmp/Applications"
hdiutil create -quiet -ov -volname Motive -srcfolder "$tmp" -format UDZO "$1"
rm -r "$tmp"
