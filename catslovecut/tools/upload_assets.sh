#!/bin/sh
# Uploads app/assets/am, which is not in git, to the repository's build-assets pre-release, where
# the release workflow takes it from. Run it again after build_android_core.sh changes those files.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
COPYFILE_DISABLE=1 tar -czf "$tmp/am-assets.tar.gz" --exclude .DS_Store -C app/assets am
gh release view build-assets > /dev/null 2>&1 ||
  gh release create build-assets --prerelease --title "Build assets" --notes "Files the release workflow needs. Not a version of Motive."
gh release upload build-assets "$tmp/am-assets.tar.gz" --clobber
rm -r "$tmp"
