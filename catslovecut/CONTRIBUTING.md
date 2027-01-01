# Contributing to CatsLoveCut

Bug reports, fixes and small improvements are welcome. Write in English or
Indonesian.

## Report a bug

Open an [issue](https://github.com/coflyn/Motive/issues) with:

- Your device, its system version, and the CatsLoveCut version.
- What you did, what happened, and what you expected.
- A screenshot or a short recording.
- The error log, if it has anything: Settings > Error Log.
- The project file, if only one project is affected. Issues are public, so
  remove anything private first.

One issue per bug is easier to follow.

## Change the code

1. For anything larger than a fix, open an issue first so we can agree on it
   before you spend time on it.
2. Fork the repository and make a branch from `main`.
3. Make the change, and add a test when it adds logic.
4. Run the checks below.
5. Open a pull request to `main`. Say what changed, why, and which devices you
   tried it on. Link the issue it fixes.

## Rules

- One change per pull request. Leave unrelated formatting and refactoring out.
- CatsLoveCut follows Alight Motion's behaviour. When you change how something works
  or looks, say how Alight Motion does it.
- A project saved by Motive must still open in Alight Motion.
- Do not commit files taken from Alight Motion, signing keys, or projects with
  personal data. `app/assets/am/` and `re/` are ignored by git for this reason.
- Ask before you add a dependency.

## Set up

You need Flutter 3.44.0 and Rust 1.97.1. Each script in `tools/` lists what else
it needs at the top. On Windows, start with `tools/setup_windows.ps1`.

The app also needs effect, shape and icon files that are not in git. With the
[GitHub CLI](https://cli.github.com) signed in, this downloads them to
`app/assets/am/`:

```bash
tools/fetch_assets.sh
```

Then build for one platform:

| Platform | Command |
| --- | --- |
| Android | `CI=1 tools/build_android_core.sh`, then `flutter build apk --release --target-platform android-arm64` in `app/` |
| Mac | `sh tools/build_macos.sh` |
| iOS | `sh tools/build_ios.sh` |
| Windows | `tools\build_windows.ps1` |

`CI=1` makes the Android script use the files you downloaded. Your APK gets a
debug key, so it cannot update an installed release. Back up your projects
before you uninstall one to try the other.

## Where things are

| Folder | What it holds |
| --- | --- |
| `app/` | The Flutter app, and the native code of each platform |
| `core/` | Reading, editing and writing projects (Rust) |
| `render/` | Drawing, sound and export (Rust) |
| `fixtures/` | Projects the tests read, with personal data removed |
| `tools/` | Build scripts |

## Checks

```bash
(cd core && cargo test)
```

```bash
(cd render && cargo test)
```

```bash
(cd app && flutter analyze && flutter test)
```

Some tests compare with files that only the maintainer has. They are skipped
without them.
