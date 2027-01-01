// AM's timeline: TimelineLayoutManager, TimelineBackgroundView and KeyframeView of AM 5.0.273,
// drawn in Flutter. The playhead stays in the middle and the tracks scroll under it.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Float32List, Int8List;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent, kMinFlingVelocity, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback, HardwareKeyboard;

import 'am_menus.dart' show amTagColor;
import 'am_ui.dart';
import 'core/am_render.dart';

const _rowHeight = 28.0;
const _rulerHeight = 42.0;
const _headerWidth = 70.0;
const _basePps = 100.0; // timeline_base_dp_per_sec
const _addRoom = 74.0; // add_button_height: extra room below the last row
const _tickColor = Color(0x26ffffff);

/// `PG.Hf9`: the gradient AM gives a layer's bar, before the per-layer variation.
(Color, Color) _baseColors(Layer l) => switch (l.kind) {
  'shape' when l.live => (const Color(0xff52ccbc), const Color(0xff46a8d6)),
  'shape' => (const Color(0xff48c3f5), const Color(0xff156ae0)),
  'drawing' => (const Color(0xff6f92d5), const Color(0xffa772d4)),
  'group' => (const Color(0xfff16586), const Color(0xfff66a28)),
  'text' => (const Color(0xfffad961), const Color(0xfff89436)),
  'audio' => (const Color(0xff5236d1), const Color(0xffaf62d6)),
  'camera' => (const Color(0xffd13665), const Color(0xffaa214a)),
  _ => (const Color(0xffbdc3ce), const Color(0xffa2aec6)),
};

/// The bar gradient: AM varies it by layer id so neighbouring bars differ.
(Color, Color) barColors(Layer l) {
  final (s, e) = _baseColors(l);
  final a = Color.lerp(s, e, ((191 * l.id) % 7) / 7)!;
  final b = Color.lerp(s, e, ((773 * l.id) % 31) / 31)!;
  return (a, Color.lerp(a, b, 0.5)!);
}

/// `TimeKt.formatFrameNumber`: minutes, seconds and the frame within the second.
String formatTime(int ms, int fphs) {
  final fps = fphs / 100;
  final s = ms ~/ 1000;
  final frame = ((ms % 1000) * fps / 1000).floor();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(s ~/ 60)}:${two(s % 60)}:${two(frame)}';
}

/// AM's rounded keyframe diamond, 49.7 by 75 units (x3/Db.java).
final Path _diamond = () {
  final p = Path()
    ..moveTo(49.5739, 34.7699)
    ..lineTo(27.8609, 1.3649)
    ..cubicTo(26.6779, -0.4551, 24.0129, -0.4551, 22.8299, 1.3649)
    ..lineTo(1.1169, 34.7699)
    ..cubicTo(0.0389, 36.4279, 0.0389, 38.5629, 1.1169, 40.2209)
    ..lineTo(22.8299, 73.6259)
    ..cubicTo(24.0129, 75.4459, 26.6779, 75.4459, 27.8609, 73.6259)
    ..lineTo(49.5739, 40.2209)
    ..cubicTo(50.6509, 38.5629, 50.6509, 36.4279, 49.5739, 34.7699)
    ..close();
  return p.shift(const Offset(-24.85, -37.5));
}();

/// The timeline. [layers] are shown top layer first; with [selected] set only that layer is
/// What a timeline drag changes.
enum TimelineEdit { trimStart, trimEnd, move }

enum _Mode { trimStart, trimEnd, move, reorder }

/// One touch on a bar, a grip or a row, from the press until the finger lifts.
class _Drag {
  _Drag(this.layer, this.row, this.mode, this.down)
    : start = layer.startMs,
      end = layer.endMs;

  final Layer layer;
  final int row;
  _Mode mode;
  final Offset down;
  int start, end;

  /// The other picked layers a multi-select move carries.
  List<Layer> others = const [];
  bool active = false;

  /// A mouse needs no hold: it starts on the first move, as a desk's drag does.
  bool mouse = false;

  /// Dropped, waiting for the edit: drawn, but no longer following the pointer.
  bool landed = false;
  double scrolled = 0; // px the timeline auto-scrolled under the finger
  double dy = 0; // reorder offset
  double scrollY0 = 0; // the rows' scroll when the drag began
  int? snap; // the bookmark an edge sits on, for one tick per new snap
}

/// shown, as AM does while a layer is being edited.
class AmTimeline extends StatefulWidget {
  const AmTimeline({
    super.key,
    required this.layers,
    required this.ms,
    required this.durationMs,
    required this.fphs,
    this.thumbs = const {},
    this.media,
    this.bookmarks = const [],
    this.onToggleBookmark,
    this.onSeekBookmark,
    this.onBookmarkMenu,
    required this.selected,
    required this.onSeek,
    required this.onSelect,
    this.onEmptyTap,
    this.onRetime,
    this.onReorder,
    this.multi = const {},
    this.onMulti,
    this.onMoveMany,
    required this.onToggleHidden,
  });

  final List<Layer> layers;
  final int ms, durationMs, fphs;

  /// Header pictures by layer path joined with '/'.
  final Map<String, ui.Image> thumbs;

  /// The pictures and waveforms drawn in the bars; none without it.
  final TimelineMedia? media;

  /// The scene's bookmark times, ascending, on this timeline's clock.
  final List<int> bookmarks;

  /// AM's playheadTouchZone: a tap adds or removes the bookmark at the playhead, a long press
  /// opens its menu at the given global position.
  final VoidCallback? onToggleBookmark;

  /// A ruler tap's jump to a bookmark, which may lie after the end; defaults to [onSeek].
  final ValueChanged<int>? onSeekBookmark;
  final ValueChanged<Offset>? onBookmarkMenu;
  final Layer? selected;
  final ValueChanged<int> onSeek;
  final ValueChanged<Layer> onSelect;

  /// A tap in the rows that hits no bar (CatsLoveCut's desk deselect; AM's timeline ignores it).
  final VoidCallback? onEmptyTap;

  /// A finished trim or move (re/notes/timeline-edit-spec.md 1-2): the layer's new span.
  final void Function(Layer layer, TimelineEdit edit, int startMs, int endMs)?
  onRetime;

  /// A finished vertical drag (spec 3): [layer] goes to row [row], counted from the top.
  final void Function(Layer layer, int row)? onReorder;

  /// Multi-select (re/notes/multiselect-spec.md 1.1): the ids picked, and the new set after a
  /// header long press, a drag over headers or a header tap while it is on.
  final Set<int> multi;
  final ValueChanged<Set<int>>? onMulti;

