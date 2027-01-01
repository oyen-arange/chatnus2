// Calls the real Rust library through FFI. Needs `cargo build --release` in core/ first.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/am_core.dart';

Uint8List fixture(String name) => File(
  '../fixtures/anonymized/android/5.0.273.1028427/$name',
).readAsBytesSync();

void main() {
  test('inspects a real export through FFI', () {
    final i = inspectBytes(fixture('14-transforms.xml'));
    expect(i.scene.title, '14-transforms');
    expect(i.scene.fps, '60');
    expect(i.layers.map((l) => l.label), [
      'control',
      'fillred',
      'kf3',
      'skewx20',
      'opa50',
      'rot45',
      'size100',
    ]);
    expect(i.layers.firstWhere((l) => l.label == 'kf3').keyframed, [
      'transform/location',
    ]);
    expect(i.unknownElements, isEmpty);
  });

  test('reports unreadable input as InspectFailure', () {
    expect(() => inspectBytes(Uint8List(0)), throwsA(isA<InspectFailure>()));
    expect(
      () => inspectBytes(Uint8List.fromList('<!DOCTYPE a><a/>'.codeUnits)),
      throwsA(
        isA<InspectFailure>().having(
          (e) => e.message,
          'message',
          contains('DOCTYPE'),
        ),
      ),
    );
  });

  test('runs on a background isolate', () async {
    final i = await inspectInBackground(fixture('02-image.xml'));
    expect(i.layers.single.label, 'image-01.jpg');
  });
}
