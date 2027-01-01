import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:catslovecut/am_color_picker.dart';
import 'package:catslovecut/core/am_render.dart' show Frame;

void main() {
  test('color codes read and write as AM does', () {
    expect(amColorText(0xff9dd8c2), '#9DD8C2 (100%)');
    expect(amColorText(0x809dd8c2, lines: true), '#9DD8C2\n(50%)');
    expect(amParseColor('#9DD8C2 (100%)'), 0xff9dd8c2);
    expect(amParseColor('#FF0000 (50%)'), 0x7fff0000);
    expect(amParseColor('0x00ff00'), 0xff00ff00);
    // Kotlin's Int cannot hold these, so AM refuses them, and anything black and clear.
    expect(amParseColor('#FFFF0000'), isNull);
    expect(amParseColor('#000000 (0%)'), isNull);
    expect(amParseColor('#00FF00 (150%)'), isNull);
    expect(amParseColor('hello'), isNull);
  });

  test('ARGB ints and 0-1 RGBA lists round-trip', () {
    expect(amArgb([1, 0, 0.5, 1]), 0xffff0080);
    expect(amArgb(amRgba(0x80123456)), 0x80123456);
  });

  test('From Image reads straight colors out of premultiplied pixels', () {
    // 2x1: opaque red, then half see-through white (premultiplied to 128).
    final f = Frame(
      Uint8List.fromList([255, 0, 0, 255, 128, 128, 128, 128]),
      2,
      1,
      const [],
    );
    expect(framePixel(f, 0, 0), 0xffff0000);
    expect(framePixel(f, 1, 0), 0x80ffffff);
    expect(framePixel(f, 9, -3), 0x80ffffff, reason: 'clamped inside');
  });
}
