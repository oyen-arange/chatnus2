import 'package:flutter/material.dart';

import 'am_settings.dart';
import 'am_ui.dart';

/// AM's Effects panel content (EffectsFragment, fragment_effects.xml): the layer's effects as
/// effect_list_item rows, then the effect_list_add row. Opening an effect hides the list and
/// shows effectSettingsHolder instead, which grows out of the tapped row over 200 ms (RS.Ea);
/// a tap on its header shrinks it back (RS.wo).
class AmEffectsPanel extends StatefulWidget {
  const AmEffectsPanel({
    super.key,
    required this.names,
    required this.hidden,
    required this.open,
    required this.openName,
    required this.body,
    required this.onOpen,
    required this.onClose,
    required this.onAdd,
    required this.onToggle,
    required this.onSwipe,
    required this.onMove,
    required this.onMenu,
    required this.onTrash,
  });

  /// Each effect's row name (with its suffix) and whether it is hidden, in list order.
  final List<String> names;
  final List<bool> hidden;

  /// The open effect, its header name (no suffix) and its parameter rows.
  final int? open;
  final String openName;
  final Widget body;

  final ValueChanged<int> onOpen, onToggle, onSwipe;

  /// The header was tapped: the effect closes at once and the holder shrinks after.
  final VoidCallback onClose, onAdd, onTrash;
  final void Function(int from, int to) onMove;

  /// The ⋮ button, as the menu's anchor.
  final ValueChanged<BuildContext> onMenu;

  @override
  State<AmEffectsPanel> createState() => AmEffectsPanelState();
}

