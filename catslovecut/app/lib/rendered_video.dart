// Plays a video file through CatsLoveCut's own renderer, for Windows, where video_player has none.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:video_player/video_player.dart';

import 'core/am_render.dart';
import 'motive_settings.dart' show logError;
import 'new_project.dart' show newProjectXml;

/// A [VideoPlayerController] whose picture is [frame], not a [VideoPlayer]: the file is the only
/// layer of a scene, which the renderer draws and plays as the editor does.
// shortcut: seeking pauses, as in the editor; volume, speed and captions are not supported.
class RenderedVideoController extends VideoPlayerController {
  RenderedVideoController(this.file, {this.assets = extractAmAssets})
    : super.file(file);

  final File file;

  /// Where the renderer's assets are.
  final Future<String> Function() assets;

  final frame = ValueNotifier<ui.Image?>(null);

  static const _fps = 60;
  late final _ticker = Ticker(_tick);
  Viewer? _viewer;
  int _playFrom = 0;
  bool _gone = false;

  /// Calls still running on the viewer, which closes after the last once this is disposed.
  int _calls = 0;

  /// The newest place to draw; frames that fall behind are skipped.
  int? _want;
  bool _drawing = false;

  @override
  Future<void> initialize() async {
    final (:width, :height, :ms) = await probeMediaFile(file.path);
    if (width <= 0 || height <= 0 || ms == null || ms <= 0) {
      throw 'could not read its size and length';
    }
    final xml = newProjectXml(
      title: '',
      width: width,
      height: height,
      fps: _fps,
      background: 'ff000000',
    );
    final v = await Viewer.open(utf8.encode(xml), await assets());
    if (_gone) return v.close();
    _viewer = v;
    await _call((v) {
      v.mediaFile('amproj:video', file.path);
      return v.apply({
        'op': 'add_media',
        'parent': const <int>[],
        'uri': 'amproj:video',
        'filename': 'video',
        'mime': 'video/mp4',
        'width': width,
        'height': height,
        'duration_ms': ms,
        'size': file.lengthSync(),
      });
    });
    if (_gone) return;
    value = value.copyWith(
      duration: Duration(milliseconds: ms),
      size: ui.Size(width.toDouble(), height.toDouble()),
      isInitialized: true,
    );
    _show(0);
  }

  Future<T> _call<T>(Future<T> Function(Viewer v) f) async {
    final v = _viewer!;
    _calls++;
    try {
      return await f(v);
    } finally {
      _calls--;
      if (_gone && _calls == 0) v.close();
    }
  }

  @override
  Future<void> play() async {
    if (_viewer == null || _ticker.isActive) return;
    _playFrom = value.position.inMilliseconds;
    value = value.copyWith(isPlaying: true, isCompleted: false);
    _ticker.start();
    await _call((v) async {
      await v.play(_playFrom);
      // Paused before the sound started: it must not go on alone.
      if (_gone || !_ticker.isActive) v.stop();
    });
  }

  @override
  Future<void> pause() async {
    if (!_ticker.isActive) return;
    _ticker.stop();
    _viewer?.stop();
    value = value.copyWith(isPlaying: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    await pause();
    value = value.copyWith(position: position, isCompleted: false);
    _show(position.inMilliseconds);
  }

  @override
  Future<void> setLooping(bool looping) async =>
      value = value.copyWith(isLooping: looping);

  void _tick(Duration elapsed) {
    // Until the sound starts the ticker keeps the time.
    final ms = _viewer!.playMs ?? _playFrom + elapsed.inMilliseconds;
    final end = value.duration.inMilliseconds;
    if (ms < end) {
      value = value.copyWith(position: Duration(milliseconds: ms));
      _show(ms);
      return;
    }
    pause();
    if (value.isLooping) {
      value = value.copyWith(position: Duration.zero);
      play();
    } else {
      value = value.copyWith(position: value.duration, isCompleted: true);
      _show(end);
    }
  }

  Future<void> _show(int ms) async {
    _want = ms;
    if (_drawing) return;
    _drawing = true;
    try {
      while (_want != null && !_gone) {
        // The scene is empty from its end on, so that shows the last frame.
        final last = value.duration.inMilliseconds - 1000 ~/ _fps - 1;
        final at = math.max(0, math.min(_want!, last));
        _want = null;
        final size = value.size;
        final k = math.min(1.0, 1080 / size.longestSide);
        final f = await _call(
          (v) => v.render(
            at,
            w: math.max(1, (size.width * k).round()),
            h: math.max(1, (size.height * k).round()),
          ),
        );
        final image = await f.toImage();
        if (_gone) return image.dispose();
        final old = frame.value;
        frame.value = image;
        old?.dispose();
      }
    } catch (e) {
      logError('Preview: $e');
    } finally {
      _drawing = false;
    }
  }

  @override
  Future<void> dispose() async {
    if (_gone) return;
    _gone = true;
    _ticker.dispose();
    _viewer?.stop();
    if (_calls == 0) _viewer?.close();
    frame.value?.dispose();
    frame.dispose();
    await super.dispose();
  }
}
