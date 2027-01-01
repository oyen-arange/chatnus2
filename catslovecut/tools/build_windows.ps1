# Build am_core and am_render for Windows, build the Flutter app, and put both DLLs
# beside motive.exe, where lib/core/am_core.dart and am_render.dart look first.
# Needs Rust (MSVC), Flutter, and Visual Studio with "Desktop development with C++".
# App assets (app/assets/am) are not in git: copy them from a machine that has them.
# Usage: powershell -ExecutionPolicy Bypass -File tools\build_windows.ps1 [release|profile|debug]
param([ValidateSet("release", "profile", "debug")][string]$Mode = "release")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot

if (-not (Test-Path "$root\app\assets\am\effects")) {
  throw "app\assets\am is missing: copy it from the Mac, it is not in git"
}
# Panic messages name source files; keep this computer's user name out of them.
$env:CARGO_ENCODED_RUSTFLAGS = "--remap-path-prefix=$env:USERPROFILE=~"
foreach ($crate in "core", "render") {
  Push-Location "$root\$crate"
  cargo build --release --lib
  if ($LASTEXITCODE) { throw "cargo build failed in $crate" }
  Pop-Location
}
Push-Location "$root\app"
flutter build windows "--$Mode"
if ($LASTEXITCODE) { throw "flutter build windows failed" }
Pop-Location

$out = "$root\app\build\windows\x64\runner\" + $Mode.Substring(0, 1).ToUpper() + $Mode.Substring(1)
foreach ($crate in "core", "render") {
  Copy-Item "$root\$crate\target\release\am_$crate.dll" $out
}
Write-Output "$out\motive.exe"
