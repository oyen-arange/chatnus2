// AM's Edit Points (wGw/eiN with fragment_edit_points2, its top bar wGw/v and
// OutlineScrollerView): the panel, the bar, the outline scroller, the points drawn over the
// preview and the path math the edits use. Spec: re/notes/edit-points-spec.md.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'am_editor_bars.dart';
import 'am_shape_handles.dart';
import 'am_ui.dart';

/// ControlHandle: a knot's in handle, the knot, its out handle, or the segment after it
/// (where, at an open end, the next knot gets added).
enum EpHandle { handleIn, main, handleOut, curveOut }

/// The Edit Points part of AM's SceneSelection. [pending] (layer coordinates) is where the
/// next knot goes; [lasso] is in preview pixels.
class EpSel {
  int contour = 0, point = 0;
  Set<int> multi = {};
  EpHandle handle = EpHandle.main;
  double? curvePos;
  Offset? pending;
  List<Offset>? lasso;

  /// Contour [c] with nothing in it: ready to add a knot at the layer's origin (eiN:3251).
  void adding(int c) {
    contour = c;
    point = 0;
    multi = {};
    handle = EpHandle.curveOut;
    curvePos = 0.3;
    pending = Offset.zero;
  }
}

/// One knot at the playhead: handles are offsets from [p]. [keyed] and [here] say whether p, in
/// and out have keyframes and one on this frame.
class EpKnot {
  const EpKnot(
    this.p,
    this.inH,
    this.outH, {
    this.keyed = const [false, false, false],
    this.here = const [false, false, false],
  });
  final Offset p;
  final Offset? inH, outH;
  final List<bool> keyed, here;

  bool get corner => inH == null && outH == null;
}

class EpContour {
  const EpContour(this.knots, this.closed, this.exclude);
  final List<EpKnot> knots;
  final bool closed, exclude;
}

/// The point at [t] on the segment from [a] to [b] (straight when neither has a handle there).
Offset epSegPoint(EpKnot a, EpKnot b, double t) {
  final p1 = a.p + (a.outH ?? Offset.zero), p2 = b.p + (b.inH ?? Offset.zero);
  final u = 1 - t;
  return a.p * (u * u * u) +
      p1 * (3 * u * u * t) +
      p2 * (3 * u * t * t) +
      b.p * (t * t * t);
}

/// splitCubicBezierSegment at [t] (CBS:934-957): [a]'s new out handle, the new knot, and
/// [b]'s new in handle. A straight segment gets a corner knot and keeps its handles (eiN:1340).
(Offset?, EpKnot, Offset?) epSplit(EpKnot a, EpKnot b, double t) {
  if (a.outH == null && b.inH == null) {
    return (null, EpKnot(Offset.lerp(a.p, b.p, t)!, null, null), null);
  }
  final p0 = a.p, p1 = a.p + (a.outH ?? Offset.zero);
  final p2 = b.p + (b.inH ?? Offset.zero), p3 = b.p;
  Offset l(Offset x, Offset y) => Offset.lerp(x, y, t)!;
  final a2 = l(p0, p1), m = l(p1, p2), b3 = l(p2, p3);
  final a3 = l(a2, m), b2 = l(m, b3), mid = l(a3, b2);
  return (a2 - p0, EpKnot(mid, a3 - mid, b2 - mid), b3 - p3);
}

/// Corner to smooth (eiN:1707): handles along next minus previous, 3/8 of it each way.
(Offset, Offset) epSmooth(List<EpKnot> knots, int i) {
  final n = knots.length;
  final v = (knots[(i + 1) % n].p - knots[(n + i - 1) % n].p) * (3 / 8);
  return (-v, v);
}

/// AM's trackpad snapping (eiN.lBm and uu): finger travel maps 1:1 between the [targets]
/// (offsets from the start), and each target holds for 25 units of travel.
class EpSnap {
  EpSnap(Iterable<double> targets) {
    final s = {...targets, -100000.0, 100000.0}.toList()..sort();
    final f = s.where((x) => x < 0).length + (s.contains(0) ? 0.5 : 0.0);
    for (final (k, v) in s.indexed) {
      _keys
        ..add(v + (k - f) * 25)
        ..add(v + (k + 1 - f) * 25);
      _values
        ..add(v)
        ..add(v);
    }
  }
  final _keys = <double>[], _values = <double>[];

