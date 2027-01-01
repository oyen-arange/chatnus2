// AM's text editor (activity_text_element.xml): a bar with back, alignment, font, size, color and
// OK over a text field. It pops the edited text, or null on back.
import 'package:flutter/material.dart';

import 'am_editor_bars.dart';
import 'am_font_browser.dart';
import 'am_fonts.dart';
import 'am_ui.dart';

typedef TextStyleValues = ({
  String content,
  double size,
  String align,
  List<double> color,
  String font,
});

/// [askNumber] and [askColor] are the editor's own dialogs; [font] is the layer's font id.
Future<TextStyleValues?> showTextEditor(
  BuildContext context, {
  required TextStyleValues start,
  required String font,
  required Future<double?> Function(String label, double value) askNumber,
  required Future<List<double>?> Function(List<double> color) askColor,
}) => Navigator.of(context).push(
  MaterialPageRoute(
    builder: (_) => _TextEditor(start, font, askNumber, askColor),
  ),
);

class _TextEditor extends StatefulWidget {
  const _TextEditor(this.start, this.font, this.askNumber, this.askColor);
  final TextStyleValues start;
  final String font;
  final Future<double?> Function(String, double) askNumber;
  final Future<List<double>?> Function(List<double>) askColor;

  @override
  State<_TextEditor> createState() => _TextEditorState();
}

class _TextEditorState extends State<_TextEditor> {
  late final _text = TextEditingController(text: widget.start.content);
  late double _size = widget.start.size;
  late String _align = widget.start.align;
  late List<double> _color = widget.start.color;
  late String _font = widget.font;
  bool _fontsOpen = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  // AM's align button steps left, center, right.
  static const _next = {'left': 'center', 'center': 'right', 'right': 'left'};

  @override
  Widget build(BuildContext context) {
    final [r, g, b, a] = _color.length == 4 ? _color : [1.0, 1.0, 1.0, 1.0];
    const text = TextStyle(color: AmColors.w1);
    return Scaffold(
      backgroundColor: AmColors.a10,
      body: SafeArea(
        child: Column(
          children: [
            Container(
              height: 48,
              color: AmColors.a9,
              child: Row(
                children: [
                  AmIconButton(
                    icon: 'ac_ic_back',
                    tooltip: 'Back',
                    width: 48,
                    color: AmColors.w1,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  AmIconButton(
                    icon: switch (_align) {
                      'center' => 'ac_ic_textalign_center',
                      'right' => 'ac_ic_textalign_right',
                      _ => 'ac_ic_textalign_left',
                    },
                    tooltip: 'Align $_align',
                    width: 48,
                    color: AmColors.w1,
                    onPressed: () => setState(() => _align = _next[_align]!),
                  ),
                  // fontSpinner: the font's name drawn in that font; a tap opens the font strip.
                  Expanded(
                    child: Tooltip(
                      message: 'Font',
                      child: InkWell(
                        onTap: () => setState(() => _fontsOpen = !_fontsOpen),
                        child: Row(
                          children: [
                            Expanded(child: FontName(_font, size: 16)),
                            AmIcon(
                              _fontsOpen
                                  ? 'ac_dropdown_indicator_solid_up'
                                  : 'ac_dropdown_indicator_solid',
                              color: _fontsOpen ? AmColors.y1 : AmColors.w1,
                            ),
                            const SizedBox(width: 6),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: 'Text size',
                    child: InkWell(
                      onTap: () async {
                        final s = await widget.askNumber('Text size', _size);
                        if (s != null && s > 0) setState(() => _size = s);
                      },
                      child: SizedBox(
                        width: 56,
                        height: 48,
                        child: Center(
                          child: Text(
                            _size.toStringAsFixed(
                              _size == _size.roundToDouble() ? 0 : 1,
                            ),
                            style: text,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: 'Text color',
                    child: InkWell(
                      onTap: () async {
                        final c = await widget.askColor(_color);
                        if (c != null) setState(() => _color = c);
                      },
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: Color.from(
                                alpha: a,
                                red: r,
                                green: g,
                                blue: b,
                              ),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: AmColors.w1),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  AmIconButton(
                    icon: 'ac_ic_ok_accept_checkmark',
                    tooltip: 'OK',
                    width: 48,
                    color: AmColors.y1,
                    onPressed: () => Navigator.of(context).pop((
                      content: _text.text,
                      size: _size,
                      align: _align,
                      color: _color,
                      font: _font,
                    )),
                  ),
                ],
              ),
            ),
            if (_fontsOpen)
              FontStrip(
                current: _font,
                onPick: (id) {
                  setState(() => _font = id);
                  FontPrefs.used(id);
                },
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  controller: _text,
                  autofocus: true,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  textAlign: switch (_align) {
                    'center' => TextAlign.center,
                    'right' => TextAlign.right,
                    _ => TextAlign.left,
                  },
                  style: const TextStyle(fontSize: 18, color: AmColors.w1),
                  decoration: const InputDecoration(
                    hintText: 'Enter your text here.',
                    hintStyle: TextStyle(color: AmColors.d2),
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
