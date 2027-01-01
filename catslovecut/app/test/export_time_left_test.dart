import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/export_result_page.dart';

void main() {
  test('time left follows AM: 5 s windows, shown within 40 s of the last', () {
    final t = AmTimeLeft(0);
    expect(t.update(10, 100, 3000), isNull, reason: 'under 5 s');
    // 10 of 100 frames in 6 s: 54 s left, more than 40 s from the start's 0.
    expect(t.update(10, 100, 6000), isNull);
    // 10 more in 6 s: 48 s, within 40 s of 54 s.
    expect(t.update(20, 100, 12000), '<1 minute left');
    // 6 more in 6 s: 74 s, within 40 s of 48 s.
    expect(t.update(26, 100, 18000), '1 minute left');
    // 1 more in 6 s: 444 s, too far from 74 s, so the text stays.
    expect(t.update(27, 100, 24000), isNull);
    expect(t.update(100, 100, 30000), isNull, reason: 'done');
  });
}
