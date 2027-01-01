// Calls the real renderer through FFI. Needs `cargo build --release` in render/ and AM's
// extracted assets in re/ (git-ignored); skipped without them.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/new_project.dart';

void main() {
  const assets = '../re/extracted/assets';
  final skip = Directory(assets).existsSync() ? false : 'no $assets';

  test('opens a project and renders a frame through FFI', () async {
    final xml = Uint8List.fromList(
      '<scene width="4" height="2" fps="30" bgcolor="#ff0000ff">'
              '<shape id="1" startTime="0" endTime="500" fillType="color" s=".rect">'
              '<transform><location value="1.0,1.0,0.0" /></transform>'
              '<fillColor value="#ffff0000" />'
              '<property name="size" type="vec2" value="1.0,1.0" /></shape>'
              '</scene>'
          .codeUnits,
    );
    final v = await Viewer.open(xml, assets);
    expect([v.width, v.height, v.durationMs, v.fphs], [4, 2, 500, 3000]);
    final f = await v.render(100);
    expect(f.rgba.sublist(0, 4), [255, 0, 0, 255]);
    expect(f.rgba.sublist(12, 16), [0, 0, 255, 255]);
    expect(f.skipped, isEmpty);
    v.close();
    expect(
      () => Viewer.open(Uint8List.fromList('<a>'.codeUnits), assets),
      throwsA(isA<RenderFailure>()),
    );
  }, skip: skip);

  test('edits, undoes and saves through FFI', () async {
    final xml = Uint8List.fromList(
      '<scene width="4" height="2" fps="30"><shape id="1" startTime="0" endTime="500" s=".rect" /></scene>'
          .codeUnits,
    );
    final v = await Viewer.open(xml, assets);
    final s = await v.apply({
      'op': 'set_timing',
      'path': [1],
      'start_ms': 0,
      'end_ms': 900,
    });
    expect([s.canUndo, s.canRedo, v.durationMs], [true, false, 900]);
    await expectLater(
      v.apply({
        'op': 'remove',
        'path': [9],
      }),
      throwsA(isA<RenderFailure>()),
    );
    final layers = await v.layers(0);
    expect([layers.single.kind, layers.single.endMs], ['shape', 900]);
    expect(layers.single.props['opacity']!.value, [1.0]);
    expect(await v.save(), contains('endTime="900"'));
    final u = await v.undo();
    expect(
      [u.changed, u.canUndo, u.canRedo, v.durationMs],
      [true, false, true, 500],
    );
    v.close();
  }, skip: skip);

  test('the edit time reads as AM writes it', () {
    expect(amEditTimeText(0), 'Total Edit Time: 00:00');
    expect(amEditTimeText(59999), 'Total Edit Time: 00:59');
    expect(amEditTimeText(4339000), 'Total Edit Time: 01:12:19');
  });

  test('a new project opens, takes a shape and saves its settings', () async {
    expect(newProjectSize((9, 16), 1080), (1080, 1920));
    expect(newProjectSize((4, 3), 270), (360, 270));
    final xml = newProjectXml(
      title: 'A & "B"',
      width: 1080,
      height: 1350,
      fps: 24,
      background: newProjectBackgrounds['Green']!,
    );
    final v = await Viewer.open(Uint8List.fromList(xml.codeUnits), assets);
    expect([v.width, v.height, v.durationMs, v.fphs], [1080, 1350, 0, 2400]);
    await v.apply({
      'op': 'add_shape',
      'parent': <int>[],
      'shape': (await v.shapes()).first.id,
      'label': '',
    });
    expect(v.durationMs, 5000);
    final saved = await v.save();
    v.close();
    for (final a in [
      'title="A &amp; &quot;B&quot;"',
      'width="1080"',
      'height="1350"',
      'fps="24"',
      'bgcolor="#ff00b140"',
    ]) {
      expect(saved, contains(a));
    }
  }, skip: skip);
}
