import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'am_ui.dart';

/// AM's colors that only the settings rows use.
const amS10 = Color(0xff262a3c);
const amP3 = Color(0xffa9abb4);
const amP6 = Color(0xff9d9fa5);
const amP10 = Color(0xff474d70);
const amP11 = Color(0xff3d4260);
const amC1 = Color(0xff69fc97);
const _d1 = Color(0xffbdbdbd);

/// AM's ValueSpinner (com.alightcreative.widget.ValueSpinner): a ruler of ticks, one value per
/// tick (5.5 dp, whole pixels), fading to both edges, every fifth tick white, and the needle on
/// the current value. Dragging left raises the value; a fling over 300 px/s coasts, then snaps.
class AmValueSpinner extends StatefulWidget {
  const AmValueSpinner({
    super.key,
    required this.value,
    required this.onChanged,
    this.min,
    this.max,
    this.onStart,
    this.onEnd,
    this.needle = AmColors.y1,
    this.zeroLine = false,
    this.tickSpacing = 5.5,
    this.inset = 8,
    this.snapped = false,
    this.bright = const {},
  });

  final int value;

  /// brightMarks: values drawn like the zero line, as a param's ticks are.
  final Set<int> bright;

  /// tickSpacing in dp, truncated to whole pixels, and paddingTop/Bottom: where the ticks end.
  final double tickSpacing, inset;

  /// The range, when AM sets limitRange; null leaves that side open.
  final int? min, max;
  final ValueChanged<int> onChanged;
  final VoidCallback? onStart, onEnd;
  final Color needle;
  final bool zeroLine;

  /// VS: pendingSnap starts true, so the first draw moves the needle onto the middle tick;
  /// each setValue moves it back half a tick. Panels that set no value after the first draw,
  /// as Move & Transform's, show it snapped.
  final bool snapped;

  @override
  State<AmValueSpinner> createState() => _AmValueSpinnerState();
}

class _AmValueSpinnerState extends State<AmValueSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fling;
  double? _scroll; // In logical px, value * spacing at rest.
  bool _tracking = false;
  int _last = 0;

  @override
  void initState() {
    super.initState();
    _fling = AnimationController.unbounded(vsync: this)
      ..addListener(() => _scrollTo(_fling.value));
  }

  double _spacing(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return (widget.tickSpacing * dpr).floorToDouble() / dpr;
  }

  @override
  void dispose() {
    _fling.dispose();
    super.dispose();
  }

  double _clamp(double s, double ts) => s.clamp(
    widget.min == null ? double.negativeInfinity : widget.min! * ts,
    widget.max == null ? double.infinity : widget.max! * ts,
  );

  void _scrollTo(double s) {
    final ts = _spacing(context);
    final c = _clamp(s, ts);
    setState(() => _scroll = c);
    final v = (c / ts).round();
    if (v != _last) {
      _last = v;
      widget.onChanged(v);
    }
    // limitRange: reaching an end stops a fling.
    if (_fling.isAnimating && c != s) _fling.stop();
  }

  void _start() {
    if (_tracking) return;
    _tracking = true;
    widget.onStart?.call();
  }

  void _stop() {
    final ts = _spacing(context);
    final snapped = ((_scroll ?? 0) / ts).round() * ts;
    _tracking = false;
    widget.onEnd?.call();
    setState(() => _scroll = snapped);
  }

  @override
  Widget build(BuildContext context) {
    final ts = _spacing(context);
    if (!_tracking) {
      _scroll = widget.value * ts;
      _last = widget.value;
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragDown: (_) => _fling.stop(),
      onHorizontalDragUpdate: (d) {
        _start();
        _scrollTo(_scroll! - d.delta.dx);
      },
      onHorizontalDragEnd: (d) {
        final vx = d.velocity.pixelsPerSecond.dx;
        if (vx.abs() * dpr <= 300) return _stop();
        // shortcut: Flutter's Android-style scroll physics stand in for OverScroller's fling
        // curve; the snap and the stop at the range ends are AM's.
        _fling.value = _scroll!;
        _fling
            .animateWith(
              ClampingScrollSimulation(position: _scroll!, velocity: -vx),
            )
            .whenCompleteOrCancel(() {
              if (mounted && _tracking) _stop();
            });
      },
      onHorizontalDragCancel: () {
        if (_tracking) _stop();
      },
      child: CustomPaint(
        size: Size.infinite,
        painter: _SpinnerPainter(
          scroll: _scroll!,
          spacing: ts,
          min: widget.min,
          max: widget.max,
          needle: widget.needle,
          zeroLine: widget.zeroLine,
          bright: widget.bright,
          inset: widget.inset,
          snapped: widget.snapped,
          px: 1 / dpr,
        ),
      ),
    );
  }
}

