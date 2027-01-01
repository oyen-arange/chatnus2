import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_timeline.dart';
import 'package:catslovecut/core/am_render.dart';

Layer layer(int id, int start, int end) => Layer({
  'path': [id],
  'label': 'l$id',
  'kind': 'shape',
  'hidden': false,
  'start_ms': start,
  'end_ms': end,
  'blending': 'normal',
  'props': <String, dynamic>{},
});

void main() {
  // 400 px wide: the playhead (0 ms) sits at x 200; 100 px is one second.
  Future<List<Object>> drag(
    WidgetTester t, {
    required List<Layer> layers,
    Layer? selected,
    required Offset from,
    required Offset by,
    Duration hold = const Duration(milliseconds: 450),
    Set<int> multi = const {},
    PointerDeviceKind kind = PointerDeviceKind.touch,
    Duration wait = Duration.zero, // held still at the end before letting go
  }) async {
    final got = <Object>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 280,
              child: AmTimeline(
                layers: layers,
                ms: 0,
                durationMs: 5000,
                fphs: 3000,
                thumbs: const {},
                bookmarks: const [],
                selected: selected,
                onSeek: (_) {},
                onSelect: (l) => got.add('select ${l.label}'),
                onToggleHidden: (_) {},
                onRetime: (l, edit, s, e) => got.add('${edit.name} $s..$e'),
                onReorder: (l, row) => got.add('reorder ${l.label} $row'),
                multi: multi,
                onMulti: (set) =>
                    got.add('multi ${(set.toList()..sort()).join(',')}'),
                onMoveMany: (spans) => got.add(
                  'many ${[for (final (l, s, e) in spans) '${l.label} $s..$e'].join(', ')}',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final origin = t.getTopLeft(find.byType(AmTimeline));
    final g = await t.startGesture(origin + from, kind: kind);
    await t.pump(hold);
    await g.moveBy(by);
    await t.pump();
    await t.pump(wait);
    await g.up();
    await t.pump();
    return got;
  }

  final a = layer(1, 1000, 1500); // x 300..350
  const row0 = 42 + 14.0;

  testWidgets('the end grip lengthens the selected layer to a frame start', (
    t,
  ) async {
    // The end grip sits in the 30 px right of the bar's end (x 350).
    final got = await drag(
      t,
      layers: [a],
      selected: a,
      from: const Offset(365, row0),
      by: const Offset(21, 0),
    );
    // 1500 + 210 ms, cut to the start of frame 51 at 30 fps.
    expect(got, ['trimEnd 1000..1700']);
  });

  testWidgets('the start grip trims, never past one frame from the end', (
    t,
  ) async {
    final got = await drag(
      t,
      layers: [a],
      selected: a,
      from: const Offset(285, row0),
      by: const Offset(90, 0),
    );
    // AM's floor: the end minus one frame (33 ms) plus 1.
    expect(got, ['trimStart 1468..1500']);
  });

  testWidgets('holding a bar moves it, keeping its length', (t) async {
    final got = await drag(
      t,
      layers: [a],
      from: const Offset(320, row0),
      by: const Offset(-50, 0),
    );
    expect(got, ['move 500..1000']);
  });

  testWidgets('moving before the hold is a scroll, not a move', (t) async {
    final got = await drag(
      t,
      layers: [a],
      from: const Offset(320, row0),
      by: const Offset(-50, 0),
      hold: const Duration(milliseconds: 100),
    );
    expect(got, isEmpty);
  });

  testWidgets('a mouse moves a bar at once, with no hold', (t) async {
    final got = await drag(
      t,
      layers: [a],
      from: const Offset(320, row0),
      by: const Offset(-50, 0),
      hold: Duration.zero,
      kind: PointerDeviceKind.mouse,
    );
    expect(got, ['move 500..1000']);
  });

  testWidgets('a mouse dragging a bar down reorders it', (t) async {
    final got = await drag(
      t,
      layers: [a, layer(2, 0, 500)],
      from: const Offset(320, row0),
      by: const Offset(5, 30),
      hold: Duration.zero,
      kind: PointerDeviceKind.mouse,
    );
    expect(
      got.where((x) => '$x'.startsWith('reorder')),
      isNotEmpty,
      reason: '$got',
    );
  });

  testWidgets('a reorder held at the bottom edge scrolls the rows down', (
    t,
  ) async {
    final layers = [for (var i = 1; i <= 30; i++) layer(i, 1000, 1500)];
    Future<int> landed(Duration wait) async {
      final got = await drag(
        t,
        layers: layers,
        from: const Offset(320, row0),
        by: const Offset(0, 270 - row0),
        hold: Duration.zero,
        kind: PointerDeviceKind.mouse,
        wait: wait,
      );
      final r = got.lastWhere((x) => '$x'.startsWith('reorder'));
      return int.parse('$r'.split(' ').last);
    }

    final still = await landed(Duration.zero);
    final held = await landed(const Duration(seconds: 1));
    expect(held, greaterThan(still + 5));
  });

  testWidgets('a mouse beside the bars reorders up or down, scrolls sideways', (
    t,
  ) async {
    final rows = [a, layer(2, 0, 500)];
    final down = await drag(
      t,
      layers: rows,
      from: const Offset(200, row0),
      by: const Offset(2, 30),
      hold: Duration.zero,
      kind: PointerDeviceKind.mouse,
    );
    expect(down.where((x) => '$x'.startsWith('reorder')), isNotEmpty);
    final sideways = await drag(
      t,
      layers: rows,
      from: const Offset(200, row0),
      by: const Offset(-40, 2),
      hold: Duration.zero,
      kind: PointerDeviceKind.mouse,
    );
    expect(sideways.where((x) => '$x'.startsWith('reorder')), isEmpty);
  });

  testWidgets('a long press beside the bars reorders the rows', (t) async {
    final b = layer(2, 0, 500);
    final got = await drag(
      t,
      layers: [a, b],
      from: const Offset(360, row0 + 28),
      by: const Offset(0, -28),
    );
    expect(got, ['reorder l2 0']);
  });

  testWidgets('the grip column reorders even over a bar', (t) async {
    final long = layer(3, 0, 9000); // runs under the grip column
    final got = await drag(
      t,
      layers: [layer(1, 0, 9000), long],
      from: const Offset(392, row0 + 28),
      by: const Offset(0, -28),
    );
    expect(got, ['reorder l3 0']);
  });

  testWidgets('a held header starts multi-select', (t) async {
    final got = await drag(
      t,
      layers: [a, layer(2, 0, 500)],
      from: const Offset(50, row0),
      by: Offset.zero,
    );
    expect(got, ['multi 1']);
  });

  testWidgets('dragging on from a held header adds the headers it passes', (
    t,
  ) async {
    final got = await drag(
      t,
      layers: [a, layer(2, 0, 500)],
      from: const Offset(50, row0),
      by: const Offset(0, 28),
    );
    // The timeline is told each set; the test keeps passing the old one.
    expect(got, ['multi 1', 'multi 2']);
  });

  testWidgets('a header tap toggles while multi-select is on', (t) async {
    final got = await drag(
      t,
      layers: [a, layer(2, 0, 500)],
      multi: {1},
      from: const Offset(50, row0 + 28),
      by: Offset.zero,
      hold: const Duration(milliseconds: 50),
    );
    expect(got, ['multi 1,2']);
  });

  testWidgets('holding a picked bar moves every picked layer', (t) async {
    final got = await drag(
      t,
      layers: [a, layer(2, 0, 500)],
      multi: {1, 2},
      from: const Offset(320, row0),
      by: const Offset(50, 0),
    );
    expect(got, ['many l1 1500..2000, l2 500..1000']);
  });

  /// The timeline with its time fed back from its seeks, as the editor does; returns them.
  Future<List<int>> host(WidgetTester t) async {
    final seeks = <int>[];
    var ms = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 280,
              child: StatefulBuilder(
                builder: (context, setState) => AmTimeline(
                  layers: [a],
                  ms: ms,
                  durationMs: 20000,
                  fphs: 3000,
                  thumbs: const {},
                  bookmarks: const [],
                  selected: null,
                  onSeek: (v) => setState(() => seeks.add(ms = v)),
                  onSelect: (_) {},
                  onToggleHidden: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return seeks;
  }

  testWidgets('a slow drag scrolls, a pixel at a time', (t) async {
    final seeks = await host(t);
    final g = await t.startGesture(
      t.getTopLeft(find.byType(AmTimeline)) + const Offset(200, 200),
    );
    for (var i = 0; i < 60; i++) {
      await g.moveBy(const Offset(-1, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await t.pumpAndSettle();
    // Past the touch slop every pixel is 10 ms.
    expect(seeks.last, inInclusiveRange(300, 500));
  });

  testWidgets('a swipe glides on after the finger lifts', (t) async {
    final seeks = await host(t);
    await t.flingFrom(
      t.getTopLeft(find.byType(AmTimeline)) + const Offset(300, 200),
      const Offset(-100, 0),
      3000,
    );
    await t.pumpAndSettle();
    // The finger went one second; the glide goes well past it, and stops.
    expect(seeks.last, greaterThan(3000));
    final settled = seeks.length;
    await t.pump(const Duration(seconds: 1));
    expect(seeks.length, settled);
  });

  testWidgets('a sideways wheel or Shift+wheel scrubs; Cmd+wheel zooms', (
    t,
  ) async {
    final seeks = await host(t);
    final at = t.getTopLeft(find.byType(AmTimeline)) + const Offset(200, 200);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(mouse.hover(at));
    // 100 dp a second at zoom 1: 50 px sideways is half a second.
    await t.sendEventToBinding(mouse.scroll(const Offset(50, 0)));
    await t.pump();
    expect(seeks.last, inInclusiveRange(450, 550));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 50)));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    expect(seeks.last, inInclusiveRange(950, 1050));
    // Zoomed in ×1.12, the same 50 px is less time.
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, -50)));
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pump();
    final before = seeks.last;
    await t.sendEventToBinding(mouse.scroll(const Offset(50, 0)));
    await t.pump();
    expect(seeks.last - before, inInclusiveRange(400, 470));
  });
}
