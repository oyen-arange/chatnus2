import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/template_editor_page.dart';

/// A layer as `Viewer.layers` lists it, with only what the template editor reads.
Layer layer(
  List<int> path,
  int start,
  int end, {
  String? media,
  bool video = false,
  int inMs = 0,
  int outMs = 0,
  List<Map<String, dynamic>> children = const [],
}) => Layer(
  json(
    path,
    start,
    end,
    media: media,
    video: video,
    inMs: inMs,
    outMs: outMs,
    children: children,
  ),
);

Map<String, dynamic> json(
  List<int> path,
  int start,
  int end, {
  String? media,
  bool video = false,
  int inMs = 0,
  int outMs = 0,
  List<Map<String, dynamic>> children = const [],
}) => {
  'path': path,
  'label': '',
  'kind': children.isEmpty ? 'shape' : 'group',
  'hidden': false,
  'start_ms': start,
  'end_ms': end,
  'blending': 'normal',
  'props': <String, dynamic>{},
  'fill': media == null
      ? {'type': 'color'}
      : {'type': 'media', 'media': media, 'media_video': video},
  'in_ms': inMs,
  'out_ms': outMs,
  'children': children,
};

void main() {
  test('times read as AM writes them', () {
    expect(templateTime(19910), '00:19:91');
    expect(templateTime(61005), '01:01:00');
    expect(templateTime(-5), '00:00:00');
  });

  test('one card per media file, by first use, with AM durations', () {
    final slots = mediaSlots([
      layer([1], 3000, 4000, media: 'b.png'),
      layer([2], 0, 2000, media: 'a.mp4', video: true, inMs: 500, outMs: 9000),
      layer([3], 5000, 9000, media: 'b.png'),
      layer([4], 0, 9000), // a color layer is no card
      layer(
        [5],
        1000,
        8000,
        children: [
          json([5, 1], 1000, 2000, media: 'a.mp4', video: true, inMs: 4000),
        ],
      ),
    ]);
    // The group's child sits on the main timeline at 1000 + 1000.
    expect(slots.last.start, 2000);
    final cards = templateCards(slots);
    expect([for (final c in cards) c.uri], ['a.mp4', 'b.png']);
    // Video: from the earliest in point (500) to the latest used out (4000 + 1000).
    expect(cards[0].durationMs, 4500);
    // Image: the longest layer showing it.
    expect(cards[1].durationMs, 4000);
    expect(cards[1].replaced, isFalse);
  });

  test('a replacing video starts where the slot did, shorter ones run out', () {
    final targets = mediaSlots([
      layer([1], 0, 2000, media: 'a.mp4', video: true, inMs: 1000, outMs: 3000),
      layer(
        [2],
        4000,
        5000,
        media: 'a.mp4',
        video: true,
        inMs: 3000,
        outMs: 4000,
      ),
    ]);
    Map<String, Object?> video(int ms) => {
      'uri': 'amproj:new.mp4',
      'mime': 'video/mp4',
      'duration_ms': ms,
    };
    final long = replaceOps(targets, video(10000), usage: 3000);
    expect(long.first['path'], [1]);
    expect(long.first['mode'], 'fill');
    expect(
      [for (final o in long) (o['in_ms'], o['out_ms'])],
      [(0, 2000), (2000, 3000)],
    );
    final short = replaceOps(targets, video(1500), usage: 3000);
    expect(
      [for (final o in short) (o['in_ms'], o['out_ms'])],
      [(0, 1500), (1500, 1500)],
    );
    // A picture keeps the layers' timing.
    final picture = replaceOps(targets, {
      'uri': 'amproj:p.png',
      'mime': 'image/png',
    }, usage: 3000);
    expect(picture.first.containsKey('in_ms'), isFalse);
  });

  test(
    'a video replacing a picture plays from its start for the layer length',
    () {
      final targets = mediaSlots([
        layer([1], 1000, 3000, media: 'p.png'),
      ]);
      final ops = replaceOps(targets, {
        'mime': 'video/mp4',
        'duration_ms': 5000,
      }, usage: 2000);
      expect((ops.single['in_ms'], ops.single['out_ms']), (0, 2000));
    },
  );
}
