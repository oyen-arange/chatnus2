import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'am_timeline.dart' show formatTime;
import 'am_ui.dart';

/// What the Export & Share page asks for: a render, the XML, or the current frame.
sealed class ExportChoice {}

/// A video, GIF or image sequence; [options] go to `Viewer.export` as they are.
class ExportRender extends ExportChoice {
  ExportRender(this.kind, this.options);

  final ExportKind kind;
  final Map<String, Object?> options;
}

class ExportXml extends ExportChoice {}

/// An AM project package (`.amproj`): the project and its media in one file AM imports.
class ExportPackage extends ExportChoice {}

class ExportFrame extends ExportChoice {}

enum ExportKind { video, gif, images }

enum ExportRate { low, reduced, full }

/// One item's settings, AM's `QR.cv` record: the shorter side, frame rate, codec, quality and
/// image format.
class ExportSettings {
  ExportSettings({
    required this.short,
    this.rate = ExportRate.full,
    this.hevc = false,
    this.quality = 50,
    this.jpeg = false,
  });

  int short;
  ExportRate rate;
  bool hevc;
  int quality;
  bool jpeg;

  Map<String, Object?> toJson() => {
    'short': short,
    'rate': rate.name,
    'hevc': hevc,
    'quality': quality,
    'jpeg': jpeg,
  };

  static ExportSettings? fromJson(Object? j) {
    if (j is! Map) return null;
    final short = j['short'], quality = j['quality'];
    if (short is! int || quality is! int) return null;
    return ExportSettings(
      short: short,
      rate: ExportRate.values.asNameMap()[j['rate']] ?? ExportRate.full,
      hevc: j['hevc'] == true,
      quality: quality.clamp(0, 100),
      jpeg: j['jpeg'] == true,
    );
  }
}

/// The part of the scene to export, in ms: CatsLoveCut's export preview (AM always exports all).
typedef ExportRange = ({int startMs, int endMs});

/// Where the items' settings are kept between exports (AM: the `videoExportInfo`,
/// `gifExportInfo` and `imgSeExportInfo` preferences).
Future<File> _settingsFile() async =>
    File('${(await getApplicationSupportDirectory()).path}/export_settings');

/// The saved settings by item name (video, gif, images); empty when there are none.
Future<Map<String, Object?>> loadExportSettings() async {
  try {
    final f = await _settingsFile();
    if (!f.existsSync()) return {};
    return (jsonDecode(await f.readAsString()) as Map).cast<String, Object?>();
  } on Object {
    return {};
  }
}

/// `QR.Lz.wgr`: the export frame rate, in frames per 100 s.
int rateFphs(int fphs, ExportRate rate) {
  final r = switch ((rate, fphs <= 1500)) {
    (ExportRate.full, _) => fphs,
    (ExportRate.low, true) => fphs ~/ 3,
    (ExportRate.reduced, true) => fphs * 2 ~/ 3,
    (ExportRate.low, false) => fphs ~/ 4,
    (ExportRate.reduced, false) => fphs ~/ 2,
  };
  return r < 1 ? 1 : r;
}

/// AM's size label (`Av.Hf9` with a forced decimal): 876b, 10.5KB, 12.0MB, truncated.
String sizeLabel(int bytes) => _amUnits(bytes, 'b', ['KB', 'MB', 'GB']);

/// AM's bitrate label (`Av.wgr`): 8.0mbps, 512.0kbps.
String bitrateLabel(int bps) => _amUnits(bps, 'bps', ['kbps', 'mbps', 'gbps']);

String _amUnits(int n, String base, List<String> units) {
  if (n < 1024) return '$n$base';
  var d = 1024;
  var i = 0;
  while (i < 2 && n >= d * 1024) {
    d *= 1024;
    i++;
  }
  final whole = n ~/ d;
  return '$whole.${(n - whole * d) * 10 ~/ d}${units[i]}';
}

/// AM's video resolutions (`QR.Mo`): the shorter side and its label.
const _videoResolutions = {
  2160: '2160p (4k)',
  1440: '1440p (QHD)',
  1080: '1080p (FHD)',
  720: '720p (HD)',
  540: '540p (SD)',
  360: '360p',
  270: '270p',
  180: '180p',
};

