# Changelog

## 0.1.1

- Android 9 and older: the add menu lists sounds, photos and videos have
  thumbnails, and exports can be saved to the gallery.
- Android: when the GPU cannot draw straight to the screen, the preview uses a
  slower way instead of staying empty, and the reason goes to the error log.
- A layer whose Scale went down to 0 can be made larger again.

## 0.1.0

The first release, for Android, iOS, Mac (Apple silicon) and Windows. The iOS
app is unsigned and has not been tried on a real iPhone; guide.md explains how
to install it.

- Open, edit and save Alight Motion projects, from XML, `.amproj` or a share
  link.
- Export MP4, GIF, an image sequence, a PNG frame, XML or an `.amproj` package.
- Motive says at launch when a newer release is on GitHub.
- On Mac and Windows, projects are now in `Documents/Motive`. Test builds kept
  them in `Documents/projects`; Motive moves those the first time it opens.

If you used a test build:

- Android: this release has a new signing key, so the old app must be
  uninstalled first, and that deletes its projects. Make a backup in Settings >
  Backup & Restore, install, then restore it.
- Mac and Windows: settings start over, and imported fonts have to be imported
  again. Projects stay.
