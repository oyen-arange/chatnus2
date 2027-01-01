import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'clc_ai.dart';
import 'clc_theme.dart';
import 'core/am_core.dart';
import 'core/am_render.dart';
import 'core/project_source.dart';
import 'core/project_store.dart';
import 'am_home.dart';
import 'editor_page.dart';
import 'motive_settings.dart'
    show Release, appIndonesian, installErrorLog, loadLanguage, newerRelease;

export 'am_home.dart'
    show
        ProjectsPage,
        Inspector,
        Thumbnailer,
        sizeLabel,
        duplicateTitle,
        retitle,
        setSceneAttr,
        longDate;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  installErrorLog();
  loadLanguage().ignore();
  loadClcTheme().ignore();
  loadAiConfig().ignore();
  runApp(
    MotiveApp(
      source: FilePickerSource(),
      inspector: inspectInBackground,
      store: DiskProjectStore.open(),
      thumbnailer: renderThumbnail,
      updates: newerRelease,
    ),
  );
  clearStaleCache().ignore();
  // Ready before the first project opens; a first launch writes several hundred files.
  extractAmAssets().ignore();
}

/// Leftovers of earlier runs in the cache, none in use at launch: the files the picker copied
/// there, media picked in a template editor that was left, downloads and unpacked packages.
/// Exports stay; they keep their own six days (EditorPage._cachedExport).
Future<void> clearStaleCache() async {
  final cache = await getTemporaryDirectory();
  // A Mac's Caches/<bundle id> does not exist until something makes it; downloads go there.
  await cache.create(recursive: true);
  await FilePicker.clearTemporaryFiles();
  for (final e in cache.listSync()) {
    final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    if (name == 'template-media' ||
        name == 'packages' ||
        name.startsWith('link-')) {
      await e.delete(recursive: true);
    }
  }
}

/// The card picture at AM's thumbnail time (SceneKt.getThumbTime): a third of the latest end
/// among the top-level layers that draw, small enough for a project card.
Future<ui.Image> renderThumbnail(Uint8List bytes, String? mediaDir) async {
  final layers = inspectBytes(bytes).layers;
  final end = [
    for (final l in layers)
      if (l.groupDepth == 0 && l.kind != 'audio')
        int.tryParse(l.endTime ?? '') ?? 0,
  ].fold(0, math.max);
  final v = await Viewer.open(
    bytes,
    await extractAmAssets(),
    mediaDir: mediaDir,
  );
  try {
    // The card shows it at 80 dp, which is 240 px on a 3x screen.
    final k = 240 / math.max(v.width, v.height);
    final frame = await v.render(
      end ~/ 3,
      w: math.max(1, (v.width * k).round()),
      h: math.max(1, (v.height * k).round()),
    );
    return frame.toImage();
  } finally {
    v.close();
  }
}

class MotiveApp extends StatelessWidget {
  const MotiveApp({
    super.key,
    required this.source,
    required this.inspector,
    required this.store,
    this.opener = openEditor,
    this.thumbnailer,
    this.updates,
  });

  final ProjectSource source;
  final Inspector inspector;
  final Future<ProjectStore> store;
  final EditorOpener opener;

  /// Draws project card thumbnails; without one the cards show a plain square.
  final Thumbnailer? thumbnailer;

  /// See [ProjectsPage.updates].
  final Future<Release?> Function()? updates;

  @override
  Widget build(BuildContext context) {
    // The editor is AM's dark edit screen and overrides this theme; home, AI Studio and
    // settings use the saved neon Dark or Light theme. Both switches rebuild every screen.
    return ListenableBuilder(
      listenable: Listenable.merge([appIndonesian, clcThemeMode]),
      builder: (context, _) => MaterialApp(
        title: 'CatsLoveCut',
        debugShowCheckedModeBanner: false,
        // A desk's mouse drags lists the way a finger does, as AM's screens expect.
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          dragDevices: PointerDeviceKind.values.toSet(),
        ),
        theme: clcLightTheme(),
        darkTheme: clcDarkTheme(),
        themeMode: clcThemeMode.value,
        themeAnimationDuration: const Duration(milliseconds: 240),
        themeAnimationCurve: Curves.easeOutCubic,
        builder: (context, child) => Theme(
          data: Theme.of(context),
          child: child ?? const SizedBox.shrink(),
        ),
        // Kept for AM-derived screens that look up the default dark palette.
        home: Builder(
          builder: (context) => ProjectsPage(
            source: source,
            inspector: inspector,
            store: store,
            opener: opener,
            thumbnailer: thumbnailer,
            updates: updates,
          ),
        ),
      ),
    );
  }
}


