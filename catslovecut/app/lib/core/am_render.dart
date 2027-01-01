// Dart side of the am_render C ABI (render/src/ffi.rs): opens a project and renders frames.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:path_provider/path_provider.dart';

DynamicLibrary _open() {
  if (Platform.isAndroid) return DynamicLibrary.open('libam_render.so');
  // In the app's Frameworks folder (tools/build_ios.sh).
  if (Platform.isIOS) return DynamicLibrary.open('@rpath/libam_render.dylib');
  final override = Platform.environment['AM_RENDER_LIB'];
  if (override != null) return DynamicLibrary.open(override);
  if (Platform.isMacOS) {
    // The app bundle's copy (tools/build_macos.sh), else the cargo build for host test runs.
    final bundled =
        '${File(Platform.resolvedExecutable).parent.parent.path}/Frameworks/libam_render.dylib';
    return DynamicLibrary.open(
      File(bundled).existsSync()
          ? bundled
          : '../render/target/release/libam_render.dylib',
    );
  }
  if (Platform.isWindows) {
    // Beside motive.exe (tools/build_windows.ps1), else the cargo build for host test runs.
    final bundled =
        '${File(Platform.resolvedExecutable).parent.path}\\am_render.dll';
    return DynamicLibrary.open(
      File(bundled).existsSync()
          ? bundled
          : '..\\render\\target\\release\\am_render.dll',
    );
  }
  throw UnsupportedError(
    'am_render is not built for ${Platform.operatingSystem}',
  );
}

final _lib = _open();
final _openViewer = _lib
    .lookupFunction<
      Pointer<Utf8> Function(
        Pointer<Uint8>,
        Size,
        Pointer<Utf8>,
        Pointer<Utf8>,
        Pointer<Pointer<Void>>,
      ),
      Pointer<Utf8> Function(
        Pointer<Uint8>,
        int,
        Pointer<Utf8>,
        Pointer<Utf8>,
        Pointer<Pointer<Void>>,
      )
    >('am_viewer_open');
final _unpack = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>)
    >('am_package_unpack');
final _mediaLink = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)
    >('am_media_link');
final _mediaProbe = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>)
    >('am_media_probe');
final _mediaDedupe = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>)
    >('am_media_dedupe');
final _backup = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>, Uint8),
      Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>, int)
    >('am_backup');
final _package = _lib
    .lookupFunction<
      Pointer<Utf8> Function(
        Pointer<Utf8>,
        Pointer<Utf8>,
        Pointer<Utf8>,
        Pointer<Utf8>,
      ),
      Pointer<Utf8> Function(
        Pointer<Utf8>,
        Pointer<Utf8>,
        Pointer<Utf8>,
        Pointer<Utf8>,
      )
    >('am_package');
final _render = _lib
    .lookupFunction<
      Pointer<Utf8> Function(
        Pointer<Void>,
        Int64,
        Uint32,
        Uint32,
        Pointer<Uint8>,
        Size,
      ),
      Pointer<Utf8> Function(Pointer<Void>, int, int, int, Pointer<Uint8>, int)
    >('am_viewer_render');
final _thumbnail = _lib
    .lookupFunction<
      Pointer<Utf8> Function(
        Pointer<Void>,
        Pointer<Utf8>,
        Uint32,
        Pointer<Uint8>,
        Size,
      ),
      Pointer<Utf8> Function(
        Pointer<Void>,
        Pointer<Utf8>,
        int,
        Pointer<Uint8>,
        int,
      )
    >('am_viewer_thumbnail');
final _bounds = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Int64),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, int)
    >('am_viewer_bounds');
final _solo = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Int32, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, int, Pointer<Utf8>)
    >('am_viewer_solo');
final _cameraView = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Uint8),
      Pointer<Utf8> Function(Pointer<Void>, int)
    >('am_viewer_camera_view');
final _selection = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Int64),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, int)
    >('am_viewer_selection');
final _addFont = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
    >('am_viewer_add_font');
final _hits = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Float, Float, Int64),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, double, double, int)
    >('am_viewer_hits');
final _handles = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Int64),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, int)
    >('am_viewer_handles');
final _present = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Int64, Uint8),
      Pointer<Utf8> Function(Pointer<Void>, int, int)
    >('am_viewer_present');
final _apply = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)
    >('am_viewer_apply');
final _undo = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Bool),
      Pointer<Utf8> Function(Pointer<Void>, bool)
    >('am_viewer_undo');
final _batch = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Bool),
      Pointer<Utf8> Function(Pointer<Void>, bool)
    >('am_viewer_batch');
final _save = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>),
      Pointer<Utf8> Function(Pointer<Void>)
    >('am_viewer_save');