class _SpinnerPainter extends CustomPainter {
  _SpinnerPainter({
    required this.scroll,
    required this.spacing,
    required this.min,
    required this.max,
    required this.needle,
    required this.zeroLine,
    required this.bright,
    required this.inset,
    required this.snapped,
    required this.px,
  });

  /// One device pixel: AM reads tickWidth and needleWidth with getDimensionPixelOffset, so
  /// 0.5 dp and 1.5 dp are truncated to whole pixels.
  final double scroll, spacing, px, inset;
  final int? min, max;
  final Color needle;
  final bool zeroLine, snapped;
  final Set<int> bright;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, half = w / 2;
    // VS:641, in whole pixels: unsnapped, the needle sits half a tick (tickSpacing / 2,
    // truncated) left of the middle tick.
    final ts = (spacing / px).round();
    final center =
        ((w / px).round() ~/ ts ~/ 2) * spacing -
        (snapped ? 0 : (ts ~/ 2) * px);
    final top = inset, bottom = size.height - inset;
    final p = Paint()..strokeCap = StrokeCap.round;
    final first = ((scroll - center) / spacing).floor() - 1;
    final last = ((scroll + w - center) / spacing).ceil() + 1;
    for (var k = first; k <= last; k++) {
      if ((min != null && k < min!) || (max != null && k > max!)) continue;
      final x = center + k * spacing - scroll;
      final a = (1 - (x - half).abs() / half).clamp(0.0, 1.0);
      if ((zeroLine && k == 0) || bright.contains(k)) {
        p
          ..color = AmColors.w1.withValues(alpha: (a + 1) / 2)
          ..strokeWidth = _whole(1.5);
      } else {
        p
          ..color = (k % 5 == 0 ? AmColors.w1 : _d1).withValues(alpha: a)
          ..strokeWidth = _whole(0.5);
      }
      canvas.drawLine(Offset(x, top), Offset(x, bottom), p);
    }
    final v = (scroll / spacing).round();
    final x = center + v * spacing - scroll;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = needle
        ..strokeWidth = _whole(1.5),
    );
  }

  double _whole(double dp) => math.max(1, (dp / px).floorToDouble()) * px;

  @override
  bool shouldRepaint(_SpinnerPainter old) =>
      old.scroll != scroll ||
      old.spacing != spacing ||
      old.snapped != snapped ||
      old.needle != needle ||
      old.min != min ||
      old.max != max ||
      old.zeroLine != zeroLine ||
      !setEquals(old.bright, bright);
}

/// The value box beside a spinner: 45 dp tall on round_rect4dp_bl1_20 (#33000000), the text at
/// its end, shrunk from 14 to fit.
class AmValueBox extends StatelessWidget {
  const AmValueBox({
    super.key,
    required this.text,
    required this.onTap,
    required this.label,
    this.width = 56,
  });

  final String text, label;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    value: text,
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        width: width,
        height: 45,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: AlignmentDirectional.centerEnd,
        decoration: BoxDecoration(
          color: const Color(0x33000000),
          borderRadius: BorderRadius.circular(4),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text,
            maxLines: 1,
            style: const TextStyle(fontSize: 14, color: AmColors.w1),
          ),
        ),
      ),
    ),
  );
}

/// AM's SwitchCompat (Widget.AppCompat.CompoundButton.Switch under AppTheme): a 20 dp thumb
/// over a 14 dp track, the track black at 30% when off; on, both take colorAccent #29e59c, the
/// track at 30%. Sizes were measured on AM; the drawables are shrunk out of the APK.
class AmSwitch extends StatelessWidget {
  const AmSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    toggled: value,
    label: label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!value),
      child: SizedBox(
        width: 46,
        height: 40,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: value ? 1 : 0),
          duration: const Duration(milliseconds: 150),
          builder: (_, t, _) => CustomPaint(painter: _SwitchPainter(t)),
        ),
      ),
    ),
  );
}