  /// A finished hold-drag of a picked bar: every picked layer's new span.
  final void Function(List<(Layer, int, int)> spans)? onMoveMany;
  final ValueChanged<Layer> onToggleHidden;

  @override
  State<AmTimeline> createState() => _AmTimelineState();
}

class _AmTimelineState extends State<AmTimeline>
    with SingleTickerProviderStateMixin {
  double _zoom = 1;
  double _scrollY = 0;

  /// The layer list's scroll while one layer is open, and the visible track height.
  double _listScrollY = 0, _viewH = 0;

  // One gesture: pans lock to the first direction moved, two fingers zoom.
  Axis? _lock;
  double _startZoom = 1;
  Offset _lastFocal = Offset.zero, _startFocal = Offset.zero;

  /// AM's scrollX as a time: it moves smoothly, and the time shown is it rounded to a frame.
  double _scrubMs = 0;

  /// The tracks' time under the playhead: the scroll while it is what set the current time,
  /// else that time (playback, a seek from elsewhere).
  double get _viewMs =>
      _roundToFrame(_scrubMs) == widget.ms ? _scrubMs : widget.ms.toDouble();

  /// The glide after a horizontal swipe, as AM's RecyclerView flings.
  Ticker? _fling;
  ClampingScrollSimulation? _flingSim;

  /// The last time this timeline's own scroll asked for.
  int? _sent;

  void _seekTo(double ms) {
    _scrubMs = ms;
    widget.onSeek(_sent = _roundToFrame(ms));
  }

  double get _pps => _basePps * _zoom;

  _Drag? _drag;
  Timer? _hold, _autoScroll;
  DateTime _dragEnded = DateTime(0);

  // ViewConfiguration.getLongPressTimeout on Android 12+; AM waits a share of it (spec 1).
  static const _lpt = 400;

  @override
  void dispose() {
    _fling?.dispose();
    _hold?.cancel();
    _autoScroll?.cancel();
    super.dispose();
  }

  /// AM's touch zones: on the selected bar the 30 dp gutters trim and the body moves; on any
  /// other bar (gutters included) a hold moves it; elsewhere in a row a long press reorders.
  void _onDown(PointerDownEvent e, double width) {
    _fling?.stop();
    _cancelDrag();
    if (widget.onRetime == null) return;
    final p = e.localPosition;
    if (p.dy < _rulerHeight) return;
    final row = ((p.dy + _scrollY - _rulerHeight) / _rowHeight).floor();
    if (row < 0 || row >= _rows.length) return;
    final l = _rows[row];
    if (p.dx < _headerWidth - 8) {
      if (widget.selected == null && widget.onMulti != null) _headerDown(l, p);
      return;
    }
    final x0 = _x(l.startMs, width), x1 = _x(l.endMs, width);
    final selected = widget.selected != null;
    final (mode, share) = switch (p.dx) {
      final x when selected && x >= x0 - 30 && x < x0 => (_Mode.trimStart, 25),
      final x when selected && x > x1 && x <= x1 + 30 => (_Mode.trimEnd, 25),
      final x when selected && x >= x0 && x <= x1 => (_Mode.move, 90),
      // The grip column (timeline_grip, 35 dp) reorders even where a bar runs under it.
      final x when !selected && widget.onReorder != null && x >= width - 35 => (
        _Mode.reorder,
        100,
      ),
      final x when !selected && x >= x0 - 30 && x <= x1 + 30 => (
        _Mode.move,
        95,
      ),
      _ when !selected && widget.onReorder != null => (_Mode.reorder, 100),
      _ => (null, 0),
    };
    if (mode == null) return;
    final d = _Drag(l, row, mode, p)..mouse = e.kind == PointerDeviceKind.mouse;
    if (mode == _Mode.move && widget.multi.contains(l.id)) {
      d.others = [
        for (final o in _rows)
          if (o.id != l.id && widget.multi.contains(o.id)) o,
      ];
    }
    setState(() => _drag = d);
    _hold = Timer(Duration(milliseconds: _lpt * share ~/ 100), () {
      if (!mounted || _drag != d) return;
      setState(() => d.active = true);
    });
  }

  void _onMove(PointerMoveEvent e, double width) {
    if (_header case final h?) return _headerMove(h, e.localPosition);
    final d = _drag;
    if (d == null || d.landed) return;
    final moved = e.localPosition - d.down;
    if (!d.active) {
      if (moved.distance <= kTouchSlop) return;
      if (!d.mouse) {
        // Moving before the hold fires is a scroll, as when AM's RecyclerView intercepts.
        _cancelDrag();
        return;
      }
      final upDown = moved.dy.abs() > moved.dx.abs();
      // A mouse on a row's empty part reorders going up or down; sideways it scrolls.
      if (d.mode == _Mode.reorder && !upDown && d.down.dx < width - 35) {
        _cancelDrag();
        return;
      }
      _hold?.cancel();
      // A mouse dragging a bar up or down reorders it instead (one layer only).
      if (d.mode == _Mode.move &&
          d.others.isEmpty &&
          widget.onReorder != null &&
          upDown) {
        d.mode = _Mode.reorder;
      }
      d.scrollY0 = _scrollY;
      setState(() => d.active = true);
    }
    if (d.mode == _Mode.reorder) {
      // Within 38 dp of the top or bottom the rows scroll under the dragged one, as a move
      // scrolls sideways; the offset counts the scroll so the row stays under the pointer.
      void follow() => setState(() => d.dy = moved.dy + _scrollY - d.scrollY0);
      final y = e.localPosition.dy - _rulerHeight;
      final over = y > _viewH - 38
          ? y - (_viewH - 38)
          : (y < 38 ? y - 38 : 0.0);
      follow();
      _autoScroll?.cancel();
      if (over != 0) {
        _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) {
          final k = (over.abs() / (38 / 5)).clamp(1, 5);
          final max = math.max(
            0.0,
            _rows.length * _rowHeight - _viewH + _addRoom,
          );
          _scrollY = (_scrollY + 120 * k / 60 * over.sign).clamp(0, max);
          follow();
        });
      }
      return;
    }
    _retime(d, moved.dx + d.scrolled);
    // ewm.nfj: an unselected bar dragged within 38 dp of an edge scrolls the timeline.
    final x = e.localPosition.dx;
    final over = x > width - 38 ? x - (width - 38) : (x < 38 ? x - 38 : 0.0);
    _autoScroll?.cancel();
    if (widget.selected == null && d.mode == _Mode.move && over != 0) {
      _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) {
        final k = math.max(1, over.abs() / (38 / 5)).clamp(1, 5);
        final step = 120 * k / 60 * over.sign;
        d.scrolled += step;
        widget.onSeek(
          _roundToFrame(widget.ms + step * 1000 / _pps).clamp(0, 1 << 30),
        );
        _retime(d, moved.dx + d.scrolled);
      });
    }
  }

  /// The span under the finger, cut to frame starts as roundToFrameStartTime does.
  void _retime(_Drag d, double dx) {
    final f = math.max(1, widget.fphs);
    final frame = 100000 ~/ f;
    int cut(int ms) => (ms * f ~/ 100000) * 100000 ~/ f;
    final delta = (dx * 1000 / _pps).truncate();
    final l = d.layer;
    // shortcut: AM sets no floor at 0 (open question 1 in the spec); CatsLoveCut keeps layers at
    // 0 or later until AM is checked on the phone.
    setState(() {
      switch (d.mode) {
        case _Mode.trimStart:
          d.start = math.max(
            0,
            math.min(cut(l.startMs + delta), l.endMs - frame + 1),
          );
        case _Mode.trimEnd:
          d.end = math.max(cut(l.endMs + delta), l.startMs + frame - 1);
        case _Mode.move:
          d.start = math.max(0, cut(l.startMs + delta));
          d.end = d.start + l.endMs - l.startMs;
        case _Mode.reorder:
      }
      _snapToMarks(d, frame);
    });
  }

  /// CatsLoveCut's addition (AM does not snap here): an edge within 8 dp of a bookmark lands on it,
  /// so cuts follow bookmarked beats. A move snaps whichever edge is nearer.
  void _snapToMarks(_Drag d, int frame) {
    final reach = 8 * 1000 / _pps;
    int? near(int t) {
      int? best;
      for (final m in widget.bookmarks) {
        if ((m - t).abs() <= reach &&
            (best == null || (m - t).abs() < (best - t).abs())) {
          best = m;
        }
      }
      return best;
    }

    int? hit;
    switch (d.mode) {
      case _Mode.trimStart:
        if (near(d.start) case final m? when m < d.end - frame) {
          d.start = hit = m;
        }
      case _Mode.trimEnd:
        if (near(d.end) case final m? when m > d.start + frame) d.end = hit = m;
      case _Mode.move:
        final len = d.end - d.start;
        final (a, b) = (near(d.start), near(d.end));
        final useEnd =
            b != null && (a == null || (b - d.end).abs() < (a - d.start).abs());
        if (useEnd && b - len >= 0) {
          hit = b;
          d.start = b - len;
          d.end = b;
        } else if (a != null) {
          hit = a;
          d.start = a;
          d.end = a + len;
        }
      case _Mode.reorder:
    }
    if (hit != null && hit != d.snap) HapticFeedback.selectionClick();
    d.snap = hit;
  }

  void _onUp(PointerUpEvent e) {
    if (_header case final h?) return _headerUp(h, e.localPosition);
    final d = _drag;
    _cancelDrag();
    if (d == null || !d.active) return;
    _dragEnded = DateTime.now();
    final l = d.layer;
    if (d.mode == _Mode.reorder) {
      final to = (d.row + (d.dy / _rowHeight).round()).clamp(
        0,
        _rows.length - 1,
      );
      if (to != d.row) {
        _land(d..dy = (to - d.row) * _rowHeight);
        widget.onReorder?.call(l, to);
      }
      return;
    }
    if (d.start == l.startMs && d.end == l.endMs) return;
    _land(d);
    if (d.others.isNotEmpty) {
      final shift = d.start - l.startMs;
      widget.onMoveMany?.call([
        for (final o in [l, ...d.others])
          (o, o.startMs + shift, o.endMs + shift),
      ]);
      return;
    }
    widget.onRetime?.call(
      l,
      switch (d.mode) {
        _Mode.trimStart => TimelineEdit.trimStart,
        _Mode.trimEnd => TimelineEdit.trimEnd,
        _ => TimelineEdit.move,
      },
      d.start,
      d.end,
    );
  }

  // ---- Track headers in multi-select (ewm.h) ----

  ({Layer layer, Offset down, bool fired, bool adding})? _header;

  void _headerDown(Layer l, Offset p) {
    final h = (layer: l, down: p, fired: false, adding: false);
    _header = h;
    // 95% of the long-press timeout.
    _hold = Timer(const Duration(milliseconds: _lpt * 95 ~/ 100), () {
      if (_header != h) return;
      final set = {...widget.multi};
      final adding = set.add(l.id);
      if (!adding) set.remove(l.id);
      if (adding) HapticFeedback.heavyImpact();
      _header = (layer: l, down: p, fired: true, adding: adding);
      widget.onMulti!(set);
    });
  }

  void _headerMove(
    ({Layer layer, Offset down, bool fired, bool adding}) h,
    Offset p,
  ) {
    if (!h.fired) {
      if ((p - h.down).distance > kTouchSlop) _cancelDrag();
      return;
    }
    if (!h.adding) return;
    // Dragging on after a long-press add picks up every header passed (never drops one).
    final row = ((p.dy + _scrollY - _rulerHeight) / _rowHeight).floor();
    if (row < 0 || row >= _rows.length) return;
    final l = _rows[row];
    if (l.id == h.layer.id || widget.multi.contains(l.id)) return;
    HapticFeedback.selectionClick();
    widget.onMulti!({...widget.multi, l.id});
  }

  void _headerUp(
    ({Layer layer, Offset down, bool fired, bool adding}) h,
    Offset p,
  ) {
    _cancelDrag();
    if (h.fired) return;
    // A tap: with multi-select on it toggles the layer; otherwise the eye toggles hidden (its
    // own button) and the rest of the header opens the layer.
    final set = {...widget.multi};
    if (set.isNotEmpty) {
      if (!set.remove(h.layer.id)) set.add(h.layer.id);
      widget.onMulti!(set);
    } else if (p.dx >= 36) {
      widget.onSelect(h.layer);
    }
  }

  /// Keeps a dropped drag drawn where it ended until the edited layers arrive, so the bar does
  /// not flash back to where it was; a second at most, in case the edit fails.
  void _land(_Drag d) {
    d.landed = true;
    _drag = d;
    _hold = Timer(const Duration(seconds: 1), _cancelDrag);
  }

  void _cancelDrag() {
    _header = null;
    _hold?.cancel();
    _autoScroll?.cancel();
    if (_drag != null && mounted) setState(() => _drag = null);
  }

  /// The row [i] is drawn at while a reorder drags row `from` by `dy` (B9.sP): the dragged
  /// row follows the finger, the rows it passes shift by one.
  double _rowShift(int i) {
    final d = _drag;
    if (d == null || !d.active || d.mode != _Mode.reorder) return 0;
    if (i == d.row) return d.dy;
    final to = (d.row + (d.dy / _rowHeight).round()).clamp(0, _rows.length - 1);
    if (to < d.row && i >= to && i < d.row) return _rowHeight;
    if (to > d.row && i > d.row && i <= to) return -_rowHeight;
    return 0;
  }

  /// The span a drag in progress shows for its layer, and how far the keyframes move with
  /// it: a move carries them, a trim leaves them at their timeline place (Vb setTimeOffset).
  Map<int, (int, int, int)> get _spans {
    final d = _drag;
    if (d == null || !d.active || d.mode == _Mode.reorder) return const {};
    final shift = d.mode == _Mode.move ? d.start - d.layer.startMs : 0;
    return {
      d.layer.id: (d.start, d.end, shift),
      for (final o in d.others)
        o.id: (o.startMs + shift, o.endMs + shift, shift),
    };
  }

  List<Layer> get _rows =>
      widget.selected != null ? [widget.selected!] : widget.layers;

  int _roundToFrame(double ms) {
    final f = widget.fphs > 0 ? widget.fphs : 3000;
    final frame = (ms * f / 100000).round();
    return (frame * 100000 / f).floor();
  }

  @override
  void didUpdateWidget(AmTimeline old) {
    super.didUpdateWidget(old);
    if (_drag?.landed == true && !identical(widget.layers, old.layers)) {
      _hold?.cancel();
      _drag = null;
    }
    // A seek from elsewhere (play, a button) ends a glide.
    if (widget.ms != old.ms && widget.ms != _sent) _fling?.stop();
    if (old.selected?.id == widget.selected?.id) return;
    if (old.selected == null) _listScrollY = _scrollY;
    final back = widget.selected == null && old.selected != null;
    if (!back) {
      _scrollY = 0;
      return;
    }
    // Back to the list where it was; scroll only if the closed layer's row is wholly out of view.
    final i = widget.layers.indexWhere((l) => l.id == old.selected!.id);
    var y = _listScrollY;
    if (i >= 0 && ((i + 1) * _rowHeight <= y || i * _rowHeight >= y + _viewH)) {
      y = i * _rowHeight;
    }
    final max = math.max(
      0.0,
      widget.layers.length * _rowHeight - _viewH + _addRoom,
    );
    _scrollY = y.clamp(0, max);
  }

  void _onScaleStart(ScaleStartDetails d) {
    _lock = null;
    _startZoom = _zoom;
    _lastFocal = _startFocal = d.localFocalPoint;
    _scrubMs = _viewMs;
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_lock != Axis.horizontal || (_drag?.active ?? false)) return;
    final v = -d.velocity.pixelsPerSecond.dx;
    if (v.abs() < kMinFlingVelocity) return;
    _flingSim = ClampingScrollSimulation(
      position: _scrubMs * _pps / 1000,
      velocity: v,
    );
    (_fling ??= createTicker(_onFling))
      ..stop()
      ..start();
  }

  void _onFling(Duration elapsed) {
    final sim = _flingSim;
    if (sim == null) return;
    final t = elapsed.inMicroseconds / 1e6;
    final end = math.max(0, widget.durationMs - 1).toDouble();
    final ms = (sim.x(t) * 1000 / _pps).clamp(0.0, end);
    setState(() => _seekTo(ms));
    if (sim.isDone(t) || ms == 0 || ms == end) _fling?.stop();
  }

  /// A wheel step or trackpad move of [d] px: down and right are later in time and lower rows.
  void _wheel(Offset d, double height) {
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed) {
      final zoom = _zoom * (d.dy > 0 ? 1 / 1.12 : 1.12);
      if (d.dy != 0 && zoom * _basePps >= 1) setState(() => _zoom = zoom);
      return;
    }
    final side = keys.isShiftPressed ? d.dy + d.dx : d.dx;
    if (side.abs() > d.dy.abs() || keys.isShiftPressed) {
      final end = math.max(0, widget.durationMs - 1).toDouble();
      setState(() => _seekTo((_viewMs + side * 1000 / _pps).clamp(0, end)));
      return;
    }
    final max = math.max(
      0.0,
      _rows.length * _rowHeight - (height - _rulerHeight) + _addRoom,
    );
    setState(() => _scrollY = (_scrollY + d.dy).clamp(0, max));
  }

  void _onScaleUpdate(ScaleUpdateDetails d, double height) {
    // A trim, move or reorder owns this touch.
    if (_drag?.active ?? false) return;
    final delta = d.localFocalPoint - _lastFocal;
    _lastFocal = d.localFocalPoint;
    if (d.pointerCount > 1) {
      final zoom = _startZoom * d.scale;
      if (zoom * _basePps >= 1) setState(() => _zoom = zoom);
      return;
    }
    // Locked by the way the finger went since the gesture began (past the recognizer's own
    // slop): per event a slow drag moves under a pixel, which never locked.
    final moved = d.localFocalPoint - _startFocal;
    _lock ??= moved.distance < 1
        ? null
        : moved.dx.abs() >= moved.dy.abs()
        ? Axis.horizontal
        : Axis.vertical;
    if (_lock == Axis.horizontal) {
      final end = math.max(0, widget.durationMs - 1).toDouble();
      setState(
        () => _seekTo((_scrubMs - delta.dx * 1000 / _pps).clamp(0, end)),
      );
    } else if (_lock == Axis.vertical) {
      final max = math.max(
        0.0,
        _rows.length * _rowHeight - (height - _rulerHeight) + _addRoom,
      );
      if (_rows.length * _rowHeight > height - _rulerHeight) {
        setState(() => _scrollY = (_scrollY - delta.dy).clamp(0, max));
      }
    }
  }

  void _onTapUp(TapUpDetails d, double width) {
    // The lift that ends a drag is not a tap.
    if (DateTime.now().difference(_dragEnded).inMilliseconds < 100) return;
    final p = d.localPosition;
    if (p.dy < _rulerHeight) return _onRulerTap(p.dx, width);
    final row = ((p.dy + _scrollY - _rulerHeight) / _rowHeight).floor();
    if (row < 0 || row >= _rows.length) return widget.onEmptyTap?.call();
    final l = _rows[row];
    final x0 = _x(l.startMs, width), x1 = _x(l.endMs, width);
    if (p.dx >= x0 && p.dx <= x1 && p.dx > _headerWidth - 8) {
      widget.onSelect(l);
    } else if (p.dx > _headerWidth - 8) {
      widget.onEmptyTap?.call();
    }
  }

  /// EditActivity.m8a: a tap on the ruler goes to the bookmark under it (within 21 dp), else to
  /// the next bookmark on the right half or the previous one on the left half.
  void _onRulerTap(double dx, double width) {
    final marks = widget.bookmarks;
    final seek = widget.onSeekBookmark ?? widget.onSeek;
    if (marks.isEmpty) return;
    final at = widget.ms + (dx - width / 2) * 1000 / _pps;
    final near = marks.reduce(
      (a, b) => (a - at).abs() <= (b - at).abs() ? a : b,
    );
    if ((near - at).abs() * _pps / 1000 < 21) return seek(near);
    final ms = widget.ms;
    final pick = dx > width / 2
        ? marks
              .where((m) => m > ms)
              .fold<int?>(null, (a, m) => a == null || m < a ? m : a)
        : marks
              .where((m) => m < ms)
              .fold<int?>(null, (a, m) => a == null || m > a ? m : a);
    if (pick != null) seek(pick);
  }

  /// `TimeKt.roundToFrame`: the middle of the frame [ms] falls in.
  int _frameMid(int ms) {
    final f = ms * widget.fphs ~/ 100000;
    return (f * 100000 + 50000) ~/ math.max(1, widget.fphs);
  }

  double _x(int ms, double width) => (ms - _viewMs) * _pps / 1000 + width / 2;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      _viewH = h - _rulerHeight;
      final rows = _rows;
      final selected = widget.selected != null;
      final here = _frameMid(widget.ms);
      final onMark = widget.bookmarks.any((m) => _frameMid(m) == here);
      return ClipRect(
        child: Listener(
          onPointerDown: (e) => _onDown(e, w),
          onPointerMove: (e) => _onMove(e, w),
          onPointerUp: _onUp,
          onPointerCancel: (_) => _cancelDrag(),
          // A desk's wheel and trackpad: AbsentMotion's Timeline.kt, Cmd/Ctrl zooms ×1.12 a step,
          // Shift or a sideways move scrubs, else the rows scroll.
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) _wheel(e.scrollDelta, h);
          },
          onPointerPanZoomStart: (_) => _startZoom = _zoom,
          onPointerPanZoomUpdate: (e) {
            if (e.scale != 1) {
              final zoom = _startZoom * e.scale;
              if (zoom * _basePps >= 1) setState(() => _zoom = zoom);
            } else {
              _wheel(-e.localPanDelta, h);
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // The trackpad is handled above, as scrolling, not as a touch drag.
            supportedDevices: const {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.stylus,
              PointerDeviceKind.invertedStylus,
            },
            onScaleStart: _onScaleStart,
            onScaleUpdate: (d) => _onScaleUpdate(d, h),
            onScaleEnd: _onScaleEnd,
            onTapUp: (d) => _onTapUp(d, w),
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _BarsPainter(
                      media: widget.media,
                      rows: rows,
                      spans: _spans,
                      shifts: [
                        for (var i = 0; i < rows.length; i++) _rowShift(i),
                      ],
                      band:
                          _drag?.active == true && _drag!.mode == _Mode.reorder
                          ? _rowTop(_drag!.row) + _drag!.dy
                          : null,
                      ms: _viewMs,
                      current: widget.ms,
                      fphs: widget.fphs,
                      pps: _pps,
                      scrollY: _scrollY,
                      selected: selected,
                      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                    ),
                  ),
                ),
                for (var i = 0; i < rows.length; i++)
                  if (_rowTop(i) + _rowShift(i) > _rulerHeight - _rowHeight &&
                      _rowTop(i) + _rowShift(i) < h) ...[
                    Positioned(
                      left: -8,
                      top: _rowTop(i) + _rowShift(i),
                      width: _headerWidth,
                      height: _rowHeight,
                      child: _Header(
                        multi: widget.multi.isNotEmpty,
                        picked: widget.multi.contains(rows[i].id),
                        layer: rows[i],
                        picture: widget.thumbs[rows[i].path.join('/')],
                        onToggleHidden: () => widget.onToggleHidden(rows[i]),
                      ),
                    ),
                    if (!selected)
                      Positioned(
                        right: 5,
                        top: _rowTop(i) + _rowShift(i),
                        height: _rowHeight,
                        child: const ExcludeSemantics(
                          child: Center(child: AmIcon('ac_trackgrip')),
                        ),
                      ),
                    if (selected) ..._trimGrips(rows[i], w, _rowTop(i)),
                  ],
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _RulerPainter(
                        ms: _viewMs,
                        durationMs: widget.durationMs,
                        fphs: widget.fphs,
                        pps: _pps,
                        bookmarks: widget.bookmarks,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  // ctsBgWidth 70; from ctsTextTopMargin - 1 to the digits' bottom + 5.
                  left: w / 2 - 35,
                  top: 18,
                  width: 70,
                  height: 16,
                  child: IgnorePointer(
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // Stretched to the bounds AM gives it; flutter_svg ignores BoxFit.fill.
                        SizedBox.expand(
                          child: FittedBox(
                            fit: BoxFit.fill,
                            child: AmIcon(
                              onMark
                                  ? 'ic_current_time_bg_select'
                                  : 'ic_current_time_bg',
                              width: 69,
                              height: 18,
                            ),
                          ),
                        ),
                        Text(
                          formatTime(widget.ms, widget.fphs),
                          // AM's currentTimePaint sets no typeface: the system default.
                          style: const TextStyle(
                            fontFamily: 'Roboto',
                            fontSize: 14,
                            height: 1,
                            color: AmColors.w1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // playheadTouchZone: 100 x 38 dp, 5 dp from the top.
                if (widget.onToggleBookmark != null)
                  Positioned(
                    left: w / 2 - 50,
                    top: 5,
                    width: 100,
                    height: 38,
                    child: Semantics(
                      button: true,
                      label: onMark ? 'Remove bookmark' : 'Add bookmark',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onToggleBookmark,
                        onLongPressStart: widget.onBookmarkMenu == null
                            ? null
                            : (d) => widget.onBookmarkMenu!(d.globalPosition),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );

  double _rowTop(int row) => row * _rowHeight - _scrollY + _rulerHeight;

  // The trim grips AM shows at the ends of the edited layer's bar, at alpha 0.2.
  /// The grips on the selected bar (Vb.xO): alpha 0.2, 0.3 while pressed, 0.5 while trimming,
  /// hidden while the bar moves.
  List<Widget> _trimGrips(Layer l, double w, double top) {
    final d = _drag;
    final (s, e, _) = _spans[l.id] ?? (l.startMs, l.endMs, 0);
    double alpha(_Mode grip) => d == null
        ? 0.2
        : d.mode == _Mode.move
        ? (d.active ? 0 : 0.15)
        : d.mode != grip
        ? 0.2
        : d.active
        ? 0.5
        : 0.3;
    Widget grip(String icon, double left, _Mode mode) => Positioned(
      left: left,
      top: top + 2.5,
      width: 30,
      height: 23,
      child: IgnorePointer(
        child: Opacity(
          opacity: alpha(mode),
          child: AmIcon(icon, width: 30, height: 23),
        ),
      ),
    );
    return [
      grip('ac_trimgrip_left', _x(s, w) - 30, _Mode.trimStart),
      grip('ac_trimgrip_right', _x(e, w), _Mode.trimEnd),
    ];
  }
}

/// The track header: a pill with the visibility eye and the layer's picture, or an icon for
/// layers without pixels.
class _Header extends StatelessWidget {
  const _Header({
    required this.layer,
    required this.picture,
    required this.onToggleHidden,
    this.multi = false,
    this.picked = false,
  });

  final Layer layer;
  final ui.Image? picture;
  final VoidCallback onToggleHidden;

  /// Multi-select is on: the eye hides (ewm.h); [picked] headers turn Y1 with the checkmark.
  final bool multi, picked;

  @override
  Widget build(BuildContext context) {
    // uwn: these keep their own dp size (CENTER_INSIDE never scales up).
    final (thumb, tw, th) = switch (layer.kind) {
      'audio' => ('ac_ic_track_music', 9.0, 10.0),
      'null' => ('ic_null_sm', 16.0, 16.0),
      'camera' => ('ic_camera_outline_sm', 19.0, 18.0),
      _ => (null, 0.0, 0.0),
    };
    return Stack(
      children: [
        Positioned.fill(
          top: 1,
          bottom: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: picked ? AmColors.y1 : const Color(0xff2c313f),
              border: Border.all(color: const Color(0x1affffff), width: 0.5),
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(13),
              ),
            ),
          ),
        ),
        // trackThumb: 32 dp wide, margins 0.5 dp, padding L4 T2 R8 B2.
        if (thumb != null || picture != null)
          Positioned(
            right: 8,
            top: 2.5,
            bottom: 2.5,
            width: 20,
            child: Opacity(
              opacity: layer.hidden ? 0.6 : 1,
              child: thumb != null
                  ? Center(
                      child: AmIcon(thumb, width: tw, height: th),
                    )
                  : RawImage(image: picture, fit: BoxFit.contain),
            ),
          ),
        // trackTag: 10 dp of the tag's start color at the header's start, hidden when picked.
        if (!picked)
          if (amTagColor(layer.tag) case final c?)
            Positioned(
              left: 0,
              top: 1.8,
              bottom: 2,
              width: 10,
              child: ColoredBox(color: c),
            ),
        // layerSelectionCheckmark: 30 dp wide, 10 dp in, 6 dp padding.
        if (picked)
          const Positioned(
            left: 10,
            top: 0,
            bottom: 0,
            width: 30,
            child: Padding(
              padding: EdgeInsets.all(6),
              child: AmIcon('ic_selected_layer_checkmark'),
            ),
          ),
        if (!multi)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 44,
            child: Tooltip(
              message: layer.hidden ? 'Show' : 'Hide',
              child: InkResponse(
                onTap: onToggleHidden,
                radius: 18,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(15, 5, 9, 5),
                  child: Opacity(
                    opacity: layer.hidden ? 0.5 : 0.9,
                    child: AmIcon(
                      layer.hidden ? 'ic_visibility_off' : 'ic_visibility',
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    this.media,
    required this.rows,
    this.spans = const {},
    this.shifts = const [],
    this.band,
    required this.ms,
    required this.current,
    required this.fphs,
    required this.pps,
    required this.scrollY,
    required this.selected,
    required this.devicePixelRatio,
  }) : super(repaint: media);

  final TimelineMedia? media;

  final List<Layer> rows;

  /// Drag previews: layer id to (start, end, keyframe shift); row offsets while reordering;
  /// the top of the dragged row's band (#484B5B, amDragLayerBg).
  final Map<int, (int, int, int)> spans;
  final List<double> shifts;
  final double? band;
  final double ms;

  /// The current time, a frame's: the keyframe on it is highlighted.
  final int current;
  final int fphs;
  final double pps, scrollY, devicePixelRatio;
  final bool selected;

  @override
  void paint(Canvas canvas, Size size) {
    if (band case final y?) {
      canvas.drawRect(
        Rect.fromLTWH(0, y, size.width, _rowHeight),
        Paint()..color = const Color(0xff484b5b),
      );
    }
    for (var i = 0; i < rows.length; i++) {
      final top =
          i * _rowHeight -
          scrollY +
          _rulerHeight +
          (i < shifts.length ? shifts[i] : 0);
      if (top + _rowHeight < _rulerHeight || top > size.height) continue;
      final l = rows[i];
      double x(int t) => (t - ms) * pps / 1000 + size.width / 2;
      final (s, e, shift) = spans[l.id] ?? (l.startMs, l.endMs, 0);
      final card = Rect.fromLTRB(x(s), top + 2.5, x(e), top + _rowHeight - 2.5);
      final keyCard = Rect.fromLTRB(
        x(l.startMs + shift),
        card.top,
        x(l.endMs + shift),
        card.bottom,
      );
      if (card.right < 0 || card.left > size.width || card.width <= 0) {
        continue;
      }
      final rr = RRect.fromRectAndRadius(card, const Radius.circular(3));
      canvas.drawShadow(Path()..addRRect(rr), Colors.black, 1, false);
      canvas.save();
      canvas.clipRRect(rr);
      final (c0, c1) = barColors(l);
      canvas.drawRect(
        card,
        Paint()..shader = LinearGradient(colors: [c0, c1]).createShader(card),
      );
      _stripes(canvas, l, card);
      // TimelineBackgroundView: the tag's start color in a triangle, legs half the bar high.
      if (amTagColor(l.tag) case final c?) {
        final leg = card.height / 2;
        canvas.drawPath(
          Path()
            ..moveTo(card.left, card.top + leg)
            ..lineTo(card.left, card.top)
            ..lineTo(card.left + leg, card.top)
            ..close(),
          Paint()..color = c,
        );
      }
      if (media case final m?) {
        // shortcut: in and out stay the layer's while a trim is dragged; AM moves a video's in
        // point with a start trim at once.
        final span = e - s;
        if (l.kind == 'audio' && l.src != null) {
          _waveform(
            canvas,
            m,
            l.src!,
            l.inMs,
            math.min(l.outMs, l.inMs + span),
            card,
            size.width,
          );
        } else if (l.kind != 'audio' &&
            l.fill['type'] == 'media' &&
            l.fill['media'] is String) {
          final video = l.fill['media_video'] == true;
          _tiles(
            canvas,
            m,
            l.fill['media'] as String,
            video,
            video ? l.inMs : 0,
            video ? math.min(l.outMs, l.inMs + span) : span,
            card,
            size.width,
          );
        }
      }
      _label(canvas, l, card);
      _keyframes(canvas, l, keyCard);
      canvas.restore();
    }
  }

  /// ThumbnailView: tiles the card's height high in the picture's shape, on a grid from media
  /// time 0; each shows the picture of the media time at its left edge, or the first one until
  /// that is loaded. Images get a white wash.
  void _tiles(
    Canvas canvas,
    TimelineMedia m,
    String uri,
    bool video,
    int inMs,
    int outMs,
    Rect card,
    double width,
  ) {
    final first = m.tile(uri, 0, video: video);
    if (first == null) return;
    final h = card.height;
    final tw = first.width * h / first.height;
    if (tw * devicePixelRatio < 5) return;
    final inPx = inMs * pps / 1000, outPx = outMs * pps / 1000;
    final paint = Paint()..filterQuality = FilterQuality.low;
    for (var px = inPx - inPx % tw; px <= outPx; px += tw) {
      final x = card.left + px - inPx;
      if (x > math.min(card.right, width)) break;
      if (x + tw < math.max(card.left, 0)) continue;
      final img = video
          ? m.tile(uri, (px * 1000 / pps).floor(), video: true) ?? first
          : first;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        Rect.fromLTWH(x, card.top, tw, h),
        paint,
      );
    }
    if (!video) canvas.drawRect(card, Paint()..color = const Color(0x55ffffff));
  }

  /// AudioThumbnailView: the media span [inMs, outMs] stretched over the card; per column the
  /// top of its values, centred, a full-scale one half the card high; and the dark purple fade
  /// behind the label.
  void _waveform(
    Canvas canvas,
    TimelineMedia m,
    String uri,
    int inMs,
    int outMs,
    Rect card,
    double width,
  ) {
    final h = card.height;
    final wave = m.wave(uri);
    if (wave != null && outMs > inMs) {
      final perPx = (outMs - inMs) * 0.96 / card.width; // values per logical px
      // Two triangles a bar in one vertex list: a path of thousands of rects is tessellated
      // again each frame and backs the raster up while playing.
      final bars = <double>[];
      void bar(double x, double w, int v) {
        final hh = v == 0 ? 0.5 / devicePixelRatio : v.abs() * (h / 256) / 2;
        final (t, b, r) = (card.center.dy - hh, card.center.dy + hh, x + w);
        bars.addAll([x, t, r, t, r, b, x, t, r, b, x, b]);
      }

      final x0 = math.max(card.left, 0.0), x1 = math.min(card.right, width);
      final v0 = inMs * 0.96;
      if (1 / perPx > 1) {
        // Wider than 1 dp a value: a 2 px bar each.
        for (
          var i = math.max(0, ((x0 - card.left) * perPx + v0).floor());
          i < wave.length;
          i++
        ) {
          final x = card.left + (i - v0) / perPx;
          if (x > x1) break;
          bar(x, 2 / devicePixelRatio, wave[i]);
        }
      } else {
        final step = 1 / devicePixelRatio;
        for (var x = x0; x < x1; x += step) {
          final a = ((x - card.left) * perPx + v0).floor();
          final b = math.min(
            ((x + step - card.left) * perPx + v0).floor(),
            wave.length,
          );
          if (a >= b) continue;
          var top = wave[a];
          for (var i = a + 1; i < b; i++) {
            if (wave[i] > top) top = wave[i];
          }
          bar(x, math.max(step, 1 / perPx), top);
        }
      }
      canvas.drawVertices(
        ui.Vertices.raw(ui.VertexMode.triangles, Float32List.fromList(bars)),
        BlendMode.srcOver,
        Paint()..color = const Color(0xffeaeaea),
      );
    }
    final fade = Rect.fromLTWH(card.left, card.top, 15 * h, h);
    canvas.drawRect(
      fade,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0x8820124b), Color(0x00000000)],
        ).createShader(fade),
    );
  }

  // White frame stripes at alpha 16, half a frame wide, doubled until 10 device pixels wide.
  void _stripes(Canvas canvas, Layer l, Rect card) {
    final span = l.endMs - l.startMs;
    if (span <= 0 || fphs <= 0) return;
    var period = 100000 / fphs;
    var stripe = period / 2 / span * card.width;
    while (stripe > 0 && stripe < 10 / devicePixelRatio) {
      period *= 2;
      stripe *= 2;
    }
    final paint = Paint()..color = const Color(0x10ffffff);
    for (var t = 0.0; t < span; t += period) {
      final x = card.left + t / span * card.width;
      if (x > card.right) break;
      canvas.drawRect(Rect.fromLTWH(x, card.top, stripe, card.height), paint);
    }
  }

  void _label(Canvas canvas, Layer l, Rect card) {
    // An unnamed layer's bar has no label.
    final text = l.label;
    if (text.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          // A painter has no DefaultTextStyle; Roboto is Android's default face.
          fontFamily: 'Roboto',
          fontSize: 11,
          color: l.kind == 'audio' ? AmColors.w1 : const Color(0xff000000),
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(0, card.width - 28));
    tp.paint(
      canvas,
      Offset(card.left + 14, card.center.dy - tp.height / 2 - 0.25),
    );
  }

  void _keyframes(Canvas canvas, Layer l, Rect card) {
    final times = <double>{
      for (final p in l.props.values)
        if (p.keyed) ...p.keys.map((k) => k.t),
    };
    if (times.isEmpty) return;
    final span = math.max(1, l.endMs - l.startMs);
    final now = (current - l.startMs) / span;
    final frame = fphs > 0 ? 100000 / fphs / span : 0;
    for (final t in times) {
      final here = selected && (t - now).abs() <= frame / 2;
      final k = selected ? (here ? 0.85 : 0.65) : 0.4;
      final scale = card.height * k / 75;
      canvas.save();
      canvas.translate(card.left + card.width * t, card.center.dy);
      canvas.scale(scale);
      if (here) {
        canvas.drawPath(
          _diamond,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4 * devicePixelRatio
            ..color = AmColors.accent,
        );
      }
      canvas.drawPath(
        _diamond,
        Paint()..color = selected ? AmColors.w1 : const Color(0xa0ffffff),
      );
      canvas.drawPath(
        _diamond,
        Paint()
          ..style = PaintingStyle.stroke
          // KeyframeView sets the width before scaling the path down, so it shrinks with it.
          ..strokeWidth = (selected ? 1 : 0.5) * devicePixelRatio
          ..color = selected ? const Color(0xff000000) : AmColors.w1,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.rows != rows ||
      old.ms != ms ||
      old.current != current ||
      old.pps != pps ||
      old.scrollY != scrollY ||
      old.selected != selected ||
      // Drags build new maps and lists each frame they change.
      old.spans.toString() != spans.toString() ||
      old.shifts.toString() != shifts.toString() ||
      old.band != band;
}

/// The 42 dp ruler band over the tracks, its frame ticks, and the playhead line.
class _RulerPainter extends CustomPainter {
  _RulerPainter({
    required this.ms,
    required this.durationMs,
    required this.fphs,
    required this.pps,
    required this.bookmarks,
  });

  /// The scroll as a time: ticks and bookmarks move with it.
  final double ms;
  final int durationMs, fphs;
  final double pps;
  final List<int> bookmarks;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, _rulerHeight),
      Paint()..color = AmColors.a10,
    );
    if (fphs > 0) {
      // Tick every power-of-two frames that keeps ticks at least 4 dp apart.
      final minFrames = (4 * 1000 / pps * fphs / 100000).floor();
      var step = 1;
      while (step < minFrames) {
        step *= 2;
      }
      final firstMs = math.max(0.0, ms - w / 2 * 1000 / pps);
      final lastMs = math.min(durationMs + 1.0, ms + w / 2 * 1000 / pps);
      var f = (firstMs * fphs / 100000).floor() ~/ step * step;
      final paint = Paint()..color = _tickColor;
      // TLM.dO: ticks sit at frame mid-times, placed from the time rounded to a frame plus
      // the scroll's offset from it (diff), which is the scroll itself.
      for (; f * 100000 / fphs <= lastMs; f += step) {
        final t = ((f * 100000 + 50000) / fphs).floor();
        final x = (t - ms) * pps / 1000 + w / 2;
        final h = f * 100 % fphs == 0
            ? 18.0
            : f * 100 % (fphs ~/ 2) == 0
            ? 12.0
            : 5.0;
        canvas.drawRect(Rect.fromLTRB(x - 0.5, 0, x + 0.5, h), paint);
      }
    }
    // TLM.dO's bookmarks: a 1 dp line down the ruler at alpha 150 and a flag at its top, wider
    // on the playhead's frame. Appearance 0 is amTimeBookmark1, the only one AM creates.
    if (fphs > 0) {
      int mid(int t) => ((t * fphs ~/ 100000) * 100000 + 50000) ~/ fphs;
      final rounded = mid(ms.round());
      for (final b in bookmarks) {
        // Like the ticks, AM draws no bookmark after the end, though a ruler tap reaches it.
        if (b > durationMs) continue;
        final x = (mid(b) - ms) * pps / 1000 + w / 2;
        if (x < -4 || x > w + 4) continue;
        canvas.drawRect(
          Rect.fromLTRB(x - 0.5, 0, x + 0.5, _rulerHeight),
          Paint()..color = const Color(0x96f16586),
        );
        final flag = mid(b) == rounded ? 4.0 : 2.0;
        canvas.drawPath(
          Path()
            ..moveTo(x, 0)
            ..lineTo(x, 5)
            ..lineTo(x - flag, 5)
            ..lineTo(x, 1)
            ..close(),
          Paint()..color = const Color(0xfff16586),
        );
      }
    }
    final line = Paint()..color = AmColors.w1;
    canvas.drawRect(Rect.fromLTRB(w / 2 - 0.75, 0, w / 2 + 0.75, 19), line);
    canvas.drawRect(
      Rect.fromLTRB(w / 2 - 0.75, 35, w / 2 + 0.75, size.height),
      line,
    );
  }

  @override
  bool shouldRepaint(_RulerPainter old) =>
      old.ms != ms ||
      old.pps != pps ||
      old.durationMs != durationMs ||
      old.bookmarks != bookmarks;
}

/// The pictures and waveforms the timeline's bars draw, loaded one at a time as AM's single
/// thumbnail thread does, and held while the editor is open. Video pictures wait while the
/// preview plays and start again a second after it stops (`RBR.QR`).
class TimelineMedia extends ChangeNotifier {
  TimelineMedia({required this.thumb, required this.peaks});

  /// The picture of media `uri` at media time `ms` (a video) or the whole image.
  final Future<Frame?> Function(String uri, int ms, bool video) thumb;

  /// The waveform of `uri`'s sound and whether it is all decoded.
  final Future<(Int8List, bool)> Function(String uri) peaks;

  final _tiles = <String, ui.Image?>{};
  final _waves = <String, Int8List?>{};
  final _queue = <(String, String, int, bool)>[];
  bool _busy = false, _paused = false, _disposed = false;
  Timer? _resume;

  /// While true no video picture is loaded.
  set playing(bool on) {
    _resume?.cancel();
    if (on) {
      _paused = true;
    } else if (_paused) {
      _resume = Timer(const Duration(seconds: 1), () {
        _paused = false;
        _pump();
      });
    }
  }

  /// The picture for media time [ms] (`E3Y.D`: the middle of its second), null until loaded.
  ui.Image? tile(String uri, int ms, {required bool video}) {
    final key = video ? '$uri@${ms ~/ 1000}' : uri;
    if (_tiles.containsKey(key)) return _tiles[key];
    _tiles[key] = null;
    _queue.add((key, uri, ms, video));
    // Not from inside a paint.
    scheduleMicrotask(_pump);
    return null;
  }

  /// The waveform so far, 960 values a second; null until the first part is decoded.
  Int8List? wave(String uri) {
    if (_waves.containsKey(uri)) return _waves[uri];
    _waves[uri] = null;
    _loadWave(uri);
    return null;
  }

  Future<void> _loadWave(String uri) async {
    while (!_disposed) {
      final (Int8List, bool) got;
      try {
        got = await peaks(uri);
      } catch (_) {
        return;
      }
      if (_disposed) return;
      _waves[uri] = got.$1;
      notifyListeners();
      if (got.$2) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    try {
      while (!_disposed && _queue.isNotEmpty) {
        // Images load while playing; videos wait.
        final i = _paused ? _queue.indexWhere((q) => !q.$4) : _queue.length - 1;
        if (i < 0) break;
        // The newest first: what the timeline shows now.
        final (key, uri, ms, video) = _queue.removeAt(i);
        ui.Image? img;
        try {
          img = await (await thumb(uri, ms, video))?.toImage();
        } catch (_) {
          // The bar keeps its gradient.
        }
        if (_disposed) {
          img?.dispose();
          break;
        }
        _tiles[key] = img;
        if (img != null) notifyListeners();
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _resume?.cancel();
    for (final t in _tiles.values) {
      t?.dispose();
    }
    super.dispose();
  }
}