final _layers = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Int64),
      Pointer<Utf8> Function(Pointer<Void>, int)
    >('am_viewer_layers');
final _copy = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)
    >('am_viewer_copy');
final _shapes = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>),
      Pointer<Utf8> Function(Pointer<Void>)
    >('am_viewer_shapes');
final _catalog = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Utf8>)
    >('am_catalog');
final _mediaFile = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
    >('am_viewer_media_file');
final _play = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Int64),
      Pointer<Utf8> Function(Pointer<Void>, int)
    >('am_viewer_play');
final _mediaThumb = _lib
    .lookupFunction<
      Pointer<Utf8> Function(
        Pointer<Void>,
        Pointer<Utf8>,
        Int64,
        Uint8,
        Uint32,
        Pointer<Uint8>,
        Size,
      ),
      Pointer<Utf8> Function(
        Pointer<Void>,
        Pointer<Utf8>,
        int,
        int,
        int,
        Pointer<Uint8>,
        int,
      )
    >('am_viewer_media_thumb');
final _peaks = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Int8>, Size),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Int8>, int)
    >('am_viewer_peaks');
final _beats = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)
    >('am_viewer_beats');
final _level = _lib
    .lookupFunction<
      Float Function(Pointer<Void>),
      double Function(Pointer<Void>)
    >('am_viewer_level');
final _playMs = _lib
    .lookupFunction<Int64 Function(Pointer<Void>), int Function(Pointer<Void>)>(
      'am_viewer_play_ms',
    );
final _stop = _lib
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'am_viewer_stop',
    );
final _export = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
    >('am_viewer_export');
final _exportProgress = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>),
      Pointer<Utf8> Function(Pointer<Void>)
    >('am_viewer_export_progress');
final _exportFrame = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Uint8>, Size),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Uint8>, int)
    >('am_viewer_export_frame');
final _exportEstimate = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)
    >('am_viewer_export_estimate');
final _exportCancel = _lib
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'am_viewer_export_cancel',
    );
final _close = _lib
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'am_viewer_close',
    );
final _free = _lib
    .lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>(
      'am_render_string_free',
    );

class RenderFailure implements Exception {
  RenderFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

Map<String, dynamic> _take(Pointer<Utf8> p) {
  if (p == nullptr) throw RenderFailure('internal error: no result');
  try {
    final json = jsonDecode(p.toDartString()) as Map<String, dynamic>;
    if (json['ok'] != true) {
      throw RenderFailure(json['error'] as String? ?? 'unknown error');
    }
    return json;
  } finally {
    _free(p);
  }
}

class Frame {
  Frame(this.rgba, this.width, this.height, this.skipped);

  /// Premultiplied-alpha RGBA, rows from the top, as `decodeImageFromPixels` takes it.
  final Uint8List rgba;
  final int width, height;

  /// What the renderer left out of this frame.
  final List<String> skipped;

  Future<ui.Image> toImage() {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }
}

/// A live shape for the add menu: [path] is its default outline as SVG path data.
class MenuShape {
  MenuShape(this.id, this.closed, this.path);
  final String id, path;
  final bool closed;
}

/// Undo state after an edit.
class EditState {
  EditState(Map<String, dynamic> j)
    : durationMs = j['duration_ms'] as int,
      canUndo = j['can_undo'] as bool,
      canRedo = j['can_redo'] as bool,
      changed = j['changed'] as bool? ?? true,
      width = j['width'] as int?,
      height = j['height'] as int?,
      fphs = j['fphs'] as int?;
  final int durationMs;

  /// The scene's size and frame rate, which Project settings can change.
  final int? width, height, fphs;
  final bool canUndo, canRedo;

