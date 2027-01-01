#!/bin/bash
# For .github/workflows/release.yml: installs the Flutter ($FLUTTER) and Rust ($RUST) versions named
# there, with the Rust targets given.
set -eu
rustup toolchain install "$RUST" --profile minimal
rustup default "$RUST"
rustup target add "$@"
git clone -q --depth 1 -b "$FLUTTER" https://github.com/flutter/flutter.git "$RUNNER_TEMP/flutter"
echo "$RUNNER_TEMP/flutter/bin" >> "$GITHUB_PATH"
"$RUNNER_TEMP/flutter/bin/flutter" --version