  double map(double x) {
    for (var i = 1; i < _keys.length; i++) {
      if (x <= _keys[i]) {
        final span = _keys[i] - _keys[i - 1];
        final f = span <= 0 ? 1.0 : ((x - _keys[i - 1]) / span).clamp(0.0, 1.0);
        return _values[i - 1] + (_values[i] - _values[i - 1]) * f;
      }
    }
    return _values.last;
  }

  /// Whether [v] sits on a target (a snap guide shows).
  bool holds(double v) => _values.contains(v);
}

// ---- The top bar (fragment_edit_points_actionbar) ----

class AmEditPointsBar extends StatelessWidget {
  const AmEditPointsBar({
    super.key,
    required this.keyframes,
    required this.onMode,
    required this.onBack,
    this.titleScaler = TextScaler.noScaling,
  });

  final bool keyframes;
  final ValueChanged<bool> onMode;
  final VoidCallback onBack;
  final TextScaler titleScaler;

  @override
  Widget build(BuildContext context) {
    // actionbar_segment_left/right_bg: 4.5 dp inset top and bottom, 0.5 dp on the outer side,
    // rounded outer corners; activated A10, else S9.
    Widget segment(bool left, bool on, String icon, String tip, bool mode) =>
        Tooltip(
          message: tip,
          child: GestureDetector(
            onTap: () => onMode(mode),
            child: Container(
              width: 40,
              margin: EdgeInsets.only(
                top: 4.5,
                bottom: 4.5,
                left: left ? 0.5 : 0,
                right: left ? 0 : 0.5,
              ),
              decoration: BoxDecoration(
                color: on ? AmColors.a10 : AmColors.s9,
                borderRadius: BorderRadius.horizontal(
                  left: Radius.circular(left ? 4 : 0),
                  right: Radius.circular(left ? 0 : 4),
                ),
              ),
              child: Center(
                child: AmIcon(icon, color: on ? AmColors.y1 : AmColors.w1),
              ),
            ),
          ),
        );
    return Container(
      height: 42,
      color: AmColors.s8,
      child: Row(
        children: [
          AmIconButton(
            icon: 'ac_ic_back',
            tooltip: 'Back',
            onPressed: onBack,
            width: 40,
          ),
          Expanded(
            child: Text(
              'Edit Points',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textScaler: titleScaler,
              style: const TextStyle(fontSize: 14, color: AmColors.w1),
            ),
          ),
          segment(true, keyframes, 'ic_keyframe_add_hollow', 'Keyframes', true),
          segment(false, !keyframes, 'ic_point_add', 'Points', false),
          const SizedBox(width: 5),
        ],
      ),
    );
  }
}

// ---- The panel (fragment_edit_points2) ----

/// One left-column button: its icon, whether it shows activated (Y1 tint) and its alpha.
class EpSlot {
  const EpSlot(
    this.icon,
    this.tooltip,
    this.onTap, {
    this.active = false,
    this.dim = false,
    this.onLongPress,
    this.background = false,
  });
  final String icon, tooltip;
  final VoidCallback? onTap, onLongPress;
  final bool active, dim;

  /// selectable_light_icon_bg (the add and remove button).
  final bool background;
}

class AmEditPointsPanel extends StatefulWidget {
  const AmEditPointsPanel({
    super.key,
    required this.slots,
    required this.guide,
    required this.onPadDown,
    required this.onPadMove,
    required this.onPadUp,
    required this.scroller,
    this.height = 200,
  });

  /// 200 dp under a phone's timeline; a desk's inspector gives its whole height.
  final double height;

  /// Back, then the three buttons below it; null leaves the slot empty (INVISIBLE).
  final List<EpSlot?> slots;
  final String guide;
  final VoidCallback onPadDown;

  /// Finger travel in device pixels, as AM's trackpad takes it.
  final ValueChanged<Offset> onPadMove;
  final VoidCallback onPadUp;
  final Widget scroller;

  @override
  State<AmEditPointsPanel> createState() => _PanelState();
}

class _PanelState extends State<AmEditPointsPanel> {
  /// The finger on the trackpad; others are ignored until it lifts.
  int? _finger;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    Widget slot(EpSlot? s) {
      if (s == null) return const SizedBox.shrink();
      final color = s.onTap == null
          ? AmColors.s1
          : s.active
          ? AmColors.y1
          : AmColors.w1;
      return Tooltip(
        message: s.tooltip,
        child: InkResponse(
          onTap: s.onTap,
          onLongPress: s.onLongPress,
          radius: 26,
          child: Opacity(
            opacity: s.dim ? 0.3 : 1,
            child: Center(child: AmIcon(s.icon, color: color)),
          ),
        ),
      );
    }