  /// False when undo or redo had nothing to do.
  final bool changed;
}

/// One keyframe: [t] is a fraction of the layer's duration; [easing] is AM's text form.
class Key {
  Key(this.t, this.easing, [this.value = const []]);
  final double t;
  final String easing;
  final List<double> value;
}

/// An animatable value as it is at the asked time.
class PropState {
  PropState(Map<String, dynamic> j)
    : value = [for (final v in j['value'] as List) (v as num).toDouble()],
      keyed = j['keyed'] as bool,
      keys = [
        for (final k in j['keys'] as List)
          Key((k['t'] as num).toDouble(), k['easing'] as String, [
            for (final v in k['value'] as List? ?? const [])
              (v as num).toDouble(),
          ]),
      ];
  final List<double> value;
  final bool keyed;
  final List<Key> keys;
}

/// A layer as `am_viewer_layers` describes it; [children] is set for groups.
class Layer {
  Layer(Map<String, dynamic> j)
    : path = List<int>.from(j['path'] as List),
      label = j['label'] as String,
      kind = j['kind'] as String,
      hidden = j['hidden'] as bool,
      startMs = j['start_ms'] as int,
      endMs = j['end_ms'] as int,
      blending = j['blending'] as String,
      lockAspect = j['lock_aspect'] as bool? ?? true,
      live = j['live'] as bool? ?? false,
      shape = j['shape'] as String?,
      text = j['text'] as Map<String, dynamic>?,
      edges = j['edges'] as Map<String, dynamic>? ?? const {},
      fill = j['fill'] as Map<String, dynamic>? ?? const {},
      camera = j['camera'] as Map<String, dynamic>? ?? const {},
      parent = j['parent'] as int?,
      tag = j['tag'] as String?,
      clippingMask = j['clipping_mask'] as bool? ?? false,
      effects = [
        for (final e in j['effects'] as List? ?? const [])
          (id: e['id'] as String, hidden: e['hidden'] as bool),
      ],
      props = {
        for (final e in (j['props'] as Map<String, dynamic>).entries)
          e.key: PropState(e.value as Map<String, dynamic>),
        // Effect parameters as `effect.N.name`, the names the edit ops take.
        for (final (i, fx) in (j['effects'] as List? ?? const []).indexed)
          for (final e in (fx['props'] as Map<String, dynamic>).entries)
            'effect.$i.${e.key}': PropState(e.value as Map<String, dynamic>),
        // A drawn path's knots as `knot.C.K.p`, `.in` and `.out`.
        for (final (c, ct) in (j['outline'] as List? ?? const []).indexed)
          for (final (k, kn) in (ct['knots'] as List).indexed)
            for (final part in const ['p', 'in', 'out'])
              if (kn[part] case final Map<String, dynamic> v)
                'knot.$c.$k.$part': PropState(v),
      },
      outline = [
        for (final c in j['outline'] as List? ?? const [])
          (
            closed: c['closed'] as bool,
            exclude: c['exclude'] as bool,
            knots: (c['knots'] as List).length,
          ),
      ],
      children = [
        for (final c in j['children'] as List? ?? const [])
          Layer(c as Map<String, dynamic>),
      ],
      bookmarks = List<int>.from(j['bookmarks'] as List? ?? const []),
      strokes = j['strokes'] as int? ?? 0,
      thumbnailMs = j['thumbnail_ms'] as int? ?? -1,
      retime = List<int>.from(j['retime'] as List? ?? const [0, 0]),
      src = j['src'] as String?,
      inMs = j['in_ms'] as int? ?? 0,
      outMs = j['out_ms'] as int? ?? 0,
      sceneSize = List<int>.from(j['scene_size'] as List? ?? const [0, 0]);
  final List<int> path;

  /// A drawing's stroke count (0 for other layers).
  final int strokes;

  /// A drawn path's contours (empty for other layers); the knots' values are in [props].
  final List<({bool closed, bool exclude, int knots})> outline;

  /// A group scene's bookmark times (ascending), thumbnail frame (-1 when unset) and retiming
  /// in and out marks, on the group's own clock.
  final List<int> bookmarks, retime;
  final int thumbnailMs;

  /// An audio layer's sound file (a uri); and the media trim, in and out, of audio and video.
  final String? src;
  final int inMs, outMs;

  /// A group scene's width and height.
  final List<int> sceneSize;
  final String label, kind, blending;

  /// The color tag (`+red` and the rest), or null; and whether the layer is clipped by the one
  /// below it.
  final String? tag;
  final bool clippingMask;
  final bool hidden;

  /// Whether width and height scale together (Move & Transform's link button).
  final bool lockAspect;

  /// A shape drawn by a live shape script (images and videos are live rects too).
  final bool live;

  /// A live shape's id, such as `com.alightcreative.shapes.rect`; its parameters are in [props]
  /// as `shape.name`.
  final String? shape;

  /// A text layer's `content`, `size`, `align` and `font`.
  final Map<String, dynamic>? text;
  final int startMs, endMs;
  final Map<String, PropState> props;

  /// `stroke` (shapes) and `shadow` with `enabled`; `borders`, each with `enabled` and
  /// `direction`. Only on layers AM gives a Border & Shadow panel.
  final Map<String, dynamic> edges;

  /// Color & Fill: `type` (`none`, `color`, `gradient`, `media`, `intrinsic`), `gradient`
  /// (`kind`, `start_color`, `end_color`, `start`, `end`), `media_mode`, `media` (a uri) and
  /// `media_video` (the media is a video, not an image).
  final Map<String, dynamic> fill;

  /// A camera's switches: `orthographic`, `focus_blur` and `fog` (empty for other layers); its
  /// keyable values are in [props] as `camera.fov` and the rest.
  final Map<String, dynamic> camera;

