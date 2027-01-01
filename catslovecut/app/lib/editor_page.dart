import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'am_add_popup.dart';
import 'am_blending.dart';
import 'am_color_picker.dart';
import 'am_drawing.dart';
import 'am_fonts.dart';
import 'am_keypad.dart';
import 'am_menus.dart';
import 'am_multiselect.dart';
import 'am_effect_browser.dart';
import 'am_editor_bars.dart';
import 'am_edit_points.dart';
import 'am_effects.dart';
import 'am_panels.dart';
import 'am_settings.dart';
import 'ai_edit_plan.dart';
import 'ai_floating.dart';
import 'clc_ai.dart';
import 'am_shape_handles.dart';
import 'am_text_editor.dart';
import 'am_transform.dart';
import 'am_timeline.dart';
import 'am_ui.dart';
import 'new_project.dart';
import 'project_stats.dart';
import 'motive_settings.dart' show exportCount, logError;
import 'export_page.dart';
import 'media_import.dart';
import 'export_result_page.dart';
import 'core/am_render.dart';
import 'core/project_source.dart';

/// Opens a project for editing, with its media folder if it has one: the default extracts the
/// bundled AM assets and opens a [Viewer].
typedef EditorOpener =
    Future<Viewer> Function(Uint8List bytes, String? mediaDir);

Future<Viewer> openEditor(Uint8List bytes, String? mediaDir) async {
  final viewer = await Viewer.open(
    bytes,
    await extractAmAssets(),
    mediaDir: mediaDir,
  );
  // MainActivity asks for media access and opens what it can; the rest stays undrawn.
  if (Platform.isAndroid && viewer.deviceMedia.isNotEmpty) {
    final files = await const MethodChannel(
      'motive/media',
    ).invokeMapMethod<String, String>('openAll', viewer.deviceMedia);
    files?.forEach(viewer.mediaFile);
  }
  return viewer;
}

/// Lets the user store a file; false if they cancel.
typedef ProjectSaver = Future<bool> Function(String name, Uint8List bytes);

/// AM blend mode ids, as AM writes them.
/// The tabs of each tool, after AM's settings fragments.
const _toolTabs = {
  AmTool.moveTransform: [
    AmSettingTab('ac_ic_move', 'Move', 'location'),
    AmSettingTab('ac_ic_rotate', 'Rotate', 'rotation'),
    AmSettingTab('ac_ic_scale', 'Scale', 'scale'),
    AmSettingTab('ac_ic_skew', 'Skew', 'skew'),
  ],
  AmTool.colorFill: [AmSettingTab('ac_ic_colorfill', 'Color', 'fill_color')],
  // An empty prop: the tab keys every value of its edge at once, as AM does.
  AmTool.borderShadow: [
    AmSettingTab('ac_ic_stroke_tab', 'Stroke', ''),
    AmSettingTab('ac_ic_border_outline', 'Borders', ''),
    AmSettingTab('ac_ic_shadow', 'Shadow', ''),
  ],
  // dp3: no tabs; the keyframe and easing buttons always take transform.opacity.
  AmTool.blendingOpacity: [
    AmSettingTab('ac_ic_blendop', 'Blending & Opacity', 'opacity'),
  ],
  AmTool.speed: [AmSettingTab('ac_ic_speed', 'Speed', 'speed')],
  // lq:1988-1996; the view tab's icon follows the camera type (_toolPanel).
  AmTool.cameraOptions: [
    AmSettingTab('ic_cameraoption_perspective_select', 'Camera View', ''),
    AmSettingTab('ic_cameraoption_focusblur', 'Focus Blur', ''),
    AmSettingTab('ic_cameraoption_fog', 'Fog', ''),
  ],
  AmTool.volume: [AmSettingTab('ac_ic_audio', 'Volume', 'gain')],
  AmTool.effects: [AmSettingTab('ac_ic_effects', 'Effects', '')],
  AmTool.editShape: [AmSettingTab('ac_add_shape', 'Edit Shape', '')],
};

/// The copied layers, kept across projects while the app runs, as AM's clipboard (LQ) is,
/// with how many there are and, for one, its kind (Paste Style needs it).
String? _clip;

/// The media folder of the project the clip came from: its `amproj:` files live there.
String? _clipMedia;
int _clipCount = 0;
String? _clipKind;

/// AM's effect clipboard (Dx.wgr), kept in memory across layers and projects while the app
/// runs: the copied layer, which of its effects, and their ids.
({String xml, List<int> from, List<String> ids})? _fxClip;

/// AM's liveShapeLockAspect and liveShapeSizeFromCenter, both on by default.
// Edit Drawing's tool, color and width are app-wide (persist drawingTool, drawingColor,
// drawingStrokeWidth): pen, opaque blue, 5.
final _drawTool = AmIntPref('drawing_tool', 0);
final _drawColor = AmIntPref('drawing_color', 0xff0000ff);
final _drawWidth = AmIntPref('drawing_stroke_width', 5);
final _lockAspect = AmPref('live_shape_lock_aspect', true);
final _sizeFromCenter = AmPref('live_shape_size_from_center', true);

const _toolTitles = {
  AmTool.moveTransform: 'Move & Transform',
  AmTool.colorFill: 'Color & Fill',
  AmTool.borderShadow: 'Border & Shadow',
  AmTool.speed: 'Time Remapping',
  AmTool.volume: 'Volume',
  AmTool.effects: 'Effects',
  AmTool.editShape: 'Edit Shape',
  AmTool.editPoints: 'Edit Points',
  AmTool.editDrawing: 'Drawing',
  AmTool.blendingOpacity: 'Blending & Opacity',
  AmTool.cameraOptions: 'Camera Options',
};

/// AM's edit screen: the project bar, the preview, the play bar and the timeline; a selected
/// layer swaps in its own bar and tool panel.
class EditorPage extends StatefulWidget {
  const EditorPage({
    super.key,
    required this.name,
    required this.bytes,
    required this.opener,
    this.mediaDir,
    required this.onChanged,
    this.saver = saveProject,
    this.mediaPicker = pickMedia,
    this.startWithExport = false,
    this.viewer,
  });

  /// The project already opened with [opener], so the editor slides in ready, as AM's does.
  final Viewer? viewer;

  final String name;

  /// AM's Export from the project list: Export & Share opens at once, and the editor closes
  /// once it is done.
  final bool startWithExport;
  final Uint8List bytes;
  final String? mediaDir;
  final EditorOpener opener;
  final ProjectSaver saver;
  final MediaPicker mediaPicker;

