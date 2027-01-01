import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'am_color_picker.dart';
import 'am_panels.dart';
import 'am_ui.dart';
import 'core/project_source.dart';

/// AM's frame rates (SceneKt.STANDARD_FRAME_RATES).
const newProjectFps = [12, 15, 18, 20, 24, 25, 30, 48, 50, 60];

/// AM's resolutions by their short side, with the names its dropdown shows.
const newProjectResolutions = {
  2160: '2160p (4k)',
  1440: '1440p (QHD)',
  1080: '1080p (FHD)',
  720: '720p (HD)',
  540: '540p (SD)',
  360: '360p',
  270: '270p',
};

/// AM's preset ratios, in the order of create_project_fragment.xml.
const newProjectRatios = [(16, 9), (9, 16), (4, 5), (1, 1), (4, 3)];

/// AM's background choices (persist/Tuh.B, scene/SolidColor), as `#AARRGGBB`.
const newProjectBackgrounds = {
  'Black': 'ff000000',
  'White': 'ffffffff',
  'Light Grey': 'ffd9d9d9',
  'Green': 'ff00b140',
  'Blue': 'ff0047bb',
  'Transparent': '00000000',
};

/// The scene size for a ratio at a resolution: the short side is the resolution.
(int, int) newProjectSize((int, int) ratio, int resolution) {
  final (a, b) = ratio;
  return a >= b
      ? ((resolution * a / b).round(), resolution)
      : (resolution, (resolution * b / a).round());
}

/// An empty project in the form of AM's own empty export (fixtures 01-empty.xml).
String newProjectXml({
  required String title,
  required int width,
  required int height,
  required int fps,
  required String background,
  DateTime? now,
}) {
  final t = const HtmlEscape(HtmlEscapeMode.attribute).convert(title);
  final modified = (now ?? DateTime.now()).millisecondsSinceEpoch;
  return "<?xml version='1.0' encoding='UTF-8' ?>\n"
      '<scene title="$t" width="$width" height="$height" exportWidth="$width" '
      'exportHeight="$height" precompose="dynamicResolution" bgcolor="#$background" '
      'totalTime="0" fps="$fps" modifiedTime="$modified" ffver="106" '
      'retime="freeze" retimeAdaptFPS="false" />\n';
}

abstract final class _C {
  static const w4 = Color(0xffedeef0);
  static const a2 = Color(0xff1e2239);
  static const p5 = Color(0xff8c8e93);
  // AM's P5 captions reach only 3:1 on W4; this grey reaches WCAG AA.
  static const caption = Color(0xff6b6d76);
  // AM's P5 timer reaches only 3.6:1 on S9; this grey reaches WCAG AA.
  static const timer = Color(0xffa3a5aa);
}

/// A project's title, size, frame rate and `AARRGGBB` background.
typedef ProjectSettings = ({
  String title,
  int width,
  int height,
  int fps,
  String background,
});

/// The sheet's last picks, as AM keeps them (newProjectAspect, newProjectRes, newProjectFps,
/// newProjectBg); the ratio and the background by their place in the lists above.
final _lastRatio = AmIntPref('new_project_ratio', 0);
final _lastResolution = AmIntPref('new_project_resolution', 1080);
final _lastFps = AmIntPref('new_project_fps', 30);
final _lastBackground = AmIntPref('new_project_background', 0);

/// AM's New Project sheet (create_project_fragment.xml). Pops with the chosen settings, or null.
/// shortcut: AM's Element type, custom size, precompose and retiming are left out; add them
/// when a project needs them.
class NewProjectSheet extends StatefulWidget {
  const NewProjectSheet({super.key});

  @override
  State<NewProjectSheet> createState() => _NewProjectSheetState();
}

class _NewProjectSheetState extends State<NewProjectSheet> {
  final _title = TextEditingController(text: 'New Project');

  (int, int) get _ratio => newProjectRatios[_lastRatio.value];
  int get _resolution => _lastResolution.value;
  int get _fps => _lastFps.value;
  String get _background =>
      newProjectBackgrounds.keys.elementAt(_lastBackground.value);

