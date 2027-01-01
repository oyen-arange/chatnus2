import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/ai_edit_plan.dart';

const _allowedFields = <String, Set<String>>{
  'set_timing': {'op', 'path', 'start_ms', 'end_ms'},
  'set_keyed': {'op', 'path', 'prop', 'keyed', 'at'},
  'set_value': {'op', 'path', 'prop', 'value', 'at'},
  'add_text': {
    'op',
    'parent',
    'content',
    'size',
    'align',
    'color',
    'start_ms',
    'end_ms',
    'font',
  },
  'set_text': {'op', 'path', 'content', 'size', 'align', 'font'},
  'add_effect': {'op', 'path', 'id', 'params'},
  'set_effect': {'op', 'path', 'index', 'hidden', 'params'},
  'remove_effect': {'op', 'path', 'index'},
  'set_label': {'op', 'path', 'label'},
  'set_hidden': {'op', 'path', 'hidden'},
  'duplicate': {'op', 'path'},
  'remove': {'op', 'path'},
  'set_speed': {'op', 'path', 'speed', 'from'},
  'set_scene': {'op', 'title', 'width', 'height', 'fps', 'background'},
  'set_media_fill': {
    'op',
    'path',
    'mode',
    'uri',
    'filename',
    'mime',
    'width',
    'height',
    'duration_ms',
    'size',
    'in_ms',
    'out_ms',
  },
  'move': {'op', 'path', 'index'},
  'translate': {'op', 'path', 'by'},
  'scale_by': {'op', 'path', 'by'},
};

/// Guards against the class of bug where an op carries an unknown field name.
void expectValidOps(Iterable<Map<String, Object?>> ops) {
  for (final op in ops) {
    final name = op['op'];
    expect(name, isA<String>());
    final allowed = _allowedFields[name];
    expect(allowed, isNotNull, reason: 'unknown op $name');
    for (final key in op.keys) {
      expect(
        allowed!.contains(key),
        isTrue,
        reason: 'op $name has unknown field "$key"',
      );
    }
    switch (name) {
      case 'set_timing':
        expect(op['path'], isA<List>());
        expect(op['start_ms'], isA<int>());
        expect(op['end_ms'], isA<int>());
        expect((op['end_ms'] as int) > (op['start_ms'] as int), isTrue);
      case 'set_keyed':
        expect(op['path'], isA<List>());
        expect(op['prop'], isA<String>());
        expect(op['keyed'], isA<bool>());
        expect(op['at'], isA<double>());
      case 'set_value':
        expect(op['path'], isA<List>());
        expect(op['prop'], isA<String>());
        expect(op['value'], isA<List>());
        for (final v in op['value'] as List) {
          expect(v, isA<num>());
        }
        expect(op['at'], isA<double>());
      case 'add_text':
        expect(op['content'], isA<String>());
        expect(op['size'], isA<double>());
        expect(['left', 'center', 'right'], contains(op['align']));
        expect((op['color'] as List).length, 4);
        for (final c in op['color'] as List) {
          expect(c, isA<num>());
          expect((c as num) >= 0 && c <= 1, isTrue);
        }
        expect(op['font'], startsWith('googlefonts?name='));
        expect(op['start_ms'], isA<int>());
        expect(op['end_ms'], isA<int>());
      case 'set_text':
        expect(op['path'], isA<List>());
        if (op['content'] != null) expect(op['content'], isA<String>());
        if (op['size'] != null) {
          expect((op['size'] as num), greaterThan(0));
        }
        if (op['align'] != null) {
          expect(['left', 'center', 'right'], contains(op['align']));
        }
        if (op['font'] != null) expect(op['font'], isA<String>());
      case 'add_effect':
        expect(op['path'], isA<List>());
        expect(op['id'], isA<String>());
        expect((op['id'] as String).isNotEmpty, isTrue);
        expect(op['params'], isA<List>());
        for (final p in op['params'] as List) {
          expect(p, isA<Map<String, Object?>>());
          expect((p as Map).keys,
              unorderedEquals(const ['name', 'kind', 'value']));
        }
      case 'set_effect':
        expect(op['path'], isA<List>());
        expect(op['index'], isA<int>());
        expect(op['index'], greaterThanOrEqualTo(0));
        if (op['hidden'] != null) expect(op['hidden'], isA<bool>());
        expect(op['params'], isA<List>());
      case 'remove_effect':
        expect(op['path'], isA<List>());
        expect(op['index'], isA<int>());
        expect(op['index'], greaterThanOrEqualTo(0));
      case 'set_label':
        expect(op['path'], isA<List>());
        expect(op['label'], isA<String>());
      case 'set_hidden':
        expect(op['path'], isA<List>());
        expect(op['hidden'], isA<bool>());
      case 'duplicate':
        expect(op['path'], isA<List>());
      case 'remove':
        expect(op['path'], isA<List>());
      case 'set_speed':
        expect(op['path'], isA<List>());
        expect((op['speed'] as num), greaterThan(0));
        final from = op['from'] as List;
        expect(from.length, 2);
        expect(from[0], isA<num>());
        expect(from[1], isA<int>());
      case 'set_scene':
        if (op['title'] != null) expect(op['title'], isA<String>());
        if (op['width'] != null) expect(op['width'], isA<int>());
        if (op['height'] != null) expect(op['height'], isA<int>());
        if (op['fps'] != null) expect(op['fps'], isA<num>());
        if (op['background'] != null) {
          final b = op['background'] as List;
          expect(b.length, 4);
          for (final v in b) {
            expect(v, isA<num>());
          }
        }
      case 'set_media_fill':
        expect(op['path'], isA<List>());
        if (op['mode'] != null) {
          expect(['fit', 'fill', 'stretch'], contains(op['mode']));
        }
      case 'move':
        expect(op['path'], isA<List>());
        expect(op['index'], isA<int>());
        expect(op['index'], greaterThanOrEqualTo(0));
      case 'translate':
        expect(op['path'], isA<List>());
        final by = op['by'] as List;
        expect(by.length, greaterThanOrEqualTo(2));
        for (final v in by) {
          expect(v, isA<num>());
        }
      case 'scale_by':
        expect(op['path'], isA<List>());
        final by = op['by'] as List;
        expect(by.length, 2);
        for (final v in by) {
          expect(v, isA<num>());
        }
    }
  }
}