  /// Keeps the project after each change, undo and redo, as its new XML.
  final Future<void> Function(Uint8List xml) onChanged;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage>
    with SingleTickerProviderStateMixin {
  Viewer? _viewer;
  String? _error;
  ui.Image? _image;

  /// On Android the renderer draws straight into this texture (`MainActivity`), so no pixels
  /// come back through Dart; elsewhere frames come back as [_image].
  static const _surface = MethodChannel('motive/surface');
  bool _direct = Platform.isAndroid;
  int? _texture;
  (int, int)? _surfaceSize;
  bool _presented = false;
  // Done once MainActivity stops drawing into the texture; the viewer closes after it.
  Future<void>? _released;
  List<String> _skipped = const [];
  List<Layer> _layers = const [];

  /// The timeline headers' pictures, by layer path joined with '/'.
  Map<String, ui.Image> _thumbs = const {};
  int _thumbRound = 0;
  List<int>? _selected;

  /// Multi-select (re/notes/multiselect-spec.md): ids picked in the scene being edited. Never
  /// at the same time as [_selected].
  Set<int> _multi = {};
  bool _alignPage = false;
  AmTool? _tool;
  int _tab = 0;

  /// The border opened in the Borders tab, or null for the list.
  int? _border;

  // Border & Shadow: the row the keyframe and graph buttons take (AM's paramName, null for the
  // first), the end-style picker (null closed, true opened by Start), whether it is opening or
  // closing and has finished opening, the end size while dragged, and the Position box lit
  // (null before one is tapped: X, with AM's C1 needle).
  String? _edgeParam;
  bool? _endPicker;

  /// The open effect's opened sections (by param index) and which effect they belong to; the
  /// lit X, Y or Z box of each XYZ or orientation row, by prop; the angles a spin started from.
  final _fxSections = <int>{};
  String? _fxSectionsOf;
  final _xyzAxis = <String, int>{};
  List<double>? _xyzStart;
  bool _endOpen = false, _endShown = false;
  double? _endSize;

  /// The lit box of each point row, by prop; absent until one is tapped.
  final Map<String, bool> _posAxis = {};

  /// The effect opened in the Effects panel, or null for the list.
  int? _effect;
  final _fxPanel = GlobalKey<AmEffectsPanelState>();

  /// Every effect and live shape by id, read when the Effects or Edit Shape panel first opens.
  Map<String, Map<String, dynamic>>? _fx, _shapeDefs;

  // Preview modes (AM's right rail): the rail, nearest-pixel scaling, a thirds grid, zoom.
  bool _rail = false, _pixel = false, _grid = false;

  /// The title set in Project settings.
  String? _title;

  /// The group opened with Edit Group (its path), or empty for the main timeline.
  List<int> _scope = const [];

  /// Whether the floating AI assistant has been started (via the AI button -> Mulai).
  bool _aiActive = false;

  /// Layers edited by the latest AI command; follow-up commands such as
  /// "perbesar lagi" reuse them when nothing is selected.
  List<List<int>> _aiFocus = const [];

  /// Recent turns of the floating AI chat, sent to the LLM for follow-up context.
  final List<(String, String)> _aiHistory = [];

  /// The main scene's bookmarks and thumbnail frame; a group's come with its [Layer].
  List<int> _rootMarks = const [];
  int _rootThumb = -1;
  double _zoom = 1;
  bool _addOpen = false;
  List<MenuShape>? _menuShapes;
  bool _canUndo = false, _canRedo = false;

  // The save of the latest edits, while it runs; another runs after it if edits came meanwhile.
  Future<void>? _keeping;
  bool _keepAgain = false;
  int _ms = 0;

  // A value being dragged on a trackpad: shown at once, applied as one edit when the drag ends.
  (String, List<double>)? _drag;

  // Live edits while a Move & Transform drag runs, in one undo batch as AM's are: the newest
  // waits while one is applied, and the batch opens with the first.
  bool _batchOpen = false;
  Future<void>? _liveRun;
  Map<String, Object?>? Function()? _livePending;

  // Move & Transform: the Z box group is active (else X and Y), the Move tab shows its Pivot
  // alt tab, the value when a trackpad touch began, how far the pivot drag has moved the
  // location so far, and the snap guides over the preview.
  bool _zGroup = false, _pivotTab = false;
  List<double>? _padBase;
  List<double> _pivotShift = const [0, 0];
  List<AmGuide> _guides = const [];
  final _boxesKey = GlobalKey();

  /// The preview area, which the keypad leaves clear.
  final _previewKey = GlobalKey();

  // AM's eyedropper (editmode_spoid): the color under its loupe, where the loupe sits as a
  // share of the frame, and the frame it reads, rendered when a touch starts.
  bool _spoid = false;
  Offset _spoidAt = const Offset(0.5, 0.5);
  Frame? _spoidFrame;

  // AM's editmode_gradient_endpoints: the bounds the ends sit on, read for one layer tree and
  // path (null when they could not be read), and the ends [sx, sy, ex, ey] while one is dragged.
  (List<Layer>, List<int>, ({List<double> box, List<double>? unit})?)? _gradBox;

  /// The shown live shape's handle data by layer tree, path and playhead.
  (List<Layer>, List<int>, int, Map<String, dynamic>?)? _hBox;
  bool _hLoading = false, _hStale = false;
  AmHandleDrag? _hDrag;
  int? _hPointer;

  /// Edit Shape's selectedPoint after a handle drag; a row picked in the panel clears it.
  int? _hSel;
  List<double>? _gradEnds;
  bool _gradStart = true, _gradMoved = false;
  Offset _gradFrom = Offset.zero;

  // Playback follows the project's sound, or the wall clock when nothing sounds; frames the
  // renderer cannot keep up with are skipped, because `_show` only keeps the latest time asked for.
  late final Ticker _ticker;
  int _playFrom = 0;

  /// The timeline bars' pictures and waveforms.
  late final _barMedia = TimelineMedia(
    thumb: (uri, ms, video) =>
        _call((v) => v.mediaThumb(uri, ms, video: video)),
    peaks: (uri) => _call((v) => v.peaks(uri)),
  );

  // The time asked for while a render runs; rendered when it finishes.
  int? _pending;
  bool _rendering = false;

  /// An edit changed the layers: playback, which keeps the ones it started with, reads them
  /// again once, so the timeline's eye and names follow.
  bool _layersStale = false;

  // EditActivity's edit timer: the kept total, plus the time since the first change after the
  // editor opened or came back (kF); it is kept again when the editor goes away (dA).
  int _editKept = 0;
  DateTime? _editStart;

  File? get _editTimeFile => widget.mediaDir == null
      ? null
      : File('${Directory(widget.mediaDir!).parent.path}/edit_time');

  int get _editMs =>
      _editKept +
      (_editStart == null
          ? 0
          : DateTime.now().difference(_editStart!).inMilliseconds);

  void _pauseEditTime() {
    if (_editStart == null) return;
    _editKept = _editMs;
    _editStart = null;
    _editTimeFile?.writeAsString('$_editKept').ignore();
  }

  /// The preview's size in physical pixels; frames are drawn at it, never above the scene's size.
  Size? _viewPx;

  /// `QR.H8`: while playing AM divides the preview size by 1 to 3, raising it when frames average
  /// over 45 ms and lowering it under 25 ms, each after more than 3 frames.
  int _divisor = 1;
  double _avgMs = 0;
  int _frames = 0;
  // Native calls still running; the viewer is closed only after the last one.
  int _inFlight = 0;
  bool _disposed = false;

  // AM pauses in EditActivity.onPause; without this the sound plays on after leaving the app.
  late final _lifecycle = AppLifecycleListener(
    onHide: () {
      _pauseEditTime();
      if (_playing) setState(_togglePlay);
    },
  );

  @override
  void initState() {
    super.initState();
    DeskWindow.want(this, phone: false);
    _lifecycle;
    _editTimeFile
        ?.readAsString()
        .then((t) => _editKept += int.tryParse(t.trim()) ?? 0)
        .ignore();
    defaultLayerDuration.ready
        .ignore(); // Read before the first layer is added.
    Future.wait([_drawTool.ready, _drawColor.ready, _drawWidth.ready]).then((
      _,
    ) {
      if (mounted) setState(() {});
    });
    _ticker = createTicker(_tick);
    if (_direct) {
      // The app came back from the background with a new surface.
      surfaceOwner = this;
      _surface.setMethodCallHandler((call) async {
        if (call.method == 'redraw' && !_disposed && _viewer != null) {
          _show(_ms);
        }
      });
    }
    (widget.viewer != null
            ? Future.value(widget.viewer!)
            : widget.opener(widget.bytes, widget.mediaDir))
        .then(
          (v) {
            if (_disposed) {
              v.close();
              return;
            }
            setState(() => _viewer = v);
            AmColorPickerPage.frames = _pickerFrame;
            _show(0);
            _refreshThumbs();
            _readScene();
            _loop.ready.then((_) {
              if (!_disposed) setState(() {});
            });
            if (widget.startWithExport) {
              WidgetsBinding.instance.addPostFrameCallback((_) async {
                await _share();
                if (mounted) Navigator.of(context).pop();
              });
            }
          },
          onError: (Object e) {
            logError('Editor: Could not open: $e');
            if (!_disposed) setState(() => _error = 'Could not open: $e');
          },
        );
  }

  /// The color picker's From Image picture, sharper than a timeline tile.
  Future<Frame?> _pickerFrame(String path, int ms, bool video) =>
      _call((v) => v.mediaThumb('file://$path', ms, video: video, max: 1280));

  @override
  void dispose() {
    DeskWindow.drop(this);
    _disposed = true;
    if (AmColorPickerPage.frames == _pickerFrame) {
      AmColorPickerPage.frames = null;
    }
    _pauseEditTime();
    _barMedia.dispose();
    _lifecycle.dispose();
    _ticker.dispose();
    _viewer
        ?.stop(); // Silent at once, even while a native call keeps the viewer open.
    if (surfaceOwner == this) {
      surfaceOwner = null;
      _surface.setMethodCallHandler(null);
    }
    // By id: a page opened meanwhile may own the surface now.
    if (_texture != null) {
      _released = _surface.invokeMethod<void>('release', _texture);
    }
    if (_inFlight == 0 && _viewer != null) _close(_viewer!);
    _image?.dispose();
    for (final t in _thumbs.values) {
      t.dispose();
    }
    super.dispose();
  }

  /// Runs one native call and closes the viewer afterwards if the page is gone.
  Future<T> _call<T>(Future<T> Function(Viewer v) f) async {
    final v = _viewer!;
    _inFlight++;
    try {
      return await f(v);
    } finally {
      _inFlight--;
      if (_disposed && _inFlight == 0) _close(v);
    }
  }

  void _close(Viewer v) {
    final released = _released;
    if (released == null) {
      v.close();
    } else {
      released.whenComplete(v.close);
    }
  }

  int get _frameMs {
    final fphs = _viewer?.fphs ?? 3000;
    return fphs > 0 ? (100000 / fphs).round() : 33;
  }

  int get _endMs {
    final d = _viewer?.durationMs ?? 0;
    return d > 0 ? d - 1 : 0;
  }

  bool get _playing => _ticker.isActive;

  /// AM's `loopingPlay` preference; it outlives the editor.
  static final _loop = AmPref('looping_play', false);

  void _toggleLoop() => setState(() => _loop.set(!_loop.value));

  void _togglePlay() {
    if (_viewer == null) return;
    if (_playing) {
      _stopPlay();
      // Brings the layer values back up to date, which playback leaves alone.
      _show(_ms);
      return;
    }
    _startPlay(_ms >= _endMs ? 0 : _ms);
  }

  void _startPlay(int from) {
    _playFrom = from;
    _ticker.start();
    _barMedia.playing = true;
    // Without sound (none in the project, or it failed) the ticker keeps the wall clock.
    _call((v) => v.play(_playFrom)).then((_) {
      if (!_disposed && !_playing) _viewer!.stop();
    }, onError: (Object _) {});
    setState(() {});
  }

  void _stopPlay() {
    _ticker.stop();
    _barMedia.playing = false;
    _viewer?.stop();
  }

  /// [pastEnd]: AM's ruler tap goes to bookmarks after the last layer too.
  void _seek(int ms, {bool pastEnd = false}) {
    if (_playing) _stopPlay();
    _show(pastEnd ? math.max(0, ms) : ms.clamp(0, _endMs));
  }

  void _tick(Duration elapsed) {
    final ms = _viewer?.playMs ?? _playFrom + elapsed.inMilliseconds;
    if (ms >= _endMs) {
      _stopPlay();
      if (_loop.value && _endMs > 0) {
        _startPlay(0);
        _show(0);
      } else {
        _show(_endMs);
      }
      return;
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

  Future<void> _renderLoop(int ms) async {
    _rendering = true;
    int? next = ms;
    // Seeks that came while a frame was drawn (a scrub) draw ahead as play does; the last
    // one is drawn again plainly, so it shows and its layers are read.
    var streamed = false;
    while (next != null && !_disposed) {
      _pending = null;
      final at = next;
      final ahead = _playing || streamed;
      try {
        final (w, h) = _frameSize(_viewer!);
        final watch = Stopwatch()..start();
        ui.Image? image;
        final List<String> skipped;
        if (_direct) {
          _texture ??= await _surface.invokeMethod<int>('create');
          if (_disposed) break;
          if (_surfaceSize != (w, h)) {
            final ok = await _surface.invokeMethod<bool>('size', {
              'viewer': _viewer!.address,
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
          skipped = await _call((v) => v.present(at, ahead: ahead));
        } else {
          final frame = await _call((v) => v.render(at, w: w, h: h));
          skipped = frame.skipped;
          if (!_disposed) image = await frame.toImage();
        }
        // The viewer closes once the last call on it ends: none may start after that.
        if (_disposed) {
          image?.dispose();
          break;
        }
        if (_playing) _adapt(watch.elapsedMilliseconds);
        final stale = _layersStale;
        _layersStale = false;
        final layers = ahead && !stale
            ? _layers
            : await _call((v) => v.layers(at));
        if (_disposed) {
          image?.dispose();
          break;
        }
        setState(() {
          if (image != null) {
            _image?.dispose();
            _image = image;
          }
          _presented = true;
          _skipped = skipped;
          _layers = layers;
          _ensureFonts();
          if (_selected != null && _find(_selected!) == null) _deselect();
          if (_scope.isNotEmpty && _find(_scope) == null) _scope = const [];
          _error = null;
        });
      } catch (e) {
        if (_disposed) break;
        setState(() => _error = 'Could not render: $e');
      }
      next = _pending;
      // Only the window draws ahead; the image path has nothing to flush.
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
      logError('Editor: preview drawn as images: $e');
    }
    if (_disposed) return;
    final id = _texture;
    _texture = null;
    _direct = false;
    await (_released = _surface.invokeMethod<void>('release', id));
  }

  (int, int) _frameSize(Viewer v) {
    final view = _viewPx;
    var scale = view == null
        ? 1.0
        : math.min(
            1.0,
            _zoom * math.min(view.width / v.width, view.height / v.height),
          );
    if (_playing) scale /= _divisor;
    return (
      math.max(1, (v.width * scale).round()),
      math.max(1, (v.height * scale).round()),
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

  Layer? _find(List<int> path, [List<Layer>? list]) {
    for (final l in list ?? _layers) {
      if (_samePath(l.path, path)) return l;
      final hit = _find(path, l.children);
      if (hit != null) return hit;
    }
    return null;
  }

  static bool _samePath(List<int> a, List<int> b) =>
      a.length == b.length &&
      Iterable.generate(a.length).every((i) => a[i] == b[i]);

  void _deselect() {
    _selected = null;
    _tool = null;
    _drag = null;
    _spoid = false;
  }

  bool get _spoidOn =>
      _spoid &&
      (_tool == AmTool.colorFill || _tool == AmTool.editDrawing) &&
      _selected != null;

  Future<void> _spoidDown(Offset at) async {
    setState(() => _spoidAt = at);
    final v = _viewer;
    if (v == null) return;
    final (w, h) = _frameSize(v);
    final frame = await v.render(_ms, w: w, h: h);
    if (!mounted || !_spoidOn) return;
    _spoidFrame = frame;
    _spoidMove(_spoidAt);
  }

  /// Takes the color under the loupe, opaque, as AM reads it off the drawn frame.
  void _spoidMove(Offset at) {
    final f = _spoidFrame;
    final l = _selected == null ? null : _find(_selected!);
    setState(() => _spoidAt = at);
    if (f == null || l == null) return;
    final x = (at.dx * f.width).floor().clamp(0, f.width - 1);
    final y = (at.dy * f.height).floor().clamp(0, f.height - 1);
    final i = (y * f.width + x) * 4;
    // Premultiplied RGB is the color over black, as the preview shows see-through parts.
    final c = [f.rgba[i] / 255, f.rgba[i + 1] / 255, f.rgba[i + 2] / 255, 1.0];
    if (_tool == AmTool.editDrawing) {
      setState(() => _drawColor.set(amArgb(c)));
      return;
    }
    setState(() => _drag = ('fill_color', c));
  }

  void _spoidUp() {
    final l = _selected == null ? null : _find(_selected!);
    _spoidFrame = null;
    if (l != null && _tool != AmTool.editDrawing) _dragEnd(l);
  }

  /// The selected layer while AM shows its gradient's ends: Color & Fill open on a gradient
  /// fill, the eyedropper off, nothing playing.
  // shortcut: only layers at the top level, the preview shows the root scene and a group's
  // layers would need the group's transform; add it with handles inside groups.
  Layer? get _gradientShown {
    final sel = _selected;
    if (_tool != AmTool.colorFill || _spoid || _playing || sel == null) {
      return null;
    }
    final l = _find(sel);
    return sel.length == 1 && l?.fill['type'] == 'gradient' ? l : null;
  }

  /// [l]'s bounds (AM's boundsAtTime) at the playhead, read once per layer tree: its gradient
  /// ends sit on them and Scale shows their size.
  List<double>? _boundsOf(Layer l) => _sizeOf(l)?.box;

  ({List<double> box, List<double>? unit})? _sizeOf(Layer l) {
    final g = _gradBox, layers = _layers;
    if (g == null || !identical(g.$1, layers) || !_samePath(g.$2, l.path)) {
      _gradBox = (
        layers,
        l.path,
        g != null && _samePath(g.$2, l.path) ? g.$3 : null,
      );
      final ms = _ms;
      _call((v) => v.bounds(l.path, ms))
          .then<({List<double> box, List<double>? unit})?>(
            (b) => b,
            onError: (_) => null,
          )
          .then((b) {
            if (mounted && identical(_gradBox?.$1, layers)) {
              setState(() => _gradBox = (layers, l.path, b));
            }
          });
    }
    return _gradBox!.$3;
  }

  /// The live shape whose handles show (editmode_live_shape): the one selected layer, with no
  /// tool open but Edit Shape.
  // shortcut: top-level layers only, as the gradient ends (a group's transform is not applied),
  // and not while playing, when AM still draws them.
  Layer? get _handlesShown {
    final sel = _selected;
    if (sel == null || sel.length != 1 || _playing || _spoid) return null;
    if (_tool != null && _tool != AmTool.editShape) return null;
    final l = _find(sel);
    return l?.shape != null && l!.path.length == 1 ? l : null;
  }

  /// [l]'s handle data at the playhead, read again when the layers or the playhead change.
  Map<String, dynamic>? _handlesOf(Layer l) {
    final h = _hBox;
    if (h == null ||
        !identical(h.$1, _layers) ||
        !_samePath(h.$2, l.path) ||
        h.$3 != _ms) {
      _hBox = (
        _layers,
        l.path,
        _ms,
        h != null && _samePath(h.$2, l.path) ? h.$4 : null,
      );
      if (_shapeDefs == null) _readCatalog();
      _readHandles(l.path);
    }
    return _hBox!.$4;
  }

  void _readHandles(List<int> path) {
    if (_hLoading) {
      _hStale = true;
      return;
    }
    _hLoading = true;
    final ms = _ms;
    _call(
      (v) => v.handles(path, ms),
    ).then<Map<String, dynamic>?>((h) => h, onError: (_) => null).then((h) {
      _hLoading = false;
      if (!mounted) return;
      final b = _hBox;
      if (b != null && _samePath(b.$2, path)) {
        setState(() => _hBox = (b.$1, b.$2, b.$3, h));
      }
      if (_hStale) {
        _hStale = false;
        _readHandles(path);
      }
    });
  }

  /// The handle drawn as selected: the dragged one; in Edit Shape the one last dragged, else
  /// the selected row's first.
  int? _hSelected(Layer l, Map<String, dynamic> h) {
    if (_hDrag != null) return _hDrag!.index;
    if (_tool != AmTool.editShape) return null;
    final rows = _shapeRows(l);
    if (rows.isEmpty) return null;
    final row = _edgeKey(rows);
    final handles = (h['handles'] as List).cast<Map<String, dynamic>>();
    final s = _hSel;
    if (s != null && s < handles.length && handles[s]['param'] == row) return s;
    final i = handles.indexWhere((x) => x['param'] == row);
    return i < 0 ? null : i;
  }

  /// gLa.X.S on DOWN at scene point [p]: takes the nearest handle unless the layer's location
  /// is nearer or the handle is more than 15% of the scene away.
  bool _handleDown(Layer l, Map<String, dynamic> h, Offset p, Viewer v) {
    final handles = (h['handles'] as List).cast<Map<String, dynamic>>();
    if (handles.isEmpty) return false;
    final m = h['matrix'] as List;
    var best = 0;
    var dist = double.infinity;
    for (final (i, x) in handles.indexed) {
      final d = (amApply(m, x['pos'] as List) - p).distance;
      if (d < dist) (best, dist) = (i, d);
    }
    final loc = h['location'] as List;
    final toLoc =
        (p - Offset((loc[0] as num).toDouble(), (loc[1] as num).toDouble()))
            .distance;
    if (toLoc < dist || dist / math.min(v.width, v.height) > 0.15) {
      return false;
    }
    final handle = handles[best];
    if (!_shapeParams(l).any((x) => x['id'] == handle['param'])) return false;
    setState(() {
      _hDrag = AmHandleDrag(best, p);
      // In Edit Shape the handle's row becomes the selected one (swm.vS).
      if (_tool == AmTool.editShape) _selectEdgeRow(handle['param'] as String);
      _hSel = best;
    });
    return true;
  }

  void _handleMove(Layer l, Offset p) {
    final d = _hDrag;
    if (d == null) return;
    d.at = p;
    // Built when its turn comes, from the last touch sent: moves skipped meanwhile are kept.
    _live(() {
      if (d.at == d.sent) return null;
      final op = {
        'op': 'drag_handle',
        'path': l.path,
        'handle': d.index,
        'from': [d.sent.dx, d.sent.dy],
        'to': [d.at.dx, d.at.dy],
        'ms': _ms,
        't': _t(l),
        'lock': _lockAspect.value,
        'from_center': _sizeFromCenter.value,
      };
      d.sent = d.at;
      return op;
    });
    _liveRun?.whenComplete(() => _readHandles(l.path));
  }

  /// UP or CANCEL: the drag's edits become one undo step; outside Edit Shape the handle is no
  /// longer selected.
  void _handleUp(Layer l) {
    _hPointer = null;
    if (_hDrag == null) return;
    setState(() {
      _hDrag = null;
      if (_tool != AmTool.editShape) _hSel = null;
    });
    _closeLive();
  }

  /// Opens tool [t] of the selected layer [selected], as its panel button does.
  void _openTool(Layer selected, AmTool t) {
    if (t == AmTool.editText) {
      _editText(selected);
      return;
    }
    if (t == AmTool.editPoints) {
      _openPoints(selected);
      return;
    }
    if (t == AmTool.editGroup) {
      setState(() {
        _scope = selected.path;
        _selected = null;
      });
      return;
    }
    setState(() {
      _tool = t;
      _tab = 0;
      _border = null;
      _effect = null;
      _zGroup = false;
      _pivotTab = false;
      // A panel opens with no row picked (paramName null).
      _edgeParam = null;
      _hSel = null;
    });
    if (t == AmTool.effects || t == AmTool.editShape) {
      _openParams(selected, t);
    }
  }

  // ---- Edit Drawing (wGw/z, re/notes/freehand-spec.md) ----

  /// pT.sP: "Drawing N" with no strokes, then Edit Drawing on it (EA.bd).
  Future<void> _addFreehand() async {
    setState(() => _addOpen = false);
    int top(List<Layer> ls) => ls.fold(
      0,
      (m, l) => math.max(m, math.max(l.path.last, top(l.children))),
    );
    final id = top(_layers) + 1;
    await _edit({
      'op': 'add_drawing',
      'parent': _scope,
      'label': 'Drawing',
      ..._newSpan(),
    });
    if (!mounted) return;
    setState(() {
      _selected = [..._scope, id];
      _tool = AmTool.editDrawing;
    });
  }

  /// The drawing Edit Drawing paints on (top-level only, as Edit Points).
  Layer? get _drawingShown {
    final sel = _selected;
    if (_tool != AmTool.editDrawing || sel == null || _playing) return null;
    final l = _find(sel);
    return l != null && l.kind == 'drawing' && l.path.length == 1 ? l : null;
  }

  int? _drawPointer;
  int _drawIndex = 0;
  List<Layer>? _drawLayers;
  List<List<double>> _drawPoints = [];

  /// C4044z.cC: the first finger draws one stroke, every sample kept but exact repeats, in
  /// layer units through the inverse layer matrix; one undo step per stroke.
  // shortcut: AM maps with the layer's transform at scene time 0 (field cts is never set);
  // this uses the playhead's, which only differs for a layer with an animated transform.
  Widget _drawLayer(Widget frame, Layer l, Viewer v) {
    final m = _handlesOf(l)?['matrix'] as List?;
    return LayoutBuilder(
      builder: (context, box) {
        final k = box.maxWidth / v.width;
        List<double> local(Offset at, double pressure) {
          final p = at / k;
          final o = _unmap(
            m!,
            p - Offset((m[4] as num).toDouble(), (m[5] as num).toDouble()),
          );
          return [o.dx, o.dy, pressure];
        }

        void add(Offset at, double pressure) {
          final p = local(at, pressure);
          final last = _drawPoints.isEmpty ? null : _drawPoints.last;
          if (last != null && last[0] == p[0] && last[1] == p[1]) return;
          _drawPoints.add(p);
          final points = [..._drawPoints];
          final tool = amDrawingTools[_drawTool.value.clamp(0, 3)].$1;
          final index = _drawIndex;
          _live(
            () => {
              'op': 'draw_stroke',
              'path': l.path,
              'index': index,
              'color': amRgba(_drawColor.value),
              'width': _drawWidth.value.toDouble(),
              'tool': tool,
              'points': points,
            },
          );
        }

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (_drawPointer != null || m == null) return;
            _drawPointer = e.pointer;
            // No new layer list since the last stroke began: it is not counted yet.
            _drawIndex = identical(_layers, _drawLayers)
                ? _drawIndex + 1
                : l.strokes;
            _drawLayers = _layers;
            _drawPoints = [];
            add(e.localPosition, e.pressure);
          },
          onPointerMove: (e) {
            if (e.pointer != _drawPointer || m == null) return;
            add(e.localPosition, e.pressure);
          },
          onPointerUp: (e) => _drawUp(e.pointer),
          onPointerCancel: (e) => _drawUp(e.pointer),
          child: frame,
        );
      },
    );
  }

  void _drawUp(int pointer) {
    if (pointer != _drawPointer) return;
    _drawPointer = null;
    () async {
      await _closeLive();
    }();
  }

  Widget _drawingPanel({double height = 200}) => AmDrawingPanel(
    height: height,
    tool: amDrawingTools[_drawTool.value.clamp(0, 3)].$1,
    width: _drawWidth.value.toDouble(),
    onTool: (t) => setState(
      () => _drawTool.set(amDrawingTools.indexWhere((d) => d.$1 == t)),
    ),
    onWidth: (w) => setState(() => _drawWidth.set(w.toInt())),
    colorPicker: AmColorPicker(
      color: amRgba(_drawColor.value),
      onChanged: (c) => setState(() => _drawColor.set(amArgb(c))),
      spoid: _spoidOn,
      onSpoid: () => setState(() => _spoid = !_spoid),
    ),
  );

  // ---- Edit Points (wGw/eiN, re/notes/edit-points-spec.md) ----

  EpSel _ep = EpSel();
  bool _epKeys = false, _lockAngle = false, _lockDist = true;

  /// The drawn path Edit Points works on, when its preview touches apply (top-level only,
  /// as the live shape handles).
  Layer? get _pointsShown {
    final sel = _selected;
    if (_tool != AmTool.editPoints || sel == null || _playing) return null;
    final l = _find(sel);
    return l != null && l.outline.isNotEmpty && l.path.length == 1 ? l : null;
  }

  void _openPoints(Layer l) {
    setState(() {
      _tool = AmTool.editPoints;
      _epKeys = false;
      _ep = EpSel();
      if (l.outline.isEmpty || l.outline[0].knots == 0) _ep.adding(0);
    });
  }

  /// pT.G: "Shape N" with one empty open contour, each color channel 55..254, then Edit
  /// Points on it (EA.bd).
  Future<void> _addVector() async {
    setState(() => _addOpen = false);
    int top(List<Layer> ls) => ls.fold(
      0,
      (m, l) => math.max(m, math.max(l.path.last, top(l.children))),
    );
    final id = top(_layers) + 1;
    final r = math.Random();
    double channel() => (55 + r.nextInt(200)) / 255;
    await _edit({
      'op': 'add_path',
      'parent': _scope,
      'label': 'Shape',
      'color': [channel(), channel(), channel(), 1],
      ..._newSpan(),
    });
    if (!mounted) return;
    setState(() {
      _selected = [..._scope, id];
      _tool = AmTool.editPoints;
      _epKeys = false;
      _ep = EpSel()..adding(0);
    });
  }

  /// The path at the playhead. The selection may point past it while the layers catch up
  /// with an edit; [_epFix] pulls it back in before a touch or button uses it.
  List<EpContour> _epOutline(Layer l) {
    EpKnot knot(int c, int k) {
      PropState? s(String part) => l.props['knot.$c.$k.$part'];
      Offset? at(String part) =>
          s(part) == null ? null : Offset(s(part)!.value[0], s(part)!.value[1]);
      const parts = ['p', 'in', 'out'];
      return EpKnot(
        at('p') ?? Offset.zero,
        at('in'),
        at('out'),
        keyed: [for (final p in parts) s(p)?.keyed ?? false],
        here: [for (final p in parts) s(p) != null && _keyHere(l, s(p)!) >= 0],
      );
    }

    return [
      for (final (c, ct) in l.outline.indexed)
        EpContour(
          [for (var k = 0; k < ct.knots; k++) knot(c, k)],
          ct.closed,
          ct.exclude,
        ),
    ];
  }

  /// XMy: the selection kept inside the path [cs].
  void _epFix(List<EpContour> cs) {
    if (cs.isEmpty) return;
    _ep.contour = _ep.contour.clamp(0, cs.length - 1);
    final n = cs[_ep.contour].knots.length;
    _ep.point = n == 0 ? 0 : _ep.point.clamp(0, n - 1);
    _ep.multi = {
      for (final i in _ep.multi)
        if (i < n) i,
    };
  }

  /// The path as set_path takes it, every knot kept as it is.
  List<Map<String, Object?>> _epShape(Layer l) => [
    for (final (c, ct) in l.outline.indexed)
      {
        'closed': ct.closed,
        'exclude': ct.exclude,
        'knots': <Map<String, Object?>>[
          for (var k = 0; k < ct.knots; k++)
            {
              'from': [c, k],
            },
        ],
      },
  ];

  List<Map<String, Object?>> _knotsOf(
    List<Map<String, Object?>> shape,
    int c,
  ) => shape[c]['knots']! as List<Map<String, Object?>>;

  void _setPath(Layer l, List<Map<String, Object?>> shape) =>
      _edit({'op': 'set_path', 'path': l.path, 'contours': shape});

  static List<double> _xy(Offset o) => [o.dx, o.dy];

  /// A knot value at the playhead, keyframe-aware like copyWithComputedValueForTime; a value
  /// not there yet (a new knot or handle) is set static.
  Map<String, Object?> _knotOp(Layer l, String prop, Offset v) =>
      _valueOp(l, prop, _xy(v)) ??
      {'op': 'set_value', 'path': l.path, 'prop': prop, 'value': _xy(v)};

  bool _atOpenEnd(EpContour c) {
    final n = c.knots.length;
    return (n == 0 || _ep.point % n == n - 1) &&
        _ep.handle == EpHandle.curveOut &&
        !c.closed;
  }

  /// fh: mirrored handles lock angle and length, collinear ones the angle only.
  void _epLocks(EpKnot k) {
    final i = k.inH, o = k.outH;
    if (i == null || o == null) return;
    final s = i + o;
    if (s.dx.abs() < 5e-5 && s.dy.abs() < 5e-5) {
      _lockAngle = _lockDist = true;
      return;
    }
    if (i.distance == 0 || o.distance == 0) return;
    final u = i / i.distance + o / o.distance;
    _lockAngle = u.dx.abs() < 5e-5 && u.dy.abs() < 5e-5;
    _lockDist = false;
  }

  /// The values the selection moves: prop name to its value at the playhead.
  Map<String, Offset> _epMoved(Layer l, EpContour c) {
    final ci = _ep.contour;
    if (c.knots.isEmpty) return {};
    if (_ep.multi.isNotEmpty) {
      return {for (final i in _ep.multi) 'knot.$ci.$i.p': c.knots[i].p};
    }
    final i = _ep.point, k = c.knots[i];
    return switch (_ep.handle) {
      EpHandle.main => {'knot.$ci.$i.p': k.p},
      EpHandle.handleIn || EpHandle.handleOut => {
        'knot.$ci.$i.in': ?k.inH,
        'knot.$ci.$i.out': ?k.outH,
      },
      EpHandle.curveOut => {},
    };
  }

  /// Moves the selection [by] (layer units) from [base]: knots and handles (eNF, g, r5, Ea),
  /// the other handle following when the angle is locked.
  Map<String, Object?> _epMoveOps(
    Layer l,
    Map<String, Offset> base,
    Offset by, {
    required bool pad,
  }) {
    final ci = _ep.contour, i = _ep.point;
    final inKey = 'knot.$ci.$i.in', outKey = 'knot.$ci.$i.out';
    final out = <String, Offset>{};
    final h = _ep.handle;
    if (_ep.multi.isNotEmpty || h == EpHandle.main) {
      for (final e in base.entries) {
        out[e.key] = e.value + by;
      }
    } else if (h == EpHandle.handleIn || h == EpHandle.handleOut) {
      final (mine, other) = h == EpHandle.handleIn
          ? (inKey, outKey)
          : (outKey, inKey);
      final moved = base[mine];
      if (moved == null) return {'op': 'batch', 'ops': []};
      out[mine] = moved + by;
      final o = base[other];
      if (_lockAngle && o != null) {
        if (pad) {
          // The trackpad re-derives the other handle from the angle and the length lock.
          final m = out[mine]!;
          final len = _lockDist ? m.distance : o.distance;
          out[other] = m.distance == 0 ? o : m / m.distance * -len;
        } else {
          out[other] = o - by;
        }
      }
    }
    return {
      'op': 'batch',
      'ops': [for (final e in out.entries) _knotOp(l, e.key, e.value)],
    };
  }

  /// Layer units for a scene-space move: the inverse of the layer matrix's linear part.
  static Offset _unmap(List m, Offset d) {
    final a = (m[0] as num).toDouble(), b = (m[1] as num).toDouble();
    final c = (m[2] as num).toDouble(), e = (m[3] as num).toDouble();
    final det = a * e - c * b;
    if (det.abs() < 1e-12) return Offset.zero;
    return Offset((e * d.dx - c * d.dy) / det, (-b * d.dx + a * d.dy) / det);
  }

  // Buttons.

  /// backButton: from a handle back to its knot, else out of Edit Points.
  void _epBack() => setState(() {
    if (_ep.handle == EpHandle.handleIn || _ep.handle == EpHandle.handleOut) {
      _ep.handle = EpHandle.main;
    } else {
      _tool = null;
    }
  });

  /// buttonCurveType (XFG): corner to smooth or back; on a handle, the length lock.
  void _epCurve(Layer l, List<EpContour> cs) {
    _epFix(cs);
    final c = cs[_ep.contour];
    if (c.knots.isEmpty || _ep.handle == EpHandle.curveOut) return;
    if (_ep.handle != EpHandle.main) {
      setState(() => _lockDist = !_lockDist);
      return;
    }
    final i = _ep.point, k = c.knots[i];
    final shape = _epShape(l);
    final knot = _knotsOf(shape, _ep.contour)[i];
    if (k.corner) {
      final (inH, outH) = epSmooth(c.knots, i);
      knot['in'] = _xy(inH);
      knot['out'] = _xy(outH);
      // The spec reads handle := IN (mask 4031), but AM on the phone keeps the knot picked.
      setState(() => _epLocks(EpKnot(k.p, inH, outH)));
    } else {
      knot['in'] = knot['out'] = <double>[];
      setState(() => _ep.handle = EpHandle.main);
    }
    _setPath(l, shape);
  }

  /// buttonAddRemoveCtrlPoint: on a segment adds a knot, else removes (FRI).
  void _epAddRemove(Layer l, List<EpContour> cs) {
    _epFix(cs);
    final c = cs[_ep.contour];
    if (_ep.handle == EpHandle.curveOut) {
      if (_atOpenEnd(c)) {
        _epAppend(l, c);
      } else if (c.knots.length > 1) {
        _edit(_epInsert(l, c));
      }
      return;
    }
    final n = c.knots.length, ci = _ep.contour;
    final shape = _epShape(l);
    final knots = _knotsOf(shape, ci);
    if (n <= 1 || _ep.multi.length >= n) {
      // A lone contour never loses its last knot; another one goes away whole.
      if (cs.length > 1) _epDeleteContour(l, ci);
      return;
    }
    setState(() {
      if (_ep.multi.isNotEmpty) {
        for (final i in _ep.multi.toList()..sort((a, b) => b - a)) {
          knots.removeAt(i);
        }
        _ep.multi = {};
        _ep.point = _ep.point.clamp(0, knots.length - 1);
      } else if (_ep.handle == EpHandle.main) {
        knots.removeAt(_ep.point);
        _ep.point = math.max(0, _ep.point - 1);
      } else {
        knots[_ep.point][_ep.handle == EpHandle.handleIn ? 'in' : 'out'] =
            <double>[];
        _ep.handle = EpHandle.main;
      }
    });
    _setPath(l, shape);
  }

  /// Adds a corner knot at the crosshair: after the last knot, or before the first when the
  /// crosshair is on the front side. The last index is selected either way, as AM does.
  void _epAppend(Layer l, EpContour c) {
    final at = _ep.pending;
    if (at == null) return;
    final shape = _epShape(l);
    final knots = _knotsOf(shape, _ep.contour);
    final k = {'p': _xy(at)};
    if ((_ep.curvePos ?? 0) < 0.5) {
      knots.add(k);
    } else {
      knots.insert(0, k);
    }
    setState(() => _ep.point = knots.length - 1);
    _setPath(l, shape);
  }

  /// Lz: splits the selected segment at curvePos; the new knot is selected.
  Map<String, Object?> _epInsert(Layer l, EpContour c) {
    final n = c.knots.length, i = _ep.point, j = (i + 1) % n;
    final (aOut, mid, bIn) = epSplit(
      c.knots[i],
      c.knots[j],
      _ep.curvePos ?? 0.5,
    );
    final shape = _epShape(l);
    final knots = _knotsOf(shape, _ep.contour);
    if (aOut != null) knots[i]['out'] = _xy(aOut);
    if (bIn != null) knots[j]['in'] = _xy(bIn);
    knots.insert(i + 1, {
      'p': _xy(mid.p),
      if (mid.inH case final h?) 'in': _xy(h),
      if (mid.outH case final h?) 'out': _xy(h),
    });
    setState(() {
      _ep
        ..point = i + 1
        ..multi = {}
        ..handle = EpHandle.main
        ..pending = null;
    });
    return {'op': 'set_path', 'path': l.path, 'contours': shape};
  }

  void _epDeleteContour(Layer l, int ci) {
    final shape = _epShape(l)..removeAt(ci);
    setState(() {
      _ep
        ..contour = math.max(0, ci - 1)
        ..point = 0
        ..multi = {}
        ..handle = EpHandle.main;
    });
    _setPath(l, shape);
  }

  void _epSelectContour(Layer l, List<EpContour> cs, int c) => setState(() {
    if (cs[c].knots.isEmpty) {
      _ep.adding(c);
    } else {
      _ep
        ..contour = c
        ..point = 0
        ..multi = {}
        ..handle = EpHandle.main;
    }
  });

  /// The contour menu (PS): Add Contour, the contours, then open or close, fill or hole and
  /// delete for the selected one.
  // shortcut: rows show no contour thumbnail and no selected marker (AlightMenu's lL.Bar).
  void _epContourMenu(BuildContext anchor, Layer l, List<EpContour> cs) {
    _epFix(cs);
    final ci = _ep.contour, c = cs[ci], n = c.knots.length;
    Widget button(
      String icon,
      String tip,
      VoidCallback? onTap,
      VoidCallback close,
    ) => Expanded(
      child: AmIconButton(
        icon: icon,
        tooltip: tip,
        onPressed: onTap == null
            ? null
            : () {
                close();
                onTap();
              },
      ),
    );
    showAmMenu(
      anchor,
      [
        AmMenuItem(
          'ic_add_contour',
          'Add Contour',
          onTap: cs.last.knots.isEmpty
              ? null
              : () {
                  final shape = _epShape(l)
                    ..add({
                      'closed': false,
                      'exclude': false,
                      'knots': <Map<String, Object?>>[],
                    });
                  setState(() => _ep.adding(cs.length));
                  _setPath(l, shape);
                },
        ),
        for (var i = cs.length - 1; i >= 0; i--)
          AmMenuItem(
            null,
            'Contour ${i + 1}',
            divider: i == cs.length - 1,
            onTap: () => _epSelectContour(l, cs, i),
          ),
      ],
      footer: (close) => Row(
        children: [
          if (c.closed)
            button('ac_ic_path_close', 'Open path', () {
              // WLJ: on a segment with more than two knots, that segment becomes the gap.
              final shape = _epShape(l);
              final s = shape[ci];
              final knots = _knotsOf(shape, ci);
              if (_ep.handle == EpHandle.curveOut && n > 2) {
                final cut = _ep.point + 1;
                s['knots'] = [...knots.sublist(cut), ...knots.sublist(0, cut)];
              }
              s['closed'] = false;
              setState(() {
                _ep
                  ..point = n - 1
                  ..multi = {}
                  ..handle = EpHandle.curveOut
                  ..curvePos = 0.7;
              });
              _setPath(l, shape);
            }, close)
          else
            button(
              'ac_ic_path_open',
              'Close path',
              n > 2
                  ? () {
                      final shape = _epShape(l);
                      shape[ci]['closed'] = true;
                      _setPath(l, shape);
                    }
                  : null,
              close,
            ),
          button(
            c.exclude ? 'ic_emptyshape' : 'ic_fillshape',
            c.exclude ? 'Fill' : 'Hole',
            ci > 0 && c.closed
                ? () {
                    final shape = _epShape(l);
                    shape[ci]['exclude'] = !c.exclude;
                    _setPath(l, shape);
                  }
                : null,
            close,
          ),
          button(
            'ac_ic_delete',
            'Delete contour',
            ci > 0 ? () => _epDeleteContour(l, ci) : null,
            close,
          ),
        ],
      ),
    );
  }

  // Keyframe mode.

  /// The props the keyframe and easing buttons take (OxS, VW): the selected knots' points, a
  /// knot's point, or both handles (easing: the one handle).
  List<String> _epKeyProps(Layer l, EpContour c, {bool easing = false}) {
    final ci = _ep.contour, i = _ep.point;
    if (i >= c.knots.length) return const [];
    if (_ep.multi.isNotEmpty) {
      return [for (final m in _ep.multi) 'knot.$ci.$m.p'];
    }
    return switch (_ep.handle) {
      EpHandle.main => ['knot.$ci.$i.p'],
      EpHandle.handleIn when easing => ['knot.$ci.$i.in'],
      EpHandle.handleOut when easing => ['knot.$ci.$i.out'],
      EpHandle.handleIn || EpHandle.handleOut => [
        for (final p in ['in', 'out'])
          if (l.props.containsKey('knot.$ci.$i.$p')) 'knot.$ci.$i.$p',
      ],
      EpHandle.curveOut => const [],
    };
  }

  /// (active, mixed) for the keyframe button (XMy step 6).
  (bool, bool) _epKeyState(Layer l, List<String> props) {
    final here = [
      for (final p in props)
        if (l.props[p] case final s?) _keyHere(l, s) >= 0 else false,
    ];
    if (_ep.multi.isEmpty) return (here.isNotEmpty && here.first, false);
    final n = here.where((h) => h).length;
    return (n > 0, n > 0 && n < here.length);
  }

  void _epKeyframe(Layer l, EpContour c) {
    _epFix(_epOutline(l));
    final props = _epKeyProps(l, c);
    if (props.isEmpty) return;
    final (active, mixed) = _epKeyState(l, props);
    _edit({
      'op': 'batch',
      'ops': [
        for (final p in props)
          if (l.props[p] case final s?)
            if (active && !mixed)
              if (_keyHere(l, s) case final i when i >= 0)
                {'op': 'remove_keyframe', 'path': l.path, 'prop': p, 'index': i}
              else
                ...[]
            else if (_keyHere(l, s) < 0)
              {
                'op': s.keyed ? 'set_value' : 'set_keyed',
                'path': l.path,
                'prop': p,
                if (s.keyed) 'value': s.value else 'keyed': true,
                'at': _t(l),
              },
      ],
    });
  }

  /// Long press with a keyframe here: AM asks, then keeps the values at the playhead static.
  Future<void> _epDeleteKeys(Layer l, EpContour c) async {
    final props = _epKeyProps(l, c);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AmColors.s8,
        title: const Text(
          'Delete all keyframes?',
          style: TextStyle(color: AmColors.w1),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(d).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _edit({
      'op': 'batch',
      'ops': [
        for (final p in props)
          {
            'op': 'set_keyed',
            'path': l.path,
            'prop': p,
            'keyed': false,
            'at': _t(l),
          },
      ],
    });
  }

  /// editEasingButton (m8): needs two keyframes on each, at the same times.
  // shortcut: the preset menu stands in for the graph editor (OT2), as in the other tools.
  void _epEasing(BuildContext anchor, Layer l, EpContour c) {
    final props = _epKeyProps(l, c, easing: true);
    final states = [for (final p in props) ?l.props[p]];
    if (states.isEmpty) return;
    if (states.any((s) => s.keys.length < 2)) {
      showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: AmColors.s8,
          title: const Text(
            'Keyframes Required',
            style: TextStyle(color: AmColors.w1),
          ),
          content: const Text(
            'Before adjusting animation easing you must first create at least two '
            'keyframes.',
            style: TextStyle(color: AmColors.w1),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(d).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    final times = [for (final k in states.first.keys) k.t];
    for (final s in states) {
      final t = [for (final k in s.keys) k.t];
      if (t.length != times.length ||
          t.indexed.any((e) => (e.$2 - times[e.$1]).abs() > 1e-4)) {
        return;
      }
    }
    final at = _easeKey(l, states.first);
    final now = states.first.keys[at].easing;
    showAmPopupMenu(anchor, [
      for (final e in {...amEasings.keys, now})
        (
          amEasings[e] ?? 'Custom',
          () => _edit({
            'op': 'batch',
            'ops': [
              for (final p in props)
                {
                  'op': 'set_easing',
                  'path': l.path,
                  'prop': p,
                  'index': at,
                  'easing': e,
                },
            ],
          }),
        ),
    ]);
  }

  // The trackpad (Su).

  int _padAt = 0;
  Offset _padRaw = Offset.zero, _padSum = Offset.zero, _padPrev = Offset.zero;
  EpSnap _snapX = EpSnap(const []), _snapY = EpSnap(const []);
  bool _padAdd = false;
  Map<String, Offset> _epPadBase = const {};
  Offset? _padPending;
  Map<String, Object?>? _padInsert;

  void _padDown(Layer l) {
    _padAt = DateTime.now().millisecondsSinceEpoch;
    _padRaw = _padSum = _padPrev = Offset.zero;
    _padAdd = false;
    _padInsert = null;
    final cs = _epOutline(l);
    if (cs.isEmpty) return;
    _epFix(cs);
    var c = cs[_ep.contour];
    if (_ep.handle == EpHandle.curveOut) {
      if (_atOpenEnd(c)) {
        _padAdd = true;
      } else if (c.knots.length > 1) {
        // DOWN on a segment inserts the knot now; the swipe then moves it.
        final i = _ep.point;
        final (aOut, mid, bIn) = epSplit(
          c.knots[i],
          c.knots[(i + 1) % c.knots.length],
          _ep.curvePos ?? 0.5,
        );
        _padInsert = _epInsert(l, c);
        final knots = [...c.knots]..insert(i + 1, mid);
        if (aOut != null) knots[i] = EpKnot(knots[i].p, knots[i].inH, aOut);
        final j = (i + 2) % knots.length;
        if (bIn != null) knots[j] = EpKnot(knots[j].p, bIn, knots[j].outH);
        c = EpContour(knots, c.closed, c.exclude);
        _live(() {
          final ins = _padInsert;
          _padInsert = null;
          return ins;
        });
      }
    }
    _padPending = _ep.pending;
    _epPadBase = _epMoved(l, c);
    // vw2: the start, then the knots not moving, as offsets from it.
    // For a handle AM starts from its offset, not its place (spec 5.4).
    final ci = _ep.contour, pi = _ep.point;
    final start = switch (_ep.handle) {
      _ when _ep.multi.isNotEmpty => _epPadBase.values.firstOrNull,
      EpHandle.curveOut => _ep.pending,
      EpHandle.main => _epPadBase['knot.$ci.$pi.p'],
      EpHandle.handleIn => _epPadBase['knot.$ci.$pi.in'],
      EpHandle.handleOut => _epPadBase['knot.$ci.$pi.out'],
    };
    if (start == null) return;
    final still = [
      for (final (i, k) in c.knots.indexed)
        if (_ep.handle == EpHandle.curveOut ||
            !(_ep.multi.isEmpty ? i == _ep.point : _ep.multi.contains(i)))
          k.p - start,
    ];
    // shortcut: AM also snaps to the nearest knot of the other layers; only this path here.
    _snapX = EpSnap([for (final o in still) o.dx]);
    _snapY = EpSnap([for (final o in still) o.dy]);
  }

  void _padMove(Layer l, Offset raw) {
    _padRaw += raw;
    final m = _handlesOf(l)?['matrix'] as List?;
    if (m == null) return;
    // Trackpad pixels count as scene units (eNF), then into the layer.
    _padSum += _unmap(m, raw);
    final snapped = Offset(_snapX.map(_padSum.dx), _snapY.map(_padSum.dy));
    if (snapped == _padPrev) return;
    _padPrev = snapped;
    // shortcut: no snap guides or vibration tick when a target holds.
    if (_ep.handle == EpHandle.curveOut && _padInsert == null) {
      final p = _padPending;
      if (p != null) setState(() => _ep.pending = p + snapped);
      return;
    }
    final base = _epPadBase;
    _live(() {
      final ins = _padInsert;
      _padInsert = null;
      final move = _epMoveOps(l, base, snapped, pad: true);
      return {
        'op': 'batch',
        'ops': [?ins, ...move['ops']! as List],
      };
    });
  }

  /// UP: a quick tap at an open end adds the knot (CI: under the tap timeout, under 20 px of
  /// travel, signed as AM sums it); the touch is one undo step.
  void _padUp(Layer l) {
    final quick =
        DateTime.now().millisecondsSinceEpoch - _padAt < 100 &&
        _padRaw.dx < 20 &&
        _padRaw.dy < 20;
    final add = _padAdd && quick;
    _padAdd = false;
    () async {
      await _closeLive();
      if (add && mounted) {
        final cs = _epOutline(l);
        if (cs.isNotEmpty) _epAppend(l, cs[_ep.contour]);
      }
    }();
  }

  /// The scroller's pick (VM).
  void _epPick(Layer l, int point, EpHandle h, double t) {
    final cs = _epOutline(l);
    if (cs.isEmpty) return;
    _epFix(cs);
    final c = cs[_ep.contour];
    if (h != EpHandle.curveOut && point == _ep.point && h == _ep.handle) return;
    setState(() {
      _ep.multi = {};
      if (c.knots.isEmpty) {
        _ep.adding(_ep.contour);
        return;
      }
      final n = c.knots.length;
      final end = point == n - 1 && h == EpHandle.curveOut && !c.closed;
      Offset? pending;
      if (end) {
        final old = _ep.pending;
        pending = old != null && ((_ep.curvePos ?? 0) < 0.5) == (t < 0.5)
            ? old
            : (t < 0.5 ? c.knots.last.p : c.knots.first.p);
      }
      _ep
        ..point = point
        ..handle = h
        ..curvePos = t
        ..pending = pending;
      if (point < n) _epLocks(c.knots[point]);
    });
  }

  Widget _pointsPanel(Layer l, {double height = 200}) {
    final cs = _epOutline(l);
    if (cs.isEmpty) return SizedBox(height: height);
    final c = cs[math.min(_ep.contour, cs.length - 1)];
    final n = c.knots.length;
    final h = _ep.handle;
    final onHandle = h == EpHandle.handleIn || h == EpHandle.handleOut;
    final knot = _ep.point < n ? c.knots[_ep.point] : null;
    final both = knot?.inH != null && knot?.outH != null;
    final List<EpSlot?> slots;
    if (_epKeys) {
      final props = _epKeyProps(l, c);
      final (active, mixed) = _epKeyState(l, props);
      slots = [
        EpSlot('ac_ic_back', 'Back', _epBack),
        EpSlot(
          active && !mixed ? 'ac_ic_delete_keyframe' : 'ac_ic_add_keyframe',
          active && !mixed ? 'Remove keyframe' : 'Add keyframe',
          () => _epKeyframe(l, c),
          onLongPress: active && !mixed ? () => _epDeleteKeys(l, c) : null,
        ),
        EpSlot('ic_animate_curve', 'Easing', () {
          final box = _easingKey.currentContext;
          if (box != null) _epEasing(box, l, c);
        }),
        null,
      ];
    } else if (onHandle && both) {
      slots = [
        EpSlot('ac_ic_back', 'Back', _epBack),
        EpSlot(
          'ic_pointhandle_anglelock',
          'Lock angle',
          () => setState(() => _lockAngle = !_lockAngle),
          active: _lockAngle,
        ),
        EpSlot(
          'ic_pointhandle_distancelock',
          'Lock length',
          _lockAngle ? () => _epCurve(l, cs) : null,
          active: _lockDist,
          dim: !_lockAngle,
        ),
        EpSlot('ic_point_del', 'Remove handle', () => _epAddRemove(l, cs)),
      ];
    } else {
      final curveOff = knot == null || h == EpHandle.curveOut || onHandle;
      slots = [
        EpSlot('ac_ic_back', 'Back', _epBack),
        EpSlot('ic_contour_menu', 'Contours', () {
          final box = _contourKey.currentContext;
          if (box != null) _epContourMenu(box, l, cs);
        }),
        EpSlot(
          curveOff || knot.corner
              ? 'ac_ic_vertex_curved'
              : 'ac_ic_vertex_sharp',
          curveOff || knot.corner ? 'Make smooth' : 'Make corner',
          curveOff ? null : () => _epCurve(l, cs),
          dim: curveOff,
        ),
        EpSlot(
          h == EpHandle.curveOut ? 'ic_point_add' : 'ic_point_del',
          h == EpHandle.curveOut ? 'Add point' : 'Remove point',
          () => _epAddRemove(l, cs),
          background: true,
        ),
      ];
    }
    return Stack(
      children: [
        AmEditPointsPanel(
          height: height,
          slots: slots,
          guide: _atOpenEnd(c)
              ? 'Swipe here to position next point, then tap here to place it'
              : h == EpHandle.curveOut
              ? 'Swipe to add a new point'
              : 'Swipe to move point',
          onPadDown: () => _padDown(l),
          onPadMove: (d) => _padMove(l, d),
          onPadUp: () => _padUp(l),
          scroller: AmOutlineScroller(
            contour: c,
            sel: _ep,
            onPick: (p, h, t) => _epPick(l, p, h, t),
          ),
        ),
        // Menu anchors over slots 2 and 3.
        Positioned(
          left: 0,
          top: 50,
          width: 60,
          height: 50,
          child: IgnorePointer(child: SizedBox(key: _contourKey)),
        ),
        Positioned(
          left: 0,
          top: 100,
          width: 60,
          height: 50,
          child: IgnorePointer(child: SizedBox(key: _easingKey)),
        ),
      ],
    );
  }

  final _contourKey = GlobalKey(), _easingKey = GlobalKey();

  // Preview touches (cC): first touch selects, a second one on it drags, a drag on nothing
  // draws a lasso.

  int? _epPointer;
  Offset _epDown = Offset.zero;
  bool _epDrag = false, _epDragged = false, _epLassoOn = false, _epHide = false;
  Map<String, Offset> _epBase = const {};

  Widget _pointsLayer(Widget frame, Layer l, Viewer v) {
    final h = _handlesOf(l);
    final m = h?['matrix'] as List?;
    final cs = _epOutline(l);
    return LayoutBuilder(
      builder: (context, box) {
        final k = box.maxWidth / v.width;
        Offset screen(Offset p) => amApply(m!, [p.dx, p.dy]) * k;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (_epPointer != null || m == null || cs.isEmpty) return;
            _epPointer = e.pointer;
            _epDown = e.localPosition;
            _epFix(cs);
            _epDrag = _epDragged = _epLassoOn = false;
            _epHit(cs, e.localPosition, screen);
          },
          onPointerMove: (e) {
            if (e.pointer != _epPointer || m == null) return;
            final moved = e.localPosition - _epDown;
            // ViewConfiguration.getScaledTouchSlop: 8 dp.
            final past = moved.dx.abs() > 8 || moved.dy.abs() > 8;
            if (_epDrag) {
              if (!_epDragged) {
                if (!past) return;
                _epDragged = true;
                _epBase = _epMoved(l, cs[_ep.contour]);
                _padPending = _ep.pending;
                setState(() => _epHide = _ep.pending == null);
              }
              final by = _unmap(m, moved / k);
              if (_ep.handle == EpHandle.curveOut) {
                final p = _padPending;
                if (p != null) setState(() => _ep.pending = p + by);
                return;
              }
              final base = _epBase;
              _live(() => _epMoveOps(l, base, by, pad: false));
              return;
            }
            if (!_epLassoOn) {
              if (!past || cs[_ep.contour].knots.isEmpty) return;
              _epLassoOn = true;
              _ep.lasso = [_epDown];
            }
            final lasso = [..._ep.lasso!, e.localPosition];
            final poly = Path()..addPolygon(lasso, true);
            final inside = {
              for (final (i, kn) in cs[_ep.contour].knots.indexed)
                if (poly.contains(screen(kn.p))) i,
            };
            setState(() {
              _ep
                ..lasso = lasso
                ..handle = EpHandle.main;
              if (!setEquals(inside, _ep.multi)) {
                _ep.multi = inside;
                if (inside.isNotEmpty) _ep.point = inside.reduce(math.min);
              }
            });
          },
          onPointerUp: (e) => _epUp(e.pointer),
          onPointerCancel: (e) => _epUp(e.pointer),
          child: CustomPaint(
            foregroundPainter: m == null
                ? null
                : AmPointsPainter(
                    outline: cs,
                    sel: _ep,
                    matrix: m,
                    k: k,
                    hidden: _epHide,
                  ),
            child: frame,
          ),
        );
      },
    );
  }

  /// DOWN (YU, Zw): the nearest knot within 25 dp, or the selected knot's handles when nearer.
  void _epHit(List<EpContour> cs, Offset at, Offset Function(Offset) screen) {
    const r = 25.0;
    final c = cs[_ep.contour];
    var best = -1;
    var dist = double.infinity;
    var which = EpHandle.main;
    for (final (i, kn) in c.knots.indexed) {
      final d = (screen(kn.p) - at).distance;
      if (d < dist) (best, dist) = (i, d);
    }
    final p = _ep.point;
    if (_ep.multi.isEmpty &&
        p < c.knots.length &&
        _ep.handle != EpHandle.curveOut) {
      final kn = c.knots[p];
      for (final (hv, hw) in [
        (kn.inH, EpHandle.handleIn),
        (kn.outH, EpHandle.handleOut),
      ]) {
        if (hv == null) continue;
        final d = (screen(kn.p + hv) - at).distance;
        if (d < dist) (best, dist, which) = (p, d, hw);
      }
    }
    if (best < 0 || dist > r) {
      // Zw: a knot of another contour within reach, else a contour whose fill holds the touch.
      var pick = -1, pickKnot = 0;
      var near = r;
      for (final (ci, other) in cs.indexed) {
        for (final (i, kn) in other.knots.indexed) {
          final d = (screen(kn.p) - at).distance;
          if (d <= near) (pick, pickKnot, near) = (ci, i, d);
        }
      }
      if (pick < 0) {
        for (final (ci, other) in cs.indexed) {
          if (ci == _ep.contour || other.knots.length < 3) continue;
          final poly = Path()
            ..addPolygon([for (final kn in other.knots) screen(kn.p)], true);
          if (poly.contains(at)) {
            pick = ci;
            break;
          }
        }
      }
      if (pick >= 0 && pick != _ep.contour) {
        setState(() {
          _ep
            ..contour = pick
            ..point = pickKnot
            ..multi = {}
            ..handle = EpHandle.main;
        });
      }
      return;
    }
    if (_ep.multi.contains(best)) {
      _epDrag = true;
      setState(() => _ep.point = best);
      return;
    }
    if (_ep.multi.isEmpty && best == _ep.point && which == _ep.handle) {
      _epDrag = true;
      return;
    }
    setState(() {
      _ep
        ..point = best
        ..multi = {}
        ..handle = which
        ..pending = null;
      _epLocks(c.knots[best]);
    });
  }

  void _epUp(int pointer) {
    if (pointer != _epPointer) return;
    _epPointer = null;
    setState(() {
      _epHide = false;
      if (_epLassoOn) {
        final picked = _ep.multi;
        if (picked.length == 1) {
          _ep.point = picked.first;
          _ep.multi = {};
        }
        _ep.lasso = null;
      } else if (_epDrag && !_epDragged && _ep.multi.isNotEmpty) {
        // A tap on a knot of the group picks it alone.
        _ep.multi = {};
      }
    });
    _epLassoOn = false;
    if (!_epDragged) return;
    _epDragged = false;
    () async {
      await _closeLive();
    }();
  }

  // ---- Touches on the preview (EditActivity.HX with nothing selected, Zu with a layer) ----

  Offset? _touchDown, _touchLast;
  int _touchDownAt = 0, _lastTapAt = 0, _touchPointers = 0;
  bool _touchDragged = false, _touchScaled = false;

  /// The preview's own touches when no tool overlay owns them: a tap selects the top layer
  /// under it (hitTestAtTime) or clears; with a layer selected a drag past the touch slop
  /// moves it (translatedBy, one undo step), a double tap opens its edit tool, and a short tap
  /// off it, or while a tool panel is open, goes back one step (TW).
  // shortcut: only at the main scene; inside a group the touch would need the group's
  // transform. Moves ignore a parent's rotation and scale (EditActivity.we divides by them).
  Widget _touchLayer(Widget frame, Viewer v) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) _syncSolo();
    });
    if (_scope.isNotEmpty) return frame;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      _refreshMultiBoxes();
      _refreshSel();
    });
    return LayoutBuilder(
      builder: (context, box) {
        final k = box.maxWidth / v.width;
        Offset scene(Offset p) => p / k;
        // SET:500-533: with camera view off each camera shows its frame and, for a perspective
        // one, an X; the editor draws it, export never does.
        // shortcut: with camera view on AM still frames the other cameras while paused; left out.
        final local = _ms - _base(_scope);
        final cams = _cameraView
            ? const <Layer>[]
            : [
                for (final l in _layers)
                  if (l.kind == 'camera' &&
                      !l.hidden &&
                      l.startMs <= local &&
                      local < l.endMs)
                    l,
              ];
        if (cams.isNotEmpty) {
          frame = CustomPaint(
            foregroundPainter: _CameraFrames(
              cams,
              Size(v.width.toDouble(), v.height.toDouble()),
              k,
              _zoom,
            ),
            child: frame,
          );
        }
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            // A press on a shape handle is the handle's (the handle layer sits inside this one).
            if (e.pointer == _hPointer) {
              _touchHandle.add(e.pointer);
              return;
            }
            _touchPointers++;
            if (_touchPointers > 1) {
              _touchScaled = true; // pinch: AM's scale gesture, not built yet
              return;
            }
            _touchDown = _touchLast = e.localPosition;
            _touchDownAt = e.timeStamp.inMilliseconds;
            _touchDragged = _touchScaled = false;
          },
          onPointerMove: (e) {
            if (_touchHandle.contains(e.pointer)) return;
            final sel = _selected == null ? null : _find(_selected!);
            // Multi-select drags move every picked layer (multiselect-spec 3.2).
            final paths = sel != null
                ? [sel.path]
                : [for (final o in _picked()) o.path];
            final down = _touchDown;
            if (paths.isEmpty || down == null || _touchScaled) return;
            final d = e.localPosition - down;
            // ViewConfiguration's touch slop, 8 dp, on the screen (the preview may be zoomed).
            if (!_touchDragged &&
                math.max(d.dx.abs(), d.dy.abs()) * _zoom < 8 &&
                e.timeStamp.inMilliseconds - _touchDownAt < 400) {
              return;
            }
            _touchDragged = true;
            final by = scene(e.localPosition - _touchLast!);
            _touchLast = e.localPosition;
            if (_playing) _stopPlay();
            _touchMoved += by;
            _live(() {
              final step = _touchMoved;
              _touchMoved = Offset.zero;
              return step == Offset.zero
                  ? null
                  : {
                      'op': 'batch',
                      'ops': [
                        for (final path in paths)
                          {
                            'op': 'translate',
                            'path': path,
                            'by': [step.dx, step.dy, 0],
                          },
                      ],
                    };
            });
          },
          onPointerUp: (e) {
            if (!_touchHandle.remove(e.pointer)) _touchUp(e, scene, v);
          },
          onPointerCancel: (e) {
            if (_touchHandle.remove(e.pointer)) return;
            _touchPointers = math.max(0, _touchPointers - 1);
            _endTouchDrag();
          },
          child: _multi.isEmpty
              ? CustomPaint(
                  foregroundPainter: _selShown()
                      ? _SelOutline(_sel!, k, _zoom)
                      : null,
                  child: frame,
                )
              : CustomPaint(
                  foregroundPainter: _MultiOutlines(
                    [for (final o in _picked()) ?_multiBoxes[o.path.last]],
                    k,
                    _zoom,
                  ),
                  child: frame,
                ),
        );
      },
    );
  }

  /// The selected layer's outline and location dot (renderSelection), fetched after changes.
  ({List<List<Offset>> polys, Offset? dot})? _sel;
  String _selKey = '';

  /// AM hides the outline while a drag or pinch runs, and Move & Transform and Edit Shape
  /// draw their own marks.
  bool _selShown() =>
      _sel != null &&
      _selected != null &&
      _tool == null &&
      _handlesShown == null &&
      !_touchDragged &&
      !_layerPinch;

  void _refreshSel() {
    final path = _selected;
    final key = '$path $_ms ${identityHashCode(_layers)}';
    if (key == _selKey) return;
    _selKey = key;
    if (path == null) {
      _sel = null;
      return;
    }
    final local = _ms - _base(path.sublist(0, path.length - 1));
    _call((v) => v.selection(path, local)).then((s) {
      if (mounted && key == _selKey) setState(() => _sel = s);
    }, onError: (Object _) {});
  }

  /// Picked layers' bounds at the playhead, for their outlines; fetched after each change.
  Map<int, List<double>> _multiBoxes = {};
  String _multiBoxesKey = '';
  bool _multiBoxesBusy = false;

  void _refreshMultiBoxes() {
    final key = '${_multi.toList()..sort()} $_ms ${identityHashCode(_layers)}';
    // One fetch at a time: during playback _ms changes every frame, and the next build asks again.
    if (key == _multiBoxesKey || _multiBoxesBusy) return;
    _multiBoxesKey = key;
    if (_multi.isEmpty) {
      _multiBoxes = {};
      return;
    }
    final local = _ms - _base(_scope);
    // AM outlines a picked layer while rendering it (renderSelection), so only the ones the
    // frame draws: shown and on at the playhead.
    final picked = [
      for (final o in _picked())
        if (!const {'audio', 'null', 'camera'}.contains(o.kind) &&
            !o.hidden &&
            o.startMs <= local &&
            local < o.endMs)
          o,
    ];
    _multiBoxesBusy = true;
    _call((v) => v.boundsAll([for (final o in picked) o.path], local)).then((
      got,
    ) {
      _multiBoxesBusy = false;
      if (!mounted) return;
      // This build fetches again if the key moved on meanwhile.
      setState(
        () => _multiBoxes = {
          for (var i = 0; i < picked.length; i++) picked[i].path.last: ?got[i],
        },
      );
    }, onError: (Object _) => _multiBoxesBusy = false);
  }

  Offset _touchMoved = Offset.zero;

  // ---- Two fingers on the preview (RL scale listener; gLa/OV canvas pan and zoom) ----

  Offset _pan = Offset.zero, _prevPan = Offset.zero;
  double _prevZoom = 1;
  bool _canvasMode = false, _zoomTextShown = false, _zoomTextVisible = false;
  final _fingers = <int, Offset>{};
  double? _span;
  Offset? _focus;
  bool _layerPinch = false, _twoMoved = false;
  int _lastTwoTap = 0;
  Offset _pinchShift = Offset.zero;
  double _pinchScale = 1;
  Offset _pinchAbout = Offset.zero;

  /// The scene point under [p] (in the preview's box of [size]).
  Offset _sceneAt(Offset p, Size size, Viewer v) {
    final s = math.min(size.width / v.width, size.height / v.height) * _zoom;
    final c = size.center(Offset.zero) + _pan;
    return (p - c) / s + Offset(v.width / 2, v.height / 2);
  }

  void _pinchDown(PointerDownEvent e) {
    _fingers[e.pointer] = e.localPosition;
    if (_fingers.length == 2) {
      _span = null;
      _twoMoved = false;
    }
  }

  void _pinchMove(PointerMoveEvent e, Size size, Viewer v) {
    if (!_fingers.containsKey(e.pointer)) return;
    _fingers[e.pointer] = e.localPosition;
    if (_fingers.length < 2) return;
    final pts = _fingers.values.take(2).toList();
    final focus = (pts[0] + pts[1]) / 2;
    final span = (pts[0] - pts[1]).distance;
    final prevSpan = _span, prevFocus = _focus;
    _span = span;
    _focus = focus;
    if (prevSpan == null || prevFocus == null || prevSpan < 1) return;
    _twoMoved = true;
    final f = span / prevSpan;
    final targets = _selected != null
        ? [_selected!]
        : [for (final o in _picked()) o.path];
    if (targets.isEmpty || _canvasMode || _scope.isNotEmpty) {
      // OV: the canvas zooms (0.01..64) and pans with the fingers.
      setState(() {
        _zoom = (_zoom * f).clamp(0.01, 64.0);
        _pan += focus - prevFocus;
        _zoomTextShown = _zoomTextVisible = true;
      });
      return;
    }
    // RL: every picked layer scales about the fingers and follows them; one undo step.
    if (_touchDragged) return;
    _layerPinch = true;
    if (_playing) _stopPlay();
    final a = _sceneAt(prevFocus, size, v), b = _sceneAt(focus, size, v);
    _pinchShift += b - a;
    _pinchScale *= f;
    _pinchAbout = b;
    _live(() {
      final shift = _pinchShift, k = _pinchScale, about = _pinchAbout;
      _pinchShift = Offset.zero;
      _pinchScale = 1;
      if (shift == Offset.zero && k == 1) return null;
      return {
        'op': 'batch',
        'ops': [
          for (final path in targets) ...[
            {
              'op': 'translate',
              'path': path,
              'by': [shift.dx, shift.dy, 0],
            },
            {
              'op': 'scale_by',
              'path': path,
              'by': [k, k],
              'about': [about.dx, about.dy],
            },
          ],
        ],
      };
    });
  }

  void _pinchUp(PointerEvent e) {
    final was = _fingers.length;
    _fingers.remove(e.pointer);
    if (was == 2 && _fingers.length == 1) {
      // A two-finger tap twice within the double-tap time resets the canvas, or brings
      // the last view back (OV:204-224).
      final now = e.timeStamp.inMilliseconds;
      if (!_twoMoved) {
        if (now - _lastTwoTap < 300) {
          setState(() {
            if (_zoom == 1 && _pan == Offset.zero) {
              _zoom = _prevZoom;
              _pan = _prevPan;
            } else {
              _prevZoom = _zoom;
              _prevPan = _pan;
              _zoom = 1;
              _pan = Offset.zero;
            }
          });
          _lastTwoTap = 0;
        } else {
          _lastTwoTap = now;
        }
      }
    }
    if (_fingers.length < 2) {
      _span = null;
      _focus = null;
      if (_zoomTextShown) setState(() => _zoomTextShown = false);
      if (_layerPinch) {
        _layerPinch = false;
        () async {
          await _liveRun;
          await _edit({'op': 'batch', 'ops': []});
          if (_batchOpen && !_disposed) {
            _batchOpen = false;
            await _call((v) => v.batch(false));
          }
        }();
      }
    }
  }

  final _touchHandle = <int>{};

  Future<void> _touchUp(
    PointerUpEvent e,
    Offset Function(Offset) scene,
    Viewer v,
  ) async {
    _touchPointers = math.max(0, _touchPointers - 1);
    final down = _touchDown;
    if (_touchPointers > 0 || down == null) return;
    _touchDown = null;
    final now = e.timeStamp.inMilliseconds;
    final lastTap = _lastTapAt;
    _lastTapAt = now;
    if (_touchDragged || _touchScaled) {
      _endTouchDrag();
      return;
    }
    final p = scene(e.localPosition);
    final List<int> hits;
    try {
      hits = await _call((v) => v.hits(const [], p.dx, p.dy, _ms));
    } on RenderFailure {
      return;
    }
    if (!mounted) return;
    final sel = _selected == null ? null : _find(_selected!);
    if (sel == null) {
      final top = hits.isEmpty ? null : hits.last;
      final held = now - _touchDownAt >= 400;
      setState(() {
        if (_multi.isNotEmpty || (held && top != null)) {
          // Multi-select: a tap or long press toggles the layer, a tap on nothing ends it.
          if (top == null) {
            _multi = {};
          } else {
            final set = {..._multi};
            if (!set.remove(top)) set.add(top);
            _multi = set;
          }
          return;
        }
        _selected = top == null ? null : [top];
        _tool = null;
        _addOpen = false;
      });
      return;
    }
    final onIt = hits.contains(sel.path.last);
    final mainPanel = _tool == null;
    // ViewConfiguration.getDoubleTapTimeout: 300 ms from the last lift to this press.
    if (onIt && mainPanel && _touchDownAt - lastTap < 300) {
      final tool = switch (sel.kind) {
        'text' => AmTool.editText,
        'group' => AmTool.editGroup,
        'shape' when sel.live => AmTool.editShape,
        'shape' => AmTool.editPoints,
        'drawing' => AmTool.editDrawing,
        _ => null,
      };
      if (tool != null) _openTool(sel, tool);
      return;
    }
    // EditActivity.TW: a short tap off the layer, or any tap while a tool panel is open,
    // pops every panel, so the layer is deselected (preview-layermenu-spec A.5).
    if (now - _touchDownAt < 400 && (!onIt || !mainPanel)) {
      setState(() {
        _tool = null;
        _selected = null;
      });
    }
  }

  /// UP after a drag: its moves become one undo step, then the project is kept.
  void _endTouchDrag() {
    if (!_touchDragged) return;
    _touchDragged = false;
    final sel = _selected == null ? null : _find(_selected!);
    () async {
      await _liveRun;
      if (sel != null) await _edit({'op': 'batch', 'ops': []});
      if (_batchOpen && !_disposed) {
        _batchOpen = false;
        await _call((v) => v.batch(false));
      }
    }();
  }

  /// The live shape's outline and handles over the frame, and their drags.
  Widget _handleLayer(Widget frame, Layer l, Viewer v) {
    final h = _handlesOf(l);
    return LayoutBuilder(
      builder: (context, box) {
        final k = box.maxWidth / v.width;
        final ms = _msIn(l);
        final shown = h != null && ms >= l.startMs && ms < l.endMs;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (e) {
            if (h == null || _hPointer != null) return;
            if (_handleDown(l, h, e.localPosition / k, v)) {
              _hPointer = e.pointer;
            }
          },
          onPointerMove: (e) {
            if (e.pointer == _hPointer) _handleMove(l, e.localPosition / k);
          },
          onPointerUp: (e) {
            if (e.pointer == _hPointer) _handleUp(l);
          },
          onPointerCancel: (e) {
            if (e.pointer == _hPointer) _handleUp(l);
          },
          child: CustomPaint(
            foregroundPainter: shown
                ? AmShapeHandles(
                    h,
                    k,
                    selected: _hSelected(l, h),
                    dragging: _hDrag != null,
                  )
                : null,
            child: frame,
          ),
        );
      },
    );
  }

  /// AM's previewToast over the top of the preview; with no preview yet, the plain toast.
  void _message(String text) {
    // The editor reports its failures as toasts that start so.
    if (text.startsWith('Could not') || text.startsWith('Not ')) {
      logError('Editor: $text');
    }
    if (!mounted) return;
    if (_viewer == null) return showAmToast(context, text);
    setState(() {
      _toast = text;
      _toastSerial++;
    });
  }

  String? _toast;
  int _toastSerial = 0;

  void _setUndo(EditState s) {
    _layersStale = true;
    _editStart ??= DateTime.now();
    setState(() {
      _canUndo = s.canUndo;
      _canRedo = s.canRedo;
    });
    _keep();
    _refreshThumbs();
    _readScene();
  }

  Future<void> _readScene() async {
    final s = await _call((v) => v.settings());
    if (_disposed) return;
    setState(() {
      _rootMarks = List<int>.from(s['bookmarks'] as List? ?? const []);
      _rootThumb = s['thumbnail_ms'] as int? ?? -1;
    });
  }

  // ---- Bookmarks and skipping, on the clock of the scene being edited ----

  int get _fphs => math.max(1, _viewer?.fphs ?? 3000);

  List<int> get _marks =>
      _scope.isEmpty ? _rootMarks : _find(_scope)?.bookmarks ?? const [];

  /// `TimeKt.roundToFrame`, `roundToFrameStartTime` and `roundToFrameEndTime`.
  int _frameMid(int ms) => ((ms * _fphs ~/ 100000) * 100000 + 50000) ~/ _fphs;
  int _frameStart(int ms) => (ms * _fphs ~/ 100000) * 100000 ~/ _fphs;
  int _frameEnd(int ms) => ((ms * _fphs ~/ 100000) + 1) * 100000 ~/ _fphs - 1;

  /// Where AM puts a new layer (Nj.V4u.omz and dO): from the start of the playhead's frame
  /// to the end of that frame plus the default layer duration. With the playhead on the
  /// scene's last half frame, one frame later.
  Map<String, int> _newSpan() {
    final now = _ms - _base(_scope);
    final group = _scope.isEmpty ? null : _find(_scope);
    final dur = group == null ? _endMs : group.endMs - group.startMs;
    final half = 50000 ~/ _fphs;
    final t = dur > half && now >= dur - half ? now + 100000 ~/ _fphs : now;
    return {
      'start_ms': _frameStart(t),
      'end_ms': _frameEnd(t) + defaultLayerDuration.value,
    };
  }

  /// EditActivity.hbA: a bookmark at the playhead's frame, or none there.
  void _toggleBookmark() => _edit({
    'op': 'toggle_bookmark',
    'parent': _scope,
    'ms': _frameMid(_ms - _base(_scope)),
  });

  /// EditActivity.PVK / IDs: retiming marks inside a group, then the thumbnail frame.
  Future<void> _bookmarkMenu(Offset at) async {
    final local = _ms - _base(_scope);
    final group = _scope.isEmpty ? null : _find(_scope);
    final thumb = group?.thumbnailMs ?? _rootThumb;
    final retime = group?.retime ?? const [0, 0];
    final items = <(String, Map<String, Object?>)>[
      if (group != null) ...[
        (
          'Mark end of intro',
          {
            'op': 'set_retime_marks',
            'parent': _scope,
            'in_ms': _frameStart(local),
            'out_ms': retime[1] < _frameStart(local) ? 0 : retime[1],
          },
        ),
        (
          'Mark start of outro',
          {
            'op': 'set_retime_marks',
            'parent': _scope,
            'in_ms': retime[0] > _frameEnd(local) ? 0 : retime[0],
            'out_ms': _frameEnd(local),
          },
        ),
      ],
      thumb == _frameStart(local)
          ? (
              'Clear thumbnail frame',
              {'op': 'set_thumbnail_time', 'parent': _scope, 'ms': -1},
            )
          : (
              'Set thumbnail frame',
              {
                'op': 'set_thumbnail_time',
                'parent': _scope,
                'ms': _frameStart(local),
              },
            ),
      if (_marks.isNotEmpty)
        (
          'Clear Bookmarks',
          {'op': 'set_bookmarks', 'parent': _scope, 'ms': const <int>[]},
        ),
    ];
    final op = await _menuAt<Map<String, Object?>>(at, items);
    if (op == null) return;
    _edit(op);
  }

  /// A small dark menu under [at] with [items] (label, value).
  Future<T?> _menuAt<T>(Offset at, List<(String, T)> items) {
    final size = MediaQuery.sizeOf(context);
    return showMenu<T>(
      context: context,
      color: AmColors.s8,
      constraints: const BoxConstraints.tightFor(width: 250),
      position: RelativeRect.fromLTRB(
        at.dx - 125,
        at.dy,
        size.width - at.dx - 125,
        size.height - at.dy,
      ),
      items: [
        for (final (label, value) in items)
          PopupMenuItem(
            value: value,
            child: Text(label, style: const TextStyle(color: AmColors.w1)),
          ),
      ],
    );
  }

  /// CatsLoveCut's Bookmark Beats (not in AM), on an audio layer's panel: finds the beats of [l]'s
  /// file and makes the chosen ones the bookmarks of the scene holding [l]. The hardest hits
  /// come first, since JJ edits cut on them.
  /// The desk inspector's Bookmark Beats section: the layer it is open on, and its choices
  /// (null while the sound is read). Null when closed.
  (int, List<(String, List<int>)>?)? _deskBeats;

  /// Bookmark Beats' dialog on a phone.
  Future<void> _bookmarkBeats(Layer l) async {
    final choices = await _beatChoices(l);
    if (choices == null || !mounted) return;
    final pick = await showDialog<List<int>>(
      context: context,
      builder: (d) => SimpleDialog(
        backgroundColor: AmColors.s8,
        title: const Text(
          'Bookmark Beats',
          style: TextStyle(color: AmColors.w1),
        ),
        children: [
          for (final (label, marks) in choices)
            SimpleDialogOption(
              onPressed: () => Navigator.of(d).pop(marks),
              child: Text(label, style: const TextStyle(color: AmColors.w1)),
            ),
        ],
      ),
    );
    if (pick != null && mounted) await _setBeats(l, pick);
  }

  /// Opens or closes the desk inspector's Bookmark Beats section, reading the sound on open.
  Future<void> _toggleDeskBeats(Layer l) async {
    if (_deskBeats?.$1 == l.id) return setState(() => _deskBeats = null);
    setState(() => _deskBeats = (l.id, null));
    final choices = await _beatChoices(l);
    if (!mounted || _deskBeats?.$1 != l.id) return;
    setState(() => _deskBeats = choices == null ? null : (l.id, choices));
  }

  Future<void> _setBeats(Layer l, List<int> ms) => _edit({
    'op': 'set_bookmarks',
    'parent': l.path.sublist(0, l.path.length - 1),
    'ms': ms,
  });

  /// The ways to bookmark [l]'s beats: a label and the scene times each; null (with a
  /// message) when the sound cannot be read or has no beats.
  Future<List<(String, List<int>)>?> _beatChoices(Layer l) async {
    _message('Finding beats...');
    final Map<String, dynamic> b;
    try {
      b = await _call((v) => v.beats(l.src!));
    } catch (e) {
      _message('Could not read the sound: $e');
      return null;
    }
    if (!mounted) return null;
    // File time to the scene's clock, inside the layer.
    // shortcut: ignores the layer's speed, as the waveform does; map through speed when a
    // retimed song needs it.
    int? place(int t) => t >= l.inMs && l.startMs + t - l.inMs < l.endMs
        ? l.startMs + t - l.inMs
        : null;
    List<int> all(String key) => [
      for (final t in (b[key] as List).cast<int>()) ?place(t),
    ];
    final onsets = (b['onsets'] as List).cast<int>();
    final strength = [
      for (final v in b['strength'] as List) (v as num).toDouble(),
    ];
    // The hits at or above the strength that the top [share] of the song's hits reach.
    List<int> hardest(double share) {
      if (strength.isEmpty) return const [];
      final sorted = [...strength]..sort((a, c) => c.compareTo(a));
      final bar = sorted[((sorted.length - 1) * share).floor()];
      return [
        for (final (i, t) in onsets.indexed)
          if (strength[i] >= bar) ?place(t),
      ];
    }

    final beats = all('beats'), kicks = all('kicks'), hits = all('onsets');
    if (hits.isEmpty) {
      _message('No beats found in this sound');
      return null;
    }
    final bpm = (b['bpm'] as num).round();
    final choices = <(String, List<int>)>[
      for (final (name, share) in [
        ('Hardest hits', 0.15),
        ('Hard hits', 0.3),
        ('Strong hits', 0.5),
      ])
        if (hardest(share) case final h when h.isNotEmpty)
          ('$name (${h.length})', h),
      if (kicks.isNotEmpty) ('Kicks (${kicks.length})', kicks),
      if (beats.isNotEmpty) ('Every beat ($bpm BPM, ${beats.length})', beats),
      if (beats.length > 1)
        (
          'Every half beat (${beats.length * 2 - 1})',
          [
            for (final (i, t) in beats.indexed) ...[
              t,
              if (i + 1 < beats.length) (t + beats[i + 1]) ~/ 2,
            ],
          ],
        ),
      ('Every hit (${hits.length})', hits),
    ];
    return choices;
  }

  /// EditActivity.B6: skip to the nearest of the scene's start and end, its bookmarks and,
  /// with a layer selected, that layer's start, end and keyframes, beyond half a frame away.
  void _skip(int dir) {
    final base = _base(_scope);
    final now = _ms - base;
    final points = <int>{0, (_viewer?.durationMs ?? 0) - base, ..._marks};
    final l = _selected == null ? null : _find(_selected!);
    if (l != null) {
      // A layer inside the scope sits on its own group's clock.
      final off = _base(l.path.sublist(0, l.path.length - 1)) - base;
      final span = l.endMs - l.startMs;
      points.addAll([l.startMs + off, l.endMs + off]);
      for (final p in l.props.values) {
        for (final k in p.keys) {
          points.add(l.startMs + off + (span * k.t).toInt());
        }
      }
    }
    final half = 50000 / _fphs;
    final ahead = points.where(
      (p) => dir > 0 ? p > now + half : p < now - half,
    );
    if (ahead.isEmpty) return;
    _seek(base + ahead.reduce(dir > 0 ? math.min : math.max));
  }

  /// Renders every layer's header picture again, as AM does for a changed layer; a newer round
  /// drops an older one's results.
  Future<void> _refreshThumbs() async {
    final round = ++_thumbRound;
    final next = <String, ui.Image>{};
    void drop() {
      for (final t in next.values) {
        t.dispose();
      }
    }

    try {
      final layers = await _call((v) => v.layers(_ms));
      final all = <Layer>[];
      void walk(List<Layer> list) {
        for (final l in list) {
          all.add(l);
          walk(l.children);
        }
      }

      walk(layers);
      for (final l in all) {
        if (const {'audio', 'null', 'camera'}.contains(l.kind)) continue;
        if (_disposed || round != _thumbRound) return drop();
        final frame = await _call((v) => v.thumbnail(l.path));
        if (frame != null) next[l.path.join('/')] = await frame.toImage();
      }
    } catch (_) {
      // A header without a picture is still usable.
    }
    if (_disposed || round != _thumbRound) return drop();
    final old = _thumbs;
    setState(() => _thumbs = next);
    // After this frame, which no longer paints them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final t in old.values) {
        t.dispose();
      }
    });
  }

  /// Hands the edited project to [EditorPage.onChanged], as AM saves after every change.
  void _keep() {
    if (_keeping != null) {
      _keepAgain = true;
      return;
    }
    _keeping =
        () async {
          do {
            _keepAgain = false;
            try {
              final xml = await _call((v) => v.save());
              await widget.onChanged(utf8.encode(xml));
            } catch (e) {
              _message('Could not keep the edits: $e');
            }
          } while (_keepAgain && !_disposed);
        }().whenComplete(() {
          _keeping = null;
          if (mounted) setState(() {});
        });
  }

  Future<void> _edit(Map<String, Object?> op) async {
    try {
      final s = await _call((v) => v.apply(op));
      if (_disposed) return;
      _setUndo(s);
      _show(_ms.clamp(0, _endMs));
    } on RenderFailure catch (e) {
      _message('Not changed: $e');
    }
  }

  Future<void> _undo({bool redo = false}) async {
    final s = await _call((v) => v.undo(redo: redo));
    if (_disposed) return;
    _setUndo(s);
    _show(_ms.clamp(0, _endMs));
  }

  Future<void> _save() async {
    try {
      final xml = await _call((v) => v.save());
      final name = widget.name.toLowerCase().endsWith('.xml')
          ? widget.name
          : '${widget.name}.xml';
      final saved = await widget.saver(name, utf8.encode(xml));
      _message(saved ? 'Saved $name' : 'Not saved');
    } catch (e) {
      _message('Could not save: $e');
    }
  }

  /// The part of the scene the export page last chose (its export preview); null for all.
  ExportRange? _exportRange;

  /// AM's Export & Share: the project as video, GIF, image sequence or XML, or the frame at the
  /// playhead as PNG.
  Future<void> _share() async {
    if (_playing) _stopPlay();
    final v = _viewer!;
    final int xmlBytes;
    final Map<String, Object?> saved;
    int? free;
    var mediaBytes = 0;
    try {
      xmlBytes = utf8.encode(await _call((v) => v.save())).length;
      // The media are links to pooled files; their length is the file's.
      if (widget.mediaDir case final m? when Directory(m).existsSync()) {
        for (final e in Directory(m).listSync()) {
          mediaBytes += File(e.path).existsSync()
              ? File(e.path).lengthSync()
              : 0;
        }
      }
      saved = await loadExportSettings();
      if (Platform.isAndroid) {
        free = await _media.invokeMethod<int>('freeSpace');
      }
    } catch (e) {
      _message('Could not prepare the export: $e');
      return;
    }
    if (!mounted) return;
    // A range past a shortened scene is kept to it.
    if (_exportRange case final r?) {
      final end = math.min(r.endMs, v.durationMs);
      _exportRange = r.startMs < end ? (startMs: r.startMs, endMs: end) : null;
    }
    await DeskWindow.reshapeFirst(phone: true);
    if (!mounted) return;
    final choice = await Navigator.of(context).push<ExportChoice>(
      reshapeRoute(
        (_) => ExportPage(
          width: v.width,
          height: v.height,
          fphs: v.fphs,
          durationMs: v.durationMs,
          estimate: v.exportEstimate,
          xmlBytes: xmlBytes,
          packageBytes: xmlBytes + mediaBytes,
          freeSpace: free,
          saved: saved,
          range: _exportRange,
          onRange: (r) => _exportRange = r,
          frameAt: (ms) async {
            final (w, h) = _fit(v.width, v.height, 240);
            return (await _call((v) => v.render(ms, w: w, h: h))).toImage();
          },
          hevcEncoder: Platform.isAndroid
              ? (w, h) async =>
                    await _media.invokeMethod<bool>('hevcEncoder', {
                      'width': w,
                      'height': h,
                    }) ??
                    false
              : null,
        ),
      ),
    );
    try {
      switch (choice) {
        case ExportRender(:final kind, :final options):
          await _exportRender(kind, options);
        case ExportXml():
          await _save();
        case ExportPackage():
          await _exportPackage();
        case ExportFrame():
          await _exportFrame();
        case null:
      }
    } catch (e) {
      // Such as a cache folder that cannot be made: never back to the editor without a word.
      _message('Could not export: $e');
    }
  }

  /// [w] x [h] scaled to fit [max] on its longer side.
  static (int, int) _fit(int w, int h, int max) {
    final k = max / math.max(w, h);
    return (math.max(1, (w * k).round()), math.max(1, (h * k).round()));
  }

  static const _media = MethodChannel('motive/media');

  /// Base name for exported files: the project's name without `.xml`.
  String get _baseName =>
      widget.name.replaceAll(RegExp(r'\.xml$', caseSensitive: false), '');

  /// A fresh folder `cache/export/<name>` holding [ext] files, which the share sheet may lend
  /// out.
  Future<Directory> _exportDir(String name) async {
    final dir = Directory(
      '${(await getTemporaryDirectory()).path}/export/$name',
    );
    if (dir.existsSync()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    return dir;
  }

  /// A fresh file named after the project, for the frame export.
  Future<File> _exportFile(String ext) async => File(
    '${(await _exportDir('frame')).path}/${safeFileName(_baseName)}.$ext',
  );

  /// AM's re-export cache (SkI.Db, re/notes/export-progress-spec.md 1): an export is kept in
  /// `cache/export/<kind>-<name>` with `meta`, the options and project XML it came from; the
  /// same again reopens it without rendering. Folders unused for 6 days go.
  // shortcut: AM keeps a folder 5 days plus one per share (up to 14) and drops it once the
  // project is deleted; this keeps each for 6 days after its last use.
  Future<File?> _cachedExport(String key, String dirName, String ext) async {
    final root = Directory('${(await getTemporaryDirectory()).path}/export');
    final now = DateTime.now();
    if (root.existsSync()) {
      for (final e in root.listSync()) {
        final meta = File('${e.path}/meta');
        final used = meta.existsSync() ? meta.lastModifiedSync() : null;
        if (e is File ||
            (RegExp(r'[/\\](video|gif|images)-[^/\\]*$').hasMatch(e.path) &&
                (used == null || now.difference(used).inDays >= 6))) {
          e.deleteSync(recursive: true);
        }
      }
    }
    final name = safeFileName(_baseName);
    final meta = File('${root.path}/$dirName/meta');
    final file = File('${root.path}/$dirName/$name.$ext');
    if (!meta.existsSync() ||
        !file.existsSync() ||
        await meta.readAsString() != key) {
      return null;
    }
    meta.setLastModifiedSync(now);
    return file;
  }

  /// AM's preview of the exported file; it reaches the gallery (or Download, for an image
  /// sequence) only through Save.
  Future<void> _showResult(File file, {required String mime}) async {
    exportCount.ready
        .then((_) => exportCount.set(exportCount.value + 1))
        .ignore();
    await showExportResult(context, file, mime: mime);
    // Renders stay for the re-export cache (_cachedExport).
    if (mime == 'image/png' && file.existsSync()) file.deleteSync();
  }

  /// The project and its media as an AM project package (`.amproj`), which AM imports.
  Future<void> _exportPackage() async {
    final File file;
    try {
      final xml = await _call((v) => v.save());
      final dir = await _exportDir('package');
      file = File('${dir.path}/${safeFileName(_baseName)}.amproj');
      // A project with no media folder yet packs an empty one.
      final media =
          widget.mediaDir ??
          (await Directory('${dir.path}/none').create()).path;
      await writePackage(
        xml,
        media,
        file.path,
        gallery: await _galleryCopies(xml, media),
      );
    } catch (e) {
      _message('Could not export the project package: $e');
      return;
    }
    if (mounted) await _showResult(file, mime: amprojMime);
  }

  /// Gallery copies of the media [xml] names, by file name. AM's share import reads only a
  /// package's XML, so on the phone the XML names these copies, which AM opens itself.
  Future<Map<String, String>> _galleryCopies(String xml, String media) async {
    if (!Platform.isAndroid) return const {};
    final copies = <String, String>{};
    for (final f in Directory(media).listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      final mime = mediaMime(name);
      if (mime == null ||
          !(xml.contains('amproj:$name"') || xml.contains('am:$name"'))) {
        continue;
      }
      final uri = await _media.invokeMethod<String>('galleryCopy', {
        'path': f.path,
        'mime': mime,
      });
      if (uri != null) copies[name] = uri;
    }
    return copies;
  }

  /// The frame at the playhead, at the scene's size, as PNG.
  Future<void> _exportFrame() async {
    final File file;
    try {
      file = await _exportFile('png');
      final frame = await _call((v) => v.render(_ms, w: v.width, h: v.height));
      final image = await frame.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      await file.writeAsBytes(png!.buffer.asUint8List());
    } catch (e) {
      _message('Could not export the frame: $e');
      return;
    }
    if (mounted) await _showResult(file, mime: 'image/png');
  }

  /// A video, GIF or ZIP of frames, as [options] ask (`Viewer.export`).
  Future<void> _exportRender(
    ExportKind kind,
    Map<String, Object?> options,
  ) async {
    if (_playing) _stopPlay();
    final viewer = _viewer!;
    final (ext, mime, title) = switch (kind) {
      ExportKind.video => ('mp4', 'video/mp4', 'Exporting Video'),
      ExportKind.gif => ('gif', 'image/gif', 'Exporting GIF'),
      ExportKind.images => (
        'zip',
        'application/zip',
        'Exporting Image Sequence',
      ),
    };
    final key = '${jsonEncode(options)}\n${await _call((v) => v.save())}';
    final name = safeFileName(_baseName);
    final dirName = '${kind.name}-$name';
    final cached = await _cachedExport(key, dirName, ext);
    if (!mounted) return;
    if (cached != null) return _showResult(cached, mime: mime);
    final file = File('${(await _exportDir(dirName)).path}/$name.$ext');
    if (!mounted) return;
    final progress = ValueNotifier<(int, int)>((0, 0));
    final left = ValueNotifier('');
    final timeLeft = AmTimeLeft(DateTime.now().millisecondsSinceEpoch);
    // The texture cannot go in the dialog: render the playhead's frame once for it.
    ui.Image? still;
    if (_image == null) {
      try {
        final (w, h) = _frameSize(viewer);
        still = await (await _call((v) => v.render(_ms, w: w, h: h))).toImage();
      } catch (_) {}
      if (!mounted) return;
    }
    // The cover follows the export: the frame it last wrote, each tick.
    final cover = ValueNotifier<ui.Image?>(_image ?? still);
    var decoding = false, coverGone = false;
    final timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      progress.value = viewer.exportProgress;
      final (done, total) = progress.value;
      final text = timeLeft.update(
        done,
        total,
        DateTime.now().millisecondsSinceEpoch,
      );
      if (text != null) left.value = text;
      final f = decoding ? null : viewer.exportFrame;
      if (f == null) return;
      decoding = true;
      f.toImage().then((img) {
        decoding = false;
        if (coverGone) return img.dispose();
        final old = cover.value;
        cover.value = img;
        if (old != null && old != _image) old.dispose();
      }, onError: (Object _) => decoding = false);
    });
    var dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0xe6000000),
      useSafeArea: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AmExportProgress(
          title: title,
          frame: cover,
          left: left,
          progress: progress,
          onCancel: viewer.cancelExport,
        ),
      ),
    ).whenComplete(() {
      dialogOpen = false;
      // Only once the dialog, which shows them, is gone.
      coverGone = true;
      final last = cover.value;
      // The playhead's still is the first cover; each new one disposed the one before.
      if (last != null && last != _image) last.dispose();
      cover.dispose();
    });
    String? failure;
    try {
      // A locked iPhone stops the encoder and the GPU.
      if (Platform.isIOS) await _media.invokeMethod<void>('keepAwake', true);
      await _call((v) => v.export(file.path, options));
    } catch (e) {
      failure = e.toString() == 'cancelled'
          ? 'Export cancelled'
          : 'Could not export: $e';
    } finally {
      if (Platform.isIOS) {
        _media.invokeMethod<void>('keepAwake', false).ignore();
      }
      timer.cancel();
    }
    if (dialogOpen && mounted) Navigator.of(context).pop();
    progress.dispose();
    left.dispose();
    if (failure != null || !mounted) {
      if (failure != null) _message(failure);
      // Windows refuses while the encoder still holds it; the next export clears the folder.
      if (file.existsSync()) file.delete().ignore();
      return;
    }
    // Written only once the file is whole, so a cancelled export is never reused.
    await File('${file.parent.path}/meta').writeAsString(key);
    await _showResult(file, mime: mime);
  }

  Future<void> _openAdd() async {
    setState(() => _addOpen = true);
    if (_menuShapes != null) return;
    try {
      final shapes = await _call((v) => v.shapes());
      if (!_disposed) setState(() => _menuShapes = shapes);
    } catch (e) {
      if (!_disposed) setState(() => _menuShapes = const []);
      _message('Could not list shapes: $e');
    }
  }

  // ---- Values of the selected layer ----

  /// Where the timeline of the group at [group] (its path; empty for the scene) starts on the
  /// scene's: a group's layers are timed from the group's start.
  int _base(List<int> group) {
    var ms = 0;
    for (var i = 1; i <= group.length; i++) {
      ms += _find(group.sublist(0, i))?.startMs ?? 0;
    }
    return ms;
  }

  /// The playhead on the timeline [l] is timed in.
  int _msIn(Layer l) => _ms - _base(l.path.sublist(0, l.path.length - 1));

  /// Where the playhead falls in [l], as a fraction of its duration.
  double _t(Layer l) =>
      (_msIn(l) - l.startMs) / (l.endMs - l.startMs).clamp(1, 1 << 31);

  /// The keyframe whose easing the easing button edits: the one at the playhead, else the
  /// last one before it (the first if none is), or -1 with fewer than two keyframes.
  int _easeKey(Layer l, PropState state) {
    if (state.keys.length < 2) return -1;
    final here = _keyHere(l, state);
    if (here >= 0) return here;
    final t = _t(l);
    var best = -1;
    for (final (i, k) in state.keys.indexed) {
      if (k.t <= t && (best < 0 || k.t > state.keys[best].t)) best = i;
    }
    if (best >= 0) return best;
    for (final (i, k) in state.keys.indexed) {
      if (best < 0 || k.t < state.keys[best].t) best = i;
    }
    return best;
  }

  /// The keyframe of [state] within half a frame of the playhead, or -1.
  int _keyHere(Layer l, PropState state) {
    if (!state.keyed) return -1;
    final tolerance = _frameMs / 2 / (l.endMs - l.startMs).clamp(1, 1 << 31);
    final t = _t(l);
    return state.keys.indexWhere((k) => (k.t - t).abs() <= tolerance);
  }

  List<double> _value(Layer l, String prop) {
    final d = _drag;
    if (d != null && d.$1 == prop) return d.$2;
    return l.props[prop]?.value ?? const [];
  }

  void _setValue(Layer l, String prop, List<double> value) {
    final op = _valueOp(l, prop, value);
    if (op != null) _edit(op);
  }

  Map<String, Object?>? _valueOp(Layer l, String prop, List<double> value) {
    final state = l.props[prop];
    if (state == null) return null;
    final here = _keyHere(l, state);
    return {
      'op': 'set_value',
      'path': l.path,
      'prop': prop,
      'value': value,
      'at': here >= 0 ? state.keys[here].t : _t(l),
    };
  }

  /// Shows [value] at once and applies it to the preview inside the drag's undo batch.
  void _dragTo(Layer l, String prop, List<double> value) {
    setState(() => _drag = (prop, value));
    _live(() => _valueOp(l, prop, value));
  }

  /// Applies the newest of the ops [op] builds, built when its turn comes, into the open undo
  /// batch, and redraws; nothing else (saving, thumbnails) runs until the drag ends.
  /// Ends the live edits of a gesture as one undo step, kept and shown like any edit.
  Future<void> _closeLive() async {
    await _liveRun;
    if (_batchOpen && !_disposed) {
      await _edit({'op': 'batch', 'ops': []});
      _batchOpen = false;
      await _call((v) => v.batch(false));
    }
  }

  void _live(Map<String, Object?>? Function() op) {
    _livePending = op;
    _liveRun ??= () async {
      try {
        if (!_batchOpen) {
          _batchOpen = true;
          await _call((v) => v.batch(true));
        }
        while (!_disposed) {
          final next = _livePending;
          if (next == null) break;
          _livePending = null;
          final o = next();
          if (o == null) continue;
          try {
            await _call((v) => v.apply(o));
          } on RenderFailure {
            continue;
          }
          if (!_disposed) _show(_ms.clamp(0, _endMs));
        }
      } finally {
        _liveRun = null;
      }
    }();
  }

  /// Keys [props] together: the first decides, as AM's tools key all their values at once.
  void _toggleKeyframes(Layer l, List<String> props) {
    final first = l.props[props.first];
    if (first == null) return;
    final here = _keyHere(l, first);
    _edit({
      'op': 'batch',
      'ops': [
        for (final p in props)
          if (l.props[p] case final s?)
            if (!first.keyed)
              {
                'op': 'set_keyed',
                'path': l.path,
                'prop': p,
                'keyed': true,
                'at': _t(l),
              }
            else if (here < 0)
              {
                'op': s.keyed ? 'set_value' : 'set_keyed',
                'path': l.path,
                'prop': p,
                if (s.keyed) 'value': s.value else 'keyed': true,
                'at': _t(l),
              }
            else if (_keyHere(l, s) case final i when i >= 0)
              {'op': 'remove_keyframe', 'path': l.path, 'prop': p, 'index': i},
      ],
    });
  }

  /// The values a tool tab keys and copies together.
  List<String> _keyProps(Layer l, AmSettingTab tab) {
    if (tab.prop.isNotEmpty) return [tab.prop];
    final borders = (l.edges['borders'] as List?)?.length ?? 0;
    final fx = _effect;
    return switch (tab.tooltip) {
      // swm.getKeyableSettings: only the selected row's param.
      'Edit Shape' => [
        if (_shapeRows(l) case final rows when rows.isNotEmpty)
          if (l.props.containsKey('shape.${_edgeKey(rows)}'))
            'shape.${_edgeKey(rows)}',
      ],
      'Effects' when fx == null || fx >= l.effects.length => const [],
      // RS.getKeyableSettings: only the selected row's param.
      'Effects' => [
        if (_fxSel(l, fx!) case final id?)
          if (l.props.containsKey('effect.$fx.$id')) 'effect.$fx.$id',
      ],
      // AM keys one value at a time: the width, or the row last tapped (gy:4111-4324).
      'Stroke' => ['stroke.size'],
      'Shadow' => ['shadow.${_edgeKey(_shadowRows)}'],
      // lq.getKeyableSettings: fov (perspective only), or the selected row's value.
      'Camera View' => [if (l.camera['orthographic'] != true) 'camera.fov'],
      'Focus Blur' => ['camera.${_edgeKey(_focusRows)}'],
      'Fog' => ['camera.${_edgeKey(_fogRows)}'],
      _ when (_border ?? borders) < borders => [
        'border.$_border.${_edgeKey(_borderRows)}',
      ],
      _ => const [],
    };
  }

  /// The layers in the same list as the one at [path].
  List<Layer> _siblings(List<int> path) {
    if (path.length == 1) return _layers;
    return _find(path.sublist(0, path.length - 1))?.children ?? const [];
  }

  /// Gives this project the `amproj:` media files [clip] names from the project it was copied
  /// in, linked to the same copy in the media pool, so pasted sound and pictures are not missing.
  // shortcut: a file of the same name already here is kept, even when its bytes differ; rename
  // the pasted uri when that shows up.
  Future<void> _bringClipMedia(String clip) async {
    final from = _clipMedia, to = widget.mediaDir;
    if (from == null || to == null || from == to) return;
    // Projects sit in <root>/<id>/media; the pool is beside <root> (ProjectStore.pool).
    final pool = '${Directory(to).parent.parent.parent.path}/media_pool';
    final names = {
      for (final m in RegExp(r'amproj:([^"<]+)').allMatches(clip))
        Uri.decodeFull(m[1]!),
    };
    for (final name in names) {
      final src = File('$from/$name');
      if (!src.existsSync() || File('$to/$name').existsSync()) continue;
      try {
        await linkMedia(src.path, '$to/$name', pool);
      } catch (e) {
        _message('Could not copy $name: $e');
      }
    }
  }

  /// AM's copy and paste menu (EA.qCI): it acts on the selected layer or the multi-selection.
  void _copyPasteMenu(BuildContext anchor, Layer? l) {
    final targets = l != null ? [l] : _picked();
    final n = targets.length;
    final clip = _clip;
    final parent = l == null ? _scope : l.path.sublist(0, l.path.length - 1);
    final all = _multi.isNotEmpty && _multi.length >= _scopeLayers.length;
    String count(String one, String many, int k) =>
        k == 1 ? one : many.replaceFirst('%d', '$k');
    Future<void> pasteStyle(Set<String> parts) async {
      if (clip == null || parts.isEmpty) return;
      await _bringClipMedia(clip);
      await _edit({
        'op': 'batch',
        'ops': [
          for (final t in targets)
            {
              'op': 'paste_style',
              'path': t.path,
              'xml': clip,
              'parts': parts.toList(),
            },
        ],
      });
    }

    showAmMenu(
      anchor,
      [
        all
            ? AmMenuItem(
                'ic_layer_clearselection',
                'Clear Selection',
                onTap: () => setState(() => _multi = {}),
              )
            : AmMenuItem(
                'ic_layer_allmultiselect',
                'Select All Layers',
                onTap: _scopeLayers.isEmpty
                    ? null
                    : () => setState(() {
                        _multi = {for (final o in _scopeLayers) o.path.last};
                        _selected = null;
                        _tool = null;
                      }),
              ),
        AmMenuItem(
          'ic_duplicate',
          count('Duplicate Layer', 'Duplicate %d Layers', n),
          onTap: n == 0 ? null : () => _duplicateLayers(targets),
        ),
        AmMenuItem(
          n <= 1 ? 'ic_copy_style_layer' : 'ic_copy_layer',
          count('Copy Layer', 'Copy %d Layers', n),
          sub: n <= 1 ? '(including style)' : null,
          onTap: n == 0 ? null : () => _copyLayers(targets),
        ),
        AmMenuItem(
          'ic_paste',
          count('Paste Layer', 'Paste %d Layers', math.max(1, _clipCount)),
          onTap: clip == null ? null : () => _pasteLayers(parent),
        ),
        AmMenuItem(
          'ic_paste_style',
          'Paste Style',
          onTap: n > 0 && clip != null && _clipCount == 1
              ? () => pasteStyle({
                  for (final p in pasteStyleEnabled(_clipKind ?? ''))
                    if (pasteStyleChecked[p]!) p,
                })
              : null,
          onSubPage: () => true,
        ),
      ],
      pasteKind: _clipKind,
      onPasteStyle: pasteStyle,
    );
  }

  List<Layer> get _scopeLayers =>
      _scope.isEmpty ? _layers : _find(_scope)?.children ?? const [];

  /// The multi-selected layers, bottom first as the scene lists them.
  void _duplicateLayers(List<Layer> targets) => _edit({
    'op': 'batch',
    'ops': [
      for (final t in targets) {'op': 'duplicate', 'path': t.path},
    ],
  });

  Future<void> _copyLayers(List<Layer> targets) async {
    final n = targets.length;
    _clip = await _call((v) => v.copy([for (final t in targets) t.path]));
    _clipMedia = widget.mediaDir;
    _clipCount = n;
    _clipKind = n == 1 ? targets.single.kind : null;
    _message(n == 1 ? 'Layer copied' : '$n layers copied');
  }

  Future<void> _pasteLayers(List<int> parent) async {
    final clip = _clip;
    if (clip == null) return;
    await _bringClipMedia(clip);
    // The earliest copied layer starts at the playhead (ik action_paste_element).
    await _edit({
      'op': 'paste',
      'parent': parent,
      'xml': clip,
      'at_ms': _frameStart(_ms - _base(parent)),
    });
    if (mounted) setState(() => _multi = {});
  }

  List<Layer> _picked() => [
    for (final o in _scopeLayers.reversed)
      if (_multi.contains(o.path.last)) o,
  ];

  /// A green bar button (multiselect-spec 2.1-2.2): one undo step each.
  Future<void> _multiAction(String a) async {
    final sel = _picked();
    if (sel.isEmpty) return;
    final local = _ms - _base(_scope);
    switch (a) {
      case 'delete':
        await _edit({
          'op': 'batch',
          'ops': [
            for (final o in _scopeLayers)
              if (o.parent != null &&
                  _multi.contains(o.parent) &&
                  !_multi.contains(o.path.last))
                {'op': 'set_parent', 'path': o.path, 'parent': null},
            for (final o in sel) {'op': 'remove', 'path': o.path},
          ],
        });
        setState(() => _multi = {});
      case 'group' || 'mask' || 'exclude':
        if (a != 'group' && sel.length < 2) {
          _message('Select at least two layers');
          return;
        }
        // actualBoundsFor, and the frame: that union with the scene (UNION_ELEMENTS_SCENE).
        final boxes = [
          for (final p in await _pickedBounds(sel, local)) ?p.bounds,
        ];
        final w =
            (_scope.isEmpty ? _viewer!.width : _find(_scope)!.sceneSize[0])
                .toDouble();
        final h =
            (_scope.isEmpty ? _viewer!.height : _find(_scope)!.sceneSize[1])
                .toDouble();
        final actual = boxes.isEmpty
            ? [0.0, 0.0, w, h]
            : [
                boxes.map((b) => b[0]).reduce(math.min),
                boxes.map((b) => b[1]).reduce(math.min),
                boxes.map((b) => b[2]).reduce(math.max),
                boxes.map((b) => b[3]).reduce(math.max),
              ];
        await _edit({
          'op': 'group',
          'parent': _scope,
          'ids': [for (final o in sel) o.path.last],
          'label': a == 'group' ? 'Group' : 'Group and Mask',
          if (a != 'group') 'blending': a,
          'frame': [
            math.min(actual[0], 0),
            math.min(actual[1], 0),
            math.max(actual[2], w),
            math.max(actual[3], h),
          ],
          'actual': actual,
        });
        setState(() => _multi = {});
      default:
        // The renderer reads every layer's bounds and makes the moves in one call.
        await _edit({
          'op': 'align',
          'paths': [for (final l in sel) l.path],
          'action': a,
          'ms': local,
        });
    }
  }

  // ---- Fonts of text layers (re/notes/fonts-spec.md 3) ----

  /// Font ids already asked for, so each downloads and registers once per editor.
  final _fontsAsked = <String>{};
  bool _missingShown = false;

  /// Every text layer's font is downloaded (or read from the imported fonts) and handed to the
  /// renderer, which then redraws. Fonts CatsLoveCut does not know get AM's Missing Fonts dialog,
  /// once per editor (EditActivity.obV).
  void _ensureFonts() {
    final ids = <String>{};
    void walk(List<Layer> ls) {
      for (final l in ls) {
        if (l.text?['font'] case final String f when f.isNotEmpty) ids.add(f);
        walk(l.children);
      }
    }

    walk(_layers);
    final fresh = ids.difference(_fontsAsked);
    if (fresh.isEmpty) return;
    _fontsAsked.addAll(fresh);
    () async {
      final missing = <String>[];
      final Set<String> imported, catalog;
      try {
        imported = {for (final f in await importedFonts()) f.name};
        catalog = {for (final f in await fontCatalog()) f.name};
      } catch (e) {
        _fontsAsked.removeAll(fresh);
        return; // No font folder or catalog to read: the text renders as Roboto.
      }
      for (final id in fresh) {
        final p = parseFontId(id);
        final known =
            p != null &&
            (p.imported
                ? imported.contains(p.family)
                : catalog.contains(p.family));
        if (!known) {
          missing.add(
            p == null ? id : fontDisplayName(p.family, p.weight, p.italic),
          );
          continue;
        }
        // AM's own Roboto 400 is bundled with the renderer.
        if (fontFileName(id) == 'Roboto-400.ttf') continue;
        try {
          final f = await fontFile(id);
          if (_disposed) return;
          _viewer?.addFont(fontFileName(id), f.path);
          _show(_ms);
        } catch (e) {
          // A known font that fails to download only renders as Roboto, as in AM.
          _fontsAsked.remove(id);
          _message(
            'Could not load the font ${fontDisplayName(p.family, p.weight, p.italic)}: $e',
          );
        }
      }
      if (missing.isNotEmpty && !_missingShown && mounted) {
        _missingShown = true;
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Missing Fonts'),
            content: Text(
              'This project uses fonts that are not installed in CatsLoveCut or on your '
              'device. Some text layers may render incorrectly.\n\nMissing Fonts:\n\n'
              '${missing.map((m) => '• $m').join('\n')}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(c).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    }();
  }

  /// The trim row's halves with the playhead off the layer (Df.YB, Df.MZX): Move puts the
  /// layer's start (playhead before it) or end (after it) at the playhead; Expand stretches
  /// that edge there, as the trim buttons would.
  void _toPlayhead(Layer l, {required bool move}) {
    final now = _msIn(l);
    final before = now < l.startMs;
    final span = l.endMs - l.startMs;
    if (move) {
      final start = before ? _frameStart(now) : _frameEnd(now) - span;
      _edit({
        'op': 'set_timing',
        'path': l.path,
        'start_ms': start,
        'end_ms': start + span,
      });
    } else {
      _edit({
        'op': 'drag_trim',
        'path': l.path,
        'end': !before,
        'ms': before ? _frameStart(now) : _frameEnd(now),
      });
    }
  }

  /// AM's layer menu (uKQ.ySH, preview-layermenu-spec B.2), text rows over the tag row.
  // shortcut: Save to My Elements, the camera's Fit to Composition Area, Convert to Outline and
  // Media Info are not built; Extract Audio shows for any video fill (AM also checks it has a
  // sound track).
  void _layerMenu(BuildContext anchor, Layer l) {
    const visual = {'shape', 'text', 'group', 'drawing'};
    final transform = l.kind != 'audio' && l.kind != 'camera';
    final sibs = _siblings(l.path);
    final i = sibs.indexWhere((o) => o.path.last == l.path.last);
    // Rows are top first, so the layer below is the next one.
    final below = i >= 0 && i + 1 < sibs.length ? sibs[i + 1] : null;
    final media = l.fill['media'] as String?;
    final video =
        l.fill['type'] == 'media' &&
        (mediaMime(media ?? '')?.startsWith('video/') ?? false);
    void fit(String how) => _fitToScene(l, how);
    showAmMenu(
      anchor,
      [
        if (transform) ...[
          AmMenuItem(
            null,
            'Flip Horizontally',
            onTap: () => _edit({
              'op': 'scale_by',
              'path': l.path,
              'by': [-1, 1],
            }),
          ),
          AmMenuItem(
            null,
            'Flip Vertically',
            onTap: () => _edit({
              'op': 'scale_by',
              'path': l.path,
              'by': [1, -1],
            }),
          ),
          AmMenuItem(null, 'Fit Composition Area', onTap: () => fit('fit')),
          AmMenuItem(null, 'Fill Composition Area', onTap: () => fit('fill')),
          AmMenuItem(
            null,
            'Stretch to Composition Area',
            onTap: () => fit('stretch'),
          ),
        ],
        if (visual.contains(l.kind))
          AmMenuItem(
            null,
            l.clippingMask ? 'Release Clipping Mask' : 'Create Clipping Mask',
            divider: true,
            onTap:
                !l.clippingMask &&
                    (below == null || !visual.contains(below.kind))
                ? null
                : () => _edit({
                    'op': 'set_clipping_mask',
                    'path': l.path,
                    'on': !l.clippingMask,
                  }),
          ),
        if (l.kind == 'group')
          AmMenuItem(
            null,
            'Ungroup',
            onTap: () async {
              await _edit({
                'op': 'ungroup',
                'path': l.path,
                'ms': _ms - _base(l.path.sublist(0, l.path.length - 1)),
              });
              if (mounted) setState(_deselect);
            },
          ),
        if (video)
          AmMenuItem(
            null,
            'Extract Audio',
            onTap: () async {
              await _edit({'op': 'extract_audio', 'path': l.path});
              if (mounted) setState(_deselect);
            },
          ),
      ],
      footer: (close) => AmTagRow(
        current: l.tag,
        onPick: (tag) {
          close();
          _edit({'op': 'set_tag', 'path': l.path, 'tag': tag});
        },
      ),
    );
  }

  /// Fit, Fill and Stretch to Composition Area (ik:1664-1742, 1075-1091): the layer's box at
  /// the playhead moves to the scene's middle and every scale keyframe takes the factor.
  Future<void> _fitToScene(Layer l, String how) async {
    final parent = l.path.sublist(0, l.path.length - 1);
    final List<double> b;
    try {
      b = (await _call((v) => v.bounds(l.path, _ms - _base(parent)))).box;
    } on RenderFailure catch (e) {
      _message('$e');
      return;
    }
    final (bw, bh) = (b[2] - b[0], b[3] - b[1]);
    if (bw <= 0 || bh <= 0) return;
    final group = parent.isEmpty ? null : _find(parent);
    final w = (group?.sceneSize[0] ?? _viewer!.width).toDouble();
    final h = (group?.sceneSize[1] ?? _viewer!.height).toDouble();
    final (tw, th) = switch (how) {
      'stretch' => (w, h),
      _ when (how == 'fit') == (bh * w / bw <= h) => (w, bh * w / bw),
      _ => (bw * h / bh, h),
    };
    final (dx, dy) = (w / 2 - (b[0] + b[2]) / 2, h / 2 - (b[1] + b[3]) / 2);
    if (dx == 0 && dy == 0 && tw == bw && th == bh) return;
    await _edit({
      'op': 'batch',
      'ops': [
        {
          'op': 'translate',
          'path': l.path,
          'by': [dx, dy, 0],
        },
        {
          'op': 'scale_by',
          'path': l.path,
          'by': [tw / bw, th / bh],
        },
      ],
    });
  }

  /// [sel] with each layer's bounds at [local] ms (boundsAtTime).
  Future<List<Picked>> _pickedBounds(List<Layer> sel, int local) async {
    // One call for all; a layer an edit just removed (a group, a delete) has none any more.
    final all = await _call(
      (v) => v.boundsAll([for (final o in sel) o.path], local),
    ).then<List<List<double>?>>((b) => b, onError: (Object _) => const []);
    return [
      for (final (i, o) in sel.indexed)
        (
          layer: o,
          bounds: const {'audio', 'null', 'camera'}.contains(o.kind)
              ? null
              : all.elementAtOrNull(i),
        ),
    ];
  }

  bool _aiPathEq(List<int> a, List<int>? b) {
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<AiLayerRef> _aiLayerRefs(List<Layer> layers) {
    final out = <AiLayerRef>[];
    for (final l in layers) {
      final fill = l.fill;
      final hasMedia = fill['media'] != null || fill['type'] == 'media';
      final isMedia = l.kind == 'shape' && hasMedia;
      final sc = l.props['scale']?.value;
      final op = l.props['opacity']?.value;
      final rot = l.props['rotation']?.value;
      final loc = l.props['location']?.value;
      final spd = l.props['speed']?.value;
      final fc = l.props['fill_color']?.value;
      final tx = l.text;
      out.add(
        AiLayerRef(
          path: List<int>.from(l.path),
          label: l.label,
          kind: l.kind,
          startMs: l.startMs,
          endMs: l.endMs,
          isMedia: isMedia,
          scale: sc != null && sc.length >= 2
              ? [sc[0], sc[1]]
              : const [1.0, 1.0],
          text: tx?['content']?.toString() ?? '',
          textSize: (tx?['size'] as num?)?.toDouble() ?? 0,
          textAlign: tx?['align']?.toString() ?? '',
          textFont: tx?['font']?.toString() ?? '',
          hidden: l.hidden,
          fillType: fill['type']?.toString() ?? '',
          mediaMode: fill['media_mode']?.toString() ?? '',
          fillColor: fc != null && fc.length >= 4
              ? [fc[0], fc[1], fc[2], fc[3]]
              : const [1.0, 1.0, 1.0, 1.0],
          opacity: op != null && op.isNotEmpty ? op[0] : 1.0,
          rotation: rot != null && rot.isNotEmpty ? rot[0] : 0.0,
          location: loc != null && loc.length >= 3
              ? [loc[0], loc[1], loc[2]]
              : const [0.0, 0.0, 0.0],
          speed: spd != null && spd.isNotEmpty && spd[0] > 0 ? spd[0] : 1.0,
          effects: [for (final e in l.effects) e.id],
          selected: _aiPathEq(l.path, _selected),
        ),
      );
      if (l.children.isNotEmpty) out.addAll(_aiLayerRefs(l.children));
    }
    return out;
  }

  /// Applies an AI prompt to the active project with real, verified edit ops.
  /// Returns the reply/status text shown in the floating AI chat.
  Future<String> _applyProjectActionFromAi(
    String prompt,
    String commandId,
    void Function(String status) onStatus,
  ) async {
    final p = prompt.trim();
    if (p.isEmpty) return 'Tulis perintah dulu ya.';
    if (_viewer == null) return 'Project belum siap.';

    void remember(String reply) {
      _aiHistory.add(('user', p));
      _aiHistory.add(('assistant', reply));
      while (_aiHistory.length > 12) {
        _aiHistory.removeAt(0);
      }
    }

    onStatus('AI membaca perintah...');
    final duration = math.max(_endMs + 1, _viewer?.durationMs ?? 0);
    var layers = _layers;
    if (layers.isEmpty) {
      try {
        layers = await _call((v) => v.layers(_ms.clamp(0, _endMs)));
      } catch (_) {}
    }
    final refs = _aiLayerRefs(layers);
    final media = refs.where((r) => r.isMedia).toList();
    final sceneW = _viewer?.width ?? 1080;
    final sceneH = _viewer?.height ?? 1920;
    final focus = _aiFocus.isEmpty ? null : _aiFocus;

    AiPlan? plan = heuristicPlan(
      p,
      refs,
      projectDurationMs: duration,
      selectedPath: _selected,
      sceneWidth: sceneW,
      sceneHeight: sceneH,
      focusPaths: focus,
    );
    if (plan == null && commandId == 'jj_video') {
      plan = buildJjPlan(
        media,
        projectDurationMs: duration,
        sceneWidth: sceneW,
        sceneHeight: sceneH,
        maxLayerId: maxLayerId(refs),
        prompt: p,
        selectedPath: _selected,
      );
    }
    if (plan == null) {
      AiConfig? cfg = aiConfigNotifier.value;
      if (cfg == null) {
        try {
          cfg = await const AiConfigStore().load().timeout(
            const Duration(seconds: 2),
          );
        } catch (_) {
          cfg = null;
        }
      }
      if (cfg != null && cfg.isComplete) {
        onStatus('AI sedang memahami perintah...');
        try {
          final raw = await const AiService()
              .chat(
                cfg,
                history: const [],
                userText: aiPlanPrompt(
                  userPrompt: p,
                  layers: refs,
                  projectDurationMs: duration,
                  selectedPath: _selected,
                  sceneWidth: sceneW,
                  sceneHeight: sceneH,
                  history: [
                    for (final t in _aiHistory)
                      {'role': t.$1, 'text': t.$2},
                  ],
                ),
              )
              .timeout(const Duration(seconds: 30));
          plan = parseAiJsonPlan(
            raw,
            refs,
            projectDurationMs: duration,
            selectedPath: _selected,
            sceneWidth: sceneW,
            sceneHeight: sceneH,
            focusPaths: focus,
          );
          plan ??= AiPlan(
            steps: const [],
            summary: raw.trim().isEmpty
                ? 'AI tidak memberi jawaban.'
                : raw.trim(),
          );
        } catch (e) {
          plan = AiPlan(
            steps: const [],
            summary: 'Gagal menghubungi AI: $e',
          );
        }
      } else {
        final clauses = splitAiClauses(p);
        final first = clauses.isEmpty ? p : clauses.first;
        plan = AiPlan(
          steps: const [],
          summary:
              'Perintah "$first" belum dikenali tanpa API key. Coba: '
              '"buatkan transisi dari 2 foto", "buatkan jj", "tambahkan judul ...", '
              '"warnai judul merah", "perbesar foto 1", atau "hapus layer 2". '
              'Pasang API key lewat tombol Ai untuk perintah bebas.',
        );
      }
    }

    if (!plan.hasEdits) {
      remember(plan.summary);
      onStatus(plan.summary);
      return plan.summary;
    }

    EditState? last;
    for (final step in plan.steps) {
      if (step.ops.isEmpty) continue;
      onStatus(step.status);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      if (_disposed || !mounted) return 'Dibatalkan: editor sudah ditutup.';
      for (final op in step.ops) {
        try {
          final state = await _call((v) => v.apply(op));
          last = state;
        } on RenderFailure catch (e) {
          _message('Not changed: $e');
          if (last != null) {
            _setUndo(last);
            _show(_ms.clamp(0, _endMs));
          }
          final msg = 'Gagal di langkah "${step.status}": $e';
          remember(msg);
          onStatus(msg);
          return msg;
        } catch (e) {
          if (last != null) {
            _setUndo(last);
            _show(_ms.clamp(0, _endMs));
          }
          final msg = 'Gagal di langkah "${step.status}": $e';
          remember(msg);
          onStatus(msg);
          return msg;
        }
      }
      if (last != null) {
        _setUndo(last);
        _show(_ms.clamp(0, _endMs));
      }
      try {
        final fresh = await _call((v) => v.layers(_ms.clamp(0, _endMs)));
        if (mounted && !_disposed) setState(() => _layers = fresh);
      } catch (_) {}
    }

    // Verify the transition really landed on the project layers.
    if (plan.verifyA != null && plan.verifyB != null) {
      final a = _find(plan.verifyA!, _layers);
      final b = _find(plan.verifyB!, _layers);
      final ok =
          a != null &&
          b != null &&
          a.endMs > b.startMs &&
          (a.props['opacity']?.keyed ?? false) &&
          (b.props['opacity']?.keyed ?? false);
      if (!ok) {
        final msg =
            'Perintah dijalankan, tapi verifikasi transisi gagal (layer: ${a?.label ?? '?'} / ${b?.label ?? '?'}).';
        remember(msg);
        onStatus(msg);
        return msg;
      }
    }

    // The editor may have changed layers; sync selection/focus from the plan
    // so the next follow-up command knows which layers were just edited.
    var fresh = _layers;
    try {
      fresh = await _call((v) => v.layers(_ms.clamp(0, _endMs)));
      if (mounted && !_disposed) setState(() => _layers = fresh);
    } catch (_) {}
    List<int>? newSelected = _selected;
    if (plan.clearSelection) newSelected = null;
    if (plan.selectPath != null) {
      newSelected = _find(plan.selectPath!, fresh) != null
          ? List<int>.from(plan.selectPath!)
          : null;
    }
    if (newSelected != null && _find(newSelected, fresh) == null) {
      newSelected = null;
    }
    List<List<int>> nextFocus;
    if (plan.clearFocus) {
      nextFocus = const [];
    } else if (plan.targets.isNotEmpty) {
      nextFocus = [
        for (final t in plan.targets)
          if (_find(t, fresh) != null) List<int>.from(t),
      ];
    } else if (plan.selectPath != null && newSelected != null) {
      nextFocus = [List<int>.from(newSelected)];
    } else if (plan.clearSelection) {
      nextFocus = const [];
    } else {
      nextFocus = _aiFocus;
    }
    _aiFocus = nextFocus;
    final selChanged =
        (newSelected != null || _selected != null) &&
        !_aiPathEq(newSelected ?? const [], _selected);
    if (mounted && !_disposed && selChanged) {
      setState(() => _selected = newSelected);
    }

    if (plan.previewAtMs != null) {
      _show(plan.previewAtMs!.clamp(0, _endMs).toInt());
    }
    remember(plan.summary);
    onStatus(plan.summary);
    return plan.summary;
  }

  Future<void> _openAiStart() async {
    if (_aiActive) return;
    final started = await showAiStartSheet(context);
    if (started == true && mounted && !_disposed) {
      _aiFocus = const [];
      _aiHistory.clear();
      setState(() => _aiActive = true);
    }
  }

  Future<void> _settings() async {
    final s = await _call((v) => v.settings());
    if (!mounted) return;
    final bg = [for (final c in s['background'] as List) (c as num).toDouble()];
    String hex(double c) =>
        (c * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    ProjectSettings was = (
      title: s['title'] as String,
      width: s['width'] as int,
      height: s['height'] as int,
      fps: (s['fps'] as num).round(),
      background: '${hex(bg[3])}${hex(bg[0])}${hex(bg[1])}${hex(bg[2])}',
    );
    await showAmProjectSettings(
      context,
      desk: _desktopOs && MediaQuery.sizeOf(context).width >= _deskMinWidth,
      current: was,
      editTime: () => _editMs,
      onStats: () async {
        await _readCatalog();
        if (!mounted) return;
        showProjectStats(
          context,
          layers: _layers,
          effectName: (id) => _fx?[id]?['name'] as String? ?? id,
          mediaDir: widget.mediaDir,
          lengthMs: _viewer?.durationMs ?? 0,
          width: was.width,
          height: was.height,
          fps: was.fps,
        );
      },
      onChanged: (p) {
        final n = int.parse(p.background, radix: 16);
        double ch(int shift) => ((n >> shift) & 0xff) / 255;
        _edit({
          'op': 'set_scene',
          if (p.width != was.width || p.height != was.height) ...{
            'width': p.width,
            'height': p.height,
          },
          if (p.fps != was.fps) 'fps': p.fps,
          if (p.background != was.background)
            'background': [ch(16), ch(8), ch(0), ch(24)],
        });
        was = p;
      },
    );
  }

  void _dragEnd(Layer l) {
    final d = _drag;
    if (d == null) return;
    final op = _valueOp(l, d.$1, d.$2);
    () async {
      await _liveRun;
      if (op != null) await _edit(op);
      if (_batchOpen && !_disposed) {
        _batchOpen = false;
        await _call((v) => v.batch(false));
      }
    }();
    // The dragged value stays shown until the edit's layers arrive.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      if (mounted && identical(_drag, d)) setState(() => _drag = null);
    });
  }

  void _setZoom(double z) {
    setState(() => _zoom = z.clamp(0.01, 64.0));
    _show(_ms);
  }

  /// gLa/g.java: the zoom box's steps; + goes to the next one up, - to the next one down.
  static const _zoomSteps = [
    0.01,
    0.05,
    0.1,
    0.25,
    0.5,
    1.0,
    1.5,
    2.0,
    3.0,
    4.0,
    8.0,
    16.0,
    32.0,
    64.0, //
  ];

  /// The view-mode Solo button (gLa/Ts): normal, only the selection, the selection at 50%.
  int _soloMode = 0;

  /// AM's camera view (UserPreviewMode.cameraPreview): off when a project opens.
  bool _cameraView = false;
  int _gridSpacing = 40;

  /// The ids the Solo mode acts on: the selected layer or the multi-selection, main scene only.
  List<int> get _soloIds => _scope.isNotEmpty
      ? const []
      : _selected != null
      ? [_selected!.first]
      : _multi.toList();

  String _soloSent = '';
  void _syncSolo() {
    final v = _viewer;
    if (v == null) return;
    final ids = _soloIds;
    final key = '$_soloMode $ids';
    if (key == _soloSent) return;
    _soloSent = key;
    v.solo(ids.isEmpty ? 0 : _soloMode, ids);
    _show(_ms);
  }

  /// EA.S77: turning the grid on asks its spacing (5..500) in a vertical spinner beside the
  /// panel, its middle at the grid button's bottom.
  void _gridSpinner(BuildContext anchor) {
    final box = anchor.findRenderObject()! as RenderBox;
    final at = box.localToGlobal(Offset.zero) & box.size;
    showDialog<void>(
      context: anchor,
      barrierColor: Colors.transparent,
      builder: (context) => Stack(
        children: [
          Positioned(
            left: at.left - 50,
            top: at.bottom - 179 / 2,
            width: 45,
            height: 179,
            child: StatefulBuilder(
              builder: (context, set) => Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: AmColors.s9,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: RotatedBox(
                        quarterTurns: 1,
                        child: AmValueSpinner(
                          value: _gridSpacing,
                          min: 5,
                          max: 500,
                          bright: const {40},
                          onChanged: (n) {
                            set(() {});
                            setState(() => _gridSpacing = n);
                          },
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 40,
                      child: Center(
                        child: Text(
                          '$_gridSpacing',
                          style: const TextStyle(
                            fontSize: 14,
                            color: AmColors.w1,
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
    );
  }

  /// The view-mode panel (viewmodeHolder): as wide as a play bar button, from the nav bar to
  /// the play bar, S9; pixel, grid, solo and camera share the height, the zoom box takes 1.8.
  Widget _viewModePanel(Viewer v, double width) {
    final hasSelection = _selected != null || _multi.isNotEmpty;
    final hasCamera = _layers.any((l) => l.kind == 'camera');
    Widget cell(Widget child) => Expanded(flex: 10, child: child);
    return Container(
      width: width,
      color: AmColors.s9,
      child: Column(
        children: [
          cell(
            AmIconButton(
              icon: _pixel
                  ? 'ic_viewmode_pixel_preview_on'
                  : 'ic_viewmode_pixel_preview_off',
              tooltip: 'Pixel preview',
              onPressed: () => setState(() => _pixel = !_pixel),
            ),
          ),
          cell(
            Builder(
              builder: (anchor) => AmIconButton(
                icon: 'ic_preview_mode_grid_off',
                tooltip: _grid ? 'Hide grid' : 'Show grid',
                color: _grid ? AmColors.y1 : AmColors.w1,
                onPressed: () {
                  setState(() => _grid = !_grid);
                  if (_grid) _gridSpinner(anchor);
                },
              ),
            ),
          ),
          cell(
            hasSelection
                ? AmIconButton(
                    icon: switch (_soloMode) {
                      1 => 'ic_preview_mode_solo_on',
                      2 => 'ic_preview_mode_solo_off_50',
                      _ => 'ic_preview_mode_solo_off',
                    },
                    tooltip: 'Solo',
                    onPressed: () =>
                        setState(() => _soloMode = (_soloMode + 1) % 3),
                  )
                // Disabled with nothing selected, as AM's is (EA:6567-6585).
                : const Center(
                    child: AmIcon('ic_preview_mode_solo_off_disabled'),
                  ),
          ),
          cell(
            // EA.RTt: enabled while the scene has a camera, hidden ones too (EA:4303).
            hasCamera
                ? AmIconButton(
                    icon: _cameraView
                        ? 'ic_preview_mode_camera_on'
                        : 'ic_preview_mode_camera_off',
                    tooltip: 'Active Camera View',
                    color: _cameraView ? AmColors.y1 : AmColors.w1,
                    onPressed: () {
                      setState(() => _cameraView = !_cameraView);
                      _viewer?.cameraView(_cameraView);
                      _show(_ms);
                    },
                  )
                : const Center(
                    child: AmIcon(
                      'ic_preview_mode_camera_off',
                      color: AmColors.s1,
                    ),
                  ),
          ),
          Expanded(
            flex: 18,
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Container(
                decoration: BoxDecoration(
                  color: AmColors.a10,
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: AmIconButton(
                        icon: 'ic_viewmode_zoom_in',
                        tooltip: 'Zoom in',
                        onPressed: () => _setZoom(
                          _zoomSteps.firstWhere(
                            (s) => s > _zoom + 1e-6,
                            orElse: () => 64,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 20,
                      child: Center(
                        child: Text(
                          _zoom * 100 >= 99999
                              ? '99999+'
                              : '${(_zoom * 100).toInt()}%',
                          style: const TextStyle(
                            fontSize: 10,
                            color: AmColors.w1,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: AmIconButton(
                        icon: 'ic_viewmode_zoom_out',
                        tooltip: 'Zoom out',
                        onPressed: () => _setZoom(
                          _zoomSteps.lastWhere(
                            (s) => s < _zoom - 1e-6,
                            orElse: () => 0.01,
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
    );
  }

  Future<String?> _ask(
    String title,
    String text, {
    TextInputType? keyboard,
    String ok = 'OK',
  }) => showDialog<String>(
    context: context,
    builder: (context) =>
        _AskDialog(title: title, text: text, keyboard: keyboard, ok: ok),
  );

  Future<double?> _askNumber(String label, double value) async {
    final text = await _ask(
      label,
      _number(value),
      keyboard: const TextInputType.numberWithOptions(
        signed: true,
        decimal: true,
      ),
    );
    final v = text == null ? null : double.tryParse(text.trim());
    return v != null && v.isFinite ? v : null;
  }

  Future<void> _rename(Layer l) async {
    final label = await _ask('Rename layer', l.label, ok: 'Rename');
    if (label != null && label != l.label) {
      _edit({'op': 'set_label', 'path': l.path, 'label': label});
    }
  }

  /// Asks for `#AARRGGBB`; null if cancelled or not a color.
  Future<List<double>?> _pickColor(List<double> current) async {
    final text = await _ask('Color (#AARRGGBB)', _hex(current));
    if (text == null) return null;
    final m = RegExp(r'^#?([0-9a-fA-F]{8})$').firstMatch(text.trim());
    if (m == null) {
      _message('Not changed: use #AARRGGBB');
      return null;
    }
    final n = int.parse(m.group(1)!, radix: 16);
    double ch(int shift) => ((n >> shift) & 0xff) / 255;
    return [ch(16), ch(8), ch(0), ch(24)];
  }

  /// Copies a picked file into the project's media as `amproj:<name>`, the way a project
  /// package names its media, and adds a layer for it.
  Future<void> _addMedia({
    required bool sound,
    ({String name, Stream<List<int>> data})? picked,
    DeviceMedia? device,
  }) async {
    final media = await _importMedia(
      sound: sound,
      picked: picked,
      device: device,
    );
    if (media != null) {
      await _edit({
        'op': 'add_media',
        'parent': _scope,
        ...media,
        ..._newSpan(),
      });
    }
  }

  /// Color & Fill's Select media: an image or video picked and copied as [_addMedia] copies it.
  /// CatsLoveCut's addition: when other layers of the same kind carry the same label (a preset's
  /// `REPLACE: foto 2` cuts), it offers to fill them all in one undo step.
  Future<void> _pickFillMedia(Layer l) async {
    final media = await _importMedia(sound: false);
    if (media == null || !mounted) return;
    final twins = <Layer>[
      if (l.label.trim().isNotEmpty)
        for (final o in _allLayers(_layers))
          if (o.label == l.label &&
              o.kind == l.kind &&
              !listEquals(o.path, l.path))
            o,
    ];
    final all =
        twins.isNotEmpty && await _fillAllDialog(l.label, twins.length + 1);
    if (!mounted) return;
    await _edit({
      'op': 'batch',
      'ops': [
        for (final t in [l, if (all) ...twins])
          {'op': 'set_media_fill', 'path': t.path, ...media},
      ],
    });
  }

  Iterable<Layer> _allLayers(List<Layer> list) sync* {
    for (final l in list) {
      yield l;
      yield* _allLayers(l.children);
    }
  }

  Future<bool> _fillAllDialog(String label, int count) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: AmColors.s8,
          title: Text(
            'Fill all $count layers named "$label"?',
            style: const TextStyle(color: AmColors.w1),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(d).pop(false),
              child: const Text('Only this one'),
            ),
            TextButton(
              onPressed: () => Navigator.of(d).pop(true),
              child: Text('All $count'),
            ),
          ],
        ),
      ) ==
      true;

  /// The picked file copied into the project's media, with what the media ops take; null when
  /// cancelled or not usable. [device]: an item of the add popup's browser, copied straight from the MediaStore, whose
  /// size and length the MediaStore already knows.
  Future<Map<String, Object?>?> _importMedia({
    required bool sound,
    ({String name, Stream<List<int>> data})? picked,
    DeviceMedia? device,
  }) async {
    final dir = widget.mediaDir;
    if (dir == null) {
      _message('This project has no media folder');
      return null;
    }
    try {
      if (device == null) picked ??= await widget.mediaPicker(sound);
    } catch (e) {
      _message('Could not open the file picker: $e');
      return null;
    }
    final fileName = device?.name ?? picked?.name;
    if (fileName == null) return null;
    final mime = mediaMime(fileName);
    if (mime == null || mime.startsWith('audio/') != sound) {
      _message('Not added: $fileName is not a file CatsLoveCut can use here');
      return null;
    }
    try {
      await Directory(dir).create(recursive: true);
      // A name not used yet: clip.mp4, clip-1.mp4, ...
      final dot = fileName.lastIndexOf('.');
      final stem = fileName
          .substring(0, dot)
          .replaceAll(RegExp(r'[/\\:]'), '_');
      final ext = fileName.substring(dot);
      var name = '$stem$ext';
      for (var i = 1; File('$dir/$name').existsSync(); i++) {
        name = '$stem-$i$ext';
      }
      final file = File('$dir/$name');
      if (device != null) {
        await copyDeviceMedia(device.uri, file.path);
      } else {
        final sink = file.openWrite();
        await sink.addStream(picked!.data);
        await sink.close();
      }
      final known =
          device != null &&
          (sound
              ? device.ms > 0
              : device.width > 0 &&
                    device.height > 0 &&
                    (mime.startsWith('image/') || device.ms > 0));
      final info = known
          ? (
              width: device.width,
              height: device.height,
              ms: mime.startsWith('image/') ? null : device.ms,
            )
          : await probeMedia(file.path, mime);
      final uri = 'amproj:$name';
      _viewer?.mediaFile(uri, file.path);
      return {
        'uri': uri,
        'filename': name,
        'mime': mime,
        'width': info.width,
        'height': info.height,
        'duration_ms': info.ms,
        'size': await file.length(),
      };
    } catch (e) {
      _message('Not added: $e');
      return null;
    }
  }

  /// AM's text editor for the text layer [l], or for a new one when [l] is null.
  Future<void> _editText(Layer? l) async {
    final t = l?.text;
    final picked = await showTextEditor(
      context,
      start: (
        content: t?['content'] as String? ?? '',
        size: (t?['size'] as num?)?.toDouble() ?? 18,
        align: t?['align'] as String? ?? 'left',
        color: l == null ? [1.0, 1.0, 1.0, 1.0] : _value(l, 'fill_color'),
        font: t?['font'] as String? ?? 'googlefonts?name=Roboto&weight=400',
      ),
      font: t?['font'] as String? ?? 'googlefonts?name=Roboto&weight=400',
      askNumber: _askNumber,
      askColor: _pickColor,
    );
    if (picked == null || !mounted) return;
    if (l == null) {
      if (picked.content.isEmpty) return;
      _edit({
        'op': 'add_text',
        'parent': _scope,
        ..._newSpan(),
        'content': picked.content,
        'size': picked.size,
        'align': picked.align,
        'color': picked.color,
        'font': picked.font,
      });
      return;
    }
    final state = l.props['fill_color'];
    _edit({
      'op': 'batch',
      'ops': [
        {
          'op': 'set_text',
          'path': l.path,
          'content': picked.content,
          'size': picked.size,
          'align': picked.align,
          'font': picked.font,
        },
        if (state != null)
          {
            'op': 'set_value',
            'path': l.path,
            'prop': 'fill_color',
            'value': picked.color,
            'at': _keyHere(l, state) >= 0
                ? state.keys[_keyHere(l, state)].t
                : _t(l),
          },
      ],
    });
  }

  Future<void> _setEdge(Layer l, String edge, Map<String, Object> change) =>
      _edit({'op': 'set_edge', 'path': l.path, 'edge': edge, ...change});

  // ---- Layout ----

  @override
  Widget build(BuildContext context) {
    final viewer = _viewer;
    _titleScaler = MediaQuery.textScalerOf(context);
    // Back steps out as AM's does: the tool, the layer, the add menu, then the editor.
    return PopScope(
      canPop:
          _selected == null &&
          _multi.isEmpty &&
          !_addOpen &&
          _scope.isEmpty &&
          _keeping == null,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_multi.isNotEmpty) return setState(() => _multi = {});
        if (_tool != null) return setState(() => _tool = null);
        if (_selected != null) return setState(_deselect);
        if (_addOpen) return setState(() => _addOpen = false);
        if (_scope.isNotEmpty) return setState(_leaveGroup);
        // Leaves once the last edits are kept.
        while (_keeping != null) {
          await _keeping;
        }
        if (mounted) Navigator.of(this.context).pop();
      },
      child: Theme(
        data: amTextTheme(
          ThemeData(
            brightness: Brightness.dark,
            scaffoldBackgroundColor: AmColors.a10,
            colorScheme: const ColorScheme.dark(
              primary: AmColors.y1,
              surface: AmColors.a9,
            ),
          ),
        ),
        // AM sizes its editor text in dp, which the system font size leaves alone.
        child: MediaQuery.withNoTextScaling(
          child: Scaffold(
            backgroundColor: AmColors.a10,
            body: SafeArea(
              child: viewer == null
                  ? Column(
                      children: [
                        _navBar(),
                        Expanded(
                          child: Center(
                            child: _error != null
                                ? Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Text(
                                      _error!,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: AmColors.w1,
                                      ),
                                    ),
                                  )
                                : const Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      CircularProgressIndicator(
                                        color: AmColors.y1,
                                      ),
                                      SizedBox(height: 16),
                                      Text(
                                        'Preparing the renderer…',
                                        style: TextStyle(color: AmColors.w1),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ],
                    )
                  : CallbackShortcuts(
                      bindings: {
                        for (final k in {
                          const SingleActivator(LogicalKeyboardKey.space):
                              _togglePlay,
                          if (_desktopOs) ..._deskKeys(),
                        }.entries)
                          _NotTyping(k.key): k.value,
                      },
                      child: Focus(
                        autofocus: true,
                        child: Stack(
                          children: [
                            _editor(viewer),
                            if (_aiActive)
                              AiFloatingPanel(
                                onStop: () {
                                  _aiFocus = const [];
                                  _aiHistory.clear();
                                  if (mounted) setState(() => _aiActive = false);
                                },
                                onApply: (prompt, onStatus) =>
                                    _applyProjectActionFromAi(prompt, 'auto', onStatus),
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- Desk layout (AbsentMotion's DeskWorkspace)

  static final _desktopOs =
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  /// Narrower windows keep the phone layout.
  static const _deskMinWidth = 900.0;

  // shortcut: the pane sizes reset with each editor; AbsentMotion keeps them in prefs.
  double _deskInspector = 400, _deskTimeline = 0.34;
  Widget? _lastInspector;

  /// What [_deskKeys] binds, for the shortcut list; Mod is Cmd on a Mac, Ctrl elsewhere.
  static const deskKeyList = [
    ('Space', 'Play or pause'),
    ('Left / Right', 'Previous or next bookmark, layer edge or keyframe'),
    ('Shift + Left / Right', 'One frame back or ahead'),
    ('Home / End', 'Start or end'),
    ('M', 'Add or remove a bookmark at the playhead'),
    ('S', 'Split the selected layer at the playhead'),
    ('[ / ]', 'Trim the selected layer\'s start or end to the playhead'),
    ('Mod + C / V', 'Copy or paste layers'),
    ('Mod + D', 'Duplicate layers'),
    ('Delete', 'Delete the selected layer'),
    ('Mod + Z', 'Undo'),
    ('Mod + Shift + Z, Mod + Y', 'Redo'),
    ('Mod + E', 'Export'),
    ('Esc', 'Deselect'),
    ('?', 'This list'),
  ];

  /// DeskShortcuts' defaults that CatsLoveCut has actions for, and CatsLoveCut's own; Mod is Cmd on a
  /// Mac, Ctrl elsewhere. Keys without Mod do nothing while a text field has focus.
  Map<ShortcutActivator, VoidCallback> _deskKeys() {
    final mac = Platform.isMacOS;
    SingleActivator mod(LogicalKeyboardKey k, {bool shift = false}) =>
        SingleActivator(k, meta: mac, control: !mac, shift: shift);
    VoidCallback bare(VoidCallback f) => () {
      if (!_typing()) f();
    };
    Layer? sel() => _selected == null ? null : _find(_selected!);
    List<Layer> targets() => sel() != null ? [sel()!] : _picked();
    void at(String op) {
      final l = sel();
      if (l != null) _edit({'op': op, 'path': l.path, 'ms': _msIn(l)});
    }

    void undo() {
      if (_canUndo) _undo();
    }

    void redo() {
      if (_canRedo) _undo(redo: true);
    }

    void delete() {
      final l = _selected == null ? null : _find(_selected!);
      if (l != null) _edit({'op': 'remove', 'path': l.path});
    }

    return {
      mod(LogicalKeyboardKey.keyZ): undo,
      mod(LogicalKeyboardKey.keyZ, shift: true): redo,
      mod(LogicalKeyboardKey.keyY): redo,
      mod(LogicalKeyboardKey.keyC): () {
        if (targets().isNotEmpty) _copyLayers(targets());
      },
      mod(LogicalKeyboardKey.keyV): () => _pasteLayers(
        sel() == null ? _scope : sel()!.path.sublist(0, sel()!.path.length - 1),
      ),
      mod(LogicalKeyboardKey.keyD): () {
        if (targets().isNotEmpty) _duplicateLayers(targets());
      },
      mod(LogicalKeyboardKey.keyE): _share,
      const SingleActivator(LogicalKeyboardKey.arrowLeft): bare(
        () => _skip(-1),
      ),
      const SingleActivator(LogicalKeyboardKey.arrowRight): bare(
        () => _skip(1),
      ),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): bare(
        () => _seek(math.max(0, _ms - _frameMs)),
      ),
      const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): bare(
        () => _seek(math.min(_endMs, _ms + _frameMs)),
      ),
      const SingleActivator(LogicalKeyboardKey.home): bare(() => _seek(0)),
      const SingleActivator(LogicalKeyboardKey.end): bare(() => _seek(_endMs)),
      const SingleActivator(LogicalKeyboardKey.keyM): bare(_toggleBookmark),
      const SingleActivator(LogicalKeyboardKey.keyS): bare(() => at('split')),
      const SingleActivator(LogicalKeyboardKey.bracketLeft): bare(
        () => at('trim_start'),
      ),
      const SingleActivator(LogicalKeyboardKey.bracketRight): bare(
        () => at('trim_end'),
      ),
      const SingleActivator(LogicalKeyboardKey.delete): bare(delete),
      const SingleActivator(LogicalKeyboardKey.backspace): bare(delete),
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          setState(_deselect),
      const CharacterActivator('?'): bare(_showDeskKeys),
    };
  }

  void _showDeskKeys() => showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      backgroundColor: AmColors.s8,
      title: const Text(
        'Keyboard Shortcuts',
        style: TextStyle(color: AmColors.w1),
      ),
      content: SingleChildScrollView(
        child: Table(
          columnWidths: const {0: IntrinsicColumnWidth()},
          children: [
            for (final (keys, what) in deskKeyList)
              TableRow(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 4, 16, 4),
                    child: Text(
                      keys.replaceAll('Mod', Platform.isMacOS ? 'Cmd' : 'Ctrl'),
                      style: const TextStyle(color: AmColors.y1),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      what,
                      style: const TextStyle(color: AmColors.w1),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(d).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  /// The preview and its play bar beside the inspector, the timeline under both, with
  /// splitters between: inspector 384-560 dp, timeline 180 dp up to 60% of the height.
  Widget _deskBody(
    Widget topBar,
    Viewer v,
    Widget playBar,
    Widget timeline,
    Widget? inspector,
  ) => LayoutBuilder(
    builder: (context, c) {
      // While the window reshapes past 900 dp, the layout keeps 900 and is cut at the right.
      if (c.maxWidth < _deskMinWidth) {
        return ClipRect(
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: _deskMinWidth,
            maxWidth: _deskMinWidth,
            child: _deskBody(topBar, v, playBar, timeline, inspector),
          ),
        );
      }
      final h = c.maxHeight;
      final timelineH = (h * _deskTimeline).clamp(180.0, h * 0.6);
      return Column(
        children: [
          topBar,
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Expanded(child: _preview(v)),
                      playBar,
                    ],
                  ),
                ),
                // Slides in and out; the last panel stays drawn while it slides out.
                TweenAnimationBuilder<double>(
                  tween: Tween(end: inspector == null ? 0 : 1),
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeInOut,
                  builder: (context, k, _) => k == 0 && inspector == null
                      ? const SizedBox.shrink()
                      : ClipRect(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            widthFactor: k,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                AmSplitter(
                                  vertical: true,
                                  onDrag: (d) => setState(
                                    () => _deskInspector = (_deskInspector - d)
                                        .clamp(384.0, 560.0),
                                  ),
                                ),
                                SizedBox(
                                  width: _deskInspector,
                                  child: _lastInspector =
                                      inspector ?? _lastInspector,
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
          AmSplitter(
            vertical: false,
            onDrag: (d) => setState(
              () => _deskTimeline = ((timelineH - d) / h).clamp(0.1, 0.6),
            ),
          ),
          SizedBox(height: timelineH, child: timeline),
        ],
      );
    },
  );

  /// The inspector, After Effects style: the layer's top row, then every tool as a section
  /// that opens its panel in place. Edit Points and Edit Drawing still take the whole
  /// inspector. With no layer it is hidden and the preview takes its room; the add popup
  /// floats over the + button instead, as on a phone.
  // shortcut: one section open at a time, since the tools share one tab and row state
  // (_tool, _tab, _border, ...); give each section its own state to open several.
  Widget? _inspector(Layer? selected, AmTool? tool, Viewer v) =>
      selected == null
      ? null
      : ColoredBox(
          color: AmColors.a9,
          child: tool == AmTool.editPoints || tool == AmTool.editDrawing
              ? LayoutBuilder(
                  builder: (context, c) =>
                      _layerPanel(selected, tool, v, height: c.maxHeight),
                )
              : ListView(
                  children: [
                    AmElementPanel(
                      sections: false,
                      layer: selected,
                      inRange:
                          _msIn(selected) > selected.startMs &&
                          _msIn(selected) < selected.endMs,
                      place: _msIn(selected) < selected.startMs
                          ? -1
                          : _msIn(selected) > selected.endMs
                          ? 1
                          : 0,
                      onMoveToPlayhead: () => _toPlayhead(selected, move: true),
                      onExpandToPlayhead: () =>
                          _toPlayhead(selected, move: false),
                      onTool: (t) => tool == t
                          ? setState(() => _tool = null)
                          : _openTool(selected, t),
                      // A section below instead of the phone's tile and dialog.
                      onBeats: null,
                      onTrimStart: () => _edit({
                        'op': 'trim_start',
                        'path': selected.path,
                        'ms': _msIn(selected),
                      }),
                      onTrimEnd: () => _edit({
                        'op': 'trim_end',
                        'path': selected.path,
                        'ms': _msIn(selected),
                      }),
                      onSplit: () => _edit({
                        'op': 'split',
                        'path': selected.path,
                        'ms': _msIn(selected),
                      }),
                    ),
                    if (tool == AmTool.volume)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                        child: SizedBox(
                          height: 168,
                          child: _volumeCard(selected),
                        ),
                      ),
                    if (tool == AmTool.speed)
                      _toolPanel(selected, AmTool.speed, v, height: 260),
                    if (selected.kind == 'audio' && selected.src != null)
                      AmInspectorSection(
                        icon: 'ic_bookmark_add',
                        label: 'Bookmark Beats',
                        open: _deskBeats?.$1 == selected.id,
                        onTap: () => _toggleDeskBeats(selected),
                        child: switch (_deskBeats?.$2) {
                          null => const Padding(
                            padding: EdgeInsets.all(14),
                            child: Center(
                              child: SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AmColors.y1,
                                ),
                              ),
                            ),
                          ),
                          final choices => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (label, marks) in choices)
                                InkWell(
                                  onTap: () => _setBeats(selected, marks),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      50,
                                      11,
                                      12,
                                      11,
                                    ),
                                    child: Text(
                                      label,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        color: AmColors.w1,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        },
                      ),
                    for (final (t, icon, label, on)
                        in AmElementPanel.deskSections(selected))
                      AmInspectorSection(
                        icon: icon,
                        label: label,
                        open: tool == t,
                        onTap: !on
                            ? null
                            : () => tool == t
                                  ? setState(() => _tool = null)
                                  : _openTool(selected, t),
                        child: tool == t
                            ? _toolPanel(
                                selected,
                                t,
                                v,
                                height: 260,
                                back: false,
                              )
                            : null,
                      ),
                  ],
                ),
        );

  /// The system font size, for the title: actionBarTextSize is AM's one sp text here.
  TextScaler _titleScaler = TextScaler.noScaling;

  void _leaveGroup() {
    _selected = _scope;
    _scope = _scope.sublist(0, _scope.length - 1);
  }

  Widget _navBar() => AmNavBar(
    title: _scope.isNotEmpty
        ? (_find(_scope)?.label ?? 'Group')
        : _title ??
              widget.name.replaceFirst(
                RegExp(r'\.xml$', caseSensitive: false),
                '',
              ),
    exitTooltip: _scope.isEmpty ? 'Back to projects' : 'Leave group',
    onExit: () => _scope.isEmpty
        ? Navigator.of(context).maybePop()
        : setState(_leaveGroup),
    onAi: _viewer == null ? null : _openAiStart,
    onSettings: _viewer == null ? null : _settings,
    onShare: _viewer == null ? null : _share,
    onRename: _scope.isEmpty && _viewer != null ? _renameProject : null,
    titleScaler: _titleScaler,
  );

  void _renameProject(String title) {
    setState(() => _title = title);
    _edit({'op': 'set_scene', 'title': title});
  }

  Widget _editor(Viewer v) {
    final selected = _selected == null ? null : _find(_selected!);
    final base = _base(_scope);
    final tool = selected == null ? null : _tool;
    final Widget topBar = _multi.isNotEmpty
        ? AmSelectBar(
            count: _multi.length,
            alignPage: _alignPage,
            onPage: (p) => setState(() => _alignPage = p),
            onCancel: () => setState(() => _multi = {}),
            onAction: _multiAction,
          )
        : switch ((selected, tool)) {
            (null, _) => _navBar(),
            // The volume card keeps the layer's own top bar (Df.hjU adds no top bar fragment).
            (final l?, null || AmTool.volume) => AmElementBar(
              layer: l,
              onBack: () => setState(_deselect),
              onRename: () => _rename(l),
              onDelete: () => _edit({'op': 'remove', 'path': l.path}),
              onMore: (anchor) => _layerMenu(anchor, l),
              parents: [
                for (final o in _siblings(l.path))
                  if (o.id != l.id) (o.id, o.label),
              ],
              onParent: (id) =>
                  _edit({'op': 'set_parent', 'path': l.path, 'parent': id}),
            ),
            (_?, AmTool.editDrawing) => AmDrawingBar(
              titleScaler: _titleScaler,
              onBack: () => setState(() {
                _tool = null;
                _spoid = false;
              }),
            ),
            (_?, AmTool.editPoints) => AmEditPointsBar(
              keyframes: _epKeys,
              titleScaler: _titleScaler,
              onMode: (k) => setState(() => _epKeys = k),
              onBack: () => setState(() => _tool = null),
            ),
            (final l?, final t?) => AmSettingBar(
              title: _toolTitles[t]!,
              titleScaler: _titleScaler,
              actions: t == AmTool.editShape ? _shapeBarButtons(l) : const [],
              onBack: () => setState(() {
                _tool = null;
                _endPicker = null;
              }),
            ),
          };
    final desk =
        _desktopOs &&
        // A reshaping window is a desk one even while it grows or shrinks past 900.
        (MediaQuery.sizeOf(context).width >= _deskMinWidth ||
            DeskWindow.resizes);
    final playBar = AmPlayBar(
      playing: _playing,
      level: () => _viewer?.level ?? 0,
      looping: _loop.value,
      onToggleLoop: _toggleLoop,
      onUndo: _canUndo ? _undo : null,
      onRedo: _canRedo ? () => _undo(redo: true) : null,
      // AM never dims these; with nothing further they do nothing.
      onPrevFrame: () => _skip(-1),
      onPlay: _togglePlay,
      onNextFrame: () => _skip(1),
      copyPaste: (anchor) => _copyPasteMenu(anchor, selected),
      previewOpen: _rail,
      onPreviewModes: () => setState(() => _rail = !_rail),
    );
    final timeline = AmTimeline(
      layers: _scope.isEmpty ? _layers : _find(_scope)?.children ?? const [],
      ms: _ms - base,
      durationMs: math.max(1, v.durationMs - base),
      fphs: v.fphs,
      thumbs: _thumbs,
      media: _barMedia,
      bookmarks: _marks,
      onToggleBookmark: _toggleBookmark,
      onBookmarkMenu: _bookmarkMenu,
      selected: selected,
      onSeek: (ms) => _seek(ms + base),
      onSeekBookmark: (ms) => _seek(ms + base, pastEnd: true),
      multi: _multi,
      onMulti: (set) => setState(() {
        _multi = set;
        _selected = null;
        _tool = null;
      }),
      onMoveMany: (spans) => _edit({
        'op': 'batch',
        'ops': [
          for (final (l, s, e) in spans)
            {'op': 'set_timing', 'path': l.path, 'start_ms': s, 'end_ms': e},
        ],
      }),
      onSelect: (l) => setState(() {
        _multi = {};
        _selected = l.path;
        _tool = null;
        _addOpen = false;
      }),
      // A desk click beside the bars closes the inspector, as Back does.
      onEmptyTap: desk && selected != null && _multi.isEmpty
          ? () => setState(_deselect)
          : null,
      onToggleHidden: (l) =>
          _edit({'op': 'set_hidden', 'path': l.path, 'hidden': !l.hidden}),
      // One drag is one edit, so one undo step (spec 5).
      onRetime: (l, edit, start, end) => _edit(switch (edit) {
        TimelineEdit.move => {
          'op': 'set_timing',
          'path': l.path,
          'start_ms': start,
          'end_ms': end,
        },
        TimelineEdit.trimStart => {
          'op': 'drag_trim',
          'path': l.path,
          'end': false,
          'ms': start,
        },
        TimelineEdit.trimEnd => {
          'op': 'drag_trim',
          'path': l.path,
          'end': true,
          'ms': end,
        },
      }),
      // Rows are drawn top layer first; the move op counts from the bottom.
      onReorder: (l, row) {
        final n =
            (_scope.isEmpty
                    ? _layers
                    : _find(_scope)?.children ?? const <Layer>[])
                .length;
        _edit({'op': 'move', 'path': l.path, 'index': n - 1 - row});
      },
    );
    return Stack(
      children: [
        if (desk)
          _deskBody(topBar, v, playBar, timeline, _inspector(selected, tool, v))
        else
          Column(
            children: [
              topBar,
              Expanded(child: _preview(v)),
              playBar,
              SizedBox(height: 280, child: timeline),
            ],
          ),
        if (_multi.isNotEmpty)
          Positioned(
            left: 6,
            right: 6,
            bottom: 6,
            child: AmSelectBottomBar(
              mode: timeBarMode(
                _picked(),
                _frameStart(_ms - base),
                _frameEnd(_ms - base),
              ),
              onAction: (a) {
                final local = _ms - base;
                _edit({
                  'op': 'time_action',
                  'paths': [for (final l in _picked()) l.path],
                  'action': a,
                  'now': local,
                  'frame_start': _frameStart(local),
                  'frame_end': _frameEnd(local),
                });
                // A split leaves multi-select, as AM's does.
                if (a == 'split') setState(() => _multi = {});
              },
            ),
          ),
        if (selected == null && _multi.isEmpty) ...[
          Positioned(
            right: 6,
            bottom: 6,
            child: Tooltip(
              message: 'Add layer',
              child: InkResponse(
                onTap: _openAdd,
                radius: 36,
                child: const AmIcon('add_layer_button', width: 73, height: 73),
              ),
            ),
          ),
        ],
        if (selected != null && !desk)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _layerPanel(selected, tool, v),
          ),
        if (_addOpen && selected == null)
          desk
              // A phone's popup, phone-wide, at the bottom right where the + button is.
              ? Positioned(right: 0, bottom: 0, width: 412, child: _addPopup())
              : Positioned(left: 0, right: 0, bottom: 0, child: _addPopup()),
      ],
    );
  }

  Widget _frameView() => _texture != null
      ? Texture(
          textureId: _texture!,
          filterQuality: _pixel ? FilterQuality.none : FilterQuality.medium,
        )
      : RawImage(
          image: _image,
          fit: BoxFit.contain,
          filterQuality: _pixel ? FilterQuality.none : FilterQuality.medium,
        );

  /// Move & Transform's marks over the frame: the snap guides of a trackpad drag, the location
  /// points (SER: full on the Move and Pivot tabs, as a hint on the others) and, on the Pivot
  /// tab (editmode_pivot, hidden while dragging), the pivot at location + pivot.
  // shortcut: only for layers at the top level, as the gradient ends; the path line between
  // keyframe points is left out.
  CustomPainter? _tfOverlay(Viewer v) {
    final sel = _selected;
    if (_tool != AmTool.moveTransform || sel == null || sel.length != 1) {
      return null;
    }
    final l = _find(sel);
    if (l == null) return null;
    Offset? pivot;
    if (_pivotTab && _tab == 0 && _drag?.$1 != 'pivot') {
      final loc = _value(l, 'location'), p = _value(l, 'pivot');
      if (loc.length >= 2 && p.length >= 2) {
        pivot = Offset(loc[0] + p[0], loc[1] + p[1]);
      }
    }
    final loc = l.props['location'];
    final values = loc != null && loc.keyed
        ? [for (final k in loc.keys) k.value]
        : [_value(l, 'location')];
    final points = [
      for (final v in values)
        if (v case [final x, final y, ...]) Offset(x, y),
    ];
    return _TransformMarks(
      _guides,
      points,
      _tab == 0 ? pivot : null,
      _tab != 0,
      v.width.toDouble(),
    );
  }

  /// The eyedropper's loupe (ic_spoid_preview, spoid_preview_radius 25 dp) over the frame,
  /// following the finger.
  Widget _spoidLayer(Widget frame) => LayoutBuilder(
    builder: (context, box) {
      Offset share(Offset p) => Offset(
        (p.dx / box.maxWidth).clamp(0.0, 1.0),
        (p.dy / box.maxHeight).clamp(0.0, 1.0),
      );
      return GestureDetector(
        onPanDown: (d) => _spoidDown(share(d.localPosition)),
        onPanUpdate: (d) => _spoidMove(share(d.localPosition)),
        onPanEnd: (_) => _spoidUp(),
        onPanCancel: _spoidUp,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(child: frame),
            Positioned(
              left: _spoidAt.dx * box.maxWidth - 25,
              top: _spoidAt.dy * box.maxHeight - 25,
              width: 50,
              height: 50,
              child: const IgnorePointer(child: AmIcon('ic_spoid_preview')),
            ),
          ],
        ),
      );
    },
  );

  /// AM's gradient ends (SceneElementRenderingKt, editmode_gradient_endpoints) over the frame.
  /// A drag anywhere moves the end nearer to where it began, by its share of the bounds
  /// (wGw.Vb.cC), once it passes the touch slop.
  // shortcut: the end moves live and the gradient is applied when the finger lifts; AM redraws
  // the gradient while dragging. Upgrade with live preview edits.
  Widget _gradientLayer(Widget frame, Layer l, Viewer v) {
    final b = _boundsOf(l);
    if (b == null) return frame;
    final g = l.fill['gradient'] as Map<String, dynamic>;
    final ends =
        _gradEnds ??
        [
          for (final n in [...g['start'] as List, ...g['end'] as List])
            (n as num).toDouble(),
        ];
    final (bw, bh) = (b[2] - b[0], b[3] - b[1]);
    Color color(String key) => Color.from(
      alpha: (g[key] as List)[3].toDouble(),
      red: (g[key] as List)[0].toDouble(),
      green: (g[key] as List)[1].toDouble(),
      blue: (g[key] as List)[2].toDouble(),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final k = box.maxWidth / v.width;
        Offset at(int i) =>
            Offset(b[0] + bw * ends[i], b[1] + bh * ends[i + 1]) * k;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            final p = e.localPosition;
            _gradStart = (at(0) - p).distance < (at(2) - p).distance;
            _gradFrom = p;
            _gradMoved = false;
          },
          onPointerMove: (e) {
            final d = e.localPosition - _gradFrom;
            if (!_gradMoved) {
              // Android's scaled touch slop, 8 dp, in screen pixels.
              if (math.max(d.dx.abs(), d.dy.abs()) * _zoom <= 8) return;
              _gradMoved = true;
              _gradFrom = e.localPosition;
              return;
            }
            _gradFrom = e.localPosition;
            final i = _gradStart ? 0 : 2;
            setState(
              () => _gradEnds = [...ends]
                ..[i] += d.dx / k / bw
                ..[i + 1] += d.dy / k / bh,
            );
          },
          onPointerUp: (_) {
            final e = _gradEnds;
            if (e == null) return;
            _edit({
              'op': 'set_gradient',
              'path': l.path,
              'start': e.sublist(0, 2),
              'end': e.sublist(2),
            }).whenComplete(() {
              if (mounted && identical(_gradEnds, e)) {
                setState(() => _gradEnds = null);
              }
            });
          },
          child: CustomPaint(
            foregroundPainter: _GradientEnds(
              at(0),
              at(2),
              color('start_color'),
              color('end_color'),
              MediaQuery.devicePixelRatioOf(context) * k,
            ),
            child: frame,
          ),
        );
      },
    );
  }

  Widget _preview(Viewer v) => ColoredBox(
    key: _previewKey,
    color: AmColors.a11,
    // Every finger on the preview passes here first, over the canvas or beside it.
    child: LayoutBuilder(
      builder: (context, box) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _pinchDown,
        onPointerMove: (e) => _pinchMove(e, box.biggest, v),
        onPointerUp: _pinchUp,
        onPointerCancel: _pinchUp,
        child: _previewStack(v),
      ),
    ),
  );

  Widget _previewStack(Viewer v) => Stack(
    children: [
      ..._previewLayers(v),
      // activity_edit: 5 dp under the nav bar, centered, above everything on the preview.
      if (_toast != null)
        Positioned(
          top: 5,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: AmToast(text: _toast!, serial: _toastSerial),
            ),
          ),
        ),
    ],
  );

  List<Widget> _previewLayers(Viewer v) => [
    LayoutBuilder(
      builder: (context, box) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final fit = math.min(box.maxWidth / v.width, box.maxHeight / v.height);
        final px = Size(v.width * fit * dpr, v.height * fit * dpr);
        if (px != _viewPx) {
          final first = _viewPx == null;
          _viewPx = px;
          // A new size needs a new frame; the first one is already on its way.
          if (!first) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!_disposed) _show(_ms);
            });
          }
        }
        return const SizedBox.expand();
      },
    ),
    ClipRect(
      child: Center(
        child: Transform.translate(
          offset: _pan,
          child: Transform.scale(
            scale: _zoom,
            child: AspectRatio(
              aspectRatio: v.width / v.height,
              child: !_presented
                  ? const Center(
                      child: CircularProgressIndicator(color: AmColors.y1),
                    )
                  : CustomPaint(
                      foregroundPainter: _tfOverlay(v),
                      child: CustomPaint(
                        foregroundPainter: null,
                        child: _spoidOn
                            ? _spoidLayer(_frameView())
                            : _gradientShown != null
                            ? _gradientLayer(_frameView(), _gradientShown!, v)
                            : _shadowDragged != null
                            ? _shadowDragLayer(_frameView(), _shadowDragged!)
                            : _drawingShown != null
                            ? _drawLayer(_frameView(), _drawingShown!, v)
                            : _pointsShown != null
                            ? _pointsLayer(_frameView(), _pointsShown!, v)
                            : _handlesShown != null
                            ? _touchLayer(
                                _handleLayer(_frameView(), _handlesShown!, v),
                                v,
                              )
                            : _touchLayer(_frameView(), v),
                      ),
                    ),
            ),
          ),
        ),
      ),
    ),
    // buttonCanvasZoomMode: with a layer picked, toggles pinch-to-zoom the canvas.
    if (_selected != null || _multi.isNotEmpty)
      Positioned(
        left: 10,
        top: 10,
        width: 40,
        height: 40,
        child: AmIconButton(
          icon: _canvasMode
              ? 'ic_viewmode_canvas_zoom_on'
              : 'ic_viewmode_canvas_zoom_off',
          tooltip: _canvasMode ? 'Stop zooming the canvas' : 'Zoom the canvas',
          onPressed: () => setState(() => _canvasMode = !_canvasMode),
        ),
      ),
    // canvasZoomTextOnPreview: the zoom while a canvas pinch runs, fading after it.
    if (_zoomTextVisible)
      Positioned(
        left: 5,
        top: 50,
        width: 50,
        child: IgnorePointer(
          child: AnimatedOpacity(
            opacity: _zoomTextShown ? 1 : 0,
            duration: Duration(milliseconds: _zoomTextShown ? 0 : 2000),
            onEnd: () {
              if (!_zoomTextShown) setState(() => _zoomTextVisible = false);
            },
            child: Text(
              '${(_zoom * 100).toInt()}%',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'Roboto',
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Color(0x998c8e93),
              ),
            ),
          ),
        ),
      ),
    // RBR/QR + grid.frag: over the whole preview, through the scene's middle.
    if (_grid)
      Positioned.fill(
        child: IgnorePointer(
          child: LayoutBuilder(
            builder: (context, box) {
              final fit = math.min(
                box.maxWidth / v.width,
                box.maxHeight / v.height,
              );
              return CustomPaint(
                painter: _AmGrid(
                  _gridSpacing * fit * _zoom,
                  MediaQuery.devicePixelRatioOf(context),
                ),
              );
            },
          ),
        ),
      ),
    if (_rail)
      Positioned(
        right: 0,
        top: 0,
        bottom: 0,
        child: _viewModePanel(v, MediaQuery.sizeOf(context).width / 7),
      ),
    if (_error != null || _skipped.isNotEmpty)
      Positioned(
        left: 8,
        right: 8,
        bottom: 4,
        child: GestureDetector(
          onTap: _skipped.isEmpty ? null : _showSkipped,
          child: Text(
            _error ?? '${_skipped.length} not drawn',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              color: _error != null
                  ? const Color(0xfff16586)
                  : AmColors.slateExtraLight,
            ),
          ),
        ),
      ),
  ];

  void _showSkipped() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AmColors.a9,
      builder: (context) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Not drawn in this frame',
            style: TextStyle(fontSize: 16, color: AmColors.w1),
          ),
          const SizedBox(height: 8),
          for (final s in _skipped)
            Text(s, style: const TextStyle(color: AmColors.w1)),
        ],
      ),
    );
  }

  Widget _toolPanel(
    Layer l,
    AmTool tool,
    Viewer v, {
    double height = 200,
    bool back = true,
  }) {
    var tabs = _toolTabs[tool]!;
    if (tool == AmTool.borderShadow && !l.edges.containsKey('stroke')) {
      tabs = tabs.sublist(1);
    }
    if (tool == AmTool.cameraOptions && l.camera['orthographic'] == true) {
      tabs = [
        const AmSettingTab(
          'ic_cameraoption_parallel_select',
          'Camera View',
          '',
        ),
        ...tabs.sublist(1),
      ];
    }
    if (tool == AmTool.moveTransform) {
      tabs = [
        // mP: tapping the active Move tab swaps in its alt tab, Pivot.
        if (_pivotTab)
          const AmSettingTab('ac_ic_move_pivot', 'Pivot', 'pivot')
        else
          tabs[0],
        // A camera has no Skew tab.
        ...tabs.sublist(1, l.kind == 'camera' ? 3 : 4),
      ];
    }
    final tab = _tab.clamp(0, tabs.length - 1);
    final props = _keyProps(l, tabs[tab]);
    final state = props.isEmpty ? null : l.props[props.first];
    final here = state == null ? -1 : _keyHere(l, state);
    return AmSettingsFrame(
      height: height,
      tabs: tabs,
      tab: tab,
      onTab: (i) => setState(() {
        if (tool == AmTool.moveTransform && i == 0 && tab == 0) {
          _pivotTab = !_pivotTab;
        } else {
          _pivotTab = false;
        }
        _tab = i;
        _border = null;
        _endPicker = null;
      }),
      onBack: !back
          ? null
          : () => setState(() {
              _tool = null;
              _endPicker = null;
            }),
      keyframeHere: here >= 0,
      onKeyframe: tool == AmTool.colorFill && l.fill['type'] != 'color'
          ? null
          : props.isEmpty &&
                (tool == AmTool.borderShadow ||
                    tool == AmTool.effects ||
                    tool == AmTool.cameraOptions)
          ? null
          : props.isEmpty
          ? () => _message(switch (tool) {
              AmTool.editShape => 'This shape has no settings',
              _ => '',
            })
          : () => _toggleKeyframes(l, props),
      easing:
          state != null &&
              _easeKey(l, state) >= 0 &&
              !(tool == AmTool.colorFill && l.fill['type'] != 'color')
          ? state.keys[_easeKey(l, state)].easing
          : null,
      onEasing: (e) => _edit({
        'op': 'batch',
        'ops': [
          for (final p in props)
            if (l.props[p] case final s? when _easeKey(l, s) >= 0)
              {
                'op': 'set_easing',
                'path': l.path,
                'prop': p,
                'index': _easeKey(l, s),
                'easing': e,
              },
        ],
      }),
      // Lk.pY: the tab's own reset, then Reset Transform. RS.pY: copy and paste effects.
      moreEnabled: tool != AmTool.effects || props.isEmpty,
      moreWidth: tool == AmTool.effects ? 315 : 250,
      more: tool == AmTool.moveTransform
          ? [
              switch (tabs[tab].prop) {
                'location' => ('Reset Location', 'location'),
                'pivot' => ('Reset Pivot Point', 'pivot'),
                'rotation' => ('Reset Rotation', 'rotation'),
                'scale' => ('Reset Scale', 'scale'),
                _ => ('Reset Skew', 'skew'),
              },
              ('Reset Transform', 'transform'),
            ].map((e) => (e.$1, () => _resetTransform(l, e.$2))).toList()
          : tool != AmTool.effects
          ? null
          : _effectsMore(l),
      child: switch ((tool, tabs[tab].prop)) {
        (AmTool.moveTransform, 'location') => _moveTab(l, v),
        (AmTool.moveTransform, 'pivot') => _pivotPad(l),
        (AmTool.moveTransform, 'rotation') => _rotateTab(l),
        (AmTool.moveTransform, 'scale') => _scaleTab(l),
        (AmTool.moveTransform, _) => _skewTab(l),
        (AmTool.colorFill, _) => _colorTab(l),
        // fragment_border_and_shadow's root is A9 over the frame's sub-panel color.
        (AmTool.borderShadow, _) => ColoredBox(
          color: AmColors.a9,
          child: switch (tabs[tab].tooltip) {
            'Stroke' => _strokeTab(l),
            'Borders' => _bordersTab(l),
            _ => _shadowTab(l),
          },
        ),
        (AmTool.blendingOpacity, _) => _blendingPanel(l),
        (AmTool.cameraOptions, _) => switch (tabs[tab].tooltip) {
          'Camera View' => _cameraViewTab(l),
          'Focus Blur' => _focusBlurTab(l),
          _ => _fogTab(l),
        },
        (AmTool.speed, _) => _speedTab(l),
        (AmTool.effects, _) => _effectsTab(l),
        (AmTool.editShape, _) => _shapeTab(l),
        // Edit Points has its own panel (_pointsPanel).
        (AmTool.editPoints || AmTool.editDrawing, _) => const SizedBox.shrink(),
        // Opens its own page instead (_editText).
        (AmTool.editText || AmTool.editGroup, _) => const SizedBox(),
        // Volume is a card over the layer panel instead (_volumeCard).
        (AmTool.volume, _) => const SizedBox.shrink(),
      },
    );
  }

  // ---- Move & Transform (wGw.Lk) ----

  /// A value box of fragment_move_transform: 63 × 25 dp on S9, text centred, its caption
  /// (6 dp, P6) under it. [side] rounds only the left (-1) or right (1) end, as X and Y join.
  Widget _tfBox(
    String text,
    String caption,
    Color color,
    VoidCallback onTap, {
    int side = 0,
    double size = 14,
  }) {
    final r = BorderRadius.horizontal(
      left: Radius.circular(side <= 0 ? 5 : 0),
      right: Radius.circular(side >= 0 ? 5 : 0),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: AmColors.s9,
          borderRadius: r,
          child: InkWell(
            borderRadius: r,
            onTap: onTap,
            child: SizedBox(
              width: 63,
              height: 25,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    text,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: _titleScaler.scale(size),
                      color: color,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Text(
          caption,
          style: const TextStyle(fontSize: 6, color: amP6, height: 1.3),
        ),
      ],
    );
  }

  /// The trackpad's touch began: the value it moves from.
  void _padStart(Layer l, String prop) {
    _padBase = _value(l, prop);
    _pivotShift = const [0, 0];
  }

  static const _farthest = 9999999.0;

  /// Lk.Ex: where a moved layer snaps on X and Y, as offsets from where the touch began: the
  /// scene's middle, its own other keyframes, and each other shown layer's location and edges.
  // shortcut: camera and parent transforms are left out of the targets and the drag.
  Future<List<AmSnap>> _moveSnaps(Layer l, Viewer v) async {
    final loc = _value(l, 'location');
    if (loc.length < 2) return const [];
    final parent = l.path.sublist(0, l.path.length - 1);
    final siblings = parent.isEmpty
        ? _layers
        : _find(parent)?.children ?? const <Layer>[];
    final ms = _msIn(l), at = _ms;
    // shortcut: inside a group the middle should be the group scene's; the outline has no
    // group sizes yet.
    final w = v.width.toDouble(), h = v.height.toDouble();
    AmSnap x(double to, double from, {bool screen = false}) =>
        AmSnap(false, to - from, AmGuide(false, to, screen: screen));
    AmSnap y(double to, double from, {bool screen = false}) =>
        AmSnap(true, to - from, AmGuide(true, to, screen: screen));
    final snaps = [
      x(w / 2, loc[0], screen: true),
      y(h / 2, loc[1], screen: true),
    ];
    final state = l.props['location']!;
    final here = _keyHere(l, state);
    for (final (i, k) in state.keys.indexed) {
      if (i != here && k.value.length >= 2) {
        snaps
          ..add(x(k.value[0], loc[0]))
          ..add(y(k.value[1], loc[1]));
      }
    }
    final others = [
      for (final o in siblings)
        if (!_samePath(o.path, l.path) &&
            !o.hidden &&
            o.kind != 'audio' &&
            ms >= o.startMs &&
            ms <= o.endMs)
          o,
    ];
    // Every layer's bounds in one call, the moved one first.
    final all = await _call(
      (v) => v.boundsAll([l.path, for (final o in others) o.path], at),
    ).then<List<List<double>?>>((b) => b, onError: (_) => const []);
    final mine = all.firstOrNull;
    for (final (i, o) in others.indexed) {
      final ol = o.props['location']?.value ?? const [];
      if (ol.length >= 2) {
        snaps
          ..add(x(ol[0], loc[0]))
          ..add(y(ol[1], loc[1]));
      }
      final ob = all.elementAtOrNull(i + 1);
      if (ob == null || mine == null) continue;
      snaps.addAll([
        x(ob[0], mine[0]),
        x(ob[2], mine[2]),
        x(ob[0], mine[2]),
        x(ob[2], mine[0]),
        y(ob[1], mine[1]),
        y(ob[3], mine[3]),
        y(ob[1], mine[3]),
        y(ob[3], mine[1]),
      ]);
    }
    return snaps;
  }

  /// Lk.PS: Z snaps to 0 and to the other shown layers' Z, on the trackpad's Y map.
  // AM writes Z as z - offset but builds the snaps as target - z, so a snap away from 0 lands on
  // the mirror of its target; kept as AM has it.
  List<AmSnap> _zSnaps(Layer l) {
    final z = _value(l, 'location').elementAtOrNull(2) ?? 0;
    final parent = l.path.sublist(0, l.path.length - 1);
    final siblings = parent.isEmpty
        ? _layers
        : _find(parent)?.children ?? const <Layer>[];
    final ms = _msIn(l);
    return [
      AmSnap(true, 0 - z, const AmGuide(true, 0, screen: true)),
      for (final o in siblings)
        if (!_samePath(o.path, l.path) &&
            !o.hidden &&
            o.kind != 'audio' &&
            ms >= o.startMs &&
            ms <= o.endMs)
          if (o.props['location']?.value.elementAtOrNull(2) case final oz?)
            AmSnap(true, oz - z, AmGuide(true, oz)),
    ];
  }

  Widget _moveTab(Layer l, Viewer v) {
    final value = _value(l, 'location');
    String f(int i) => i < value.length ? value[i].toStringAsFixed(2) : '';
    // A box of the active group opens the keypad there; one of the other group activates its own.
    void tap(int n) {
      final z = n == 2;
      if (z != _zGroup) return setState(() => _zGroup = z);
      if (n >= value.length) return;
      // C3956Lk:2232-2280: every axis in one keypad, the tapped one focused.
      _keypad(
        [
          for (var i = 0; i < value.length; i++)
            KeypadField(
              value[i],
              min: -9999999,
              max: 9999999,
              label: const ['X', 'Y', 'Z'][i],
              focused: i == n,
            ),
        ],
        (xyz) => _setValue(l, 'location', [
          for (final v in xyz) v.clamp(-_farthest, _farthest),
        ]),
      );
    }

    final xy = _zGroup ? AmColors.w1 : AmColors.y1;
    return AmControlPad(
      passThrough: _boxesKey,
      onStart: () => _padStart(l, 'location'),
      snaps: () async => _zGroup ? _zSnaps(l) : await _moveSnaps(l, v),
      onGuides: (g) => setState(() => _guides = g),
      onMove: (o) {
        final b = _padBase;
        if (b == null || b.length < 3) return;
        _dragTo(
          l,
          'location',
          _zGroup
              ? [b[0], b[1], (b[2] - o.dy).clamp(-_farthest, _farthest)]
              : [
                  (b[0] + o.dx).clamp(-_farthest, _farthest),
                  (b[1] + o.dy).clamp(-_farthest, _farthest),
                  b[2],
                ],
        );
      },
      onEnd: () => _dragEnd(l),
      child: Stack(
        children: [
          Positioned.fill(
            child: _zGroup
                ? AmPadGuide(
                    fontSize: _titleScaler.scale(14),
                    text: 'Swipe here to adjust Z position',
                    zArrows: true,
                  )
                : AmPadGuide(
                    fontSize: _titleScaler.scale(14),
                    text: 'Swipe here to move layer',
                  ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 6,
            child: Center(
              child: Row(
                key: _boxesKey,
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _tfBox(f(0), 'X', xy, () => tap(0), side: -1, size: 10),
                  _tfBox(f(1), 'Y', xy, () => tap(1), side: 1, size: 10),
                  const SizedBox(width: 7),
                  _tfBox(
                    f(2),
                    'Z',
                    _zGroup ? AmColors.y1 : AmColors.w1,
                    () => tap(2),
                    size: 10,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The Pivot alt tab (Lk.oCs): the pivot follows the finger, turned into the layer's frame,
  /// and the location moves on every keyframe so the layer stays where it is.
  Widget _pivotPad(Layer l) => AmControlPad(
    onStart: () => _padStart(l, 'pivot'),
    snaps: () async {
      final p = _value(l, 'pivot'), loc = _value(l, 'location');
      if (p.length < 2 || loc.length < 2) return const [];
      final b = await _call(
        (v) => v.bounds(l.path, _ms),
      ).then<List<double>?>((b) => b.box, onError: (_) => null);
      return [
        AmSnap(false, -p[0], AmGuide(false, loc[0])),
        AmSnap(true, -p[1], AmGuide(true, loc[1])),
        if (b != null) ...[
          AmSnap(false, b[0] - loc[0] - p[0], AmGuide(false, b[0])),
          AmSnap(false, b[2] - loc[0] - p[0], AmGuide(false, b[2])),
          AmSnap(true, b[1] - loc[1] - p[1], AmGuide(true, b[1])),
          AmSnap(true, b[3] - loc[1] - p[1], AmGuide(true, b[3])),
        ],
      ];
    },
    onGuides: (g) => setState(() => _guides = g),
    onMove: (o) {
      final b = _padBase;
      final rot = _value(l, 'rotation').firstOrNull ?? 0;
      final sc = _value(l, 'scale'), sk = _value(l, 'skew');
      if (b == null || b.length < 2 || sc.length < 2 || sk.length < 2) return;
      final a = -rot * math.pi / 180;
      final dp = Offset(
        o.dx * math.cos(a) - o.dy * math.sin(a),
        o.dx * math.sin(a) + o.dy * math.cos(a),
      );
      // M(old)(0) - M(new)(0) = A·dp - dp, A being rotate · scale · skew.
      final k = Offset(dp.dx + sk[0] * dp.dy, sk[1] * dp.dx + dp.dy);
      final s2 = Offset(k.dx * sc[0], k.dy * sc[1]);
      final r = rot * math.pi / 180;
      final ad = Offset(
        s2.dx * math.cos(r) - s2.dy * math.sin(r),
        s2.dx * math.sin(r) + s2.dy * math.cos(r),
      );
      final shift = [ad.dx - dp.dx, ad.dy - dp.dy];
      final pivot = [b[0] + dp.dx, b[1] + dp.dy];
      setState(() => _drag = ('pivot', pivot));
      _live(() {
        final by = [shift[0] - _pivotShift[0], shift[1] - _pivotShift[1]];
        _pivotShift = shift;
        return {
          'op': 'batch',
          'ops': [
            ?_valueOp(l, 'pivot', pivot),
            {
              'op': 'translate',
              'path': l.path,
              'by': [...by, 0.0],
            },
          ],
        };
      });
    },
    onEnd: () => _dragEnd(l),
    child: AmPadGuide(
      fontSize: _titleScaler.scale(14),
      text: 'Swipe here to move pivot point',
    ),
  );

  Widget _rotateTab(Layer l) {
    final r = _value(l, 'rotation').firstOrNull ?? 0;
    return AmRotateView(
      angle: r,
      onStart: () {},
      onAngle: (a) => _dragTo(l, 'rotation', [a]),
      onEnd: () => _dragEnd(l),
      // The keypad takes the angle counter-clockwise, as the dial shows it.
      onTap: () async {
        _askIn(
          '',
          -r,
          -3600000,
          3600000,
          (x) => _setValue(l, 'rotation', [-x]),
        );
      },
    );
  }

  Future<void> _resetTransform(Layer l, String part) =>
      _edit({'op': 'reset_transform', 'path': l.path, 'part': part});

  /// The Scale tab: the layer's width and height (its bounds), the link button, and one spinner
  /// for both sides while they are linked, else one for each.
  // shortcut: the spinners' snap ticks at other layers' sizes, the size-match guides, the 120 ms
  // swap animation and a camera's view angle are left out.
  Widget _scaleTab(Layer l) {
    final b = _boundsOf(l);
    final w = b == null ? 0.0 : b[2] - b[0], h = b == null ? 0.0 : b[3] - b[1];
    final lock = l.lockAspect;
    final scale = _value(l, 'scale');
    final unit = _sizeOf(l)?.unit;
    void resize(bool height, double old, double n) {
      final d = n - old;
      final grown = amScaleFromNothing(
        scale,
        unit,
        w,
        h,
        d,
        lock: lock,
        side: height ? 1 : 0,
      );
      if (grown != null) return _setValue(l, 'scale', grown);
      if (old == 0) return;
      if (!lock) {
        final i = height ? 1 : 0;
        final next = [...scale]
          ..[i] = scale[i] * math.max(1e-7, (d + old) / old);
        return _setValue(l, 'scale', next);
      }
      final larger = math.max(w, h);
      final ratio = old == larger ? 1.0 : larger / math.min(w, h);
      final f = (d * ratio + larger).roundToDouble() / larger;
      _setValue(l, 'scale', [scale[0] * f, scale[1] * f]);
    }

    void ask(bool height) {
      if (b == null || scale.length < 2) return;
      final old = height ? h : w;
      _askIn(
        height ? 'Height' : 'Width',
        old,
        0,
        999999,
        (n) => resize(height, old, n),
      );
    }

    // RmT/MB: a spin works from the scale, value and size of when the finger went down, kept
    // in _padBase as [sx, sy, value, w, h], then Viewer.bounds' unit if the layer has no size.
    Widget spinner(
      int value,
      Color needle,
      List<double> Function(int delta, List<double> s0) next, {
      int? side,
    }) => AmValueSpinner(
      value: value,
      min: 0,
      max: 999999,
      tickSpacing: 5,
      inset: 9,
      snapped: true,
      needle: needle,
      onStart: () => _padBase = [...scale, value.toDouble(), w, h, ...?unit],
      onChanged: (v) {
        final s0 = _padBase;
        if (s0 == null || s0.length < 5) return;
        final d = v - s0[2].round();
        final grown = amScaleFromNothing(
          s0.sublist(0, 2),
          s0.length < 9 ? null : s0.sublist(5),
          s0[3],
          s0[4],
          d.toDouble(),
          lock: lock,
          side: side,
        );
        _dragTo(l, 'scale', grown ?? next(d, s0));
      },
      onEnd: () => _dragEnd(l),
    );

    final larger = math.max(w, h);
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 15,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _tfBox(
                b == null ? '' : w.toStringAsFixed(1),
                'Width',
                AmColors.y1,
                () => ask(false),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Tooltip(
                  message: lock
                      ? 'Unlink width and height'
                      : 'Link width and height',
                  child: Material(
                    color: const Color(0x4cffffff),
                    borderRadius: BorderRadius.circular(3.75),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(3.75),
                      onTap: () => _edit({
                        'op': 'set_lock_aspect',
                        'path': l.path,
                        'lock': !lock,
                      }),
                      child: SizedBox.square(
                        dimension: 25,
                        child: Center(
                          child: AmIcon(
                            lock ? 'ic_size_link' : 'ic_size_unlink',
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _tfBox(
                b == null ? '' : h.toStringAsFixed(1),
                'Height',
                lock ? AmColors.y1 : AmColors.w1,
                () => ask(true),
              ),
            ],
          ),
        ),
        if (b != null && scale.length >= 2 && (larger > 0 || unit != null))
          if (lock)
            // Under the boxes' captions (8 dp) with 9 dp between, 9 dp off the bottom.
            Positioned.fill(
              top: 57,
              bottom: 9,
              child: spinner(math.max(w.toInt(), h.toInt()), AmColors.y1, (
                d,
                s0,
              ) {
                final big = math.max(s0[3], s0[4]);
                final f = (d + big).roundToDouble() / big;
                final ff = f.abs() < 1e-7 ? 1e-7 : f;
                return [s0[0] * ff, s0[1] * ff];
              }),
            )
          else
            Positioned.fill(
              top: 49,
              bottom: 9,
              child: Column(
                children: [
                  Expanded(
                    child: spinner(
                      w.toInt(),
                      AmColors.y1,
                      (d, s0) => [s0[0] * (d + s0[3]) / s0[3], s0[1]],
                      side: 0,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Expanded(
                    child: spinner(
                      h.toInt(),
                      AmColors.w1,
                      (d, s0) => [s0[0], s0[1] * (d + s0[4]) / s0[4]],
                      side: 1,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  /// The Skew tab: X and Y in degrees over a spinner each, a tick being 0.1°.
  Widget _skewTab(Layer l) {
    final sk = _value(l, 'skew');
    if (sk.length < 2) return const SizedBox();
    const step = 0.0017453292;
    String deg(double r) => '${(r * 360 / (2 * math.pi)).toStringAsFixed(1)}º';
    void ask(int i) => _keypad(
      [
        for (final j in [0, 1])
          KeypadField(
            sk[j] * 180 / math.pi,
            label: j == 0 ? 'X SKEW' : 'Y SKEW',
            focused: j == i,
          ),
      ],
      (deg) {
        double r(double d) {
          final x = d * math.pi / 180;
          return x.abs() < 0.01 ? 0 : x;
        }

        _setValue(l, 'skew', [r(deg[0]), r(deg[1])]);
      },
    );

    Widget spinner(int i, Color needle) => AmValueSpinner(
      value: (sk[i] / step).round(),
      tickSpacing: 5,
      inset: 9,
      snapped: true,
      needle: needle,
      zeroLine: true,
      onStart: () => _padBase = [...sk, (sk[i] / step).round().toDouble()],
      onChanged: (v) {
        final b = _padBase;
        if (b == null) return;
        var x = b[i] + (v - b[2]) * step;
        if (x.abs() < 0.001) x = 0;
        _dragTo(l, 'skew', [...b.take(2)]..[i] = x);
      },
      onEnd: () => _dragEnd(l),
    );
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 15,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _tfBox(deg(sk[0]), 'X SKEW', AmColors.y1, () => ask(0)),
              const SizedBox(width: 5),
              _tfBox(deg(sk[1]), 'Y SKEW', AmColors.w1, () => ask(1)),
            ],
          ),
        ),
        Positioned.fill(
          top: 49,
          bottom: 9,
          child: Column(
            children: [
              Expanded(child: spinner(0, AmColors.y1)),
              const SizedBox(height: 5),
              Expanded(child: spinner(1, AmColors.w1)),
            ],
          ),
        ),
      ],
    );
  }

  /// One number: swiping sideways changes it by [perDp] per dp, tapping asks for it. It is
  /// shown times [scale] with [unit], and kept between [min] and [max].
  // ---- Time Remapping (fragment_speed_keyframe.xml; re/notes/speed-spec.md) ----

  /// The speed and length when a Time Remapping drag began: xz rebuilds every step from it.
  (double, int)? _speedFrom;

  Widget _speedTab(Layer l) {
    final v = _value(l, 'speed');
    final speed = v.isEmpty ? 1.0 : v[0];
    final keyed = l.props['speed']?.keyed ?? false;
    final now = _msIn(l);
    // xz.TRi; the end buttons go to the frame's end, the start ones to its start.
    Widget retime(String icon, String tip, bool on, bool end, BorderRadius r) =>
        Expanded(
          child: Opacity(
            opacity: on ? 1 : 0.35,
            child: Material(
              color: AmColors.s9,
              borderRadius: r,
              clipBehavior: Clip.antiAlias,
              child: Tooltip(
                message: tip,
                child: InkWell(
                  highlightColor: const Color(0x19000000),
                  onTap: on
                      ? () => _edit({
                          'op': 'retime',
                          'path': l.path,
                          'end': end,
                          'ms': end ? _frameEnd(now) : _frameStart(now),
                        })
                      : null,
                  child: Center(child: AmIcon(icon, width: 23, height: 23)),
                ),
              ),
            ),
          ),
        );
    const gap = SizedBox(width: 1.5);
    final inside = now >= l.startMs + 1 && now < l.endMs;
    return ColoredBox(
      color: AmColors.a9,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 16, 15, 0),
            child: SizedBox(
              height: 37,
              child: Row(
                children: [
                  retime(
                    'ac_ic_retime_extend_start',
                    'Extend start',
                    now < l.startMs,
                    false,
                    const BorderRadius.horizontal(left: Radius.circular(4)),
                  ),
                  gap,
                  retime(
                    'ac_ic_retime_reduce_start',
                    'Reduce start',
                    inside,
                    false,
                    BorderRadius.zero,
                  ),
                  gap,
                  retime(
                    'ic_ac_ic_retime_reduce_end',
                    'Reduce end',
                    inside,
                    true,
                    BorderRadius.zero,
                  ),
                  gap,
                  retime(
                    'ic_ac_ic_retime_extend_end',
                    'Extend end',
                    now > l.endMs,
                    true,
                    const BorderRadius.horizontal(right: Radius.circular(4)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 32),
          // speedControlText: %.2fx, 12 dp, not tappable (no keypad here).
          Text(
            '${speed.toStringAsFixed(2)}x',
            style: const TextStyle(color: AmColors.w1, fontSize: 12),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 40,
            child: Row(
              children: [
                const SizedBox(width: 4),
                const SizedBox(
                  width: 40,
                  child: Center(
                    child: AmIcon('ac_ic_speed_slow', color: Color(0xff9d9fa5)),
                  ),
                ),
                Expanded(
                  child: AmSlider(
                    value: speed.clamp(0.001, 4.0),
                    min: 0.001,
                    max: 4,
                    step: 0.05,
                    origin: 1,
                    thumb: 25,
                    snaps: const [0.25, 0.5, 0.75, 1, 2, 3],
                    ticks: const [0, 0.5, 1, 2, 3, 4],
                    onStart: () => _speedFrom = (speed, l.endMs - l.startMs),
                    onChanged: (x) {
                      // shortcut: a keyed speed only sets the keyframe here (no length change);
                      // CatsLoveCut plays the first speed keyframe only.
                      if (keyed) return _dragTo(l, 'speed', [x]);
                      final from = _speedFrom;
                      if (from == null) return;
                      setState(() => _drag = ('speed', [x]));
                      _live(
                        () => {
                          'op': 'set_speed',
                          'path': l.path,
                          'speed': x,
                          'from': [from.$1, from.$2],
                        },
                      );
                    },
                    onEnd: () async {
                      if (keyed) return _dragEnd(l);
                      _speedFrom = null;
                      await _closeLive();
                      if (mounted) setState(() => _drag = null);
                    },
                  ),
                ),
                const SizedBox(
                  width: 40,
                  child: Center(
                    child: AmIcon('ac_ic_speed_fast', color: Color(0xff9d9fa5)),
                  ),
                ),
                const SizedBox(width: 4),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---- Camera Options (fragment_camera_options.xml; re/notes/camera-spec.md 6) ----

  static const _focusRows = {
    'focus_distance',
    'depth_of_field',
    'blur_strength',
  };
  static const _fogRows = {'fog_color', 'fog_near', 'fog_far'};

  /// CameraElementKt.calcCameraZoom and calcCameraFov, by the scene's longer side.
  double _cameraZoom(double fov) =>
      _sceneLong / math.tan(fov / 2 * math.pi / 180) / 2;
  double _cameraFov(double zoom) =>
      2 * math.atan(_sceneLong / zoom / 2) * 180 / math.pi;
  double get _sceneLong =>
      math.max(_viewer?.width ?? 1, _viewer?.height ?? 1).toDouble();

  /// The title and the not keyable on/off switch of the Focus Blur and Fog tabs.
  Widget _cameraHeader(Layer l, String title, String flag) => SizedBox(
    height: 37.5,
    child: Row(
      children: [
        const SizedBox(width: 13),
        Text(title, style: const TextStyle(fontSize: 15, color: AmColors.w1)),
        const Spacer(),
        AmSwitch(
          label: title,
          value: l.camera[flag] == true,
          onChanged: (on) =>
              _edit({'op': 'set_camera', 'path': l.path, flag: on}),
        ),
        const SizedBox(width: 13),
      ],
    ),
  );

  Widget _focusBlurTab(Layer l) {
    final z = _value(l, 'location').elementAtOrNull(2) ?? 0;
    final focus = _value(l, 'camera.focus_distance').firstOrNull ?? 0;
    return ColoredBox(
      color: AmColors.a9,
      child: Column(
        children: [
          _cameraHeader(l, 'Focus Blur', 'focus_blur'),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                _spinnerRow(
                  l,
                  name: 'focus_distance',
                  caption: 'Focus Distance',
                  prop: 'camera.focus_distance',
                  rows: _focusRows,
                  step: 1,
                  min: -9999,
                  max: 9999,
                  text: (v) => '${v.round()}',
                  // lq.SeG: the focus plane's own z.
                  aux: '${(focus + z).round()}',
                ),
                _spinnerRow(
                  l,
                  name: 'depth_of_field',
                  caption: 'Depth of Field',
                  prop: 'camera.depth_of_field',
                  rows: _focusRows,
                  step: 1,
                  max: 9999,
                  text: (v) => '${v.round()}',
                ),
                _spinnerRow(
                  l,
                  name: 'blur_strength',
                  caption: 'Blur Strength',
                  prop: 'camera.blur_strength',
                  rows: _focusRows,
                  step: 0.005,
                  max: 2,
                  keypadScale: 1,
                  text: (v) => v.toStringAsFixed(3),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _fogTab(Layer l) => ColoredBox(
    color: AmColors.a9,
    child: Column(
      children: [
        _cameraHeader(l, 'Fog', 'fog'),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              _colorRow(l, 'camera.fog_color', _fogRows, name: 'fog_color'),
              for (final (name, caption) in [
                ('fog_near', 'Near Distance'),
                ('fog_far', 'Far Distance'),
              ])
                _spinnerRow(
                  l,
                  name: name,
                  caption: caption,
                  prop: 'camera.$name',
                  rows: _fogRows,
                  step: 1,
                  min: -9999,
                  max: 9999,
                  text: (v) => '${v.round()}',
                ),
            ],
          ),
        ),
      ],
    ),
  );

  /// The Camera View tab (cameraViewHolder): the perspective button, the frustum lines with the
  /// field of view's dial, and the zoom dial under them. Zoom changes only the field of view.
  // shortcut: the angle dial is a straight vertical ruler, not AM's curved one (spinnerCurve).
  Widget _cameraViewTab(Layer l) {
    final ortho = l.camera['orthographic'] == true;
    final fov = _value(l, 'camera.fov').firstOrNull ?? 60;
    final zoom = _cameraZoom(fov);
    final (zMin, zMax) = (
      _cameraZoom(179.9).truncate(),
      _cameraZoom(0.1).truncate(),
    );
    Widget box(String text, String label, VoidCallback onTap) => Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          width: 56,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AmColors.a11,
            borderRadius: BorderRadius.circular(4),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              text,
              style: const TextStyle(fontSize: 15, color: AmColors.w1),
            ),
          ),
        ),
      ),
    );
    return ColoredBox(
      color: AmColors.a9,
      child: LayoutBuilder(
        builder: (context, c) {
          final h = c.maxHeight;
          // Bottom up: the zoom dial (36 dp, 10.5 dp over the edge), its box 5 dp above it,
          // and the line view ending 25 dp above the dial.
          final spinTop = h - 10.5 - 36;
          final lineTop = 10.0, lineBottom = spinTop - 25;
          final mid = (lineTop + lineBottom) / 2;
          return Stack(
            children: [
              const Positioned(
                left: 13,
                top: 0,
                height: 37.5,
                child: Center(
                  child: Text(
                    'Camera View',
                    style: TextStyle(fontSize: 15, color: amP6),
                  ),
                ),
              ),
              Positioned(
                left: 46,
                right: 10,
                top: lineTop,
                bottom: h - lineBottom,
                child: IgnorePointer(
                  child: CustomPaint(painter: _CameraLines(ortho)),
                ),
              ),
              Positioned(
                left: 10,
                top: mid - 15,
                width: 33,
                height: 30,
                child: Material(
                  color: AmColors.s9,
                  borderRadius: BorderRadius.circular(5),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () => _edit({
                      'op': 'set_camera',
                      'path': l.path,
                      'orthographic': !ortho,
                    }),
                    child: Tooltip(
                      message: ortho ? 'Orthographic' : 'Perspective',
                      child: Center(
                        child: AmIcon(
                          ortho
                              ? 'ic_camera_parallel'
                              : 'ic_camera_perspective',
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (!ortho) ...[
                // cameraAngleSpinner: fov x 10, 0.1..179.9 degrees, bright every 5 degrees.
                Positioned(
                  right: 10,
                  width: 36,
                  top: lineTop,
                  bottom: h - lineBottom,
                  child: RotatedBox(
                    quarterTurns: 1,
                    child: AmValueSpinner(
                      value: (fov * 10).round(),
                      min: 1,
                      max: 1799,
                      bright: {for (var i = 50; i < 1800; i += 50) i},
                      onChanged: (i) => _dragTo(l, 'camera.fov', [i / 10]),
                      onEnd: () => _dragEnd(l),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: mid - 18,
                  child: Center(
                    child: box(
                      '${fov.toStringAsFixed(1)}º',
                      'View angle',
                      () => _askIn(
                        '',
                        fov,
                        0.1,
                        179.9,
                        (x) => _setValue(l, 'camera.fov', [x]),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: spinTop - 5 - 36,
                  child: Center(
                    child: box(
                      '${zoom.truncate()}',
                      'Zoom',
                      () => _askIn(
                        '',
                        zoom,
                        zMin.toDouble(),
                        zMax.toDouble(),
                        (x) => _setValue(l, 'camera.fov', [_cameraFov(x)]),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: spinTop,
                  height: 36,
                  child: AmValueSpinner(
                    value: zoom.truncate().clamp(zMin, zMax),
                    min: zMin,
                    max: zMax,
                    onChanged: (i) =>
                        _dragTo(l, 'camera.fov', [_cameraFov(i.toDouble())]),
                    onEnd: () => _dragEnd(l),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  // ---- Blending & Opacity (fragment_blending_opacity.xml; re/notes/blending-opacity-spec.md) ----

  /// The opacity row (ac_ic_opacity, the SeekBar, the value box) over the mode list.
  Widget _blendingPanel(Layer l) {
    final v = _value(l, 'opacity');
    final opacity = v.isEmpty ? 1.0 : v[0];
    return ColoredBox(
      color: AmColors.a9,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5, left: 8, right: 7),
            child: SizedBox(
              height: 40,
              child: Row(
                children: [
                  // amSliderIconTint; the vector's own fillAlpha makes it 50%.
                  const AmIcon(
                    'ac_ic_opacity',
                    color: Color(0xffebf6ff),
                    width: 17,
                    height: 17,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AmSeekBar(
                      progress: (opacity * 512).round(),
                      onChanged: (p) => _dragTo(l, 'opacity', [p / 512]),
                      onEnd: () => _dragEnd(l),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    label: 'Opacity',
                    child: GestureDetector(
                      onTap: () => _askIn(
                        '',
                        opacity * 100,
                        0,
                        100,
                        (n) => _setValue(l, 'opacity', [n / 100]),
                      ),
                      child: Container(
                        width: 56,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0x33000000),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          amOpacityText(opacity),
                          style: TextStyle(
                            color: AmColors.w1,
                            fontSize: _titleScaler.scale(14),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: AmBlendModeList(
              mode: l.blending,
              textScaler: _titleScaler,
              // dp3.QB: one update per pick, not keyable.
              onPick: (m) =>
                  _edit({'op': 'set_blending', 'path': l.path, 'mode': m}),
            ),
          ),
        ],
      ),
    );
  }

  // ---- Border & Shadow (fragment_border_and_shadow.xml; re/notes/border-shadow-spec.md) ----

  /// The tab Border & Shadow shows, by its tooltip, or null when the tool is not open.
  String? _edgeTabOf(Layer l) {
    if (_tool != AmTool.borderShadow) return null;
    var tabs = _toolTabs[AmTool.borderShadow]!;
    if (!l.edges.containsKey('stroke')) tabs = tabs.sublist(1);
    return tabs[_tab.clamp(0, tabs.length - 1)].tooltip;
  }

  /// The row whose value the keyframe and graph buttons take (AM's paramName): the one last
  /// tapped, or the first keyable one ([rows] is in list order).
  String _edgeKey(Set<String> rows) =>
      rows.contains(_edgeParam) ? _edgeParam! : rows.first;

  void _selectEdgeRow(String name) => setState(() {
    // swm.B7 only runs for another row; it points the selection at that row's first handle.
    if (name != _edgeParam) _hSel = null;
    _edgeParam = name;
  });

  /// color_switch_holder: 37.5 dp; the stroke's color view (Stroke only), the title, the switch.
  Widget _edgeHeader(Layer l, String title, String edge) {
    final on = (l.edges[edge] as Map<String, dynamic>?)?['enabled'] == true;
    return SizedBox(
      height: 37.5,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 4, end: 13),
        child: Row(
          children: [
            if (edge == 'stroke') ...[
              const SizedBox(width: 9),
              Builder(
                builder: (anchor) => AmColorView(
                  color: _color(_value(l, 'stroke.color')),
                  label: 'Stroke color',
                  onTap: () => _edgeColor(anchor, l, 'stroke.color'),
                ),
              ),
            ],
            const SizedBox(width: 9),
            // feature_title is 15 sp, so it follows the system font size.
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: _titleScaler.scale(15),
                  color: AmColors.w1,
                ),
              ),
            ),
            AmSwitch(
              value: on,
              label: title,
              onChanged: (v) => _setEdge(l, edge, {'enabled': v}),
            ),
          ],
        ),
      ),
    );
  }

  /// AM's color popup on [anchor] for [prop]; each pick is one edit, as each is one update.
  void _edgeColor(BuildContext anchor, Layer l, String prop) =>
      showAmColorPopup(anchor, _value(l, prop), (c) => _setValue(l, prop, c));

  /// AM's keypad for one number between [min] and [max] ([min] == [max]: no range); [apply]
  /// runs live on each valid value.
  Future<void> _askIn(
    String label,
    double value,
    double min,
    double max,
    void Function(double) apply,
  ) => _keypad([
    KeypadField(value, min: min, max: max, label: label, focused: true),
  ], (v) => apply(v[0]));

  /// AM's keypad over the editor (dA4.TQ). [apply] gets every value live; the whole session is
  /// one undo step, as AM's batch from the first value to dismiss.
  Future<void> _keypad(
    List<KeypadField> fields,
    FutureOr<void> Function(List<double>) apply,
  ) async {
    final box = _previewKey.currentContext?.findRenderObject() as RenderBox?;
    final rect = box == null || !box.hasSize
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    var chain = Future<void>.value();
    var opened = false;
    await showAmKeypad(
      context,
      fields: fields,
      preview: rect,
      onChange: (v) => chain = chain.then((_) async {
        if (!opened) {
          opened = true;
          await _call((x) => x.batch(true));
        }
        await apply(v);
      }),
    );
    await chain;
    if (opened && !_disposed) await _call((x) => x.batch(false));
  }

  Widget _strokeTab(Layer l) {
    final stroke = l.edges['stroke'] as Map<String, dynamic>;
    final size = _value(l, 'stroke.size').firstOrNull ?? 0;
    final picker = _endPicker;
    Widget card(String field, List<(String, String, String)> options) =>
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: Row(
              children: [
                for (final (id, icon, picked) in options)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(end: 1),
                      child: Semantics(
                        button: true,
                        selected: stroke[field] == id,
                        label: '${field == 'cap' ? 'Cap' : 'Join'} $id',
                        child: GestureDetector(
                          onTap: () => _setEdge(l, 'stroke', {field: id}),
                          child: ColoredBox(
                            color: stroke[field] == id ? AmColors.s9 : amS10,
                            child: Center(
                              child: AmIcon(
                                stroke[field] == id ? picked : icon,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
    Widget end(bool start) {
      final style =
          (start ? stroke['start'] : stroke['end']) as String? ?? 'none';
      final active = picker == start;
      final hidden = picker != null && !active;
      return Expanded(
        child: Visibility.maintain(
          visible: !hidden,
          child: Semantics(
            button: true,
            label: start ? 'Start' : 'End',
            child: GestureDetector(
              onTap: () => _toggleEndPicker(start),
              child: Container(
                decoration: BoxDecoration(
                  color: active ? AmColors.s9 : amS10,
                  borderRadius: active
                      ? const BorderRadius.vertical(bottom: Radius.circular(4))
                      : BorderRadius.circular(4),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      top: 3,
                      left: start ? null : 5,
                      right: start ? 5 : null,
                      child: Transform.rotate(
                        angle:
                            (start
                                ? (active ? -270 : -90)
                                : (active ? 0 : 180)) *
                            math.pi /
                            180,
                        child: AmIcon(
                          'ac_cue_expand',
                          color: active ? AmColors.y1 : AmColors.w1,
                        ),
                      ),
                    ),
                    Center(
                      child: style == 'none'
                          ? Text(
                              start ? 'Start' : 'End',
                              style: TextStyle(
                                fontSize: _titleScaler.scale(14),
                                color: active ? AmColors.y1 : AmColors.w1,
                              ),
                            )
                          : Transform.flip(
                              flipX: !start,
                              child: AmIcon(
                                _endLong[style] ?? 'ic_stroke_none',
                                color: active ? AmColors.y1 : AmColors.w1,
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

    return LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          Column(
            children: [
              _edgeHeader(l, 'Stroke', 'stroke'),
              const SizedBox(height: 5),
              SizedBox(
                height: 57,
                child: Stack(
                  children: [
                    Positioned.fill(
                      right: 45,
                      top: 0,
                      bottom: 0.5,
                      child: AmValueSpinner(
                        value: (size * 2).truncate(),
                        min: 0,
                        max: 600,
                        onChanged: (i) =>
                            setState(() => _drag = ('stroke.size', [i / 2])),
                        onEnd: () => _dragEnd(l),
                      ),
                    ),
                    PositionedDirectional(
                      end: 8,
                      top: 6,
                      child: AmValueBox(
                        width: 55,
                        label: 'Stroke width',
                        text: size.toStringAsFixed(1),
                        onTap: () => _askIn(
                          '',
                          size,
                          0,
                          300,
                          (v) => _setValue(l, 'stroke.size', [v]),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8.5),
              SizedBox(
                height: 30,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      card('cap', const [
                        // AM's own names: `cap_but`, but `cap_butt_select`.
                        ('butt', 'cap_but', 'cap_butt_select'),
                        ('round', 'cap_round', 'cap_round_select'),
                        ('square', 'cap_square', 'cap_square_select'),
                      ]),
                      const SizedBox(width: 8),
                      card('join', const [
                        ('bevel', 'join_bevel', 'join_bevel_select'),
                        ('round', 'join_round', 'join_round_select'),
                        ('miter', 'join_miter', 'join_miter_select'),
                      ]),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 30,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [end(true), const SizedBox(width: 8), end(false)],
                  ),
                ),
              ),
            ],
          ),
          // endStyleSettingHolder: from the spinner's top down to the Start/End row.
          if (picker != null)
            Positioned(
              left: 8,
              right: 8,
              top: 42.5,
              height: 103.5,
              child: _endStylePopup(l, stroke, picker),
            ),
        ],
      ),
    );
  }

  /// The button icons of the end shapes, in AM's picker order (endStyleMapLong); the picker
  /// shows [_endShort] in the same order.
  static const _endLong = {
    'none': 'ic_stroke_none',
    'arrow': 'ic_startend_long_arrow',
    't-line': 'ic_startend_long_tline',
    'square': 'ic_startend_long_square',
    'square-filled': 'ic_startend_long_fillsquare',
    'diamond': 'ic_startend_long_diamond',
    'diamond-filled': 'ic_startend_long_filldia',
    'circle-hollow': 'ic_startend_long_circle',
    'circle-filled': 'ic_startend_long_fillcircle',
    'arrow-hollow': 'ic_startend_long_holarrow',
    'arrow-filled': 'ic_startend_long_fillarrow',
    'teardrop-hollow': 'ic_startend_long_holteardrop',
    'teardrop-filled': 'ic_startend_long_fillteardrop',
  };
  static const _endShort = {
    'none': 'ic_stroke_none',
    'arrow': 'ic_startend_arrow',
    't-line': 'ic_startend_tline',
    'square': 'ic_startend_square',
    'square-filled': 'ic_startend_fillsquare',
    'diamond': 'ic_startend_diamond',
    'diamond-filled': 'ic_startend_filldiamond',
    'circle-hollow': 'ic_startend_hollowcircle',
    'circle-filled': 'ic_startend_fillcircle',
    'arrow-hollow': 'ic_startend_hollowarrow',
    'arrow-filled': 'ic_startend_fillarrow',
    'teardrop-hollow': 'ic_startend_hollowteardrop',
    'teardrop-filled': 'ic_startend_fillteardrop',
  };

  /// Start or End opens the picker; either closes it once it has finished opening.
  void _toggleEndPicker(bool start) {
    if (_endPicker == null) {
      setState(() {
        _endPicker = start;
        _endOpen = true;
        _endShown = false;
      });
    } else if (_endShown) {
      setState(() => _endOpen = false);
    }
  }

  /// The end-style picker: the end size spinner over the 13 shapes, revealed in 200 ms from
  /// the bottom corner of the button that opened it.
  Widget _endStylePopup(Layer l, Map<String, dynamic> stroke, bool start) {
    final endSize = _endSize ?? (stroke['end_size'] as num? ?? 1.5).toDouble();
    final picked =
        (start ? stroke['start'] : stroke['end']) as String? ?? 'none';
    return TweenAnimationBuilder<double>(
      key: ValueKey(start),
      tween: Tween(begin: 0, end: _endOpen ? 1 : 0),
      duration: const Duration(milliseconds: 200),
      onEnd: () {
        if (!mounted) return;
        if (_endOpen) {
          _endShown = true;
        } else {
          setState(() => _endPicker = null);
        }
      },
      builder: (context, t, child) => ClipRect(
        clipper: _RevealClip(t, fromLeft: start),
        child: child,
      ),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: AmColors.s9,
          borderRadius: BorderRadius.vertical(top: Radius.circular(2.5)),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            final half = (box.maxHeight - 6) / 2;
            final valueBottom = 3 + half / 2 + 22.5;
            return Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 45,
                  top: 3,
                  height: half,
                  child: AmValueSpinner(
                    value: (endSize * 100).round(),
                    min: 0,
                    max: 999,
                    onChanged: (i) => setState(() => _endSize = i / 100),
                    onEnd: () {
                      final v = _endSize;
                      if (v != null) {
                        _setEdge(l, 'stroke', {'end_size': v}).whenComplete(() {
                          if (mounted) setState(() => _endSize = null);
                        });
                      }
                    },
                  ),
                ),
                PositionedDirectional(
                  end: 4,
                  top: 3 + half / 2 - 22.5,
                  child: AmValueBox(
                    label: 'End size',
                    text: '${(endSize * 100).round()}%',
                    onTap: () => _askIn(
                      '',
                      endSize * 100,
                      0,
                      999,
                      (v) => _setEdge(l, 'stroke', {'end_size': v / 100}),
                    ),
                  ),
                ),
                // The divider sits between the size box (+19 dp) and the shapes, centred.
                Positioned(
                  left: 0,
                  right: 0,
                  top: (valueBottom + 19 + half + 6) / 2,
                  height: 1,
                  child: const ColoredBox(color: Color(0xff2c3e50)),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: half,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final MapEntry(key: id, value: icon)
                          in _endShort.entries)
                        Semantics(
                          button: true,
                          selected: id == picked,
                          label: id,
                          child: GestureDetector(
                            onTap: () {
                              _setEdge(l, 'stroke', {
                                start ? 'start' : 'end': id,
                              });
                              if (id == picked) {
                                setState(() => _endOpen = false);
                              }
                            },
                            child: Container(
                              width: 30,
                              margin: const EdgeInsets.symmetric(horizontal: 5),
                              alignment: Alignment.center,
                              child: Transform.flip(
                                flipX: !start,
                                child: AmIcon(
                                  icon,
                                  color: id == picked
                                      ? AmColors.y1
                                      : AmColors.w1,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// effect_setting_color: the label, "R G B" in P6 and the color view.
  Widget _colorRow(
    Layer l,
    String prop,
    Set<String> rows, {
    Color label = amS10,
    String name = 'color',
    String caption = 'Color',
  }) => SizedBox(
    height: 38,
    child: Row(
      children: [
        AmSettingLabel(
          text: caption,
          height: 32,
          normal: label,
          selected: _edgeKey(rows) == name,
          keyed: l.props[prop]?.keyed ?? false,
          onTap: () => _selectEdgeRow(name),
        ),
        const Spacer(),
        Text(
          _value(l, prop).take(3).map((c) => (c * 255).truncate()).join(' '),
          style: const TextStyle(fontSize: 10, color: amP6),
        ),
        const SizedBox(width: 8),
        Builder(
          builder: (anchor) => AmColorView(
            color: _color(_value(l, prop)),
            label: caption,
            onTap: () {
              _selectEdgeRow(name);
              _edgeColor(anchor, l, prop);
            },
          ),
        ),
        const SizedBox(width: 13),
      ],
    ),
  );

  /// effect_setting_spinner for a value of [prop] counted in [step]s, shown by [text].
  Widget _spinnerRow(
    Layer l, {
    required String name,
    required String caption,
    required String prop,
    required Set<String> rows,
    required double step,
    required double max,
    required String Function(double) text,
    Color label = amS10,
    double min = 0,
    Set<int> bright = const {},
    Color needle = AmColors.y1,
    String? aux,
    double? keypadScale,
    bool snapped = false,
  }) {
    final v = _value(l, prop).firstOrNull ?? 0;
    return SizedBox(
      height: 57,
      child: Stack(
        children: [
          Row(
            children: [
              AmSettingLabel(
                text: caption,
                normal: label,
                selected: _edgeKey(rows) == name,
                keyed: l.props[prop]?.keyed ?? false,
                onTap: () => _selectEdgeRow(name),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(
                    right: 45,
                    top: 0.5,
                    bottom: 0.5,
                  ),
                  child: AmValueSpinner(
                    value: (v / step).round(),
                    min: (min / step).round(),
                    max: (max / step).round(),
                    bright: bright,
                    needle: needle,
                    snapped: snapped,
                    onStart: () => _selectEdgeRow(name),
                    onChanged: (i) =>
                        _dragTo(l, prop, [(i * step).clamp(min, max)]),
                    onEnd: () => _dragEnd(l),
                  ),
                ),
              ),
            ],
          ),
          PositionedDirectional(
            end: 2,
            top: 6,
            child: AmValueBox(
              label: caption,
              text: text(v),
              onTap: () async {
                _selectEdgeRow(name);
                final scale = keypadScale ?? (step < 1 ? 100.0 : 1.0);
                _askIn(
                  caption,
                  v * scale,
                  min * scale,
                  max * scale,
                  (x) => _setValue(l, prop, [x / scale]),
                );
              },
            ),
          ),
          // propertyValueAux: packed between the box's top and the value, S1, 8 to 10 dp.
          if (aux != null)
            PositionedDirectional(
              end: 0,
              top: 6,
              width: 55,
              height: 13,
              child: IgnorePointer(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      aux,
                      maxLines: 1,
                      style: const TextStyle(fontSize: 10, color: AmColors.s1),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// effect_setting_pos: the spinner edits the X or Y box that is lit; tapping a lit box asks
  /// for its number.
  Widget _posRow(
    Layer l,
    String prop,
    Set<String> rows, {
    String name = 'offset',
    String caption = 'Position',
    Color label = amS10,
    double min = -9999,
    double max = 9999,
  }) {
    final o = _value(l, prop);
    if (o.length < 2) return const SizedBox.shrink();
    final y = _posAxis[prop] == true;
    final i = y ? 1 : 0;
    Widget axis(bool isY) {
      final lit = y == isY;
      return Expanded(
        child: Semantics(
          button: true,
          selected: lit,
          label: '$caption ${isY ? 'Y' : 'X'}',
          child: GestureDetector(
            onTap: () async {
              if (!lit) return setState(() => _posAxis[prop] = isY);
              _selectEdgeRow(name);
              final n = isY ? 1 : 0;
              _keypad(
                [
                  for (final i in [0, 1])
                    KeypadField(
                      o[i],
                      min: min,
                      max: max,
                      label: const ['X', 'Y'][i],
                      focused: i == n,
                    ),
                ],
                (xy) => _setValue(
                  l,
                  prop,
                  [...o]
                    ..[0] = xy[0]
                    ..[1] = xy[1],
                ),
              );
            },
            child: Container(
              width: 55,
              margin: EdgeInsets.only(top: isY ? 1 : 7, bottom: isY ? 7 : 1),
              padding: const EdgeInsetsDirectional.only(start: 2, end: 5.5),
              alignment: AlignmentDirectional.centerEnd,
              decoration: BoxDecoration(
                color: lit ? AmColors.a11 : amS10,
                borderRadius: BorderRadius.circular(4),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${o[isY ? 1 : 0].round()}',
                  style: TextStyle(
                    fontSize: 14,
                    color: isY ? AmColors.w1 : amC1,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 57,
      child: Row(
        children: [
          AmSettingLabel(
            text: caption,
            normal: label,
            selected: _edgeKey(rows) == name,
            keyed: l.props[prop]?.keyed ?? false,
            onTap: () => _selectEdgeRow(name),
          ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: AmValueSpinner(
                    value: o[i].round(),
                    zeroLine: true,
                    // pointSpinner's needle is C1 until a box is tapped, then Y1 for X, white for Y.
                    needle: switch (_posAxis[prop]) {
                      null => amC1,
                      false => AmColors.y1,
                      true => AmColors.w1,
                    },
                    onStart: () => _selectEdgeRow(name),
                    onChanged: (n) =>
                        _dragTo(l, prop, [...o]..[i] = n.toDouble()),
                    onEnd: () => _dragEnd(l),
                  ),
                ),
                // The X: and Y: captions lie over the spinner's end, 5 dp left of the boxes.
                for (final isY in [false, true])
                  PositionedDirectional(
                    end: 5,
                    top: isY ? 31 : 7,
                    child: IgnorePointer(
                      child: Text(
                        isY ? 'Y:' : 'X:',
                        style: const TextStyle(fontSize: 10, color: amP3),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: 55,
            child: Column(children: [axis(false), axis(true)]),
          ),
          const SizedBox(width: 2),
        ],
      ),
    );
  }

  static const _shadowRows = {'color', 'size', 'opacity', 'offset'};

  Widget _shadowTab(Layer l) => Column(
    children: [
      _edgeHeader(l, 'Shadow', 'shadow'),
      Expanded(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            _colorRow(l, 'shadow.color', _shadowRows),
            _spinnerRow(
              l,
              name: 'size',
              caption: 'Size',
              prop: 'shadow.size',
              rows: _shadowRows,
              step: 1,
              max: 300,
              text: (v) => '${v.round()}',
              // Measured on AM: the shadow spinners show their needle snapped.
              snapped: true,
            ),
            _spinnerRow(
              l,
              name: 'opacity',
              caption: 'Alpha',
              prop: 'shadow.opacity',
              rows: _shadowRows,
              step: 0.01,
              max: 1,
              snapped: true,
              text: (v) => '${(v * 100).round()}%',
            ),
            _posRow(l, 'shadow.offset', _shadowRows),
          ],
        ),
      ),
    ],
  );

  /// On the Shadow tab a drag on the preview moves the shadow by screen pixels, not scaled by
  /// zoom, as AM's does.
  Widget _shadowDragLayer(Widget frame, Layer l) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerMove: (e) {
      final o = _value(l, 'shadow.offset');
      if (o.length < 2) return;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final d = e.localDelta * _zoom * dpr;
      setState(
        () => _drag = (
          'shadow.offset',
          [(o[0] + d.dx).clamp(-9999, 9999), (o[1] + d.dy).clamp(-9999, 9999)],
        ),
      );
    },
    onPointerUp: (_) => _dragEnd(l),
    onPointerCancel: (_) => _dragEnd(l),
    child: frame,
  );

  /// The selected layer while its Shadow tab is open and nothing plays.
  Layer? get _shadowDragged {
    final sel = _selected;
    final l = sel == null || _playing ? null : _find(sel);
    return l != null && _edgeTabOf(l) == 'Shadow' ? l : null;
  }

  static const _borderRows = {'color', 'size'};
  static const _p11a30 = Color(0x4d3d4260);

  Widget _bordersTab(Layer l) {
    final borders = (l.edges['borders'] as List?) ?? const [];
    final open = _border;
    if (open != null && open < borders.length) {
      return _borderSettings(l, borders, open);
    }
    String side(int i) => switch ((borders[i] as Map)['direction']) {
      'outside' => 'Outside',
      'centered' => 'Center',
      _ => 'Inside',
    };
    final full = borders.length >= 8;
    // shortcut: AM grows a border's settings out of its row in 200 ms; these switch at once.
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      padding: EdgeInsets.zero,
      itemCount: borders.length,
      onReorderItem: (from, to) {
        if (to != from) {
          _edit({'op': 'move_border', 'path': l.path, 'index': from, 'to': to});
        }
      },
      itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
        key: ValueKey('border-$i-${borders.length}'),
        index: i,
        child: Dismissible(
          key: ValueKey('swipe-$i-${borders.length}'),
          direction: DismissDirection.endToStart,
          onDismissed: (_) =>
              _edit({'op': 'remove_border', 'path': l.path, 'index': i}),
          child: Semantics(
            button: true,
            label: 'Border ${i + 1}',
            child: GestureDetector(
              onTap: () => setState(() {
                _border = i;
                _edgeParam = null;
              }),
              child: Container(
                height: 37,
                margin: const EdgeInsets.fromLTRB(6.5, 6.5, 6.5, 0),
                padding: const EdgeInsets.only(left: 3, right: 4),
                decoration: BoxDecoration(
                  color: AmColors.s9,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    const AmIcon('ac_ic_expandable', color: AmColors.w1),
                    const SizedBox(width: 10),
                    Text(
                      '${(_value(l, 'border.$i.size').firstOrNull ?? 0).truncate()}px',
                      style: const TextStyle(fontSize: 17, color: AmColors.w1),
                    ),
                    const SizedBox(width: 10),
                    _Dot(_color(_value(l, 'border.$i.color'))),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          side(i),
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: 17,
                            color: AmColors.w1,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    const AmIcon('ac_grip'),
                    const SizedBox(width: 10),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      footer: Semantics(
        button: true,
        enabled: !full,
        label: 'Add Border',
        child: GestureDetector(
          onTap: full
              ? null
              : () {
                  setState(() {
                    _border = borders.length;
                    _edgeParam = null;
                  });
                  _edit({'op': 'add_border', 'path': l.path});
                },
          child: Container(
            height: 37,
            margin: const EdgeInsets.all(6.5),
            decoration: BoxDecoration(
              color: amS10,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AmIcon(
                  'ic_ac_add_mini',
                  color: full ? const Color(0xffa6a6a6) : AmColors.w1,
                ),
                const SizedBox(width: 6.5),
                Text(
                  'Add Border',
                  style: TextStyle(
                    fontSize: _titleScaler.scale(14),
                    color: full ? const Color(0xffa6a6a6) : AmColors.w1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// borderSettingsHolder: the header closes it or deletes the border; the rows below.
  Widget _borderSettings(Layer l, List<dynamic> borders, int open) {
    const directions = ['inside', 'centered', 'outside'];
    final direction = directions.indexOf(
      (borders[open] as Map)['direction'] as String? ?? 'inside',
    );
    return Padding(
      padding: const EdgeInsets.all(6.5),
      child: Column(
        children: [
          GestureDetector(
            onTap: () => setState(() => _border = null),
            child: Container(
              height: 37,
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
                    child: AmIcon('ac_ic_expanded', color: AmColors.w1),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Border',
                      style: TextStyle(
                        fontSize: _titleScaler.scale(14),
                        color: AmColors.w1,
                      ),
                    ),
                  ),
                  AmIconButton(
                    icon: 'ac_ic_delete',
                    tooltip: 'Delete border',
                    color: const Color(0xffeaebed),
                    width: 36,
                    onPressed: () {
                      setState(() => _border = null);
                      _edit({
                        'op': 'remove_border',
                        'path': l.path,
                        'index': open,
                      });
                    },
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Container(
              decoration: const BoxDecoration(
                color: AmColors.s9,
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(5)),
              ),
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  SizedBox(
                    height: 38,
                    child: Center(
                      child: AmSelector(
                        options: const ['Inside', 'Center', 'Outside'],
                        selected: direction,
                        onSelect: (i) {
                          if (i != direction) {
                            _setEdge(l, 'border.$open', {
                              'direction': directions[i],
                            });
                          }
                        },
                      ),
                    ),
                  ),
                  _colorRow(
                    l,
                    'border.$open.color',
                    _borderRows,
                    label: _p11a30,
                  ),
                  _spinnerRow(
                    l,
                    name: 'size',
                    caption: 'Size',
                    prop: 'border.$open.size',
                    rows: _borderRows,
                    step: 1,
                    max: 300,
                    text: (v) => '${v.round()}',
                    label: _p11a30,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---- Effects (fragment_effects.xml) ----

  /// Reads the catalog and Edit Shape's preferences once. Live shapes already hold every
  /// parameter: the renderer fills them in on load and add, as AM does.
  Future<void> _openParams(Layer l, AmTool tool) async {
    if (!await _readCatalog()) return;
    if (tool != AmTool.editShape) return;
    await Future.wait([_lockAspect.ready, _sizeFromCenter.ready]);
    if (mounted) setState(() {});
  }

  /// Reads the effect and shape catalog once; false when it cannot be read.
  Future<bool> _readCatalog() async {
    if (_fx != null) return true;
    try {
      final all = await _call((v) => v.catalog());
      if (!mounted) return false;
      setState(() {
        _fx = {for (final e in all.effects) e['id']: e};
        _shapeDefs = {for (final e in all.shapes) e['id']: e};
      });
      return true;
    } on RenderFailure catch (e) {
      _message('Not read: $e');
      return false;
    }
  }

  List<Map<String, dynamic>> _shapeParams(Layer l) =>
      ((_shapeDefs?[l.shape]?['params'] as List?) ?? const [])
          .cast<Map<String, dynamic>>();

  /// The ids of [l]'s keyable rows (point, spinner, slider), top to bottom.
  Set<String> _shapeRows(Layer l) => {
    for (final p in _shapeParams(l))
      if (const {'point', 'spinner', 'slider'}.contains(p['tag']))
        p['id'] as String,
  };

  /// fragment_live_shape: one row per parameter of the shape (swm.Db), on A9.
  Widget _shapeTab(Layer l) {
    if (_shapeDefs == null) {
      return const ColoredBox(
        color: AmColors.a9,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    // AM fails on a shape id it does not know; this says so instead.
    if (!_shapeDefs!.containsKey(l.shape)) {
      return ColoredBox(
        color: AmColors.a9,
        child: Center(
          child: Text(
            'Unknown shape ${l.shape}',
            style: const TextStyle(color: AmColors.s1),
          ),
        ),
      );
    }
    final rows = _shapeRows(l);
    return ColoredBox(
      color: AmColors.a9,
      child: ListView(
        padding: EdgeInsets.zero,
        children: [for (final p in _shapeParams(l)) ?_shapeRow(l, p, rows)],
      ),
    );
  }

  /// effect_setting_spinner, _slider, _pos or _switch for one shape parameter.
  Widget? _shapeRow(Layer l, Map<String, dynamic> p, Set<String> rows) {
    final id = p['id'] as String, label = p['label'] as String;
    final prop = 'shape.$id';
    final a = (p['attrs'] as Map).cast<String, String>();
    double attr(String k, double d) => double.tryParse(a[k] ?? '') ?? d;
    if (!l.props.containsKey(prop)) return null;
    switch (p['tag']) {
      case 'spinner':
        final step = attr('step', 1);
        final ticks = (a['ticks'] ?? '').split(',').map(double.tryParse);
        final angle = a['type'] == 'angle';
        final v = _value(l, prop).firstOrNull ?? 0;
        return _spinnerRow(
          l,
          name: id,
          caption: label,
          prop: prop,
          rows: rows,
          step: step,
          min: attr('min', 0),
          max: attr('max', 1),
          label: _p11a30,
          needle: amC1,
          bright: {
            for (final t in ticks)
              if (t != null) (t / step).round(),
          },
          aux: angle ? amTurnsText(v) : null,
          keypadScale: 1,
          text: (v) => amParamText(v, step, angle: angle),
        );
      case 'point':
        final lo = (a['min'] ?? '').split(',').map(double.tryParse).firstOrNull;
        final hi = (a['max'] ?? '').split(',').map(double.tryParse).firstOrNull;
        return _posRow(
          l,
          prop,
          rows,
          name: id,
          caption: label,
          label: _p11a30,
          min: lo ?? -9999,
          max: hi ?? 9999,
        );
      case 'slider':
        return _shapeSlider(l, p, rows);
      case 'switch':
        return _switchRow(
          label,
          (_value(l, prop).firstOrNull ?? 0) != 0,
          (v) => _edit({
            'op': 'set_shape',
            'path': l.path,
            'params': [
              _param(p, [v ? 1 : 0]),
            ],
          }),
        );
    }
    return null;
  }

  /// effect_setting_switch: a plain update, no batch, never the selected row.
  static Widget _switchRow(
    String label,
    bool on,
    ValueChanged<bool> onChanged,
  ) => SizedBox(
    height: 38,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 14, color: AmColors.w1),
            ),
          ),
          // shortcut: AM's row uses the framework Switch under Theme.AppCompat.Light,
          // not resolved yet; this is the app's AmSwitch.
          AmSwitch(value: on, label: label, onChanged: onChanged),
        ],
      ),
    ),
  );

  /// effect_setting_slider: label, AlightSlider (values x1000 in AM), and the value box.
  /// Effects pass their [prefix], their value [format] and the keypad's [scale] (RS.J).
  Widget _shapeSlider(
    Layer l,
    Map<String, dynamic> p,
    Set<String> rows, {
    String prefix = 'shape.',
    String Function(double)? format,
    double scale = 1,
  }) {
    final id = p['id'] as String, label = p['label'] as String;
    final prop = '$prefix$id';
    final a = (p['attrs'] as Map).cast<String, String>();
    final integer = a['type'] == 'integer';
    double attr(String k, double d) => double.tryParse(a[k] ?? '') ?? d;
    final min = attr('min', 0), max = attr('max', integer ? 10 : 1);
    final step = attr('step', integer ? 1 : (max - min) / 100);
    final v = _value(l, prop).firstOrNull ?? 0;
    final text =
        format?.call(v) ?? (integer ? '${v.round()}' : amParamText(v, step));
    return SizedBox(
      height: 51,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AmSettingLabel(
            text: label,
            normal: _p11a30,
            height: double.infinity,
            selected: _edgeKey(rows) == id,
            keyed: l.props[prop]?.keyed ?? false,
            onTap: () => _selectEdgeRow(id),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: AmSlider(
                value: v.clamp(min, max),
                min: min,
                max: max,
                step: step,
                origin: attr('origin', 0),
                ticks: [
                  for (final t in (a['ticks'] ?? '').split(','))
                    ?double.tryParse(t),
                ],
                onStart: () => _selectEdgeRow(id),
                onChanged: (x) => _dragTo(l, prop, [x]),
                onEnd: () => _dragEnd(l),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
            child: AmValueBox(
              label: label,
              text: text,
              onTap: () async {
                _selectEdgeRow(id);
                _askIn(
                  label,
                  v * scale,
                  min * scale,
                  max * scale,
                  (x) => _setValue(l, prop, [x / scale]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// fragment_liveshape_actionbar's two toggles: global preferences, live only when the shape
  /// has a lock-ratio handle (Ag0.nUi).
  List<Widget> _shapeBarButtons(Layer l) {
    final live = _shapeDefs?[l.shape]?['lock_ratio'] == true;
    Widget toggle({
      required String icon,
      required String tooltip,
      required AmPref pref,
      required String on,
      required String off,
      required double end,
    }) => Padding(
      padding: EdgeInsets.only(right: end),
      child: Semantics(
        button: true,
        toggled: pref.value,
        enabled: live,
        label: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: live
              ? () {
                  setState(() => pref.set(!pref.value));
                  _message(pref.value ? on : off);
                }
              : null,
          // centerInside: shrunk to fit, never grown.
          child: SizedBox(
            width: 40,
            height: 42,
            child: FittedBox(fit: BoxFit.scaleDown, child: AmIcon(icon)),
          ),
        ),
      ),
    );
    final lock = _lockAspect.value, center = _sizeFromCenter.value;
    return [
      toggle(
        icon: live
            ? (lock ? 'ic_screen_lock' : 'ic_screen_unlock')
            : (lock ? 'ic_screen_lock_disable' : 'ic_screen_unlock_disable'),
        tooltip: 'Lock aspect ratio',
        pref: _lockAspect,
        on: 'Aspect Ratio Locked',
        off: 'Resize Freely',
        end: 7,
      ),
      toggle(
        icon: live
            ? (center ? 'ic_shape_twoway' : 'ic_shape_oneway')
            : (center ? 'ic_shape_twoway_disable' : 'ic_shape_oneway_disable'),
        tooltip: 'Size from center',
        pref: _sizeFromCenter,
        on: 'Size from center',
        off: 'Size from edge',
        end: 2,
      ),
    ];
  }

  /// The parameters the effect at [i] has by its definition; none if it is unknown.
  List<Map<String, dynamic>> _fxParams(Layer l, int i) =>
      ((_fx?[l.effects[i].id]?['params'] as List?) ?? const [])
          .cast<Map<String, dynamic>>();

  /// The header name: the localized name, or "?" and the id when the effect is unknown.
  String _fxTitle(Layer l, int i) =>
      _fx?[l.effects[i].id]?['name'] as String? ?? '?${l.effects[i].id}';

  /// The row name (kW.onBindViewHolder): the header name with its flag's suffix.
  String _fxName(Layer l, int i) => switch (_fx?[l.effects[i].id]?['flag']) {
    'deprecated' => '${_fxTitle(l, i)} (Compatibility)',
    final String f => '${_fxTitle(l, i)} ($f)',
    _ => _fxTitle(l, i),
  };

  /// The open effect's selected param: the row picked, else the first whose data type takes
  /// keyframes (RS:4029-4063); null when none does.
  String? _fxSel(Layer l, int i) {
    const keyable = {'float', 'color', 'vec2', 'vec3', 'quat'};
    final params = _fxParams(l, i).where((p) => keyable.contains(p['kind']));
    return params.where((p) => p['id'] == _edgeParam).firstOrNull?['id'] ??
        params.firstOrNull?['id'];
  }

  /// The effect at [i] as it is now, copied into a small project for the paste ops.
  Future<String> _copyLayer(Layer l) => _call((v) => v.copy(l.path));

  /// RS.pY, the rail's More: copy every effect, paste the clipboard after the others.
  // shortcut: CatsLoveCut has no membership, so AM's member branch applies (one "Copy Effects"
  // copying all); the paywalled variants for non-members are left out.
  List<(String, VoidCallback?)> _effectsMore(Layer l) {
    final clip = _fxClip;
    return [
      (
        'Copy Effects',
        l.effects.isEmpty
            ? null
            : () async {
                final xml = await _copyLayer(l);
                _fxClip = (
                  xml: xml,
                  from: [for (var i = 0; i < l.effects.length; i++) i],
                  ids: [for (final e in l.effects) e.id],
                );
              },
      ),
      (
        clip?.from.length == 1 ? 'Paste Effect' : 'Paste Effects',
        clip == null || clip.from.isEmpty
            ? null
            : () => _edit({
                'op': 'paste_effects',
                'path': l.path,
                'xml': clip.xml,
                'from': clip.from,
              }),
      ),
    ];
  }

  /// RS.oBB, the open effect's ⋮ menu.
  // shortcut: Effect Details is left out until the effect browser's detail card exists.
  void _effectMenu(BuildContext anchor, Layer l, int i) {
    final clip = _fxClip;
    final same = clip == null ? -1 : clip.ids.indexOf(l.effects[i].id);
    showAmPopupMenu(anchor, width: 315, [
      (
        'Reset to Defaults',
        () => _edit({
          'op': 'reset_effect',
          'path': l.path,
          'index': i,
          'params': [
            for (final p in _fxParams(l, i))
              if ((p['kind'] as String).isNotEmpty)
                _param(p, (p['default'] as List).cast<num>()),
          ],
        }),
      ),
      (
        'Duplicate',
        () async {
          final xml = await _copyLayer(l);
          await _edit({
            'op': 'paste_effects',
            'path': l.path,
            'xml': xml,
            'from': [i],
          });
          _fxPanel.currentState?.close();
        },
      ),
      (
        'Copy Effect',
        () async {
          final xml = await _copyLayer(l);
          _fxClip = (xml: xml, from: [i], ids: [l.effects[i].id]);
        },
      ),
      if (clip != null && same >= 0)
        (
          'Paste Effect Settings',
          () => _edit({
            'op': 'paste_effect_settings',
            'path': l.path,
            'index': i,
            'xml': clip.xml,
            'from': clip.from[same],
          }),
        ),
    ]);
  }

  static Map<String, Object> _param(Map<String, dynamic> p, List<num> v) => {
    'name': p['id'] as String,
    'kind': p['kind'] as String,
    'value': v,
  };

  Future<void> _addEffect(Layer l) async {
    final all = _fx;
    if (all == null) return;
    final catalog = all.values.toList();
    // RS.R: the effect types a layer takes, and its affinity (VisualEffectKt.getAffinityTypes).
    // shortcut: effects with autoTransform do not add transform-animation; add it when the
    // catalog carries that flag.
    final stroke = l.edges['stroke'] as Map<String, dynamic>?;
    final e = await showEffectBrowser(
      context,
      catalog,
      recommend: amRecommend(
        catalog,
        types: switch (l.kind) {
          'shape' || 'group' => ['shader'],
          'drawing' => ['drawing', 'shader'],
          'text' => ['text', 'shader'],
          _ => [],
        },
        onLayer: {for (final fx in l.effects) fx.id},
        affinity: {
          if (l.kind == 'text') 'text',
          if (l.kind == 'shape' &&
              l.fill['type'] == 'media' &&
              l.fill['media'] != null)
            'media',
          if (l.kind == 'drawing') 'freehand',
          if (stroke?['enabled'] == true) 'stroke',
          if (l.props.values.any((p) => p.keyed)) 'animation',
          if ([
            'location',
            'scale',
            'rotation',
          ].any((k) => l.props[k]?.keyed == true))
            'transform-animation',
        },
      ),
    );
    if (e == null || !mounted) return;
    // kW.BD: only a layer's first effect opens by itself.
    final first = l.effects.isEmpty;
    await _edit({
      'op': 'add_effect',
      'path': l.path,
      'id': e['id'],
      'params': [
        for (final p in (e['params'] as List).cast<Map<String, dynamic>>())
          if ((p['kind'] as String).isNotEmpty)
            _param(p, (p['default'] as List).cast<num>()),
      ],
    });
    if (first && mounted) {
      setState(() {
        _effect = 0;
        _edgeParam = null;
      });
    }
  }

  /// A selector or switch, which only `set_effect` changes.
  void _setChoice(Layer l, int i, Map<String, dynamic> p, num v) => _edit({
    'op': 'set_effect',
    'path': l.path,
    'index': i,
    'params': [
      _param(p, [v]),
    ],
  });

  Widget _effectsTab(Layer l) {
    if (_fx == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final n = l.effects.length;
    final open = _effect != null && _effect! < n ? _effect : null;
    return AmEffectsPanel(
      key: _fxPanel,
      names: [for (var i = 0; i < n; i++) _fxName(l, i)],
      hidden: [for (final e in l.effects) e.hidden],
      open: open,
      openName: open == null ? '' : _fxTitle(l, open),
      body: open == null ? const SizedBox() : _fxBody(l, open),
      // kW: an unknown effect's row does nothing.
      onOpen: (i) {
        if (_fx?[l.effects[i].id] == null) return;
        setState(() {
          _effect = i;
          _edgeParam = null;
        });
      },
      onClose: () => setState(() {
        _effect = null;
        _edgeParam = null;
      }),
      onAdd: () => _addEffect(l),
      onToggle: (i) => _edit({
        'op': 'set_effect',
        'path': l.path,
        'index': i,
        'hidden': !l.effects[i].hidden,
        'params': const [],
      }),
      onSwipe: (i) =>
          _edit({'op': 'remove_effect', 'path': l.path, 'index': i}),
      onMove: (from, to) => _edit({
        'op': 'move_effect',
        'path': l.path,
        'index': from,
        'to': to.clamp(0, n - 1),
      }),
      onMenu: (anchor) => _effectMenu(anchor, l, open!),
      onTrash: () {
        final i = open!;
        setState(() {
          _effect = null;
          _edgeParam = null;
        });
        _edit({'op': 'remove_effect', 'path': l.path, 'index': i});
      },
    );
  }

  /// The open effect's rows (RS$Tuh.EPL and onBindViewHolder). A section hides the rows after
  /// it until it is opened, and takes the switch labelled as itself into its header. Rows under
  /// a section sit on S10, the others on S9. A row that is off by default and that no switch or
  /// choice turns on is greyed to 20% and takes no touch (UPK.isEnabledByEffectSetting).
  Widget _fxBody(Layer l, int i) {
    final params = _fxParams(l, i);
    final prefix = 'effect.$i.';
    const keyable = {'float', 'color', 'vec2', 'vec3', 'quat'};
    final rows = {
      for (final p in params)
        if (keyable.contains(p['kind'])) p['id'] as String,
    };
    Map<String, String> attrs(Map<String, dynamic> p) =>
        (p['attrs'] as Map).cast<String, String>();
    List<double> now(Map<String, dynamic> p) => _value(l, '$prefix${p['id']}');
    Set<String> targets(Object? s) => {
      for (final t in '${s ?? ''}'.split(','))
        if (t.trim().isNotEmpty) t.trim(),
    };
    final memo = <String, bool>{};
    bool enabled(Map<String, dynamic> p) {
      final id = p['id'] as String?;
      if (id == null || attrs(p)['enabled'] != 'false') return true;
      if (memo[id] case final v?) return v;
      memo[id] = false;
      return memo[id] = params.any((o) {
        if (identical(o, p) || o['id'] == null) return false;
        final v = now(o).firstOrNull?.round();
        final on = switch (o['tag']) {
          'switch' =>
            v != 0 &&
                v != null &&
                targets(attrs(o)['enableTargets']).contains(id),
          'selector' => targets(
            (o['choices'] as List)
                .cast<Map<String, dynamic>>()
                .where((c) => int.tryParse('${c['value']}') == v)
                .firstOrNull?['enableTargets'],
          ).contains(id),
          _ => false,
        };
        return on && enabled(o);
      });
    }

    // RS.Su: a new adapter opens the first editFirst section, only while every value is the
    // default; the same effect reopened keeps its sections.
    final key = '${l.path}/$i/${l.effects[i].id}';
    if (_fxSectionsOf != key) {
      _fxSectionsOf = key;
      _fxSections.clear();
      final first = params.indexWhere(
        (p) => p['tag'] == 'section' && attrs(p)['hintType'] == 'editFirst',
      );
      final fresh = params.every((p) {
        final d = (p['default'] as List).cast<num>(), v = now(p);
        return v.length != d.length ||
            [
              for (var k = 0; k < d.length; k++) (v[k] - d[k]).abs() < 1e-6,
            ].every((same) => same);
      });
      if (first >= 0 && fresh) _fxSections.add(first);
    }

    final out = <Widget>[];
    var hidden = false, under = false;
    for (var k = 0; k < params.length; k++) {
      final p = params[k];
      if (p['tag'] == 'section') {
        final text = p['text'] as String? ?? '';
        final next = k + 1 < params.length ? params[k + 1] : null;
        final sw =
            next != null &&
                next['tag'] == 'switch' &&
                next['label'] == text &&
                now(next).isNotEmpty
            ? next
            : null;
        final open = _fxSections.contains(k);
        out.add(
          _fxRowBox(
            under: false,
            enabled: enabled(p),
            child: _fxSection(l, i, k, text, open, sw),
          ),
        );
        if (sw != null) k++;
        hidden = !open;
        under = true;
        continue;
      }
      if (hidden) continue;
      if (p['tag'] == 'hue-disc') {
        // RS.EPL: up to four hue discs in a row share one row.
        final group = [p];
        while (group.length < 4 &&
            k + 1 < params.length &&
            params[k + 1]['tag'] == 'hue-disc') {
          group.add(params[++k]);
        }
        final row = _hueDiscRow(l, i, group, rows);
        if (row != null) {
          out.add(
            _fxRowBox(under: under, enabled: group.every(enabled), child: row),
          );
        }
        continue;
      }
      final row = _fxRow(l, i, p, rows);
      if (row != null) {
        out.add(_fxRowBox(under: under, enabled: enabled(p), child: row));
      }
    }
    return ListView(padding: EdgeInsets.zero, children: out);
  }

  static Widget _fxRowBox({
    required bool under,
    required bool enabled,
    required Widget child,
  }) => ColoredBox(
    color: under ? amS10 : AmColors.s9,
    child: enabled
        ? child
        : IgnorePointer(child: Opacity(opacity: 0.2, child: child)),
  );

  /// effect_setting_static_section: a 40 dp S10 bar under a 3 dp gap, the arrow turning 90°
  /// over 300 ms when it opens, the words, and the section's own switch.
  Widget _fxSection(
    Layer l,
    int i,
    int k,
    String text,
    bool open,
    Map<String, dynamic>? sw,
  ) => Semantics(
    button: true,
    expanded: open,
    label: text,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () =>
          setState(() => open ? _fxSections.remove(k) : _fxSections.add(k)),
      child: Container(
        height: 43,
        alignment: Alignment.bottomCenter,
        child: Container(
          height: 40,
          color: amS10,
          child: Row(
            children: [
              const SizedBox(width: 15),
              AnimatedRotation(
                turns: open ? 0.25 : 0,
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeInOut,
                child: const AmIcon(
                  'ac_ic_expandable',
                  color: AmColors.w1,
                  width: 20,
                  height: 20,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  // fontFamily roboto_regular, Android's own Roboto.
                  style: const TextStyle(
                    fontSize: 14,
                    color: AmColors.w1,
                    fontFamily: 'Roboto',
                  ),
                ),
              ),
              if (sw != null) ...[
                AmSwitch(
                  value:
                      (_value(l, 'effect.$i.${sw['id']}').firstOrNull ?? 0) !=
                      0,
                  label: text,
                  onChanged: (v) => _setChoice(l, i, sw, v ? 1 : 0),
                ),
                const SizedBox(width: 20),
              ] else
                const SizedBox(width: 10),
            ],
          ),
        ),
      ),
    ),
  );

  /// One parameter row after AM's effect_setting_*.xml; null for a value the layer lacks.
  Widget? _fxRow(Layer l, int i, Map<String, dynamic> p, Set<String> rows) {
    final prefix = 'effect.$i.';
    final label = p['label'] as String;
    final a = (p['attrs'] as Map).cast<String, String>();
    double attr(String k, double d) => double.tryParse(a[k] ?? '') ?? d;
    if (p['tag'] == 'tip') return _fxTip(p['text'] as String? ?? '');
    final id = p['id'] as String?;
    final prop = '$prefix$id';
    if (id == null || !l.props.containsKey(prop)) return null;
    final v = _value(l, prop);
    final type = a['type'];
    switch (p['tag']) {
      case 'spinner':
        final integer = type == 'integer';
        final min = attr('min', 0), max = attr('max', integer ? 10 : 1);
        final step = attr('step', amAutoStep(min, max, integer: integer));
        final mul = attr('multiplier', 1);
        final now = v.firstOrNull ?? 0;
        final turns = type == 'angle' || type == 'angle-range'
            ? amTurnsText(now * mul)
            : null;
        return _spinnerRow(
          l,
          name: id,
          caption: label,
          prop: prop,
          rows: rows,
          step: step,
          min: min,
          max: max,
          label: _p11a30,
          needle: amC1,
          bright: {
            for (final t in (a['ticks'] ?? '').split(','))
              if (double.tryParse(t) case final t?) (t / step).round(),
          },
          aux: turns == null || type == 'angle' ? turns : '±$turns',
          keypadScale: amViewScale(type) * mul,
          text: (x) => amSpinnerText(x, step, type, mul),
        );
      case 'slider':
        return _shapeSlider(
          l,
          p,
          rows,
          prefix: prefix,
          format: (x) => amSliderText(x, type),
          scale: amViewScale(type),
        );
      case 'point':
        double? first(String k) =>
            double.tryParse((a[k] ?? '').split(',').first);
        return _posRow(
          l,
          prop,
          rows,
          name: id,
          caption: label,
          label: _p11a30,
          min: first('min') ?? -9999,
          max: first('max') ?? 9999,
        );
      case 'switch':
        return _switchRow(
          label,
          (v.firstOrNull ?? 0) != 0,
          (on) => _setChoice(l, i, p, on ? 1 : 0),
        );
      case 'color':
        return _colorRow(
          l,
          prop,
          rows,
          name: id,
          caption: label,
          label: _p11a30,
        );
      case 'selector':
        return _fxSelector(l, i, p, v.firstOrNull?.round());
      case 'xyz' || 'orient':
        double? at(String k, int n) {
          final parts = (a[k] ?? '').split(',');
          return n < parts.length ? double.tryParse(parts[n]) : null;
        }
        return _xyzRow(
          l,
          prop,
          rows,
          name: id,
          caption: label,
          quat: p['tag'] == 'orient',
          min: [for (var n = 0; n < 3; n++) at('min', n) ?? -9999],
          max: [for (var n = 0; n < 3; n++) at('max', n) ?? 9999],
        );
    }
    return null;
  }

  /// The selected layer's panel: AM's element panel, or the open tool's. [height] is 200 dp
  /// under the timeline on a phone and the whole inspector on a desk.
  Widget _layerPanel(
    Layer selected,
    AmTool? tool,
    Viewer v, {
    double height = 200,
  }) => tool == null || tool == AmTool.volume
      ? Stack(
          children: [
            _elementPanel(selected, height),
            if (tool == AmTool.volume)
              Positioned(
                left: 22,
                top: 15,
                right: 22,
                height: 168,
                child: _volumeCard(selected),
              ),
          ],
        )
      : tool == AmTool.editPoints
      ? _pointsPanel(selected, height: height)
      : tool == AmTool.editDrawing
      ? _drawingPanel(height: height)
      : _toolPanel(selected, tool, v, height: height);

  Widget _volumeCard(Layer l) {
    final v = _value(l, 'gain');
    final gain = v.isEmpty ? 1.0 : v[0];
    final state = l.props['gain'];
    final ease = state == null ? -1 : _easeKey(l, state);
    return AmVolumeCard(
      gain: gain,
      onChanged: (p) => _dragTo(l, 'gain', [p / 100]),
      onEnd: () => _dragEnd(l),
      // ji.FRI: one field, 0..150, decimals allowed.
      onValueTap: () => _askIn(
        '',
        gain * 100,
        0,
        150,
        (n) => _setValue(l, 'gain', [n / 100]),
      ),
      keyframeHere: state != null && _keyHere(l, state) >= 0,
      onKeyframe: () => _toggleKeyframes(l, ['gain']),
      easing: ease >= 0 ? state!.keys[ease].easing : null,
      onEasing: (e) => _edit({
        'op': 'set_easing',
        'path': l.path,
        'prop': 'gain',
        'index': ease,
        'easing': e,
      }),
      onClosed: () => setState(() => _tool = null),
    );
  }

  Widget _elementPanel(Layer selected, double height) => AmElementPanel(
    height: height,
    layer: selected,
    inRange:
        _msIn(selected) > selected.startMs && _msIn(selected) < selected.endMs,
    place: _msIn(selected) < selected.startMs
        ? -1
        : _msIn(selected) > selected.endMs
        ? 1
        : 0,
    onMoveToPlayhead: () => _toPlayhead(selected, move: true),
    onExpandToPlayhead: () => _toPlayhead(selected, move: false),
    onTool: (t) => _openTool(selected, t),
    onBeats: selected.kind == 'audio' && selected.src != null
        ? () => _bookmarkBeats(selected)
        : null,
    onTrimStart: () => _edit({
      'op': 'trim_start',
      'path': selected.path,
      'ms': _msIn(selected),
    }),
    onTrimEnd: () =>
        _edit({'op': 'trim_end', 'path': selected.path, 'ms': _msIn(selected)}),
    onSplit: () =>
        _edit({'op': 'split', 'path': selected.path, 'ms': _msIn(selected)}),
  );

  /// AM's add-layer popup (EditActivity's add menu).
  /// A desk add popup tile: the picture of an image or video file, as PNG.
  Future<Uint8List?> _deskThumb(String path) async {
    final mime = mediaMime(path);
    final v = _viewer;
    if (v == null || mime == null || mime.startsWith('audio/')) return null;
    final f = await v.mediaThumb(
      'file://$path',
      0,
      video: mime.startsWith('video/'),
      max: 240,
    );
    if (f == null) return null;
    final image = await f.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return png?.buffer.asUint8List();
  }

  Widget _addPopup() => AmAddPopup(
    thumb: _desktopOs ? _deskThumb : null,
    shapes: _menuShapes,
    onClose: () => setState(() => _addOpen = false),
    onText: () {
      setState(() => _addOpen = false);
      _editText(null);
    },
    onMedia: () {
      setState(() => _addOpen = false);
      _addMedia(sound: false);
    },
    onSound: () {
      setState(() => _addOpen = false);
      _addMedia(sound: true);
    },
    onShape: (s) {
      setState(() => _addOpen = false);
      _edit({
        'op': 'add_shape',
        'parent': _scope,
        'shape': s.id,
        'label': '',
        ..._newSpan(),
      });
    },
    onDeviceMedia: (m, audio) async {
      setState(() => _addOpen = false);
      try {
        await _addMedia(sound: audio, device: m);
      } catch (e) {
        _message('Could not add ${m.name}: $e');
      }
    },
    onVector: _addVector,
    onFreehand: _addFreehand,
    onNull: () {
      setState(() => _addOpen = false);
      _edit({'op': 'add_null', 'parent': _scope, ..._newSpan()});
    },
    onEmptyGroup: () {
      setState(() => _addOpen = false);
      // pT.EPL: 2000 ms whatever the default layer duration is.
      final span = _newSpan();
      _edit({
        'op': 'add_empty_group',
        'parent': _scope,
        'start_ms': span['start_ms'],
        'end_ms': span['end_ms']! - defaultLayerDuration.value + 2000,
      });
    },
    onCamera: () {
      setState(() => _addOpen = false);
      // pT.NLH: from the playhead to the end of the project.
      final span = _newSpan();
      final total = _scope.isEmpty
          ? _endMs
          : _find(_scope)!.endMs - _find(_scope)!.startMs;
      _edit({
        'op': 'add_camera',
        'parent': _scope,
        'start_ms': total == 0
            ? span['start_ms']
            : math.min(span['start_ms']!, total - 1),
        'end_ms': total == 0 ? span['end_ms'] : total,
      });
    },
  );

  /// effect_setting_hue_disc (RS.Ik): a 150 dp row of up to four hue discs, labels down the
  /// start and their values beside them, and one HueDiscView (with YBiasView for bias) for the
  /// selected one; a value or label tap picks which.
  Widget? _hueDiscRow(
    Layer l,
    int i,
    List<Map<String, dynamic>> group,
    Set<String> rows,
  ) {
    final ids = [
      for (final p in group)
        if (_value(l, 'effect.$i.${p['id']}').length >= 3) p['id'] as String,
    ];
    if (ids.isEmpty) return null;
    final ps = [
      for (final p in group)
        if (ids.contains(p['id'])) p,
    ];
    final key = _edgeKey(rows);
    final armed = ids.contains(key) ? key : ids.first;
    final prop = 'effect.$i.$armed';
    final v = _value(l, prop);
    final bias =
        ((ps[ids.indexOf(armed)]['attrs'] as Map)['bias'] as String?) == 'true';
    void set(List<double> x) => _dragTo(l, prop, x);
    void start() => _selectEdgeRow(armed);
    void end() => _dragEnd(l);
    final h = 150 / ids.length;
    return SizedBox(
      height: 150,
      child: Row(
        children: [
          Column(
            children: [
              for (final p in ps)
                AmSettingLabel(
                  text: p['label'] as String,
                  normal: _p11a30,
                  height: h - 6,
                  selected: key == p['id'],
                  keyed: l.props['effect.$i.${p['id']}']?.keyed ?? false,
                  onTap: () => _selectEdgeRow(p['id'] as String),
                ),
            ],
          ),
          Expanded(
            child: Column(
              children: [
                for (final p in ps)
                  SizedBox(
                    height: h,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _selectEdgeRow(p['id'] as String),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _hueDiscText(
                                _value(l, 'effect.$i.${p['id']}'),
                                (p['attrs'] as Map)['bias'] == 'true',
                              ),
                              style: const TextStyle(
                                fontSize: 14,
                                color: AmColors.w1,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          AmHueDisc(
            hue: v[0],
            strength: v[1],
            onStart: start,
            onChanged: (hue, s) => set([hue, s, v[2]]),
            onEnd: end,
            onReset: () => _setValue(l, prop, [0, 0, v[2]]),
          ),
          const SizedBox(width: 8),
          if (bias)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, end: 8),
              child: AmYBias(
                value: v[2],
                onStart: start,
                onChanged: (b) => set([v[0], v[1], b]),
                onEnd: end,
                onReset: () => _setValue(l, prop, [v[0], v[1], 0]),
              ),
            ),
        ],
      ),
    );
  }

  /// RS.c0M: the hue in degrees, then the strength as a percent, or with bias y and z.
  static String _hueDiscText(List<double> v, bool bias) => bias
      ? '${v[0].toStringAsFixed(1)}º\n${v[1].toStringAsFixed(3)}\n${v[2].toStringAsFixed(3)}'
      : '${v[0].toStringAsFixed(1)}º\n${(v[1] * 100).toStringAsFixed(1)}%';

  /// effect_setting_static_tip: the info icon and the words in 12 dp S2.
  static Widget _fxTip(String text) => Padding(
    padding: const EdgeInsets.all(8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 3, right: 8),
          child: AmIcon('ac_ic_appbar_info'),
        ),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 12, color: Color(0xff767a88)),
          ),
        ),
      ],
    ),
  );

  /// effect_setting_selector: the label (gone when blank), then the radio buttons or, with
  /// four choices or more unless the XML says, the Y1 dropdown on A11.
  Widget _fxSelector(Layer l, int i, Map<String, dynamic> p, int? now) {
    final label = p['label'] as String;
    final a = (p['attrs'] as Map).cast<String, String>();
    final choices = (p['choices'] as List).cast<Map<String, dynamic>>();
    int value(Map<String, dynamic> c) => int.tryParse('${c['value']}') ?? 0;
    final sel = choices.indexWhere((c) => value(c) == now);
    final radio =
        (a['style'] ?? (choices.length <= 3 ? 'radio' : 'dropdown')) == 'radio';
    return Builder(
      builder: (row) => SizedBox(
        height: 38,
        child: Row(
          children: [
            if (label.isNotEmpty)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 8, end: 15),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 67),
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: AmColors.w1),
                  ),
                ),
              ),
            Expanded(
              child: radio
                  ? AmSelector(
                      options: [for (final c in choices) c['label'] as String],
                      selected: sel,
                      onSelect: (k) {
                        if (k != sel) _setChoice(l, i, p, value(choices[k]));
                      },
                    )
                  : Semantics(
                      button: true,
                      label: label,
                      value: sel < 0 ? null : choices[sel]['label'] as String,
                      child: GestureDetector(
                        onTap: () => showAmPopupMenu(row, [
                          for (final c in choices)
                            (
                              c['label'] as String,
                              () => _setChoice(l, i, p, value(c)),
                            ),
                        ]),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 8),
                          padding: const EdgeInsetsDirectional.only(
                            start: 8,
                            end: 8,
                            top: 4,
                            bottom: 4,
                          ),
                          decoration: BoxDecoration(
                            color: AmColors.a11,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  sel < 0
                                      ? ''
                                      : choices[sel]['label'] as String,
                                  textAlign: TextAlign.end,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    color: AmColors.y1,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              const AmIcon(
                                'ac_dropdown_indicator',
                                color: AmColors.y1,
                                width: 13,
                                height: 7,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// effect_setting_xyz and _orientaton (RS:1865-2284): the spinner turns the lit box's
  /// value, X/α, Y/β or Z/γ; a lit box tapped again asks for all three, a long press sets its
  /// value to 0. An orientation is shown and spun as Euler angles from where the spin began.
  Widget _xyzRow(
    Layer l,
    String prop,
    Set<String> rows, {
    required String name,
    required String caption,
    required bool quat,
    required List<double> min,
    required List<double> max,
  }) {
    final raw = _value(l, prop);
    if (raw.length < (quat ? 4 : 3)) return const SizedBox.shrink();
    final v = quat ? amEuler(raw) : raw.sublist(0, 3);
    List<double> stored(List<double> e) => quat ? amQuat(e) : e;
    final axis = _xyzAxis[prop] ?? 0;
    const needles = [AmColors.y1, AmColors.w1, Color(0xff5ce5ff)];
    const colors = [amC1, AmColors.w1, Color(0xff48c3f5)];
    final captions = quat ? const ['α', 'β', 'γ'] : const ['X', 'Y', 'Z'];
    Widget box(int k) {
      final lit = axis == k;
      return Semantics(
        button: true,
        selected: lit,
        label: '$caption ${captions[k]}',
        child: GestureDetector(
          onTap: () {
            if (!lit) {
              setState(() => _xyzAxis[prop] = k);
              return _selectEdgeRow(name);
            }
            _selectEdgeRow(name);
            _keypad([
              for (var n = 0; n < 3; n++)
                KeypadField(
                  v[n],
                  min: quat ? 0 : min[n],
                  max: quat ? 0 : max[n],
                  label: captions[n],
                  focused: n == k,
                ),
            ], (e) => _setValue(l, prop, stored(e)));
          },
          onLongPress: () => _setValue(l, prop, stored([...v]..[k] = 0)),
          child: Container(
            width: 36,
            height: quat ? 42 : 45,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: lit ? AmColors.a11 : amS10,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: 2,
                    end: 5.5,
                    bottom: 8,
                  ),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${v[k].round()}',
                        maxLines: 1,
                        style: TextStyle(fontSize: 14, color: colors[k]),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 1,
                  child: Text(
                    captions[k],
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 10, color: amP3),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 57,
      child: Row(
        children: [
          AmSettingLabel(
            text: caption,
            normal: _p11a30,
            height: quat ? 42 : 45,
            selected: _edgeKey(rows) == name,
            keyed: l.props[prop]?.keyed ?? false,
            onTap: () => _selectEdgeRow(name),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 0.5),
              child: AmValueSpinner(
                value: v[axis].round(),
                zeroLine: !quat,
                needle: needles[axis],
                onStart: () {
                  _selectEdgeRow(name);
                  _xyzStart = v;
                },
                onChanged: (n) => _dragTo(
                  l,
                  prop,
                  stored([...(_xyzStart ?? v)]..[axis] = n.toDouble()),
                ),
                onEnd: () => _dragEnd(l),
              ),
            ),
          ),
          for (var k = 0; k < 3; k++) box(k),
          const SizedBox(width: 2),
        ],
      ),
    );
  }

  Widget _colorTab(Layer l) {
    List<double> grad(String k) => [
      for (final v in (l.fill['gradient'] as Map?)?[k] as List? ?? const [])
        (v as num).toDouble(),
    ];
    final color = _value(l, 'fill_color');
    return AmFillPanel(
      layer: l,
      colorPicker: color.length < 4
          ? const SizedBox()
          : AmColorPicker(
              color: color,
              onChanged: (c) => _setValue(l, 'fill_color', c),
              spoid: _spoidOn,
              onSpoid: () => setState(() => _spoid = !_spoid),
            ),
      onType: (t) => _edit({'op': 'set_fill_type', 'path': l.path, 'fill': t}),
      onGradientType: (k) =>
          _edit({'op': 'set_gradient', 'path': l.path, 'kind': k}),
      // shortcut: AM's popup picker has the eyedropper too; it is left out here.
      onGradientColor: (end, anchor) {
        final key = end ? 'end_color' : 'start_color';
        final c = grad(key);
        if (c.length < 4) return;
        showAmColorPopup(
          anchor,
          c,
          (c) => _edit({'op': 'set_gradient', 'path': l.path, key: c}),
        );
      },
      onPickMedia: () => _pickFillMedia(l),
      onMediaMode: (m) =>
          _edit({'op': 'set_media_fill', 'path': l.path, 'mode': m}),
    );
  }
}

/// `#AARRGGBB` for an `[r, g, b, a]` value.
String _hex(List<double> v) {
  if (v.length < 4) return '';
  String h(double c) =>
      (c * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  return '#${h(v[3])}${h(v[0])}${h(v[1])}${h(v[2])}'.toUpperCase();
}

Color _color(List<double> v) => v.length < 4
    ? Colors.transparent
    : Color.from(alpha: v[3], red: v[0], green: v[1], blue: v[2]);

String _number(double v, [int digits = 3]) {
  final s = v.toStringAsFixed(digits);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// A one-field dialog in AM's colors; it owns its controller, which outlives the closing
/// animation.
class _AskDialog extends StatefulWidget {
  const _AskDialog({
    required this.title,
    required this.text,
    required this.keyboard,
    required this.ok,
  });

  final String title, text, ok;
  final TextInputType? keyboard;

  @override
  State<_AskDialog> createState() => _AskDialogState();
}

class _AskDialogState extends State<_AskDialog> {
  late final _controller = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: AmColors.s8,
    title: Text(widget.title, style: const TextStyle(color: AmColors.w1)),
    content: TextField(
      controller: _controller,
      autofocus: true,
      keyboardType: widget.keyboard,
      style: const TextStyle(color: AmColors.w1),
      onSubmitted: (v) => Navigator.of(context).pop(v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel', style: TextStyle(color: AmColors.w1)),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: Text(widget.ok, style: const TextStyle(color: AmColors.y1)),
      ),
    ],
  );
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 20,
    height: 20,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: AmColors.s1),
    ),
  );
}

/// Lines at the thirds of the frame, for Preview modes' grid.
/// The line and grips AM draws between a gradient's ends: black under white, then each end's
/// color, sized in dp of the scene's pixels (gradientGrip*Radius, multiSelectionStroke*Width).
class _GradientEnds extends CustomPainter {
  const _GradientEnds(
    this.start,
    this.end,
    this.startColor,
    this.endColor,
    this.dp,
  );

  final Offset start, end;
  final Color startColor, endColor;
  final double dp;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint();
    for (final (color, line, grip) in [
      (const Color(0xff000000), 2.5, 9.0),
      (const Color(0xffffffff), 1.5, 8.0),
    ]) {
      p
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = line * dp;
      canvas.drawLine(start, end, p);
      p.style = PaintingStyle.fill;
      canvas
        ..drawCircle(start, grip * dp, p)
        ..drawCircle(end, grip * dp, p);
    }
    canvas
      ..drawCircle(start, 6.5 * dp, p..color = startColor)
      ..drawCircle(end, 6.5 * dp, p..color = endColor);
  }

  @override
  bool shouldRepaint(_GradientEnds old) =>
      old.start != start ||
      old.end != end ||
      old.startColor != startColor ||
      old.endColor != endColor ||
      old.dp != dp;
}

/// The end-style picker's reveal: a rectangle growing from the bottom-left (Start) or
/// bottom-right (End) corner, as wide as [t] of the width and as tall as [t] of the height.
class _RevealClip extends CustomClipper<Rect> {
  const _RevealClip(this.t, {required this.fromLeft});
  final double t;
  final bool fromLeft;

  @override
  Rect getClip(Size size) {
    final w = size.width * t, top = size.height * (1 - t);
    return fromLeft
        ? Rect.fromLTRB(0, top, w, size.height)
        : Rect.fromLTRB(size.width - w, top, size.width, size.height);
  }

  @override
  bool shouldReclip(_RevealClip old) => old.t != t || old.fromLeft != fromLeft;
}

/// Snap guides (Dv.h.B: red, snapGuideWidth 0.5 dp, twice that for the scene's own lines) and
/// k.p's motion path points: a grey dot under a black one per point, and for the pivot a grey
/// ring and cross under a black ring. The [hint] style (MOTION_PATH_HINT) halves the dots and
/// divides their alpha by 3.
// shortcut: AM's hint dot looks hollow on the phone; the reason was not traced in k.p.
class _TransformMarks extends CustomPainter {
  _TransformMarks(
    this.guides,
    this.points,
    this.pivot,
    this.hint,
    this.sceneWidth,
  );
  final List<AmGuide> guides;
  final List<Offset> points;
  final Offset? pivot;
  final bool hint;
  final double sceneWidth;

  // shortcut: AM divides its point radii (not its stroke widths) by the preview's optiRate,
  // measured as 1.5 on the test phone; read it from the preview if another phone differs.
  static const _u = 1 / 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / sceneWidth;
    for (final g in guides) {
      final p = Paint()
        ..color = const Color(0xffff0000)
        ..strokeWidth = g.screen ? 1 : 0.5;
      if (g.y) {
        canvas.drawLine(Offset(0, g.pos * k), Offset(size.width, g.pos * k), p);
      } else {
        canvas.drawLine(
          Offset(g.pos * k, 0),
          Offset(g.pos * k, size.height),
          p,
        );
      }
    }
    // UIColors: motionPathBg (0.7, 0.7, 0.7, 0.6), motionPathFg black.
    final a = hint ? 1 / 3 : 1.0, r = hint ? 0.5 : 1.0;
    final bg = Paint()..color = Color.fromRGBO(179, 179, 179, 0.6 * a);
    final fg = Paint()..color = Color.fromRGBO(0, 0, 0, a);
    for (final p in points) {
      canvas.drawCircle(p * k, 2.5 * _u * r, bg);
    }
    final c = pivot == null ? null : pivot! * k;
    if (c != null) {
      final ring = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = bg.color;
      const arm = 2 * 2.5 * 1.3 * 1.5 * _u;
      canvas
        ..drawCircle(c, 2 * 2.5 * _u, ring)
        ..drawLine(c - const Offset(arm, 0), c + const Offset(arm, 0), ring)
        ..drawLine(c - const Offset(0, arm), c + const Offset(0, arm), ring);
    }
    for (final p in points) {
      canvas.drawCircle(p * k, 2 * _u * r, fg);
    }
    if (c != null) {
      canvas.drawCircle(
        c,
        2 * 2 * _u,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = fg.color,
      );
    }
  }

  @override
  bool shouldRepaint(_TransformMarks old) =>
      old.guides != guides ||
      !listEquals(old.points, points) ||
      old.hint != hint ||
      old.pivot != pivot ||
      old.sceneWidth != sceneWidth;
}

/// AM's preview grid: lines [spacing] apart through the middle, one device pixel wide, light
/// gray at 30%, gone once the cells are under 4.5 device pixels.
class _AmGrid extends CustomPainter {
  const _AmGrid(this.spacing, this.dpr);

  final double spacing, dpr;

  @override
  void paint(Canvas canvas, Size size) {
    if (spacing * dpr < 4.5) return;
    final paint = Paint()
      ..color = const Color(0x4dd9d9d9)
      ..strokeWidth = 1 / dpr;
    final c = size.center(Offset.zero);
    final nx = (c.dx / spacing).ceil(), ny = (c.dy / spacing).ceil();
    for (var i = -nx; i <= nx; i++) {
      final x = c.dx + i * spacing;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (var i = -ny; i <= ny; i++) {
      final y = c.dy + i * spacing;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_AmGrid old) => old.spacing != spacing || old.dpr != dpr;
}

/// Checkboxes for the options; pops with the ticked keys.
class _PickDialog extends StatefulWidget {
  const _PickDialog({required this.title, required this.options});

  final String title;
  final Map<String, String> options;

  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  late final _picked = {...widget.options.keys};

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: AmColors.s8,
    title: Text(widget.title, style: const TextStyle(color: AmColors.w1)),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final MapEntry(:key, :value) in widget.options.entries)
            CheckboxListTile(
              value: _picked.contains(key),
              activeColor: AmColors.y1,
              checkColor: AmColors.a11,
              title: Text(value, style: const TextStyle(color: AmColors.w1)),
              onChanged: (on) => setState(
                () => on == true ? _picked.add(key) : _picked.remove(key),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel', style: TextStyle(color: AmColors.w1)),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(_picked),
        child: const Text('Paste', style: TextStyle(color: AmColors.y1)),
      ),
    ],
  );
}

/// multiselect-spec 3.1: each picked layer outlined three times (shade 3 dp, Y1 2.5 dp and
/// 1.5 dp), the same width on screen at any zoom.
// shortcut: boxes are axis-aligned bounds; AM strokes each layer's own outline.
class _MultiOutlines extends CustomPainter {
  _MultiOutlines(this.boxes, this.k, this.zoom);

  final List<List<double>> boxes;
  final double k, zoom;

  @override
  void paint(Canvas canvas, Size size) {
    for (final b in boxes) {
      final r = Rect.fromLTRB(b[0] * k, b[1] * k, b[2] * k, b[3] * k);
      for (final (w, c) in [
        (3.0, const Color(0x2c1a1b1b)),
        (2.5, AmColors.y1),
        (1.5, AmColors.y1),
      ]) {
        canvas.drawRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = w / zoom
            ..color = c,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_MultiOutlines old) =>
      old.boxes.toString() != boxes.toString() ||
      old.k != k ||
      old.zoom != zoom;
}

/// preview-layermenu-spec A.3: the outline twice, black 2.5 dp under white 2 dp, the same width
/// on screen at any zoom, and the faint location dot (1.25 dp grey disc, 1 dp black ring).
/// CameraViewPerspective: W1 1 dp lines opening to the right, or dashed parallels.
class _CameraLines extends CustomPainter {
  _CameraLines(this.ortho);
  final bool ortho;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = AmColors.w1
      ..strokeWidth = 1;
    final h = size.height, w = size.width;
    if (!ortho) {
      canvas.drawLine(Offset(0, h / 2 - 5), Offset(w, 0), p);
      canvas.drawLine(Offset(0, h / 2 + 5), Offset(w, h), p);
      return;
    }
    for (final y in [h / 2 - 5, h / 2 + 5]) {
      for (var x = -2.0; x < w; x += 10) {
        canvas.drawLine(Offset(math.max(0, x), y), Offset(x + 5, y), p);
      }
    }
  }

  @override
  bool shouldRepaint(_CameraLines old) => old.ortho != ortho;
}

/// CameraElementTypeImpl.render: each camera's view rectangle on the z = 0 plane under its own
/// transform, with both diagonals for a perspective camera; a 1 dp gray stroke under a 0.5 dp
/// black one, both at 75%.
class _CameraFrames extends CustomPainter {
  _CameraFrames(this.cams, this.scene, this.k, this.zoom);

  final List<Layer> cams;
  final Size scene;
  final double k, zoom;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (final c in cams) {
      List<double> v(String p, List<double> d) => c.props[p]?.value ?? d;
      final loc = v('location', const [0, 0, 0]);
      final fov = v('camera.fov', const [60])[0];
      final dist = -(loc.length > 2 ? loc[2] : 0);
      if (dist <= 0) continue;
      // calcCameraDimensions(fov, -z).
      final f = math.tan(fov / 2 * math.pi / 180) * 2 * dist;
      final m = math.max(scene.width, scene.height);
      final w = scene.width / m * f, h = scene.height / m * f;
      final scale = v('scale', const [1, 1]), pivot = v('pivot', const [0, 0]);
      final r = v('rotation', const [0])[0] * math.pi / 180;
      Offset at(double x, double y) {
        final sx = (x - pivot[0]) * scale[0], sy = (y - pivot[1]) * scale[1];
        return Offset(
              loc[0] + sx * math.cos(r) - sy * math.sin(r),
              loc[1] + sx * math.sin(r) + sy * math.cos(r),
            ) *
            k;
      }

      final tl = at(-w / 2, -h / 2), tr = at(w / 2, -h / 2);
      final br = at(w / 2, h / 2), bl = at(-w / 2, h / 2);
      path.addPolygon([tl, tr, br, bl], true);
      if (c.camera['orthographic'] != true) {
        path
          ..moveTo(bl.dx, bl.dy)
          ..lineTo(tr.dx, tr.dy)
          ..moveTo(tl.dx, tl.dy)
          ..lineTo(br.dx, br.dy);
      }
    }
    for (final (w, c) in [
      (1.0, const Color(0xbf808080)),
      (0.5, const Color(0xbf000000)),
    ]) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w / zoom
          ..color = c,
      );
    }
  }

  @override
  bool shouldRepaint(_CameraFrames old) =>
      !identical(old.cams, cams) || old.k != k || old.zoom != zoom;
}

class _SelOutline extends CustomPainter {
  _SelOutline(this.sel, this.k, this.zoom);

  final ({List<List<Offset>> polys, Offset? dot}) sel;
  final double k, zoom;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (final p in sel.polys) {
      if (p.isEmpty) continue;
      path.addPolygon([for (final o in p) o * k], true);
    }
    for (final (w, c) in [(2.5, const Color(0xff000000)), (2.0, AmColors.w1)]) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w / zoom
          ..color = c,
      );
    }
    if (sel.dot case final d?) {
      final c = d * k;
      canvas.drawCircle(
        c,
        1.25 / zoom,
        Paint()..color = const Color(0x33b3b3b3),
      );
      canvas.drawCircle(
        c,
        1.0 / zoom,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5 / zoom
          ..color = const Color(0x55000000),
      );
    }
  }

  @override
  bool shouldRepaint(_SelOutline old) =>
      !identical(old.sel, sel) || old.k != k || old.zoom != zoom;
}

/// An editor key that leaves a focused text field (the title) alone: CallbackShortcuts takes
/// every key it matches, so without this Backspace, Space, S or M never reach the field.
class _NotTyping extends ShortcutActivator {
  const _NotTyping(this.key);

  final ShortcutActivator key;

  @override
  Iterable<LogicalKeyboardKey>? get triggers => key.triggers;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      !_typing() && key.accepts(event, state);

  @override
  String debugDescribeKeys() => key.debugDescribeKeys();
}

/// A text field has the keys: its focus node sits on a Focus inside the EditableText.
bool _typing() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>() !=
    null;
