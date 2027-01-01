import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'am_settings.dart';
import 'am_ui.dart';

/// ViewConfiguration.getTapTimeout(): a touch shorter than this is a tap.
const _tapTimeout = Duration(milliseconds: 100);

/// A snap guide (SnapGuide with length -1): a red line across the scene at [pos] on the x
/// axis (a vertical line) or the y axis. [screen] guides (the scene's middle, Z 0) are drawn
/// twice as wide.
class AmGuide {
  const AmGuide(this.y, this.pos, {this.screen = false});
  final bool y;
  final double pos;
  final bool screen;

  @override
  bool operator ==(Object other) =>
      other is AmGuide &&
      other.y == y &&
      other.pos == pos &&
      other.screen == screen;

  @override
  int get hashCode => Object.hash(y, pos, screen);
}

/// A snap target on one axis (Dv.Tuh): the trackpad offset that lands on it and its guide.
class AmSnap {
  const AmSnap(this.y, this.offset, this.guide);
  final bool y;
  final double offset;
  final AmGuide guide;
}

/// ControlPad.H8 and NLH: the trackpad offset passes through flat zones 25 units wide at each
/// snap, so the finger travels 25 more to leave one; between them it moves one for one.
class AmSnapMap {
  AmSnapMap(Iterable<AmSnap> snaps) {
    // ±100000 bound the map (SNAP_X_MIN and _MAX); the sorted set keeps one snap per offset.
    final byOffset = <double, List<AmGuide>>{-100000: [], 100000: []};
    for (final s in snaps) {
      (byOffset[s.offset] ??= []).add(s.guide);
    }
    final offsets = byOffset.keys.toList()..sort();
    final f4 =
        offsets.where((o) => o < 0).length + (offsets.contains(0) ? 0.5 : 0);
    for (final (i, o) in offsets.indexed) {
      _keys
        ..add((o + (i - f4) * threshold, o))
        ..add((o + (i + 1 - f4) * threshold, o));
      _guides[o] = byOffset[o]!;
    }
  }

  static const threshold = 25.0;
  final _keys = <(double, double)>[];
  final _guides = <double, List<AmGuide>>{};

  /// The snapped offset for a raw one.
  double snapped(double r) {
    (double, double)? lo, hi;
    for (final k in _keys) {
      if (k.$1 <= r) lo = k;
      if (k.$1 >= r && hi == null) hi = k;
    }
    if (lo == null || hi == null) return r;
    return (r - lo.$1) / math.max(1, hi.$1 - lo.$1) * (hi.$2 - lo.$2) + lo.$2;
  }

  /// The guides of the snaps at [offset].
  List<AmGuide> guidesAt(double offset) => _guides[offset] ?? const [];
}

/// AM's ControlPad (com.alightcreative.widget.ControlPad): a drag reports its offset from where
/// it began, one unit per device pixel, through the snap maps; a quick tap in an outer quarter
/// of the pad (not a corner) nudges by one unit. A touch that starts on [passThrough] (the
/// value boxes) moves only past the touch slop and never nudges, as tvH forwards it.
class AmControlPad extends StatefulWidget {
  const AmControlPad({
    super.key,
    required this.onStart,
    required this.onMove,
    required this.onEnd,
    required this.child,
    this.snaps,
    this.onGuides,
    this.passThrough,
  });

  final VoidCallback onStart;

  /// The snapped offset from the start, in device pixels.
  final ValueChanged<Offset> onMove;
  final VoidCallback onEnd;
  final Widget child;

  /// Asked when a touch begins (the snap handler); the drag snaps once they arrive.
  final Future<List<AmSnap>> Function()? snaps;
  final ValueChanged<List<AmGuide>>? onGuides;
  final GlobalKey? passThrough;

  @override
  State<AmControlPad> createState() => _AmControlPadState();
}

class _AmControlPadState extends State<AmControlPad> {
  AmSnapMap? _x, _y;
  Offset _accum = Offset.zero, _prev = Offset.zero, _raw = Offset.zero;
  double _accumDx = 0, _accumDy = 0;
  Offset? _nudge;
  Duration _down = Duration.zero;
  bool _passing = false, _live = false;
  List<AmGuide> _guides = const [];
  int _touch = 0;

  void _onDown(PointerDownEvent e) {
    final size = context.size!;
    final p = e.localPosition;
    final box =
        widget.passThrough?.currentContext?.findRenderObject() as RenderBox?;
    final start = box?.globalToLocal(e.position);
    _passing =
        box != null &&
        start != null &&
        (Offset.zero & box.size).contains(start);
    final zones = [
      if (p.dx < size.width / 4) const Offset(-1, 0),
      if (p.dy < size.height / 4) const Offset(0, -1),
      if (p.dx > size.width * 3 / 4) const Offset(1, 0),
      if (p.dy > size.height * 3 / 4) const Offset(0, 1),
    ];
    _nudge = !_passing && zones.length == 1 ? zones.single : null;
    _down = e.timeStamp;
    _accum = _prev = _raw = Offset.zero;
    _accumDx = _accumDy = 0;
    _x = _y = null;
    _live = !_passing;
    final touch = ++_touch;
    widget.onStart();
    widget.snaps?.call().then((list) {
      if (!mounted || touch != _touch) return;
      _x = AmSnapMap(list.where((s) => !s.y));
      _y = AmSnapMap(list.where((s) => s.y));
    });
  }

