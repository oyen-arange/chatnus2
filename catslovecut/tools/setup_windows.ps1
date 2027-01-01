# One command for a fresh Windows PC: installs what Motive needs to build (with winget), then
# runs tools/build_windows.ps1. Run it again at any time; it skips what is already installed.
# Usage, from the Motive folder in PowerShell:
#   powershell -ExecutionPolicy Bypass -File tools\setup_windows.ps1
# Visual Studio Build Tools asks for admin rights once. The first run takes 30 to 60 minutes.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$flutterVersion = "3.44.0"  # the Mac's version; another may not build this app

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
  throw "winget is missing: install 'App Installer' from the Microsoft Store, then run this again"
}

function Refresh-Path {
  $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" +
              [Environment]::GetEnvironmentVariable("Path", "User")
}

function Install($id, $extra = @()) {
  Write-Host "Installing $id ..."
  winget install --id $id --exact --silent --accept-package-agreements --accept-source-agreements @extra
  # winget answers non-zero when the package is already there; the checks below decide.
  Refresh-Path
}

# Visual Studio's C++ compiler and Windows SDK, for Flutter's runner and Rust's C parts.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$hasCpp = (Test-Path $vswhere) -and
  (& $vswhere -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath)
if (-not $hasCpp) {
  Install "Microsoft.VisualStudio.2022.BuildTools" @("--override",
    "--wait --passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended")
}

if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Install "Git.Git" }

if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
  Install "Rustlang.Rustup"
  if (-not (Get-Command rustup -ErrorAction SilentlyContinue)) {
    $env:Path += ";$env:USERPROFILE\.cargo\bin"
  }
  rustup default stable-msvc
}

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
  $flutter = "$env:LOCALAPPDATA\flutter"
  if (-not (Test-Path "$flutter\bin\flutter.bat")) {
    Write-Host "Downloading Flutter $flutterVersion ..."
    git clone --depth 1 --branch $flutterVersion https://github.com/flutter/flutter.git $flutter
    if ($LASTEXITCODE) { throw "could not download Flutter" }
  }
  $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
  [Environment]::SetEnvironmentVariable("Path", "$userPath;$flutter\bin", "User")
  Refresh-Path
}

foreach ($tool in "cargo", "flutter") {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
    throw "$tool is still missing; close PowerShell, open a new one and run this again"
  }
}

& "$PSScriptRoot\build_windows.ps1"