/// AM's GIF sizes (`H9.Nk`), kept to those within the scene.
const _gifSides = [
  2160, 1440, 1080, 1024, 1000, 720, 640, 540, 512, 480, 400, 360, 320, //
  256, 200, 180, 150, 100, 80, 64,
];

abstract final class _C {
  static const ht = Color(0xff1e2239);
  static const w4 = Color(0xffedeef0);
  static const g3 = Color(0xffd8d8d8);
  static const a9 = Color(0xff202332);
  static const p2 = Color(0xffbfc0c3);
  static const p5 = Color(0xff8c8e93);
  static const arrow = Color(0xffa4a4a4);
  // AM's notes use G3 #d8d8d8, under 2:1 on white; this grey reaches WCAG AA.
  static const note = Color(0xff6b6d76);
}

enum _Item { video, frame, images, gif, package, xml }

/// AM's Export & Share page (`QR.DU`, export_list_popup_frag), without its cloud items (Upload
/// to Cloud, the template switch), plus CatsLoveCut's XML item and export range. AM uploads its
/// Project Package to Alight Cloud; CatsLoveCut's is the same file, saved or shared instead.
/// Each item with an arrow has AM's settings page. Pops with an [ExportChoice].
class ExportPage extends StatefulWidget {
  const ExportPage({
    super.key,
    required this.width,
    required this.height,
    required this.fphs,
    required this.durationMs,
    required this.estimate,
    required this.xmlBytes,
    this.packageBytes,
    this.freeSpace,
    this.saved = const {},
    this.range,
    this.onRange,
    this.frameAt,
    this.hevcEncoder,
  });

  /// The scene's size and frame rate (frames per 100 s).
  final int width, height, fphs;
  final int durationMs;

  /// `Viewer.exportEstimate`: `bytes` and `video_bitrate` for export options.
  final Map<String, dynamic> Function(Map<String, Object?> options) estimate;
  final int xmlBytes;

  /// The project XML and its media files; null when not known.
  final int? packageBytes;

  /// Free bytes on the phone; null where it is not known.
  final int? freeSpace;

  /// From [loadExportSettings].
  final Map<String, Object?> saved;

  /// The export range the editor keeps, null for the whole scene, and where a new one goes.
  final ExportRange? range;
  final ValueChanged<ExportRange?>? onRange;

  /// The scene's picture at a time, small, for the range's ends.
  final Future<ui.Image> Function(int ms)? frameAt;

