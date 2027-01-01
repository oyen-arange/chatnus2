import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'am_ui.dart';
import 'core/am_render.dart' show Frame;
import 'media_import.dart' show mediaMime, probeMedia;

const _s10 = Color(0xff262a3c);
const _p1 = Color(0xffc4c5cb);
const _a12 = Color(0xff0c0d13);
const _copyPasteBg = Color(0xff7c8081);
const _amDisableButton = Color(0x4cffffff);
const _sliderLabel = Color(0x80ebf6ff);
const _amDarkSubpanelBg = Color(0x4c1f233b);

/// [c], a 0-1 RGBA list as the core keeps colors, as an ARGB int.
int amArgb(List<double> c) {
  int b(double v) => (v.clamp(0.0, 1.0) * 255).round();
  return b(c[3]) << 24 | b(c[0]) << 16 | b(c[1]) << 8 | b(c[2]);
}

List<double> amRgba(int c) => [
  (c >> 16 & 255) / 255,
  (c >> 8 & 255) / 255,
  (c & 255) / 255,
  (c >> 24 & 255) / 255,
];

/// ColorKt.toHexAlphaColorRef: `#RRGGBB (A%)`, the percent on a line of its own if [lines].
String amColorText(int c, {bool lines = false}) =>
    '#${(c & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}'
    '${lines ? '\n' : ' '}(${((c >> 24 & 255) / 255 * 100).round()}%)';

/// ColorPickerWidget.KX: a pasted color code, `#RRGGBB (A%)` or plain hex; null when AM
/// would refuse it (it gets 0 then).
int? amParseColor(String s) {
  final t = s
      .trim()
      .replaceAll(RegExp('[#()%]'), '')
      .replaceAll('0x', '')
      .trim();
  final sp = t.indexOf(' ');
  final hex = int.tryParse(sp < 0 ? t : t.substring(0, sp), radix: 16);
  final pct = sp < 0 ? 100 : int.tryParse(t.substring(sp + 1)) ?? 100;
  // Kotlin's Int: eight hex digits from 80000000 up do not parse.
  if (hex == null || hex < 0 || hex > 0x7fffffff || pct < 0 || pct > 100) {
    return null;
  }
  final c = (hex & 0xffffff) | (pct * 255 ~/ 100) << 24;
  return c == 0 ? null : c;
}

/// Black on light or see-through colors, white on dark ones (ColorPickerWidget.U).
Color _ink(int c) {
  final [r, g, b, a] = amRgba(c);
  return r * 0.2126 + g * 0.7152 + b * 0.0722 > 0.5 || a < 0.5
      ? Colors.black
      : Colors.white;
}

HSVColor _hsvOf(int c, HSVColor? keep) {
  final h = HSVColor.fromColor(Color(c));
  // A grey has no hue of its own: keep the one the picker had.
  return keep != null && (h.saturation == 0 || h.value == 0)
      ? h.withHue(keep.hue)
      : h;
}

/// AM's saved swatches (pref `colorSelector`, gLa/Odc), kept as AM writes them: `#aarrggbb`
/// joined by commas, in a file of their own.
class AmPalette extends ChangeNotifier {
  AmPalette._() {
    _load();
  }

  static final instance = AmPalette._();

  static const _defaults = [
    0xffff4444, 0xfff4b446, 0xfffae965, 0xff1ed91e, 0xff17e1e1, //
    0xff3d4cf5, 0xffdd44dd, 0xffffffff, 0xffbebebe, 0xff888888,
    0xff444444, 0xff000000, 0xff5eb7d9, 0xff98c99c,
  ];

  List<int> colors = [..._defaults];
  bool _changed = false;

  static Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/color_selector');

  Future<void> _load() async {
    try {
      final f = await _file();
      if (!f.existsSync()) return;
      final saved = [
        for (final s in (await f.readAsString()).split(','))
          ?int.tryParse(s.trim().replaceFirst('#', ''), radix: 16),
      ];
      if (_changed) return;
      colors = saved;
      notifyListeners();
    } catch (_) {}
  }

  void _change(void Function(List<int>) edit) {
    _changed = true;
    edit(colors);
    notifyListeners();
    final text = colors
        .map((c) => '#${c.toRadixString(16).padLeft(8, '0')}')
        .join(',');
    _file().then((f) => f.writeAsString(text)).ignore();
  }

  void add(int c) => _change((l) => l.add(c));
  void removeAt(int i) => _change((l) => l.removeAt(i));
  void move(int from, int to) => _change((l) => l.insert(to, l.removeAt(from)));
}

/// An integer AM preference, kept as a file holding the number.
class AmIntPref {
  AmIntPref(this.name, this.value) {
    ready = _file()
        .then((f) async {
          if (f.existsSync()) {
            value = int.tryParse(await f.readAsString()) ?? value;
          }
        })
        .catchError((Object _) {});
  }

  final String name;
  int value;
  late final Future<void> ready;

  Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/$name');

  void set(int v) {
    value = v;
    _file().then((f) => f.writeAsString('$v')).ignore();
  }
}

/// AM's Default Layer Duration (persist defaultLayerDuration, 2000 ms unless changed in the
/// drawer): how long a newly added layer lasts.
final defaultLayerDuration = AmIntPref('default_layer_duration', 2000);

/// A boolean AM preference, kept as a file holding `1` or `0`.
class AmPref {
  AmPref(this.name, this.value) {
    ready = _file()
        .then((f) async {
          if (f.existsSync()) value = await f.readAsString() == '1';
        })
        .catchError((Object _) {});
  }

  final String name;
  bool value;

  /// Done once the saved value is read.
  late final Future<void> ready;

  Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/$name');

  void set(bool v) {
    value = v;
    _file().then((f) => f.writeAsString(v ? '1' : '0')).ignore();
  }
}

final _expandAlpha = AmPref('mini_color_picker_expand_alpha', true);
final _wheelTab = AmPref('color_tab_wheel', true);

/// AM's transparent_pattern: 5 dp white and darker_gray squares.
class _Checker extends CustomPainter {
  const _Checker({
    this.cell = 5,
    this.light = Colors.white,
    this.dark = const Color(0xffaaaaaa),
  });

  final double cell;
  final Color light, dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = light);
    final p = Paint()..color = dark;
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = (y + 1) % 2; x * cell < size.width; x += 2) {
        canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell), p);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Checker old) =>
      old.cell != cell || old.light != light || old.dark != dark;
}

/// The checker AM's pickers draw under see-through colors: light squares on #888888.
void _pickerChecker(Canvas canvas, Rect r, double tile) => _Checker(
  cell: tile / 2,
  light: const Color(0xffcccccc),
  dark: const Color(0xff888888),
).paint(canvas, r.size);