  /// The id of the layer this one is linked to, in the same list.
  final int? parent;

  /// The layer's effects in the order they run; their parameters are in [props].
  final List<({String id, bool hidden})> effects;
  final List<Layer> children;

  int get id => path.last;
}

/// An opened project. Calls may overlap; the native side runs them one at a time.
class Viewer {
  Viewer._(
    this._address,
    this.width,
    this.height,
    this.durationMs,
    this.fphs,
    this.deviceMedia,
    this.assetsDir,
  );

  final String assetsDir;

  // The native pointer as an int, so it can cross into background isolates.
  final int _address;
  int width, height, fphs;

  /// The phone media (`content://`) the project names, to open and hand to [mediaFile].
  final List<String> deviceMedia;

  /// Updated by the edit calls.
  int durationMs;

  /// Opens an XML export on a background isolate. [assetsDir] holds AM's `effects/`, `shapes/`
  /// and `fonts/`; [mediaDir], if given, the project's media files.
  static Future<Viewer> open(
    Uint8List bytes,
    String assetsDir, {
    String? mediaDir,
  }) => Isolate.run(() {
    final buf = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    final dir = assetsDir.toNativeUtf8();
    final media = mediaDir?.toNativeUtf8() ?? nullptr;
    final out = malloc<Pointer<Void>>();
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      final j = _take(_openViewer(buf, bytes.length, dir, media, out));
      return Viewer._(
        out.value.address,
        j['width'] as int,
        j['height'] as int,
        j['duration_ms'] as int,
        j['fphs'] as int,
        (j['device_media'] as List).cast<String>(),
        assetsDir,
      );
    } finally {
      malloc.free(buf);
      malloc.free(dir);
      if (media != nullptr) malloc.free(media);
      malloc.free(out);
    }
  });

  /// Renders the frame at [ms] on a background isolate, [w] x [h] pixels (the scene's size by
  /// default).
  Future<Frame> render(int ms, {int? w, int? h}) {
    final address = _address;
    final (fw, fh) = (w ?? width, h ?? height);
    return Isolate.run(() {
      final (w, h) = (fw, fh);
      final len = w * h * 4;
      final buf = malloc<Uint8>(len);
      try {
        final j = _take(
          _render(Pointer.fromAddress(address), ms, w, h, buf, len),
        );
        return Frame(
          Uint8List.fromList(buf.asTypedList(len)),
          w,
          h,
          List<String>.from(j['skipped'] as List),
        );
      } finally {
        malloc.free(buf);
      }
    });
  }

  /// The timeline header's picture of the layer at [path], at most [max] px on its longer side,
  /// on a background isolate; null when the layer has no area.
  /// A timeline tile of media [uri]: the picture of a video at media time [ms], or the whole
  /// image, fitted inside [max] px; null when the file cannot be read.
  Future<Frame?> mediaThumb(
    String uri,
    int ms, {
    required bool video,
    int max = 160,
  }) {
    final address = _address;
    return Isolate.run(() {
      final len = max * max * 4;
      final buf = malloc<Uint8>(len);
      final p = uri.toNativeUtf8();
      try {
        final j = _take(
          _mediaThumb(
            Pointer.fromAddress(address),
            p,
            ms,
            video ? 1 : 0,
            max,
            buf,
            len,
          ),
        );
        final (w, h) = (j['width'] as int, j['height'] as int);
        if (w == 0) return null;
        return Frame(
          Uint8List.fromList(buf.asTypedList(w * h * 4)),
          w,
          h,
          const [],
        );
      } finally {
        malloc.free(buf);
        malloc.free(p);
      }
    });
  }

  /// The waveform of media [uri]'s sound, 960 values a second, and whether it is all decoded.
  Future<(Int8List, bool)> peaks(String uri) {
    final address = _address;
    return Isolate.run(() {
      // shortcut: three hours of sound at most.
      const len = 960 * 3600 * 3;
      final buf = malloc<Int8>(len);
      final p = uri.toNativeUtf8();
      try {
        final j = _take(_peaks(Pointer.fromAddress(address), p, buf, len));
        final n = j['count'] as int;
        return (Int8List.fromList(buf.asTypedList(n)), j['done'] as bool);
      } finally {
        malloc.free(buf);
        malloc.free(p);
      }
    });
  }

  /// The beats of media [uri]'s sound, in ms from the file's start (CatsLoveCut's Bookmark Beats):
  /// `bpm`, and lists `onsets`, `kicks` and `beats`. Waits until the file is decoded.
  Future<Map<String, dynamic>> beats(String uri) {
    final address = _address;
    return Isolate.run(() {
      final p = uri.toNativeUtf8();
      try {
        return _take(_beats(Pointer.fromAddress(address), p));
      } finally {
        malloc.free(p);
      }
    });
  }