const _p1 = AiLayerRef(
  path: [1],
  label: 'foto 1',
  kind: 'shape',
  startMs: 0,
  endMs: 3000,
  isMedia: true,
);

const _p2 = AiLayerRef(
  path: [2],
  label: 'foto 2',
  kind: 'shape',
  startMs: 3000,
  endMs: 6000,
  isMedia: true,
);

const _t1 = AiLayerRef(
  path: [3],
  label: '',
  kind: 'text',
  startMs: 0,
  endMs: 6000,
  isMedia: false,
  text: 'Judul Awal',
  textSize: 72,
  textAlign: 'center',
  textFont: 'googlefonts?name=Roboto&weight=900',
);

const _t2 = AiLayerRef(
  path: [4],
  label: '',
  kind: 'text',
  startMs: 0,
  endMs: 6000,
  isMedia: false,
  text: 'Caption',
  textSize: 40,
  textAlign: 'center',
  textFont: 'googlefonts?name=Roboto&weight=400',
);

const refs = [_p1, _p2, _t1, _t2];

List<Map<String, Object?>> opsOf(AiPlan plan) => [
  for (final s in plan.steps)
    for (final o in s.ops)
      o,
];

/// Plans [prompt] and fails the test when the planner returns null.
AiPlan p(String prompt, List<AiLayerRef> l) {
  final r = heuristicPlan(prompt, l, projectDurationMs: 6000);
  if (r == null) {
    fail('plan null for: $prompt');
  }
  return r;
}

