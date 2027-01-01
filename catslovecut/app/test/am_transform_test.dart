import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_transform.dart';

void main() {
  test('the trackpad sticks for 25 units at a snap, then moves one for one', () {
    final m = AmSnapMap([const AmSnap(false, 100, AmGuide(false, 300))]);
    expect(m.snapped(50), closeTo(50, 1e-6));
    expect(m.snapped(110), 100);
    expect(m.snapped(130), closeTo(105, 1e-6));
    expect(m.guidesAt(100), [const AmGuide(false, 300)]);
    // A snap where the touch began holds from -12.5 to 12.5.
    final z = AmSnapMap([const AmSnap(false, 0, AmGuide(false, 0))]);
    expect(z.snapped(10), 0);
    expect(z.snapped(-10), 0);
    expect(z.snapped(20), closeTo(7.5, 1e-6));
  });

  test('a side scaled to nothing grows by the pixels asked for', () {
    // 200 x 100 at scale 1.
    const unit = [1.0, 1.0, 200.0, 100.0];
    grow(
      List<double> scale,
      double d, {
      bool lock = true,
      int? side,
      double border = 0,
    }) => amScaleFromNothing(
      scale,
      [unit[0], unit[1], unit[2] + border, unit[3] + border],
      border,
      border,
      d,
      lock: lock,
      side: side,
    );
    expect(grow([0, 0], 50), [0.25, 0.25]);
    expect(grow([0, 0], 50, side: 1), [0.5, 0.5]);
    expect(grow([0, 0], 50, border: 8), [0.25, 0.25]);
    expect(grow([0, 3], 50, lock: false, side: 0), [0.25, 3]);
    expect(grow([0, 0], -5), [0, 0]);
    // A side with a size is multiplied as before.
    expect(grow([0, 3], 50), isNull);
    expect(grow([0, 3], 50, lock: false, side: 1), isNull);
    expect(amScaleFromNothing([1, 1], null, 5, 5, 1, lock: true), isNull);
  });

  test('the dial sticks within 2° of each 45° and stretches the rest', () {
    expect(amSnap45(1.9), 0);
    expect(amSnap45(10), closeTo(8 / 41 * 45, 1e-9));
    expect(amSnap45(44), 45);
    expect(amSnap45(100), closeTo(8 / 41 * 45 + 90, 1e-9));
    expect(amSnap45(359), 360);
  });
}