  /// The level of the sound heard now, 0 to 1 (over 1 when it clips); 0 when nothing plays.
  double get level => _level(Pointer.fromAddress(_address));

  Future<Frame?> thumbnail(List<int> path, {int max = 256}) {
    final address = _address, text = jsonEncode(path);
    return Isolate.run(() {
      final len = max * max * 4;
      final buf = malloc<Uint8>(len);
      final p = text.toNativeUtf8();
      try {
        final j = _take(
          _thumbnail(Pointer.fromAddress(address), p, max, buf, len),
        );
        final (w, h) = (j['width'] as int, j['height'] as int);
        if (w == 0) return null;
        return Frame(
          Uint8List.fromList(buf.asTypedList(w * h * 4)),
          w,
          h,
          const [],
        );
      } finally {
        malloc.free(buf);
        malloc.free(p);
      }
    });
  }

  /// The live shape at [path] at [ms] for AM's live shape edit mode: `matrix` (a, b, c, d, tx,
  /// ty), `location`, `scale`, `rotation`, `own_scale`, the `outline` in the scene and the
  /// `handles` in layer coordinates. Null for other layers.
  Future<Map<String, dynamic>?> handles(List<int> path, int ms) {
    final address = _address, text = jsonEncode(path);
    return Isolate.run(() {
      final p = text.toNativeUtf8();
      try {
        return _take(_handles(Pointer.fromAddress(address), p, ms))['handles']
            as Map<String, dynamic>?;
      } finally {
        malloc.free(p);
      }
    });
  }

  /// AM's `boundsAtTime` of the layer at [path] at [ms]: `[left, top, right, bottom]` in the
  /// scene holding it. `unit` is set for a layer scaled to nothing: a scale to size it from and
  /// its width and height there, `[sx, sy, w, h]`.
  Future<({List<double> box, List<double>? unit})> bounds(
    List<int> path,
    int ms,
  ) {
    final address = _address, text = jsonEncode(path);
    return Isolate.run(() {
      final p = text.toNativeUtf8();
      try {
        final r = _take(_bounds(Pointer.fromAddress(address), p, ms));
        List<double> list(Object? l) => [
          for (final n in l as List) (n as num).toDouble(),
        ];
        return (
          box: list(r['bounds']),
          unit: r['unit'] == null ? null : list(r['unit']),
        );
      } finally {
        malloc.free(p);
      }
    });
  }

  /// [bounds] of every layer in [paths] on one isolate; null where a layer has none (removed).
  Future<List<List<double>?>> boundsAll(List<List<int>> paths, int ms) {
    final address = _address;
    final texts = [for (final p in paths) jsonEncode(p)];
    return Isolate.run(() {
      final v = Pointer<Void>.fromAddress(address);
      return [
        for (final text in texts)
          () {
            final p = text.toNativeUtf8();
            try {
              return [
                for (final n in _take(_bounds(v, p, ms))['bounds'] as List)
                  (n as num).toDouble(),
              ];
            } catch (_) {
              return null;
            } finally {
              malloc.free(p);
            }
          }(),
      ];
    });
  }

  /// AM's selection outline of the layer at [path] at [ms] (renderSelection): polygons in the
  /// scene holding it and the location dot; both empty outside its span.
  Future<({List<List<ui.Offset>> polys, ui.Offset? dot})> selection(
    List<int> path,
    int ms,
  ) {
    final address = _address, text = jsonEncode(path);
    return Isolate.run(() {
      final p = text.toNativeUtf8();
      try {
        final j = _take(_selection(Pointer.fromAddress(address), p, ms));
        ui.Offset pt(Object? v) {
          final l = v as List;
          return ui.Offset((l[0] as num).toDouble(), (l[1] as num).toDouble());
        }

        return (
          polys: [
            for (final poly in j['polys'] as List)
              [for (final v in poly as List) pt(v)],
          ],
          dot: j['dot'] == null ? null : pt(j['dot']),
        );
      } finally {
        malloc.free(p);
      }
    });
  }

  /// Gives the renderer the font file at [path] under [name] (the file name it looks a font
  /// id up by); later frames use it.
  void addFont(String name, String path) {
    final n = name.toNativeUtf8(), p = path.toNativeUtf8();
    try {
      _take(_addFont(Pointer.fromAddress(_address), n, p));
    } finally {
      malloc.free(n);
      malloc.free(p);
    }
  }