  void _onMove(PointerMoveEvent e) {
    final d = e.delta * MediaQuery.devicePixelRatioOf(context);
    _raw += e.delta;
    if (!_live) {
      if (_raw.distance <= kTouchSlop) return;
      _live = true;
      _move(_raw * MediaQuery.devicePixelRatioOf(context));
      return;
    }
    _move(d);
  }

  void _move(Offset d) {
    _accumDx += d.dx;
    _accumDy += d.dy;
    _accum += d;
    final s = Offset(
      _x?.snapped(_accum.dx) ?? _accum.dx,
      _y?.snapped(_accum.dy) ?? _accum.dy,
    );
    final change = s - _prev;
    _prev = s;
    final guides = [
      if (change.dx == 0) ...?_x?.guidesAt(s.dx),
      if (change.dy == 0) ...?_y?.guidesAt(s.dy),
    ];
    if (guides.any((g) => !_guides.contains(g))) {
      HapticFeedback.selectionClick();
    }
    if (guides.isNotEmpty || _guides.isNotEmpty) {
      _guides = guides;
      widget.onGuides?.call(guides);
    }
    if (change != Offset.zero) widget.onMove(s);
  }

  void _onUp(PointerEvent e) {
    if (_guides.isNotEmpty) {
      _guides = const [];
      widget.onGuides?.call(const []);
    }
    // CjH: the sums are signed, as in AM.
    final n = _nudge;
    if (n != null &&
        e.timeStamp - _down < _tapTimeout &&
        _accumDx < 20 &&
        _accumDy < 20) {
      widget.onMove(n);
    }
    widget.onEnd();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: _onDown,
    onPointerMove: _onMove,
    onPointerUp: _onUp,
    onPointerCancel: _onUp,
    child: widget.child,
  );
}

/// The corner marks and centred guide text of AM's trackpads (fragment_move_transform).
class AmPadGuide extends StatelessWidget {
  const AmPadGuide({
    super.key,
    required this.text,
    this.zArrows = false,
    this.fontSize = 14,
  });
  final String text;

  /// The default 14 sp, scaled by the phone's font size.
  final double fontSize;

  /// The Z guide's arrows above and below the text, 15 dp away.
  final bool zArrows;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned(
        left: 8,
        top: 8,
        child: AmIcon('ic_transform_guide_topleft'),
      ),
      const Positioned(
        right: 8,
        top: 8,
        child: AmIcon('ic_transform_guide_topright'),
      ),
      const Positioned(
        left: 8,
        bottom: 8,
        child: AmIcon('ic_transform_guide_bottomleft'),
      ),
      const Positioned(
        right: 8,
        bottom: 8,
        child: AmIcon('ic_transform_guide_bottomright'),
      ),
      Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (zArrows) ...[
                const AmIcon('ic_movetransform_z_guide_up'),
                const SizedBox(height: 15),
              ],
              Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(color: amP6, fontSize: fontSize),
              ),
              if (zArrows) ...[
                const SizedBox(height: 15),
                const AmIcon('ic_movetransform_z_guide_down'),
              ],
            ],
          ),
        ),
      ),
    ],
  );
}

/// RotateView.f7 handling: within 2° of a multiple of 45° the angle sticks to it; the 41° between
/// two such zones stretch over 45°.
double amSnap45(double f7) {
  for (var c = 0.0; c <= 360; c += 45) {
    if (f7 >= c - 2 && f7 < c + 2) return c;
  }
  final base = ((f7 - 2) / 45).floor() * 45.0;
  return (f7 - base - 2) / 41 * 45 + base;
}

/// AM's RotateView (com.alightcreative.widget.RotateView) as fragment_move_transform sets it: a
/// ring with a gradient arc for the angle (thicker arcs past one and two turns), the angle
/// counter-clockwise in a box, the turn count over it, and a white grip on the ring. A drag
/// after the tap timeout turns it by whole degrees with the 45° snap; a tap opens the keypad.
class AmRotateView extends StatefulWidget {
  const AmRotateView({
    super.key,
    required this.angle,
    required this.onAngle,
    required this.onStart,
    required this.onEnd,
    required this.onTap,
  });

  /// Degrees, clockwise on screen, as the layer's rotation.
  final double angle;
  final ValueChanged<double> onAngle;
  final VoidCallback onStart, onEnd, onTap;

  @override
  State<AmRotateView> createState() => _AmRotateViewState();
}

class _AmRotateViewState extends State<AmRotateView> {
  double? _angle;
  Duration _down = Duration.zero;
  double _accum = 0, _prevAngle = 0;

  double _fingerAngle(Offset p) {
    final s = context.size!;
    return math.atan2(p.dy - s.height / 2, p.dx - s.width / 2) * 57.2958;
  }