    Widget corner(String name, Alignment a) => Align(
      alignment: a,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: AmIcon('ic_transform_guide_$name'),
      ),
    );
    return Container(
      height: w.height,
      color: AmColors.a9,
      child: Row(
        children: [
          SizedBox(
            width: 60,
            child: Column(
              // 50 dp each, a phone's 200 dp shared four ways, at the top of a taller one.
              children: [
                for (final s in w.slots) SizedBox(height: 50, child: slot(s)),
              ],
            ),
          ),
          const VerticalDivider(
            width: 0.7,
            thickness: 0.7,
            color: AmColors.a11,
          ),
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                if (_finger != null) return;
                _finger = e.pointer;
                w.onPadDown();
              },
              onPointerMove: (e) {
                if (e.pointer == _finger) w.onPadMove(e.delta * dpr);
              },
              onPointerUp: (e) => _lift(e.pointer),
              onPointerCancel: (e) => _lift(e.pointer),
              child: ColoredBox(
                color: const Color(0xff262a3c),
                child: Stack(
                  children: [
                    corner('topleft', Alignment.topLeft),
                    corner('topright', Alignment.topRight),
                    corner('bottomleft', Alignment.bottomLeft),
                    corner('bottomright', Alignment.bottomRight),
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Text(
                          w.guide,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xff9d9fa5),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const VerticalDivider(
            width: 0.7,
            thickness: 0.7,
            color: AmColors.a11,
          ),
          SizedBox(width: 60, child: w.scroller),
        ],
      ),
    );
  }

  void _lift(int pointer) {
    if (pointer != _finger) return;
    _finger = null;
    widget.onPadUp();
  }
}

// ---- The outline scroller (OutlineScrollerView) ----

const _base = Color(0xffc7dcf4);

/// The selected contour unrolled down a strip that loops; the middle line is the cursor.
/// Scrolling picks what is under it; taps above or below step along (OSVtap).
class AmOutlineScroller extends StatefulWidget {
  const AmOutlineScroller({
    super.key,
    required this.contour,
    required this.sel,
    required this.onPick,
  });

  final EpContour? contour;
  final EpSel sel;

  /// A knot, handle or segment place picked on the strip.
  final void Function(int point, EpHandle handle, double t) onPick;

  @override
  State<AmOutlineScroller> createState() => _ScrollerState();
}

typedef _Info = (int, EpHandle, double);