  /// AM's view-mode Solo (preview only): [mode] 0 normal, 1 only [ids] shown, 2 [ids] at half
  /// opacity.
  void solo(int mode, List<int> ids) {
    final p = jsonEncode(ids).toNativeUtf8();
    try {
      _take(_solo(Pointer.fromAddress(_address), mode, p));
    } finally {
      malloc.free(p);
    }
  }

  /// AM's camera view button (preview only): look through the camera layer, or, off, through
  /// AM's default camera as the editor does at first. Export always looks through the camera.
  void cameraView(bool on) =>
      _take(_cameraView(Pointer.fromAddress(_address), on ? 1 : 0));

  /// AM's `hitTestAtTime` at point ([x], [y]) of the scene at [parent] (group ids; empty for
  /// the root) at [ms]: ids of the layers there, bottom first.
  Future<List<int>> hits(List<int> parent, double x, double y, int ms) {
    final address = _address, text = jsonEncode(parent);
    return Isolate.run(() {
      final p = text.toNativeUtf8();
      try {
        return List<int>.from(
          _take(_hits(Pointer.fromAddress(address), p, x, y, ms))['hits']
              as List,
        );
      } finally {
        malloc.free(p);
      }
    });
  }

  /// The `am_viewer_open` pointer, for the Android texture the preview draws into.
  int get address => _address;

  /// Draws the frame at [ms] straight into the texture `MainActivity` attached, on a background
  /// isolate; returns what the renderer left out. With [ahead] (playback) it shows the frame the
  /// call before drew and keeps this one for the next, so the GPU never waits idle.
  Future<List<String>> present(int ms, {bool ahead = false}) {
    final address = _address;
    return Isolate.run(
      () => List<String>.from(
        _take(
              _present(Pointer.fromAddress(address), ms, ahead ? 1 : 0),
            )['skipped']
            as List,
      ),
    );
  }

  /// The edits so far: each runs on its own isolate, and two at once would take the
  /// project's lock in either order, so an older value could land last. Null until the first,
  /// as a Viewer built on a background isolate cannot carry a Future back.
  Future<void>? _edits;

  /// Runs [f] after every edit asked for before it.
  Future<T> _inOrder<T>(Future<T> Function() f) {
    final r = (_edits ?? Future<void>.value()).then((_) => f());
    _edits = r.then<void>((_) {}, onError: (Object _) {});
    return r;
  }

  /// Applies one edit (the JSON form of `am_core::model::ops::Op`) as one undo step.
  Future<EditState> apply(Map<String, Object?> op) async {
    final address = _address, text = jsonEncode(op);
    final s = await _inOrder(
      () => Isolate.run(() {
        final p = text.toNativeUtf8();
        try {
          return EditState(_take(_apply(Pointer.fromAddress(address), p)));
        } finally {
          malloc.free(p);
        }
      }),
    );
    durationMs = s.durationMs;
    width = s.width ?? width;
    height = s.height ?? height;
    fphs = s.fphs ?? fphs;
    return s;
  }

  /// Undoes one edit, or redoes one with [redo].
  /// Opens or closes an undo batch: the edits between are one undo step.
  Future<void> batch(bool open) {
    final address = _address;
    return _inOrder(
      () =>
          Isolate.run(() => _take(_batch(Pointer.fromAddress(address), open))),
    );
  }

  Future<EditState> undo({bool redo = false}) async {
    final address = _address;
    final s = await _inOrder(
      () => Isolate.run(
        () => EditState(_take(_undo(Pointer.fromAddress(address), redo))),
      ),
    );
    durationMs = s.durationMs;
    width = s.width ?? width;
    height = s.height ?? height;
    fphs = s.fphs ?? fphs;
    return s;
  }

  /// The project as AM XML.
  Future<String> save() {
    final address = _address;
    return Isolate.run(
      () => _take(_save(Pointer.fromAddress(address)))['xml'] as String,
    );
  }

  /// The layer tree, top layer first, with values at [ms].
  Future<List<Layer>> layers(int ms) {
    final address = _address;
    return Isolate.run(
      () => [
        for (final l
            in _take(_layers(Pointer.fromAddress(address), ms))['layers']
                as List)
          Layer(l as Map<String, dynamic>),
      ],
    );
  }

  /// The layer at [path] as XML, for the `paste` and `paste_style` ops.
  Future<String> copy(List<Object> path) {
    final address = _address;
    final json = jsonEncode(path);
    return Isolate.run(() {
      final p = json.toNativeUtf8();
      try {
        return _take(_copy(Pointer.fromAddress(address), p))['xml'] as String;
      } finally {
        malloc.free(p);
      }
    });
  }

  /// Project settings: `title`, `width`, `height`, `fps` and `background` (`[r, g, b, a]`).
  Future<Map<String, dynamic>> settings() {
    final address = _address;
    return Isolate.run(
      () =>
          _take(_layers(Pointer.fromAddress(address), 0))['scene']
              as Map<String, dynamic>,
    );
  }

