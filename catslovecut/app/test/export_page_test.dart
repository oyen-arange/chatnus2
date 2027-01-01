import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/export_page.dart';
import 'package:catslovecut/export_result_page.dart' show zipEntries;

void main() {
  test('sizes and bitrates read as AM writes them, truncated', () {
    expect(
      [sizeLabel(876), sizeLabel(10854), sizeLabel(12582912)],
      ['876b', '10.5KB', '12.0MB'],
    );
    expect(sizeLabel(49178048512), '45.8GB');
    expect(bitrateLabel(39321600), '37.5mbps');
    expect(bitrateLabel(524288), '512.0kbps');
  });

  test('frame rates follow QR.Lz', () {
    expect(
      [for (final r in ExportRate.values) rateFphs(6000, r)],
      [1500, 3000, 6000],
    );
    expect(
      [for (final r in ExportRate.values) rateFphs(1200, r)],
      [400, 800, 1200],
    );
  });

  test('reads back a deflated ZIP entry', () {
    final data = Uint8List.fromList(List.filled(50, 7));
    final packed = ZLibCodec(raw: true).encode(data);
    final h = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(8, 8, Endian.little)
      ..setUint32(18, packed.length, Endian.little)
      ..setUint16(26, 1, Endian.little);
    final zip = Uint8List.fromList([
      ...h.buffer.asUint8List(),
      0x61,
      ...packed,
    ]);
    expect(zipEntries(zip), [data]);
  });

  Future<ExportChoice? Function()> open(
    WidgetTester t, {
    Map<String, Object?> saved = const {},
    ValueChanged<ExportRange?>? onRange,
  }) async {
    ExportChoice? popped;
    await t.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                popped = await Navigator.of(context).push<ExportChoice>(
                  MaterialPageRoute(
                    builder: (_) => ExportPage(
                      width: 1080,
                      height: 1920,
                      fphs: 3000,
                      durationMs: 20000,
                      // Bytes from the options, to see what the page asks for.
                      estimate: (o) => {
                        'bytes':
                            (o['short'] as int) * 1024 +
                            ((o['end_ms'] as int? ?? 20000) -
                                (o['start_ms'] as int? ?? 0)),
                        'video_bitrate': (o['quality'] as int) * 1048576,
                      },
                      xmlBytes: 876,
                      freeSpace: 2048,
                      saved: saved,
                      onRange: onRange,
                    ),
                  ),
                ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return () => popped;
  }

  testWidgets('estimates the choice and pops it', (t) async {
    final popped = await open(t);
    expect(find.text('2.0KB'), findsOneWidget); // Available Space
    expect(find.text('1.0MB'), findsOneWidget); // 1080p video
    expect(find.text('MP4 1080p (FHD) 30fps'), findsOneWidget);
    // AM's defaults: images 360p PNG Reduced, GIF 180 Reduced (15 fps at 30).
    expect(find.text('PNG 360p 15fps'), findsOneWidget);
    expect(find.text('180x320 15fps'), findsOneWidget);

    await t.tap(find.byTooltip('Export Resolution'));
    await t.pumpAndSettle();
    await t.tap(find.text('720p (HD)').last);
    await t.pumpAndSettle();
    expect(find.text('739.5KB'), findsOneWidget); // 720 * 1024 + 20000

    await t.tap(find.text('XML'));
    await t.pump();
    expect(find.text('876b'), findsOneWidget);

    await t.tap(find.text('Current Frame as PNG'));
    await t.pump();
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    expect(popped(), isA<ExportFrame>());
  });

  testWidgets('opens with the item and video size used last', (t) async {
    final popped = await open(t, saved: {'item': 'video', 'videoShort': 720});
    expect(find.text('MP4 720p (HD) 30fps'), findsOneWidget);
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    expect((popped()! as ExportRender).options['short'], 720);

    final gif = await open(t, saved: {'item': 'gif'});
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    expect((gif()! as ExportRender).kind, ExportKind.gif);
  });

  testWidgets('a settings page changes what is exported', (t) async {
    final popped = await open(
      t,
      saved: {
        'video': {
          'short': 720,
          'rate': 'full',
          'hevc': false,
          'quality': 50,
          'jpeg': false,
        },
      },
    );
    await t.tap(find.bySemanticsLabel('Video settings'));
    await t.pumpAndSettle();
    // The size is the scene's each time; quality shows as the bitrate.
    expect(find.text('1080p (FHD)'), findsOneWidget);
    expect(find.text('50.0mbps'), findsOneWidget);
    await t.tap(find.text('H.265/HEVC'));
    await t.tap(find.text('LOW'));
    await t.pump();
    // A 30 fps scene's Low rate is a quarter (QR.Lz, above 15 fps).
    expect(find.text('7fps'), findsOneWidget);
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    expect(find.text('MP4 1080p (FHD) 7fps'), findsOneWidget);
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    final c = popped() as ExportRender;
    expect(c.kind, ExportKind.video);
    expect(c.options, {
      'kind': 'video',
      'short': 1080,
      'rate': 'low',
      'hevc': true,
      'quality': 50,
      'jpeg': false,
    });
  });

  testWidgets('the range goes into the export and back to the editor', (
    t,
  ) async {
    ExportRange? kept;
    final popped = await open(t, onRange: (r) => kept = r);
    expect(find.text('All'), findsOneWidget);
    await t.tap(find.text('Range'));
    await t.pumpAndSettle();
    final slider = find.byType(RangeSlider);
    final box = t.getRect(slider);
    // Drag the start thumb from the left end to about a tenth of the way.
    await t.dragFrom(
      Offset(box.left + 24, box.center.dy),
      Offset(box.width * 0.1, 0),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    expect(kept, isNotNull);
    expect(kept!.startMs, greaterThan(0));
    expect(kept!.endMs, 20000);
    await t.tap(find.text('GIF'));
    await t.pump();
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    final c = popped() as ExportRender;
    expect(c.kind, ExportKind.gif);
    expect(c.options['start_ms'], kept!.startMs);
    expect(c.options['end_ms'], 20000);
  });
}
