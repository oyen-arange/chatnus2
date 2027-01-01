// AM's play bar copy and paste menu (com.alightcreative.widget.z7U), with its Paste Style page.
// Sizes and colors: re/notes/playbar-addpopup-spec.md section 1.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'am_ui.dart';

/// One row: icon, label, an optional small second line, and its action (null = disabled, its
/// text at alpha 0.25 and the tap ignored). [onSubPage] puts AM's chevron at the end.
class AmMenuItem {
  const AmMenuItem(
    this.icon,
    this.label, {
    this.sub,
    this.onTap,
    this.onSubPage,
    this.divider = false,
  });

  /// Null for AM's text-only rows (the layer menu).
  final String? icon;
  final String label;

  /// A 1 dp #55000000 line over the row (AlightMenu.S).
  final bool divider;
  final String? sub;
  final VoidCallback? onTap;
  final bool Function()? onSubPage;
}

/// The Paste Style parts in AM's button order (Br.java), with their icons and the title the
/// page shows when one is switched on.
const pasteStyleParts = [
  ('color_fill', 'ac_ic_colorfill', 'Paste Color & Fill'),
  ('border_shadow', 'ac_ic_bordersh', 'Paste Border & Shadow'),
  ('blending_opacity', 'ac_ic_blendop', 'Paste Blending & Opacity'),
  ('transform', 'ac_ic_movetransform', 'Paste Move & Transform'),
  ('text', 'ac_edit_text', 'Paste Text Style'),
  ('volume', 'ac_ic_audio', 'Paste Volume'),
  ('effects', 'ac_ic_effects', 'Paste Effects'),
  ('speed', 'ac_ic_speed', 'Paste Speed'),
];

/// Which parts are switched on; kept between menus as AM's static enum keeps them.
final pasteStyleChecked = {for (final p in pasteStyleParts) p.$1: true};

/// The parts a copied layer of [kind] has (ik:812-838): audio has volume, the rest text.
Set<String> pasteStyleEnabled(String kind) => switch (kind) {
  'audio' => {'volume', 'speed', 'effects'},
  'camera' || 'null' => {'transform', 'speed'},
  _ => {
    'color_fill',
    if (kind == 'shape' || kind == 'text' || kind == 'drawing') 'border_shadow',
    'blending_opacity',
    'transform',
    if (kind == 'text') 'text',
    'effects',
    'speed',
  },
};

/// Opens the menu under [anchor] (showAsDropDown: below it, pushed left to stay on screen, or
/// above when there is no room). [pasteKind] is the copied layer's kind when Paste Style
/// applies; [onPasteStyle] gets the parts picked on its page.
Future<void> showAmMenu(
  BuildContext anchor,
  List<AmMenuItem> items, {
  String? pasteKind,
  void Function(Set<String> parts)? onPasteStyle,
  Widget Function(VoidCallback close)? footer,
}) {
  final box = anchor.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(Offset.zero) & box.size;
  return showDialog<void>(
    context: anchor,
    barrierColor: Colors.transparent,
    builder: (context) {
      final screen = MediaQuery.sizeOf(context);
      const width = 250.0;
      final height = 40.0 * (items.length + (footer == null ? 0 : 1));
      final left = at.left
          .clamp(0.0, math.max(0.0, screen.width - width))
          .toDouble();
      final below = at.bottom + height <= screen.height;
      return Stack(
        children: [
          Positioned(
            left: left,
            top: below ? at.bottom : math.max(0.0, at.top - height),
            width: width,
            child: _AmMenu(
              footer: footer,
              items: items,
              pasteKind: pasteKind,
              onPasteStyle: onPasteStyle,
            ),
          ),
        ],
      );
    },
  );
}

class _AmMenu extends StatefulWidget {
  const _AmMenu({
    required this.items,
    this.pasteKind,
    this.onPasteStyle,
    this.footer,
  });

  final List<AmMenuItem> items;
  final Widget Function(VoidCallback close)? footer;
  final String? pasteKind;
  final void Function(Set<String> parts)? onPasteStyle;

  @override
  State<_AmMenu> createState() => _AmMenuState();
}