  /// Whether the phone has an H.265 encoder for a frame size (AM disables the button if not).
  final Future<bool> Function(int w, int h)? hevcEncoder;

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends State<ExportPage> {
  late final int _sceneShort = widget.width < widget.height
      ? widget.width
      : widget.height;

  /// The item used last, which AM does not keep.
  late _Item _item =
      _Item.values.asNameMap()[widget.saved['item']] ?? _Item.video;

  /// The settings page shown, or null for the list.
  _Item? _page;

  /// The video size picked last, or null for the scene's own. AM resets it to the scene's
  /// each time (DU:1405) and keeps the rest.
  late int? _videoShort = switch (widget.saved['videoShort']) {
    final int s when _videoResolutions.containsKey(s) => s,
    _ => null,
  };
  late final _video = () {
    final s =
        ExportSettings.fromJson(widget.saved['video']) ??
        ExportSettings(short: 0);
    return s..short = _videoShort ?? _sceneShort;
  }();
  late final _images = _clamped('images', 360, ExportRate.reduced, 80);
  late final _gif = _clamped('gif', 180, ExportRate.reduced, 50);

  /// The size saved for images and GIF before clamping to the scene, written back unless the
  /// user picks another (DU:1258).
  final _savedShort = <String, int>{};
  late ExportRange? _range = widget.range;
  final _hevcOk = <(int, int), bool>{};

  ExportSettings _clamped(String key, int short, ExportRate rate, int q) {
    final s =
        ExportSettings.fromJson(widget.saved[key]) ??
        ExportSettings(short: short, rate: rate, quality: q);
    _savedShort[key] = s.short;
    if (s.short > _sceneShort) s.short = _sceneShort;
    return s;
  }

  @override
  void dispose() {
    unawaited(_save());
    super.dispose();
  }

  Future<void> _save() async {
    Map<String, Object?> j(String key, ExportSettings s) {
      final m = s.toJson();
      final kept = _savedShort[key];
      if (kept != null) m['short'] = kept;
      return m;
    }

    try {
      await (await _settingsFile()).writeAsString(
        jsonEncode({
          'item': _item.name,
          'videoShort': _videoShort,
          'video': _video.toJson(),
          'images': j('images', _images),
          'gif': j('gif', _gif),
        }),
      );
    } on Object {
      // Losing the settings only brings back the defaults next time.
    }
  }

  ExportSettings? _settings(_Item item) => switch (item) {
    _Item.video => _video,
    _Item.images => _images,
    _Item.gif => _gif,
    _ => null,
  };

  ExportKind? _kind(_Item item) => switch (item) {
    _Item.video => ExportKind.video,
    _Item.images => ExportKind.images,
    _Item.gif => ExportKind.gif,
    _ => null,
  };

  /// `DU.Fh`: the export size for shorter side [s].
  (int, int) _size(int s) {
    final w = widget.width, h = widget.height;
    return w > h ? (w * s ~/ h, s) : (s, h * s ~/ w);
  }

  Map<String, Object?> _options(_Item item) => {
    'kind': _kind(item)!.name,
    ..._settings(item)!.toJson(),
    if (_range case final r?) ...{'start_ms': r.startMs, 'end_ms': r.endMs},
  };

  int _fps(ExportSettings s) => rateFphs(widget.fphs, s.rate) ~/ 100;

  String _estimate(_Item item) => switch (item) {
    _Item.xml => sizeLabel(widget.xmlBytes),
    _Item.package => sizeLabel(widget.packageBytes ?? widget.xmlBytes),
    _Item.frame => sizeLabel(widget.width * widget.height),
    _ => sizeLabel(widget.estimate(_options(item))['bytes'] as int),
  };

  String _note(_Item item) {
    switch (item) {
      case _Item.video:
        return 'MP4 ${_videoResolutions[_video.short] ?? '${_video.short}p'} '
            '${_fps(_video)}fps';
      case _Item.images:
        final label = _resolutions(_Item.images)[_images.short] ?? '';
        return '${_images.jpeg ? 'JPEG' : 'PNG'} $label ${_fps(_images)}fps';
      case _Item.gif:
        final (w, h) = _size(_gif.short);
        return '${w}x$h ${_fps(_gif)}fps';
      case _Item.frame:
        return '';
      case _Item.xml:
        return 'for workflow integrations';
      case _Item.package:
        // AM opens a package's media from the gallery copies (_galleryCopies).
        return Platform.isAndroid
            ? '.amproj for Alight Motion; media are also copied to the gallery'
            : '.amproj with all media';
    }
  }

  /// The resolution list of an item: AM's video list with the scene's own side, or for GIF
  /// the sizes within the scene.
  Map<int, String> _resolutions(_Item item) {
    if (item == _Item.gif) {
      final sorted = {
        ..._gifSides,
        _sceneShort,
      }.where((s) => s <= _sceneShort).toList()..sort((a, b) => b - a);
      return {
        for (final s in sorted)
          s: () {
            final (w, h) = _size(s);
            return '${w}x$h';
          }(),
      };
    }
    final all = {..._videoResolutions};
    all.putIfAbsent(_sceneShort, () => '${_sceneShort}p');
    final keys = all.keys.toList()..sort((a, b) => b - a);
    return {for (final k in keys) k: all[k]!};
  }

  void _pick(_Item item, int short) {
    setState(() {
      _settings(item)!.short = short;
      if (item == _Item.video) {
        _videoShort = short == _sceneShort ? null : short;
      }
      if (item == _Item.images) _savedShort.remove('images');
      if (item == _Item.gif) _savedShort.remove('gif');
    });
    _checkHevc();
  }

  void _checkHevc() {
    final check = widget.hevcEncoder;
    final size = _size(_video.short);
    if (check == null || _hevcOk.containsKey(size)) return;
    check(size.$1, size.$2).then((ok) {
      if (mounted) setState(() => _hevcOk[size] = ok);
    }, onError: (Object _) {});
  }

  void _open(_Item item) {
    setState(() {
      _item = item;
      _page = item;
    });
    if (item == _Item.video) _checkHevc();
  }

  void _export() {
    final ExportChoice choice = switch (_item) {
      _Item.xml => ExportXml(),
      _Item.package => ExportPackage(),
      _Item.frame => ExportFrame(),
      final i => ExportRender(_kind(i)!, _options(i)),
    };
    Navigator.pop(context, choice);
  }

  Future<void> _editRange() async {
    final r = await showModalBottomSheet<ExportRange?>(
      context: context,
      backgroundColor: AmColors.w1,
      isScrollControlled: true,
      builder: (_) => _RangeSheet(
        range: _range ?? (startMs: 0, endMs: widget.durationMs),
        durationMs: widget.durationMs,
        fphs: widget.fphs,
        frameAt: widget.frameAt,
      ),
    );
    if (r == null || !mounted) return;
    // The whole scene is no range.
    final whole = r.startMs <= 0 && r.endMs >= widget.durationMs;
    setState(() => _range = whole ? null : r);
    widget.onRange?.call(_range);
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return PhoneWidth(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark,
        child: Theme(
          data: ThemeData(
            brightness: Brightness.light,
            fontFamily: 'SpaceGrotesk',
            colorScheme: ColorScheme.fromSeed(seedColor: _C.ht, primary: _C.ht),
          ),
          child: PopScope(
            canPop: page == null,
            onPopInvokedWithResult: (popped, _) {
              if (!popped) setState(() => _page = null);
            },
            child: Scaffold(
              backgroundColor: _C.w4,
              body: SafeArea(
                child: Column(
                  children: [
                    _header(page),
                    const Divider(height: 0.7, thickness: 0.7, color: _C.g3),
                    Expanded(
                      // AM slides the incoming panel 135 dp in over 200 ms (DU.Tb).
                      child: TweenAnimationBuilder<double>(
                        key: ValueKey(page),
                        tween: Tween(begin: page == null ? -135 : 135, end: 0),
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.decelerate,
                        builder: (_, x, child) => Transform.translate(
                          offset: Offset(x, 0),
                          child: child,
                        ),
                        child: page == null ? _list() : _settingsPage(page),
                      ),
                    ),
                    Container(
                      color: AmColors.w1,
                      padding: const EdgeInsets.fromLTRB(15, 12, 15, 15),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (page == null && _kind(_item) != null) _rangeRow(),
                          SizedBox(
                            width: double.infinity,
                            child: TextButton(
                              onPressed: _export,
                              style: TextButton.styleFrom(
                                backgroundColor: _C.ht,
                                foregroundColor: AmColors.y1,
                                padding: const EdgeInsets.all(12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                textStyle: const TextStyle(
                                  fontFamily: 'SpaceGrotesk',
                                  fontSize: 20,
                                ),
                              ),
                              child: const Text('Export'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(_Item? page) => Container(
    height: 49,
    color: AmColors.w1,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: page == null
              ? IconButton(
                  tooltip: 'Cancel',
                  onPressed: () => Navigator.pop(context),
                  icon: const AmIcon('ac_ic_cancel', color: _C.ht),
                )
              : IconButton(
                  tooltip: 'Back',
                  onPressed: () => setState(() => _page = null),
                  icon: const AmIcon('ac_ic_back', color: Colors.black),
                ),
        ),
        Text(switch (page) {
          null => 'Export & Share',
          _Item.video => 'Video',
          _Item.images => 'Image Sequence',
          _ => 'GIF',
        }, style: const TextStyle(fontSize: 17, color: _C.ht)),
      ],
    ),
  );

  /// Available Space and File size, in equal rows on white.
  Widget _estimates() {
    final free = widget.freeSpace;
    return Container(
      color: AmColors.w1,
      padding: const EdgeInsets.symmetric(horizontal: 15),
      child: Column(
        children: [
          if (free != null)
            Expanded(child: _Estimate('Available Space', sizeLabel(free))),
          Expanded(child: _Estimate('File size (estimate)', _estimate(_item))),
        ],
      ),
    );
  }

  Widget _list() => Column(
    children: [
      // AM's weights: the estimates 1, the list 4.
      Expanded(child: _estimates()),
      Expanded(
        flex: 4,
        child: ListView(
          padding: const EdgeInsets.all(10),
          children: [
            _option(
              _Item.video,
              'ic_export_video',
              'Video',
              below: _Dropdown(
                label: 'Export Resolution',
                items: _resolutions(_Item.video),
                value: _video.short,
                onSelected: (s) => _pick(_Item.video, s),
              ),
            ),
            _option(
              _Item.frame,
              'ic_export_currentframe',
              'Current Frame as PNG',
            ),
            _option(_Item.images, 'ic_export_imagesequence', 'Image Sequence'),
            _option(_Item.gif, 'ic_export_gif', 'GIF'),
            _option(_Item.package, 'ic_export_package', 'Project Package'),
            _option(_Item.xml, 'ic_export_xml', 'XML'),
          ],
        ),
      ),
    ],
  );

  Widget _option(_Item item, String icon, String title, {Widget? below}) {
    final note = _note(item);
    final arrow = _settings(item) != null;
    return _Option(
      icon: icon,
      title: title,
      note: note.isEmpty ? null : note,
      selected: _item == item,
      onTap: () => setState(() => _item = item),
      onArrow: arrow ? () => _open(item) : null,
      below: below,
    );
  }

  Widget _rangeRow() {
    final r = _range;
    final text = r == null
        ? 'All'
        : '${formatTime(r.startMs, widget.fphs)} – '
              '${formatTime(r.endMs, widget.fphs)}';
    return Semantics(
      button: true,
      label: 'Export range',
      child: InkWell(
        onTap: _editRange,
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Range',
                  style: TextStyle(fontSize: 16, color: _C.ht),
                ),
              ),
              Text(
                text,
                style: TextStyle(
                  fontSize: 14,
                  color: r == null ? _C.p5 : _C.ht,
                  fontFeatures: const [ui.FontFeature.tabularFigures()],
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(left: 12, right: 4),
                child: AmIcon(
                  'ic_export_arrow_right',
                  width: 6,
                  height: 12,
                  color: _C.arrow,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// AM's settings page for [item] (DU.Z): rows of equal height under the estimates.
  Widget _settingsPage(_Item item) {
    final s = _settings(item)!;
    final video = item == _Item.video;
    final images = item == _Item.images;
    final hevcOk = _hevcOk[_size(_video.short)] ?? true;
    final rows = <Widget>[
      _estimates(),
      _Row(
        label: 'Export Resolution',
        child: _Dropdown(
          label: 'Export Resolution',
          card: true,
          items: _resolutions(item),
          value: s.short,
          onSelected: (v) => _pick(item, v),
        ),
      ),
      if (video)
        _Row(
          label: 'Codec',
          child: _Segments(
            labels: const ['H.264/AVC', 'H.265/HEVC'],
            selected: s.hevc ? 1 : 0,
            enabled: [true, hevcOk],
            onSelected: (i) => setState(() => s.hevc = i == 1),
          ),
        ),
      if (images)
        _Row(
          label: 'Format',
          child: _Segments(
            labels: const ['PNG', 'JPEG'],
            selected: s.jpeg ? 1 : 0,
            onSelected: (i) => setState(() => s.jpeg = i == 1),
          ),
        ),
      _Row(
        label: 'Frame Rate',
        value: '${_fps(s)}fps',
        child: _Segments(
          labels: const ['LOW', 'REDUCED', 'FULL'],
          selected: s.rate.index,
          onSelected: (i) => setState(() => s.rate = ExportRate.values[i]),
        ),
      ),
      // GIF keeps the quality row's space but hides it (DU:1703).
      Visibility(
        visible: item != _Item.gif,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: _quality(item, s),
      ),
      if (item == _Item.gif) const SizedBox.shrink(),
    ];
    return Column(
      children: [
        for (final (i, r) in rows.indexed)
          Expanded(
            child: i == 0
                ? r
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    child: r,
                  ),
          ),
      ],
    );
  }

  Widget _quality(_Item item, ExportSettings s) {
    final video = item == _Item.video;
    final enabled = video || (item == _Item.images && s.jpeg);
    final value = video
        ? bitrateLabel(widget.estimate(_options(item))['video_bitrate'] as int)
        : '${s.quality}';
    const small = TextStyle(fontSize: 13, color: _C.p5);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Quality',
                style: TextStyle(fontSize: 17, color: _C.ht),
              ),
            ),
            Text(value, style: small),
          ],
        ),
        const Row(
          children: [
            Expanded(child: Text('Low', style: small)),
            Text('High', style: small),
          ],
        ),
        SizedBox(
          height: 35,
          child: SliderTheme(
            data: const SliderThemeData(
              trackHeight: 2.5,
              activeTrackColor: AmColors.y1,
              inactiveTrackColor: _C.a9,
              disabledActiveTrackColor: Color(0xff5c5e68),
              disabledInactiveTrackColor: _C.a9,
              thumbColor: Color(0xfff3f3f3),
              disabledThumbColor: Color(0xfff3f3f3),
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: 9,
                disabledThumbRadius: 9,
                elevation: 2,
              ),
              overlayShape: RoundSliderOverlayShape(overlayRadius: 18),
              trackShape: RectangularSliderTrackShape(),
            ),
            child: Slider(
              value: s.quality.toDouble().clamp(video ? 1 : 0, 100),
              min: video ? 1 : 0,
              max: 100,
              divisions: video ? 99 : 100,
              label: null,
              semanticFormatterCallback: (v) => 'Quality ${v.round()}',
              onChanged: enabled
                  ? (v) => setState(() => s.quality = v.round())
                  : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// One of AM's estimate rows: a 17 sp label with its value on the right.
class _Estimate extends StatelessWidget {
  const _Estimate(this.label, this.value);

  final String label, value;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(label, style: const TextStyle(fontSize: 17, color: _C.ht)),
      ),
      Text(value, style: const TextStyle(fontSize: 17, color: _C.ht)),
    ],
  );
}

/// A settings row: a 17 sp label (and a small value on the right) over its control.
class _Row extends StatelessWidget {
  const _Row({required this.label, required this.child, this.value});

  final String label;
  final String? value;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 17, color: _C.ht),
            ),
          ),
          if (value case final v?)
            Text(v, style: const TextStyle(fontSize: 13, color: _C.p5)),
        ],
      ),
      const SizedBox(height: 7),
      child,
    ],
  );
}

/// AM's segmented buttons: a white card, the chosen one HT with Y1 text.
class _Segments extends StatelessWidget {
  const _Segments({
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.enabled,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final List<bool>? enabled;

  @override
  Widget build(BuildContext context) => Container(
    height: 44,
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: AmColors.w1,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      children: [
        for (final (i, label) in labels.indexed) ...[
          if (i > 0) const SizedBox(width: 1),
          Expanded(
            child: Semantics(
              inMutuallyExclusiveGroup: true,
              checked: i == selected,
              child: TextButton(
                onPressed: (enabled?[i] ?? true) ? () => onSelected(i) : null,
                style: TextButton.styleFrom(
                  backgroundColor: i == selected ? _C.ht : Colors.transparent,
                  foregroundColor: i == selected ? AmColors.y1 : _C.ht,
                  disabledForegroundColor: _C.p2,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size.fromHeight(38),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(5),
                  ),
                  textStyle: const TextStyle(
                    fontFamily: 'SpaceGrotesk',
                    fontSize: 14,
                  ),
                ),
                child: FittedBox(child: Text(label)),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// AM's ResolutionDropdown: the chosen label and an arrow; a white card on settings pages.
class _Dropdown extends StatelessWidget {
  const _Dropdown({
    required this.label,
    required this.items,
    required this.value,
    required this.onSelected,
    this.card = false,
  });

  final String label;
  final Map<int, String> items;
  final int value;
  final ValueChanged<int> onSelected;
  final bool card;

  @override
  Widget build(BuildContext context) => Material(
    color: card ? AmColors.w1 : Colors.transparent,
    borderRadius: BorderRadius.circular(5),
    child: PopupMenuButton<int>(
      tooltip: label,
      initialValue: value,
      color: AmColors.s9,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final e in items.entries)
          PopupMenuItem(
            value: e.key,
            child: Text(e.value, style: const TextStyle(color: AmColors.w1)),
          ),
      ],
      child: SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  items[value] ?? '${value}p',
                  style: const TextStyle(fontSize: 15, color: _C.ht),
                ),
              ),
              const AmIcon('ac_dropdown_indicator', width: 14, height: 9),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Option extends StatelessWidget {
  const _Option({
    required this.icon,
    required this.title,
    required this.note,
    required this.selected,
    required this.onTap,
    this.onArrow,
    this.below,
  });

  final String icon, title;
  final String? note;
  final bool selected;
  final VoidCallback? onTap;

  /// The arrow on the right, to the item's settings page.
  final VoidCallback? onArrow;

  /// Shown under the item, past a W4 line, as AM's quick options are.
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final note = this.note;
    return Padding(
      padding: const EdgeInsets.all(5),
      child: Material(
        color: AmColors.w1,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    inMutuallyExclusiveGroup: true,
                    checked: selected,
                    enabled: enabled,
                    child: Opacity(
                      opacity: enabled ? 1 : 0.5,
                      child: InkWell(
                        onTap: onTap,
                        child: SizedBox(
                          height: 70,
                          child: Row(
                            children: [
                              // purchase_option_radio: a ring, or Y1 inside a thick HT ring.
                              Padding(
                                padding: const EdgeInsets.all(16),
                                child: Container(
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: selected ? AmColors.y1 : null,
                                    border: Border.all(
                                      color: _C.ht,
                                      width: selected ? 4.5 : 1.5,
                                    ),
                                  ),
                                ),
                              ),
                              AmIcon(icon, width: 22, height: 22, color: _C.ht),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      title,
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                        color: _C.ht,
                                      ),
                                    ),
                                    if (note != null)
                                      Text(
                                        note,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: _C.note,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (onArrow case final open?)
                  Semantics(
                    button: true,
                    label: '$title settings',
                    child: InkWell(
                      onTap: open,
                      child: const SizedBox(
                        width: 38,
                        height: 70,
                        child: Center(
                          child: AmIcon(
                            'ic_export_arrow_right',
                            width: 6,
                            height: 12,
                            color: _C.arrow,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (below != null) ...[
              const Divider(height: 2, thickness: 2, color: _C.w4),
              below!,
            ],
          ],
        ),
      ),
    );
  }
}

/// CatsLoveCut's export range: the part of the scene to export, with its first and last frames.
class _RangeSheet extends StatefulWidget {
  const _RangeSheet({
    required this.range,
    required this.durationMs,
    required this.fphs,
    required this.frameAt,
  });

  final ExportRange range;
  final int durationMs, fphs;
  final Future<ui.Image> Function(int ms)? frameAt;

  @override
  State<_RangeSheet> createState() => _RangeSheetState();
}

class _RangeSheetState extends State<_RangeSheet> {
  late var _start = widget.range.startMs.toDouble();
  late var _end = widget.range.endMs.toDouble();

  /// The time of the frame at or before [ms], so the ends land on frames.
  int _frame(double ms) {
    final f = (ms * widget.fphs / 100000).floor();
    return (f * 100000 / widget.fphs).ceil();
  }

  @override
  Widget build(BuildContext context) {
    final total = (widget.durationMs < 1 ? 1 : widget.durationMs).toDouble();
    final start = _frame(_start), end = _frame(_end);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(15, 16, 15, 15),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Export Range',
              style: TextStyle(fontSize: 17, color: _C.ht),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: _End('Start', start, widget.fphs, widget.frameAt),
                ),
                const SizedBox(width: 12),
                Expanded(
                  // The last frame shown is the one before the end.
                  child: _End(
                    'End',
                    end,
                    widget.fphs,
                    widget.frameAt,
                    shownMs: (end - 100000 / widget.fphs).ceil().clamp(
                      start,
                      end,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SliderTheme(
              data: const SliderThemeData(
                trackHeight: 2.5,
                activeTrackColor: AmColors.y1,
                inactiveTrackColor: _C.a9,
                thumbColor: _C.ht,
                rangeTrackShape: RectangularRangeSliderTrackShape(),
              ),
              child: RangeSlider(
                values: RangeValues(
                  _start.clamp(0, total),
                  _end.clamp(0, total),
                ),
                max: total.toDouble(),
                semanticFormatterCallback: (v) =>
                    formatTime(_frame(v), widget.fphs),
                onChanged: (v) => setState(() {
                  _start = v.start;
                  _end = v.end;
                }),
              ),
            ),
            Text(
              '${((end - start) / 1000).toStringAsFixed(1)}s of '
              '${(widget.durationMs / 1000).toStringAsFixed(1)}s',
              style: const TextStyle(fontSize: 13, color: _C.p5),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(context, (
                      startMs: 0,
                      endMs: widget.durationMs,
                    )),
                    style: TextButton.styleFrom(
                      foregroundColor: _C.ht,
                      padding: const EdgeInsets.all(12),
                    ),
                    child: const Text('All', style: TextStyle(fontSize: 17)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextButton(
                    onPressed: end > start
                        ? () => Navigator.pop(context, (
                            startMs: start,
                            endMs: _end >= total ? widget.durationMs : end,
                          ))
                        : null,
                    style: TextButton.styleFrom(
                      backgroundColor: _C.ht,
                      foregroundColor: AmColors.y1,
                      padding: const EdgeInsets.all(12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                    child: const Text('Done', style: TextStyle(fontSize: 17)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One end of the range: its frame and time.
class _End extends StatefulWidget {
  const _End(this.label, this.ms, this.fphs, this.frameAt, {this.shownMs});

  final String label;
  final int ms, fphs;
  final int? shownMs;
  final Future<ui.Image> Function(int ms)? frameAt;

  @override
  State<_End> createState() => _EndState();
}

class _EndState extends State<_End> {
  ui.Image? _image;
  int? _loaded, _wanted;
  bool _busy = false;

  int get _at => widget.shownMs ?? widget.ms;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_End old) {
    super.didUpdateWidget(old);
    _load();
  }

  /// One render at a time; the latest time wins.
  Future<void> _load() async {
    final frameAt = widget.frameAt;
    _wanted = _at;
    if (frameAt == null || _busy || _loaded == _wanted) return;
    _busy = true;
    final ms = _wanted!;
    try {
      final img = await frameAt(ms);
      if (!mounted) return img.dispose();
      setState(() {
        _image?.dispose();
        _image = img;
        _loaded = ms;
      });
    } on Object {
      _loaded = ms;
    } finally {
      _busy = false;
    }
    if (mounted && _wanted != _loaded) unawaited(_load());
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Container(
        height: 120,
        decoration: BoxDecoration(
          color: _C.a9,
          borderRadius: BorderRadius.circular(5),
        ),
        clipBehavior: Clip.antiAlias,
        child: _image == null
            ? null
            : RawImage(image: _image, fit: BoxFit.contain),
      ),
      const SizedBox(height: 6),
      Text(
        '${widget.label} ${formatTime(widget.ms, widget.fphs)}',
        style: const TextStyle(
          fontSize: 13,
          color: _C.ht,
          fontFeatures: [ui.FontFeature.tabularFigures()],
        ),
      ),
    ],
  );
}