void main() {
  test('transition on two touching photos overlaps and crossfades them', () {
    final plan = buildTransitionPlan([_p1, _p2], overlapMs: 500);
    expect(plan.hasEdits, isTrue);
    expect(plan.verifyA, [1]);
    expect(plan.verifyB, [2]);
    expect(plan.previewAtMs, 3250);
    expect(plan.steps.length, 2);

    final timing = plan.steps.first.ops;
    expectValidOps(timing);
    expect(timing.single, {
      'op': 'set_timing',
      'path': [1],
      'start_ms': 0,
      'end_ms': 3500,
    });

    final fx = plan.steps.last.ops;
    expectValidOps(fx);
    final aOps = fx.where((o) => (o['path'] as List).last == 1).toList();
    final bOps = fx.where((o) => (o['path'] as List).last == 2).toList();
    expect(aOps.where((o) => o['op'] == 'set_value').length, 3);
    expect(bOps.where((o) => o['op'] == 'set_value').length, 3);
    final aKeys = aOps
        .where((o) => o['op'] == 'set_value')
        .map((o) => o['at'] as double)
        .toList();
    expect(aKeys.first, 0.0);
    expect(aKeys.last, 1.0);
    final aValues = aOps
        .where((o) => o['op'] == 'set_value')
        .map((o) => o['value'])
        .toList();
    expect(aValues.first, [1.0]);
    expect(aValues.last, [0.0]);
    final bValues = bOps
        .where((o) => o['op'] == 'set_value')
        .map((o) => o['value'])
        .toList();
    expect(bValues.first, [0.0]);
    expect(bValues.last, [1.0]);
  });

  test('transition closes a gap by extending the first photo', () {
    const a = AiLayerRef(
      path: [1],
      label: 'a',
      kind: 'shape',
      startMs: 0,
      endMs: 2000,
      isMedia: true,
    );
    const b = AiLayerRef(
      path: [2],
      label: 'b',
      kind: 'shape',
      startMs: 3500,
      endMs: 5500,
      isMedia: true,
    );
    final plan = buildTransitionPlan([a, b], overlapMs: 500);
    expectValidOps(plan.steps.expand((s) => s.ops));
    final timing = plan.steps.first.ops.single;
    expect(timing['op'], 'set_timing');
    expect(timing['start_ms'], 0);
    expect(timing['end_ms'], 4000);
    expect(plan.previewAtMs, 3750);
  });

  test('transition handles photos that already overlap', () {
    const a = AiLayerRef(
      path: [1],
      label: 'a',
      kind: 'shape',
      startMs: 0,
      endMs: 3200,
      isMedia: true,
    );
    const b = AiLayerRef(
      path: [2],
      label: 'b',
      kind: 'shape',
      startMs: 3000,
      endMs: 6000,
      isMedia: true,
    );
    final plan = buildTransitionPlan([a, b], overlapMs: 500);
    expect(plan.steps.length, 1);
    expect(plan.steps.single.ops.every((o) => o['op'] != 'set_timing'), isTrue);
    expectValidOps(plan.steps.single.ops);
    expect(plan.previewAtMs, 3100);
  });

  test('transition picks the selected photo and its neighbour', () {
    const a = AiLayerRef(
      path: [1],
      label: 'a',
      kind: 'shape',
      startMs: 0,
      endMs: 1000,
      isMedia: true,
    );
    const b = AiLayerRef(
      path: [2],
      label: 'b',
      kind: 'shape',
      startMs: 1000,
      endMs: 2000,
      isMedia: true,
    );
    const c = AiLayerRef(
      path: [3],
      label: 'c',
      kind: 'shape',
      startMs: 2000,
      endMs: 3000,
      isMedia: true,
    );
    final plan = buildTransitionPlan([a, b, c], selectedPath: [2]);
    expect(plan.verifyA, [2]);
    expect(plan.verifyB, [3]);
  });

  test('transition needs at least two media layers', () {
    final plan = buildTransitionPlan([_p1]);
    expect(plan.hasEdits, isFalse);
    expect(plan.summary, contains('minimal 2'));
  });

  test('heuristic understands transition, jj, title and rejects chatter', () {
    final transition = heuristicPlan(
      'buatkan transisi dari 2 foto',
      [_p1, _p2],
      projectDurationMs: 6000,
    );
    expect(transition, isNotNull);
    expect(transition!.verifyA, [1]);
    expect(transition.verifyB, [2]);

    final jj = heuristicPlan(
      'buatkan jj jedag jedug',
      [_p1, _p2],
      projectDurationMs: 6000,
    );
    expect(jj, isNotNull);
    expect(jj!.steps.length, 3);
    expectValidOps(jj.steps.expand((s) => s.ops));
    final timing = jj.steps.first.ops;
    expect(timing.length, 2);
    expect(timing[0]['path'], [1]);
    expect(timing[0]['start_ms'], 0);
    expect(timing[0]['end_ms'], 750);
    expect(timing[1]['start_ms'], 610);
    expect(timing[1]['end_ms'], 1360);
    final texts = jj.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'add_text')
        .toList();
    expect(texts.map((o) => o['content']), containsAll(['JJ', 'JEDAG JEDUG']));
    expect(texts.first['content'], 'JJ');
    final locs = jj.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'set_value' && o['prop'] == 'location')
        .toList();
    expect(locs.length, texts.length);

    final title = heuristicPlan(
      'tambahkan judul "Halo Dunia"',
      [_p1, _p2],
      projectDurationMs: 6000,
    );
    expect(title, isNotNull);
    expect(title!.steps.single.ops.single['op'], 'add_text');
    expect(title.steps.single.ops.single['content'], 'Halo Dunia');

    expect(
      heuristicPlan('apa kabar hari ini', [_p1, _p2], projectDurationMs: 6000),
      isNull,
    );
  });

  test('jj does not add the command as an extra caption', () {
    final base = p('buatkan jj', [_p1, _p2]);
    final texts = base.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'add_text')
        .toList();
    expect(texts.map((o) => o['content']), ['JJ', 'JEDAG JEDUG', 'FAST']);

    final quoted = p('buatkan jj "Mantap"', [_p1, _p2]);
    final qtexts = quoted.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'add_text')
        .toList();
    expect(qtexts.map((o) => o['content']), contains('Mantap'));
    expect(qtexts.map((o) => o['content']).last, 'Mantap');

    final withPhrase = p('buatkan jj dengan teks "Mantap"', [_p1, _p2]);
    final ptexts = withPhrase.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'add_text')
        .toList();
    expect(ptexts.map((o) => o['content']), contains('Mantap'));
  });

  test('ordinal references target the right layer', () {
    final perkecil = p('perkecil foto 1 jadi 80%', refs);
    expect(perkecil.targets, [[1]]);
    expectValidOps(opsOf(perkecil));
    expect(
      opsOf(perkecil).any(
        (o) => o['op'] == 'scale_by' && (o['path'] as List).last == 1 && (o['by'] as List).last == 0.8,
      ),
      isTrue,
    );

    final besar = p('perbesar foto 1 1.5x', refs);
    expect(
      opsOf(besar).any(
        (o) => o['op'] == 'scale_by' && (o['path'] as List).last == 1 && (o['by'] as List).last == 1.5,
      ),
      isTrue,
    );

    final moveBack = p('pindah foto 1 ke belakang', refs);
    expect(moveBack.targets, [[1]]);
    expect(
      opsOf(moveBack).any((o) => o['op'] == 'move' && (o['path'] as List).last == 1),
      isTrue,
    );

    final zoom1 = p('zoom in foto 1', refs);
    expect(zoom1.targets, [[1]]);
    for (final o in opsOf(zoom1)) {
      expect((o['path'] as List).last, 1);
    }

    final burns2 = p('ken burns foto 2', refs);
    expect(burns2.targets, [[2]]);
    for (final o in opsOf(burns2)) {
      expect((o['path'] as List).last, 2);
    }

    final fit1 = p('mode foto 1 fit', refs);
    expect(fit1.targets, [[1]]);
    expect(
      opsOf(fit1).any((o) => o['op'] == 'set_media_fill' && (o['path'] as List).last == 1),
      isTrue,
    );

    final hide1 = p('sembunyikan foto 1', refs);
    expect(hide1.targets, [[1]]);
    expect(
      opsOf(hide1).any((o) => o['op'] == 'set_hidden' && (o['path'] as List).last == 1 && o['hidden'] == true),
      isTrue,
    );

    final dur1 = p('atur durasi foto 1 jadi 2 detik', refs);
    expect(dur1.targets, [[1]]);
    expect(
      opsOf(dur1).any(
        (o) => o['op'] == 'set_timing' && (o['path'] as List).last == 1,
      ),
      isTrue,
    );

    final speed2 = p('percepat foto 2 2x', refs);
    expect(speed2.targets, [[2]]);
    expect(
      opsOf(speed2).any((o) => o['op'] == 'set_speed' && (o['path'] as List).last == 2),
      isTrue,
    );

    final blur1 = p('kasih blur ke foto 1', refs);
    expect(blur1.targets, [[1]]);
    expect(
      opsOf(blur1).any((o) => o['op'] == 'add_effect' && (o['path'] as List).last == 1),
      isTrue,
    );

    final opacity1 = p(
      'tambah opacity foto 1',
      [_p1.copyWith(opacity: 0.5), _p2, _t1, _t2],
    );
    expect(opacity1.targets, [[1]]);
    expect(
      opsOf(opacity1).any(
        (o) =>
            o['op'] == 'set_value' &&
            (o['path'] as List).last == 1 &&
            (o['prop'] as String) == 'opacity' &&
            (o['value'] as List).first == 0.7,
      ),
      isTrue,
    );

    // Ordinal numbers after a text noun that are values are not targets.
    final sizeText = p('ukuran teks 50', refs);
    expect(
      opsOf(sizeText).any(
        (o) => o['op'] == 'set_text' && (o['path'] as List).last == 4 && (o['size'] as num) == 50,
      ),
      isTrue,
    );
  });

  test('percent after jadi names the result size', () {
    final perkecil = p('perkecil teks 1 jadi 50%', refs);
    expect(
      opsOf(perkecil).any(
        (o) => o['op'] == 'set_text' && (o['path'] as List).last == 3 && (o['size'] as num).round() == 36,
      ),
      isTrue,
    );

    final foto = p('perkecil foto 1 jadi 80%', refs);
    expect(
      opsOf(foto).any(
        (o) => o['op'] == 'scale_by' && (o['path'] as List).last == 1 && (o['by'] as List).last == 0.8,
      ),
      isTrue,
    );
  });

  test('missing named layer is reported, not silently edited', () {
    final p1 = heuristicPlan(
      'hapus layer 5',
      refs,
      projectDurationMs: 6000,
    );
    expect(p1, isNotNull);
    expect(p1!.hasEdits, isFalse);
    expect(p1.summary, contains('Layer 5 tidak ditemukan'));

    final q = heuristicPlan(
      'perbesar foto 5',
      refs,
      projectDurationMs: 6000,
    );
    expect(q, isNotNull);
    expect(q!.hasEdits, isFalse);
    expect(q.summary, contains('tidak ditemukan'));

  });

  test('compound prompts plan clauses in order with follow-up', () {
    final plan = p('warnai semua teks merah lalu perbesar 1.2x', refs);
    expect(plan.steps.length, 2);
    expectValidOps(opsOf(plan));
    expect(plan.summary, contains('ukuran 86, 48'));
    expect(
      opsOf(plan).any((o) => o['op'] == 'set_text' && (o['path'] as List).last == 3 && (o['size'] as num).round() == 86),
      isTrue,
    );
    expect(
      opsOf(plan).any((o) => o['op'] == 'set_text' && (o['path'] as List).last == 4 && (o['size'] as num) == 48),
      isTrue,
    );

    final dup = p('duplikat Caption lalu warnai hijau', refs);
    expectValidOps(opsOf(dup));
    expect(
      opsOf(dup).any((o) => o['op'] == 'duplicate' && (o['path'] as List).last == 4),
      isTrue,
    );
    expect(
      opsOf(dup).any((o) => o['op'] == 'set_value' && (o['path'] as List).last == 5),
      isTrue,
    );

    // Follow-up after a previous edit: the second clause targets the
    // layers the previous plan selected/edited.
    final base = p('warnai semua teks merah', refs);
    final up = heuristicPlan(
      'perbesar 1.2x',
      refs,
      focusPaths: base.targets,
      projectDurationMs: 6000,
    );
    expect(up, isNotNull);
    final upPlan = up!;
    expect(
      opsOf(upPlan).any((o) => o['op'] == 'set_text' && (o['path'] as List).last == 3),
      isTrue,
    );
    expect(
      opsOf(upPlan).any((o) => o['op'] == 'set_text' && (o['path'] as List).last == 4),
      isTrue,
    );
  });

  test('style, label, hide and rename ops use exact core fields', () {
    final align = p('rata kanan teks Caption', refs);
    expectValidOps(opsOf(align));
    expect(
      opsOf(align).any((o) => o['op'] == 'set_text' && (o['path'] as List).last == 4 && o['align'] == 'right'),
      isTrue,
    );

    final font = p('ganti font Caption jadi Poppins bold', refs);
    expect(
      opsOf(font).any((o) => o['op'] == 'set_text' && (o['path'] as List).last == 4 && (o['font'] as String).contains('weight=900')),
      isTrue,
    );

    final label = p('ganti nama Caption jadi "Subjudul"', refs);
    expectValidOps(opsOf(label));
    expect(
      opsOf(label).any((o) => o['op'] == 'set_label' && (o['path'] as List).last == 4 && (o['label'] as String) == 'Subjudul'),
      isTrue,
    );

    final hide = p('sembunyikan Caption', refs);
    expect(
      opsOf(hide).any((o) => o['op'] == 'set_hidden' && (o['path'] as List).last == 4 && o['hidden'] == true),
      isTrue,
    );

    final remove = p('hapus Caption', refs);
    expect(
      opsOf(remove).any((o) => o['op'] == 'remove' && (o['path'] as List).last == 4),
      isTrue,
    );

    final dup = p('duplikat Caption', refs);
    expect(
      opsOf(dup).any((o) => o['op'] == 'duplicate' && (o['path'] as List).last == 4),
      isTrue,
    );

    final speed = p('percepat Caption 2x', refs);
    expectValidOps(opsOf(speed));
    expect(
      opsOf(speed).any(
        (o) => o['op'] == 'set_speed' && (o['path'] as List).last == 4 && (o['from'] as List)[0] == 1.0,
      ),
      isTrue,
    );

    final geser = p('geser Caption kanan 50', refs);
    expectValidOps(opsOf(geser));
    expect(
      opsOf(geser).any((o) => o['op'] == 'translate' && (o['path'] as List).last == 4 && (o['by'] as List).first == 50),
      isTrue,
    );

    final bg = p('background hitam', refs);
    expectValidOps(opsOf(bg));
    expect(
      opsOf(bg).any((o) => o['op'] == 'set_scene' && (o['background'] as List).length == 4),
      isTrue,
    );

    final renameProject = p('ganti nama project jadi "Liburan"', refs);
    expect(
      opsOf(renameProject).any((o) => o['op'] == 'set_scene' && (o['title'] as String) == 'Liburan'),
      isTrue,
    );
  });

  test('parses an LLM JSON plan with actions and chat replies', () {
    final raw =
        '```json\n${jsonEncode({'reply': 'Siap!', 'actions': [{'type': 'transition', 'duration_ms': 600}]})}\n```';
    final plan = parseAiJsonPlan(
      raw,
      [_p1, _p2],
      projectDurationMs: 6000,
    );
    expect(plan, isNotNull);
    expect(plan!.hasEdits, isTrue);
    expect(plan.summary, contains('Siap!'));
    expect(plan.summary, contains('Transisi'));
    expect(plan.verifyA, [1]);
    expect(plan.verifyB, [2]);
    expectValidOps(plan.steps.expand((s) => s.ops));

    final chat = parseAiJsonPlan(
      jsonEncode({'reply': 'Halo juga!', 'actions': []}),
      [_p1, _p2],
      projectDurationMs: 6000,
    );
    expect(chat, isNotNull);
    expect(chat!.hasEdits, isFalse);
    expect(chat.summary, 'Halo juga!');

    expect(parseAiJsonPlan('bukan json', [_p1], projectDurationMs: 1000), isNull);
  });

  test('parses LLM JSON actions for text, color, delete, hide, duplicate, rename', () {
    final plan = parseAiJsonPlan(
      jsonEncode({
        'reply': 'Siap!',
        'actions': [
          {
            'type': 'set_text',
            'target': 'Judul Awal',
            'content': 'Selamat Datang',
            'size': 80,
            'align': 'right',
          },
          {'type': 'color', 'target': 'Judul Awal', 'color': '#ff0000'},
          {'type': 'delete', 'ids': [1]},
          {'type': 'hide', 'target': 'Judul Awal'},
          {'type': 'duplicate', 'target': 'Judul Awal'},
          {'type': 'rename', 'target': 'layer', 'ids': [3], 'label': 'Subjudul'},
        ],
      }),
      refs,
      projectDurationMs: 6000,
    );
    expect(plan, isNotNull);
    final p = plan!;
    expectValidOps(p.steps.expand((s) => s.ops));

    final setText = p.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'set_text')
        .toList();
    expect(setText, isNotEmpty);
    expect((setText.first['path'] as List).last, 3);
    expect(setText.first['content'], 'Selamat Datang');
    expect((setText.first['size'] as num), 80.0);
    expect(setText.first['align'], 'right');

    final fill = p.steps
        .expand((s) => s.ops)
        .where((o) => o['op'] == 'set_value' && (o['prop'] as String) == 'fill_color')
        .toList();
    expect(fill, isNotEmpty);
    expect((fill.first['path'] as List).last, 3);
    expect((fill.first['value'] as List).first, 1.0);
    expect((fill.first['value'] as List).last, 1.0);

    expect(
      p.steps.expand((s) => s.ops).any((o) => o['op'] == 'remove' && (o['path'] as List).last == 1),
      isTrue,
    );
    expect(
      p.steps.expand((s) => s.ops).any((o) => o['op'] == 'set_hidden' && (o['path'] as List).last == 3),
      isTrue,
    );
    expect(
      p.steps.expand((s) => s.ops).any((o) => o['op'] == 'duplicate' && (o['path'] as List).last == 3),
      isTrue,
    );
    expect(
      p.steps.expand((s) => s.ops).any((o) => o['op'] == 'set_label' && (o['path'] as List).last == 3),
      isTrue,
    );
  });

  test('parses LLM JSON actions for scale, duration, speed, opacity, z-order, media mode, effect and zoom', () {
    final plan = parseAiJsonPlan(
      jsonEncode({
        'actions': [
          {'type': 'size', 'target': 'foto 1', 'factor': 0.8},
          {'type': 'duration', 'target': 'foto 1', 'duration_ms': 2000},
          {'type': 'speed', 'target': 'foto 1', 'speed': 2},
          {'type': 'opacity', 'target': 'foto 1', 'value': 0.5},
          {'type': 'position', 'target': 'layer', 'ids': [1], 'to': 'back'},
          {'type': 'media_fill', 'target': 'foto 1', 'mode': 'fit'},
          {'type': 'effect', 'target': 'Judul Awal', 'name': 'glow'},
          {'type': 'zoom', 'target': 'foto 1'},
          {'type': 'fade', 'target': 'foto 1', 'mode': 'in'},
        ],
      }),
      refs,
      projectDurationMs: 6000,
    );
    expect(plan, isNotNull);
    final p = plan!;
    final ops = p.steps.expand((s) => s.ops).toList();
    expectValidOps(ops);
    expect(
      ops.any((o) => o['op'] == 'scale_by' && (o['path'] as List).last == 1),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'set_timing' && (o['path'] as List).last == 1),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'set_speed' && (o['path'] as List).last == 1),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'set_value' && (o['prop'] as String) == 'opacity'),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'move' && (o['path'] as List).last == 1),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'set_media_fill' && (o['path'] as List).last == 1 && (o['mode'] as String) == 'fit'),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'add_effect' && (o['path'] as List).last == 3),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'set_keyed' && (o['path'] as List).last == 1),
      isTrue,
    );
    expect(
      ops.any((o) => o['op'] == 'set_value' && (o['prop'] as String) == 'opacity' && (o['path'] as List).last == 1),
      isTrue,
    );
  });

  test('aiPlanPrompt describes the request and the layer list', () {
    final prompt = aiPlanPrompt(
      userPrompt: 'warnai judul Awal jadi merah',
      layers: refs,
      media: [_p1, _p2],
      projectDurationMs: 6000,
    );
    expect(prompt, contains('warnai judul Awal jadi merah'));
    expect(prompt, contains('"actions"'));
    expect(prompt, contains('Judul Awal'));
    expect(prompt, contains('foto 1'));
  });
}