  /// Every effect and live shape, by name: `id`, `name`, `category`, `browse` and `params`
  /// (see `effects::catalog` in render/src/effects.rs).
  Future<
    ({List<Map<String, dynamic>> effects, List<Map<String, dynamic>> shapes})
  >
  catalog() {
    final dir = assetsDir;
    return Isolate.run(() {
      final p = dir.toNativeUtf8();
      try {
        final j = _take(_catalog(p));
        return (
          effects: (j['effects'] as List).cast<Map<String, dynamic>>(),
          shapes: (j['shapes'] as List).cast<Map<String, dynamic>>(),
        );
      } finally {
        malloc.free(p);
      }
    });
  }

  /// The live shapes AM's add menu offers, in its order.
  Future<List<MenuShape>> shapes() {
    final address = _address;
    return Isolate.run(
      () => [
        for (final s
            in _take(_shapes(Pointer.fromAddress(address)))['shapes'] as List)
          MenuShape(
            s['id'] as String,
            s['closed'] as bool,
            s['path'] as String,
          ),
      ],
    );
  }

  /// Draws media [uri] from the file at [path].
  void mediaFile(String uri, String path) {
    final u = uri.toNativeUtf8();
    final p = path.toNativeUtf8();
    try {
      _take(_mediaFile(Pointer.fromAddress(_address), u, p));
    } finally {
      malloc.free(u);
      malloc.free(p);
    }
  }

  /// Starts the project's sound from [ms] on a background isolate, since it waits for any frame
  /// being rendered.
  Future<void> play(int ms) {
    final address = _address;
    return Isolate.run(() => _take(_play(Pointer.fromAddress(address), ms)));
  }

  /// Where the sound is on the timeline, or null when nothing plays and the caller keeps time.
  int? get playMs {
    final ms = _playMs(Pointer.fromAddress(_address));
    return ms < 0 ? null : ms;
  }

  void stop() => _stop(Pointer.fromAddress(_address));

  /// Writes the project to [path] as [options] ask (render/src/export.rs `Options`: `kind`
  /// video, gif or images, `short`, `rate`, `hevc`, `quality`, `jpeg`, `start_ms`, `end_ms`), on a
  /// background isolate. Throws [RenderFailure] (`cancelled` after [cancelExport]).
  Future<void> export(String path, Map<String, Object?> options) {
    final address = _address;
    final json = jsonEncode(options);
    return Isolate.run(() {
      final p = path.toNativeUtf8();
      final o = json.toNativeUtf8();
      try {
        _take(_export(Pointer.fromAddress(address), p, o));
      } finally {
        malloc.free(p);
        malloc.free(o);
      }
    });
  }

  /// AM's size estimate for [export] with [options], and what it would use: `bytes`,
  /// `video_bitrate`, `width`, `height` and `fphs`.
  Map<String, dynamic> exportEstimate(Map<String, Object?> options) {
    final o = jsonEncode(options).toNativeUtf8();
    try {
      return _take(_exportEstimate(Pointer.fromAddress(_address), o));
    } finally {
      malloc.free(o);
    }
  }

  /// Frames written and frames in all, of the running export.
  (int, int) get exportProgress {
    final j = _take(_exportProgress(Pointer.fromAddress(_address)));
    return (j['done'] as int, j['total'] as int);
  }

  /// The running export's last frame, at most 256 px on its longer side (straight RGBA, so
  /// premultiplied too: it is opaque); null before the first.
  Frame? get exportFrame {
    const len = 256 * 256 * 4;
    final buf = malloc<Uint8>(len);
    try {
      final j = _take(_exportFrame(Pointer.fromAddress(_address), buf, len));
      final (w, h) = (j['width'] as int, j['height'] as int);
      if (w == 0 || h == 0) return null;
      return Frame(
        Uint8List.fromList(buf.asTypedList(w * h * 4)),
        w,
        h,
        const [],
      );
    } finally {
      malloc.free(buf);
    }
  }

  void cancelExport() => _exportCancel(Pointer.fromAddress(_address));

  void close() => _close(Pointer.fromAddress(_address));
}

/// Unpacks the AM project package [package] on a background isolate: its media go into
/// [mediaDir], and each of its project XMLs is returned, in the package's order.
Future<List<Uint8List>> unpackPackage(String package, String mediaDir) =>
    Isolate.run(() {
      final p = package.toNativeUtf8();
      final m = mediaDir.toNativeUtf8();
      try {
        return [
          for (final j in _take(_unpack(p, m))['projects'] as List)
            utf8.encode((j as Map)['xml'] as String),
        ];
      } finally {
        malloc.free(p);
        malloc.free(m);
      }
    });