  @override
  void initState() {
    super.initState();
    Future.wait([
      for (final p in [_lastRatio, _lastResolution, _lastFps, _lastBackground])
        p.ready,
    ]).then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  (int, int) get _size => newProjectSize(_ratio, _resolution);

  void _create() {
    final title = _title.text.trim().isEmpty
        ? 'New Project'
        : _title.text.trim();
    final (w, h) = _size;
    Navigator.of(context).pop((
      title: title,
      width: w,
      height: h,
      fps: _fps,
      background: newProjectBackgrounds[_background]!,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final (w, h) = _size;
    const label = TextStyle(fontSize: 15, color: _C.a2);
    Widget row(Widget left, Widget field) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Expanded(child: left),
          SizedBox(width: 180, height: 45, child: field),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(30, 40, 30, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _title,
                    textInputAction: TextInputAction.done,
                    style: const TextStyle(fontSize: 15, color: _C.a2),
                    decoration: InputDecoration(
                      hintText: 'Project title',
                      hintStyle: const TextStyle(color: _C.caption),
                      enabledBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: _C.a2),
                      ),
                      focusedBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: _C.a2, width: 2),
                      ),
                      suffixIcon: IconButton(
                        tooltip: 'Clear title field',
                        onPressed: _title.clear,
                        icon: const AmIcon('ac_ic_clearfield', width: 20),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 56,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final r in newProjectRatios)
                          _RatioButton(
                            ratio: r,
                            selected: r == _ratio,
                            onTap: () => setState(
                              () => _lastRatio.set(newProjectRatios.indexOf(r)),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  row(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Resolution', style: label),
                        const Text(
                          'Composition Size',
                          style: TextStyle(fontSize: 9, color: _C.caption),
                        ),
                        Text(
                          '$w × $h',
                          style: const TextStyle(
                            fontSize: 9,
                            color: _C.caption,
                          ),
                        ),
                      ],
                    ),
                    _Dropdown<int>(
                      label: 'Resolution',
                      value: _resolution,
                      items: newProjectResolutions,
                      onSelected: (v) => setState(() => _lastResolution.set(v)),
                    ),
                  ),
                  row(
                    const Text('Frame Rate', style: label),
                    _Dropdown<int>(
                      label: 'Frame Rate',
                      value: _fps,
                      items: {for (final f in newProjectFps) f: '$f fps'},
                      onSelected: (v) => setState(() => _lastFps.set(v)),
                    ),
                  ),
                  row(
                    const Text('Background', style: label),
                    _Dropdown<String>(
                      label: 'Background',
                      value: _background,
                      items: {for (final b in newProjectBackgrounds.keys) b: b},
                      swatch: (b) => Color(
                        int.parse(newProjectBackgrounds[b]!, radix: 16),
                      ),
                      onSelected: (v) => setState(
                        () => _lastBackground.set(
                          newProjectBackgrounds.keys.toList().indexOf(v),
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _create,
                      style: TextButton.styleFrom(
                        foregroundColor: _C.a2,
                        minimumSize: const Size(48, 48),
                        textStyle: const TextStyle(
                          fontFamily: 'SpaceGrotesk',
                          fontSize: 17,
                        ),
                      ),
                      child: const Text('CREATE PROJECT'),
                    ),
                  ),
                  const SizedBox(height: 36),
                  Center(
                    child: IconButton(
                      tooltip: 'Cancel',
                      iconSize: 60,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const AmIcon('ic_close_thin'),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One of AM's ratio presets (Es.QR): a frame of the ratio's shape around its name, Y1 when
/// chosen. A null [ratio] is the custom-size button, a square with a pencil.
class _RatioButton extends StatelessWidget {
  const _RatioButton({
    required this.ratio,
    required this.selected,
    required this.onTap,
  });

  final (int, int)? ratio;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (a, b) = ratio ?? (1, 1);
    // project_preset_base_dimension: the short side is 31 dp.
    const base = 31.0;
    final w = a >= b ? base * a / b : base;
    final h = a >= b ? base : base * b / a;
    return Semantics(
      button: true,
      selected: selected,
      label: ratio == null ? 'Custom size' : 'Aspect ratio $a:$b',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          width: w,
          height: 56,
          child: Center(
            child: Container(
              width: w,
              height: h,
              decoration: BoxDecoration(
                color: selected ? AmColors.y1 : AmColors.w1,
                border: Border.all(color: _C.a2),
                borderRadius: BorderRadius.circular(2),
              ),
              alignment: Alignment.center,
              // The icon at half alpha until chosen; the name at a third of the short side, in dp.
              child: ratio == null
                  ? Opacity(
                      opacity: selected ? 1 : 0.5,
                      child: const AmIcon(
                        'ac_ic_custom_aspect_icononly',
                        width: 14,
                      ),
                    )
                  : Text(
                      '$a:$b',
                      textScaler: TextScaler.noScaling,
                      style: const TextStyle(fontSize: base / 3, color: _C.a2),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// AM's white dropdown field (spinner_bg_white) with its dark S9 list.
class _Dropdown<T> extends StatelessWidget {
  const _Dropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.onSelected,
    this.swatch,
  });

  final String label;
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onSelected;
  final Color Function(T)? swatch;

  Widget _swatch(T v) => Container(
    width: 20,
    height: 20,
    margin: const EdgeInsets.only(right: 10),
    decoration: BoxDecoration(
      color: swatch!(v),
      borderRadius: BorderRadius.circular(3),
      border: Border.all(color: _C.p5),
    ),
  );

  @override
  Widget build(BuildContext context) => PopupMenuButton<T>(
    tooltip: label,
    initialValue: value,
    color: AmColors.s9,
    onSelected: onSelected,
    itemBuilder: (_) => [
      for (final e in items.entries)
        PopupMenuItem(
          value: e.key,
          child: Row(
            children: [
              if (swatch != null) _swatch(e.key),
              Text(e.value, style: const TextStyle(color: AmColors.w1)),
            ],
          ),
        ),
    ],
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: AmColors.w1,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          if (swatch != null) _swatch(value),
          Expanded(
            child: Text(
              items[value]!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, color: _C.a2),
            ),
          ),
          const AmIcon('ic_dropdown', width: 14),
        ],
      ),
    ),
  );
}

/// Opens the sheet in AM's look: W4 with 20 dp top corners.
/// [taken] are the titles in use; a new project never repeats one (see [newTitle]).
Future<PickedProject?> showNewProjectSheet(
  BuildContext context, {
  Set<String> taken = const {},
}) async {
  final s = await showModalBottomSheet<ProjectSettings>(
    context: context,
    isScrollControlled: true,
    backgroundColor: _C.w4,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => const NewProjectSheet(),
  );
  if (s == null) return null;
  final title = newTitle(s.title, taken);
  final xml = newProjectXml(
    title: title,
    width: s.width,
    height: s.height,
    fps: s.fps,
    background: s.background,
  );
  return PickedProject('$title.xml', utf8.encode(xml));
}

/// [title] when free, else "[title] 1", "[title] 2" and up: the first one not in [taken].
String newTitle(String title, Set<String> taken) {
  if (!taken.contains(title)) return title;
  for (var n = 1; ; n++) {
    if (!taken.contains('$title $n')) return '$title $n';
  }
}

/// Kj4.resolutionIntList: the editor's resolutions, with 180p.
const _settingsResolutions = {...newProjectResolutions, 180: '180p'};

/// Db.newProjectCustomSizeLink: whether the custom width and height keep their ratio.
final _sizeLink = AmPref('new_project_custom_size_link', true);

/// Kj4.WK's line: formatTimeMillis "hh:mm:ss", which drops the hours under one.
String amEditTimeText(int ms) {
  final s = ms ~/ 1000;
  String two(int n) => n.toString().padLeft(2, '0');
  final hours = s >= 3600 ? '${two(s ~/ 3600)}:' : '';
  return 'Total Edit Time: $hours${two(s ~/ 60 % 60)}:${two(s % 60)}';
}

/// AM's Project Settings in the editor (project_settings_fragment.xml, wGw/Kj4): a 330 dp S9
/// panel on the Bl1_a30 shade. Every pick changes the project at once through [onChanged].
/// On a [desk] it is a popover under the top bar's settings button instead, so the preview
/// stays in view while the ratio changes.
Future<void> showAmProjectSettings(
  BuildContext context, {
  required ProjectSettings current,
  required ValueChanged<ProjectSettings> onChanged,
  required int Function() editTime,
  VoidCallback? onStats,
  bool desk = false,
}) {
  Widget panel(BuildContext _) => AmProjectSettings(
    current: current,
    onChanged: onChanged,
    editTime: editTime,
    onStats: onStats,
  );
  if (desk) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (c) => Align(
        alignment: Alignment.topRight,
        // Under the 42 dp top bar, its right edge under the settings button.
        child: Padding(
          padding: const EdgeInsets.only(top: 46, right: 44),
          child: Material(
            color: AmColors.s9,
            elevation: 8,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(width: 400, child: panel(c)),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: const Color(0x4c000000),
    backgroundColor: AmColors.s9,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: panel,
  );
}

/// The panel [showAmProjectSettings] opens.
/// shortcut: AM's Element and group settings (precompose, retiming) are left out; add them with
/// element projects.
class AmProjectSettings extends StatefulWidget {
  const AmProjectSettings({
    super.key,
    required this.current,
    required this.onChanged,
    required this.editTime,
    this.onStats,
  });

  /// CatsLoveCut's Project Stats (not in AM), offered beside the edit time.
  final VoidCallback? onStats;

  final ProjectSettings current;
  final ValueChanged<ProjectSettings> onChanged;

  /// The project's total edit time in ms; the panel reads it every second, as Kj4.WK does.
  final int Function() editTime;

  @override
  State<AmProjectSettings> createState() => _AmProjectSettingsState();
}

class _AmProjectSettingsState extends State<AmProjectSettings> {
  late var _s = widget.current;
  // Null is AM's "-1:-1": the custom size, with width and height fields.
  late (int, int)? _aspect = _aspectOf(_s.width, _s.height);
  late final _width = TextEditingController(text: '${_s.width}');
  late final _height = TextEditingController(text: '${_s.height}');
  late final Timer _clock;

  /// Kj4.onViewCreated: a preset only at a listed resolution, matched in AM's order.
  static (int, int)? _aspectOf(int w, int h) {
    if (!_settingsResolutions.containsKey(math.min(w, h))) return null;
    if (h * 16 ~/ 9 == w) return (16, 9);
    if (h * 9 ~/ 16 == w) return (9, 16);
    if (h * 4 ~/ 3 == w) return (4, 3);
    if (w == h) return (1, 1);
    if (h * 4 ~/ 5 == w) return (4, 5);
    return null;
  }

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    _sizeLink.ready.then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  void _set({int? width, int? height, int? fps, String? background}) {
    final s = (
      title: _s.title,
      width: width ?? _s.width,
      height: height ?? _s.height,
      fps: fps ?? _s.fps,
      background: background ?? _s.background,
    );
    setState(() => _s = s);
    _width.text = '${s.width}';
    _height.text = '${s.height}';
    widget.onChanged(s);
  }

  /// Kj4.mC: the short side at [res], the other from the ratio; the custom one makes a square.
  void _resolution(int res) {
    final (a, b) = _aspect ?? (1, 1);
    final (w, h) = a < b ? (res, b * res ~/ a) : (a * res ~/ b, res);
    _set(width: w, height: h);
  }

  /// Kj4.B7 and vS: a new ratio keeps the short side, or 1080 when a custom size had none listed.
  void _pickRatio((int, int)? r) {
    if (r == _aspect) return;
    final was = _aspect;
    setState(() => _aspect = r);
    final short = math.min(_s.width, _s.height);
    _resolution(
      was == null && !_settingsResolutions.containsKey(short) ? 1080 : short,
    );
  }

  /// Kj4.FRI: a custom size between 32 and 4096 applies, anything else is put back with a note.
  void _customSize() {
    final w = int.tryParse(_width.text) ?? 0,
        h = int.tryParse(_height.text) ?? 0;
    if (w >= 32 && h >= 32 && w <= 4096 && h <= 4096) {
      if (w != _s.width || h != _s.height) _set(width: w, height: h);
      return;
    }
    _width.text = '${_s.width}';
    _height.text = '${_s.height}';
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Project Resolution'),
        content: const Text('Please enter a value between 32 and 4096.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Kj4.cv and nfj: with the link on, typing one side sets the other at the scene's ratio.
  void _linked(TextEditingController other, String v, double ratio) {
    final n = int.tryParse(v);
    if (n == null || n <= 0 || !_sizeLink.value) return;
    other.text = '${(n * ratio).round()}';
  }

  static const _label = TextStyle(fontSize: 15, color: AmColors.w1);

  Widget _row(String label, Widget field) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(label, textScaler: TextScaler.noScaling, style: _label),
        ),
        SizedBox(width: 180, height: 37, child: field),
      ],
    ),
  );

  /// One of AM's white spinners (spinner_bg_white) and its A2 menu.
  Widget _spinner(
    String label,
    String text,
    List<(String, VoidCallback?)> items,
    int? checked, {
    List<Widget>? swatches,
    Widget? swatch,
  }) => Builder(
    builder: (c) => Semantics(
      button: true,
      label: label,
      value: text,
      excludeSemantics: true,
      child: Material(
        color: AmColors.w1,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => showAmPopupMenu(
            c,
            items,
            width: 180,
            a2: true,
            checked: checked,
            leading: swatches,
          ),
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: swatch == null ? 10 : 6,
              end: 10,
            ),
            child: Row(
              children: [
                if (swatch != null) ...[swatch, const SizedBox(width: 5)],
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: TextScaler.noScaling,
                    style: const TextStyle(fontSize: 15, color: _C.a2),
                  ),
                ),
                const AmIcon(
                  'ac_dropdown_indicator',
                  width: 13,
                  height: 7,
                  color: _C.a2,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  /// ColorKt.makeSwatch: 8/60 corners and a 3/60 #44000000 ring around the color.
  static Widget _swatch(String argb, double size) => Container(
    decoration: BoxDecoration(
      border: Border.all(color: const Color(0x44000000), width: size / 20),
      borderRadius: BorderRadius.circular(size * 8 / 60),
    ),
    child: amSwatch(
      int.parse(argb, radix: 16),
      size * 0.9,
      size * 8 / 60 - size / 20,
    ),
  );

  Widget _sizeField(
    String label,
    TextEditingController c,
    TextEditingController other,
    double ratio,
  ) => SizedBox(
    width: 68,
    child: TextField(
      controller: c,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      textInputAction: TextInputAction.done,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 18, color: _C.a2),
      onChanged: (v) => _linked(other, v, ratio),
      onSubmitted: (_) => _customSize(),
      onTapOutside: (_) {
        FocusScope.of(context).unfocus();
        _customSize();
      },
      decoration: InputDecoration(
        semanticCounterText: label,
        hintText: label,
        hintStyle: const TextStyle(fontSize: 0),
        filled: true,
        fillColor: AmColors.w1,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide.none,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final short = math.min(s.width, s.height);
    final resolutions = _settingsResolutions.keys.toList();
    final backgrounds = newProjectBackgrounds.entries.toList();
    final bgIndex = backgrounds.indexWhere((e) => e.value == s.background);
    final linked = _sizeLink.value;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 330,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                child: IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  // A 20 dp button 10 dp in; centerInside keeps the 16 dp icon at its size.
                  padding: const EdgeInsets.all(12),
                  constraints: const BoxConstraints(),
                  icon: const AmIcon(
                    'ac_ic_cancel',
                    width: 16,
                    color: AmColors.w1,
                  ),
                ),
              ),
              Positioned(
                left: 30,
                right: 30,
                top: 40,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: 56,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              for (final r in [...newProjectRatios, null])
                                _RatioButton(
                                  ratio: r,
                                  selected: r == _aspect,
                                  onTap: () => _pickRatio(r),
                                ),
                            ],
                          ),
                        ),
                        _row(
                          'Resolution',
                          _aspect == null
                              ? Row(
                                  children: [
                                    _sizeField(
                                      'Width',
                                      _width,
                                      _height,
                                      s.height / s.width,
                                    ),
                                    Expanded(
                                      child: Semantics(
                                        button: true,
                                        toggled: linked,
                                        label: 'Link width and height',
                                        excludeSemantics: true,
                                        child: InkResponse(
                                          onTap: () => setState(
                                            () => _sizeLink.set(!linked),
                                          ),
                                          child: AmIcon(
                                            linked
                                                ? 'ic_projectsetup_link'
                                                : 'ic_projectsetup_unlink',
                                            width: 28,
                                          ),
                                        ),
                                      ),
                                    ),
                                    _sizeField(
                                      'Height',
                                      _height,
                                      _width,
                                      s.width / s.height,
                                    ),
                                  ],
                                )
                              : _spinner('Resolution', '${short}p', [
                                  for (final r in resolutions)
                                    (
                                      _settingsResolutions[r]!,
                                      () => _resolution(r),
                                    ),
                                ], resolutions.indexOf(short)),
                        ),
                        _row(
                          'Frame Rate',
                          _spinner(
                            'Frame Rate',
                            '${s.fps} fps',
                            [
                              for (final f in newProjectFps)
                                ('$f fps', () => _set(fps: f)),
                            ],
                            newProjectFps.indexOf(s.fps),
                          ),
                        ),
                        _row(
                          'Background',
                          _spinner(
                            'Background',
                            bgIndex < 0
                                ? '#${s.background.toUpperCase()}'
                                : backgrounds[bgIndex].key,
                            [
                              for (final e in backgrounds)
                                (e.key, () => _set(background: e.value)),
                            ],
                            bgIndex,
                            swatch: _swatch(s.background, 24),
                            swatches: [
                              for (final e in backgrounds) _swatch(e.value, 26),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 15,
                right: 15,
                bottom: 15,
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      amEditTimeText(widget.editTime()),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12, color: _C.timer),
                    ),
                    if (widget.onStats case final stats?) ...[
                      const SizedBox(width: 16),
                      TextButton(
                        onPressed: stats,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          foregroundColor: AmColors.w1,
                        ),
                        child: const Text(
                          'Project Stats',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