Widget amSwatch(int c, double size, double radius) => ClipRRect(
  borderRadius: BorderRadius.circular(radius),
  child: SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: const _Checker(),
      child: ColoredBox(color: Color(c)),
    ),
  ),
);

/// A gesture that starts on touch down, as AM's picker views do.
class _Drag extends StatefulWidget {
  const _Drag({
    required this.painter,
    required this.start,
    required this.move,
    required this.end,
  });

  final CustomPainter painter;

  /// The touch went down at a point; false ignores the gesture.
  final bool Function(Offset at, Size size) start;
  final void Function(Offset from, Offset to, Size size) move;

  /// The finger lifted, or a tap ended without a drag.
  final VoidCallback end;

  @override
  State<_Drag> createState() => _DragState();
}

class _DragState extends State<_Drag> {
  Offset _from = Offset.zero;
  bool _on = false;

  void _end() {
    if (_on) widget.end();
    _on = false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => GestureDetector(
      onPanDown: (d) {
        _from = d.localPosition;
        _on = widget.start(_from, box.biggest);
      },
      onPanUpdate: (d) {
        if (_on) widget.move(_from, d.localPosition, box.biggest);
      },
      onPanEnd: (_) => _end(),
      onPanCancel: _end,
      child: CustomPaint(painter: widget.painter, size: box.biggest),
    ),
  );
}

void _thumb(
  Canvas canvas,
  Offset at,
  double radius,
  Color fill,
  Color edge, {
  double width = 0.5,
  double edgeRadius = -1,
  bool checker = false,
}) {
  final stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.5
    ..color = const Color(0x2a000000);
  canvas.drawCircle(at + const Offset(0, 0.5), radius, stroke);
  if (checker) {
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: at, radius: radius)),
    );
    canvas.translate(at.dx - radius, at.dy - radius);
    _pickerChecker(canvas, Offset.zero & Size.square(radius * 2), radius);
    canvas.restore();
  }
  canvas.drawCircle(at, radius, Paint()..color = fill);
  canvas.drawCircle(
    at,
    edgeRadius < 0 ? radius : edgeRadius,
    stroke
      ..color = edge
      ..strokeWidth = width,
  );
}

/// SaturationValuePicker: the hue from white to full across, darkened to black downwards.
class _SvPainter extends CustomPainter {
  _SvPainter(this.hsv);

  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = 8.0;
    final box = RRect.fromLTRBR(
      inset,
      inset,
      size.width - inset,
      size.height - inset,
      const Radius.circular(3.5),
    );
    final full = Offset.zero & size;
    canvas.drawRRect(
      box,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.white, HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor()],
        ).createShader(full),
    );
    canvas.drawRRect(
      box,
      // AM multiplies by white-to-black; black fading in over it gives the same colors.
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Colors.black],
        ).createShader(full),
    );
    _thumb(
      canvas,
      Offset(
        inset + (size.width - 2 * inset) * hsv.saturation,
        inset + (size.height - 2 * inset) * (1 - hsv.value),
      ),
      inset,
      hsv.withAlpha(1).toColor(),
      hsv.value < 0.2 ? const Color(0xff888888) : Colors.black,
    );
  }

  @override
  bool shouldRepaint(_SvPainter old) => old.hsv != hsv;
}

const _hueColors = [
  Color(0xffff0505),
  Color(0xfffcfc05),
  Color(0xff01fb01),
  Color(0xff03fbfb),
  Color(0xff1515ff),
  Color(0xfffc09fc),
  Color(0xffff0505),
];
const _hueStops = [0.0, 1 / 6, 1 / 3, 0.5, 2 / 3, 5 / 6, 1.0];

/// HuePicker: a hue ring around the color itself.
class _HuePainter extends CustomPainter {
  _HuePainter(this.hsv);

  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final m = math.min(size.width, size.height);
    final c = size.center(Offset.zero);
    final ring = m / 9;
    final grip = ring / 2 * 1.35;
    final r = m / 2 - grip;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ring
        ..shader = const SweepGradient(
          colors: _hueColors,
          stops: _hueStops,
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    final a = hsv.hue * math.pi / 180;
    final at = c + Offset(math.cos(a), math.sin(a)) * r;
    final onTick = (hsv.hue + 360) % 60 < 0.5;
    _thumb(
      canvas,
      at,
      grip - 0.25,
      HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
      Colors.black,
      width: onTick ? 1 : 0.5,
      edgeRadius: onTick ? grip - 0.75 : grip - 0.25,
    );
    final inner = Rect.fromCircle(center: c, radius: r - ring);
    if (hsv.alpha < 1) {
      canvas.save();
      canvas.clipPath(Path()..addOval(inner));
      canvas.translate(inner.left, inner.top);
      _pickerChecker(canvas, Offset.zero & inner.size, m / 14);
      canvas.restore();
    }
    canvas.drawCircle(c, r - ring, Paint()..color = hsv.toColor());
  }

  @override
  bool shouldRepaint(_HuePainter old) => old.hsv != hsv;
}

/// AlphaValuePicker: a see-through strip with the color fading out downwards.
class _AlphaPainter extends CustomPainter {
  _AlphaPainter(this.hsv);

  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final track = math.min(size.width * 0.8, 12.0);
    final grip = 1.35 * track / 2 - 0.5;
    final top = grip + 0.5;
    final box = RRect.fromLTRBR(
      size.width / 2 - track / 2,
      top,
      size.width / 2 + track / 2,
      size.height - top,
      const Radius.circular(3.5),
    );
    canvas.save();
    canvas.clipRRect(box);
    _pickerChecker(
      canvas,
      Offset.zero & size,
      math.min(size.width, size.height) / 4,
    );
    canvas.restore();
    final opaque = hsv.withAlpha(1).toColor();
    canvas.drawRRect(
      box,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [opaque, const Color(0x00000000)],
        ).createShader(Offset.zero & size),
    );
    _thumb(
      canvas,
      Offset(size.width / 2, top + (size.height - 2 * top) * (1 - hsv.alpha)),
      grip,
      hsv.toColor(),
      hsv.value >= 0.2 || hsv.alpha <= 0.8
          ? Colors.black
          : const Color(0xff888888),
      checker: true,
    );
  }

  @override
  bool shouldRepaint(_AlphaPainter old) => old.hsv != hsv;
}

// HuePicker's sticky hues: each 60° gets 15° more of the ring to rest on.
double _toExpanded(double a) {
  final h = (a + 360) % 360;
  final rest = h % 60;
  final n = (h / 60).floorToDouble();
  if (rest < 0.5) return n * 75;
  return rest > 59.5 ? ((n + 1) * 75) % 450 : n * 75 + 7.5 + rest;
}

