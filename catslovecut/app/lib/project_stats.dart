// CatsLoveCut's Project Stats (not in AM): what a project holds, to see why it is heavy.
import 'dart:io';

import 'package:flutter/material.dart';

import 'am_ui.dart';
import 'core/am_render.dart';

/// Counts over every layer, groups' insides included.
typedef ProjectStats = ({
  int layers,
  int hidden,
  Map<String, int> kinds,
  int effects,
  Map<String, int> effectUse,
  int keyframes,
  List<(Layer, int)> heaviest,
});

ProjectStats projectStats(List<Layer> top) {
  final kinds = <String, int>{}, use = <String, int>{};
  var layers = 0, hidden = 0, effects = 0, keyframes = 0;
  final weight = <(Layer, int)>[];
  void walk(List<Layer> list) {
    for (final l in list) {
      layers++;
      if (l.hidden) hidden++;
      final kind = l.kind != 'audio' && l.fill['type'] == 'media'
          ? 'media'
          : l.kind;
      kinds[kind] = (kinds[kind] ?? 0) + 1;
      final on = l.effects.where((e) => !e.hidden).toList();
      effects += on.length;
      for (final e in on) {
        use[e.id] = (use[e.id] ?? 0) + 1;
      }
      keyframes += l.props.values.fold(0, (n, p) => n + p.keys.length);
      if (on.isNotEmpty) weight.add((l, on.length));
      walk(l.children);
    }
  }

  walk(top);
  weight.sort((a, b) => b.$2.compareTo(a.$2));
  return (
    layers: layers,
    hidden: hidden,
    kinds: kinds,
    effects: effects,
    effectUse: use,
    keyframes: keyframes,
    heaviest: weight.take(3).toList(),
  );
}

/// The files in [mediaDir] and their total size in bytes.
Future<(int, int)> mediaSize(String? mediaDir) async {
  if (mediaDir == null || !Directory(mediaDir).existsSync()) return (0, 0);
  var n = 0, bytes = 0;
  await for (final f in Directory(mediaDir).list(recursive: true)) {
    if (f is File) {
      n++;
      bytes += await f.length();
    }
  }
  return (n, bytes);
}

String _size(int bytes) => bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).toStringAsFixed(0)} KB';

const _kindNames = {
  'shape': 'shapes',
  'media': 'photos and videos',
  'text': 'text',
  'audio': 'audio',
  'group': 'groups',
  'drawing': 'drawings',
  'null': 'null objects',
  'camera': 'cameras',
};

Future<void> showProjectStats(
  BuildContext context, {
  required List<Layer> layers,
  required String Function(String effectId) effectName,
  required String? mediaDir,
  required int lengthMs,
  required int width,
  required int height,
  required int fps,
}) async {
  final s = projectStats(layers);
  final (files, bytes) = await mediaSize(mediaDir);
  if (!context.mounted) return;
  const head = TextStyle(color: AmColors.w1, fontSize: 15);
  const body = TextStyle(color: AmColors.w1, fontSize: 13, height: 1.5);
  final top = s.effectUse.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  String kinds() => [
    for (final e
        in s.kinds.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
      '${e.value} ${_kindNames[e.key] ?? e.key}',
  ].join(', ');
  final secs = lengthMs / 1000;
  await showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      backgroundColor: AmColors.s8,
      title: const Text('Project Stats', style: TextStyle(color: AmColors.w1)),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${secs.toStringAsFixed(1)} s, $width x $height, $fps fps',
              style: body,
            ),
            const SizedBox(height: 10),
            Text(s.layers == 1 ? '1 layer' : '${s.layers} layers', style: head),
            if (s.layers > 0) Text(kinds(), style: body),
            if (s.hidden > 0) Text('${s.hidden} hidden', style: body),
            const SizedBox(height: 10),
            Text(
              '${s.effects == 1 ? '1 effect' : '${s.effects} effects'}, '
              '${s.keyframes == 1 ? '1 keyframe' : '${s.keyframes} keyframes'}',
              style: head,
            ),
            for (final e in top.take(5))
              Text('${e.value} x ${effectName(e.key)}', style: body),
            if (s.heaviest.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('Most effects', style: head),
              for (final (l, n) in s.heaviest)
                Text(
                  '${l.label.isEmpty ? '(Unnamed Layer)' : l.label}: $n',
                  style: body,
                ),
            ],
            const SizedBox(height: 10),
            Text('Media', style: head),
            Text(
              files == 0
                  ? 'No media files'
                  : '$files ${files == 1 ? 'file' : 'files'}, ${_size(bytes)}',
              style: body,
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
}