class _ScrollerState extends State<AmOutlineScroller>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController.unbounded(
    vsync: this,
  )..addListener(() => _scrollTo(_anim.value, user: !_steering));
  double _y = 0;
  bool _steering = false;
  _Info? _shown;
  _Layout _layout = _Layout.of(null);

  @override
  void initState() {
    super.initState();
    _layout = _Layout.of(widget.contour);
    _sync(jump: true);
  }

  @override
  void didUpdateWidget(AmOutlineScroller old) {
    super.didUpdateWidget(old);
    _layout = _Layout.of(widget.contour);
    _sync(jump: true);
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  _Info get _selInfo {
    final s = widget.sel;
    return (
      s.point,
      s.handle,
      s.handle == EpHandle.curveOut ? s.curvePos ?? 0.5 : 0,
    );
  }

  /// Follows a selection made elsewhere (preview taps, buttons), without animating.
  void _sync({required bool jump}) {
    final want = _selInfo;
    if (want == _shown || _anim.isAnimating) return;
    _shown = want;
    _y = _layout.place(want.$1, want.$2, want.$3);
  }

  void _scrollTo(double y, {required bool user}) {
    setState(() => _y = y);
    if (!user) return;
    final info = _layout.info(_y, _shown);
    if (info == null || info == _shown) return;
    _shown = info;
    widget.onPick(info.$1, info.$2, info.$3);
  }

  /// sP: animated the short way round the loop.
  void _go(int point, EpHandle h, double t) {
    final total = _layout.total;
    var target = _layout.place(point, h, t);
    target += ((_y - target) / total).round() * total;
    _shown = (point, h, h == EpHandle.curveOut ? t : 0);
    widget.onPick(point, h, t);
    _steering = true;
    _anim
      ..value = _y
      ..animateTo(
        target,
        duration: const Duration(milliseconds: 250),
      ).whenCompleteOrCancel(() => _steering = false);
  }

  void _tap(double y, double h) {
    final c = widget.contour;
    if (c == null || c.knots.isEmpty) return;
    final n = c.knots.length;
    final (k, handle, t) = _shown ?? _selInfo;
    if (k >= n) return;
    final knot = c.knots[k];
    final open = !c.closed;
    final first = k == 0 && open, last = k == n - 1 && open;
    int w(int i) => (i % n + n) % n;
    const main = EpHandle.main;
    if (y > 0.35 * h && y < 0.65 * h && !knot.corner) {
      if (handle != main) _go(k, main, 0);
      return;
    }
    // OSVtap as the smali has it, odd steps included (spec 7.4).
    if (y < 0.4 * h) {
      switch (handle) {
        case EpHandle.handleIn:
          _go(w(k - 1), main, 0);
        case EpHandle.main when knot.inH != null && !first:
          _go(k, EpHandle.handleIn, 0);
        case EpHandle.main when first:
          _go(w(k - 1), EpHandle.curveOut, 0.7);
        case EpHandle.main:
          _go(w(k - 1), main, 0);
        case EpHandle.handleOut when knot.outH != null && !first:
          _go(k, EpHandle.handleIn, 0);
        case EpHandle.handleOut:
          _go(w(k + 1), main, 0);
        case EpHandle.curveOut when last && t > 0.5:
          _go(k, EpHandle.curveOut, 0.3);
        case EpHandle.curveOut:
          _go(k, main, 0);
      }
    } else if (y > 0.6 * h) {
      switch (handle) {
        case EpHandle.handleIn when knot.outH != null && !last:
          _go(k, EpHandle.handleOut, 0);
        case EpHandle.handleIn:
          _go(w(k - 1), main, 0);
        case EpHandle.main when knot.outH != null && !last:
          _go(k, EpHandle.handleOut, 0);
        case EpHandle.main when last:
          _go(k, EpHandle.curveOut, 0.3);
        case EpHandle.main:
          _go(w(k + 1), main, 0);
        case EpHandle.handleOut:
          _go(w(k + 1), main, 0);
        case EpHandle.curveOut when last && t < 0.5:
          _go(k, EpHandle.curveOut, 0.7);
        case EpHandle.curveOut:
          _go(w(k + 1), main, 0);
      }
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragDown: (_) => _anim.stop(),
      onVerticalDragUpdate: (d) => _scrollTo(_y - d.delta.dy, user: true),
      onVerticalDragEnd: (d) {
        _steering = false;
        // OverScroller with five times the scroll friction.
        _anim
          ..value = _y
          ..animateWith(
            ClampingScrollSimulation(
              position: _y,
              velocity: -d.velocity.pixelsPerSecond.dy,
              friction: 0.015 * 5,
            ),
          );
      },
      onTapUp: (d) => _tap(d.localPosition.dy, box.maxHeight),
      child: CustomPaint(
        size: Size(box.maxWidth, box.maxHeight),
        painter: _ScrollerPainter(
          _layout,
          widget.contour,
          _y,
          _shown ?? _selInfo,
          widget.sel.multi.isNotEmpty,
        ),
      ),
    ),
  );
}

/// The strip's lengths (setOutline): segments map to 75..95 dp by their length; an open
/// contour's gap gets 225 dp, an empty one a 75 dp dummy.
class _Layout {
  _Layout(this.lengths, this.open)
    : starts = [
        for (var i = 0, s = 0.0; i < lengths.length; s += lengths[i], i++) s,
      ],
      total = lengths.fold(0.0, (a, b) => a + b);

  factory _Layout.of(EpContour? c) {
    final knots = c?.knots ?? const [];
    final n = knots.length;
    if (n == 0) return _Layout(const [75], true);
    final raw = [
      for (var i = 0; i < n; i++)
        math.max(1.0, _length(knots[i], knots[(i + 1) % n])),
    ];
    final lo = raw.reduce(math.min), hi = raw.reduce(math.max);
    final mapped = [
      for (final l in raw) 75 + (l - lo) / math.max(0.01, hi - lo) * 20,
    ];
    if (!c!.closed) mapped[n - 1] = 225;
    return _Layout(mapped, !c.closed);
  }

