import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_settings.dart';

void main() {
  test('shape values read as AM writes them (swm.BTh)', () {
    expect(amParamText(100, 1), '100');
    expect(amParamText(2.5, 0.01), '2.50');
    expect(amParamText(0, 0.1), '0.0');
    expect(amParamText(45, 1, angle: true), '45º');
    expect(amParamText(360, 1, angle: true), '360º');
    expect(amParamText(450, 1, angle: true), '90º');
    expect(amParamText(-450, 1, angle: true), '-90º');
    expect(amTurnsText(360), isNull);
    expect(amTurnsText(450), '1× + ');
    expect(amTurnsText(-450), '-1×');
    expect(amTurnsText(-720), '-2×');
  });

  test('effect values read as AM writes them (RS.Rs, UPK.format)', () {
    expect(amAutoStep(0.1, 16), 0.1);
    expect(amAutoStep(0.01, 0.75), 0.001);
    expect(amAutoStep(0, 1), 0.01);
    expect(amSpinnerText(0.35, 0.01, null), '0.35');
    expect(amSpinnerText(1, 0.01, 'percent'), '100%');
    expect(amSpinnerText(0.2, 0.01, 'relative-percent'), '+20%');
    expect(amSpinnerText(0, 0.5, 'angle'), '0.0º');
    expect(amSpinnerText(2, 0.1, 'hz'), '2.00Hz');
    expect(amSliderText(0.5, 'percent'), '50%');
    expect(amSliderText(3, 'integer'), '3');
  });

  test('orientations go to Euler angles and back (Quaternion)', () {
    for (final e in [
      [30.0, 0.0, 0.0],
      [0.0, 20.0, 0.0],
      [0.0, 0.0, 90.0],
      [10.0, -40.0, 120.0],
    ]) {
      final back = amEuler(amQuat(e));
      for (var i = 0; i < 3; i++) {
        expect(back[i], closeTo(e[i], 1e-3));
      }
    }
  });

  test('the hue disc moves 1/16 of the finger and stays on the disc', () {
    final p = amHueDiscPoint(90, 1);
    expect(p.dx, closeTo(0.5, 1e-6));
    expect(p.dy, closeTo(1, 1e-6));
    // 70 dp radius: 112 dp right is 0.1 of the unit square.
    final (q, hue, strength) = amHueDiscDrag(
      const Offset(0.5, 0.5),
      const Offset(112, 0),
      70,
    );
    expect(q.dx, closeTo(0.6, 1e-6));
    expect(hue, closeTo(0, 1e-6));
    expect(strength, closeTo(0.2, 1e-6));
    // Past the rim it lands back on it, at full strength.
    final (_, down, full) = amHueDiscDrag(p, const Offset(0, 5000), 70);
    expect(down, closeTo(90, 1e-3));
    expect(full, closeTo(1, 1e-6));
  });
}