class AmEffectsPanelState extends State<AmEffectsPanel>
    with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  final _list = GlobalKey(), _rows = <int, GlobalKey>{};

  /// The effect the holder shows, kept while it shrinks; its name and rows then too.
  int? _shown;
  String _name = '';
  Widget _body = const SizedBox();

  /// The tapped row's top over the list, which the header starts from.
  double _rowTop = 0;
  bool _closing = false;

  /// A row swiped away, gone until the list changes (Dismissible needs it out at once).
  int? _swiped;

  // list_panel_padding 6.5 dp, which Android rounds to whole pixels: 20 px at dpr 3.
  // shortcut: the rounding is for this phone's density; read it from MediaQuery if others differ.
  static const _pad = 20 / 3, _rowH = 37.0;

  @override
  void initState() {
    super.initState();
    if (widget.open != null) _openAt(widget.open!, animate: false);
  }

  @override
  void didUpdateWidget(AmEffectsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.names.length != widget.names.length) _swiped = null;
    final open = widget.open;
    if (open != null && open != _shown) {
      _openAt(open, animate: true);
    } else if (open == null && _shown != null && !_closing) {
      // RS.Su and the trash: gone at once, with no animation.
      _anim.value = 0;
      _shown = null;
    }
    if (open != null) {
      _name = widget.openName;
      _body = widget.body;
    }
  }

  void _openAt(int i, {required bool animate}) {
    _shown = i;
    _closing = false;
    _name = widget.openName;
    _body = widget.body;
    final row = _rows[i]?.currentContext?.findRenderObject() as RenderBox?;
    final list = _list.currentContext?.findRenderObject() as RenderBox?;
    _rowTop = row != null && list != null && row.attached && list.attached
        ? row.localToGlobal(Offset.zero, ancestor: list).dy
        : _pad;
    if (animate) {
      _anim.forward(from: 0);
    } else {
      _anim.value = 1;
    }
  }

  /// RS.wo: the effect closes now and the holder shrinks back into its row.
  void close() {
    if (_shown == null || _closing) return;
    _closing = true;
    widget.onClose();
    _anim.reverse().whenComplete(() {
      if (!mounted) return;
      setState(() {
        _shown = null;
        _closing = false;
      });
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  /// A name that wraps but is cut by the 37 dp row; a single line sits in the middle.
  static Widget _name37(String text) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: _rowH),
    child: SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      child: Text(
        text,
        // shortcut: no textSize in AM, so the theme's; 16 dp = 14 sp at this phone's 1.15
        // font scale, to be measured against AM.
        style: const TextStyle(color: AmColors.w1, fontSize: 16),
      ),
    ),
  );

  Widget _row(int i) {
    final hidden = widget.hidden[i];
    return Container(
      key: _rows.putIfAbsent(i, GlobalKey.new),
      height: _rowH,
      margin: const EdgeInsets.fromLTRB(_pad, _pad, _pad, 0),
      padding: const EdgeInsets.only(left: 3, right: 4),
      // round_rect5dp_nor_s9_pre_s9: a press changes nothing.
      decoration: BoxDecoration(
        color: AmColors.s9,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        children: [
          const SizedBox(width: 8),
          const Opacity(
            opacity: 0.3,
            child: AmIcon(
              'ac_ic_expandable',
              color: AmColors.w1,
              width: 18,
              height: 18,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(child: _name37(widget.names[i])),
          const SizedBox(width: 4),
          // effectVisibility: 32 dp wide, its 27 dp drawable fitted between 7 dp paddings.
          Semantics(
            button: true,
            label: hidden ? 'Show effect' : 'Hide effect',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onToggle(i),
              child: SizedBox(
                width: 32,
                height: _rowH,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: AmIcon(hidden ? 'ic_visibility_off' : 'ic_visibility'),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          const AmIcon('ac_grip'),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  Widget _addRow() => Padding(
    padding: const EdgeInsets.all(_pad),
    // panel_list_item_add_bg: S10, S9 while pressed.
    child: Material(
      color: amS10,
      borderRadius: BorderRadius.circular(5),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onAdd,
        highlightColor: AmColors.s9,
        splashColor: Colors.transparent,
        child: const SizedBox(
          height: _rowH,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AmIcon('ic_ac_add_mini'),
              SizedBox(width: 6.5),
              Text(
                'Add Effect',
                style: TextStyle(color: AmColors.w1, fontSize: 16),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _list0() => ReorderableListView(
    key: _list,
    padding: EdgeInsets.zero,
    buildDefaultDragHandles: false,
    // RS.E: the drop is one move; the add row cannot be passed (kW.onItemMove).
    onReorderItem: widget.onMove,
    footer: _addRow(),
    children: [
      for (var i = 0; i < widget.names.length; i++)
        if (i != _swiped)
          // A long press anywhere drags (ItemTouchHelper); a swipe left deletes at once.
          ReorderableDelayedDragStartListener(
            key: ValueKey('fx$i'),
            index: i,
            child: Dismissible(
              key: ValueKey('fx$i${widget.names[i]}'),
              direction: DismissDirection.endToStart,
              onDismissed: (_) {
                setState(() => _swiped = i);
                widget.onSwipe(i);
              },
              child: GestureDetector(
                onTap: () => widget.onOpen(i),
                child: _row(i),
              ),
            ),
          ),
    ],
  );

  Widget _holder() => Padding(
    padding: const EdgeInsets.all(_pad),
    child: Column(
      children: [
        // effectSettingsHeader: a tap anywhere but ⋮ and the trash closes the effect.
        GestureDetector(
          onTap: close,
          child: Container(
            height: _rowH,
            padding: const EdgeInsets.only(left: 3, right: 4),
            decoration: const BoxDecoration(
              color: AmColors.s9,
              borderRadius: BorderRadius.vertical(top: Radius.circular(5)),
            ),
            child: Row(
              children: [
                const SizedBox(width: 8),
                const Opacity(
                  opacity: 0.9,
                  child: AmIcon(
                    'ac_ic_expanded',
                    color: AmColors.w1,
                    width: 18,
                    height: 18,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(child: _name37(_name)),
                const SizedBox(width: 4),
                Builder(
                  builder: (anchor) => _headerButton(
                    'ic_more_vert_white_24dp',
                    'Effect menu',
                    () => widget.onMenu(anchor),
                  ),
                ),
                _headerButton('ac_ic_delete', 'Delete effect', widget.onTrash),
              ],
            ),
          ),
        ),
        Expanded(
          child: Container(
            width: double.infinity,
            decoration: const BoxDecoration(
              color: AmColors.s9,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(5)),
            ),
            child: _body,
          ),
        ),
      ],
    ),
  );

  /// 36 dp ImageButton tinted amPanelListIconTint (#eaebed).
  static Widget _headerButton(String icon, String tip, VoidCallback onTap) =>
      Tooltip(
        message: tip,
        child: Semantics(
          button: true,
          label: tip,
          child: InkResponse(
            onTap: onTap,
            radius: 18,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: AmIcon(icon, color: const Color(0xffeaebed)),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final shown = _shown != null;
    return ColoredBox(
      color: AmColors.a9,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Visibility(
            visible: !shown,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: _list0(),
          ),
          if (shown)
            LayoutBuilder(
              builder: (context, box) => AnimatedBuilder(
                animation: _anim,
                builder: (context, child) {
                  final t = _anim.value;
                  // clipBounds from the row's height to the holder's; translationY from the
                  // row's place (less the holder's padding) to 0.
                  return Transform.translate(
                    offset: Offset(0, (_rowTop - _pad) * (1 - t)),
                    child: ClipRect(
                      clipper: _TopClip(_rowH + (box.maxHeight - _rowH) * t),
                      child: child,
                    ),
                  );
                },
                child: _holder(),
              ),
            ),
        ],
      ),
    );
  }
}

class _TopClip extends CustomClipper<Rect> {
  const _TopClip(this.height);
  final double height;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width, height);

  @override
  bool shouldReclip(_TopClip old) => old.height != height;
}
