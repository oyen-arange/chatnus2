// Blending & Opacity (wGw/dp3, fragment_blending_opacity.xml); re/notes/blending-opacity-spec.md.
import 'package:flutter/material.dart';

import 'am_ui.dart';

/// VqB: the modes the panel offers, by category in nEE order, with their XML id, label and
/// thumbnail. CLIPPING_MASK is not offered.
const amBlendCategories = <(String, List<(String, String, String)>)>[
  ('Normal', [('normal', 'Normal', 'ac_mode_normal')]),
  (
    'Darken',
    [
      ('multiply', 'Multiply', 'ac_mode_multiply'),
      ('darken', 'Darken', 'ac_mode_darken'),
      ('darker-color', 'Darker Color', 'ac_mode_darker_color'),
      ('color-burn', 'Color Burn', 'ac_mode_color_burn'),
      ('linear-burn', 'Linear Burn', 'ac_mode_linear_burn'),
    ],
  ),
  (
    'Lighten',
    [
      ('screen', 'Screen', 'ac_mode_screen'),
      ('lighten', 'Lighten', 'ac_mode_lighten'),
      ('lighter-color', 'Lighter Color', 'ac_mode_lighter_color'),
      ('color-dodge', 'Color Dodge', 'ac_mode_color_dodge'),
      ('linear-dodge', 'Linear Dodge', 'ac_mode_linear_dodge'),
    ],
  ),
  (
    'Contrast',
    [
      ('overlay', 'Overlay', 'ac_mode_overlay'),
      ('soft-light', 'Soft Light', 'ac_mode_soft_light'),
      // shortcut: AM decrypts this id at run time; "hard-light" follows the other ids and the
      // effect's file name. Confirm from an AM project saved with Hard Light.
      ('hard-light', 'Hard Light', 'ac_mode_hard_light'),
      ('soft-overlay', 'Soft Overlay', 'ac_mode_soft_overlay'),
      ('vivid-light', 'Vivid Light', 'ac_mode_vivid_light'),
      ('linear-light', 'Linear Light', 'ac_mode_linear_light'),
      ('pin-light', 'Pin Light', 'ac_mode_pin_light'),
    ],
  ),
  (
    'Difference',
    [
      ('diff', 'Difference', 'ac_mode_diff'),
      ('exclusion', 'Exclusion', 'ac_mode_exclusion'),
      ('subtract', 'Subtract', 'ac_mode_subtract'),
      ('divide', 'Divide', 'ac_mode_divide'),
    ],
  ),
  (
    'Color',
    [
      ('hue', 'Hue', 'ac_mode_hue'),
      ('saturation', 'Saturation', 'ac_mode_saturation'),
      ('color', 'Color', 'ac_mode_color'),
      ('luminance', 'Luminance', 'ac_mode_luminance'),
    ],
  ),
  (
    'Mask',
    [
      ('mask', 'Mask', 'ac_mode_mask'),
      ('exclude', 'Exclude', 'ac_mode_exclude'),
    ],
  ),
];

/// The category index holding [mode], or null for a mode the panel does not offer.
int? amBlendCategoryOf(String mode) {
  for (final (i, (_, modes)) in amBlendCategories.indexed) {
    if (modes.any((m) => m.$1 == mode)) return i;
  }
  return null;
}

/// opacityValue's text (dp3.Q): "%.0f%%", left-padded to 4 characters with figure spaces.
String amOpacityText(double opacity) =>
    '${(opacity * 100).round()}%'.padLeft(4, ' ');

/// opacitySlider: a framework SeekBar (Widget.Material.SeekBar under AppCompat Light) with
/// max 512. Track 2 dp and thumb 12 dp in colorAccent, 16 dp padding on each side, as
/// measured on the phone.
class AmSeekBar extends StatelessWidget {
  const AmSeekBar({
    super.key,
    required this.progress,
    required this.onChanged,
    this.onStart,
    this.onEnd,
    this.max = 512,
  });