double _fromExpanded(double a) {
  final e = (a + 450) % 450;
  final rest = e % 75;
  final n = (e / 75).floorToDouble();
  if (rest < 7.5) return n * 60;
  if (rest > 67.5) return ((n + 1) * 60) % 360;
  return n * 60 + (rest - 7.5).clamp(0, 60);
}

double _angle(Offset v) => math.atan2(v.dx, v.dy) * 57.2958;

/// AM's ColorPickerWidget (widget_color_picker.xml): the color's code on the color itself, the
/// saved swatches, and buttons for the eyedropper, the mini picker and the full picker.
class AmColorPicker extends StatefulWidget {
  const AmColorPicker({
    super.key,
    required this.color,
    required this.onChanged,
    this.spoid = false,
    this.onSpoid,
  });

  /// 0-1 RGBA.
  final List<double> color;

  /// A gesture, tap or paste chose a new color.
  final ValueChanged<List<double>> onChanged;

  /// Whether the eyedropper is on.
  final bool spoid;

  /// Null outside the editor, where AM leaves the eyedropper out.
  final VoidCallback? onSpoid;

  @override
  State<AmColorPicker> createState() => _AmColorPickerState();
}

class _AmColorPickerState extends State<AmColorPicker> {
  late HSVColor _hsv = _hsvOf(amArgb(widget.color), null);
  HSVColor _start = const HSVColor.fromAHSV(1, 0, 0, 0);
  int _startArgb = 0;
  bool _mini = false;
  bool _menu = false;
  int? _paste;
  String? _dragging;

  int get _argb => _hsv.toColor().toARGB32();

