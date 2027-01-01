// The panels AM shows for a selected layer: fragment_element_edit.xml (the tool grid) and the
// settings frame of fragment_settings_base.xml that its tools open.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'am_blending.dart';
import 'am_editor_bars.dart';
import 'am_ui.dart';
import 'core/am_render.dart';

const _s3 = Color(0xff626575);
const _s10 = Color(0xff262a3c);
const _p6 = Color(0xff9d9fa5);
const _subPanelBg = Color(0x1affffff);

/// The tools a layer's panel opens.
enum AmTool {
  moveTransform,
  colorFill,
  borderShadow,
  blendingOpacity,
  speed,
  volume,
  effects,
  editShape,
  editPoints,
  editDrawing,
  editText,
  editGroup,
  cameraOptions,
}

/// The 42 dp bar that replaces the project bar while a layer is selected
/// (fragment_element_actionbar.xml).
class AmElementBar extends StatelessWidget {
  const AmElementBar({
    super.key,
    required this.layer,
    required this.onBack,
    required this.onRename,
    required this.onDelete,
    required this.onMore,
    required this.parents,
    required this.onParent,
  });

  final Layer layer;
  final VoidCallback onBack, onRename, onDelete;

  /// Opens the layer menu (uKQ.ySH) under the button it gets.
  final void Function(BuildContext anchor) onMore;

  /// The layers this one can link to: id and label.
  final List<(int, String)> parents;

  /// Called with the new parent's id, or null to unlink.
  final ValueChanged<int?> onParent;

