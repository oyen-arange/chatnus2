// AM's numeric keypad (dA4.TQ NumericKeypadFragment), per re/notes/keypad-spec.md.
import 'dart:async';

import 'package:flutter/material.dart';

import 'am_ui.dart';

/// One field of the keypad (dA4.Tuh): [min] == [max] means no range.
class KeypadField {
  const KeypadField(
    this.value, {
    this.min = 0,
    this.max = 0,
    this.label = '',
    this.focused = false,
  });

  final double value;
  final double min, max;
  final String label;

  /// Gets the focus when the keypad opens.
  final bool focused;

  /// EUU.NLH: text that does not parse is not invalid, only text out of the range.
  bool invalid(String text) {
    final v = double.tryParse(text);
    return v != null && min != max && !(v >= min && v <= max);
  }

  /// EUU.b2X. Without a range AM's coerceIn(v, -1, -1) gives -1 on an empty field; CatsLoveCut keeps
  /// the value instead.
  double clamped(String text) {
    final v = double.tryParse(text) ?? value;
    return min == max ? v : v.clamp(min, max);
  }
}

/// Opens the keypad over the editor, the [preview] rect (global) left clear. [onChange] gets every
/// field's value each time all of them are valid, as AM applies them live; the future ends when
/// the keypad has closed.
Future<void> showAmKeypad(
  BuildContext context, {
  required List<KeypadField> fields,
  required Rect? preview,
  required ValueChanged<List<double>> onChange,
}) => Navigator.of(context).push(
  PageRouteBuilder<void>(
    opaque: false,
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (_, _, _) => _Keypad(fields, preview, onChange),
  ),
);

// AMColors defaults (keypad-spec 3.1).
const _scrim = Color(0xcc000000);
const _c1 = Color(0xff69fc97);
const _l3a = Color(0xff48c3f5);
const _s10 = Color(0xff262a3c);
const _r3 = Color(0xffe01445);
const _r2 = Color(0xffd53128);
const _s14 = Color(0xff30344b);
const _s3 = Color(0xff626575);
const _s13 = Color(0xff252944);
const _selection = Color(0xff26437b);

class _Keypad extends StatefulWidget {
  const _Keypad(this.fields, this.preview, this.onChange);

  final List<KeypadField> fields;
  final Rect? preview;
  final ValueChanged<List<double>> onChange;

  @override
  State<_Keypad> createState() => _KeypadState();
}