  @override
  void initState() {
    super.initState();
    _expandAlpha.ready.then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(AmColorPicker old) {
    super.didUpdateWidget(old);
    final c = amArgb(widget.color);
    if (c != amArgb(old.color) && c != _argb) _hsv = _hsvOf(c, _hsv);
  }

  void _set(int c) {
    setState(() => _hsv = _hsvOf(c, _hsv));
    widget.onChanged(amRgba(c));
  }

  bool _begin(String what) {
    _start = _hsv;
    _startArgb = _argb;
    setState(() => _dragging = what);
    return true;
  }

  void _finish() {
    setState(() => _dragging = null);
    if (_argb != _startArgb) widget.onChanged(amRgba(_argb));
  }

  Future<void> _openMenu() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return;
    setState(() {
      _paste = text == null ? null : amParseColor(text);
      _menu = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final sw = MediaQuery.sizeOf(context).shortestSide;
    // values-sw360dp and values-sw380dp widen the buttons.
    final buttons = sw >= 380 ? 64.0 : (sw >= 360 ? 62.0 : 59.0);
    return ListenableBuilder(
      listenable: AmPalette.instance,
      builder: (context, _) => ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: Container(
          color: AmColors.a11,
          height: 127.5,
          child: Row(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(height: 26, child: _title()),
                        // 210 dp wide, centered between its 3 dp margin and the buttons.
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(3, 3, 0, 3),
                            child: Center(
                              child: SizedBox(width: 210, child: _palette()),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_mini)
                      Positioned.fill(
                        child: ColoredBox(
                          color: AmColors.a11,
                          child: _miniPicker(sw),
                        ),
                      ),
                    if (_menu) Positioned.fill(child: _copyPaste()),
                  ],
                ),
              ),
              SizedBox(
                width: buttons,
                child: Column(
                  children: [
                    if (widget.onSpoid != null) ...[
                      Expanded(
                        child: _button(
                          'Eyedropper',
                          widget.spoid,
                          AmColors.y1,
                          widget.onSpoid!,
                          AmIcon(widget.spoid ? 'ic_spoid_done' : 'ic_spoid'),
                        ),
                      ),
                      const SizedBox(height: 1),
                    ],
                    Expanded(
                      child: _button(
                        'Mini color picker',
                        _mini,
                        AmColors.a11,
                        () => setState(() => _mini = !_mini),
                        AmIcon(
                          'ic_minipicker',
                          color: _mini ? AmColors.y1 : _p1,
                        ),
                      ),
                    ),
                    const SizedBox(height: 1),
                    Expanded(
                      child: _button(
                        'Color picker',
                        false,
                        AmColors.a11,
                        () async {
                          final c = await AmColorPickerPage.open(
                            context,
                            _argb,
                          );
                          if (mounted && c != _argb) _set(c);
                        },
                        const AmIcon('ic_colorpicker', color: _p1),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _button(
    String label,
    bool on,
    Color onColor,
    VoidCallback onTap,
    Widget icon,
  ) => Semantics(
    button: true,
    selected: on,
    label: label,
    child: Material(
      color: on ? onColor : _s10,
      child: InkWell(
        onTap: onTap,
        highlightColor: AmColors.a11,
        splashColor: Colors.transparent,
        child: Center(child: icon),
      ),
    ),
  );

  Widget _title() {
    final c = _argb;
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(painter: const _Checker()),
        ColoredBox(color: Color(c)),
        Semantics(
          label: 'Color code, long press to copy or paste',
          child: GestureDetector(
            onLongPress: _openMenu,
            child: Center(
              child: Text(
                amColorText(c),
                style: TextStyle(color: _ink(c), fontSize: 14),
              ),
            ),
          ),
        ),
        if (!AmPalette.instance.colors.contains(c))
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 26,
            child: Semantics(
              button: true,
              label: 'Add color to palette',
              child: GestureDetector(
                onTap: () => AmPalette.instance.add(c),
                child: const Center(
                  child: AmIcon('icon_add_color', width: 16, height: 16),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _palette() {
    final colors = AmPalette.instance.colors;
    return GridView.builder(
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 7,
        mainAxisExtent: 30,
      ),
      itemCount: colors.length,
      itemBuilder: (context, i) => Padding(
        padding: const EdgeInsets.fromLTRB(1.5, 3, 1.5, 0),
        child: Semantics(
          button: true,
          label: amColorText(colors[i]),
          child: GestureDetector(
            onTap: () => _set(colors[i]),
            child: amSwatch(colors[i], 27, 5),
          ),
        ),
      ),
    );
  }

  Widget _miniPicker(double sw) {
    final alpha = sw >= 380 ? 32.0 : (sw >= 360 ? 28.0 : 29.0);
    final shown = _expandAlpha.value;
    final ink = _ink(_argb);
    // Android's line spacing for the 11 dp text.
    final text = TextStyle(color: ink, fontSize: 11, height: 1.15);
    Widget icon(String name, double opacity) => Opacity(
      opacity: opacity,
      child: AmIcon(name, width: 13, height: 13, color: ink),
    );
    Widget value(String name, double opacity, double v) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon(name, opacity),
        const SizedBox(width: 4),
        // padEnd with figure spaces, so the numbers do not shift.
        Text('${(v * 100).toStringAsFixed(0)}%'.padRight(4, ' '), style: text),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final hueLeft = box.maxWidth - (shown ? alpha : 4) - 108;
        return MediaQuery.withNoTextScaling(
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: hueLeft + 2,
                child: _Drag(
                  painter: _SvPainter(_hsv),
                  start: (_, _) => _begin('sv'),
                  move: (from, to, s) => setState(
                    () => _hsv = _start
                        .withSaturation(
                          (_start.saturation +
                                  (to.dx - from.dx) / (s.width * 1.1))
                              .clamp(0, 1),
                        )
                        .withValue(
                          (_start.value - (to.dy - from.dy) / (s.height * 1.1))
                              .clamp(0, 1),
                        ),
                  ),
                  end: _finish,
                ),
              ),
              Positioned(
                left: hueLeft,
                width: 108,
                top: 0,
                bottom: 0,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: _Drag(
                        painter: _HuePainter(_hsv),
                        start: _hueStart,
                        move: _hueMove,
                        end: _finish,
                      ),
                    ),
                    IgnorePointer(
                      child: switch (_dragging) {
                        'hue' => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('HUE', style: text),
                            const SizedBox(height: 2),
                            Text(
                              '${_hsv.hue.toStringAsFixed(0)}º',
                              style: text,
                            ),
                          ],
                        ),
                        'sv' => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            value('ic_saturation', 0.5, _hsv.saturation),
                            const SizedBox(height: 4),
                            value('ic_brightness', 1, _hsv.value),
                          ],
                        ),
                        _ => Text(
                          amColorText(_argb, lines: true),
                          textAlign: TextAlign.center,
                          style: text,
                        ),
                      },
                    ),
                  ],
                ),
              ),
              if (shown)
                Positioned(
                  right: 0,
                  width: alpha,
                  top: 0,
                  bottom: 0,
                  child: _Drag(
                    painter: _AlphaPainter(_hsv),
                    start: (_, _) => _begin('alpha'),
                    move: (from, to, s) => setState(
                      () => _hsv = _start.withAlpha(
                        (_start.alpha - (to.dy - from.dy) / (s.height * 1.1))
                            .clamp(0, 1),
                      ),
                    ),
                    end: _finish,
                  ),
                ),
              Positioned(
                top: 5,
                right: shown ? alpha : 0,
                width: 20,
                height: 20,
                child: Semantics(
                  button: true,
                  label: shown ? 'Hide opacity' : 'Show opacity',
                  child: GestureDetector(
                    onTap: () => setState(() => _expandAlpha.set(!shown)),
                    child: RotatedBox(
                      quarterTurns: shown ? 0 : 2,
                      child: const Center(
                        child: AmIcon('ic_multiselect_cue', color: _p1),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  bool _hueStart(Offset at, Size s) {
    final c = s.center(Offset.zero);
    if ((at - c).distance <= math.min(s.width, s.height) / 4) return false;
    _begin('hue');
    final a = 360 - ((_angle(at - c) - 90 + 360) % 360);
    final apart = ((_hsv.hue + 360) % 360 - (a + 360) % 360).abs();
    // A touch far from the grip jumps to the nearest of red, yellow, green and so on.
    if (apart > 45 && apart < 315) {
      final snapped = (((a + 30) / 60).floorToDouble() * 60) % 360;
      setState(() => _start = _hsv = _hsv.withHue(snapped));
    }
    return true;
  }

  void _hueMove(Offset from, Offset to, Size s) {
    final c = s.center(Offset.zero);
    final turned = ((_angle(from - c) - _angle(to - c)) + 360) % 360;
    final h = _fromExpanded(_toExpanded(_start.hue) + turned * 450 / 360);
    if ((_hsv.hue % 60).abs() > 0.5 && (h % 60).abs() < 0.5) {
      HapticFeedback.selectionClick();
    }
    setState(() => _hsv = _hsv.withHue((h + 360) % 360));
  }

  // shortcut: AM reveals this menu with a short clip animation; it appears at once here.
  Widget _copyPaste() {
    final c = _argb;
    final paste = _paste;
    const label = TextStyle(color: Colors.white, fontSize: 15);
    return MediaQuery.withNoTextScaling(
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _menu = false),
            ),
          ),
          Positioned(
            top: 26,
            left: 0,
            right: 0,
            child: Column(
              children: [
                Semantics(
                  button: true,
                  child: GestureDetector(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: amColorText(c)));
                      setState(() => _menu = false);
                    },
                    child: Container(
                      height: 30,
                      color: _copyPasteBg,
                      alignment: Alignment.center,
                      child: const Text('Copy Color Code', style: label),
                    ),
                  ),
                ),
                Semantics(
                  button: true,
                  enabled: paste != null,
                  child: GestureDetector(
                    onTap: paste == null
                        ? null
                        : () {
                            setState(() => _menu = false);
                            _set(paste);
                          },
                    child: Container(
                      height: 30,
                      decoration: const BoxDecoration(
                        color: _copyPasteBg,
                        borderRadius: BorderRadius.vertical(
                          bottom: Radius.circular(2.5),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            'Paste Color Code',
                            style: label.copyWith(
                              color: paste == null ? _amDisableButton : null,
                            ),
                          ),
                          if (paste != null)
                            Container(
                              margin: const EdgeInsets.only(left: 5),
                              width: 15,
                              height: 15,
                              padding: const EdgeInsets.all(1),
                              decoration: BoxDecoration(
                                border: Border.all(color: Colors.white),
                              ),
                              child: ColoredBox(color: Color(paste)),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Positioned(
            top: 56,
            left: 0,
            right: 0,
            height: 1,
            child: ColoredBox(color: Color(0x80ffffff)),
          ),
        ],
      ),
    );
  }
}

/// GradientSlider: a 12 dp rounded gradient track with a white grip around the color.
class _Slider extends StatefulWidget {
  const _Slider({
    required this.value,
    required this.from,
    required this.to,
    required this.thumb,
    required this.onChanged,
    this.checker = false,
  });

  /// 0-255.
  final int value;
  final Color from, to, thumb;
  final ValueChanged<int> onChanged;
  final bool checker;

  @override
  State<_Slider> createState() => _SliderState();
}

class _SliderState extends State<_Slider> {
  static const _pad = 13.0;
  double? _x;
  double _last = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth;
      final span = w - 2 * _pad;
      final x = _x ?? _pad + span * widget.value / 255;
      return GestureDetector(
        onHorizontalDragDown: (d) {
          // As AM: the touch point, not the track, sets the first value.
          _last = d.localPosition.dx;
          setState(() => _x = _last);
          widget.onChanged((_last / span * 255).toInt().clamp(0, 255));
        },
        onHorizontalDragUpdate: (d) {
          final nx = (x + d.localPosition.dx - _last).clamp(_pad, w - _pad);
          _last = d.localPosition.dx;
          setState(() => _x = nx);
          widget.onChanged(((nx - _pad) / span * 255).toInt());
        },
        onHorizontalDragEnd: (_) => setState(() => _x = null),
        onHorizontalDragCancel: () => setState(() => _x = null),
        child: CustomPaint(
          size: Size(w, 44),
          painter: _SliderPainter(widget, x.clamp(_pad, w - _pad)),
        ),
      );
    },
  );
}

class _SliderPainter extends CustomPainter {
  _SliderPainter(this.s, this.x);

  final _Slider s;
  final double x;

  @override
  void paint(Canvas canvas, Size size) {
    final track = RRect.fromLTRBR(
      13,
      16,
      size.width - 13,
      size.height - 16,
      const Radius.circular(12),
    );
    if (s.checker) {
      canvas.save();
      canvas.clipRRect(track);
      canvas.translate(13, 16);
      const _Checker().paint(canvas, track.outerRect.size);
      canvas.restore();
    }
    canvas.drawRRect(
      track,
      Paint()
        ..shader = LinearGradient(
          colors: [s.from, s.to],
        ).createShader(track.outerRect),
    );
    final c = Offset(x, size.height / 2);
    canvas.drawCircle(c, 12.5, Paint()..color = Colors.white);
    canvas.drawCircle(c, 8.75, Paint()..color = s.thumb);
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.x != x ||
      old.s.from != s.from ||
      old.s.to != s.to ||
      old.s.thumb != s.thumb;
}

/// HueRingView: the full picker's big hue ring, its hue in degrees, and a tick every 30°.
class _RingPainter extends CustomPainter {
  _RingPainter(this.hue);

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 29.0, grip = 25.0;
    final c = size.center(Offset.zero);
    final r = math.min(size.width, size.height) / 2 - 2 - grip / 2;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..shader = const SweepGradient(
          colors: [
            Color(0xffff0000),
            Color(0xffffff00),
            Color(0xff00ff00),
            Color(0xff00ffff),
            Color(0xff0000ff),
            Color(0xffff00ff),
            Color(0xffff0000),
          ],
          stops: _hueStops,
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    final label = TextPainter(
      text: TextSpan(
        text: '${hue.round()}º',
        style: TextStyle(color: Colors.white, fontSize: 0.2 * r),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    // Android draws text from its baseline.
    final base = label.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    label.paint(canvas, Offset(c.dx - label.width / 2, c.dy - 0.5 * r - base));
    final a = hue * math.pi / 180;
    final at = c + Offset(math.cos(a), math.sin(a)) * r;
    canvas.drawCircle(
      at + const Offset(0, 2),
      grip / 2,
      Paint()
        ..color = const Color(0x4c000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.drawCircle(at, grip / 2, Paint()..color = Colors.white);
    canvas.drawCircle(
      at,
      17.5 / 2,
      Paint()..color = HSVColor.fromAHSV(1, hue % 360, 1, 1).toColor(),
    );
    final tick = Paint()..strokeWidth = 1;
    for (var t = 0; t < 360; t += 30) {
      final d = Offset(
        math.cos(t * math.pi / 180),
        math.sin(t * math.pi / 180),
      );
      tick.color = HSVColor.fromAHSV(1, t.toDouble(), 1, 1).toColor();
      canvas.drawLine(
        c + d * (r - stroke - stroke / 6),
        c + d * (r - stroke + stroke / 6),
        tick,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.hue != hue;
}

/// AM's ColorPickerActivity (activity_colorpicker.xml): a hue ring with saturation, brightness
/// and opacity sliders, or red, green, blue and opacity sliders, over the saved swatches, which
/// a long press drags to reorder or, dropped above them, deletes.
class AmColorPickerPage extends StatefulWidget {
  const AmColorPickerPage({super.key, required this.color});

  final int color;

  /// CatsLoveCut's From Image (not in AM): reads a picture of the image, or of the video at [ms], at
  /// [path]. The editor sets it while it has a renderer; null hides the button.
  static Future<Frame?> Function(String path, int ms, bool video)? frames;

  /// Opens the picker; AM hands back the new color however it closes.
  static Future<int> open(BuildContext context, int color) async {
    await _wheelTab.ready;
    if (!context.mounted) return color;
    return await Navigator.of(context).push<int>(
          MaterialPageRoute(builder: (_) => AmColorPickerPage(color: color)),
        ) ??
        color;
  }

  @override
  State<AmColorPickerPage> createState() => _AmColorPickerPageState();
}

class _AmColorPickerPageState extends State<AmColorPickerPage> {
  late bool _wheel = _wheelTab.value;
  // The sliders hold 0-255 steps, as AM's do, so a color can move a step on the way in.
  late double _hue;
  late int _s, _v, _wa, _r, _g, _b, _ra;
  double? _ringFrom, _ringAngle;
  DateTime _ringDownAt = DateTime(0);
  int? _dragFrom;
  bool _overTrash = false;

  @override
  void initState() {
    super.initState();
    _take(widget.color);
  }

  void _take(int c) {
    final h = HSVColor.fromColor(Color(c));
    _hue = h.hue.roundToDouble();
    _s = (h.saturation * 255).toInt();
    _v = (h.value * 255).toInt();
    _wa = c >> 24 & 255;
    _r = c >> 16 & 255;
    _g = c >> 8 & 255;
    _b = c & 255;
    _ra = _wa;
  }

  Color _hsv(double s, double v, [double a = 1]) =>
      HSVColor.fromAHSV(a, _hue % 360, s, v).toColor();

  int get _wheelColor => _hsv(_s / 255, _v / 255, _wa / 255).toARGB32();
  int get _rgbColor => _ra << 24 | _r << 16 | _g << 8 | _b;
  int get _color => _wheel ? _wheelColor : _rgbColor;

  void _tab(bool wheel) {
    setState(() => _wheel = wheel);
    _wheelTab.set(wheel);
  }

  void _close() => Navigator.of(context).pop(_color);

  /// Picks a photo or video, then a color off it; the color is taken and saved to the palette.
  Future<void> _fromImage() async {
    final frames = AmColorPickerPage.frames;
    if (frames == null) return;
    final messenger = ScaffoldMessenger.of(context);
    void say(String m) => messenger.showSnackBar(SnackBar(content: Text(m)));
    final String? path;
    try {
      path = (await FilePicker.pickFile(type: FileType.media))?.xFile.path;
    } catch (e) {
      say('Could not open the file picker: $e');
      return;
    }
    if (path == null || !mounted) return;
    final mime = mediaMime(path);
    if (mime == null || mime.startsWith('audio/')) {
      say('Not a photo or video CatsLoveCut can read');
      return;
    }
    final video = mime.startsWith('video/');
    var ms = 0;
    if (video) {
      try {
        ms = (await probeMedia(path, mime)).ms ?? 0;
      } catch (
        _
      ) {} // Without a length the slider is left out; frame 0 still shows.
    }
    if (!mounted) return;
    final c = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (_) =>
            _ImageSpoid(frame: (t) => frames(path!, t, video), lengthMs: ms),
      ),
    );
    if (c == null || !mounted) return;
    setState(() => _take(c));
    if (!AmPalette.instance.colors.contains(c)) AmPalette.instance.add(c);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _close();
    },
    child: Scaffold(
      backgroundColor: AmColors.a11,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: AmPalette.instance,
          builder: (context, _) => MediaQuery.withNoTextScaling(
            child: Column(
              children: [
                SizedBox(
                  height: 45,
                  child: Row(
                    children: [
                      _tabButton(
                        'Color wheel',
                        _wheel,
                        _wheel
                            ? 'ic_colorpicker_wheel_select'
                            : 'ic_colorpicker_wheel',
                        () => _tab(true),
                        10,
                      ),
                      _tabButton(
                        'Color sliders',
                        !_wheel,
                        !_wheel
                            ? 'ic_colorpicker_slider_select'
                            : 'ic_colorpicker_slider',
                        () => _tab(false),
                        10,
                      ),
                      if (AmColorPickerPage.frames != null)
                        _tabButton(
                          'From image',
                          false,
                          'ic_image_white_24dp',
                          _fromImage,
                          4,
                          color: _p1,
                        ),
                      _tabButton(
                        'Done',
                        false,
                        'ic_check_black_24dp',
                        _close,
                        3,
                        color: AmColors.w1,
                        background: AmColors.a9,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: DragTarget<int>(
                    onWillAcceptWithDetails: (_) {
                      setState(() => _overTrash = true);
                      return true;
                    },
                    onLeave: (_) => setState(() => _overTrash = false),
                    onAcceptWithDetails: (_) {
                      final from = _dragFrom;
                      if (from != null) AmPalette.instance.removeAt(from);
                      setState(() => _overTrash = false);
                    },
                    builder: (context, _, _) => Stack(
                      children: [
                        Positioned.fill(
                          child: _wheel ? _wheelPane() : _rgbPane(),
                        ),
                        if (_dragFrom != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 20,
                            child: Center(
                              child: AmIcon(
                                _overTrash
                                    ? 'ic_color_delete_dragover'
                                    : 'ic_color_delete_normal',
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Container(
                  height: 112,
                  color: _a12,
                  alignment: Alignment.topCenter,
                  padding: const EdgeInsets.only(top: 4),
                  child: SizedBox(width: 7 * 34, child: _palette()),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _tabButton(
    String label,
    bool on,
    String icon,
    VoidCallback onTap,
    int flex, {
    Color? color,
    Color background = Colors.transparent,
  }) => Expanded(
    flex: flex,
    child: Semantics(
      button: true,
      selected: on,
      label: label,
      child: Material(
        color: background,
        child: InkWell(
          onTap: onTap,
          child: Center(child: AmIcon(icon, color: color)),
        ),
      ),
    ),
  );

  Widget _palette() {
    final colors = AmPalette.instance.colors;
    return GridView.builder(
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 7,
        mainAxisExtent: 34,
      ),
      itemCount: colors.length,
      itemBuilder: (context, i) {
        final cell = amSwatch(colors[i], 30, 5);
        // shortcut: AM's list lifts the dragged swatch and slides the rest; here the slot it
        // would land in dims while the copy under the finger moves.
        return DragTarget<int>(
          onWillAcceptWithDetails: (_) {
            final from = _dragFrom;
            if (from != null && from != i) {
              AmPalette.instance.move(from, i);
              setState(() => _dragFrom = i);
            }
            return false;
          },
          builder: (context, _, _) => Padding(
            padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
            child: Semantics(
              button: true,
              label: '${amColorText(colors[i])}, long press to move or delete',
              child: LongPressDraggable<int>(
                data: colors[i],
                feedback: cell,
                onDragStarted: () => setState(() => _dragFrom = i),
                onDragEnd: (_) => setState(() => _dragFrom = null),
                child: GestureDetector(
                  onTap: () => setState(() => _take(colors[i])),
                  child: Opacity(
                    opacity: i == _dragFrom ? 0.3 : 1,
                    child: cell,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The old color beside the new one, a + when the new one is not saved yet, and its code
  /// under the card without moving the card off center.
  Widget _card(double w, double h, int c, {Color? addTint}) => SizedBox(
    width: w,
    height: h,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(7.5),
            child: CustomPaint(
              painter: const _Checker(),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: ColoredBox(color: Color(widget.color))),
                  Expanded(child: ColoredBox(color: Color(c))),
                ],
              ),
            ),
          ),
        ),
        if (!AmPalette.instance.colors.contains(c))
          Positioned(
            right: 4,
            bottom: 4,
            child: Semantics(
              button: true,
              label: 'Add color to palette',
              child: GestureDetector(
                onTap: () => AmPalette.instance.add(c),
                child: AmIcon(
                  'icon_add_color',
                  width: 16,
                  height: 16,
                  color: addTint,
                ),
              ),
            ),
          ),
        Positioned(
          top: h + 5,
          left: -200,
          right: -200,
          child: Text(
            amColorText(c),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 15),
          ),
        ),
      ],
    ),
  );

  Widget _row(Widget label, _Slider slider, String value) => SizedBox(
    height: 44,
    child: Row(
      children: [
        SizedBox(width: 50, child: Center(child: label)),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: slider,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: SizedBox(
            width: 42,
            child: Center(
              child: Text(
                value,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _icon(String name) => Opacity(opacity: 0.5, child: AmIcon(name));

  String _pct(int v) => '${(v / 255 * 100).toStringAsFixed(0)}%';

  Widget _wheelPane() {
    final s = _s / 255, v = _v / 255;
    return Column(
      children: [
        Expanded(
          child: SizedBox.expand(
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  top: 15,
                  bottom: 10,
                  child: LayoutBuilder(
                    builder: (context, box) => GestureDetector(
                      onPanDown: (d) =>
                          _ringStart(d.localPosition, box.biggest),
                      onPanUpdate: (d) =>
                          _ringMove(d.localPosition, box.biggest),
                      onPanEnd: (_) => _ringFrom = null,
                      onPanCancel: () => _ringTap(),
                      child: CustomPaint(
                        painter: _RingPainter(_hue),
                        size: box.biggest,
                      ),
                    ),
                  ),
                ),
                _card(70, 50, _wheelColor, addTint: _amDarkSubpanelBg),
              ],
            ),
          ),
        ),
        SizedBox(
          height: 132,
          child: Column(
            children: [
              _row(
                _icon('ic_saturation'),
                _Slider(
                  value: _s,
                  from: _hsv(0, math.max(0.1, v)),
                  to: _hsv(1, math.max(0.1, v)),
                  thumb: _hsv(s, math.max(0.1, v)),
                  onChanged: (x) => setState(() => _s = x),
                ),
                _pct(_s),
              ),
              _row(
                _icon('ic_brightness'),
                _Slider(
                  value: _v,
                  from: _hsv(s, 0),
                  to: _hsv(s, 1),
                  thumb: _hsv(s, v),
                  onChanged: (x) => setState(() => _v = x),
                ),
                _pct(_v),
              ),
              _row(
                _icon('ic_alpha'),
                _Slider(
                  value: _wa,
                  from: _hsv(s, v, 0),
                  to: _hsv(s, v),
                  thumb: _hsv(s, v, _wa / 255),
                  checker: true,
                  onChanged: (x) => setState(() => _wa = x),
                ),
                _pct(_wa),
              ),
            ],
          ),
        ),
      ],
    );
  }

  double _touchAngle(Offset at, Size size) {
    final d = at - size.center(Offset.zero);
    return math.atan2(d.dy, d.dx) * 57.2958;
  }

  void _ringStart(Offset at, Size size) {
    final a = _touchAngle(at, size);
    _ringFrom = a;
    _ringAngle = (_hue - a).abs() < 10 ? _hue : a;
    _ringDownAt = DateTime.now();
  }

  void _ringMove(Offset at, Size size) {
    final from = _ringFrom;
    if (from == null) return;
    final a = _touchAngle(at, size);
    var turned = a - from;
    if (turned > 180) turned -= 360;
    if (turned < -180) turned += 360;
    _ringFrom = a;
    _ringAngle = _ringAngle! + turned;
    final h = (360000 + _ringAngle!.roundToDouble()) % 360;
    // Each 30° tick holds the hue for 2° either side of it.
    final tick = (h / 30).round() * 30.0;
    final f = (h - tick).abs() <= 2
        ? tick % 360
        : (h ~/ 30) * 30 + ((h % 30) - 2) / 26 * 30;
    setState(() => _hue = f.roundToDouble());
  }

  /// A tap: when short and near a tick, the hue lands on the tick.
  void _ringTap() {
    _ringFrom = null;
    final quick =
        DateTime.now().difference(_ringDownAt) <
        const Duration(milliseconds: 500);
    if (!quick) return;
    final tick = (_hue / 30).round() * 30.0;
    if ((tick - _hue).abs() <= 8) setState(() => _hue = tick % 360);
  }

  Widget _rgbPane() {
    final r = _r / 255, g = _g / 255, b = _b / 255;
    Color rgb(double r, double g, double b, [double a = 1]) =>
        Color.from(alpha: a, red: r, green: g, blue: b);
    Widget letter(String l) =>
        Text(l, style: const TextStyle(color: _sliderLabel, fontSize: 14));
    return Column(
      children: [
        Expanded(child: Center(child: _card(140, 70, _rgbColor))),
        SizedBox(
          height: 176,
          child: Column(
            children: [
              _row(
                letter('R'),
                _Slider(
                  value: _r,
                  from: rgb(0, g, b),
                  to: rgb(1, g, b),
                  thumb: rgb(r, g, b),
                  onChanged: (x) => setState(() => _r = x),
                ),
                '$_r',
              ),
              _row(
                letter('G'),
                _Slider(
                  value: _g,
                  from: rgb(r, 0, b),
                  to: rgb(r, 1, b),
                  thumb: rgb(r, g, b),
                  onChanged: (x) => setState(() => _g = x),
                ),
                '$_g',
              ),
              _row(
                letter('B'),
                _Slider(
                  value: _b,
                  from: rgb(r, g, 0),
                  to: rgb(r, g, 1),
                  thumb: rgb(r, g, b),
                  onChanged: (x) => setState(() => _b = x),
                ),
                '$_b',
              ),
              _row(
                _icon('ic_alpha'),
                _Slider(
                  value: _ra,
                  from: rgb(r, g, b, 0),
                  to: rgb(r, g, b),
                  thumb: rgb(r, g, b, _ra / 255),
                  checker: true,
                  onChanged: (x) => setState(() => _ra = x),
                ),
                '$_ra',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Iz.nfj: the picker in a bubble whose arrow points at [anchor]: below it when the picker
/// fits there, above it otherwise, on the side of the screen the anchor is on.
Future<void> showAmColorPopup(
  BuildContext anchor,
  List<double> color,
  ValueChanged<List<double>> onChanged,
) {
  final box = anchor.findRenderObject()! as RenderBox;
  final rect = box.localToGlobal(Offset.zero) & box.size;
  return showGeneralDialog<void>(
    context: anchor,
    barrierDismissible: true,
    barrierLabel: 'Close color picker',
    barrierColor: Colors.transparent,
    transitionDuration: Duration.zero,
    pageBuilder: (context, _, _) {
      final screen = MediaQuery.sizeOf(context);
      final sw = screen.shortestSide;
      // shortcut: AM's popup measured 256 dp plus its buttons on a 408 dp-wide phone, though
      // the layout's minimum is 281.25 dp; where AM gets that width is not traced, so other
      // screen sizes may differ.
      final w = 256 + (sw >= 380 ? 64.0 : (sw >= 360 ? 62.0 : 59.0));
      const h = 127.5, arrowW = 18.0, arrowH = 9.0, diff = 25.0;
      final navBar = MediaQuery.viewPaddingOf(context).bottom;
      final below = screen.height - rect.bottom - arrowH - navBar >= h;
      final left = rect.center.dx < screen.width / 2;
      return Stack(
        children: [
          Positioned(
            left: (rect.left + (left ? -arrowW : arrowW)).clamp(
              0.0,
              screen.width - w,
            ),
            // showAsDropDown offsets from the anchor's bottom edge.
            top: below ? rect.top + diff : rect.top - diff - h,
            width: w,
            height: h + arrowH * 2,
            child: CustomPaint(
              painter: _Bubble(below, left, rect.width + arrowW),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: arrowH),
                child: Material(
                  type: MaterialType.transparency,
                  child: AmColorPicker(color: color, onChanged: onChanged),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// gLa.RL: the popup's rounded box and its arrow.
class _Bubble extends CustomPainter {
  _Bubble(this.top, this.left, this.anchorWidth);

  final bool top, left;
  final double anchorWidth;

  @override
  void paint(Canvas canvas, Size size) {
    const w = 18.0, h = 9.0;
    final r = Rect.fromLTRB(0, h, size.width, size.height - h);
    final p = Path()
      ..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(5)));
    if (!top && left) {
      p.addPolygon([
        Offset(w, r.bottom),
        Offset(2 * w, r.bottom),
        Offset(1.5 * w, size.height),
      ], true);
    } else if (!top) {
      p.addPolygon([
        Offset(r.right - w, r.bottom),
        Offset(r.right - 2 * w, r.bottom),
        Offset(r.right - 1.5 * w, size.height),
      ], true);
    } else if (left) {
      p.addPolygon([Offset(w, h), Offset(2 * w, h), Offset(1.5 * w, 0)], true);
    } else {
      final x = r.right - anchorWidth;
      p.addPolygon([
        Offset(x - w, h),
        Offset(x - 2 * w, h),
        Offset(x - 1.5 * w, 0),
      ], true);
    }
    canvas.drawPath(p, Paint()..color = const Color(0xff1f233b));
  }

  @override
  bool shouldRepaint(_Bubble old) =>
      old.top != top || old.left != left || old.anchorWidth != anchorWidth;
}

/// The straight-alpha ARGB of [f]'s pixel at ([x], [y]), clamped inside it.
int framePixel(Frame f, int x, int y) {
  final i = (y.clamp(0, f.height - 1) * f.width + x.clamp(0, f.width - 1)) * 4;
  final a = f.rgba[i + 3];
  int ch(int v) => a == 0 ? 0 : (v * 255 / a).round().clamp(0, 255);
  return a << 24 |
      ch(f.rgba[i]) << 16 |
      ch(f.rgba[i + 1]) << 8 |
      ch(f.rgba[i + 2]);
}

/// From Image's page: the picture fitted on dark, a slider through a video, and a touch that
/// picks the color under it; Done hands the color back.
class _ImageSpoid extends StatefulWidget {
  const _ImageSpoid({required this.frame, required this.lengthMs});

  final Future<Frame?> Function(int ms) frame;
  final int lengthMs;

  @override
  State<_ImageSpoid> createState() => _ImageSpoidState();
}

class _ImageSpoidState extends State<_ImageSpoid> {
  Frame? _frame;
  ui.Image? _image;
  String? _error;
  bool _loading = true;
  double _ms = 0;
  Offset? _at;
  int? _color;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final f = await widget.frame(_ms.round());
      if (f == null) throw 'cannot read this file';
      final buf = await ui.ImmutableBuffer.fromUint8List(f.rgba);
      final d = ui.ImageDescriptor.raw(
        buf,
        width: f.width,
        height: f.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final image = (await (await d.instantiateCodec()).getNextFrame()).image;
      d.dispose();
      buf.dispose();
      if (!mounted) return image.dispose();
      setState(() {
        _image?.dispose();
        _image = image;
        _frame = f;
        _error = null;
        _loading = false;
        if (_at case final at?) {
          _color = framePixel(f, at.dx.round(), at.dy.round());
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Not read: $e';
          _loading = false;
        });
      }
    }
  }

  /// [local], a point on the fitted picture of [box] size, as a pixel of the frame.
  void _pick(Offset local, Size box) {
    final f = _frame;
    if (f == null) return;
    final scale = math.min(box.width / f.width, box.height / f.height);
    final ox = (box.width - f.width * scale) / 2;
    final oy = (box.height - f.height * scale) / 2;
    final px = Offset((local.dx - ox) / scale, (local.dy - oy) / scale);
    setState(() {
      _at = px;
      _color = framePixel(f, px.dx.round(), px.dy.round());
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = _color;
    return Scaffold(
      backgroundColor: _a12,
      appBar: AppBar(
        backgroundColor: AmColors.a11,
        foregroundColor: AmColors.w1,
        title: const Text('Tap a color', style: TextStyle(fontSize: 16)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(c),
            child: const Text('DONE', style: TextStyle(color: AmColors.y1)),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: switch ((_image, _error)) {
              (_, final String e) => Center(
                child: Text(e, style: const TextStyle(color: AmColors.w1)),
              ),
              (null, _) => const Center(child: CircularProgressIndicator()),
              (final ui.Image image, _) => LayoutBuilder(
                builder: (context, box) => GestureDetector(
                  onPanDown: (d) => _pick(d.localPosition, box.biggest),
                  onPanUpdate: (d) => _pick(d.localPosition, box.biggest),
                  child: CustomPaint(
                    size: box.biggest,
                    painter: _SpoidPainter(image, _at, c),
                  ),
                ),
              ),
            },
          ),
          if (widget.lengthMs > 0)
            Slider(
              value: _ms,
              max: widget.lengthMs.toDouble(),
              onChanged: (v) => setState(() => _ms = v),
              onChangeEnd: (_) => _load(),
            ),
          Container(
            height: 56,
            color: AmColors.a11,
            alignment: Alignment.center,
            child: c == null
                ? Text(
                    _loading ? 'Reading...' : 'Touch the picture to pick',
                    style: const TextStyle(color: AmColors.w1, fontSize: 14),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      amSwatch(c, 32, 5),
                      const SizedBox(width: 12),
                      Text(
                        amColorText(c),
                        style: const TextStyle(
                          color: AmColors.w1,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// The picture fitted and centered, and a ring in the picked color where it was picked.
class _SpoidPainter extends CustomPainter {
  _SpoidPainter(this.image, this.at, this.color);
  final ui.Image image;
  final Offset? at;
  final int? color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = image.width.toDouble(), h = image.height.toDouble();
    final scale = math.min(size.width / w, size.height / h);
    final dst = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: w * scale,
      height: h * scale,
    );
    canvas.drawImageRect(image, Offset.zero & Size(w, h), dst, Paint());
    if ((at, color) case (final p?, final c?)) {
      final o = dst.topLeft + p * scale;
      canvas
        ..drawCircle(o, 22, Paint()..color = Color(c | 0xff000000))
        ..drawCircle(
          o,
          22,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = Colors.white,
        );
    }
  }

  @override
  bool shouldRepaint(_SpoidPainter old) =>
      old.image != image || old.at != at || old.color != color;
}
