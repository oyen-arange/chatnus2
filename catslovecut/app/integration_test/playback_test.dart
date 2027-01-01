// Runs in the real app on a desktop device: `flutter test integration_test -d macos
// --dart-define=AM_ASSETS=<repo>/re/extracted/assets`, with AM_RENDER_LIB set to the built
// libam_render. Measures what a preview frame costs and plays the editor for real.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/editor_page.dart';

const assets = String.fromEnvironment('AM_ASSETS');
const fixtures = '$assets/../../../fixtures/generated/android/5.0.273.1028427';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('preview frame cost, render to image', () async {
    for (final name in ['16-import-multi', '37-shader-effects']) {
      final v = await Viewer.open(
        File('$fixtures/$name.xml').readAsBytesSync(),
        assets,
      );
      await v.render(0); // Shaders compile on first use.
      final watch = Stopwatch()..start();
      const n = 30;
      for (var i = 1; i <= n; i++) {
        final f = await v.render(i * 33);
        final done = Completer<ui.Image>();
        ui.decodeImageFromPixels(
          f.rgba,
          f.width,
          f.height,
          ui.PixelFormat.rgba8888,
          done.complete,
        );
        (await done.future).dispose();
      }
      // ignore: avoid_print
      print(
        '$name ${v.width}x${v.height}: ${watch.elapsedMilliseconds / n} ms a frame',
      );
      v.close();
    }
  });

  testWidgets('plays in real time and pauses', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: EditorPage(
          name: '37-shader-effects.xml',
          bytes: File('$fixtures/37-shader-effects.xml').readAsBytesSync(),
          opener: (b, _) => Viewer.open(b, assets),
          onChanged: (_) async {},
        ),
      ),
    );
    // The live binding does not wait out pump durations, so wait on the wall clock.
    Future<void> wait(int ms) async {
      await Future<void>.delayed(Duration(milliseconds: ms));
      await t.pump();
    }

    for (
      var i = 0;
      i < 300 && find.byTooltip('Play (Space)').evaluate().isEmpty;
      i++
    ) {
      await wait(100);
    }
    await t.tap(find.byTooltip('Play (Space)'));
    final watch = Stopwatch()..start();
    var frames = 0;
    Object? image;
    while (watch.elapsedMilliseconds < 1500) {
      await wait(16);
      final now =
          (find.byType(RawImage).evaluate().single.widget as RawImage).image;
      if (!identical(now, image)) frames++;
      image = now;
    }
    await t.tap(find.byTooltip('Pause (Space)'));
    await t.pump();
    final shown =
        find
                .textContaining(RegExp(r'^\d\d:\d\d:\d\d$'))
                .evaluate()
                .single
                .widget
            as Text;
    // ignore: avoid_print
    print('after 1.5 s of play: ${shown.data}, $frames new frames shown');
    expect(find.byTooltip('Play (Space)'), findsOneWidget);
  });
}