  static double _length(EpKnot a, EpKnot b) {
    var len = 0.0;
    var prev = a.p;
    for (var i = 1; i <= 16; i++) {
      final p = epSegPoint(a, b, i / 16);
      len += (p - prev).distance;
      prev = p;
    }
    return len;
  }

  final List<double> lengths, starts;
  final double total;
  final bool open;

  /// sP: where [point]'s place sits on the strip.
  double place(int point, EpHandle h, double t) {
    final k = point.clamp(0, lengths.length - 1);
    return starts[k] +
        (h == EpHandle.curveOut ? 12 + (lengths[k] - 24) * t : 0);
  }

  /// What the cursor at [y] is on; near a knot, the handle already picked there stays.
  _Info? info(double y, _Info? now) {
    final c = y % total;
    var k = starts.lastIndexWhere((s) => s <= c);
    if (k < 0) k = 0;
    final s = c - starts[k], len = lengths[k];
    if (s > 12 && s < len - 12) {
      return (k, EpHandle.curveOut, (s - 12) / (len - 24));
    }
    final j = s <= 12 ? k : (k + 1) % lengths.length;
    if (now != null && now.$1 == j && now.$2 != EpHandle.curveOut) return now;
    return (j, EpHandle.main, 0);
  }
}

class _ScrollerPainter extends CustomPainter {
  _ScrollerPainter(this.layout, this.contour, this.y, this.info, this.multi);
  final _Layout layout;
  final EpContour? contour;
  final double y;
  final _Info info;
  final bool multi;

