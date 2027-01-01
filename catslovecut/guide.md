# Installing CatsLoveCut

Download the file for your device from
[Releases](https://github.com/coflyn/Motive/releases).

| Device | File | Needs |
| --- | --- | --- |
| iPhone, iPad | `.ipa` | iOS 16 or newer, and a Mac or Windows PC |
| Android | `.apk` | Android 8 or newer, 64-bit ARM |
| Mac | `.dmg` | Apple silicon, macOS 11 or newer |
| Windows | `.exe` | 64-bit Windows |

## iPhone and iPad

CatsLoveCut is not in the App Store. The `.ipa` is unsigned, and iOS only opens
signed apps, so you sign it with your own Apple Account while installing it.
This is called sideloading. A free Apple Account is enough.

CatsLoveCut has only been tested in Apple's iPhone Simulator, not on a real iPhone.
Please report what breaks in
[Issues](https://github.com/coflyn/Motive/issues).

### Before you start

- Get a sideloading tool, and only from its own site:
  [Sideloadly](https://sideloadly.io) or
  [AltStore Classic](https://faq.altstore.io). Both run on Mac and Windows.
- The tool asks for your Apple Account password, because it requests the
  signature from Apple for you. These tools are not made by CatsLoveCut or Apple. If
  you would rather not use your main account, make a second one for this.
- Have a USB cable. The first install needs one.

### With Sideloadly

1. Connect the iPhone to the computer, unlock it and tap Trust.
2. Open Sideloadly and drag the `.ipa` into its window.
3. Choose your iPhone, enter your Apple Account and click Start.
4. Sign in when it asks, and wait until it says Done.

### With AltStore Classic

1. Install AltServer on the computer and AltStore on the iPhone, as its
   [guide](https://faq.altstore.io) describes.
2. Save the `.ipa` to Files on the iPhone.
3. In AltStore, open My Apps, tap + and choose the `.ipa`.

### The first time you open it

1. In Settings > General > VPN & Device Management, tap your Apple Account and
   then Trust.
2. In Settings > Privacy & Security, turn on Developer Mode. The iPhone
   restarts. This switch only appears after a sideloaded app is installed.
3. Open CatsLoveCut.

### Limits of a free Apple Account

These come from Apple, not from CatsLoveCut.

- The app stops opening after 7 days. Install the same `.ipa` again, or refresh
  it in AltStore, with the same Apple Account. Do not delete CatsLoveCut first:
  your projects are inside it and would be deleted too.
- At most three sideloaded apps can be active on one device.

A paid Apple Developer account signs for a year and has no three-app limit.

### Not on iOS yet

The add menu does not list what is on the device. Its file picker takes photos
and videos from Photos, and sounds from Files.

Stay in CatsLoveCut while it exports. Switching to another app can make the export
fail.

## Android

1. Open the `.apk` and allow your browser or file manager to install apps when
   Android asks.
2. If Play Protect warns about an unknown app, tap More details and then
   Install anyway.

On Android 9 and older, Android asks for storage access the first time you save
an export.

## Mac

1. Open the `.dmg` and drag CatsLoveCut onto Applications.
2. Open it. macOS refuses the first time, because the app has no paid developer
   certificate.
3. Go to System Settings > Privacy & Security and click Open Anyway.

## Windows

1. Install the
   [Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe) from
   Microsoft if CatsLoveCut says a DLL is missing.
2. Open the `.exe`. In the blue SmartScreen window, click More info and then
   Run anyway.
3. Follow the installer. It installs CatsLoveCut for your account only, so it does
   not ask for an administrator.

Uninstalling CatsLoveCut keeps your projects in `Documents/CatsLoveCut`.

## Updating

CatsLoveCut tells you at launch when a newer release is on GitHub, and opens its
page. Install the new file over the old app, without uninstalling. On iPhone,
use the same Apple Account as before.

Make a backup first in Settings > Backup & Restore.
