import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/media_import.dart';

void main() {
  test('lists a desk\'s media from the standard folders, newest first', () {
    final home = Directory.systemTemp.createTempSync('desk_media');
    addTearDown(() => home.deleteSync(recursive: true));
    File touch(String path, int minute) {
      final f = File('${home.path}/$path')..createSync(recursive: true);
      f.setLastModifiedSync(DateTime(2026, 1, 1, 0, minute));
      return f;
    }

    touch('Pictures/old.jpg', 1);
    touch('Movies/clips/new.mov', 5);
    touch('Downloads/song.mp3', 3);
    touch('Downloads/notes.txt', 4);
    touch('Pictures/.hidden.png', 6);
    touch('Pictures/Photos Library.photoslibrary/inside.jpg', 7);
    touch('Pictures/Trip 2.0/kept.png', 2);
    touch('Music/track.wav', 2);

    final media = listDeskMedia(home.path, audio: false);
    expect([for (final m in media) m.name], ['new.mov', 'kept.png', 'old.jpg']);
    expect(media.first.mime, 'video/quicktime');
    expect(media.first.uri, endsWith('Movies/clips/new.mov'));

    final sounds = listDeskMedia(home.path, audio: true);
    expect([for (final m in sounds) m.name], ['song.mp3', 'track.wav']);
  });
}
