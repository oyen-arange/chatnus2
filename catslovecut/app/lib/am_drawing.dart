// AM's Edit Drawing (wGw/z with fragment_drawing, its top bar wGw/X8): the bar, the panel and
// the stroke width table. Spec: re/notes/freehand-spec.md.
import 'package:flutter/material.dart';

import 'am_editor_bars.dart';
import 'am_ui.dart';

/// progressToWidthTable (z:456): the slider's 42 stops.
const amStrokeWidths = <double>[
  1,
  2,
  3,
  4,
  5,
  6,
  7,
  8,
  9,
  10,
  11,
  12,
  13,
  14,
  15,
  16,
  17,
  18,
  19,
  20,
  22,
  24,
  26,
  28,
  30, //
  33, 36, 40, 45, 50, 60, 70, 80, 90, 100, 120, 140, 160, 180, 200, 250, 300,
];

/// KX: the highest stop not above [width].
int amStrokeStop(double width) {
  var i = 0;
  while (i + 1 < amStrokeWidths.length && amStrokeWidths[i + 1] <= width) {
    i++;
  }
  return i;
}

/// DrawingTool, top to bottom as the panel lists them.
const amDrawingTools = [
  ('pen', 'ic_pen', 'Pen'),
  ('brush', 'ic_brush', 'Brush'),
  ('fill', 'ic_fill', 'Fill'),
  ('eraser', 'ic_eraser', 'Eraser'),
];

/// fragment_drawing_actionbar: back and the title "Drawing". Its overflow button is GONE in AM.
class AmDrawingBar extends StatelessWidget {
  const AmDrawingBar({
    super.key,
    required this.onBack,
    this.titleScaler = TextScaler.noScaling,
  });

  final VoidCallback onBack;
  final TextScaler titleScaler;

  @override
  Widget build(BuildContext context) => Container(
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
            'Drawing',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textScaler: titleScaler,
            style: const TextStyle(fontSize: 14, color: AmColors.w1),
          ),
        ),
      ],
    ),
  );
}

/// fragment_drawing: the width row and [colorPicker] on the left, the four tools on the right.
class AmDrawingPanel extends StatelessWidget {
  const AmDrawingPanel({
    super.key,
    this.height = 200,
    required this.tool,
    required this.width,
    required this.colorPicker,
    required this.onTool,
    required this.onWidth,
  });

  /// 200 dp under a phone's timeline; a desk's inspector gives its whole height.
  final double height;

  final String tool;
  final double width;
  final Widget colorPicker;
  final ValueChanged<String> onTool;
  final ValueChanged<double> onWidth;

  @override
  Widget build(BuildContext context) {
    // selectable_light_icon_bg: activated = A11 rounded 5 dp, inset 4 dp; tint Y1, else W1.
    Widget toolButton((String, String, String) t) {
      final on = t.$1 == tool;
      return Tooltip(
        message: t.$3,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTool(t.$1),
          child: Container(
            margin: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: on ? AmColors.a11 : null,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Center(
              child: AmIcon(t.$2, color: on ? AmColors.y1 : AmColors.w1),
            ),
          ),
        ),
      );
    }

    return Container(
      height: height,
      color: AmColors.a9,
      child: Row(
        children: [
          Expanded(
            child: Column(
              children: [
                // Measured on the phone: the width row's middle sits 30.5 dp below the panel top.
                Container(
                  height: 40,
                  margin: const EdgeInsets.only(top: 10.5),
                  child: Row(
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(left: 8),
                        child: AmIcon('ic_handdrawing_size'),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderThemeData(
                            // SeekBar as AM draws it: 2 dp square track 16 dp in from each end.
                            trackHeight: 2,
                            trackShape: const RectangularSliderTrackShape(),
                            activeTrackColor: AmColors.accentMed,
                            inactiveTrackColor: const Color(0xff1b1e2a),
                            thumbColor: AmColors.w1,
                            overlayColor: Colors.transparent,
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 16,
                            ),
                            tickMarkShape: SliderTickMarkShape.noTickMark,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                              elevation: 0,
                              pressedElevation: 0,
                            ),
                          ),
                          child: Slider(
                            value: amStrokeStop(width).toDouble(),
                            max: amStrokeWidths.length - 1,
                            divisions: amStrokeWidths.length - 1,
                            onChanged: (v) =>
                                onWidth(amStrokeWidths[v.round()]),
                          ),
                        ),
                      ),
                      // strokeWidthValue: 35x22 dp, S10 rounded 3.75 dp, accent text.
                      Container(
                        width: 35,
                        height: 22,
                        margin: const EdgeInsets.only(right: 8),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0xff262a3c),
                          borderRadius: BorderRadius.circular(3.75),
                        ),
                        child: Text(
                          '${width.toInt()}',
                          style: const TextStyle(
                            fontSize: 14,
                            color: AmColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: colorPicker,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const VerticalDivider(
            width: 0.7,
            thickness: 0.7,
            color: AmColors.a11,
          ),
          SizedBox(
            width: 60,
            child: Column(
              children: [
                for (final t in amDrawingTools) Expanded(child: toolButton(t)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
