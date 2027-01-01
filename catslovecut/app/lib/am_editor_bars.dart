// The bars of AM's edit screen, after res/layout/activity_edit_navbar.xml and
// activity_edit_playbar.xml.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import 'am_ui.dart';
import 'clc_theme.dart';

/// A borderless icon button the way AM's ImageButtons look: no ripple shape, a dimmed icon when
/// it cannot be used.
class AmIconButton extends StatelessWidget {
  const AmIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.onLongPress,
    this.color,
    this.width,
  });

  final String icon, tooltip;
  final VoidCallback? onPressed, onLongPress;
  final Color? color;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final child = Opacity(
      opacity: onPressed == null ? 0.3 : 1,
      child: Center(child: AmIcon(icon, color: color)),
    );
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: width,
        child: InkResponse(
          onTap: onPressed,
          onLongPress: onLongPress,
          radius: 22,
          child: Semantics(
            button: true,
            enabled: onPressed != null,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// The 42 dp bar on top: back to the projects, the title, settings and share.
class AmNavBar extends StatelessWidget {
  const AmNavBar({
    super.key,
    required this.title,
    required this.onExit,
    required this.onSettings,
    required this.onShare,
    this.onAi,
    this.onRename,
    this.titleScaler = TextScaler.noScaling,
    this.exitTooltip = 'Back to projects',
  });

  final String title, exitTooltip;
  final VoidCallback onExit;
  final VoidCallback? onSettings, onShare, onAi;

  /// Makes the title AM's projectTitle field, which renames the project on Done.
  final ValueChanged<String>? onRename;

  /// actionBarTextSize is in sp: the system font size applies to the title.
  final TextScaler titleScaler;

  @override
  Widget build(BuildContext context) => Container(
    height: 42,
    decoration: const BoxDecoration(
      border: Border(
        bottom: BorderSide(color: Color(0x33AEEA00), width: 1),
      ),
    ),
    child: Row(
      children: [
        AmIconButton(
          icon: 'ic_exitproject',
          tooltip: exitTooltip,
          onPressed: onExit,
          width: 40,
        ),
        Expanded(
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: titleScaler),
            child: onRename != null
                ? _TitleField(title: title, onRename: onRename!)
                : Text(
                    title.isEmpty ? '(No Title)' : title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: title.isEmpty ? AmColors.d2 : AmColors.w1,
                    ),
                  ),
          ),
        ),
        if (onAi != null)
          Tooltip(
            message: 'AI Studio',
            child: SizedBox(
              width: 44,
              child: InkResponse(
                onTap: onAi,
                radius: 22,
                child: const Center(
                  child: AiStarMark(size: 18, color: Color(0xffaeea00)),
                ),
              ),
            ),
          ),
        AmIconButton(
          icon: 'ac_ic_settings',
          tooltip: 'Project settings',
          onPressed: onSettings,
          color: AmColors.w1,
          width: 40,
        ),
        AmIconButton(
          icon: 'ac_ic_share',
          tooltip: 'Export & Share',
          onPressed: onShare,
          width: 40,
        ),
      ],
    ),
  );
}

/// AM's projectTitle, a SettingEditText: 4 dp insets, a 1 dp underline 9 dp above the bar's
/// bottom that turns into a 2 dp accent line while focused; Done or Back renames.
class _TitleField extends StatefulWidget {
  const _TitleField({required this.title, required this.onRename});

  final String title;
  final ValueChanged<String> onRename;

  @override
  State<_TitleField> createState() => _TitleFieldState();
}

