// Applies AI plan ops to the real native renderer/core. Skipped when the DLL or the
// extracted assets are not available in this checkout.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/ai_edit_plan.dart';
import 'package:catslovecut/core/am_render.dart';

void main() {
  final envLib = Platform.environment['AM_RENDER_LIB'];
  final builtLib = File(r'..\render\target\release\am_render.dll');
  final hasLib =
      (envLib != null && File(envLib).existsSync()) || builtLib.existsSync();
  final hasAssets = Directory('assets/am').existsSync();
  final skip = hasLib && hasAssets ? false : 'am_render DLL or assets/am missing';

  const sceneXml =
      '<scene width="1080" height="1920" fps="30">'
      '<shape id="1" startTime="0" endTime="3000" s=".rect" fillType="media" fillImage="amproj:a" />'
      '<shape id="2" startTime="3000" endTime="6000" s=".rect" fillType="media" fillImage="amproj:b" />'
      '</scene>';

  // Builds an AiLayerRef list from real core layers.
  List<AiLayerRef> refsOf(List<Layer> layers) {
    final out = <AiLayerRef>[];
    void walk(List<Layer> list) {
      for (final l in list) {
        final fill = l.fill;
        final hasMedia = fill['media'] != null || fill['type'] == 'media';
        final sc = l.props['scale']?.value;
        final op = l.props['opacity']?.value;
        final fc = l.props['fill_color']?.value;
        final tx = l.text;
        out.add(
          AiLayerRef(
            path: List<int>.from(l.path),
            label: l.label,
            kind: l.kind,
            startMs: l.startMs,
            endMs: l.endMs,
            isMedia: l.kind == 'shape' && hasMedia,
            scale: sc != null && sc.length >= 2 ? [sc[0], sc[1]] : const [1.0, 1.0],
            text: tx != null ? (tx['content']?.toString() ?? '') : '',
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
            rotation: 0.0,
            location: const [0.0, 0.0, 0.0],
            speed: 1.0,
            effects: [for (final e in l.effects) e.id],
          ),
        );
        if (l.children.isNotEmpty) walk(l.children);
      }
    }

    walk(layers);
    return out;
  }

  int maxId(List<AiLayerRef> refs) {
    var m = 0;
    for (final r in refs) {
      if (r.path.last > m) m = r.path.last;
    }
    return m;
  }

  AiLayerRef? findById(List<AiLayerRef> refs, int id) {
    for (final r in refs) {
      if (r.path.last == id) return r;
    }
    return null;
  }

  // Opens a viewer with 2 media photo layers and 2 text layers.
  Future<(Viewer, List<AiLayerRef>)> openPrepared() async {
    final v = await Viewer.open(Uint8List.fromList(sceneXml.codeUnits), 'assets/am');
    await v.apply({
      'op': 'add_text',
      'parent': <int>[],
      'start_ms': 0,
      'end_ms': 6000,
      'content': 'Judul Awal',
      'size': 72.0,
      'align': 'center',
      'color': [1.0, 1.0, 1.0, 1.0],
      'font': 'googlefonts?name=Roboto&weight=900',
    });
    await v.apply({
      'op': 'add_text',
      'parent': <int>[],
      'start_ms': 0,
      'end_ms': 6000,
      'content': 'Caption',
      'size': 40.0,
      'align': 'center',
      'color': [1.0, 1.0, 1.0, 1.0],
      'font': 'googlefonts?name=Roboto&weight=400',
    });
    final layers = await v.layers(0);
    return (v, refsOf(layers));
  }

  Future<List<AiLayerRef>> applyHeuristic(Viewer v, String prompt) async {
    final layers = await v.layers(0);
    final refs = refsOf(layers);
    final plan = heuristicPlan(
      prompt,
      refs,
      projectDurationMs: v.durationMs,
      sceneWidth: v.width,
      sceneHeight: v.height,
    );
    expect(plan, isNotNull, reason: 'no plan for: $prompt');
    for (final step in plan!.steps) {
      for (final op in step.ops) {
        await v.apply(op);
      }
    }
    final after = await v.layers(0);
    return refsOf(after);
  }

  test('AI transition ops apply to the real core and verify', () async {
    final v = await Viewer.open(Uint8List.fromList(
      '<scene width="4" height="2" fps="30">'
      '<shape id="1" startTime="0" endTime="3000" s=".rect" />'
      '<shape id="2" startTime="3000" endTime="6000" s=".rect" />'
      '</scene>'.codeUnits,
    ), 'assets/am');
    try {
      final layers = await v.layers(0);
      final refs = [
        for (final l in layers)
          AiLayerRef(
            path: l.path,
            label: l.label,
            kind: l.kind,
            startMs: l.startMs,
            endMs: l.endMs,
            isMedia: true,
            scale: l.props['scale']?.value ?? const [1.0, 1.0],
          ),
      ];
      final plan = buildTransitionPlan(refs, overlapMs: 500);
      for (final step in plan.steps) {
        for (final op in step.ops) {
          await v.apply(op);
        }
      }
      final after = await v.layers(0);
      final a = after.firstWhere((l) => l.path.last == 1);
      final b = after.firstWhere((l) => l.path.last == 2);
      expect(a.endMs, 3500);
      expect(a.endMs > b.startMs, isTrue);
      expect(a.props['opacity']!.keyed, isTrue);
      expect(b.props['opacity']!.keyed, isTrue);
      final keysA = a.props['opacity']!.keys.map((k) => k.value).toList();
      expect(keysA.first, [1.0]);
      expect(keysA.last, [0.0]);
      final keysB = b.props['opacity']!.keys.map((k) => k.value).toList();
      expect(keysB.first, [0.0]);
      expect(keysB.last, [1.0]);
      final frame = await v.render(3250);
      expect(frame.rgba.length, 4 * 2 * 4);
    } finally {
      v.close();
    }
  }, skip: skip);

  test('AI JJ ops apply to the real core', () async {
    final (v, refs) = await openPrepared();
    try {
      final media = refs.where((r) => r.isMedia).toList();
      final maxId0 = maxId(refs);
      final plan = buildJjPlan(
        media,
        projectDurationMs: v.durationMs,
        sceneWidth: v.width,
        sceneHeight: v.height,
        maxLayerId: maxId0,
        prompt: 'buatkan jj',
      );
      for (final step in plan.steps) {
        for (final op in step.ops) {
          await v.apply(op);
        }
      }
      final after = await v.layers(0);
      final texts = after.where((l) => l.kind == 'text').toList();
      // 2 prepared texts + JJ's 3 captions.
      expect(texts.length, 5);
      final p1 = after.firstWhere((l) => l.path.last == 1);
      final p2 = after.firstWhere((l) => l.path.last == 2);
      expect([p1.startMs, p1.endMs], [0, 750]);
      expect([p2.startMs, p2.endMs], [610, 1360]);
      expect(p1.props['opacity']!.keyed, isTrue);
      expect(p2.props['scale']!.keyed, isTrue);
      final frame = await v.render(700);
      expect(frame.rgba.length, 1080 * 1920 * 4);
    } finally {
      v.close();
    }
  }, skip: skip);

  test('JJ with explicit caption adds four texts', () async {
    final (v, refs) = await openPrepared();
    try {
      final media = refs.where((r) => r.isMedia).toList();
      final maxId0 = maxId(refs);
      final plan = buildJjPlan(
        media,
        projectDurationMs: v.durationMs,
        sceneWidth: v.width,
        sceneHeight: v.height,
        maxLayerId: maxId0,
        prompt: 'buatkan jj "Mantap"',
      );
      for (final step in plan.steps) {
        for (final op in step.ops) {
          await v.apply(op);
        }
      }
      final after = await v.layers(0);
      final texts = after.where((l) => l.kind == 'text').toList();
      // 2 prepared texts + JJ's 4 captions.
      expect(texts.length, 6);
      final contents = texts.map((l) => l.text?['content']?.toString()).toList();
      expect(contents, containsAll(['JJ', 'JEDAG JEDUG', 'FAST', 'Mantap']));
    } finally {
      v.close();
    }
  }, skip: skip);

  test('heuristic compound prompts apply to the real core', () async {
    final (v, refs) = await openPrepared();
    try {
      final prompts = <String>[
        'buatkan transisi 2 foto lalu tambahkan judul "Halo" warna kuning ukuran 96 di atas',
        'warnai semua teks merah lalu perbesar 1.2x',
        'perkecil foto 1 jadi 80%',
        'mode foto 1 fit',
        'opacity foto 1 50% lalu tambah opacity foto 1',
      ];
      for (final p in prompts) {
        final after = await applyHeuristic(v, p);
        expect(after, isNotEmpty);
      }
      final after = await v.layers(0);
      final refs = refsOf(after);

      // New title: content, size 96.
      final haloId = refs
          .firstWhere((r) => r.text == 'Halo')
          .path
          .last;
      final halo = findById(refs, haloId);
      expect(halo, isNotNull);
      // The later "perbesar 1.2x" clause also scaled the new title.
      expect(halo!.textSize, closeTo(115.2, 1.0));

      // Text sizes after the 1.2x scale: 86.4 and 48.
      final judul = findById(
        refs,
        refs.firstWhere((r) => r.text == 'Judul Awal').path.last,
      );
      expect(judul, isNotNull);
      expect(judul!.textSize, closeTo(86.4, 1.0));
      final caption = findById(
        refs,
        refs.firstWhere((r) => r.text == 'Caption').path.last,
      );
      expect(caption, isNotNull);
      expect(caption!.textSize, closeTo(48, 0.5));

      // Layer 1: scale 0.8, media mode fit, opacity 0.7.
      final l1 = findById(refs, 1);
      expect(l1, isNotNull);
      expect(l1!.scale[0], closeTo(0.8, 0.001));
      expect(l1.scale[1], closeTo(0.8, 0.001));
      expect(l1.mediaMode, 'fit');
      expect(l1.opacity, closeTo(0.7, 0.001));
    } finally {
      v.close();
    }
  }, skip: skip);
}