  final int progress, max;
  final ValueChanged<int> onChanged;
  final VoidCallback? onStart, onEnd;

  static const _pad = 16.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      // AbsSeekBar.trackTouchEvent: the progress under the finger, rounded.
      void at(double x) {
        final w = c.maxWidth - 2 * _pad;
        if (w <= 0) return;
        final p = ((x - _pad) / w * max).round().clamp(0, max);
        if (p != progress) onChanged(p);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) {
          onStart?.call();
          at(d.localPosition.dx);
        },
        onHorizontalDragUpdate: (d) => at(d.localPosition.dx),
        onHorizontalDragEnd: (_) => onEnd?.call(),
        onHorizontalDragCancel: () => onEnd?.call(),
        onTapUp: (d) {
          onStart?.call();
          at(d.localPosition.dx);
          onEnd?.call();
        },
        child: CustomPaint(
          size: Size.infinite,
          painter: _SeekBarPainter(progress / max),
        ),
      );
    },
  );
}

class _SeekBarPainter extends CustomPainter {
  _SeekBarPainter(this.f);
  final double f;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = AmSeekBar._pad;
    final y = size.height / 2, x = pad + (size.width - 2 * pad) * f;
    // shortcut: the unfilled track is seekbar_track_material's colorControlNormal (#8a000000)
    // at 30%, read from the framework, not measured; check it at an opacity under 100%.
    canvas
      ..drawRect(
        Rect.fromLTRB(pad, y - 1, size.width - pad, y + 1),
        Paint()..color = const Color(0x29000000),
      )
      ..drawRect(
        Rect.fromLTRB(pad, y - 1, x, y + 1),
        Paint()..color = AmColors.accentMed,
      )
      ..drawCircle(Offset(x, y), 6, Paint()..color = AmColors.accentMed);
  }

  @override
  bool shouldRepaint(_SeekBarPainter old) => old.f != f;
}

/// blendModes: one card per category (blend_mode_category.xml). Normal is a single line; the
/// others open a strip of thumbnails (blend_mode.xml). The card of the current mode starts
/// open, one card is open at a time, and opening one jumps it to the top of the list.
// shortcut: as decompiled, AM may leave the first card drawn open when a second opens
// (spec open question 2); here only one is ever open.
class AmBlendModeList extends StatefulWidget {
  const AmBlendModeList({
    super.key,
    required this.mode,
    required this.onPick,
    required this.textScaler,
  });

  final String mode;
  final ValueChanged<String> onPick;

  /// The phone's font scale: the card texts have no size, so they take the theme's 14 sp.
  final TextScaler textScaler;

  @override
  State<AmBlendModeList> createState() => _AmBlendModeListState();
}

