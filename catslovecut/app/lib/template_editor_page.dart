// AM's Template editor (TemplateImportPreviewActivity): swap a template's pictures and videos
// for the user's own, then go on to the timeline. Spec: re/notes/template-editor-spec.md.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'am_ui.dart';
import 'core/am_render.dart';
import 'media_import.dart';
import 'motive_settings.dart' show logError;

const _white = Color(0xffffffff);
const _navy = Color(0xff1f2238);
const _yellow = Color(0xffffcd4b);
const _track = Color(0xffcccccc);
const _label = Color(0xff8d8d8d);
const _grip = Color(0xff6f749e);
const _gripDrag = Color(0xffef7937);
const _accent = Color(0xff03dac6);

TextStyle _sg(double size, FontWeight weight, {Color color = _navy}) =>
    TextStyle(
      fontFamily: 'SpaceGrotesk',
      fontSize: size,
      fontWeight: weight,
      color: color,
    );

/// AM's `formatTimeMillis`: minutes, seconds and hundredths, as 00:19:91.
String templateTime(int ms) {
  ms = math.max(0, ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(ms ~/ 60000)}:${two(ms ~/ 1000 % 60)}:${two(ms % 1000 ~/ 10)}';
}

/// A layer filled with media, at any depth, with its times on the main timeline.
typedef MediaSlot = ({
  List<int> path,
  int start,
  int end,
  String uri,
  bool video,
  int inMs,
  int outMs,
});

/// Every layer with a media fill (MED.H8: groups' contents too, hidden ones too, no audio).
List<MediaSlot> mediaSlots(List<Layer> layers, [int offset = 0]) => [
  for (final l in layers) ...[
    if (l.fill['type'] == 'media' && l.fill['media'] is String)
      (
        path: l.path,
        start: offset + l.startMs,
        end: offset + l.endMs,
        uri: l.fill['media'] as String,
        video: l.fill['media_video'] == true,
        inMs: l.inMs,
        outMs: l.outMs,
      ),
    // shortcut: a group's own retiming and speed are ignored, as is fine for AM's templates.
    ...mediaSlots(l.children, offset + l.startMs),
  ],
];

/// One "Replace media" card: a media file the template uses, however many layers show it.
class TemplateCard {
  TemplateCard(
    this.originalUri, {
    required this.video,
    required this.durationMs,
  }) : uri = originalUri;

  final String originalUri;
  final bool video;

  /// MED.R2g / MED.b2X: an image's longest layer, or the stretch of video the layers use.
  final int durationMs;

  /// The media shown now (the replacement once there is one) and how it fits its layers.
  String uri;
  String mode = 'fill';

  /// Whether [uri] is a video; the chip and icon keep the slot's kind, as AM's do.
  late bool showsVideo = video;

  bool get replaced => uri != originalUri;
}

/// MED.H8: sorted by start then end, one card per media file, in first-use order.
List<TemplateCard> templateCards(List<MediaSlot> slots) {
  final sorted = [...slots]
    ..sort(
      (a, b) => a.start != b.start ? a.start.compareTo(b.start) : a.end - b.end,
    );
  final cards = <String, TemplateCard>{};
  for (final s in sorted) {
    if (cards.containsKey(s.uri)) continue;
    final same = slots.where((o) => o.uri == s.uri);
    final int ms;
    if (s.video) {
      final last = same
          .map((o) => math.min(_out(o), o.inMs + o.end - o.start))
          .reduce(math.max);
      ms = last - same.map((o) => o.inMs).reduce(math.min);
    } else {
      ms = same.map((o) => o.end - o.start).reduce(math.max);
    }
    cards[s.uri] = TemplateCard(s.uri, video: s.video, durationMs: ms);
  }
  return cards.values.toList();
}

// An out point of 0 means the video runs to the layer's end.
int _out(MediaSlot s) => s.outMs > 0 ? s.outMs : s.inMs + s.end - s.start;