  @override
  void paint(Canvas canvas, Size size) {
    final knots = contour?.knots ?? const <EpKnot>[];
    final total = layout.total;
    final cy = y % total;
    final xs = [for (final k in knots) k.p.dx];
    final lo = xs.isEmpty ? 0.0 : xs.reduce(math.min);
    final hi = xs.isEmpty ? 0.0 : xs.reduce(math.max);
    // OSV:1168, padding 8 dp a side, pointSize 5 dp.
    double x(double v) => hi - lo < 1e-6
        ? size.width / 2
        : (v - lo) / (hi - lo) * (size.width - 5 - 16) + 2.5 + 8;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(0, size.height / 2 - cy - 2 * total);
    final n = knots.length;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final fill = Paint();
    final center = 2 * total + cy;
    for (var rep = 0; rep < 5; rep++) {
      final o = rep * total;
      for (var k = 0; k < n; k++) {
        final a = knots[k], y0 = o + layout.starts[k], len = layout.lengths[k];
        final isGap = layout.open && k == n - 1;
        final inside =
            !multi && info.$1 == k && info.$2 == EpHandle.curveOut && rep == 2;
        if (!isGap && n > 1) {
          final b = knots[(k + 1) % n];
          stroke.color = inside ? AmColors.y1 : _base;
          final path = Path()..moveTo(x(a.p.dx), y0);
          if (a.outH == null && b.inH == null) {
            path.lineTo(x(b.p.dx), y0 + len);
          } else {
            path.cubicTo(
              x(a.p.dx + (a.outH?.dx ?? 0)),
              y0 + len / 3,
              x(b.p.dx + (b.inH?.dx ?? 0)),
              y0 + len * 2 / 3,
              x(b.p.dx),
              y0 + len,
            );
          }
          canvas.drawPath(path, stroke);
          if (inside) {
            final t = info.$3, at = epSegPoint(a, b, t);
            canvas.drawCircle(
              Offset(x(at.dx), y0 + 12 + (len - 24) * t),
              2.5 * 0.7,
              fill..color = AmColors.y1,
            );
          }
        }
        if (isGap) {
          // The open gap: dashed at alpha 90 for its first and last 30%, plus marks at 30%
          // and 70% where a knot gets added before the first or after the last.
          final to = Offset(x(knots[0].p.dx), y0 + len);
          final from = Offset(x(a.p.dx), y0);
          final dash = Paint()
            ..color = _base.withAlpha(90)
            ..strokeWidth = 0.5;
          for (final (s, e) in [(0.0, 0.3), (0.7, 1.0)]) {
            for (var f = s; f < e; f += 4 / len) {
              canvas.drawLine(
                Offset.lerp(from, to, f)!,
                Offset.lerp(from, to, math.min(e, f + 2 / len))!,
                dash,
              );
            }
          }
          for (final (mark, front) in [(0.3, true), (0.7, false)]) {
            final active =
                rep == 2 &&
                info.$1 == k &&
                info.$2 == EpHandle.curveOut &&
                (info.$3 < 0.5) == front;
            final c = Offset.lerp(from, to, mark)!;
            final arm = 2.5 * (active ? 2.2 : 1.8);
            final p = Paint()
              ..color = active ? AmColors.y1 : _base
              ..strokeWidth = active ? 1 : 0.5;
            canvas
              ..drawLine(c - Offset(arm, 0), c + Offset(arm, 0), p)
              ..drawLine(c - Offset(0, arm), c + Offset(0, arm), p);
          }
        }
      }
      for (var k = 0; k < n; k++) {
        final a = knots[k], ky = o + layout.starts[k];
        final f = math.min(
          1.0,
          math.max(0.0, 12 - (ky - center).abs()) / 12 * 2,
        );
        final r = 2.5 + 3.5 * f;
        final selHere = !multi && info.$1 == k && f > 0;
        if (r > 4.25) {
          void handle(Offset? h, double dy, EpHandle which) {
            if (h == null) return;
            final c = Offset(x(a.p.dx + h.dx), ky + dy);
            final color = selHere && info.$2 == which
                ? AmColors.y1
                : AmColors.w1;
            canvas
              ..drawLine(Offset(x(a.p.dx), ky), c, stroke..color = color)
              ..drawRect(
                Rect.fromCenter(center: c, width: 12, height: 12),
                fill..color = color,
              );
          }

          if (!(k == 0 && layout.open)) {
            handle(a.inH, -size.height / 4, EpHandle.handleIn);
          }
          if (!(k == n - 1 && layout.open)) {
            handle(a.outH, size.height / 4, EpHandle.handleOut);
          }
        }
        final color = multi || f == 0
            ? _base
            : selHere && info.$2 == EpHandle.main
            ? AmColors.y1
            : AmColors.w1;
        canvas.drawCircle(Offset(x(a.p.dx), ky), r, fill..color = color);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScrollerPainter old) => true;
}

// ---- The points over the preview (editmode_outline_points, SETI:1030-1374) ----

const _knotActive = Color(0xffbfc0c3), _knotUnselect = Color(0xff9d9fa5);

class AmPointsPainter extends CustomPainter {
  AmPointsPainter({
    required this.outline,
    required this.sel,
    required this.matrix,
    required this.k,
    this.hidden = false,
  });

  final List<EpContour> outline;
  final EpSel sel;

  /// Layer to scene ([amApply]); [k] is preview pixels per scene unit.
  final List matrix;
  final double k;

  /// editmode_hidden_selection, during a drag.
  final bool hidden;

  Offset _at(Offset p) => amApply(matrix, [p.dx, p.dy]) * k;

  Path _path(EpContour c) {
    final path = Path();
    final ks = c.knots;
    if (ks.isEmpty) return path;
    final first = _at(ks[0].p);
    path.moveTo(first.dx, first.dy);
    final n = c.closed ? ks.length : ks.length - 1;
    for (var i = 0; i < n; i++) {
      final a = ks[i], b = ks[(i + 1) % ks.length];
      final p1 = _at(a.p + (a.outH ?? Offset.zero));
      final p2 = _at(b.p + (b.inH ?? Offset.zero));
      final p3 = _at(b.p);
      path.cubicTo(p1.dx, p1.dy, p2.dx, p2.dy, p3.dx, p3.dy);
    }
    if (c.closed) path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final lasso = sel.lasso;
    if (lasso != null && lasso.length > 1) {
      final p = Path()..addPolygon(lasso, false);
      canvas
        ..drawPath(p, _stroke(AmColors.w1, 2))
        ..drawPath(p, _stroke(Colors.black, 1));
    }
    if (hidden || sel.contour >= outline.length) return;
    final fill = Paint();
    // EDIT_POINTS_UNSELECTED for every contour, with the other contours' knots.
    for (final (i, c) in outline.indexed) {
      final p = _path(c);
      canvas
        ..drawPath(p, _stroke(AmColors.w1, 1.5))
        ..drawPath(p, _stroke(Colors.black, 0.75));
      if (i == sel.contour) continue;
      for (final kn in c.knots) {
        canvas
          ..drawCircle(_at(kn.p), 1.5, fill..color = AmColors.w1)
          ..drawCircle(_at(kn.p), 1, fill..color = Colors.black);
      }
    }
    final c = outline[sel.contour];
    final path = _path(c);
    canvas
      ..drawPath(path, _stroke(AmColors.w1, 2))
      ..drawPath(path, _stroke(Colors.black, 1));
    final ks = c.knots;
    final n = ks.length;
    final group = sel.multi.isNotEmpty || sel.lasso != null;
    for (var i = 0; i < n; i++) {
      final kn = ks[i];
      final at = _at(kn.p);
      final single = !group && i == sel.point;
      if (single && sel.handle != EpHandle.curveOut) {
        for (final (h, which, skip) in [
          (kn.inH, EpHandle.handleIn, i == 0 && !c.closed),
          (kn.outH, EpHandle.handleOut, i == n - 1 && !c.closed),
        ]) {
          if (h == null || skip) continue;
          final hp = _at(kn.p + h);
          canvas
            ..drawLine(at, hp, _stroke(AmColors.w1, 2))
            ..drawLine(at, hp, _stroke(Colors.black, 1))
            ..drawRect(
              Rect.fromCenter(center: hp, width: 9, height: 9),
              fill..color = Colors.black,
            )
            ..drawRect(
              Rect.fromCenter(center: hp, width: 7.5, height: 7.5),
              fill..color = sel.handle == which ? AmColors.y1 : _knotActive,
            );
          final slot = which == EpHandle.handleIn ? 1 : 2;
          if (kn.keyed[slot]) {
            _diamond(canvas, hp, 3.5, sel.handle == which && !kn.here[slot]);
          }
        }
      }
      final picked = group
          ? sel.multi.contains(i)
          : single && sel.handle == EpHandle.main;
      final scale = group && !picked ? 0.75 : 1.0;
      canvas
        ..drawCircle(at, 5.25 * scale, fill..color = Colors.black)
        ..drawCircle(
          at,
          4.5 * scale,
          fill
            ..color = picked
                ? AmColors.y1
                : group
                ? _knotUnselect
                : _knotActive,
        );
      final keyed = kn.keyed[0] || (!single && (kn.keyed[1] || kn.keyed[2]));
      if (keyed) _diamond(canvas, at, 4 * scale, picked && !kn.here[0]);
    }
    if (sel.handle != EpHandle.curveOut || group) return;
    final pend = sel.pending;
    if (pend != null) {
      final at = _at(pend);
      if (n > 0) {
        final from = _at(ks[(sel.curvePos ?? 0) < 0.5 ? n - 1 : 0].p);
        canvas.drawLine(
          from,
          at,
          _stroke(Colors.black.withValues(alpha: 0.4), 1),
        );
      }
      for (final d in [
        const Offset(1, 0),
        const Offset(-1, 0),
        const Offset(0, 1),
        const Offset(0, -1),
      ]) {
        canvas
          ..drawLine(at + d * 4.5, at + d * 7.5, _stroke(Colors.black, 1))
          ..drawLine(at + d * 7.5, at + d * 11.25, _stroke(AmColors.w1, 1));
      }
    } else if (sel.point < n && n > 1) {
      final a = ks[sel.point], b = ks[(sel.point + 1) % n];
      final seg = Path()..moveTo(_at(a.p).dx, _at(a.p).dy);
      final p1 = _at(a.p + (a.outH ?? Offset.zero));
      final p2 = _at(b.p + (b.inH ?? Offset.zero));
      final p3 = _at(b.p);
      seg.cubicTo(p1.dx, p1.dy, p2.dx, p2.dy, p3.dx, p3.dy);
      canvas
        ..drawPath(seg, _stroke(AmColors.y1, 1))
        ..drawCircle(
          _at(epSegPoint(a, b, sel.curvePos ?? 0.5)),
          3,
          fill..color = AmColors.y1,
        );
    }
  }

  /// A keyframe mark: filled when highlighted with no keyframe on this frame, then outlined.
  void _diamond(Canvas canvas, Offset c, double r, bool fillIt) {
    final p = Path()
      ..moveTo(c.dx, c.dy - r * 1.5)
      ..lineTo(c.dx + r, c.dy)
      ..lineTo(c.dx, c.dy + r * 1.5)
      ..lineTo(c.dx - r, c.dy)
      ..close();
    if (fillIt) canvas.drawPath(p, Paint()..color = _knotActive);
    canvas.drawPath(p, _stroke(Colors.black, 0.5));
  }

  static Paint _stroke(Color c, double w) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = w;

  @override
  bool shouldRepaint(AmPointsPainter old) => true;
}
