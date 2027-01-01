#!/bin/bash
# For .github/workflows/release.yml: puts the assets tools/upload_assets.sh uploaded in app/assets/am.
set -eu
cd "$(dirname "$0")/.."
gh release download build-assets -p am-assets.tar.gz
mkdir -p app/assets
tar -xzf am-assets.tar.gz -C app/assets
rm am-assets.tar.gz
