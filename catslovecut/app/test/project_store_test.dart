import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/project_source.dart';
import 'package:catslovecut/core/project_store.dart';

void main() {
  test('titles become names Windows takes', () {
    String win(String s) => safeFileName(s, windows: true);
    expect(win('Dxmz 577 || 9:16'), 'Dxmz 577 __ 9_16');
    expect(win('cr/kredit: "a" <b>?*\\'), 'cr_kredit_ _a_ _b____');
    expect(win('@nyvzchi2 '), '@nyvzchi2');
    expect(win('Yuraprst☕️ v1.2.'), 'Yuraprst☕️ v1.2');
    expect(safeFileName('cr/a 9:16', windows: false), 'cr_a 9:16');
  });

  test(
    'moves in its own old projects and leaves other files alone',
    () async {
      final docs = Directory.systemTemp.createTempSync().path;
      File put(String path, String text) => File('$docs/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
      const id = '1797074415833941', pooled = '25c458a9db252606-3.mp4';
      put('projects/$id/project.xml', '<scene/>');
      final clip = put('media_pool/$pooled', 'abc');
      // An old file in the pool, which a clean-up would drop were it not in use.
      clip.setLastModifiedSync(DateTime(2020));
      Directory('$docs/projects/$id/media').createSync();
      Link('$docs/projects/$id/media/a.mp4').createSync(clip.path);
      // Someone else's work in a folder of the same name.
      final theirs = [
        put('projects/website/media/logo.png', 'logo'),
        put('projects/website/project.xml', '<other/>'),
        put('media_pool/notes.txt', 'notes'),
      ];

      final store = DiskProjectStore(Directory('$docs/CatsLoveCut/projects'));
      await store.adopt(Directory('$docs/projects'));

      final p = (await store.list()).single;
      expect(p.id, id);
      expect(File('${p.mediaDir}/a.mp4').readAsStringSync(), 'abc');
      expect(File('${store.pool}/$pooled').existsSync(), isTrue);
      expect(Directory('$docs/projects/$id').existsSync(), isFalse);
      for (final f in theirs) {
        expect(FileSystemEntity.isLinkSync(f.path), isFalse);
        expect(f.existsSync(), isTrue);
      }
      // Again, as at every launch.
      await store.adopt(Directory('$docs/projects'));
      expect(await store.list(), hasLength(1));
    },
    skip: Platform.isWindows ? 'needs symbolic links' : false,
  );

  test('keeps, lists by last change, rewrites and deletes projects', () async {
    final tmp = Directory.systemTemp.createTempSync();
    final store = DiskProjectStore(Directory('${tmp.path}/projects'));
    expect(await store.list(), isEmpty);

    final media = Directory('${tmp.path}/unpacked')..createSync();
    File('${media.path}/clip.mp4').writeAsBytesSync([7]);
    final a = await store.add(
      PickedProject('a.amproj', Uint8List.fromList([1]), mediaDir: media.path),
    );
    final b = await store.add(PickedProject('b.xml', Uint8List.fromList([2])));
    expect(media.existsSync(), isFalse);
    expect(File('${a.mediaDir}/clip.mp4').readAsBytesSync(), [7]);
    expect(Directory(b.mediaDir!).existsSync(), isFalse);

    // Rewriting a makes it the last changed.
    // File times can be whole seconds.
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    // A kept card picture lasts until the project is rewritten.
    expect(await store.thumbnail(a), isNull);
    await store.keepThumbnail(a, Uint8List.fromList([9]));
    expect(await store.thumbnail(a), [9]);
    await store.write(a, Uint8List.fromList([3]));
    expect(await store.thumbnail(a), isNull);
    expect(await store.list(), [a, b]);
    expect(await store.read(a), [3]);
    expect((await store.list()).first.mediaDir, a.mediaDir);

    // A duplicate is a new project, last changed, whose media outlive the original.
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final c = await store.duplicate(a, Uint8List.fromList([4]));
    expect(await store.list(), [c, a, b]);
    expect(await store.read(c), [4]);
    expect(File('${c.mediaDir}/clip.mp4').readAsBytesSync(), [7]);

    await store.delete(a);
    expect(await store.list(), [c, b]);
    expect(File('${c.mediaDir}/clip.mp4').existsSync(), isTrue);
    tmp.deleteSync(recursive: true);
  });
}