class _TitleFieldState extends State<_TitleField> {
  static const _accent = Color(0xff29e59c);
  late final _text = TextEditingController(text: widget.title);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(_TitleField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && widget.title != _text.text) {
      _text.text = widget.title;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _commit() {
    if (_text.text != widget.title) widget.onRename(_text.text);
  }

  @override
  Widget build(BuildContext context) {
    final focused = _focus.hasFocus;
    // A desk window is wide; the field keeps a phone's width.
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Stack(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  maxLines: 1,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _focus.unfocus(),
                  onTapOutside: (_) => _focus.unfocus(),
                  cursorColor: _accent,
                  style: const TextStyle(fontSize: 14, color: AmColors.w1),
                  textAlignVertical: TextAlignVertical.center,
                  decoration: const InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: '(No Title)',
                    hintStyle: TextStyle(fontSize: 14, color: AmColors.d2),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 32.7,
                height: focused ? 2 : 1,
                child: IgnorePointer(
                  child: ColoredBox(
                    color: focused ? _accent : const Color(0xff0a0b10),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The 46 dp bar between the preview and the timeline: seven equal cells.
class AmPlayBar extends StatelessWidget {
  const AmPlayBar({
    super.key,
    required this.playing,
    required this.looping,
    required this.onToggleLoop,
    required this.onUndo,
    required this.onRedo,
    required this.onPrevFrame,
    required this.onPlay,
    required this.onNextFrame,
    required this.copyPaste,
    required this.previewOpen,
    required this.onPreviewModes,
    this.level,
  });

  final bool playing;

  /// The level of the sound heard now, for the meter along the bar's foot.
  final double Function()? level;

  /// AM's loop play, switched by a long press on Play while stopped.
  final bool looping;
  final VoidCallback onToggleLoop;
  final VoidCallback? onUndo, onRedo, onPrevFrame, onPlay, onNextFrame;

  /// The entries of AM's copy and paste menu: a label and its action, or null for a note.
  /// Opens AM's copy and paste menu under the button it gets.
  final void Function(BuildContext anchor) copyPaste;
  final bool previewOpen;
  final VoidCallback onPreviewModes;

  @override
  Widget build(BuildContext context) {
    Widget cell(String icon, String tip, VoidCallback? f) => Expanded(
      child: AmIconButton(icon: icon, tooltip: tip, onPressed: f),
    );
    final row = Row(
      children: [
        cell('ic_edit_undo', 'Undo', onUndo),
        cell('ic_edit_redo', 'Redo', onRedo),
        cell('ic_edit_prevframe', 'Previous frame', onPrevFrame),
        // EditActivity swaps the layout's ac_ic_play for these as soon as it starts.
        Expanded(
          child: AmIconButton(
            icon: switch ((playing, looping)) {
              (true, true) => 'ic_autoreplay_pause',
              (true, false) => 'ic_pause_white_24dp',
              (false, true) => 'ac_ic_play_repeat',
              (false, false) => 'ic_play_arrow_white_24dp',
            },
            tooltip: playing ? 'Pause (Space)' : 'Play (Space)',
            onPressed: onPlay,
            onLongPress: playing ? null : onToggleLoop,
          ),
        ),
        cell('ic_edit_nextframe', 'Next frame', onNextFrame),
        Expanded(
          child: Builder(
            builder: (anchor) => AmIconButton(
              icon: 'ic_layer_copy_paste_menu',
              tooltip: 'Copy and paste',
              onPressed: () => copyPaste(anchor),
            ),
          ),
        ),
        Expanded(
          child: AmIconButton(
            icon: previewOpen
                ? 'ic_viewmode_panel_open'
                : 'ic_viewmode_panel_close',
            tooltip: 'Preview modes',
            onPressed: onPreviewModes,
          ),
        ),
      ],
    );
    return SizedBox(
      height: 46,
      child: Stack(
        children: [
          if (level case final l?)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 2,
              child: AmLevelMeter(playing: playing, level: l),
            ),
          row,
        ],
      ),
    );
  }
}

/// LevelMeterView under the play bar: from the middle out, green to yellow to red, the level
/// as a 1 dp line and the held peak behind it at 30%; all red and 2 dp high when it clips.
/// The peak holds 200 ms and falls to nothing over 800 ms (`EditActivity.tvH`).
class AmLevelMeter extends StatefulWidget {
  const AmLevelMeter({super.key, required this.playing, required this.level});

  final bool playing;
  final double Function() level;

  @override
  State<AmLevelMeter> createState() => _AmLevelMeterState();
}

class _AmLevelMeterState extends State<AmLevelMeter>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _now = ValueNotifier((0.0, 0.0));
  double _peak = 0;
  Duration _peakAt = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    if (widget.playing) _ticker.start();
  }

  @override
  void didUpdateWidget(AmLevelMeter old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_ticker.isActive) {
      _peak = 0;
      _ticker.start();
    }
  }

  void _tick(Duration t) {
    final level = widget.playing ? widget.level() : 0.0;
    final since = (t - _peakAt).inMilliseconds;
    var held = math.pow(1 - ((since - 200) / 800).clamp(0.0, 1.0), 0.3) * _peak;
    if (level > held) {
      _peak = held = level;
      _peakAt = t;
    }
    _now.value = (level, held.toDouble());
    // Stopped and the peak gone: nothing left to draw.
    if (!widget.playing && held <= 0) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _now.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(painter: _LevelPainter(_now), size: Size.infinite),
  );
}

class _LevelPainter extends CustomPainter {
  _LevelPainter(this.now) : super(repaint: now);
  final ValueNotifier<(double, double)> now;

  static const _red = Color(0xffff0000),
      _yellow = Color(0xfff3c507),
      _green = Color(0xff00ff36);

  @override
  void paint(Canvas canvas, Size size) {
    final (level, peak) = now.value;
    final cx = size.width / 2;
    final shader = const LinearGradient(
      colors: [_red, _yellow, _green, _green, _yellow, _red],
      stops: [0, 0.2, 0.4, 0.6, 0.8, 1],
    ).createShader(Offset.zero & size);
    Rect line(double v) => Rect.fromLTRB(cx - cx * v, 0.5, cx + cx * v, 1.5);
    if (peak > 0) {
      canvas.drawRect(
        line(peak),
        Paint()
          ..shader = shader
          ..color = const Color(0x4d000000),
      );
    }
    if (level >= 1) {
      canvas.drawRect(
        Rect.fromLTRB(cx - cx * level, 0, cx + cx * level, size.height),
        Paint()..color = _red,
      );
    } else if (level > 0) {
      canvas.drawRect(line(level), Paint()..shader = shader);
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) => false;
}
