import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'am_ui.dart';
import 'core/am_render.dart' show Viewer;
import 'editor_page.dart' show EditorOpener;
import 'export_page.dart' show bitrateLabel, sizeLabel;
import 'export_result_page.dart';
import 'media_import.dart';
import 'motive_settings.dart' show tr;
import 'new_project.dart';

/// The Tools tab's video tools. Each one puts the picked videos in a scene that is never kept as
/// a project, and exports it.
enum VideoTool {
  compress('Compress Video', 'Compress', 'compressed'),
  trim('Trim Video', 'Trim', 'trimmed'),
  ratio('Change Ratio', 'Convert', 'ratio'),
  merge('Merge Videos', 'Merge', 'merged');

  const VideoTool(this.title, this.action, this.suffix);
  final String title, action, suffix;
}

/// A picked video, copied into the tool's media folder.
class ToolVideo {
  const ToolVideo({
    required this.file,
    required this.name,
    required this.mime,
    required this.width,
    required this.height,
    required this.ms,
    required this.fps,
    required this.bytes,
  });

  final File file;

  /// The name the user picked it under.
  final String name;
  final String mime;
  final int width, height, ms, fps, bytes;

  String get filename => file.uri.pathSegments.last;
}

/// Copies [data] into [media] as [filename] and reads its size, length and frame rate.
Future<ToolVideo> copyToolVideo(
  String name,
  String filename,
  Stream<List<int>> data,
  Directory media,
) async {
  final mime = mediaMime(name);
  if (mime == null || !mime.startsWith('video/')) {
    throw '$name is not a video CatsLoveCut can read';
  }
  final file = File('${media.path}/$filename');
  final sink = file.openWrite();
  await sink.addStream(data);
  await sink.close();
  final info = await probeMedia(file.path, mime);
  final ms = info.ms ?? 0;
  if (info.width <= 0 || info.height <= 0 || ms <= 0) {
    throw 'could not read the size and length of $name';
  }
  // shortcut: a desk reads no frame rate and takes 30; am_media_probe could tell it.
  final fps = Platform.isAndroid
      ? ((await const MethodChannel(
                  'motive/media',
                ).invokeMethod<double>('videoFps', file.path)) ??
                30)
            .round()
            .clamp(1, 240)
      : 30;
  return ToolVideo(
    file: file,
    name: name,
    mime: mime,
    width: info.width,
    height: info.height,
    ms: ms,
    fps: fps,
    bytes: await file.length(),
  );
}

/// The scene size for [videos] at the ratio [ratio] (width, height; null keeps the first video's
/// own): the first video's shorter side stays, and both sides are even, as video encoders need.
(int, int) toolSceneSize(List<ToolVideo> videos, (int, int)? ratio) {
  final f = videos.first;
  if (ratio == null) return (f.width, f.height);
  final short = math.min(f.width, f.height);
  final (a, b) = ratio;
  int even(double x) => (x / 2).round() * 2;
  return a <= b
      ? (even(short.toDouble()), even(short * b / a))
      : (even(short * a / b), even(short.toDouble()));
}

/// The scale that makes a [w]x[h] video, placed fitting a [sw]x[sh] scene, fill it instead.
double fillScale(int w, int h, int sw, int sh) =>
    math.max(sw / w, sh / h) / math.min(sw / w, sh / h);

/// One video tool's page: its own settings, resolution and quality, a preview frame, and the
/// export, which ends on the shared result page.
class VideoToolPage extends StatefulWidget {
  const VideoToolPage({
    super.key,
    required this.tool,
    required this.videos,
    required this.opener,
    required this.dir,
  });

  final VideoTool tool;
  final List<ToolVideo> videos;
  final EditorOpener opener;

  /// The folder [videos] were copied into; the export is written next to them.
  final Directory dir;

  @override
  State<VideoToolPage> createState() => _VideoToolPageState();
}

/// AM's video resolutions by shorter side (export_page.dart `_videoResolutions`).
const _sides = [2160, 1440, 1080, 720, 540, 360, 270, 180];

/// Change Ratio's choices, as width by height.
const _ratios = [(9, 16), (1, 1), (4, 5), (16, 9)];