  @override
  Widget build(BuildContext context) {
    final angle = _angle ?? widget.angle;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        _down = e.timeStamp;
        widget.onStart();
        _accum = angle;
        _prevAngle = _fingerAngle(e.localPosition);
      },
      onPointerMove: (e) {
        if (e.timeStamp - _down <= _tapTimeout) return;
        final a = _fingerAngle(e.localPosition);
        var d = a - _prevAngle;
        if (d > 180) {
          d -= 360;
        } else if (d < -180) {
          d += 360;
        }
        _accum += d;
        _prevAngle = a;
        final r = _accum.roundToDouble();
        final f7 = (3600000 + r) % 360;
        var c = amSnap45(f7) - f7;
        if (c < -360) {
          c += 360;
        } else if (c > 360) {
          c -= 360;
        }
        final next = (r + c).clamp(-3600000.0, 3600000.0);
        if ((next - (_angle ?? widget.angle)).abs() > 0.01) {
          setState(() => _angle = next);
          widget.onAngle(next);
        }
      },
      onPointerUp: (e) {
        if (e.timeStamp - _down <= _tapTimeout) {
          widget.onTap();
        } else {
          widget.onEnd();
        }
        setState(() => _angle = null);
      },
      child: CustomPaint(size: Size.infinite, painter: _RotatePainter(angle)),
    );
  }
}

class _RotatePainter extends CustomPainter {
  _RotatePainter(this.angle);
  final double angle;

  // rotateStrokeWidth 2.5 dp (also the text box radius), rotateGripSize 35 dp, rotateMargin 2 dp.
  static const _stroke = 2.5, _grip = 35.0, _margin = 2.0;
  static const _trackBg = Color(0x4c000000), _m1 = Color(0xff63f2c6);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = math.min(size.width, size.height) / 2 - _margin - _grip / 2;
    if (r <= 0) return;
    final ring = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _stroke
        ..color = _trackBg,
    );
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..shader = const SweepGradient(
        colors: [amC1, _m1, amC1],
      ).createShader(ring);
    double rad(double deg) => deg * math.pi / 180;
    canvas.drawArc(ring, 0, rad(angle), false, arc);
    if (angle.abs() > 360) {
      arc.strokeWidth = _stroke * 2;
      canvas.drawArc(ring, 0, rad(angle - 360 * angle.sign), false, arc);
    }
    if (angle.abs() > 720) {
      arc.strokeWidth = _stroke * 3;
      canvas.drawArc(ring, 0, rad(angle - 720 * angle.sign), false, arc);
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: c, width: 1.182 * r, height: 0.62 * r),
        const Radius.circular(_stroke),
      ),
      Paint()..color = AmColors.s9,
    );
    // Java's % keeps the sign; the readout counts counter-clockwise.
    final f5 = -(angle.remainder(360));
    final turns = (angle.abs() / 360).floor();
    final text = '${turns > 0 && f5 > 0 ? '+' : ''}${f5.round()}º';
    // drawText at (h + text bounds height) / 2: the digits' height is centred.
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: AmColors.y1, fontSize: 0.4 * r, height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final baseline = tp.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    // shortcut: digits taken as 0.71 em tall (Roboto); measure the glyphs if the font changes.
    tp.paint(
      canvas,
      Offset(c.dx - tp.width / 2, c.dy + 0.71 * 0.4 * r / 2 - baseline),
    );
    if (turns > 0) {
      final m = TextPainter(
        text: TextSpan(
          text: angle > 0 ? '-$turns×' : '$turns×',
          style: TextStyle(color: amP6, fontSize: 0.2 * r, height: 1),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final b = m.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      m.paint(canvas, Offset(c.dx - m.width / 2, c.dy - 0.42 * r - b));
    }
    final grip = c + Offset(math.cos(rad(angle)), math.sin(rad(angle))) * r;
    canvas.drawCircle(
      grip + const Offset(0, 2),
      _grip / 2,
      Paint()
        ..color = const Color.fromARGB(76, 0, 0, 0)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.8),
    );
    canvas.drawCircle(grip, _grip / 2, Paint()..color = AmColors.w1);
  }

  @override
  bool shouldRepaint(_RotatePainter old) => old.angle != angle;
}

/// The scale that gives a layer scaled to nothing [d] px more on [side] (0 the width, 1 the
/// height, null the larger one), both sides together under [lock]. Null when the side has a
/// size, which the scale can then be multiplied from. [unit] is Viewer.bounds' and [w] x [h]
/// the bounds now, borders included.
List<double>? amScaleFromNothing(
  List<double> scale,
  List<double>? unit,
  double w,
  double h,
  double d, {
  required bool lock,
  int? side,
}) {
  bool gone(int i) => scale[i].abs() < 1e-5;
  if (unit == null) return null;
  if (!(lock ? gone(0) && gone(1) : gone(side!))) return null;
  final full = [unit[2] - w, unit[3] - h];
  final i = side ?? (full[1] > full[0] ? 1 : 0);
  if (full[i] <= 0) return scale;
  final f = math.max(0.0, d) / full[i];
  if (lock) return [unit[0] * f, unit[1] * f];
  return [...scale]..[i] = unit[i] * f;
}