class _AmBlendModeListState extends State<AmBlendModeList> {
  late int? _open = amBlendCategoryOf(widget.mode);
  final _scroll = ScrollController();
  final _cards = List.generate(amBlendCategories.length, (_) => GlobalKey());

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _tapHeader(int i) {
    if (i == 0) {
      if (widget.mode != 'normal') widget.onPick('normal');
      return;
    }
    if (_open == i) {
      setState(() => _open = null);
      return;
    }
    setState(() => _open = i);
    // dp3.Hw: scrollToPositionWithOffset(position, 0), or list_panel_item_height minus
    // list_panel_padding for the last card.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final card = _cards[i].currentContext?.findRenderObject() as RenderBox?;
      final list = context.findRenderObject() as RenderBox?;
      if (card == null || list == null || !_scroll.hasClients) return;
      final top = card.localToGlobal(Offset.zero, ancestor: list).dy;
      final offset = i == amBlendCategories.length - 1 ? 37 - 6.5 : 0.0;
      final p = _scroll.position;
      _scroll.jumpTo(
        (p.pixels + top - offset).clamp(p.minScrollExtent, p.maxScrollExtent),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final current = amBlendCategoryOf(widget.mode);
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: 6.5),
      children: [
        for (final (i, (name, modes)) in amBlendCategories.indexed)
          Container(
            key: _cards[i],
            margin: const EdgeInsets.fromLTRB(6.5, 6.5, 6.5, 0),
            decoration: BoxDecoration(
              color: _open == i && i != 0
                  ? AmColors.s9
                  : const Color(0xff262a3c),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Column(
              children: [
                _header(i, name, current == i ? modes : null),
                if (_open == i && i != 0)
                  _FadeIn(
                    child: SizedBox(
                      height: 80,
                      // A pick rebinds every card with a new layout manager, so strips start
                      // over from the left (spec open question 3).
                      child: ListView(
                        key: ValueKey(widget.mode),
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (final m in modes)
                            _ModeItem(
                              label: m.$2,
                              thumb: m.$3,
                              selected: m.$1 == widget.mode,
                              onTap: () {
                                if (m.$1 != widget.mode) widget.onPick(m.$1);
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// categoryHeader: 37 dp, paddings 3 and 4 dp; the expand icon (not on Normal), the name,
  /// and on the current mode's card its label in Y1 and the check.
  Widget _header(int i, String name, List<(String, String, String)>? modes) {
    final size = widget.textScaler.scale(14);
    final label = modes?.firstWhere((m) => m.$1 == widget.mode).$2;
    return Semantics(
      button: true,
      expanded: i == 0 ? null : _open == i,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _tapHeader(i),
        child: SizedBox(
          height: 37,
          child: Padding(
            padding: const EdgeInsets.only(left: 3, right: 4),
            child: Row(
              children: [
                if (i != 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Opacity(
                      opacity: 0.3,
                      child: RotatedBox(
                        quarterTurns: _open == i ? 1 : 0,
                        child: const AmIcon(
                          'ac_ic_expandable',
                          color: AmColors.w1,
                          width: 18,
                          height: 18,
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6, right: 4),
                    child: Text(
                      name,
                      maxLines: 1,
                      style: TextStyle(color: AmColors.w1, fontSize: size),
                    ),
                  ),
                ),
                if (label != null) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      label,
                      style: TextStyle(color: AmColors.y1, fontSize: size),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: AmIcon(
                      'ic_check_circle_white_24dp',
                      color: AmColors.y1,
                      width: 24,
                      height: 24,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// blend_mode.xml: a 60x80 dp cell, the 45 dp thumbnail with corners of a sixth of its side,
/// under it the name at 11 dp in W1 at 30%. The current mode gets ac_selectable_fg: a 2.5 dp
/// accent outline (radius 5 dp) and ac_ic_current_sel in the middle.
class _ModeItem extends StatelessWidget {
  const _ModeItem({
    required this.label,
    required this.thumb,
    required this.selected,
    required this.onTap,
  });

  final String label, thumb;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 60,
        height: 80,
        child: Column(
          children: [
            SizedBox.square(
              dimension: 45,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(7.5),
                    child: Image.asset(
                      'assets/am/icons/$thumb.webp',
                      fit: BoxFit.contain,
                    ),
                  ),
                  if (selected) ...[
                    Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: AmColors.accent, width: 2.5),
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                    const Center(
                      child: AmIcon('ac_ic_current_sel', width: 20, height: 20),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: Text(
                label,
                // shortcut: one line, as AM's narrower system font fits "Darker Color" in
                // the 60 dp cell; CatsLoveCut's text runs about 3% wider (cause not found).
                softWrap: false,
                overflow: TextOverflow.visible,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0x4cffffff), fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// animateLayoutChanges: the framework's LayoutTransition fades an appearing view in over
/// 300 ms after a 300 ms delay.
// shortcut: timing from LayoutTransition's defaults, not measured; hiding is instant here.
class _FadeIn extends StatefulWidget {
  const _FadeIn({required this.child});
  final Widget child;

  @override
  State<_FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<_FadeIn> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  )..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: CurvedAnimation(parent: _c, curve: const Interval(0.5, 1)),
    child: widget.child,
  );
}