  @override
  Widget build(BuildContext context) => Container(
    height: 42,
    color: AmColors.a9,
    child: Row(
      children: [
        AmIconButton(
          icon: 'ac_ic_back',
          tooltip: 'Back to layers',
          onPressed: onBack,
          width: 40,
        ),
        Expanded(
          child: Tooltip(
            message: 'Rename',
            child: InkWell(
              onTap: onRename,
              child: SizedBox(
                height: 42,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    layer.label.isEmpty ? '(Unnamed Layer)' : layer.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: layer.label.isEmpty ? AmColors.d2 : AmColors.w1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 5),
        // layer_parent_menu_popup.xml: None, then the other layers.
        PopupMenuButton<int>(
          tooltip: 'Parent',
          color: AmColors.s8,
          onSelected: (id) => onParent(id < 0 ? null : id),
          itemBuilder: (_) => [
            for (final (id, label) in [(-1, 'None'), ...parents])
              PopupMenuItem(
                value: id,
                child: Text(
                  label.isEmpty ? '(Unnamed Layer)' : label,
                  style: TextStyle(
                    color: id == (layer.parent ?? -1)
                        ? AmColors.y1
                        : AmColors.w1,
                  ),
                ),
              ),
          ],
          child: SizedBox(
            width: 40,
            child: Center(
              child: AmIcon(
                'ic_layer_parent',
                color: layer.parent != null ? AmColors.y1 : null,
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        AmIconButton(
          icon: 'ac_ic_delete',
          tooltip: 'Delete',
          onPressed: onDelete,
          width: 40,
        ),
        const SizedBox(width: 1),
        Builder(
          builder: (anchor) => AmIconButton(
            icon: 'ic_more',
            tooltip: 'More',
            onPressed: () => onMore(anchor),
            width: 40,
          ),
        ),
      ],
    ),
  );
}

/// AM's PanelButton: an S8 rounded box with an icon over a small light label.
class _PanelButton extends StatelessWidget {
  const _PanelButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.iconSize = 32,
    this.radius = const BorderRadius.all(Radius.circular(4)),
  });

  final String icon;
  final String? label;
  final String? tooltip;
  final VoidCallback? onPressed;
  final double iconSize;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip ?? label ?? icon,
      child: Material(
        color: AmColors.s8,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          highlightColor: AmColors.a11,
          splashColor: Colors.transparent,
          onTap: onPressed,
          child: Opacity(
            opacity: enabled ? 1 : 0.35,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AmIcon(icon, height: iconSize, color: AmColors.w1),
                  if (label != null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label!,
                        maxLines: 1,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w300,
                          color: _s3,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The 200 dp tool grid for a selected layer. Buttons AM hides for a layer type keep their
/// place, as AM makes them invisible rather than gone.
class AmElementPanel extends StatelessWidget {
  const AmElementPanel({
    super.key,
    this.height = 200,
    required this.layer,
    required this.inRange,
    required this.onTool,
    required this.onTrimStart,
    required this.onTrimEnd,
    required this.onSplit,
    this.place = 0,
    this.onMoveToPlayhead,
    this.onExpandToPlayhead,
    this.onBeats,
    this.sections = true,
  });

  /// False on a desk: only the top row (and Bookmark Beats), at its own height; the desk
  /// inspector lists the tools as [AmInspectorSection]s under it instead of tiles.
  final bool sections;

  /// The tools a desk inspector lists for [layer], as the tiles below would offer them: tool,
  /// icon, label and whether it is enabled.
  static List<(AmTool, String, String, bool)> deskSections(Layer layer) {
    final k = layer.kind;
    final visual = !const ['audio', 'camera', 'null'].contains(k);
    return [
      if (k != 'audio')
        (AmTool.moveTransform, 'ac_ic_movetransform', 'Move & Transform', true),
      if (visual) ...[
        (
          AmTool.colorFill,
          'ac_ic_colorfill',
          'Color & Fill',
          layer.props.containsKey('fill_color'),
        ),
        (
          AmTool.borderShadow,
          'ac_ic_bordersh',
          'Border & Shadow',
          layer.edges.containsKey('shadow'),
        ),
        (AmTool.blendingOpacity, 'ac_ic_blendop', 'Blending & Opacity', true),
      ],
      if (k != 'audio')
        ...switch (k) {
          'shape' when layer.live => [
            (AmTool.editShape, 'ac_add_shape', 'Edit Shape', true),
          ],
          'shape' => [
            (AmTool.editPoints, 'ac_ic_editpoint', 'Edit Points', true),
          ],
          'text' => [(AmTool.editText, 'ac_edit_text', 'Edit Text', true)],
          'drawing' => [
            (AmTool.editDrawing, 'ac_ic_edit_freedraw', 'Edit Drawing', true),
          ],
          'group' => [(AmTool.editGroup, 'ac_ic_editcomp', 'Edit Group', true)],
          'camera' => [
            (AmTool.cameraOptions, 'ic_camera_options', 'Camera Options', true),
          ],
          _ => <(AmTool, String, String, bool)>[],
        },
      if (k != 'audio') (AmTool.effects, 'ac_ic_effects', 'Effects', true),
    ];
  }

  /// CatsLoveCut's Bookmark Beats, shown on audio layers (not in AM).
  final VoidCallback? onBeats;

  /// 200 dp under a phone's timeline; a desk's inspector gives its whole height.
  final double height;

  /// Where the playhead is: -1 before the layer, 0 on it, 1 after it. Off the layer AM swaps
  /// the three trim buttons for two halves (wGw/Df:1444-1470): before it Move then Expand,
  /// after it Expand then Move.
  final int place;
  final VoidCallback? onMoveToPlayhead, onExpandToPlayhead;

  final Layer layer;

  /// Whether the playhead is inside the layer, where AM offers trimming.
  final bool inRange;
  final ValueChanged<AmTool> onTool;
  final VoidCallback onTrimStart, onTrimEnd, onSplit;

  @override
  Widget build(BuildContext context) {
    final k = layer.kind;
    final visual = !const ['audio', 'camera', 'null'].contains(k);
    final transform = k != 'audio';
    final middle = switch (k) {
      'shape' when layer.live => ('ac_add_shape', 'Edit Shape', 28.0),
      'shape' => ('ac_ic_editpoint', 'Edit Points', 32.0),
      'text' => ('ac_edit_text', 'Edit Text', 28.0),
      'drawing' => ('ac_ic_edit_freedraw', 'Edit Drawing', 32.0),
      'group' => ('ac_ic_editcomp', 'Edit Group', 32.0),
      'camera' => ('ic_camera_options', 'Camera Options', 32.0),
      _ => null,
    };
    Widget slot(bool shown, Widget child) => Expanded(
      child: Visibility.maintain(visible: shown, child: child),
    );
    const gap = SizedBox(width: 6);
    return Container(
      height: sections ? height : null,
      color: AmColors.a9,
      padding: const EdgeInsets.fromLTRB(22, 15, 22, 17),
      child: Column(
        children: [
          SizedBox(
            height: 38,
            child: Row(
              children: [
                Expanded(
                  child: _PanelButton(
                    icon: 'ac_ic_speed',
                    label: null,
                    tooltip: 'Speed',
                    onPressed: () => onTool(AmTool.speed),
                  ),
                ),
                gap,
                if (place == 0) ...[
                  Expanded(
                    child: _PanelButton(
                      icon: 'ac_ic_trimleft',
                      label: null,
                      tooltip: 'Trim Start',
                      iconSize: 23,
                      onPressed: inRange ? onTrimStart : null,
                      radius: const BorderRadius.horizontal(
                        left: Radius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(width: 1),
                  Expanded(
                    child: _PanelButton(
                      icon: 'ac_ic_split',
                      label: null,
                      tooltip: 'Split',
                      onPressed: inRange ? onSplit : null,
                      radius: BorderRadius.zero,
                    ),
                  ),
                  const SizedBox(width: 1),
                  Expanded(
                    child: _PanelButton(
                      icon: 'ac_ic_trimright',
                      label: null,
                      tooltip: 'Trim End',
                      iconSize: 23,
                      onPressed: inRange ? onTrimEnd : null,
                      radius: const BorderRadius.horizontal(
                        right: Radius.circular(4),
                      ),
                    ),
                  ),
                ] else
                  Expanded(
                    flex: 3,
                    child: Row(
                      children: [
                        for (final (i, (icon, tip, act))
                            in (place < 0
                                    ? [
                                        (
                                          'ic_left_move',
                                          'Move to playhead',
                                          onMoveToPlayhead,
                                        ),
                                        (
                                          'ic_left_expand',
                                          'Extend to playhead',
                                          onExpandToPlayhead,
                                        ),
                                      ]
                                    : [
                                        (
                                          'ic_right_expand',
                                          'Extend to playhead',
                                          onExpandToPlayhead,
                                        ),
                                        (
                                          'ic_right_move',
                                          'Move to playhead',
                                          onMoveToPlayhead,
                                        ),
                                      ])
                                .indexed) ...[
                          if (i == 1) const SizedBox(width: 1),
                          Expanded(
                            child: _PanelButton(
                              icon: icon,
                              label: null,
                              tooltip: tip,
                              iconSize: 23,
                              onPressed: act,
                              radius: BorderRadius.horizontal(
                                left: i == 0
                                    ? const Radius.circular(4)
                                    : Radius.zero,
                                right: i == 1
                                    ? const Radius.circular(4)
                                    : Radius.zero,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                gap,
                // Df:865-895: a layer without sound gets ic_no_audio, disabled.
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      layer.props.containsKey('gain')
                          ? _PanelButton(
                              icon: 'ac_ic_audio',
                              label: null,
                              tooltip: 'Volume',
                              iconSize: 22,
                              onPressed: () => onTool(AmTool.volume),
                            )
                          : const _PanelButton(
                              icon: 'ic_no_audio',
                              label: null,
                              tooltip: 'No audio',
                              iconSize: 22,
                              onPressed: null,
                            ),
                      // buttonAudioCue: the 4 dp corner mark under the card's green one.
                      if (layer.props.containsKey('gain'))
                        const Positioned(
                          left: 5,
                          bottom: 3,
                          child: IgnorePointer(
                            child: AmIcon(
                              'ac_audio_cue_normal',
                              width: 4,
                              height: 4,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (onBeats != null) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 57,
              child: Row(
                children: [
                  Expanded(
                    child: _PanelButton(
                      icon: 'ic_bookmark_add',
                      label: 'Bookmark Beats',
                      iconSize: 24,
                      onPressed: onBeats,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (sections && visual) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 57,
              child: Row(
                children: [
                  slot(
                    true,
                    _PanelButton(
                      icon: 'ac_ic_colorfill',
                      label: 'Color & Fill',
                      onPressed: layer.props.containsKey('fill_color')
                          ? () => onTool(AmTool.colorFill)
                          : null,
                    ),
                  ),
                  gap,
                  slot(
                    true,
                    _PanelButton(
                      icon: 'ac_ic_bordersh',
                      label: 'Border & Shadow',
                      onPressed: layer.edges.containsKey('shadow')
                          ? () => onTool(AmTool.borderShadow)
                          : null,
                    ),
                  ),
                  gap,
                  slot(
                    true,
                    _PanelButton(
                      icon: 'ac_ic_blendop',
                      label: 'Blending & Opacity',
                      onPressed: () => onTool(AmTool.blendingOpacity),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
          ] else if (sections)
            const SizedBox(height: 10),
          if (sections && transform)
            SizedBox(
              height: visual ? 57 : 120,
              child: Row(
                children: [
                  slot(
                    true,
                    _PanelButton(
                      icon: 'ac_ic_movetransform',
                      label: 'Move & Transform',
                      onPressed: () => onTool(AmTool.moveTransform),
                    ),
                  ),
                  if (middle != null) ...[
                    gap,
                    slot(
                      true,
                      _PanelButton(
                        icon: middle.$1,
                        label: middle.$2,
                        iconSize: middle.$3,
                        onPressed: switch (k) {
                          'shape' when layer.live => () => onTool(
                            AmTool.editShape,
                          ),
                          'shape' => () => onTool(AmTool.editPoints),
                          'text' => () => onTool(AmTool.editText),
                          'group' => () => onTool(AmTool.editGroup),
                          'drawing' => () => onTool(AmTool.editDrawing),
                          'camera' => () => onTool(AmTool.cameraOptions),
                          _ => null,
                        },
                      ),
                    ),
                  ],
                  gap,
                  slot(
                    true,
                    _PanelButton(
                      icon: 'ac_ic_effects',
                      label: 'Effects',
                      onPressed: () => onTool(AmTool.effects),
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

/// One tool in a desk inspector, After Effects style: a header that opens the tool's panel
/// under it. CatsLoveCut's own; AM has only the phone tiles.
class AmInspectorSection extends StatelessWidget {
  const AmInspectorSection({
    super.key,
    required this.icon,
    required this.label,
    required this.open,
    required this.onTap,
    this.child,
  });

  final String icon, label;
  final bool open;

  /// Null when the layer cannot use this tool.
  final VoidCallback? onTap;

  /// The panel, shown while [open].
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final on = onTap != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: open ? AmColors.s8 : AmColors.a9,
          child: InkWell(
            onTap: onTap,
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: AmColors.a11)),
              ),
              child: Row(
                children: [
                  Icon(
                    open
                        ? Icons.keyboard_arrow_down
                        : Icons.keyboard_arrow_right,
                    size: 20,
                    color: on ? AmColors.w1 : _s3,
                  ),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 24,
                    child: AmIcon(
                      icon,
                      height: 20,
                      color: on ? AmColors.w1 : _s3,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      color: on ? AmColors.w1 : _s3,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open && child != null) child!,
      ],
    );
  }
}

/// The settings bar a tool shows on top (fragment_setting_actionbar.xml).
class AmSettingBar extends StatelessWidget {
  const AmSettingBar({
    super.key,
    required this.title,
    required this.onBack,
    this.titleScaler = TextScaler.noScaling,
    this.actions = const [],
  });

  final String title;
  final VoidCallback onBack;

  /// Buttons after the title, as fragment_liveshape_actionbar's.
  final List<Widget> actions;

  /// The system text scale: AM sizes this title in sp (actionBarTextSize), unlike the rest.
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
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textScaler: titleScaler,
            style: const TextStyle(fontSize: 14, color: AmColors.w1),
          ),
        ),
        ...actions,
      ],
    ),
  );
}

/// One tab of a settings frame: its icon and the value it edits.
class AmSettingTab {
  const AmSettingTab(this.icon, this.tooltip, this.prop);
  final String icon, tooltip, prop;
}

/// fragment_settings_base.xml: a 60 dp column of actions on the left, the tabs on the right, and
/// the tab's content between them.
class AmSettingsFrame extends StatelessWidget {
  const AmSettingsFrame({
    super.key,
    this.height = 200,
    required this.tabs,
    required this.tab,
    required this.onTab,
    required this.onBack,
    required this.keyframeHere,
    required this.onKeyframe,
    required this.easing,
    required this.onEasing,
    required this.more,
    this.moreEnabled = true,
    this.moreWidth = 250,
    required this.child,
  });

  /// 200 dp under a phone's timeline; a desk's inspector gives its whole height.
  final double height;

  final List<AmSettingTab> tabs;
  final int tab;
  final ValueChanged<int> onTab;

  /// Null hides Back, as in a desk inspector section, whose header closes the panel.
  final VoidCallback? onBack;

  /// Whether the current tab's value has a keyframe at the playhead.
  final bool keyframeHere;
  final VoidCallback? onKeyframe;

  /// The easing the button edits, or null when the value has fewer than two keyframes.
  final String? easing;
  final ValueChanged<String> onEasing;

  /// The tool's overflow menu: a label and its action each. Null hides the button, as AM does
  /// for every tool but Move & Transform and Effects (mP.x2n).
  final List<(String, VoidCallback?)>? more;

  /// lOk.IpL: More can be disabled (S1 tint, alpha kept); [moreWidth] is its menu's width.
  final bool moreEnabled;
  final double moreWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    Widget column(List<Widget> cells) => SizedBox(
      width: 60,
      child: Column(
        children: [for (final c in cells) SizedBox(height: 50, child: c)],
      ),
    );
    return Container(
      height: height,
      color: AmColors.a9,
      child: Row(
        children: [
          column([
            if (onBack != null)
              AmIconButton(
                icon: 'ac_ic_back',
                tooltip: 'Back',
                onPressed: onBack,
              ),
            // lOk.IpL: with nothing keyable both buttons go to alpha 0.15.
            Opacity(
              opacity: onKeyframe == null ? 0.5 : 1,
              child: AmIconButton(
                icon: keyframeHere
                    ? 'ac_ic_delete_keyframe'
                    : 'ac_ic_add_keyframe',
                tooltip: keyframeHere ? 'Remove keyframe' : 'Add keyframe',
                onPressed: onKeyframe,
                color: AmColors.w1,
              ),
            ),
            Opacity(
              opacity: onKeyframe == null ? 0.5 : 1,
              child: AmEasingButton(
                easing: easing,
                enabled: onKeyframe != null,
                onEasing: onEasing,
              ),
            ),
            if (more case final more?)
              Builder(
                builder: (anchor) => moreEnabled
                    ? AmIconButton(
                        icon: 'ac_ic_overflow_horiz',
                        tooltip: 'More',
                        color: AmColors.w1,
                        onPressed: () =>
                            showAmPopupMenu(anchor, more, width: moreWidth),
                      )
                    : Semantics(
                        button: true,
                        enabled: false,
                        label: 'More',
                        child: const Center(
                          child: AmIcon(
                            'ac_ic_overflow_horiz',
                            color: AmColors.s1,
                          ),
                        ),
                      ),
              ),
          ]),
          // fragment_settings_base: the content spans guideline to guideline and the two
          // panel dividers (0.7 dp, A11) are drawn over its edges.
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: _subPanelBg,
                  child: ColoredBox(color: _s10, child: child),
                ),
                const Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: SizedBox(
                    width: 0.7,
                    child: ColoredBox(color: AmColors.a11),
                  ),
                ),
                // mP.KX: one tab fills the panel (singleTabContentView), with no tab column.
                if (tabs.length > 1)
                  const Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: SizedBox(
                      width: 0.7,
                      child: ColoredBox(color: AmColors.a11),
                    ),
                  ),
              ],
            ),
          ),
          // settingsTab1-4 chain over the full height, so fewer tabs are taller; the activated
          // background (round_rect5dp_act_a11) is inset 4 dp.
          if (tabs.length > 1)
            SizedBox(
              width: 60,
              child: Column(
                children: [
                  for (var i = 0; i < tabs.length; i++)
                    Expanded(
                      child: Tooltip(
                        message: tabs[i].tooltip,
                        child: InkWell(
                          onTap: () => onTab(i),
                          child: Container(
                            margin: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: i == tab ? AmColors.a11 : null,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            alignment: Alignment.center,
                            child: AmIcon(
                              tabs[i].icon,
                              color: i == tab ? AmColors.y1 : AmColors.w1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  // A desk's taller inspector keeps the phone's 200 dp of tabs, at its top.
                  if (height > 200) SizedBox(height: height - 200),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// AM's volume card (wGw/ji, fragment_volume_custom_base + fragment_volume_edit;
/// re/notes/volume-spec.md): it grows out of the layer panel's Audio button over the panel's
/// three button rows, and holds one 0..150 SeekBar. Its green Audio button closes it again.
class AmVolumeCard extends StatefulWidget {
  const AmVolumeCard({
    super.key,
    required this.gain,
    required this.onChanged,
    required this.onEnd,
    required this.onValueTap,
    required this.keyframeHere,
    required this.onKeyframe,
    required this.easing,
    required this.onEasing,
    required this.onClosed,
  });

  final double gain;

  /// A drag step, in percent (SeekBar progress).
  final ValueChanged<int> onChanged;
  final VoidCallback onEnd, onValueTap, onKeyframe, onClosed;
  final bool keyframeHere;
  final String? easing;
  final ValueChanged<String> onEasing;

  @override
  State<AmVolumeCard> createState() => _AmVolumeCardState();
}

class _AmVolumeCardState extends State<AmVolumeCard>
    with SingleTickerProviderStateMixin {
  // ji.oU / ji.o: a 200 ms clip that grows from, and shrinks back into, the top-right corner.
  late final _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..forward();

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    await _reveal.reverse();
    if (mounted) widget.onClosed();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final percent = (w.gain * 100).round();
    Widget cell() => const Expanded(child: SizedBox());
    return AnimatedBuilder(
      animation: _reveal,
      builder: (context, child) => ClipRect(
        clipper: _CornerReveal(Curves.easeInOut.transform(_reveal.value)),
        child: child,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AmColors.a10,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Column(
          children: [
            // The 38 dp S8 strip copies row 0, so the Audio cell sits on the Audio button.
            Container(
              height: 38,
              decoration: const BoxDecoration(
                color: AmColors.s8,
                borderRadius: BorderRadius.vertical(top: Radius.circular(4)),
              ),
              child: Row(
                children: [
                  cell(),
                  const SizedBox(width: 6),
                  cell(),
                  const SizedBox(width: 1),
                  cell(),
                  const SizedBox(width: 1),
                  cell(),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Tooltip(
                      message: 'Close volume',
                      child: InkWell(
                        onTap: _close,
                        child: Stack(
                          children: [
                            const Center(
                              child: AmIcon(
                                'ac_ic_audio',
                                height: 22,
                                color: AmColors.y1,
                              ),
                            ),
                            const Positioned(
                              left: 5,
                              bottom: 3,
                              child: AmIcon(
                                'ac_audio_cue_press',
                                width: 4,
                                height: 4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Row(
                children: [
                  // The left column starts at the card's top (42 dp cells), so its keyframe
                  // and easing buttons are its 2nd and 3rd cells, partly under the strip.
                  SizedBox(
                    width: 50,
                    child: Transform.translate(
                      offset: const Offset(0, 4),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: 42,
                            child: AmIconButton(
                              icon: w.keyframeHere
                                  ? 'ac_ic_delete_keyframe'
                                  : 'ac_ic_add_keyframe',
                              tooltip: w.keyframeHere
                                  ? 'Remove keyframe'
                                  : 'Add keyframe',
                              color: AmColors.w1,
                              onPressed: w.onKeyframe,
                            ),
                          ),
                          SizedBox(
                            height: 42,
                            child: AmEasingButton(
                              easing: w.easing,
                              enabled: true,
                              onEasing: w.onEasing,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(15),
                      child: Row(
                        children: [
                          const SizedBox(width: 8),
                          const AmIcon(
                            'ac_ic_audiolevel',
                            width: 15,
                            height: 12,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SizedBox(
                              height: 40,
                              child: AmSeekBar(
                                progress: percent.clamp(0, 150),
                                max: 150,
                                onChanged: w.onChanged,
                                onEnd: w.onEnd,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Semantics(
                            button: true,
                            label: 'Volume',
                            child: InkWell(
                              onTap: w.onValueTap,
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                width: 56,
                                height: 36,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: const Color(0x0cffffff),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '$percent',
                                  style: const TextStyle(
                                    color: AmColors.w1,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CornerReveal extends CustomClipper<Rect> {
  _CornerReveal(this.f);
  final double f;

  @override
  Rect getClip(Size s) =>
      Rect.fromLTRB(s.width * (1 - f), 0, s.width, s.height * f);

  @override
  bool shouldReclip(_CornerReveal old) => old.f != f;
}

/// lOk.L's easing button: with fewer than two keyframes AM asks for them; else its graph
/// editor opens.
// shortcut: the preset menu stands in for the graph editor (OT2).
class AmEasingButton extends StatelessWidget {
  const AmEasingButton({
    super.key,
    required this.easing,
    required this.enabled,
    required this.onEasing,
  });

  /// The easing the button edits, or null when the value has fewer than two keyframes.
  final String? easing;
  final bool enabled;
  final ValueChanged<String> onEasing;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => AmIconButton(
      icon: 'ac_ic_anim_curve',
      tooltip: 'Easing',
      color: AmColors.w1,
      onPressed: !enabled
          ? null
          : easing == null
          ? () => showDialog<void>(
              context: anchor,
              builder: (c) => AlertDialog(
                backgroundColor: AmColors.s8,
                title: const Text(
                  'Keyframes Required',
                  style: TextStyle(color: AmColors.w1),
                ),
                content: const Text(
                  'Before adjusting animation easing you must first create at '
                  'least two keyframes.\n\nIf you already have keyframes on '
                  'another property, select that property before adjusting '
                  'easing.',
                  style: TextStyle(color: AmColors.w1),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(c).pop(),
                    child: const Text('OK'),
                  ),
                ],
              ),
            )
          : () => showAmPopupMenu(anchor, [
              for (final e in {...amEasings.keys, ?easing})
                (amEasings[e] ?? 'Custom', () => onEasing(e)),
            ]),
    ),
  );
}

/// AM's popup menu (kxO with alight_popup_menu): [width] dp wide on S9 (popup_menu_bg_s9, 8 dp
/// corners), 40 dp rows with a 1 dp line between, labels W1 14 dp in. It opens under [anchor],
/// or above it when there is no room, as showAsDropDown does. An item with no action is
/// disabled: its label at alpha 0.25, a tap does nothing and the menu stays (kxO:549, 982).
/// [a2] is kxO's other look (popup_menu_bg_a2), used by spinners: A2 rows with the [checked]
/// one on S9. [leading] puts an icon (40 dp, 14 in) before a label.
// shortcut: no cue arrows; they show only past 8 rows, which no menu here has.
Future<void> showAmPopupMenu(
  BuildContext anchor,
  List<(String, VoidCallback?)> items, {
  double width = 250,
  bool a2 = false,
  int? checked,
  List<Widget?>? leading,
}) async {
  final box = anchor.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(Offset.zero) & box.size;
  final height = 41.0 * math.min(items.length, 8);
  final screen = MediaQuery.sizeOf(anchor);
  final top = at.bottom + height <= screen.height ? at.bottom : at.top - height;
  final picked = await showDialog<VoidCallback>(
    context: anchor,
    barrierColor: Colors.transparent,
    useSafeArea: false,
    builder: (context) => Stack(
      children: [
        Positioned(
          left: at.left.clamp(0, math.max(0, screen.width - width)).toDouble(),
          top: top,
          width: width,
          height: height,
          child: Material(
            color: a2 ? _a2 : AmColors.s9,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: ListView.separated(
              padding: EdgeInsets.zero,
              itemCount: items.length,
              separatorBuilder: (_, _) => ColoredBox(
                color: a2 ? _a2MenuLine : _menuLine,
                child: const SizedBox(height: 1),
              ),
              itemBuilder: (context, i) => InkWell(
                highlightColor: a2 ? AmColors.s9 : AmColors.a11,
                onTap: items[i].$2 == null
                    ? null
                    : () => Navigator.of(context).pop(items[i].$2),
                child: Container(
                  height: 40,
                  color: i == checked ? AmColors.s9 : null,
                  alignment: AlignmentDirectional.centerStart,
                  padding: EdgeInsetsDirectional.only(
                    start: leading?[i] == null ? 14 : 0,
                    end: 14,
                  ),
                  child: Row(
                    children: [
                      if (leading?[i] case final icon?)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            start: 14,
                            end: 14,
                          ),
                          child: icon,
                        ),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            items[i].$1,
                            maxLines: 1,
                            // Measured: AM's autosize (9-14 sp) lands on 14 dp at any font scale.
                            style: TextStyle(
                              color: AmColors.w1.withValues(
                                alpha: items[i].$2 == null ? 0.25 : 1,
                              ),
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
  picked?.call();
}

/// The menu's list divider, measured on AM.
const _menuLine = Color(0xff2d3046);

const _a2 = Color(0xff1e2239);

/// The A2 menu's divider (gray_line_1dp), measured on AM's project settings.
const _a2MenuLine = Color(0xff1a1e32);

/// Easing presets in AM's text form; values come from AM's own exports.
const amEasings = {
  'linear': 'Linear',
  'cubicBezier 0.42 0.0 0.58 1.0': 'Ease in-out',
  'cubicBezier 0.42 0.0 1.0 1.0': 'Ease in',
  'cubicBezier 0.0 0.0 0.58 1.0': 'Ease out',
};

/// A row of AM value boxes (63 × 25 dp, S9) with small captions under them; tapping one asks
/// for a new number. Boxes in one group touch, as X and Y do.
class AmValueBoxes extends StatelessWidget {
  const AmValueBoxes({super.key, required this.groups, required this.onEdit});

  /// Groups of (caption, shown text) pairs.
  final List<List<(String, String)>> groups;

  /// Called with the group and the index in it.
  final void Function(int group, int index) onEdit;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var g = 0; g < groups.length; g++) ...[
          if (g > 0) const SizedBox(width: 7),
          for (var i = 0; i < groups[g].length; i++)
            _box(groups[g][i], g, i, groups[g].length),
        ],
      ],
    ),
  );

  Widget _box((String, String) v, int g, int i, int n) {
    final radius = BorderRadius.horizontal(
      left: Radius.circular(i == 0 ? 5 : 0),
      right: Radius.circular(i == n - 1 ? 5 : 0),
    );
    return Column(
      children: [
        Tooltip(
          message: 'Edit ${v.$1}',
          child: Material(
            color: AmColors.s9,
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              onTap: () => onEdit(g, i),
              child: SizedBox(
                width: 63,
                height: 25,
                child: Center(
                  child: Text(
                    v.$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10, color: AmColors.w1),
                  ),
                ),
              ),
            ),
          ),
        ),
        Text(v.$1, style: const TextStyle(fontSize: 6, color: _p6)),
      ],
    );
  }
}

/// The swipe area of the Move tab, with AM's guide text and corner marks.
class AmTrackpad extends StatelessWidget {
  const AmTrackpad({
    super.key,
    required this.guide,
    required this.onPan,
    required this.onPanEnd,
    required this.top,
  });

  final String guide;
  final ValueChanged<Offset> onPan;
  final VoidCallback onPanEnd;
  final Widget top;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onPanUpdate: (d) => onPan(d.delta),
    onPanEnd: (_) => onPanEnd(),
    child: Stack(
      children: [
        const Positioned(
          left: 8,
          top: 8,
          child: AmIcon('ic_transform_guide_topleft'),
        ),
        const Positioned(
          right: 8,
          top: 8,
          child: AmIcon('ic_transform_guide_topright'),
        ),
        const Positioned(
          left: 8,
          bottom: 8,
          child: AmIcon('ic_transform_guide_bottomleft'),
        ),
        const Positioned(
          right: 8,
          bottom: 8,
          child: AmIcon('ic_transform_guide_bottomright'),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              guide,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _p6, fontSize: 14),
            ),
          ),
        ),
        Positioned(left: 0, right: 0, top: 0, child: top),
      ],
    ),
  );
}

const _a3 = Color(0xff242636);
const _roundRectBackground = Color(0xb31f233b);
const _imageFillText = Color(0xff999ba6);

/// fragment_color_and_fill.xml: a row of fill type tabs over the chosen type's settings.
class AmFillPanel extends StatelessWidget {
  const AmFillPanel({
    super.key,
    required this.layer,
    required this.colorPicker,
    required this.onType,
    required this.onGradientType,
    required this.onGradientColor,
    required this.onPickMedia,
    required this.onMediaMode,
  });

  final Layer layer;

  /// What the Color tab shows.
  final Widget colorPicker;
  final ValueChanged<String> onType;
  final ValueChanged<String> onGradientType;

  /// The start (false) or end (true) swatch was tapped; [anchor] is the swatch.
  final void Function(bool end, BuildContext anchor) onGradientColor;
  final VoidCallback onPickMedia;
  final ValueChanged<String> onMediaMode;

  @override
  Widget build(BuildContext context) {
    final fill = layer.fill;
    final type = fill['type'] as String? ?? 'color';
    final gradient = fill['gradient'] as Map<String, dynamic>? ?? const {};
    // SceneElementTypeKt: drawings and groups fill with what they hold instead of media.
    final intrinsic = switch (layer.kind) {
      'drawing' => 'ic_add_freehanddrawing',
      'group' => 'ac_ic_groupelements',
      _ => null,
    };
    final tabs = [
      ('none', 'ic_none', 'None'),
      ('color', 'ic_tab_fill', 'Color'),
      ('gradient', 'ic_tab_gradation', 'Gradient'),
      if (intrinsic == null)
        ('media', 'ic_tab_media', 'Media')
      else
        ('intrinsic', intrinsic, 'Layer contents'),
    ];
    // The layout's own background is A9, over the frame's lighter content color.
    return ColoredBox(
      color: AmColors.a9,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 13, 10, 0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: SizedBox(
                height: 29.5,
                child: Row(
                  children: [
                    for (final (i, (value, icon, label)) in tabs.indexed)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            right: i < tabs.length - 1 ? 1 : 0,
                          ),
                          child: _Choice(
                            label: label,
                            on: type == value,
                            onColor: _a3,
                            onTap: () => onType(value),
                            child: (on) => AmIcon(
                              icon,
                              color: on ? AmColors.y1 : AmColors.w1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            // Centred in a phone's 200 dp panel; under the tabs in a desk's taller inspector.
            child: LayoutBuilder(
              builder: (context, box) => Align(
                alignment: box.maxHeight > 200
                    ? const Alignment(0, -0.9)
                    : Alignment.center,
                child: switch (type) {
                  'color' => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: colorPicker,
                  ),
                  'gradient' => _gradient(gradient),
                  'media' => _media(fill),
                  _ => SizedBox(
                    width: 281,
                    height: 127,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: AmIcon(
                        type == 'intrinsic'
                            ? intrinsic ?? 'ic_none'
                            : 'ic_none',
                        color: _roundRectBackground,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _gradient(Map<String, dynamic> g) {
    List<double> c(String k) => [
      for (final v in g[k] as List? ?? const [0, 0, 0, 1])
        (v as num).toDouble(),
    ];
    final start = _rgba(c('start_color')), end = _rgba(c('end_color'));
    const kinds = [
      ('linear', 'gradation_type1', 'Linear'),
      ('radial', 'gradation_type2', 'Radial'),
      ('sweep', 'gradation_type3', 'Sweep'),
    ];
    return Container(
      height: 127,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Column(
        children: [
          const SizedBox(height: 15),
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (value, icon, label) in kinds)
                  Padding(
                    padding: const EdgeInsets.only(right: 1),
                    child: SizedBox(
                      width: 60,
                      height: 27.5,
                      child: _Choice(
                        label: label,
                        on: g['kind'] == value,
                        onColor: _s10,
                        onTap: () => onGradientType(value),
                        // Only the first carries a tint (W1) in AM's layout.
                        child: (_) => AmIcon(
                          icon,
                          width: 22.5,
                          height: 17,
                          color: value == 'linear' ? AmColors.w1 : null,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: SizedBox(
                height: 24.5,
                child: Stack(
                  children: [
                    // The swatches overlap the bar's ends by 5 dp.
                    Positioned(
                      left: 24.5,
                      right: 24.5,
                      top: 6.25,
                      height: 12,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: [start, end]),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 5,
                      child: Builder(
                        builder: (context) => AmColorView(
                          color: start,
                          label: 'Start color',
                          onTap: () => onGradientColor(false, context),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 5,
                      child: Builder(
                        builder: (context) => AmColorView(
                          color: end,
                          label: 'End color',
                          onTap: () => onGradientColor(true, context),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _media(Map<String, dynamic> fill) {
    final uri = fill['media'] as String?;
    final title = uri?.split(RegExp(r'[:/]')).last;
    const modes = [('fill', 'Fill'), ('fit', 'Fit'), ('stretch', 'Stretch')];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: SizedBox(
        height: 127,
        child: Column(
          children: [
            Material(
              color: _s10,
              borderRadius: BorderRadius.circular(5),
              child: InkWell(
                borderRadius: BorderRadius.circular(5),
                onTap: onPickMedia,
                child: SizedBox(
                  height: 37.5,
                  child: Row(
                    children: [
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          title ?? 'Select media',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            color: title == null ? _imageFillText : AmColors.w1,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      const AmIcon('ic_tab_media'),
                      const SizedBox(width: 10),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Invisible, keeping its room, until there is media.
            Visibility.maintain(
              visible: uri != null,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: SizedBox(
                  height: 30,
                  child: Row(
                    children: [
                      for (final (i, (value, label)) in modes.indexed)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(right: i < 2 ? 1 : 0),
                            child: _Choice(
                              label: label,
                              on: fill['media_mode'] == value,
                              onColor: _s10,
                              onTap: () => onMediaMode(value),
                              child: (on) => Text(
                                label,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: on ? AmColors.y1 : AmColors.w1,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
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

Color _rgba(List<double> v) => v.length < 4
    ? Colors.transparent
    : Color.from(alpha: v[3], red: v[0], green: v[1], blue: v[2]);

/// One of AM's activatable buttons: S9 (or [onColor] when on), pressed S10.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.on,
    required this.onColor,
    required this.onTap,
    required this.child,
  });

  final String label;
  final bool on;
  final Color onColor;
  final VoidCallback onTap;
  final Widget Function(bool on) child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: on,
    label: label,
    child: Material(
      color: on ? onColor : AmColors.s9,
      child: InkWell(
        onTap: onTap,
        highlightColor: _s10,
        child: Center(child: child(on)),
      ),
    ),
  );
}

/// AM's ColorView: a 20.5 dp white rounded square with the color 1 dp inside it, a checker
/// under see-through colors, and AM's swatch overlay on top.
class AmColorView extends StatelessWidget {
  const AmColorView({
    super.key,
    required this.color,
    required this.label,
    required this.onTap,
  });

  final Color color;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 24.5,
        height: 24.5,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AmColors.w1,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: CustomPaint(painter: _SwatchPainter(color)),
                  ),
                ),
              ),
              const Positioned.fill(
                child: AmIcon('ac_colorswatch_overlay', fit: BoxFit.fill),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _SwatchPainter extends CustomPainter {
  _SwatchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a < 1) {
      // shortcut: a 4 dp grey checker; AM tiles a bitmap from Db.k2h that is not extracted yet.
      final grey = Paint()..color = const Color(0xffcccccc);
      for (var y = 0.0; y < size.height; y += 4) {
        for (var x = (y ~/ 4).isOdd ? 4.0 : 0.0; x < size.width; x += 8) {
          canvas.drawRect(Rect.fromLTWH(x, y, 4, 4), grey);
        }
      }
    }
    canvas.drawRect(Offset.zero & size, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SwatchPainter old) => old.color != color;
}

/// AbsentMotion's desk splitter (DeskDivider): a 7 dp strip with a 1 dp line, 2 dp in Y1 while
/// hovered or dragged, that resizes the panes beside it. [vertical] splits columns.
class AmSplitter extends StatefulWidget {
  const AmSplitter({super.key, required this.vertical, required this.onDrag});

  final bool vertical;

  /// The pointer's move along the split, in dp.
  final ValueChanged<double> onDrag;

  @override
  State<AmSplitter> createState() => _AmSplitterState();
}

class _AmSplitterState extends State<AmSplitter> {
  var _hot = false, _dragging = false;

  @override
  Widget build(BuildContext context) {
    final lit = _hot || _dragging;
    final v = widget.vertical;
    void start(DragStartDetails _) => setState(() => _dragging = true);
    void end(DragEndDetails _) => setState(() => _dragging = false);
    return MouseRegion(
      cursor: v
          ? SystemMouseCursors.resizeColumn
          : SystemMouseCursors.resizeRow,
      onEnter: (_) => setState(() => _hot = true),
      onExit: (_) => setState(() => _hot = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: v ? start : null,
        onHorizontalDragUpdate: v ? (d) => widget.onDrag(d.delta.dx) : null,
        onHorizontalDragEnd: v ? end : null,
        onVerticalDragStart: v ? null : start,
        onVerticalDragUpdate: v ? null : (d) => widget.onDrag(d.delta.dy),
        onVerticalDragEnd: v ? null : end,
        child: SizedBox(
          width: v ? 7 : double.infinity,
          height: v ? double.infinity : 7,
          child: ColoredBox(
            color: AmColors.a11,
            child: Center(
              child: SizedBox(
                width: v ? (lit ? 2 : 1) : double.infinity,
                height: v ? double.infinity : (lit ? 2 : 1),
                child: ColoredBox(color: lit ? AmColors.y1 : AmColors.s8),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
