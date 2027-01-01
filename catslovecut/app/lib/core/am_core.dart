// Dart side of the am_core C ABI (core/src/ffi.rs).
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

DynamicLibrary _open() {
  if (Platform.isAndroid) return DynamicLibrary.open('libam_core.so');
  // In the app's Frameworks folder (tools/build_ios.sh).
  if (Platform.isIOS) return DynamicLibrary.open('@rpath/libam_core.dylib');
  // Host runs (flutter test): the library built by `cargo build --release` in core/.
  final override = Platform.environment['AM_CORE_LIB'];
  if (override != null) return DynamicLibrary.open(override);
  if (Platform.isMacOS) {
    // The app bundle's copy (tools/build_macos.sh), else the cargo build for host test runs.
    final bundled =
        '${File(Platform.resolvedExecutable).parent.parent.path}/Frameworks/libam_core.dylib';
    return DynamicLibrary.open(
      File(bundled).existsSync()
          ? bundled
          : '../core/target/release/libam_core.dylib',
    );
  }
  if (Platform.isWindows) {
    // Beside motive.exe (tools/build_windows.ps1), else the cargo build for host test runs.
    final bundled =
        '${File(Platform.resolvedExecutable).parent.path}\\am_core.dll';
    return DynamicLibrary.open(
      File(bundled).existsSync()
          ? bundled
          : '..\\core\\target\\release\\am_core.dll',
    );
  }
  throw UnsupportedError(
    'am_core is not built for ${Platform.operatingSystem}',
  );
}

final _lib = _open();
final _inspect = _lib
    .lookupFunction<
      Pointer<Utf8> Function(Pointer<Uint8>, Size),
      Pointer<Utf8> Function(Pointer<Uint8>, int)
    >('am_inspect_json');
final _free = _lib
    .lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>(
      'am_string_free',
    );

/// The file could not be read as an Alight Motion XML export.
class InspectFailure implements Exception {
  InspectFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class SceneInfo {
  SceneInfo(Map<String, dynamic> j)
    : title = j['title'],
      width = j['width'],
      height = j['height'],
      fps = j['fps'],
      totalTime = j['total_time'],
      amver = j['amver'],
      amplatform = j['amplatform'],
      type = j['type'],
      templateLink = j['template_link'];

  // Values as written in the file; meanings beyond these names are not assumed.
  final String? title, width, height, fps, totalTime, amver, amplatform;

  /// `element` or `preset` as written; null for a plain project.
  final String? type;

  /// Set on an imported original, which AM lists under Your Templates.
  final String? templateLink;
}

class LayerInfo {
  LayerInfo(Map<String, dynamic> j)
    : kind = j['kind'],
      id = j['id'],
      label = j['label'],
      startTime = j['start_time'],
      endTime = j['end_time'],
      parent = j['parent'],
      groupDepth = j['group_depth'],
      effects = List<String>.from(j['effects']),
      keyframed = List<String>.from(j['keyframed']);

  final String kind;
  final String? id, label, startTime, endTime, parent;
  final int groupDepth;
  final List<String> effects, keyframed;
}

class Inspection {
  Inspection(Map<String, dynamic> j)
    : scene = SceneInfo(j['scene']),
      layers = [for (final l in j['layers']) LayerInfo(l)],
      unknownElements = Map<String, int>.from(j['unknown_elements']);

  final SceneInfo scene;
  final List<LayerInfo> layers;

  /// Element names not seen in our evidence, with counts. Shown, never interpreted.
  final Map<String, int> unknownElements;
}

/// Inspect an export on the calling isolate. Throws [InspectFailure] for unreadable input.
Inspection inspectBytes(Uint8List bytes) {
  final buf = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  try {
    buf.asTypedList(bytes.length).setAll(0, bytes);
    final out = _inspect(buf, bytes.length);
    if (out == nullptr) throw InspectFailure('internal error: no result');
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(out.toDartString()) as Map<String, dynamic>;
    } finally {
      _free(out);
    }
    if (json['ok'] != true) {
      throw InspectFailure(json['error'] as String? ?? 'unknown error');
    }
    return Inspection(json);
  } finally {
    malloc.free(buf);
  }
}

/// [inspectBytes] on a background isolate, so large files do not freeze the UI.
Future<Inspection> inspectInBackground(Uint8List bytes) =>
    Isolate.run(() => inspectBytes(bytes));