/// RIG.F and RIG.TRi: the edits that put [media] (what `set_media_fill` takes) in every layer
/// of [targets], fitted by FILL. A video's in and out points move so it starts at [trimStart];
/// one shorter than [usage] runs out early. The layers keep their times and transform.
List<Map<String, Object?>> replaceOps(
  List<MediaSlot> targets,
  Map<String, Object?> media, {
  required int usage,
  int trimStart = 0,
}) {
  final video = '${media['mime']}'.startsWith('video/');
  final length = media['duration_ms'] as int? ?? 0;
  final minIn = targets.map((t) => t.inMs).reduce(math.min);
  return [
    for (final t in targets)
      {
        'op': 'set_media_fill',
        'path': t.path,
        ...media,
        'mode': 'fill',
        if (video) ..._trim(t, length, usage, minIn, trimStart),
      },
  ];
}

Map<String, int> _trim(MediaSlot t, int length, int usage, int minIn, int at) {
  final len = t.end - t.start;
  final image = !t.video;
  if (length < usage) {
    return {
      'in_ms': image ? 0 : math.min(t.inMs - minIn, length),
      'out_ms': image
          ? math.min(len, length)
          : math.min(math.min(t.inMs + len, _out(t)) - minIn, length),
    };
  }
  return {
    'in_ms': image ? at : t.inMs - minIn + at,
    'out_ms': image ? at + len : at + _out(t) - minIn,
  };
}

/// What Continue to Timeline hands back: the project, and the media picked for it (file name in
/// the project's media folder -> where the file waits now).
class TemplateResult {
  TemplateResult(this.xml, this.files);
  final Uint8List xml;
  final Map<String, String> files;
}

/// AM's Template editor on [viewer], an open copy of a template. Pops a [TemplateResult] on
/// Continue to Timeline, or null on Exit. [mediaDir] is the template's media folder: picked
/// files get names it does not use, since they will join it.
class TemplateEditorPage extends StatefulWidget {
  const TemplateEditorPage({
    super.key,
    required this.viewer,
    this.mediaDir,
    this.mediaPicker = pickMedia,
    this.prober = probeMedia,
    this.holdDir,
  });

  final Viewer viewer;
  final String? mediaDir;
  final MediaPicker mediaPicker;
  final Future<({int width, int height, int? ms})> Function(
    String path,
    String mime,
  )
  prober;

  /// Where picked media wait until Continue (the app's temporary folder by default).
  final Directory? holdDir;

  @override
  State<TemplateEditorPage> createState() => _TemplateEditorPageState();
}