class _SwitchPainter extends CustomPainter {
  _SwitchPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    // Measured on AM at 3x: track 23 dp, ending 11.3 dp inside the view; the thumb's centre
    // 1.7 dp inside either end.
    final cy = size.height / 2, r = size.width - 11.3;
    final on = Color.lerp(const Color(0xffececec), AmColors.accentMed, t)!;
    final track = Color.lerp(
      const Color(0x4d000000),
      AmColors.accentMed.withValues(alpha: 0.3),
      t,
    )!;
    canvas.drawRRect(
      RRect.fromLTRBR(r - 23, cy - 7, r, cy + 7, const Radius.circular(7)),
      Paint()..color = track,
    );
    final x = r - 21.3 + 19.6 * t;
    canvas.drawCircle(
      Offset(x, cy + 1),
      10,
      Paint()
        ..color = const Color(0x40000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
    );
    canvas.drawCircle(Offset(x, cy), 10, Paint()..color = on);
  }

  @override
  bool shouldRepaint(_SwitchPainter old) => old.t != t;
}

/// A settings row's 75 dp label: tapping it makes its value the target of the keyframe and
/// graph buttons, shown in Y1 on A11 with the keyframe sign (ic_keyframe_sign) in Y1. The sign
/// shows when the value is keyed.
class AmSettingLabel extends StatelessWidget {
  const AmSettingLabel({
    super.key,
    required this.text,
    required this.selected,
    required this.keyed,
    required this.onTap,
    this.normal = amS10,
    this.height = 45,
  });

  final String text;
  final bool selected, keyed;
  final VoidCallback onTap;