class _KeypadState extends State<_Keypad> with SingleTickerProviderStateMixin {
  late final _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  )..forward();
  late final List<String> _texts = [
    for (final f in widget.fields)
      f.value.toString().replaceFirst(RegExp(r'\.0$'), ''),
  ];
  int? _focus;

  /// The whole text is selected, so the next key replaces it (EUU, 10 ms after focus).
  bool _all = false;
  Timer? _clamp, _start;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    final i = widget.fields.indexWhere((f) => f.focused);
    if (i >= 0) {
      _start = Timer(const Duration(milliseconds: 300), () => _focusOn(i));
    }
  }

  @override
  void dispose() {
    _clamp?.cancel();
    _start?.cancel();
    _slide.dispose();
    super.dispose();
  }

  void _focusOn(int i) {
    if (_focus case final old? when old != i) _blur(old);
    setState(() {
      _focus = i;
      _all = true;
    });
  }

  /// EUU:516-530: leaving a field fixes a value out of range, and a bare "-" or nothing.
  void _blur(int i) {
    final f = widget.fields[i], t = _texts[i];
    if (f.invalid(t)) {
      _set(i, f.clamped(t).toString());
    } else if (t == '-' || t.trim().isEmpty) {
      _set(i, f.value.toString());
    }
  }

  /// The field's text filter (EUU:575-633) on [raw], the text after a key.
  void _edit(int i, String raw) {
    var t = raw.replaceAll(RegExp(r'[^0-9.\-]'), '');
    if (raw.trim().isNotEmpty && t.isEmpty) return;
    if ('.'.allMatches(t).length > 1) return;
    final minus = '-'.allMatches(t).length;
    if (minus.isOdd) {
      t = '-${t.replaceAll('-', '')}';
    } else if (minus > 0) {
      t = t.replaceAll('-', '');
    }
    _set(i, t);
    _clamp?.cancel();
    _clamp = Timer(const Duration(seconds: 1), () {
      final f = widget.fields[i];
      if (mounted && f.invalid(_texts[i])) {
        _set(i, f.clamped(_texts[i]).toString());
      }
    });
  }

  /// Stores [text] and sends the values when every field holds a valid one (DU.k2h).
  void _set(int i, String text) {
    if (_texts[i] == text) return;
    setState(() => _texts[i] = text);
    _send();
  }

  void _send() {
    final fs = widget.fields;
    for (var j = 0; j < fs.length; j++) {
      if (_texts[j].isEmpty || fs[j].invalid(_texts[j])) return;
    }
    // AM falls back to the edited field's value for all; each field's own is meant.
    widget.onChange([
      for (var j = 0; j < fs.length; j++)
        double.tryParse(_texts[j]) ?? fs[j].value,
    ]);
  }

  // shortcut: the caret always sits at the end; AM's fields also take a tap inside the text
  // to move it. Upgrade if editing mid-number is missed.
  void _key(String s) {
    final i = _focus;
    if (i == null) return;
    final base = _all ? '' : _texts[i];
    _all = false;
    _edit(i, base + s);
  }

  void _backspace() {
    final i = _focus;
    if (i == null) return;
    final t = _texts[i];
    final next = _all || t.isEmpty ? '' : t.substring(0, t.length - 1);
    _all = false;
    if (next == t) return setState(() {});
    _set(i, next);
  }

  /// Done (DU:122-155): fixes empty or out-of-range fields, then closes.
  void _done() {
    final fs = widget.fields;
    for (var j = 0; j < fs.length; j++) {
      if (_texts[j].isEmpty || fs[j].invalid(_texts[j])) {
        _texts[j] = fs[j].clamped(_texts[j]).toString();
        _send();
      }
    }
    _close();
  }

  /// Slides out and leaves 200 ms later (TQ:182-204); a tap outside comes here with no fix-up.
  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _clamp?.cancel();
    _start?.cancel();
    _slide.reverse();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.preview;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: MediaQuery.withNoTextScaling(
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _close,
                  child: p == null || p.height <= 0
                      ? const ColoredBox(color: _scrim)
                      : Column(
                          children: [
                            SizedBox(
                              height: p.top,
                              width: double.infinity,
                              child: const ColoredBox(color: _scrim),
                            ),
                            SizedBox(height: p.height),
                            const Expanded(
                              child: SizedBox(
                                width: double.infinity,
                                child: ColoredBox(color: _scrim),
                              ),
                            ),
                          ],
                        ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: SlideTransition(
                  position: Tween(begin: const Offset(0, 1), end: Offset.zero)
                      .animate(
                        CurvedAnimation(
                          parent: _slide,
                          curve: const Cubic(0.4, 0, 0.2, 1),
                        ),
                      ),
                  child: GestureDetector(
                    onTap: () {},
                    child: Container(
                      height: 247 + bottom,
                      color: AmColors.a10,
                      padding: EdgeInsets.only(bottom: bottom),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Row(
                              children: [
                                for (
                                  var i = 0;
                                  i < widget.fields.length;
                                  i++
                                ) ...[
                                  if (i > 0) const SizedBox(width: 5),
                                  Expanded(child: _field(i)),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 180,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: _keys(),
                            ),
                          ),
                          const SizedBox(height: 7.5),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _field(int i) {
    final f = widget.fields[i];
    final text = _texts[i];
    final focused = _focus == i;
    final bad = f.invalid(text);
    final labelColor = bad ? _r2 : const [_c1, AmColors.w1, _l3a][i % 3];
    final style = TextStyle(fontSize: 16, color: bad ? _r3 : AmColors.w1);
    return Semantics(
      button: true,
      label: '${f.label.isEmpty ? 'Value' : f.label} $text',
      child: GestureDetector(
        onTap: () => _focusOn(i),
        child: Container(
          height: 40,
          padding: const EdgeInsets.all(1),
          decoration: BoxDecoration(
            color: bad ? _r3 : (focused ? _c1 : _s10),
            borderRadius: BorderRadius.circular(4),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: focused ? AmColors.a11 : _s10,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Stack(
              children: [
                if (f.label.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(4),
                    child: Text(
                      f.label,
                      style: TextStyle(fontSize: 10, color: labelColor),
                    ),
                  ),
                Positioned(
                  right: 5,
                  left: 5,
                  bottom: 0,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Flexible(
                        child: text.isEmpty
                            ? Text(
                                f.value.toString(),
                                maxLines: 1,
                                style: style.copyWith(color: _s14),
                              )
                            : DecoratedBox(
                                decoration: BoxDecoration(
                                  color: focused && _all
                                      ? _selection
                                      : Colors.transparent,
                                ),
                                child: Text(text, maxLines: 1, style: style),
                              ),
                      ),
                      if (focused && !_all)
                        Container(width: 1.5, height: 18, color: AmColors.w1),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _keys() {
    Widget key(
      Widget child,
      Color color,
      VoidCallback onTap,
      String label, {
      int flex = 1,
    }) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Material(
          color: color,
          elevation: 2,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onTap,
            child: Semantics(
              button: true,
              label: label,
              child: SizedBox.expand(child: Center(child: child)),
            ),
          ),
        ),
      ),
    );
    Widget digit(String d) => key(
      Text(
        d,
        style: const TextStyle(
          fontSize: 20,
          color: AmColors.w1,
          fontWeight: FontWeight.w500,
        ),
      ),
      _s3,
      () => _key(d),
      d,
    );
    Widget column(List<Widget> keys) => Expanded(child: Column(children: keys));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        column([
          digit('7'),
          digit('4'),
          digit('1'),
          key(
            const AmIcon('ic_plus_minus', height: 24),
            _s13,
            () => _key('-'),
            '+/-',
          ),
        ]),
        const SizedBox(width: 5),
        column([digit('8'), digit('5'), digit('2'), digit('0')]),
        const SizedBox(width: 5),
        column([
          digit('9'),
          digit('6'),
          digit('3'),
          key(
            const Text(
              '.',
              style: TextStyle(
                fontSize: 20,
                color: AmColors.w1,
                fontWeight: FontWeight.w500,
              ),
            ),
            _s13,
            () => _key('.'),
            'Decimal point',
          ),
        ]),
        const SizedBox(width: 5),
        column([
          key(
            const AmIcon('ic_backspace', height: 24),
            _s13,
            _backspace,
            'backspace',
          ),
          key(const AmIcon('ic_done2'), AmColors.a11, _done, 'Done', flex: 3),
        ]),
      ],
    );
  }
}