class _TemplateEditorPageState extends State<TemplateEditorPage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  Viewer get _v => widget.viewer;

  List<MediaSlot> _initial = const [], _slots = const [];
  List<TemplateCard> _cards = const [];
  final _thumbs = <String, ui.Image?>{};
  int? _selected;
  List<(int, int)> _highlights = const [];

  /// AM's dialogs switch at the first card tap: Next stops asking, Exit starts asking.
  bool _tapped = false, _loaded = false;

  final _files = <String, String>{};
  ui.Image? _frame;
  String? _error;
  int _ms = 0, _playFrom = 0;
  DateTime _playStarted = DateTime(0);
  bool _dragging = false, _rendering = false, _disposed = false, _busy = false;
  int? _pending;
  int _inFlight = 0;
  Size _previewPx = Size.zero;

  bool get _playing => _ticker.isActive;
  int get _endMs => math.max(0, _v.durationMs - 1);

  // The editor's way to draw (EditorPage): on Android into a native surface, which the
  // viewer fills itself, else through images.
  static const _surface = MethodChannel('motive/surface');
  bool _direct = Platform.isAndroid;
  int? _texture;
  (int, int)? _surfaceSize;
  Future<void>? _released;
  bool _presented = false;

  /// While playing, frames are drawn at 1/[_divisor] size when they take too long.
  int _divisor = 1, _frames = 0;
  double _avgMs = 0;

  @override
  void initState() {
    super.initState();
    if (_direct) {
      // The app came back from the background with a new surface.
      surfaceOwner = this;
      _surface.setMethodCallHandler((call) async {
        if (call.method == 'redraw' && !_disposed) _show(_ms);
      });
    }
    _load();
  }

  Future<void> _load() async {
    try {
      _initial = _slots = mediaSlots(await _call((v) => v.layers(0)));
    } catch (e) {
      if (!_disposed) {
        setState(() => _error = 'Could not read the template: $e');
      }
      return;
    }
    if (_disposed) return;
    setState(() {
      _loaded = true;
      _cards = templateCards(_initial);
      if (_cards.isNotEmpty) {
        _selected = 0;
        _highlights = _spans(_cards.first.uri);
      }
    });
    for (final c in _cards) {
      _thumb(c);
    }
  }

  Future<void> _thumb(TemplateCard c) async {
    final uri = c.uri;
    try {
      final f = await _call(
        (v) => v.mediaThumb(uri, 0, video: c.showsVideo, max: 320),
      );
      final image = await f?.toImage();
      if (_disposed) return image?.dispose();
      setState(() => _thumbs[uri] = image);
    } catch (_) {
      if (!_disposed) setState(() => _thumbs[uri] = null);
    }
  }

  /// The viewer closes once the page is gone and its last call has ended.
  Future<T> _call<T>(Future<T> Function(Viewer v) f) async {
    _inFlight++;
    try {
      return await f(_v);
    } finally {
      _inFlight--;
      if (_disposed && _inFlight == 0) _close();
    }
  }

  void _close() {
    final released = _released;
    if (released == null) {
      _v.close();
    } else {
      released.whenComplete(_v.close);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker.dispose();
    _v.stop();
    // Next opens the editor before this page closes: its surface and handler stay.
    if (surfaceOwner == this) {
      surfaceOwner = null;
      _surface.setMethodCallHandler(null);
    }
    if (_texture != null) {
      _released = _surface.invokeMethod<void>('release', _texture);
    }
    if (_inFlight == 0) _close();
    _frame?.dispose();
    for (final i in _thumbs.values) {
      i?.dispose();
    }
    super.dispose();
  }

  // ---- Playback (PH): tap the preview to play or pause; seeking pauses.

  void _togglePlay() {
    if (_playing) {
      _stopPlay();
      return _show(_ms);
    }
    _playFrom = _ms >= _endMs ? 0 : _ms;
    _playStarted = DateTime.now();
    _ticker.start();
    _call((v) => v.play(_playFrom)).then((_) {
      if (!_disposed && !_playing) _v.stop();
    }, onError: (Object _) {});
    setState(() {});
  }

  void _stopPlay() {
    _ticker.stop();
    _v.stop();
  }

  void _seek(int ms) {
    if (_playing) _stopPlay();
    _show(ms.clamp(0, _endMs));
  }

  void _tick(Duration elapsed) {
    final ms = _v.playMs ?? _playFrom + elapsed.inMilliseconds;
    if (ms >= _endMs) {
      _stopPlay();
      return _show(_endMs);
    }
    _show(ms);
  }

  void _show(int ms) {
    setState(() => _ms = ms);
    if (_rendering) {
      _pending = ms;
      return;
    }
    _renderLoop(ms);
  }

  /// EditorPage._renderLoop: seeks that come while a frame is drawn are drawn ahead, as play
  /// is, and the last one again plainly.
  Future<void> _renderLoop(int ms) async {
    _rendering = true;
    int? next = ms;
    var streamed = false;
    while (next != null && !_disposed) {
      _pending = null;
      final at = next;
      final ahead = _playing || streamed;
      try {
        final (w, h) = _frameSize();
        final watch = Stopwatch()..start();
        ui.Image? image;
        if (_direct) {
          _texture ??= await _surface.invokeMethod<int>('create');
          if (_disposed) break;
          if (_surfaceSize != (w, h)) {
            final ok = await _surface.invokeMethod<bool>('size', {
              'viewer': _v.address,
              'width': w,
              'height': h,
            });
            _surfaceSize = ok == true ? (w, h) : null;
          }
          if (_disposed) break;
          if (_surfaceSize == null) await _leaveWindow();
          if (_disposed) break;
        }
        if (_direct) {
          await _call((v) => v.present(at, ahead: ahead));
        } else {
          final frame = await _call((v) => v.render(at, w: w, h: h));
          image = await frame.toImage();
        }
        if (_disposed) {
          image?.dispose();
          break;
        }
        if (_playing) _adapt(watch.elapsedMilliseconds);
        setState(() {
          if (image != null) {
            _frame?.dispose();
            _frame = image;
          }
          _presented = true;
          _error = null;
        });
      } catch (e) {
        if (_disposed) break;
        setState(() => _error = 'Could not render: $e');
      }
      next = _pending;
      streamed = next != null && _direct;
      if (next == null && ahead && !_playing) next = at;
    }
    _rendering = false;
  }

  /// The GPU refused the window (Android 9 on a PowerVR, issue 1): this page's frames come back
  /// as images from now on, as on a desk. Slower, but they show.
  Future<void> _leaveWindow() async {
    try {
      await _call((v) => v.present(_ms));
    } catch (e) {
      logError('Template editor: preview drawn as images: $e');
    }
    if (_disposed) return;
    final id = _texture;
    _texture = null;
    _direct = false;
    await (_released = _surface.invokeMethod<void>('release', id));
  }

  (int, int) _frameSize() {
    var scale = _previewPx.isEmpty
        ? 1.0
        : math.min(
            1.0,
            math.min(
              _previewPx.width / _v.width,
              _previewPx.height / _v.height,
            ),
          );
    if (_playing) scale /= _divisor;
    return (
      math.max(1, (_v.width * scale).round()),
      math.max(1, (_v.height * scale).round()),
    );
  }

  void _adapt(int ms) {
    _frames++;
    _avgMs += (ms - _avgMs) / _frames;
    if (_frames <= 3) return;
    if (_avgMs > 45 && _divisor < 3) {
      _divisor++;
      _avgMs /= 2;
      _frames = 0;
    } else if (_avgMs < 25 && _divisor > 1) {
      _divisor--;
      _avgMs *= 2;
      _frames = 0;
    }
  }

  // ---- Cards (3.1 to 3.4)

  /// ROW.l: where media [uri] is on screen, on the main timeline.
  List<(int, int)> _spans(String uri) => [
    for (final s in _slots)
      if (s.uri == uri && s.end >= 0) (s.start, s.end),
  ];

  Future<void> _tapCard(int i) async {
    if (_busy) return;
    if (i == _selected) return _replace(_cards[i]);
    HapticFeedback.lightImpact();
    final spans = _spans(_cards[i].uri);
    setState(() {
      _tapped = true;
      _selected = i;
      _highlights = spans;
    });
    if (spans.isNotEmpty) _seek(spans.map((s) => s.$1).reduce(math.min));
  }

  Future<void> _replace(TemplateCard c) async {
    if (_playing) _stopPlay();
    final picked = await widget.mediaPicker(false);
    if (picked == null || _disposed) return;
    final mime = mediaMime(picked.name);
    if (mime == null || mime.startsWith('audio/')) {
      return _say('Not replaced: ${picked.name} is not a picture or video');
    }
    setState(() => _busy = true);
    try {
      final media = await _hold(picked.name, picked.data, mime);
      final usage = c.durationMs;
      final length = media['duration_ms'] as int? ?? 0;
      final video = mime.startsWith('video/');
      final targets = [
        for (final s in _initial)
          if (s.uri == c.originalUri) s,
      ];
      // shortcut: AM lets the user pick which part of a video much longer than the slot to
      // use (its trim sheet); here the video always starts at its beginning.
      for (final op in replaceOps(targets, media, usage: usage)) {
        await _call((v) => v.apply(op));
      }
      _slots = mediaSlots(await _call((v) => v.layers(0)));
      if (_disposed) return;
      final old = c.uri;
      setState(() {
        c.uri = media['uri'] as String;
        c.mode = 'fill';
        c.showsVideo = video;
        if (old != c.originalUri) _thumbs.remove(old)?.dispose();
      });
      _thumb(c);
      _show(_ms);
      if (video && usage - 300 > length) await _frozen();
    } catch (e) {
      _say('Not replaced: $e');
    } finally {
      if (!_disposed) setState(() => _busy = false);
    }
  }

  /// Copies the picked file to the hold folder under a name the project's media does not use,
  /// and tells the viewer where it is.
  Future<Map<String, Object?>> _hold(
    String fileName,
    Stream<List<int>> data,
    String mime,
  ) async {
    final dir =
        widget.holdDir ??
        Directory('${(await getTemporaryDirectory()).path}/template-media');
    await dir.create(recursive: true);
    final dot = fileName.lastIndexOf('.');
    final stem = fileName.substring(0, dot).replaceAll(RegExp(r'[/\\:]'), '_');
    final ext = fileName.substring(dot);
    bool used(String n) =>
        _files.containsKey(n) ||
        File('${dir.path}/$n').existsSync() ||
        (widget.mediaDir != null && File('${widget.mediaDir}/$n').existsSync());
    var name = '$stem$ext';
    for (var i = 1; used(name); i++) {
      name = '$stem-$i$ext';
    }
    final file = File('${dir.path}/$name');
    final sink = file.openWrite();
    await sink.addStream(data);
    await sink.close();
    _files[name] = file.path;
    final info = await widget.prober(file.path, mime);
    final uri = 'amproj:$name';
    _v.mediaFile(uri, file.path);
    return {
      'uri': uri,
      'filename': name,
      'mime': mime,
      'width': info.width,
      'height': info.height,
      'duration_ms': info.ms,
      'size': await file.length(),
    };
  }

  /// The crop button (3.6): FILL -> FIT -> STRETCH on every layer of the selected card.
  Future<void> _cycleMode(TemplateCard c) async {
    const next = {'fill': 'fit', 'fit': 'stretch', 'stretch': 'fill'};
    final mode = next[c.mode]!;
    for (final s in _initial) {
      if (s.uri == c.originalUri) {
        await _call(
          (v) =>
              v.apply({'op': 'set_media_fill', 'path': s.path, 'mode': mode}),
        );
      }
    }
    if (_disposed) return;
    setState(() => c.mode = mode);
    _show(_ms);
  }

  void _say(String message) {
    if (!_disposed) showAmToast(context, message);
  }

  // ---- Dialogs (sections 4 and 5): Android's light alert, as AM shows them.

  Future<T?> _alert<T>(
    String title,
    String message,
    List<(String, T)> buttons, {
    bool stacked = false,
  }) => showDialog<T>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
      title: Text(
        title,
        style: const TextStyle(fontSize: 20, color: Color(0xde000000)),
      ),
      content: Text(
        message,
        style: const TextStyle(fontSize: 16, color: Color(0x8a000000)),
      ),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actions: [
        if (stacked)
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [for (final b in buttons) _button(c, b)],
          )
        else
          for (final b in buttons) _button(c, b),
      ],
    ),
  );

  Widget _button<T>(BuildContext c, (String, T) b) => TextButton(
    onPressed: () => Navigator.of(c).pop(b.$2),
    style: TextButton.styleFrom(foregroundColor: _accent),
    child: Text(b.$1.toUpperCase()),
  );

  Future<void> _frozen() => _alert(
    'Video frozen',
    '''
The last frame of your video was frozen because the video was too short.
Replace with a longer video for best results.''',
    [('OK', null)],
  );

  static const _stay =
      'Stay in this editor to easily replace template media with your own.';

  /// VM.NLH: asks only once a card was tapped.
  // shortcut: AM also asks in the very first template editor session; CatsLoveCut does not keep
  // that flag.
  Future<void> _exit() async {
    if (_busy) return;
    if (_tapped) {
      final leave = await _alert(
        'Leaving the editor',
        'If you exit now, you’ll lose any progress made so far.\n\n$_stay',
        [('Exit', true), ('Keep editing', false)],
      );
      if (leave != true || !mounted) return;
    }
    if (_playing) _stopPlay();
    for (final path in _files.values) {
      File(path).delete().catchError((Object _) => File(path));
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// VM.l: asks only until a card was tapped.
  Future<void> _next() async {
    if (_busy) return;
    if (!_tapped) {
      final go = await _alert(
        'Are you done replacing media?',
        'Once you continue, you won’t be able to go back.\n\n$_stay',
        [('Stay in Template editor', false), ('Continue to Timeline', true)],
        stacked: true,
      );
      if (go != true || !mounted) return;
    }
    if (_playing) _stopPlay();
    setState(() => _busy = true);
    try {
      final xml = await _call((v) => v.save());
      if (mounted) {
        Navigator.of(
          context,
        ).pop(TemplateResult(utf8.encode(xml), {..._files}));
      }
    } catch (e) {
      _say('Could not save: $e');
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---- Layout (section 1)

  @override
  Widget build(BuildContext context) {
    final selected = _selected == null ? null : _cards[_selected!];
    return PhoneWidth(
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _exit();
        },
        child: Scaffold(
          backgroundColor: _white,
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, box) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _header(),
                  Expanded(child: _preview(selected)),
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _TimelineStrip(
                      ms: _ms,
                      durationMs: _v.durationMs,
                      highlights: _highlights,
                      dragging: _dragging,
                      playingSince: _playing ? _playStarted : null,
                      onSeek: _seek,
                      onDrag: (d) => setState(() => _dragging = d),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'Replace media',
                      style: _sg(20, FontWeight.w700).copyWith(height: 26 / 20),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // 3.25 cards across a phone; a desk window keeps them phone-sized.
                  _mediaRow(math.min((box.maxWidth - 16 - 3 * 12) / 3.25, 120)),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() => SizedBox(
    height: 56,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          // The exit icon over an invisible Next keeps the title in the middle.
          Stack(
            alignment: Alignment.centerLeft,
            children: [
              Opacity(opacity: 0, child: _nextText()),
              Semantics(
                button: true,
                label: 'Exit',
                child: InkResponse(
                  onTap: _exit,
                  radius: 24,
                  child: const AmIcon(
                    'ic_template_import_back',
                    width: 24,
                    height: 24,
                    color: _navy,
                  ),
                ),
              ),
            ],
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Template editor',
                  textAlign: TextAlign.center,
                  style: _sg(20, FontWeight.w700),
                ),
              ),
            ),
          ),
          InkResponse(onTap: _next, radius: 28, child: _nextText()),
        ],
      ),
    ),
  );

  Widget _nextText() => Text('Next', style: _sg(18, FontWeight.w400));

  Widget _preview(TemplateCard? selected) => Padding(
    padding: const EdgeInsets.all(16),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: Colors.black,
        child: LayoutBuilder(
          builder: (context, box) {
            final px = box.biggest * MediaQuery.devicePixelRatioOf(context);
            if (px != _previewPx) {
              final first = _previewPx.isEmpty;
              _previewPx = px;
              if (first) {
                WidgetsBinding.instance.addPostFrameCallback((_) => _show(_ms));
              }
            }
            return Stack(
              fit: StackFit.expand,
              children: [
                if (_texture != null && _presented)
                  Center(
                    child: AspectRatio(
                      aspectRatio: _v.width / _v.height,
                      child: Texture(
                        textureId: _texture!,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  )
                else if (_frame != null)
                  RawImage(image: _frame, fit: BoxFit.contain),
                if (_error != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: _sg(14, FontWeight.w500, color: _white),
                      ),
                    ),
                  )
                else if (!_presented)
                  const Center(child: CircularProgressIndicator(color: _white)),
                Semantics(
                  button: true,
                  label: _playing ? 'Pause' : 'Play',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _togglePlay,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _playing ? 0 : 1,
                        duration: const Duration(milliseconds: 150),
                        child: const AmIcon(
                          'import_play',
                          width: 56,
                          height: 56,
                        ),
                      ),
                    ),
                  ),
                ),
                if (selected != null && selected.replaced)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Semantics(
                      button: true,
                      label: 'Scale media: ${selected.mode}',
                      child: InkResponse(
                        onTap: _busy ? null : () => _cycleMode(selected),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: AmIcon(
                            switch (selected.mode) {
                              'fill' => 'ic_texture_fill_mode_fit',
                              'fit' => 'ic_texture_fill_mode_stretch',
                              _ => 'ic_texture_fill_mode_fill',
                            },
                            width: 40,
                            height: 40,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _mediaRow(double side) => SizedBox(
    height: side,
    child: _cards.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _loaded
                  ? 'This template has no pictures or videos to replace.'
                  : '',
              style: _sg(14, FontWeight.w500, color: _label),
            ),
          )
        : ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _cards.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, i) => _card(i, side),
          ),
  );

  Widget _card(int i, double side) {
    final c = _cards[i];
    final selected = i == _selected;
    final thumb = _thumbs[c.uri];
    return Semantics(
      button: true,
      selected: selected,
      label: selected
          ? 'Replace ${c.video ? 'video' : 'picture'} ${i + 1}'
          : '${c.video ? 'Video' : 'Picture'} ${i + 1}, ${templateTime(c.durationMs)}',
      child: GestureDetector(
        onTap: () => _tapCard(i),
        child: Container(
          width: side,
          height: side,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: BorderRadius.circular(selected ? 9 : 12),
          ),
          foregroundDecoration: selected
              ? BoxDecoration(
                  border: Border.all(color: _yellow, width: 5),
                  borderRadius: BorderRadius.circular(9),
                )
              : null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (thumb != null)
                RawImage(image: thumb, fit: BoxFit.contain)
              else
                const _Checker(),
              if (selected)
                const DecoratedBox(
                  decoration: BoxDecoration(color: Color(0xbf000000)),
                  child: Center(
                    child: AmIcon(
                      'ic_media_list_replace',
                      width: 30,
                      height: 30,
                    ),
                  ),
                ),
              Positioned(
                left: 5,
                top: 5,
                child: _chip(
                  const EdgeInsets.all(2),
                  AmIcon(
                    c.video ? 'ic_media_list_video' : 'ic_media_list_image',
                    width: 14,
                    height: 14,
                    color: _white,
                  ),
                ),
              ),
              Positioned(
                left: 5,
                bottom: 5,
                child: _chip(
                  const EdgeInsets.symmetric(horizontal: 4),
                  Text(
                    templateTime(c.durationMs),
                    style: _sg(12, FontWeight.w500, color: _white),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _chip(EdgeInsets padding, Widget child) => DecoratedBox(
    decoration: BoxDecoration(
      color: _navy,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Padding(padding: padding, child: child),
  );
}

/// AM's `transparent_pattern` (5 dp tiles) while a card's picture loads.
class _Checker extends StatelessWidget {
  const _Checker();

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _CheckerPainter());
}

class _CheckerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xffffffff),
    );
    final grey = Paint()..color = const Color(0xffcccccc);
    for (var y = 0.0; y < size.height; y += 5) {
      for (var x = (y ~/ 5).isOdd ? 5.0 : 0.0; x < size.width; x += 10) {
        canvas.drawRect(Rect.fromLTWH(x, y, 5, 5), grey);
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerPainter old) => false;
}

/// The strip under the preview (PT, HL, VB): track, where the selected media shows, the handle
/// with its time, and the start and end times. Tap or drag anywhere on it to seek.
class _TimelineStrip extends StatelessWidget {
  const _TimelineStrip({
    required this.ms,
    required this.durationMs,
    required this.highlights,
    required this.dragging,
    required this.playingSince,
    required this.onSeek,
    required this.onDrag,
  });

  final int ms, durationMs;
  final List<(int, int)> highlights;
  final bool dragging;
  final DateTime? playingSince;
  final ValueChanged<int> onSeek;
  final ValueChanged<bool> onDrag;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      void seek(double x) => onSeek(
        (durationMs * (x.clamp(0, box.maxWidth) / box.maxWidth)).round(),
      );
      return Semantics(
        slider: true,
        label: 'Playhead',
        value: templateTime(ms),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => seek(d.localPosition.dx),
          onHorizontalDragStart: (d) {
            onDrag(true);
            seek(d.localPosition.dx);
          },
          onHorizontalDragUpdate: (d) => seek(d.localPosition.dx),
          onHorizontalDragEnd: (_) => onDrag(false),
          onHorizontalDragCancel: () => onDrag(false),
          child: CustomPaint(
            size: Size(box.maxWidth, 80),
            painter: _StripPainter(
              progress: durationMs <= 0 ? 0 : ms / durationMs,
              ms: ms,
              durationMs: durationMs,
              highlights: highlights,
              dragging: dragging,
              // PT:422: a white bar fades over the time 1 s after play starts, over 1 s.
              cover: playingSince == null
                  ? 0
                  : ((DateTime.now().difference(playingSince!).inMilliseconds -
                                1000) /
                            1000)
                        .clamp(0.0, 1.0),
            ),
          ),
        ),
      );
    },
  );
}

class _StripPainter extends CustomPainter {
  _StripPainter({
    required this.progress,
    required this.ms,
    required this.durationMs,
    required this.highlights,
    required this.dragging,
    required this.cover,
  });

  final double progress, cover;
  final int ms, durationMs;
  final List<(int, int)> highlights;
  final bool dragging;

  TextPainter _text(String s, double size, Color color) => TextPainter(
    text: TextSpan(
      text: s,
      style: _sg(size, FontWeight.w500, color: color),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, cy = size.height / 2;
    RRect bar(double l, double r) =>
        RRect.fromLTRBR(l, cy - 3, r, cy + 3, const Radius.circular(3));
    canvas.drawRRect(bar(0, w), Paint()..color = _track);
    if (durationMs > 0) {
      final yellow = Paint()..color = _yellow;
      for (final (a, b) in highlights) {
        var l = a * w / durationMs, r = b * w / durationMs;
        if (r - l < 6) {
          final mid = (l + r) / 2;
          l = (mid - 3).clamp(0, math.max(0, w - 6));
          r = l + 6;
        }
        canvas.drawRRect(bar(l.clamp(0, w), r.clamp(0, w)), yellow);
      }
    }
    final start = _text('00:00:00', 10, _label);
    start.paint(
      canvas,
      Offset(
        0,
        cy +
            30 -
            start.computeDistanceToActualBaseline(TextBaseline.alphabetic),
      ),
    );
    final end = _text(templateTime(durationMs), 10, _label);
    end.paint(
      canvas,
      Offset(
        w - end.width,
        cy + 30 - end.computeDistanceToActualBaseline(TextBaseline.alphabetic),
      ),
    );

    final left = progress.clamp(0.0, 1.0) * (w - 10);
    canvas.drawRRect(
      RRect.fromLTRBR(
        left,
        cy - 16,
        left + 10,
        cy + 16,
        const Radius.circular(4),
      ),
      Paint()..color = dragging ? _yellow : _navy,
    );
    const slot = 10 / 7;
    final grip = Paint()..color = dragging ? _gripDrag : _grip;
    for (final i in const [1, 3, 5]) {
      canvas.drawRRect(
        RRect.fromLTRBR(
          left + i * slot,
          cy - 6,
          left + (i + 1) * slot,
          cy + 6,
          const Radius.circular(slot / 2),
        ),
        grip,
      );
    }
    final time = _text(templateTime(ms), 12, dragging ? _navy : _white);
    final chipW = time.width + 8;
    final chipL = (left + 5 - chipW / 2)
        .clamp(0.0, math.max(0.0, w - chipW))
        .toDouble();
    canvas.drawRRect(
      RRect.fromLTRBR(
        chipL,
        cy - 36,
        chipL + chipW,
        cy - 20,
        const Radius.circular(4),
      ),
      Paint()..color = dragging ? _yellow : _navy,
    );
    time.paint(canvas, Offset(chipL + 4, cy - 28 - time.height / 2));
    if (cover > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, 20),
        Paint()..color = _white.withValues(alpha: cover),
      );
    }
  }

  @override
  bool shouldRepaint(_StripPainter old) => true;
}