  /// The unselected background: S10 in the shadow list, P11 at 30% in a border.
  final Color normal;
  final double height;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: text,
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        width: 75,
        height: height,
        // layout_margin only offsets the label's own constraints: the view after it starts
        // at the label's edge, so the end margin takes no room.
        margin: const EdgeInsets.fromLTRB(3, 3, 0, 3),
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: selected ? AmColors.a11 : normal,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Stack(
          children: [
            Center(
              // Autosized from 8 to 12 dp, two lines at most.
              child: Text(
                text,
                maxLines: 2,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? AmColors.y1 : AmColors.w1,
                ),
              ),
            ),
            if (keyed)
              Positioned(
                left: 0,
                top: 0,
                child: AmIcon(
                  'ic_keyframe_sign',
                  color: selected
                      ? AmColors.y1
                      : AmColors.w1.withValues(alpha: 0.5),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// AM's selector row buttons (effect_setting_selector): up to seven 27.5 dp buttons with 1 dp
/// gaps in a 5 dp round card, P11 or P10 when chosen, text W1 or Y1.
class AmSelector extends StatelessWidget {
  const AmSelector({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelect,
  });

  final List<String> options;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(3),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(5),
      child: SizedBox(
        height: 27.5,
        child: Row(
          children: [
            for (var i = 0; i < options.length; i++) ...[
              if (i > 0) const SizedBox(width: 1),
              Expanded(
                child: Semantics(
                  button: true,
                  selected: i == selected,
                  child: GestureDetector(
                    onTap: () => onSelect(i),
                    child: Container(
                      color: i == selected ? amP10 : amP11,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        // Buttons in AM's theme are textAllCaps.
                        child: Text(
                          options[i].toUpperCase(),
                          style: TextStyle(
                            fontSize: 14,
                            color: i == selected ? AmColors.y1 : AmColors.w1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

/// AlightSlider in alightSliderNormal (effect_setting_slider): an 18 dp W1 thumb on a 2.5 dp P3
/// track, Y1 from [origin] to the value, 1 dp P3 tick marks above and below. Values are in the
/// caller's units; a drag starts past half the touch slop, with no tap-to-jump.
class AmSlider extends StatefulWidget {
  const AmSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
    this.origin = 0,
    this.ticks = const [],
    this.snaps = const [],
    this.thumb = 18,
    this.onStart,
    this.onEnd,
  });

  final double value, min, max, step, origin;
  final List<double> ticks;

  /// AS snapValues: each owns a flat [_snapMargin] zone, and a finger within half of it lands
  /// exactly on the value.
  final List<double> snaps;

  /// The thumb's diameter: the effect sliders' layouts set 18 dp, alightSliderNormal is 25.
  final double thumb;

  static const _snapMargin = 8.0;

  /// AS.x: where [v] sits on a [w] wide slider, snap zones included.
  double xOf(double v, double w) {
    final u = w - thumb - snaps.length * _snapMargin;
    return thumb / 2 +
        (v - min) * u / math.max(1e-9, max - min) +
        _snapMargin * snaps.where((s) => s < v).length +
        (snaps.contains(v) ? _snapMargin / 2 : 0);
  }

  final ValueChanged<double> onChanged;
  final VoidCallback? onStart, onEnd;

  @override
  State<AmSlider> createState() => _AmSliderState();
}

class _AmSliderState extends State<AmSlider> {
  double? _start;
  bool _dragging = false;

  /// AS.k2h: a snap value when x is in its zone, else the value under x floored to the step
  /// (v - v % step, so from 0, not from min) and clamped.
  double _at(double x, double w) {
    final b = widget;
    const m = AmSlider._snapMargin;
    for (final s in b.snaps) {
      final sx = b.xOf(s, w);
      if (x >= sx - m / 2 && x <= sx + m / 2 + 1) return s;
    }
    final passed = b.snaps.where((s) => b.xOf(s, w) < x).length;
    final u = w - b.thumb - b.snaps.length * m;
    final v = (b.min + (x - b.thumb / 2 - m * passed) * (b.max - b.min) / u)
        .clamp(b.min, b.max);
    // A rounding nudge so 0.15 / 0.05 floors to 3, not 2.
    return ((v / b.step + 1e-6).floor() * b.step).clamp(b.min, b.max);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) => Listener(
      onPointerDown: (e) {
        _start = e.localPosition.dx;
        _dragging = false;
      },
      onPointerMove: (e) {
        if (_start == null) return;
        if (!_dragging) {
          if ((e.localPosition.dx - _start!).abs() <= kTouchSlop / 2) return;
          _dragging = true;
          widget.onStart?.call();
        }
        widget.onChanged(_at(e.localPosition.dx, c.maxWidth));
      },
      onPointerUp: (_) => _stop(),
      onPointerCancel: (_) => _stop(),
      child: CustomPaint(
        size: Size(c.maxWidth, c.maxHeight),
        painter: _SliderPainter(widget),
      ),
    ),
  );

  void _stop() {
    _start = null;
    if (_dragging) widget.onEnd?.call();
    _dragging = false;
  }
}

class _SliderPainter extends CustomPainter {
  _SliderPainter(this.s);
  final AmSlider s;

  @override
  void paint(Canvas canvas, Size size) {
    final thumb = s.thumb;
    final w = size.width, h = size.height;
    double x(double v) => s.xOf(v, w);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = amP3
      ..strokeWidth = 1;
    for (final t in s.ticks) {
      canvas.drawLine(Offset(x(t), h / 8), Offset(x(t), h / 4), p);
      canvas.drawLine(Offset(x(t), h * 3 / 4), Offset(x(t), h * 7 / 8), p);
    }
    p.strokeWidth = 2.5;
    canvas.drawLine(Offset(thumb / 2, h / 2), Offset(w - thumb / 2, h / 2), p);
    p.color = AmColors.y1;
    // AS.omz raises a value below min to min.
    canvas.drawLine(
      Offset(x(math.max(s.origin, s.min)), h / 2),
      Offset(x(s.value), h / 2),
      p,
    );
    canvas.drawCircle(
      Offset(x(s.value), h / 2),
      thumb / 2,
      Paint()..color = AmColors.w1,
    );
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.s.value != s.value ||
      old.s.min != s.min ||
      old.s.max != s.max ||
      old.s.origin != s.origin ||
      !listEquals(old.s.ticks, s.ticks) ||
      !listEquals(old.s.snaps, s.snaps);
}

/// swm.BTh for FLOAT and ANGLE values: the decimals follow [step]; an angle ends in º and, past
/// ±360, shows only what is left after whole turns (the turns are in [amTurnsText]).
String amParamText(double v, double step, {bool angle = false}) {
  final d = step < 9e-5
      ? 5
      : step < 9e-4
      ? 4
      : step < 0.009
      ? 3
      : step < 0.09
      ? 2
      : step < 0.9
      ? 1
      : 0;
  final m = !angle
      ? v
      : v > 360
      ? v % 360
      : v < -360
      ? -((-v) % 360)
      : v;
  final t = d == 0 ? '${m.round()}' : m.toStringAsFixed(d);
  return angle ? '$tº' : t;
}

/// propertyValueAux beside an angle: `N× + ` past 360, `-N×` past -360, else none.
String? amTurnsText(double v) => v > 360
    ? '${(v / 360).floor()}× + '
    : v < -360
    ? '-${(-v / 360).floor()}×'
    : null;

/// UPP's spinner step when the XML gives none: 1 for integers, else the power of ten below a
/// hundredth of the range, and not above the power of ten below a positive minimum.
double amAutoStep(double min, double max, {bool integer = false}) {
  if (integer) return 1;
  double p10(double x) =>
      math.pow(10, (math.log(x) / math.ln10).floor()).toDouble();
  final s = p10((max - min) / 100);
  return min > 0 ? math.min(s, p10(min)) : s;
}

/// RS.Rs: an effect spinner's value text by its `type`, from the value and step times the
/// param's `multiplier`.
String amSpinnerText(
  double v,
  double step,
  String? type, [
  double multiplier = 1,
]) {
  final m = v * multiplier, s = step * multiplier;
  switch (type) {
    case 'angle':
      return amParamText(m, s, angle: true);
    case 'angle-range':
      final t = amParamText(m, s, angle: true);
      return m.abs() <= 360 ? '±$t' : t;
    case 'integer' || 'rpm':
      return '${m.round()}';
    case 'hz':
      return '${m.toStringAsFixed(2)}Hz';
    case 'seconds':
      return '${m.toStringAsFixed(2)}s';
    case 'kelvin':
      return '${(m * 1000).round()}K';
    case 'percent' || 'relative-percent':
      final t = s < 0.009
          ? '${(m * 100).toStringAsFixed(1)}%'
          : s < 0.09
          ? '${(m * 100).round()}%'
          : s < 9.9
          ? '${(m * 10).round()}%'
          : '${m.round()}%';
      return type == 'relative-percent' && v >= 0 ? '+$t' : t;
  }
  return amParamText(m, s);
}

/// UPK.format: an effect slider's value text by its `type`.
String amSliderText(double v, String? type) => switch (type) {
  'percent' => '${(v * 100).round()}%',
  'relative-percent' => '${v >= 0 ? '+' : ''}${(v * 100).round()}%',
  'kelvin' => '${(v * 1000).round()}K',
  'angle' => '${v.toStringAsFixed(2)}º',
  'angle-range' => '±${v.toStringAsFixed(2)}º',
  'integer' || 'rpm' => '${v.round()}',
  'hz' => '${v.toStringAsFixed(2)}Hz',
  'seconds' => '${v.toStringAsFixed(2)}s',
  _ => v.toStringAsFixed(2),
};

/// UPK.calcSliderTypeValueForViewing: what the keypad shows per unit of the value.
double amViewScale(String? type) => switch (type) {
  'percent' || 'relative-percent' => 100,
  'kelvin' => 1000,
  _ => 1,
};

/// Quaternion.getPitch, getYaw, getRoll of `[x, y, z, w]`, in degrees.
List<double> amEuler(List<double> q) {
  final x = q[0], y = q[1], z = q[2], w = q[3];
  const r = 180 / math.pi;
  return [
    math.atan2(2 * (w * x + z * y), 1 - 2 * (x * x + y * y)) * r,
    math.asin((-2 * (x * z - w * y)).clamp(-1.0, 1.0)) * r,
    math.atan2(2 * (x * y + w * z), w * w + x * x - y * y - z * z) * r,
  ];
}

/// Quaternion.fromEulerAngles(pitch, yaw, roll) as `[x, y, z, w]`, with AM's degree factor.
List<double> amQuat(List<double> e) {
  final a = e[0] * 0.0174533 * 0.5, b = e[1] * 0.0174533 * 0.5;
  final c = e[2] * 0.0174533 * 0.5;
  final d6 = math.sin(a) * math.cos(b), d7 = math.cos(a) * math.sin(b);
  final d8 = math.cos(a) * math.cos(b), d9 = math.sin(a) * math.sin(b);
  return [
    d6 * math.cos(c) - d7 * math.sin(c),
    d7 * math.cos(c) + d6 * math.sin(c),
    d8 * math.sin(c) - d9 * math.cos(c),
    d8 * math.cos(c) + d9 * math.sin(c),
  ];
}

/// The raw touch AM's hue disc and bias bar handle themselves: a touch that starts on the pad
/// stays there (requestDisallowInterceptTouchEvent), so the list does not scroll; moves come as
/// deltas, and a quick tap within 300 ms of the last one is a double tap.
class _AmPad extends StatefulWidget {
  const _AmPad({
    required this.onStart,
    required this.onMove,
    required this.onEnd,
    required this.onDoubleTap,
    required this.child,
  });

  final VoidCallback onStart, onEnd, onDoubleTap;
  final ValueChanged<Offset> onMove;
  final Widget child;

  @override
  State<_AmPad> createState() => _AmPadState();
}

class _AmPadState extends State<_AmPad> {
  Duration _down = Duration.zero, _lastTap = const Duration(days: -1);
  Offset _at = Offset.zero, _moved = Offset.zero;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    gestures: {
      EagerGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            EagerGestureRecognizer.new,
            (_) {},
          ),
    },
    child: Listener(
      onPointerDown: (e) {
        _down = e.timeStamp;
        _at = e.position;
        _moved = Offset.zero;
        widget.onStart();
      },
      onPointerMove: (e) {
        _moved = e.position - _at;
        widget.onMove(e.delta);
      },
      onPointerUp: (e) {
        widget.onEnd();
        // ViewConfiguration: a 100 ms tap, 300 ms between taps, 100 dp of slop.
        if (e.timeStamp - _down <= const Duration(milliseconds: 100)) {
          if (_down - _lastTap < const Duration(milliseconds: 300) &&
              _moved.distance <= 100) {
            widget.onDoubleTap();
          }
          _lastTap = e.timeStamp;
        }
      },
      onPointerCancel: (_) => widget.onEnd(),
      child: widget.child,
    ),
  );
}

/// AM's HueDiscView: a hue wheel washed white toward the middle, the hue as the angle and the
/// strength (0-1) as the distance out. A drag moves the point 1/16 as far as the finger, kept
/// inside the disc; a double tap puts it back in the middle ([onReset]).
class AmHueDisc extends StatefulWidget {
  const AmHueDisc({
    super.key,
    required this.hue,
    required this.strength,
    required this.onStart,
    required this.onChanged,
    required this.onEnd,
    required this.onReset,
  });

  /// Degrees, and 0-1.
  final double hue, strength;
  final VoidCallback onStart, onEnd, onReset;
  final void Function(double hue, double strength) onChanged;

  @override
  State<AmHueDisc> createState() => _AmHueDiscState();
}

/// HueDiscView.wgr: the point for [hue] and [strength], in a unit square with (0.5, 0.5) at
/// the middle.
Offset amHueDiscPoint(double hue, double strength) {
  final r = hue / 57.2958;
  return Offset(
    math.cos(r) * strength / 2 + 0.5,
    math.sin(r) * strength / 2 + 0.5,
  );
}

/// HueDiscView.onTouchEvent's move: [p] plus [delta] / ([radius] × 16), back on the rim when
/// it leaves the disc; returns the point with its hue (degrees) and strength.
(Offset, double, double) amHueDiscDrag(Offset p, Offset delta, double radius) {
  var q = p + delta / (radius * 16);
  final d = q - const Offset(0.5, 0.5);
  if (d.distance > 0.5) q = const Offset(0.5, 0.5) + d / d.distance / 2;
  final m = q - const Offset(0.5, 0.5);
  return (q, math.atan2(m.dy, m.dx) * 57.2958, m.distance * 2);
}

class _AmHueDiscState extends State<AmHueDisc> {
  Offset? _p;

  @override
  Widget build(BuildContext context) => Semantics(
    label:
        'Hue ${widget.hue.toStringAsFixed(1)}º, '
        'strength ${(widget.strength * 100).toStringAsFixed(1)}%',
    child: _AmPad(
      onStart: () {
        _p = amHueDiscPoint(widget.hue, widget.strength);
        widget.onStart();
      },
      onMove: (d) {
        final (p, h, s) = amHueDiscDrag(_p!, d, context.size!.shortestSide / 2);
        _p = p;
        widget.onChanged(h, s);
      },
      onEnd: widget.onEnd,
      onDoubleTap: widget.onReset,
      child: CustomPaint(
        size: const Size.square(140),
        painter: _HueDiscPainter(amHueDiscPoint(widget.hue, widget.strength)),
      ),
    ),
  );
}

class _HueDiscPainter extends CustomPainter {
  _HueDiscPainter(this.p);
  final Offset p;

  static const _hues = [
    Color(0xffff0000),
    Color(0xffffff00),
    Color(0xff00ff00),
    Color(0xff00ffff),
    Color(0xff0000ff),
    Color(0xffff00ff),
    Color(0xffff0000),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2, c = size.center(Offset.zero);
    final disc = Rect.fromCircle(center: c, radius: r);
    final sweep = const SweepGradient(
      colors: _hues,
      stops: [0, 1 / 6, 2 / 6, 3 / 6, 4 / 6, 5 / 6, 1],
    ).createShader(disc);
    final white = const RadialGradient(
      colors: [Color(0xffffffff), Color(0x00000000)],
    ).createShader(disc);
    final fill = Paint();
    canvas.drawCircle(c, r, fill..shader = sweep);
    canvas.drawCircle(c, r, fill..shader = white);
    final s = math.sin(math.pi / 3) * r, k = math.cos(math.pi / 3) * r;
    void spokes(Paint line) {
      canvas.drawLine(c - Offset(r, 0), c + Offset(r, 0), line);
      canvas.drawLine(c - Offset(k, s), c + Offset(k, s), line);
      canvas.drawLine(c + Offset(k, -s), c + Offset(-k, s), line);
    }

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    spokes(line..shader = sweep);
    // onDraw lays the white wash three more times over the coloured spokes.
    for (var n = 0; n < 3; n++) {
      canvas.drawCircle(c, r, fill..shader = white);
    }
    spokes(
      line
        ..shader = null
        ..color = const Color(0x11000000),
    );
    final at = c + (p - const Offset(0.5, 0.5)) * r * 2;
    line.color = const Color(0xff000000);
    canvas.drawCircle(at, 4, line);
    canvas.drawLine(c, at, line);
  }

  @override
  bool shouldRepaint(_HueDiscPainter old) => old.p != p;
}

/// AM's YBiasView: a 40 × 140 grey bar; the bias (-1 to 1) is how far the point sits above or
/// below the middle. A drag moves it 1/16 as far as the finger; a double tap puts it at 0.
class AmYBias extends StatefulWidget {
  const AmYBias({
    super.key,
    required this.value,
    required this.onStart,
    required this.onChanged,
    required this.onEnd,
    required this.onReset,
  });

  final double value;
  final VoidCallback onStart, onEnd, onReset;
  final ValueChanged<double> onChanged;

  @override
  State<AmYBias> createState() => _AmYBiasState();
}

class _AmYBiasState extends State<AmYBias> {
  double _v = 0;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Bias ${widget.value.toStringAsFixed(3)}',
    child: _AmPad(
      onStart: () {
        _v = widget.value;
        widget.onStart();
      },
      onMove: (d) {
        _v = (_v - d.dy / (context.size!.height / 2 * 16)).clamp(-1, 1);
        widget.onChanged(_v);
      },
      onEnd: widget.onEnd,
      onDoubleTap: widget.onReset,
      child: CustomPaint(
        size: const Size(40, 140),
        painter: _YBiasPainter(widget.value),
      ),
    ),
  );
}

class _YBiasPainter extends CustomPainter {
  _YBiasPainter(this.v);
  final double v;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, Radius.circular(size.width / 8)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xffbbbbbb), Color(0xffeeeeee), Color(0xff444444)],
        ).createShader(box),
    );
    final mid = size.height / 2, x = size.width / 2;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x11000000);
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), line);
    final at = Offset(x, mid - v * 0.5 * size.height);
    line.color = const Color(0xff000000);
    canvas.drawLine(Offset(x, mid), at, line);
    canvas.drawCircle(at, 4, line);
  }

  @override
  bool shouldRepaint(_YBiasPainter old) => old.v != v;
}