class _AmMenuState extends State<_AmMenu> with SingleTickerProviderStateMixin {
  // z7U.yDS: the page slides in from half the width with an overshoot (250 ms); back slides
  // it out with an accelerate curve and a fade (200 ms).
  late final _page = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
    reverseDuration: const Duration(milliseconds: 200),
  );
  String _title = 'Paste Style';
  double _titleAlpha = 1;
  Timer? _titleTimer;

  @override
  void dispose() {
    _page.dispose();
    _titleTimer?.cancel();
    super.dispose();
  }

  Widget _row(AmMenuItem it) {
    final enabled = it.onTap != null;
    final text = Colors.white.withValues(alpha: enabled ? 1 : 0.25);
    return SizedBox(
      height: 40,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          // selectable_s9_a11: a flat A11 while pressed, no ripple.
          splashFactory: NoSplash.splashFactory,
          highlightColor: AmColors.a11,
          onTap: enabled
              ? () {
                  Navigator.of(context).pop();
                  it.onTap!();
                }
              : null,
          child: Row(
            children: [
              if (it.icon case final icon?) ...[
                const SizedBox(width: 14),
                SizedBox(width: 26, height: 40, child: AmIcon(icon)),
              ],
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        it.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: text),
                      ),
                      if (it.sub case final sub?)
                        Text(sub, style: TextStyle(fontSize: 8, color: text)),
                    ],
                  ),
                ),
              ),
              if (it.onSubPage != null)
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: SizedBox.square(
                    dimension: 28,
                    child: InkResponse(
                      onTap: enabled
                          ? () {
                              if (it.onSubPage!()) _page.forward();
                            }
                          : null,
                      child: Center(
                        child: Opacity(
                          opacity: enabled ? 1 : 0.25,
                          child: const AmIcon('ic_export_arrow_right'),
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

  Widget _pastePage(double height) {
    final kind = widget.pasteKind;
    final enabled = kind == null ? <String>{} : pasteStyleEnabled(kind);
    // Row 2 shows Edit Text or Volume, whichever the copied layer has (z7U:1026).
    final volume = kind == 'audio';
    Widget button(String part, String icon, String title) {
      final on = enabled.contains(part);
      final checked = on && pasteStyleChecked[part]!;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1),
          child: SizedBox(
            height: 58,
            child: Material(
              color: on ? AmColors.s8 : const Color(0xff2c3046),
              borderRadius: BorderRadius.circular(4),
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                highlightColor: AmColors.a11,
                onTap: on
                    ? () => setState(() {
                        pasteStyleChecked[part] = !checked;
                        if (!checked) _flash(title);
                      })
                    : null,
                child: Center(
                  child: AmIcon(
                    icon,
                    color: !on
                        ? AmColors.s1
                        : checked
                        ? AmColors.y1
                        : AmColors.w1,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final parts = {for (final p in pasteStyleParts) p.$1: p};
    Widget b(String key) =>
        button(parts[key]!.$1, parts[key]!.$2, parts[key]!.$3);
    return Container(
      height: math.max(height, 200),
      decoration: BoxDecoration(
        color: AmColors.s9,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          SizedBox(
            height: 36,
            child: Row(
              children: [
                const SizedBox(width: 3),
                SizedBox(
                  width: 40,
                  height: 30,
                  child: IconButton(
                    tooltip: 'Back',
                    padding: EdgeInsets.zero,
                    onPressed: () => _page.reverse(),
                    icon: const AmIcon('ac_ic_back'),
                  ),
                ),
                Expanded(
                  child: Opacity(
                    opacity: _titleAlpha,
                    child: Text(
                      _title,
                      maxLines: 1,
                      style: const TextStyle(fontSize: 17, color: AmColors.w1),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                b('color_fill'),
                b('border_shadow'),
                b('blending_opacity'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                b('transform'),
                b(volume ? 'volume' : 'text'),
                b('effects'),
                b('speed'),
              ],
            ),
          ),
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(foregroundColor: AmColors.w1),
                child: const Text('CANCEL'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onPasteStyle?.call({
                    for (final p in enabled)
                      if (pasteStyleChecked[p]!) p,
                  });
                },
                style: TextButton.styleFrom(foregroundColor: AmColors.w1),
                child: const Text('PASTE'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The title names the part just switched on, then fades back to "Paste Style" (1000 ms).
  void _flash(String title) {
    _titleTimer?.cancel();
    _title = title;
    _titleAlpha = 1;
    _titleTimer = Timer(const Duration(milliseconds: 50), () {
      if (mounted) setState(() => _titleAlpha = 0);
      _titleTimer = Timer(const Duration(milliseconds: 1000), () {
        if (mounted) {
          setState(() {
            _title = 'Paste Style';
            _titleAlpha = 1;
          });
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final list = Container(
      decoration: BoxDecoration(
        color: AmColors.s9,
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final it in widget.items) ...[
            if (it.divider)
              Container(height: 1, color: const Color(0x55000000)),
            _row(it),
          ],
          if (widget.footer case final f?) ...[
            Container(height: 1, color: const Color(0x55000000)),
            SizedBox(height: 40, child: f(() => Navigator.of(context).pop())),
          ],
        ],
      ),
    );
    return Material(
      type: MaterialType.transparency,
      child: AnimatedBuilder(
        animation: _page,
        builder: (context, _) {
          final t = _page.value;
          return Stack(
            children: [
              list,
              if (t > 0)
                Positioned.fill(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    maxHeight: double.infinity,
                    child: Opacity(
                      opacity: _page.status == AnimationStatus.reverse ? t : 1,
                      child: Transform.translate(
                        offset: Offset(
                          125 *
                              (1 -
                                  (_page.status == AnimationStatus.reverse
                                      ? Curves.easeIn.transform(t)
                                      : Curves.easeOutBack.transform(t))),
                          0,
                        ),
                        child: _pastePage(40.0 * widget.items.length),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// AM's color tags (ElementTag): XML id and gradient start and end; null is NONE.
const amTags = <(String?, Color, Color)>[
  (null, Color(0x00000000), Color(0x00000000)),
  ('+ruby', Color(0xffff1d00), Color(0xffef4f1b)),
  ('+red', Color(0xffee4767), Color(0xffba2d42)),
  ('+orange', Color(0xfffaa261), Color(0xffd66d32)),
  ('+yellow', Color(0xfffad961), Color(0xfffff9a1)),
  ('+green', Color(0xff52ccbc), Color(0xff90f7ec)),
  ('+blue', Color(0xff46a7ee), Color(0xff52c8f6)),
  ('+darkblue', Color(0xff1d6bd6), Color(0xff0e579c)),
  ('+purple', Color(0xff9621f0), Color(0xffcb6fda)),
  ('+magenta', Color(0xffd500ff), Color(0xffc817a5)),
  ('+gray', Color(0xfff0f0f0), Color(0xffa9a9a9)),
  ('+black', Color(0xff595959), Color(0xff242424)),
];

/// The start color of [tag], or null for none.
Color? amTagColor(String? tag) {
  for (final (id, start, _) in amTags) {
    if (id != null && id == tag) return start;
  }
  return null;
}

/// uKQ.MZX: the layer menu's tag row, 34 x 40 dp cells scrolling sideways, the current one
/// framed in white.
class AmTagRow extends StatelessWidget {
  const AmTagRow({super.key, required this.current, required this.onPick});

  final String? current;
  final ValueChanged<String?> onPick;

  @override
  Widget build(BuildContext context) => ListView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    children: [
      for (final (id, start, end) in amTags)
        Tooltip(
          message: id == null ? 'No tag' : id.substring(1),
          child: InkWell(
            onTap: () => onPick(id),
            child: SizedBox(
              width: 34,
              height: 40,
              child: Center(
                child: Container(
                  width: 24,
                  height: 25,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    color: id == null ? const Color(0xff8c8e93) : null,
                    gradient: id == null
                        ? null
                        : LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [start, end],
                          ),
                    border: id == current
                        ? Border.all(color: AmColors.w1, width: 2)
                        : null,
                  ),
                  child: id == null
                      ? const Icon(Icons.close, size: 18, color: AmColors.w1)
                      : null,
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
