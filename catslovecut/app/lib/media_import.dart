// Picking an image, video or sound for the add menu, and reading its size and length.
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'package:file_picker/file_picker.dart';
import 'package:video_player/video_player.dart';

import 'core/am_render.dart' show probeMediaFile;

/// Lets the user pick an image or video, or a sound when [sound]; null if they cancel.
typedef MediaPicker =
    Future<({String name, Stream<List<int>> data})?> Function(bool sound);

Future<({String name, Stream<List<int>> data})?> pickMedia(bool sound) async {
  final f = await FilePicker.pickFile(
    type: sound ? FileType.audio : FileType.media,
  );
  return f == null ? null : (name: f.name, data: f.xFile.openRead());
}

/// The MIME type AM lists for a file name, or null for one it cannot use.
String? mediaMime(String name) => switch (name.split('.').last.toLowerCase()) {
  'jpg' || 'jpeg' => 'image/jpeg',
  'png' => 'image/png',
  'webp' => 'image/webp',
  'gif' => 'image/gif',
  'bmp' => 'image/bmp',
  'mp4' || 'm4v' => 'video/mp4',
  'mov' => 'video/quicktime',
  'webm' => 'video/webm',
  'mkv' => 'video/x-matroska',
  '3gp' => 'video/3gpp',
  'mp3' => 'audio/mpeg',
  'm4a' || 'aac' => 'audio/mp4',
  'wav' => 'audio/wav',
  'ogg' || 'opus' => 'audio/ogg',
  'flac' => 'audio/flac',
  _ => null,
};

/// An image's size, or a video's size and length, or a sound's length (size 0).
Future<({int width, int height, int? ms})> probeMedia(
  String path,
  String mime,
) async {
  if (mime.startsWith('image/')) {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    final d = await ui.ImageDescriptor.encoded(buffer);
    final size = (width: d.width, height: d.height, ms: null);
    d.dispose();
    buffer.dispose();
    return size;
  }
  if (Platform.isWindows) return probeMediaFile(path);
  final p = VideoPlayerController.file(File(path));
  try {
    await p.initialize();
    final v = p.value;
    return (
      width: v.size.width.round(),
      height: v.size.height.round(),
      ms: v.duration.inMilliseconds,
    );
  } finally {
    await p.dispose();
  }
}

/// A photo, video or sound in the phone's MediaStore, for the add popup's mini browser.
typedef DeviceMedia = ({
  String uri,
  String name,
  String mime,
  int width,
  int height,
  int ms,
});

const _channel = MethodChannel('motive/media');

/// The phone's photos and videos, or sounds when [audio], newest first (gLa/kU0). On a desk,
/// the files in the user's standard folders instead ([listDeskMedia]); empty on iOS. Throws
/// when media access is refused.
Future<List<DeviceMedia>> listDeviceMedia({required bool audio}) async {
  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    // Widget tests must not read (or ask macOS for) the user's real folders.
    if (home == null || Platform.environment.containsKey('FLUTTER_TEST')) {
      return const [];
    }
    return Isolate.run(() => listDeskMedia(home, audio: audio));
  }
  if (!Platform.isAndroid) return const [];
  final list = await _channel.invokeListMethod<Map<Object?, Object?>>(
    'listMedia',
    {'audio': audio},
  );
  return [
    for (final m in list ?? const <Map<Object?, Object?>>[])
      (
        uri: m['uri']! as String,
        name: m['name']! as String,
        mime: m['mime'] as String? ?? '',
        width: m['width'] as int? ?? 0,
        height: m['height'] as int? ?? 0,
        ms: (m['duration'] as int?) ?? 0,
      ),
  ];
}

/// A desk's stand-in for the phone's MediaStore: the usable files under [home]'s Pictures,
/// Movies or Videos and Downloads, or Music and Downloads when [audio], newest first. Hidden
/// folders and packages (a Photos library) are skipped. [DeviceMedia.uri] is the file's path;
/// size and length are 0, read on import.
// shortcut: at most 4 folders deep and 500 files, so a huge Downloads stays quick; index in the
// background if users keep more there.
final _package = RegExp(
  r'\.(photoslibrary|aplibrary|imovielibrary|fcpbundle|musiclibrary|tvlibrary|app|bundle)$',
);

List<DeviceMedia> listDeskMedia(String home, {required bool audio}) {
  final sep = Platform.pathSeparator;
  final found = <(File, DateTime, String)>[];
  void walk(Directory d, int depth) {
    final List<FileSystemEntity> items;
    try {
      items = d.listSync(followLinks: false);
    } on FileSystemException {
      return; // a folder the user has not let CatsLoveCut read
    }
    for (final e in items) {
      final name = e.path.split(sep).last;
      if (name.startsWith('.')) continue;
      if (e is Directory) {
        if (depth < 4 && !_package.hasMatch(name)) walk(e, depth + 1);
      } else if (e is File) {
        final mime = mediaMime(name);
        if (mime == null || mime.startsWith('audio/') != audio) continue;
        try {
          found.add((e, e.lastModifiedSync(), mime));
        } on FileSystemException {
          continue;
        }
      }
    }
  }

  final folders = audio
      ? ['Music', 'Downloads']
      : ['Pictures', 'Movies', 'Videos', 'Downloads'];
  for (final f in folders) {
    walk(Directory('$home$sep$f'), 0);
  }
  found.sort((a, b) => b.$2.compareTo(a.$2));
  return [
    for (final (f, _, mime) in found.take(500))
      (
        uri: f.path,
        name: f.path.split(sep).last,
        mime: mime,
        width: 0,
        height: 0,
        ms: 0,
      ),
  ];
}

/// A JPEG thumbnail of [uri] about [size] px, or null when the phone gives none.
Future<Uint8List?> deviceThumb(String uri, {int size = 240}) =>
    Platform.isAndroid
    ? _channel.invokeMethod<Uint8List>('thumb', {'uri': uri, 'size': size})
    : Future.value();

/// Copies MediaStore item [uri] to [path], natively; on a desk [uri] is a file path.
Future<void> copyDeviceMedia(String uri, String path) => Platform.isAndroid
    ? _channel.invokeMethod<void>('copyUri', {'uri': uri, 'path': path})
    : File(uri).copy(path);

/// Plays [uri] as the audio tab's preview, replacing any; null stops it.
Future<void> previewDeviceAudio(String? uri) async {
  if (Platform.isAndroid) {
    await _channel.invokeMethod<bool>('previewAudio', {'uri': uri});
  }
}
