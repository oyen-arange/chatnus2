import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_edit_points.dart';

void main() {
  test('splits a segment and smooths a corner as AM does', () {
    const a = EpKnot(Offset(0, 0), null, null),
        b = EpKnot(Offset(10, 0), null, null);
    final (aOut, mid, bIn) = epSplit(a, b, 0.25);
    expect((aOut, mid.p, bIn), (null, const Offset(2.5, 0), null));

    const c = EpKnot(Offset(0, 0), null, Offset(0, 10)),
        d = EpKnot(Offset(10, 0), Offset(0, 10), null);
    final (cOut, m, dIn) = epSplit(c, d, 0.5);
    expect(m.p, epSegPoint(c, d, 0.5));
    expect((cOut, dIn), (const Offset(0, 5), const Offset(0, 5)));
    expect(m.inH! + m.outH!, Offset.zero, reason: 'the new knot is smooth');

    final (inH, outH) = epSmooth(const [
      EpKnot(Offset(0, 0), null, null),
      EpKnot(Offset(5, 5), null, null),
      EpKnot(Offset(8, 0), null, null),
    ], 1);
    expect((inH, outH), (const Offset(-3, 0), const Offset(3, 0)));
  });

  test('trackpad snapping holds each target for 25 units', () {
    final s = EpSnap([0, 100]);
    expect(s.map(0), 0);
    expect(s.map(12), 0, reason: 'the start holds');
    expect(s.map(13), closeTo(0.5, 1e-9));
    expect(s.map(112.5), 100);
    expect(s.map(137.5), 100);
    expect(s.map(140), 102.5);
    expect(s.map(-20), -7.5);
  });
}