class _VideoToolPageState extends State<VideoToolPage>
    with SingleTickerProviderStateMixin {
  late final List<ToolVideo> _videos = [...widget.videos];
  Viewer? _viewer;

  /// Every call on the viewer, and its replacement, runs in this order: the native side takes
  /// one call at a time, and a viewer must not close under a frame being drawn.
  Future<void> _queue = Future.value();

  (int, int) _ratio = _ratios.first;
  bool _fill = true;
  bool _thirty = false;
  late int _side;

  /// AM's 1 to 100 export quality; Compress starts lower, so it gets smaller.
  late int _quality = widget.tool == VideoTool.compress ? 50 : 75;

  /// Trim's span, in ms.
  RangeValues? _range;
  ui.Image? _frame;

  /// The preview's place, in ms; it plays through the export's span with the sound.
  int _pos = 0;
  bool _playing = false;
  int _playFrom = 0;
  late final _ticker = createTicker(_tick);

  /// The newest place to draw, and whether a draw is under way: frames that fall behind are
  /// skipped rather than queued.
  int? _want;
  bool _drawing = false;

  /// Frames written and in all while exporting; null otherwise.
  (int, int)? _progress;
  Timer? _timer;
  String? _error;

  /// The export's estimated `bytes` and `video_bitrate`.
  Map<String, dynamic>? _estimate;

  int get _fps => _thirty ? 30 : _videos.map((v) => v.fps).reduce(math.max);
  int get _total => _videos.fold(0, (t, v) => t + v.ms);
  (int, int) get _scene =>
      toolSceneSize(_videos, widget.tool == VideoTool.ratio ? _ratio : null);

  /// The sides at or under the scene's own; Compress starts one step down, so it gets smaller.
  List<int> get _choices {
    final (w, h) = _scene;
    final short = math.min(w, h);
    final under = [
      for (final s in _sides)
        if (s <= short) s,
    ];
    return under.isEmpty ? [short] : under;
  }

  int _defaultSide() {
    final c = _choices;
    return widget.tool == VideoTool.compress && c.length > 1 ? c[1] : c.first;
  }

  Map<String, Object?> get _options => {
    'kind': 'video',
    'short': _side,
    'quality': _quality,
    'rate': 'full',
    if (_range case final r?) ...{
      'start_ms': r.start.round(),
      'end_ms': r.end.round(),
    },
  };

  @override
  void initState() {
    super.initState();
    _side = _defaultSide();
    if (widget.tool == VideoTool.trim) {
      _range = RangeValues(0, _total.toDouble());
    }
    _rebuild();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _viewer?.stop();
    _timer?.cancel();
    _frame?.dispose();
    _queue.whenComplete(() => _viewer?.close());
    super.dispose();
  }

  void _run(Future<void> Function() f) =>
      _queue = _queue.then((_) => f()).catchError((Object e) {
        // A failed call must not stop the ones after it.
        if (mounted) {
          setState(() => _error = '${tr('Could not make the video:')} $e');
        }
      });

  /// The span the preview plays and the export writes.
  (int, int) get _span => switch (_range) {
    final r? => (r.start.round(), r.end.round()),
    null => (0, _total),
  };

  void _show(int ms) {
    _want = ms;
    if (_drawing) return;
    _drawing = true;
    _run(() async {
      try {
        while (_want != null && mounted && _viewer != null) {
          final at = _want!;
          _want = null;
          await _drawFrame(at);
        }
      } finally {
        _drawing = false;
      }
    });
  }

  void _togglePlay() {
    final v = _viewer;
    if (v == null) return;
    if (_playing) return _stopPlay();
    final (start, end) = _span;
    _playFrom = _pos < start || _pos >= end - 50 ? start : _pos;
    setState(() => _playing = true);
    _ticker.start();
    _run(() async {
      await v.play(_playFrom);
      // Stopped before the sound started: it must not go on alone.
      if (!_playing) v.stop();
    });
  }

  void _stopPlay() {
    if (!_playing) return;
    _ticker.stop();
    _viewer?.stop();
    if (mounted) setState(() => _playing = false);
  }

  void _tick(Duration elapsed) {
    // Without sound the ticker keeps the wall clock.
    final ms = _viewer?.playMs ?? _playFrom + elapsed.inMilliseconds;
    final (_, end) = _span;
    if (ms >= end) {
      _stopPlay();
      setState(() => _pos = end);
      return _show(end);
    }
    setState(() => _pos = ms);
    _show(ms);
  }

  /// A new scene for the current videos, ratio, fill and rate, then its estimate and preview.
  void _rebuild() {
    _stopPlay();
    setState(() {
      _error = null;
      if (!_choices.contains(_side)) _side = _defaultSide();
    });
    _run(() async {
      _viewer?.close();
      _viewer = null;
      if (mounted) setState(() {});
      try {
        final (w, h) = _scene;
        final xml = newProjectXml(
          title: _videos.first.name,
          width: w,
          height: h,
          fps: _fps,
          background: 'ff000000',
        ).replaceFirst('totalTime="0"', 'totalTime="$_total"');
        final v = await widget.opener(utf8.encode(xml), widget.dir.path);
        _viewer = v;
        var at = 0;
        for (final (i, t) in _videos.indexed) {
          await v.apply({
            'op': 'add_media',
            'parent': const <int>[],
            'uri': 'amproj:${t.filename}',
            'filename': t.filename,
            'mime': t.mime,
            'width': t.width,
            'height': t.height,
            'duration_ms': t.ms,
            'size': t.bytes,
            'start_ms': at,
          });
          // The scene starts empty, so the videos are layers 1, 2 and on.
          final k = fillScale(t.width, t.height, w, h);
          if (_fill && k > 1.001) {
            await v.apply({
              'op': 'scale_by',
              'path': [i + 1],
              'by': [k, k],
            });
          }
          at += t.ms;
        }
        _measure();
        _pos = _span.$1;
        await _drawFrame(_pos);
      } catch (e) {
        if (mounted) {
          setState(() => _error = '${tr('Could not make the video:')} $e');
        }
      }
    });
  }

  void _measure() {
    try {
      _estimate = _viewer?.exportEstimate(_options);
    } catch (_) {
      _estimate = null;
    }
    if (mounted) setState(() {});
  }

  /// The preview: the scene at [ms], at most 720 wide.
  Future<void> _drawFrame(int ms) async {
    final v = _viewer;
    if (v == null) return;
    final (w, h) = _scene;
    // Smaller while playing, so more frames keep up.
    final k = math.min(1.0, (_playing ? 540 : 1080) / math.max(w, h));
    final image = await (await v.render(
      ms.clamp(0, math.max(0, _total - 50)),
      w: (w * k).round(),
      h: (h * k).round(),
    )).toImage();
    if (!mounted) return image.dispose();
    setState(() {
      _frame?.dispose();
      _frame = image;
    });
  }

  void _pick({int? side, int? quality}) {
    setState(() {
      _side = side ?? _side;
      _quality = quality ?? _quality;
    });
    _run(() async => _measure());
  }

  Future<void> _export() async {
    final v = _viewer;
    if (v == null) return;
    final f = _videos.first.name;
    final stem = f.contains('.') ? f.substring(0, f.lastIndexOf('.')) : f;
    final suffix = widget.tool == VideoTool.ratio
        ? '${_ratio.$1}x${_ratio.$2}'
        : widget.tool.suffix;
    final out = File('${widget.dir.path}/$stem-$suffix.mp4');
    _stopPlay();
    setState(() {
      _progress = (0, 0);
      _error = null;
    });
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() => _progress = v.exportProgress);
    });
    var done = false;
    String? failure;
    // Whatever is queued finishes first; nothing queued later runs until the export ends.
    final before = _queue, run = Completer<void>();
    _run(() => run.future);
    try {
      await before;
      await v.export(out.path, _options);
      done = true;
    } catch (e) {
      // Cancel stops quietly; either way the part written is dropped.
      if (e.toString() != 'cancelled') {
        failure = '${tr('Could not make the video:')} $e';
      }
      if (out.existsSync()) out.deleteSync();
    } finally {
      _timer?.cancel();
      run.complete();
    }
    if (!mounted) return;
    setState(() {
      _progress = null;
      _error = failure;
    });
    if (done) {
      await showExportResult(context, out, mime: 'video/mp4');
    }
  }

  static String _time(num ms) {
    final t = ms.round();
    final s = t ~/ 1000;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}.${t % 1000 ~/ 100}';
  }

  /// Play and pause, the place in the span, and the time, under the preview, as on the result
  /// page.
  Widget _player(bool ready) {
    final (start, end) = _span;
    final pos = _pos.clamp(start, end);
    return ColoredBox(
      color: AmColors.a11,
      child: Padding(
        padding: const EdgeInsets.only(right: 15),
        child: Row(
          children: [
            IconButton(
              tooltip: tr(_playing ? 'Pause' : 'Play'),
              onPressed: ready ? _togglePlay : null,
              icon: Icon(
                _playing ? Icons.pause : Icons.play_arrow,
                color: AmColors.w1,
                size: 30,
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: _sliderTheme,
                child: Slider(
                  value: pos.toDouble(),
                  min: start.toDouble(),
                  max: math.max(start + 1, end).toDouble(),
                  onChanged: ready
                      ? (v) {
                          _stopPlay();
                          setState(() => _pos = v.round());
                          _show(_pos);
                        }
                      : null,
                ),
              ),
            ),
            Text(
              '${_time(pos - start)} / ${_time(end - start)}',
              style: const TextStyle(
                fontSize: 13,
                color: _grey,
                fontFeatures: [ui.FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Export Resolution, as a list sheet like AM's dropdown, in the page's dark colors.
  Future<void> _pickResolution() async {
    final side = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AmColors.s8,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            for (final s in _choices)
              ListTile(
                title: Text(
                  '${s}p',
                  style: const TextStyle(fontSize: 17, color: AmColors.w1),
                ),
                trailing: s == _side
                    ? const Icon(Icons.check, color: AmColors.y1)
                    : null,
                onTap: () => Navigator.pop(context, s),
              ),
          ],
        ),
      ),
    );
    if (side != null && mounted) _pick(side: side);
  }

  @override
  Widget build(BuildContext context) {
    final tool = widget.tool;
    final busy = _progress != null;
    final ready = _viewer != null && !busy;
    final (sw, sh) = _scene;
    final (w, h) = sw < sh
        ? (_side, (sh * _side / sw / 2).round() * 2)
        : ((sw * _side / sh / 2).round() * 2, _side);
    final first = _videos.first;
    final bytes = _estimate?['bytes'] as int?;
    final bitrate = _estimate?['video_bitrate'] as int?;
    final info = tool == VideoTool.merge
        ? '${_videos.length} ${tr('videos')} · ${_time(_total)}'
              ' · ${sizeLabel(_videos.fold(0, (t, v) => t + v.bytes))}'
        : '${first.name}\n${first.width}x${first.height} · ${first.fps}fps'
              ' · ${_time(first.ms)} · ${sizeLabel(first.bytes)}';
    final rows = <Widget>[
      if (_range case final r?)
        _Row(
          label: tr('Part'),
          value:
              '${_time(r.start)} - ${_time(r.end)} (${_time(r.end - r.start)})',
          child: SliderTheme(
            data: _sliderTheme,
            child: RangeSlider(
              values: r,
              max: _total.toDouble(),
              onChanged: busy
                  ? null
                  : (v) {
                      _stopPlay();
                      if (v.end - v.start < 100) return;
                      final at = v.start != r.start ? v.start : v.end;
                      setState(() {
                        _range = v;
                        _pos = at.round();
                      });
                      _show(_pos);
                    },
              onChangeEnd: busy ? null : (_) => _run(() async => _measure()),
            ),
          ),
        ),
      if (tool == VideoTool.ratio)
        _Row(
          label: tr('Ratio'),
          child: _Segments(
            labels: [for (final r in _ratios) '${r.$1}:${r.$2}'],
            selected: _ratios.indexOf(_ratio),
            enabled: ready,
            onSelected: (i) {
              _ratio = _ratios[i];
              _rebuild();
            },
          ),
        ),
      if (tool == VideoTool.ratio || tool == VideoTool.merge)
        _Row(
          label: tr('Fit'),
          child: _Segments(
            labels: [tr('Fill (crop)'), tr('Fit (bars)')],
            selected: _fill ? 0 : 1,
            enabled: ready,
            onSelected: (i) {
              _fill = i == 0;
              _rebuild();
            },
          ),
        ),
      if (tool == VideoTool.merge)
        _Row(
          label: tr('Order'),
          value: tr('Drag to change the order.'),
          child: ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorderItem: (from, to) {
              if (!ready) return;
              _videos.insert(to, _videos.removeAt(from));
              _rebuild();
            },
            children: [
              for (final (i, v) in _videos.indexed)
                Padding(
                  key: ValueKey(v.filename),
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Material(
                    color: AmColors.s9,
                    borderRadius: BorderRadius.circular(5),
                    child: ListTile(
                      dense: true,
                      leading: Text(
                        '${i + 1}',
                        style: const TextStyle(
                          fontSize: 16,
                          color: AmColors.y1,
                        ),
                      ),
                      title: Text(
                        v.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          color: AmColors.w1,
                        ),
                      ),
                      subtitle: Text(
                        '${v.width}x${v.height} · ${_time(v.ms)}',
                        style: const TextStyle(fontSize: 13, color: _grey),
                      ),
                      trailing: ReorderableDragStartListener(
                        index: i,
                        enabled: ready,
                        child: const Padding(
                          padding: EdgeInsets.all(8),
                          child: Icon(Icons.drag_handle, color: _grey),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      Semantics(
        button: true,
        label: tr('Resolution'),
        child: InkWell(
          onTap: ready ? _pickResolution : null,
          child: SizedBox(
            height: 52,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Resolution'),
                    style: const TextStyle(fontSize: 17, color: AmColors.w1),
                  ),
                ),
                Text(
                  '${_side}p',
                  style: const TextStyle(fontSize: 15, color: AmColors.w1),
                ),
                const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(Icons.chevron_right, color: _grey),
                ),
              ],
            ),
          ),
        ),
      ),
      _Row(
        label: tr('Quality'),
        value: bitrate == null ? null : bitrateLabel(bitrate),
        child: SliderTheme(
          data: _sliderTheme,
          child: Slider(
            value: _quality.toDouble(),
            min: 1,
            max: 100,
            divisions: 99,
            semanticFormatterCallback: (v) => '${tr('Quality')} ${v.round()}',
            onChanged: ready
                ? (v) => setState(() => _quality = v.round())
                : null,
            onChangeEnd: ready ? (v) => _pick(quality: v.round()) : null,
          ),
        ),
      ),
      if (_videos.any((v) => v.fps > 30))
        SizedBox(
          height: 52,
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '30 fps',
                  style: TextStyle(fontSize: 17, color: AmColors.w1),
                ),
              ),
              Switch(
                value: _thirty,
                activeTrackColor: AmColors.y1,
                activeThumbColor: _ht,
                onChanged: ready
                    ? (on) {
                        _thirty = on;
                        _rebuild();
                      }
                    : null,
              ),
            ],
          ),
        ),
    ];
    return PhoneWidth(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: PopScope(
          canPop: !busy,
          child: Scaffold(
            backgroundColor: _ht,
            body: SafeArea(
              child: Column(
                children: [
                  SizedBox(
                    height: 48,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Text(
                          tr(tool.title),
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AmColors.w1,
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: IconButton(
                            tooltip: tr('Back'),
                            onPressed: busy
                                ? null
                                : () => Navigator.maybePop(context),
                            icon: const Icon(
                              Icons.arrow_back,
                              color: AmColors.w1,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: MediaQuery.sizeOf(context).height * 0.36,
                    child: ColoredBox(
                      color: AmColors.a11,
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: sw / sh,
                          child: _frame == null || _viewer == null
                              ? const Center(
                                  child: CircularProgressIndicator(
                                    color: AmColors.y1,
                                  ),
                                )
                              : GestureDetector(
                                  onTap: ready ? _togglePlay : null,
                                  child: RawImage(
                                    image: _frame,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                  _player(ready),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
                      children: [
                        Text(
                          info,
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.4,
                            color: _grey,
                          ),
                        ),
                        const SizedBox(height: 8),
                        ...rows,
                        if (_error case final e?)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              e,
                              style: const TextStyle(color: Color(0xffff8a80)),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    color: AmColors.s8,
                    padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '${w}x$h · ${_fps}fps'
                          '${bytes == null ? '' : ' · ${tr('about')} ${sizeLabel(bytes)}'}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 14, color: _grey),
                        ),
                        const SizedBox(height: 10),
                        if (_progress case (final done, final total))
                          SizedBox(
                            height: 52,
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      LinearProgressIndicator(
                                        value: total > 0 ? done / total : null,
                                        color: AmColors.y1,
                                        backgroundColor: AmColors.s9,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        total > 0
                                            ? '${done * 100 ~/ total}%'
                                            : tr('Starting...'),
                                        style: const TextStyle(
                                          color: AmColors.w1,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                TextButton(
                                  onPressed: _viewer?.cancelExport,
                                  style: TextButton.styleFrom(
                                    foregroundColor: AmColors.y1,
                                  ),
                                  child: Text(tr('CANCEL')),
                                ),
                              ],
                            ),
                          )
                        else
                          FilledButton(
                            onPressed: ready ? _export : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: AmColors.y1,
                              foregroundColor: _ht,
                              disabledBackgroundColor: AmColors.s9,
                              disabledForegroundColor: _grey,
                              minimumSize: const Size.fromHeight(52),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(5),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            child: Text(tr(tool.action)),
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
    );
  }
}

/// AM's HT, the page's background and the text on Y1.
const _ht = Color(0xff1e2239);

/// Secondary text on the dark page; AM's S1 reaches only 4.1:1 on HT, this grey passes AA.
const _grey = Color(0xffbfc0c3);

/// AM's export sliders: a Y1 track and a light thumb, on the dark page's S9.
const _sliderTheme = SliderThemeData(
  trackHeight: 2.5,
  activeTrackColor: AmColors.y1,
  inactiveTrackColor: AmColors.s9,
  disabledActiveTrackColor: Color(0xff5c5e68),
  disabledInactiveTrackColor: AmColors.s9,
  thumbColor: Color(0xfff3f3f3),
  disabledThumbColor: Color(0xff9a9ba3),
  thumbShape: RoundSliderThumbShape(enabledThumbRadius: 9, elevation: 2),
  overlayShape: RoundSliderOverlayShape(overlayRadius: 18),
  trackShape: RectangularSliderTrackShape(),
  rangeTrackShape: RectangularRangeSliderTrackShape(),
);

/// A settings row as on AM's export page: a 17 sp label, a small value on the right, the control
/// below.
class _Row extends StatelessWidget {
  const _Row({required this.label, required this.child, this.value});

  final String label;
  final String? value;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(fontSize: 17, color: AmColors.w1),
              ),
            ),
            if (value case final v?)
              Flexible(
                child: Text(
                  v,
                  textAlign: TextAlign.end,
                  style: const TextStyle(fontSize: 13, color: _grey),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );
}

/// AM's segmented buttons in the dark colors: an S9 strip, the chosen one Y1 with HT text.
class _Segments extends StatelessWidget {
  const _Segments({
    required this.labels,
    required this.selected,
    required this.onSelected,
    required this.enabled,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Container(
    height: 48,
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: AmColors.s9,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      children: [
        for (final (i, label) in labels.indexed)
          Expanded(
            child: Semantics(
              inMutuallyExclusiveGroup: true,
              checked: i == selected,
              child: TextButton(
                onPressed: enabled ? () => onSelected(i) : null,
                style: TextButton.styleFrom(
                  backgroundColor: i == selected
                      ? AmColors.y1
                      : Colors.transparent,
                  foregroundColor: i == selected ? _ht : AmColors.w1,
                  disabledForegroundColor: i == selected ? _ht : _grey,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size.fromHeight(42),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(5),
                  ),
                  textStyle: const TextStyle(fontSize: 14),
                ),
                child: Text(label, maxLines: 1),
              ),
            ),
          ),
      ],
    ),
  );
}
