// Exports a clip with the real renderer and plays it back through it. Needs what
// am_render_test.dart needs; skipped without it.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/rendered_video.dart';

void main() {
  const assets = '../re/extracted/assets';

  testWidgets(
    'plays an exported video to its end, seeks and loops',
    (t) async {
      await t.runAsync(() async {
        final dir = Directory.systemTemp.createTempSync();
        final file = File('${dir.path}/Clip #1 100%.mp4');
        // Red for the first half, then blue.
        final v = await Viewer.open(
          utf8.encode(
            '<scene width="320" height="180" fps="30" bgcolor="#ff0000ff">'
            '<shape id="1" startTime="0" endTime="500" fillType="color" s=".rect">'
            '<transform><location value="160.0,90.0,0.0" /></transform><fillColor value="#ffff0000" />'
            '<property name="size" type="vec2" value="320.0,180.0" /></shape>'
            '<shape id="2" startTime="0" endTime="1000" s=".rect"><transform><location value="900.0,900.0,0.0" /></transform>'
            '<property name="size" type="vec2" value="1.0,1.0" /></shape></scene>',
          ),
          assets,
        );
        await v.export(file.path, {'kind': 'video', 'short': 180});
        v.close();

        final p = RenderedVideoController(file, assets: () async => assets);
        Future<void> until(bool Function() done) async {
          final clock = Stopwatch()..start();
          while (!done()) {
            expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await t.pump(const Duration(milliseconds: 10));
          }
        }

        Future<String> color() async {
          final d = await p.frame.value!.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final at = (90 * p.frame.value!.width + 160) * 4;
          final (r, b) = (d!.getUint8(at), d.getUint8(at + 2));
          return r > 200 && b < 60
              ? 'red'
              : b > 200 && r < 60
              ? 'blue'
              : '$r $b';
        }

        await p.initialize();
        expect(p.value.size, const ui.Size(320, 180));
        expect(p.value.duration.inMilliseconds, closeTo(1000, 40));
        await until(() => p.frame.value != null);
        expect(await color(), 'red');

        await p.play();
        expect(p.value.isPlaying, isTrue);
        await until(() => p.value.isCompleted);
        expect(
          [p.value.isPlaying, p.value.position],
          [false, p.value.duration],
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(await color(), 'blue');

        await p.seekTo(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(await color(), 'red');

        await p.setLooping(true);
        await p.seekTo(const Duration(milliseconds: 700));
        await p.play();
        await until(() => p.value.position.inMilliseconds < 400);
        expect(p.value.isPlaying, isTrue);
        // Leaving while it plays closes the viewer after its last call.
        await p.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        dir.deleteSync(recursive: true);
      });
    },
    skip: !Directory(assets).existsSync(),
  );
}