/// Gives the media file [from] a second name [to] without a second copy of its bytes: both
/// become links to one copy in [pool] (render/src/media_store.rs), on a background isolate.
Future<void> linkMedia(String from, String to, String pool) => Isolate.run(() {
  final f = from.toNativeUtf8();
  final t = to.toNativeUtf8();
  final p = pool.toNativeUtf8();
  try {
    _take(_mediaLink(f, t, p));
  } finally {
    malloc.free(f);
    malloc.free(t);
    malloc.free(p);
  }
});

/// A video's display size and length, or a sound's length (size 0), read by the system on a
/// background isolate. Desktop only: Windows has no video_player to read them.
Future<({int width, int height, int? ms})> probeMediaFile(String path) =>
    Isolate.run(() {
      final p = path.toNativeUtf8();
      try {
        final j = _take(_mediaProbe(p));
        return (
          width: j['width'] as int,
          height: j['height'] as int,
          ms: j['ms'] as int?,
        );
      } finally {
        malloc.free(p);
      }
    });

/// Keeps each media file of the projects under [root] once, in [pool], and drops pool files no
/// project uses; the bytes freed.
Future<int> dedupeMedia(String root, String pool) => Isolate.run(() {
  final r = root.toNativeUtf8();
  final p = pool.toNativeUtf8();
  try {
    return _take(_mediaDedupe(r, p))['freed'] as int;
  } finally {
    malloc.free(r);
    malloc.free(p);
  }
});

/// CatsLoveCut's backup (render/src/backup.rs): every file under the folder [from] into the zip [to]
/// when [write], else the zip [from] unpacked into the folder [to]; the file count.
Future<int> backupZip(String from, String to, {required bool write}) =>
    Isolate.run(() {
      final f = from.toNativeUtf8();
      final t = to.toNativeUtf8();
      try {
        return _take(_backup(f, t, write ? 1 : 0))['files'] as int;
      } finally {
        malloc.free(f);
        malloc.free(t);
      }
    });

/// An AM project package (`.amproj`, render/src/package.rs) at [to]: the project [xml] with the
/// media it names from the folder [mediaDir]; the media count.
/// [gallery] maps media file names to their copies in the phone's gallery, which the package's
/// XML names for AM.
Future<int> writePackage(
  String xml,
  String mediaDir,
  String to, {
  Map<String, String> gallery = const {},
}) => Isolate.run(() {
  final x = xml.toNativeUtf8();
  final m = mediaDir.toNativeUtf8();
  final t = to.toNativeUtf8();
  final g = jsonEncode(gallery).toNativeUtf8();
  try {
    return _take(_package(x, m, t, g))['files'] as int;
  } finally {
    malloc.free(x);
    malloc.free(m);
    malloc.free(t);
    malloc.free(g);
  }
});

/// Copies the bundled AM effect and shape XML and text fonts to a folder the renderer can read,
/// once per set of files, and returns that folder.
Future<String> extractAmAssets() =>
    _amAssets ??= _extractAmAssets().onError<Object>((e, s) {
      _amAssets = null; // The next open tries again.
      Error.throwWithStackTrace(e, s);
    });
Future<String>? _amAssets;

Future<String> _extractAmAssets() async {
  const prefix = 'assets/am/';
  final base = await getApplicationSupportDirectory();
  final dir = Directory('${base.path}/am_assets');
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  final keys = manifest
      .listAssets()
      .where(
        (k) =>
            k.startsWith('${prefix}effects/') ||
            k.startsWith('${prefix}shapes/') ||
            k.startsWith('${prefix}fonts/'),
      )
      .toList();
  if (keys.isEmpty) {
    throw RenderFailure(
      'The app was built without Alight Motion assets '
      '(run tools/build_android_core.sh).',
    );
  }
  // The file count alone misses a file whose content changed, such as strings.json.
  final version = keys.contains('${prefix}effects/version.txt')
      ? await rootBundle.loadString('${prefix}effects/version.txt')
      : '';
  final stamp = '${keys.length} ${version.trim()}';
  final marker = File('${dir.path}/.count');
  if (marker.existsSync() && marker.readAsStringSync() == stamp) {
    return dir.path;
  }
  for (final key in keys) {
    final data = await rootBundle.load(key);
    final file = File('${dir.path}/${key.substring(prefix.length)}');
    await file.parent.create(recursive: true);
    // Not flushed: hundreds of flushes take an old hard disk many seconds.
    await file.writeAsBytes(data.buffer.asUint8List());
  }
  await marker.writeAsString(stamp);
  return dir.path;
}
