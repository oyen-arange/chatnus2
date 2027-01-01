// CatsLoveCut AI edit planner.
//
// Pure Dart: turns a user prompt (or an LLM JSON answer) into safe, explicit edit
// operations for the project. Kept free of Flutter/FFI so it can be unit tested and so
// every op uses the exact field names the core accepts.
import 'dart:convert';
import 'dart:math' as math;

/// A layer as the planner sees it (built from the editor's layer snapshot).
class AiLayerRef {
  const AiLayerRef({
    required this.path,
    required this.label,
    required this.kind,
    required this.startMs,
    required this.endMs,
    required this.isMedia,
    this.scale = const [1.0, 1.0],
    this.text = '',
    this.textSize = 0,
    this.textAlign = '',
    this.textFont = '',
    this.hidden = false,
    this.fillType = '',
    this.mediaMode = '',
    this.fillColor = const [1.0, 1.0, 1.0, 1.0],
    this.opacity = 1.0,
    this.rotation = 0.0,
    this.location = const [0.0, 0.0, 0.0],
    this.speed = 1.0,
    this.effects = const [],
    this.selected = false,
  });

  final List<int> path;
  final String label;
  final String kind;
  final int startMs;
  final int endMs;
  final bool isMedia;
  final List<double> scale;
  final String text;
  final double textSize;
  final String textAlign;
  final String textFont;
  final bool hidden;
  final String fillType;
  final String mediaMode;
  final List<double> fillColor;
  final double opacity;
  final double rotation;
  final List<double> location;
  final double speed;
  final List<String> effects;
  final bool selected;

  int get id => path.last;

  bool get isRoot => path.length == 1;

  bool get isText => kind == 'text';

  bool get isVisual =>
      kind != 'audio' && kind != 'null' && kind != 'camera' && kind != 'group';

  int get durationMs => endMs - startMs;

  String get displayName {
    final l = label.trim();
    if (l.isNotEmpty) return l;
    final t = text.trim();
    if (t.isNotEmpty) return t;
    return 'Layer $id';
  }

  AiLayerRef copyWith({
    List<int>? path,
    String? label,
    String? kind,
    int? startMs,
    int? endMs,
    bool? isMedia,
    List<double>? scale,
    String? text,
    double? textSize,
    String? textAlign,
    String? textFont,
    bool? hidden,
    String? fillType,
    String? mediaMode,
    List<double>? fillColor,
    double? opacity,
    double? rotation,
    List<double>? location,
    double? speed,
    List<String>? effects,
    bool? selected,
  }) => AiLayerRef(
    path: path ?? this.path,
    label: label ?? this.label,
    kind: kind ?? this.kind,
    startMs: startMs ?? this.startMs,
    endMs: endMs ?? this.endMs,
    isMedia: isMedia ?? this.isMedia,
    scale: scale ?? this.scale,
    text: text ?? this.text,
    textSize: textSize ?? this.textSize,
    textAlign: textAlign ?? this.textAlign,
    textFont: textFont ?? this.textFont,
    hidden: hidden ?? this.hidden,
    fillType: fillType ?? this.fillType,
    mediaMode: mediaMode ?? this.mediaMode,
    fillColor: fillColor ?? this.fillColor,
    opacity: opacity ?? this.opacity,
    rotation: rotation ?? this.rotation,
    location: location ?? this.location,
    speed: speed ?? this.speed,
    effects: effects ?? this.effects,
    selected: selected ?? this.selected,
  );

  Map<String, Object?> toContext() => {
    'id': id,
    'path': path,
    'label': label,
    'kind': kind,
    'media': isMedia,
    'start_ms': startMs,
    'end_ms': endMs,
    'hidden': hidden,
    'selected': selected,
    if (isText) 'text': text,
    if (isText && textSize > 0) 'text_size': textSize,
    if (isText && textFont.isNotEmpty) 'font': textFont,
    if (mediaMode.isNotEmpty) 'media_mode': mediaMode,
    if (effects.isNotEmpty) 'effects': effects,
    'opacity': opacity,
    'scale': scale,
    'location': location,
    'rotation': rotation,
    'fill_color': fillColor,
    'speed': speed,
  };
}

/// One visible step of an AI edit: a status line and the ops that do it.
class AiPlanStep {
  const AiPlanStep(this.status, this.ops);
  final String status;
  final List<Map<String, Object?>> ops;
}

class AiPlan {
  const AiPlan({
    required this.steps,
    required this.summary,
    this.previewAtMs,
    this.verifyA,
    this.verifyB,
    this.selectPath,
    this.clearSelection = false,
    this.targets = const [],
    this.clearFocus = false,
  });

  final List<AiPlanStep> steps;
  final String summary;
  final int? previewAtMs;

  /// Layers this plan edited; follow-up commands without an explicit target
  /// reuse them (e.g. "warnai semua teks merah" then "perbesar").
  final List<List<int>> targets;

  /// True when the plan deleted layers, so stale follow-up focus is dropped.
  final bool clearFocus;

  /// For transition plans: the two layer paths the editor should verify.
  final List<int>? verifyA;
  final List<int>? verifyB;

  /// The layer the editor should select after the plan (e.g. a newly added text).
  final List<int>? selectPath;

  /// True when the plan removed the selected layer.
  final bool clearSelection;

  bool get hasEdits => steps.any((s) => s.ops.isNotEmpty);
}

int maxLayerId(Iterable<AiLayerRef> layers) {
  var m = 0;
  for (final l in layers) {
    for (final id in l.path) {
      if (id > m) m = id;
    }
  }
  return m;
}

int _comparePath(List<int> a, List<int> b) {
  final n = math.min(a.length, b.length);
  for (var i = 0; i < n; i++) {
    final c = a[i].compareTo(b[i]);
    if (c != 0) return c;
  }
  return a.length.compareTo(b.length);
}

bool _samePath(List<int> a, List<int> b) =>
    a.length == b.length &&
    Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);

bool _isPrefixPath(List<int> prefix, List<int> path) {
  if (prefix.length > path.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (prefix[i] != path[i]) return false;
  }
  return true;
}

List<int> _ints(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is num) e.round(),
];

List<double>? _doubles(Object? v) {
  if (v is! List) return null;
  final out = <double>[];
  for (final e in v) {
    if (e is num) {
      out.add(e.toDouble());
    } else {
      return null;
    }
  }
  return out;
}

List<AiLayerRef> _sortByStart(Iterable<AiLayerRef> layers) =>
    layers.toList()..sort((a, b) {
      final c = a.startMs.compareTo(b.startMs);
      return c != 0 ? c : _comparePath(a.path, b.path);
    });

List<AiLayerRef> _rootMediaFirst(List<AiLayerRef> media) {
  final roots = media.where((m) => m.isRoot).toList();
  if (roots.length >= 2) return _sortByStart(roots);
  return _sortByStart(media);
}

AiLayerRef _latestById(List<AiLayerRef> pool) {
  var best = pool.first;
  for (final l in pool.skip(1)) {
    if (l.id >= best.id) best = l;
  }
  return best;
}

Map<String, Object?> _setTiming(AiLayerRef l, int startMs, int endMs) => {
  'op': 'set_timing',
  'path': List<int>.from(l.path),
  'start_ms': startMs,
  'end_ms': endMs,
};

/// Keyframes a property. Valid op fields: set_keyed(path, prop, keyed, at) and
/// set_value(path, prop, value, at). Resets old keyframes first so repeated commands
/// always produce the same clean animation.
List<Map<String, Object?>> _keyedOps(
  List<int> path,
  String prop,
  List<(double, List<double>)> keys,
) {
  final ops = <Map<String, Object?>>[
    {
      'op': 'set_keyed',
      'path': List<int>.from(path),
      'prop': prop,
      'keyed': false,
      'at': 0.0,
    },
    {
      'op': 'set_keyed',
      'path': List<int>.from(path),
      'prop': prop,
      'keyed': true,
      'at': 0.0,
    },
  ];
  final sorted = [...keys]..sort((a, b) => a.$1.compareTo(b.$1));
  final merged = <(double, List<double>)>[];
  for (final k in sorted) {
    final t = (k.$1.clamp(0.0, 1.0) * 100000).round() / 100000.0;
    if (merged.isNotEmpty && (merged.last.$1 - t).abs() < 0.00001) {
      merged[merged.length - 1] = (t, k.$2);
    } else {
      merged.add((t, k.$2));
    }
  }
  for (final k in merged) {
    ops.add({
      'op': 'set_value',
      'path': List<int>.from(path),
      'prop': prop,
      'value': k.$2,
      'at': k.$1,
    });
  }
  return ops;
}

List<Map<String, Object?>> _opacityOps(
  List<int> path,
  List<(double, double)> keys,
) => _keyedOps(path, 'opacity', [
  for (final k in keys) (k.$1, [k.$2.clamp(0.0, 1.0)]),
]);

/// Sets a property to a plain value, dropping any keyframes first.
List<Map<String, Object?>> _staticOps(
  List<int> path,
  String prop,
  List<double> value, {
  bool resetKeyed = true,
}) => [
  if (resetKeyed)
    {
      'op': 'set_keyed',
      'path': List<int>.from(path),
      'prop': prop,
      'keyed': false,
      'at': 0.0,
    },
  {
    'op': 'set_value',
    'path': List<int>.from(path),
    'prop': prop,
    'value': [for (final v in value) v.toDouble()],
    'at': 0.0,
  },
];

/// Picks the two media layers to transition: the selected layer and its neighbour, or the
/// last two media layers in the project.
(AiLayerRef, AiLayerRef)? pickTransitionPair(
  List<AiLayerRef> media, {
  List<int>? selectedPath,
  List<int>? firstPath,
  List<int>? secondPath,
}) {
  if (media.length < 2) return null;
  final m = _sortByStart(media);
  AiLayerRef? namedAt(List<int>? path) {
    if (path == null) return null;
    for (final l in m) {
      if (_samePath(l.path, path)) return l;
    }
    return null;
  }

  final fa = namedAt(firstPath);
  final fb = namedAt(secondPath);
  if (fa != null) {
    if (fb != null && !_samePath(fa.path, fb.path)) {
      return fa.startMs <= fb.startMs ? (fa, fb) : (fb, fa);
    }
    final fi = m.indexWhere((l) => _samePath(l.path, fa.path));
    if (fi + 1 < m.length) return (m[fi], m[fi + 1]);
    return (m[fi - 1], m[fi]);
  }
  int i = -1;
  if (selectedPath != null) {
    i = m.indexWhere((l) => _samePath(l.path, selectedPath));
  }
  int ia;
  int ib;
  if (i < 0) {
    ia = m.length - 2;
    ib = m.length - 1;
  } else if (i + 1 < m.length) {
    ia = i;
    ib = i + 1;
  } else {
    ia = i - 1;
    ib = i;
  }
  return (m[ia], m[ib]);
}

/// Real crossfade: overlaps the two layers, then keyframes opacity so the first fades out
/// and the second fades in across the overlap.
AiPlan buildTransitionPlan(
  List<AiLayerRef> media, {
  List<int>? selectedPath,
  int overlapMs = 500,
  List<int>? firstPath,
  List<int>? secondPath,
}) {
  final pair = pickTransitionPair(
    media,
    selectedPath: selectedPath,
    firstPath: firstPath,
    secondPath: secondPath,
  );
  if (pair == null) {
    return const AiPlan(
      steps: [],
      summary:
          'Tidak bisa membuat transisi: project butuh minimal 2 layer foto/video.',
    );
  }
  final a = pair.$1;
  final b = pair.$2;
  final aSpan0 = a.endMs - a.startMs;
  final bSpan0 = b.endMs - b.startMs;
  if (aSpan0 <= 0 || bSpan0 <= 0) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak bisa membuat transisi: durasi layer tidak valid.',
    );
  }
  final wanted = overlapMs.clamp(50, 3000);
  final overlap = math.min(wanted, math.min(aSpan0, bSpan0));
  if (overlap <= 0) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak bisa membuat transisi: durasi layer terlalu pendek.',
    );
  }

  final timingOps = <Map<String, Object?>>[];
  var aEnd = a.endMs;
  final aStart = a.startMs;
  final bStart = b.startMs;
  final bEnd = b.endMs;

  // Extend A through B's start when they do not overlap yet. set_timing is safe for
  // still images and avoids the trim/inTime errors drag_trim can raise on videos.
  if (bStart >= aEnd) {
    final target = math.min(bEnd, bStart + overlap);
    if (target > aEnd) {
      timingOps.add(_setTiming(a, aStart, target));
      aEnd = target;
    }
  }

  final spanA = aEnd - aStart;
  final spanB = bEnd - bStart;
  final ovStart = math.max(aStart, bStart);
  final ovEnd = math.min(aEnd, bEnd);
  final ovMs = ovEnd - ovStart;
  if (spanA <= 0 || spanB <= 0 || ovMs <= 0) {
    return const AiPlan(
      steps: [],
      summary:
          'Tidak bisa membuat transisi: layer tidak bisa dibuat tumpang tindih.',
    );
  }
  final fadeLen = math.min(overlap, ovMs).clamp(1, 3000);

  final aFadeFrom = math.max(aStart, math.min(aEnd, ovEnd) - fadeLen);
  final tAFrom = ((aFadeFrom - aStart) / spanA).clamp(0.0, 1.0);
  final keysA = <(double, double)>[
    (0.0, 1.0),
    if (tAFrom > 0.0001) (tAFrom, 1.0),
    (1.0, 0.0),
  ];

  final bFadeFrom = bStart;
  final bFadeTo = math.min(bEnd, bStart + fadeLen);
  final tBTo = ((bFadeTo - bFadeFrom) / spanB).clamp(0.0, 1.0);
  final keysB = <(double, double)>[
    (0.0, 0.0),
    (tBTo, 1.0),
    if (tBTo < 0.9999) (1.0, 1.0),
  ];

  final steps = <AiPlanStep>[
    if (timingOps.isNotEmpty)
      AiPlanStep(
        'AI membuat overlap transisi antara "${a.displayName}" dan "${b.displayName}"...',
        timingOps,
      ),
    AiPlanStep(
      'AI menerapkan efek fade/crossfade...',
      [
        ..._opacityOps(a.path, keysA),
        ..._opacityOps(b.path, keysB),
      ],
    ),
  ];
  final seconds = (fadeLen / 1000).toStringAsFixed(1);
  return AiPlan(
    steps: steps,
    summary:
        'Transisi crossfade dibuat: "${a.displayName}" -> "${b.displayName}" (overlap $seconds dtk).',
    previewAtMs: ((ovStart + ovEnd) / 2).round(),
    verifyA: List<int>.from(a.path),
    verifyB: List<int>.from(b.path),
    selectPath: List<int>.from(b.path),
    targets: [List<int>.from(a.path), List<int>.from(b.path)],
  );
}

/// Extra caption for a JJ edit: only explicit text from the user
/// (`buatkan jj "Mantap"` / `jj dengan teks Mantap`), never the command itself.
String _jjHookFrom(String prompt) {
  final q = _quotedStrings(prompt);
  if (q.isNotEmpty) return q.last.trim();
  final m = RegExp(
    r'\b(?:dengan\s+(?:teks|judul|tulisan|kata)|bertuliskan|berisi)\s+(.+)$',
    caseSensitive: false,
  ).firstMatch(prompt.trim());
  if (m == null) return '';
  var t = m.group(1)!.trim();
  t = t.replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '').trim();
  t = _stripStyleTail(t).trim();
  return t;
}

List<Map<String, Object?>> _jjTextOps({
  required int startMs,
  required int endMs,
  required String mood,
  required String hook,
  required int sceneWidth,
  required int sceneHeight,
  required int nextId,
}) {
  final ops = <Map<String, Object?>>[];
  var id = nextId;
  final w = sceneWidth.toDouble();
  final h = sceneHeight.toDouble();
  void add(
    String content,
    double size,
    List<double> color,
    String weight,
    double yFraction,
  ) {
    final layerId = ++id;
    ops.add({
      'op': 'add_text',
      'parent': const <int>[],
      'start_ms': startMs,
      'end_ms': endMs,
      'content': content,
      'size': size,
      'align': 'center',
      'color': color,
      'font': 'googlefonts?name=Roboto&weight=$weight',
    });
    ops.add({
      'op': 'set_value',
      'path': [layerId],
      'prop': 'location',
      'value': [w / 2, h * yFraction, 0.0],
      'at': 0.0,
    });
  }

  add('JJ', 110.0, const [1.0, 1.0, 1.0, 1.0], '900', 0.40);
  add('JEDAG JEDUG', 44.0, const [0.682, 0.918, 0.0, 1.0], '800', 0.53);
  add(mood, 26.0, const [0.0, 0.898, 1.0, 1.0], '700', 0.61);
  final shortHook = hook.length > 42 ? '${hook.substring(0, 42)}...' : hook;
  if (shortHook.trim().isNotEmpty) {
    add(shortHook.trim(), 24.0, const [1.0, 1.0, 1.0, 1.0], '500', 0.69);
  }
  return ops;
}

/// JJ/jedag-jedug edit: cuts photos on beats, adds zoom + crossfade, and adds titles.
AiPlan buildJjPlan(
  List<AiLayerRef> media, {
  required int projectDurationMs,
  int sceneWidth = 1080,
  int sceneHeight = 1920,
  int maxLayerId = 0,
  String prompt = '',
  List<int>? selectedPath,
}) {
  final lower = prompt.toLowerCase();
  final slow =
      lower.contains('slow') ||
      lower.contains('santai') ||
      lower.contains('cinematic');
  final beat = slow ? 1200 : 750;
  final list = _rootMediaFirst(media.where((l) => l.isMedia).toList());
  final steps = <AiPlanStep>[];
  var totalMs = math.max(projectDurationMs, 0);

  if (list.length >= 2) {
    final overlap = math.min(140, beat ~/ 5);
    final timingOps = <Map<String, Object?>>[];
    final fxOps = <Map<String, Object?>>[];
    var timeline = 0;
    for (var i = 0; i < list.length; i++) {
      final l = list[i];
      final start = i * (beat - overlap);
      final end = start + beat;
      timeline = end;
      timingOps.add(_setTiming(l, start, end));
      final tOver = (overlap / beat).clamp(0.02, 0.45);
      fxOps.addAll(
        _opacityOps(l.path, [
          (0.0, 0.0),
          (tOver, 1.0),
          (1.0 - tOver, 1.0),
          (1.0, 0.0),
        ]),
      );
      final s = l.scale.length >= 2
          ? [
              l.scale[0].clamp(0.1, 10.0),
              l.scale[1].clamp(0.1, 10.0),
            ]
          : const [1.0, 1.0];
      fxOps.addAll(
        _keyedOps(l.path, 'scale', [
          (0.0, [s[0] * 0.94, s[1] * 0.94]),
          (0.30, [s[0] * 1.06, s[1] * 1.06]),
          (0.65, [s[0], s[1]]),
          (1.0, [s[0] * 1.04, s[1] * 1.04]),
        ]),
      );
    }
    totalMs = math.max(timeline + 600, 1500);
    steps.add(
      AiPlanStep(
        'AI memotong foto mengikuti beat JJ ($beat ms)...',
        timingOps,
      ),
    );
    steps.add(
      AiPlanStep('AI menambahkan zoom & crossfade JJ...', fxOps),
    );
    steps.add(
      AiPlanStep(
        'AI menambahkan judul & aksen JJ...',
        _jjTextOps(
          startMs: 0,
          endMs: totalMs,
          mood: slow ? 'SLOW' : 'FAST',
          hook: _jjHookFrom(prompt),
          sceneWidth: sceneWidth,
          sceneHeight: sceneHeight,
          nextId: maxLayerId,
        ),
      ),
    );
    return AiPlan(
      steps: steps,
      summary:
          'JJ dibuat: ${list.length} foto dipotong per beat $beat ms + zoom + crossfade + judul JJ.',
      previewAtMs: beat ~/ 2,
      selectPath: [maxLayerId + 4],
    );
  }

  // No (or only one) photo: still create the JJ titles so the project changes visibly.
  totalMs = math.max(projectDurationMs, 3000);
  steps.add(
    AiPlanStep(
      'AI menambahkan judul JJ...',
      _jjTextOps(
        startMs: 0,
        endMs: totalMs,
        mood: slow ? 'SLOW' : 'FAST',
        hook: _jjHookFrom(prompt),
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
        nextId: maxLayerId,
      ),
    ),
  );
  return AiPlan(
    steps: steps,
    summary:
        'Judul JJ ditambahkan. Tambah minimal 2 foto agar JJ otomatis memotong per beat.',
    previewAtMs: 300,
    selectPath: [maxLayerId + 1],
  );
}

AiPlan buildZoomPlan(
  List<AiLayerRef> media, {
  double amount = 1.08,
  int projectDurationMs = 3000,
  String prompt = '',
}) {
  final list = _rootMediaFirst(media);
  if (list.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak ada foto/video untuk diberi animasi zoom.',
    );
  }
  final fxOps = <Map<String, Object?>>[];
  for (final l in list) {
    final s = l.scale.length >= 2
        ? [l.scale[0].clamp(0.1, 10.0), l.scale[1].clamp(0.1, 10.0)]
        : const [1.0, 1.0];
    final upper = amount.clamp(0.5, 2.0);
    fxOps.addAll(
      _keyedOps(l.path, 'scale', [
        (0.0, [s[0], s[1]]),
        (0.5, [s[0] * upper, s[1] * upper]),
        (1.0, [s[0], s[1]]),
      ]),
    );
  }
  return AiPlan(
    steps: [AiPlanStep('AI menambahkan animasi zoom...', fxOps)],
    summary: 'Animasi zoom diterapkan ke ${list.length} layer.',
    previewAtMs: projectDurationMs > 0 ? (projectDurationMs * 0.5).round() : null,
  );
}

AiPlan buildFadePlan(
  List<AiLayerRef> media, {
  int projectDurationMs = 3000,
  int fadeMs = 500,
  String mode = 'both',
}) {
  final list = _rootMediaFirst(media);
  if (list.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak ada foto/video untuk diberi efek fade.',
    );
  }
  final ops = <Map<String, Object?>>[];
  for (final l in list) {
    final span = l.endMs - l.startMs;
    if (span <= 0) continue;
    final frac = (fadeMs / span).clamp(0.03, 0.45);
    final keys = switch (mode) {
      'in' => [(0.0, 0.0), (frac, 1.0)],
      'out' => [(0.0, 1.0), (1.0 - frac, 1.0), (1.0, 0.0)],
      _ => [(0.0, 0.0), (frac, 1.0), (1.0 - frac, 1.0), (1.0, 0.0)],
    };
    ops.addAll(_opacityOps(l.path, keys));
  }
  if (ops.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak bisa memberi fade: durasi layer tidak valid.',
    );
  }
  final which = switch (mode) {
    'in' => 'fade in',
    'out' => 'fade out',
    _ => 'fade in/out',
  };
  return AiPlan(
    steps: [AiPlanStep('AI menambahkan efek $which...', ops)],
    summary: 'Efek $which diterapkan ke ${list.length} layer.',
    previewAtMs: projectDurationMs > 0 ? (projectDurationMs * 0.5).round() : null,
  );
}

const _neonColor = <double>[0.15, 0.95, 1.0, 1.0];

AiPlan buildAddTextPlan(
  String content, {
  int projectDurationMs = 3000,
  double size = 72,
  List<double> color = const [1.0, 1.0, 1.0, 1.0],
  int? startMs,
  int? endMs,
  int maxLayerId = 0,
  int sceneWidth = 1080,
  int sceneHeight = 1920,
  double? xFraction,
  double? yFraction,
  bool neon = false,
  String weight = '900',
  String family = 'Roboto',
}) {
  final text = content.trim().isEmpty ? 'JUDUL' : content.trim();
  final start = math.max(0, startMs ?? 0);
  final minEnd = start + 500;
  final end = math.max(
    math.max(endMs ?? math.max(projectDurationMs, 2500), 500),
    minEnd,
  );
  final safeColor = color.length == 4
      ? [for (final c in color) c.clamp(0.0, 1.0).toDouble()]
      : const [1.0, 1.0, 1.0, 1.0];
  final newId = maxLayerId + 1;
  final ops = <Map<String, Object?>>[
    {
      'op': 'add_text',
      'parent': const <int>[],
      'start_ms': start,
      'end_ms': end,
      'content': text,
      'size': size.clamp(8.0, 400.0).toDouble(),
      'align': 'center',
      'color': safeColor,
      'font': 'googlefonts?name=$family&weight=$weight',
    },
  ];
  if (xFraction != null || yFraction != null) {
    final x = (xFraction ?? 0.5).clamp(-1.0, 2.0) * sceneWidth;
    final y = (yFraction ?? 0.5).clamp(-1.0, 2.0) * sceneHeight;
    ops.add({
      'op': 'set_value',
      'path': [newId],
      'prop': 'location',
      'value': [x, y, 0.0],
      'at': 0.0,
    });
  }
  if (neon) {
    ops.addAll(
      _effectOpsOnPath([newId], _fxGlow, {
        'radius': [90.0],
        'alpha': [0.95],
        'hardness': [0.5],
        'color': safeColor,
        'blendMode': [2.0],
      }),
    );
  }
  return AiPlan(
    steps: [
      AiPlanStep('AI menambahkan teks "$text"...', ops),
    ],
    summary: 'Teks "$text" ditambahkan ke project.',
    previewAtMs: start + 300,
    selectPath: [newId],
  );
}

final _wordCache = <String, RegExp>{};

bool _hasWord(String lower, List<String> words) {
  for (final w in words) {
    final re = _wordCache.putIfAbsent(
      w,
      () => RegExp(
        '(^|[^a-z0-9])${RegExp.escape(w)}([^a-z0-9]|\$)',
      ),
    );
    if (re.hasMatch(lower)) return true;
  }
  return false;
}

bool _hasPart(String lower, List<String> parts) =>
    parts.any((p) => lower.contains(p));

final _textNounRe = RegExp(
  r'\b(teks|text|tulisan|judul|title|caption|subtitle|huruf|font)\w*\b',
);
final _mediaNounRe = RegExp(
  r'\b(foto|photo|video|gambar|media|image)\w*\b',
);

bool _hasTextNoun(String lower) => _textNounRe.hasMatch(lower);

bool _hasMediaNoun(String lower) => _mediaNounRe.hasMatch(lower);

String _categoryOf(String lower) {
  if (_hasTextNoun(lower)) return 'text';
  if (_hasMediaNoun(lower)) return 'media';
  return 'visual';
}

bool _meansAll(String lower) =>
    _hasWord(lower, [
      'semua',
      'semuanya',
      'all',
      'every',
      'each',
      'both',
      'keduanya',
      'seluruh',
      'tiap',
    ]) ||
    lower.contains('foto-foto') ||
    lower.contains('foto foto') ||
    lower.contains('video-video') ||
    lower.contains('teks-teks') ||
    lower.contains('semua layer');

List<String> _quotedStrings(String s) {
  final out = <String>[];
  final re = RegExp(
    r'''["\u201c\u201d']([^"\u201c\u201d']{1,120})["\u201c\u201d']''',
  );
  for (final m in re.allMatches(s)) {
    final t = (m.group(1) ?? '').trim();
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

const _clauseConnectors =
    r'(?:lalu(?:\s+kemudian)?|terus|trus|kemudian|setelah\s+itu|setelahnya|habis\s+itu|selanjutnya|berikutnya|and\s+then|then|after\s+that|afterwards)';

const _commandCueWords = <String>[
  'buat',
  'buatkan',
  'bikin',
  'bikinin',
  'tambah',
  'tambahkan',
  'tulis',
  'tuliskan',
  'ketik',
  'pasang',
  'pasangkan',
  'beri',
  'berikan',
  'kasih',
  'warna',
  'warnai',
  'ubah',
  'ganti',
  'rubah',
  'edit',
  'atur',
  'setel',
  'hapus',
  'hilangkan',
  'hilangin',
  'buang',
  'singkirkan',
  'sembunyikan',
  'tampilkan',
  'show',
  'hide',
  'geser',
  'pindah',
  'pindahkan',
  'taruh',
  'letakkan',
  'letak',
  'naikkan',
  'turunkan',
  'perbesar',
  'perkecil',
  'besarkan',
  'kecilkan',
  'panjangkan',
  'perpanjang',
  'pendekkan',
  'perpendek',
  'kurangi',
  'duplikat',
  'duplikasi',
  'gandakan',
  'copy',
  'rename',
  'putar',
  'rotasi',
  'transisi',
  'fade',
  'zoom',
  'jj',
  'glow',
  'blur',
  'shake',
  'vignette',
  'invert',
  'filter',
  'posisi',
  'ukuran',
  'huruf',
  'font',
  'rata',
  'align',
  'opacity',
  'transparan',
  'durasi',
  'kecepatan',
  'speed',
  'background',
  'latar',
  'efek',
  'effect',
  'lebih',
  'jadi',
  'pakai',
  'pake',
  'ke',
  'di',
];

bool _startsCommandCue(String s) {
  final l = s.toLowerCase().replaceFirst(RegExp(r'^[,.;:\s]+'), '');
  if (l.isEmpty) return false;
  final first = l.split(RegExp(r'\s+')).first;
  return _commandCueWords.contains(first);
}

List<String> _splitByCue(String chunk) {
  final re = RegExp(r'(?:,\s+|\s+dan\s+)', caseSensitive: false);
  for (final m in re.allMatches(chunk)) {
    final left = chunk.substring(0, m.start).trim();
    final right = chunk.substring(m.end).trim();
    if (left.isEmpty || right.isEmpty) continue;
    if (_startsCommandCue(right)) {
      return [..._splitByCue(left), ..._splitByCue(right)];
    }
  }
  return [chunk];
}

/// Splits a compound prompt into independent edit clauses (`lalu`, `terus`,
/// `kemudian`, `setelah itu`, new lines, `;`, and comma/`dan` before a new command).
List<String> splitAiClauses(String prompt) {
  final text = prompt.replaceAll('\r\n', '\n').trim();
  if (text.isEmpty) return const [];
  final quoted = <String>[];
  final masked = text.replaceAllMapped(
    RegExp(r'''["\u201c\u201d'][^"\u201c\u201d'\n]{1,120}["\u201c\u201d']'''),
    (m) {
      quoted.add(m.group(0)!);
      return '\u0001${quoted.length - 1}\u0002';
    },
  );
  final hard = RegExp(
    '(?:\\n+|;+|,?\\s*\\b$_clauseConnectors\\b\\s*,?\\s*)',
    caseSensitive: false,
  );
  final out = <String>[];
  for (final chunk in masked.split(hard)) {
    for (final piece in _splitByCue(chunk)) {
      final restored = piece.replaceAllMapped(
        RegExp('\u0001(\\d+)\u0002'),
        (m) => quoted[int.parse(m.group(1)!)],
      );
      final clean = restored
          .replaceAll(RegExp(r'^[\s,.;:]+'), '')
          .replaceAll(RegExp(r'[\s,.;:]+$'), '')
          .trim();
      if (clean.isNotEmpty) out.add(clean);
    }
  }
  return out;
}

const _colorWords = <String, List<double>>{
  'merah muda': [1.0, 0.45, 0.65, 1.0],
  'biru muda': [0.35, 0.75, 1.0, 1.0],
  'hijau muda': [0.45, 1.0, 0.5, 1.0],
  'neon hijau': [0.3, 1.0, 0.35, 1.0],
  'hijau neon': [0.3, 1.0, 0.35, 1.0],
  'neon pink': [1.0, 0.2, 0.75, 1.0],
  'merah neon': [1.0, 0.2, 0.3, 1.0],
  'biru neon': [0.2, 0.6, 1.0, 1.0],
  'merah': [1.0, 0.16, 0.16, 1.0],
  'pink': [1.0, 0.35, 0.65, 1.0],
  'hijau': [0.1, 0.85, 0.35, 1.0],
  'green': [0.1, 0.85, 0.35, 1.0],
  'biru': [0.1, 0.45, 1.0, 1.0],
  'blue': [0.1, 0.45, 1.0, 1.0],
  'kuning': [1.0, 0.88, 0.1, 1.0],
  'yellow': [1.0, 0.88, 0.1, 1.0],
  'emas': [1.0, 0.78, 0.15, 1.0],
  'gold': [1.0, 0.78, 0.15, 1.0],
  'oranye': [1.0, 0.48, 0.05, 1.0],
  'orange': [1.0, 0.48, 0.05, 1.0],
  'ungu': [0.58, 0.25, 1.0, 1.0],
  'purple': [0.58, 0.25, 1.0, 1.0],
  'violet': [0.58, 0.25, 1.0, 1.0],
  'cyan': [0.1, 0.9, 1.0, 1.0],
  'toska': [0.1, 0.9, 0.9, 1.0],
  'putih': [1.0, 1.0, 1.0, 1.0],
  'white': [1.0, 1.0, 1.0, 1.0],
  'hitam': [0.03, 0.03, 0.05, 1.0],
  'black': [0.03, 0.03, 0.05, 1.0],
  'abu-abu': [0.6, 0.62, 0.68, 1.0],
  'abu': [0.6, 0.62, 0.68, 1.0],
  'gray': [0.6, 0.62, 0.68, 1.0],
  'grey': [0.6, 0.62, 0.68, 1.0],
  'coklat': [0.55, 0.32, 0.16, 1.0],
  'cokelat': [0.55, 0.32, 0.16, 1.0],
  'brown': [0.55, 0.32, 0.16, 1.0],
  'maroon': [0.55, 0.05, 0.12, 1.0],
  'neon': [0.15, 0.95, 1.0, 1.0],
  'red': [1.0, 0.16, 0.16, 1.0],
};

final _sortedColorKeys = _colorWords.keys.toList()
  ..sort((a, b) => b.length.compareTo(a.length));

/// Recognises named colours and `#RGB` / `#RRGGBB` / `#RRGGBBAA`.
List<double>? parseAiColor(String raw) {
  final lower = raw.toLowerCase();
  final hex = RegExp(
    r'#([0-9a-f]{8}|[0-9a-f]{6}|[0-9a-f]{3})\b',
  ).firstMatch(lower);
  if (hex != null) {
    final s = hex.group(1)!;
    int c(String a, String b) => int.parse('$a$b', radix: 16);
    if (s.length == 3) {
      return [
        c(s[0], s[0]) / 255,
        c(s[1], s[1]) / 255,
        c(s[2], s[2]) / 255,
        1.0,
      ];
    }
    if (s.length == 6) {
      return [
        c(s.substring(0, 2), '') / 255,
        c(s.substring(2, 4), '') / 255,
        c(s.substring(4, 6), '') / 255,
        1.0,
      ];
    }
    return [
      c(s.substring(0, 2), '') / 255,
      c(s.substring(2, 4), '') / 255,
      c(s.substring(4, 6), '') / 255,
      c(s.substring(6, 8), '') / 255,
    ];
  }
  for (final k in _sortedColorKeys) {
    final re = RegExp(
      '(^|[^a-z])${RegExp.escape(k)}([^a-z]|\$)',
    );
    if (re.hasMatch(lower)) return List<double>.from(_colorWords[k]!);
  }
  return null;
}

/// A duration written as `500 ms`, `1 detik`, `0,5 dtk`, `2 menit` and the like.
int? parseAiMs(String raw) {
  final lower = raw.toLowerCase().replaceAll(',', '.');
  final re = RegExp(
    r'(\d+(?:\.\d+)?)\s*(milidetik|milliseconds?|ms|menit|minutes?|mins?|min|detik|dtk|seconds?|secs?|sec|s)(?![a-z])',
  );
  final m = re.firstMatch(lower);
  if (m == null) return null;
  final v = double.tryParse(m.group(1)!);
  if (v == null || !v.isFinite) return null;
  final unit = m.group(2)!;
  double ms;
  if (unit.startsWith('milidetik') ||
      unit.startsWith('millisecond') ||
      unit == 'ms') {
    ms = v;
  } else if (unit.startsWith('menit') ||
      unit.startsWith('minute') ||
      unit.startsWith('min')) {
    ms = v * 60000;
  } else {
    ms = v * 1000;
  }
  return ms.round();
}

double? parseAiPercent(String raw) {
  final m = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*%',
  ).firstMatch(raw.toLowerCase());
  if (m == null) return null;
  final v = double.tryParse(m.group(1)!.replaceAll(',', '.'));
  if (v == null) return null;
  return v.clamp(0.0, 10000.0) / 100.0;
}

const _refThingNouns =
    r'foto|photo|gambar|image|video|media|layer|lapisan|shape|objek|benda|klip|clip';
const _refTextNouns = r'teks|text|tulisan|judul|caption|subtitle|kata';
const _ordinalRefWords =
    r'pertama|kedua|ketiga|keempat|kelima|terakhir|terbaru|first|second|third|fourth|fifth|last|newest';

/// Target references ("foto 2", "layer 4", "teks ke-2", "foto pertama") that
/// identify which layer is meant; their numbers must not be read as values.
final _targetRefsRe = RegExp(
  '\\b(?:$_refThingNouns)\\s*(?:ke\\s*[- ]?\\s*|nomor\\s*|#)?\\s*\\d+\\b(?!\\.\\d)(?!,\\d)(?!\\s*[:x×%])'
  '|\\b(?:$_refTextNouns)\\s*(?:(?:ke\\s*[- ]?\\s*|nomor\\s*|#)\\s*\\d+|[1-9])\\b(?!\\.\\d)(?!,\\d)(?!\\s*[:x×%])'
  '|\\b(?:$_refThingNouns|$_refTextNouns)\\s+(?:$_ordinalRefWords)\\b',
);

/// Removes target references ("foto 2", "layer 4", "teks ke-2") from [lower].
String _stripTargetRefs(String lower) => lower.replaceAll(_targetRefsRe, ' ');

bool _hasExplicitTargetRef(String lower) => _targetRefsRe.hasMatch(lower);

double? _numAfter(String lower, List<String> keys) {
  lower = _stripTargetRefs(lower);
  for (final k in keys) {
    final m = RegExp(
      '(?:^|[^a-z])${RegExp.escape(k)}\\b(?:\\s+[a-z0-9]+){0,2}?\\s*(?:[:=]|jadi|menjadi|ke)?\\s*(-?\\d+(?:[.,]\\d+)?)',
    ).firstMatch(lower);
    if (m != null) {
      final v = double.tryParse(m.group(1)!.replaceAll(',', '.'));
      if (v != null) return v;
    }
  }
  return null;
}

String _stripStyleTail(String t) {
  var s = t.trim();
  final markers = <String>[
    r'\s+(?:dengan\s+)?(?:warna|berwarna|ukuran|font|huruf|posisi|letak|rata|align|di\s+(?:atas|tengah|bawah|kiri|kanan|pojok)|yang\s+(?:neon|besar|kecil|tebal|tipis|miring))\b.*$',
    r'\s+(?:dengan\s+|pakai\s+|plus\s+)?(?:efek(?:nya)?|animasi)\s+(?:glow|neon|cahaya|fade(?:\s+(?:in|out))?|shake|getar|zoom|blur)\b.*$',
    r'\s+dengan\s+(?:fade(?:\s+(?:in|out))?|glow|neon|shake|getar|zoom|blur)\b.*$',
    r'\s+(?:selama|mulai|sampai|hingga)\b.*$',
    r'\s+\d+(?:[.,]\d+)?\s*(?:milidetik|ms|menit|detik|dtk|seconds?|secs?|sec|s)\b.*$',
    r'\s+(?:neon|besar|kecil|jumbo|tebal|tipis|miring|glow|berwarna-warni)\s*$',
  ];
  for (final mk in markers) {
    s = s.replaceFirst(RegExp(mk, caseSensitive: false), '').trim();
  }
  return s;
}

String? _extractNewTextContent(String p) {
  final quoted = _quotedStrings(p);
  if (quoted.isNotEmpty) return quoted.last.trim();
  final m = RegExp(
    r'\b(?:judul|title|teks|text|tulisan|caption|subtitle|kata|kalimat)\b\s*(?:baru\s+)?(?:berisi\s+|bertuliskan\s+|berbunyi\s+|:)?\s*(.+)$',
    caseSensitive: false,
  ).firstMatch(p.trim());
  final m2 = RegExp(
    r'^(?:tambahkan|tambah|buatkan|buat|bikin|bikinin|tulis|tuliskan|ketik|pasang|pasangkan|add|write)\s+(?:sebuah\s+|satu\s+)?(.+)$',
    caseSensitive: false,
  ).firstMatch(p.trim());
  var t = (m?.group(1) ?? m2?.group(1) ?? '').trim();
  if (t.isEmpty) return null;
  t = t.replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '').trim();
  t = _stripStyleTail(t).trim();
  if (t.isEmpty) return null;
  if (t.length > 80) t = t.substring(0, 80);
  return t;
}

bool _isAddTextIntent(String p, String lower) {
  final direct = RegExp(
    r'\b(buat|buatkan|bikin|bikinin|tambah|tambahkan|tulis|tuliskan|ketik|pasang|pasangkan|add|create|write)\s+(?:sebuah\s+|satu\s+|baru\s+)?(judul|title|teks|text|tulisan|caption|subtitle|kata|kalimat)\b',
  ).hasMatch(lower);
  if (direct) return true;
  final quoted = _quotedStrings(p).isNotEmpty;
  if (quoted &&
      !_hasMediaNoun(lower) &&
      RegExp(
        r'\b(buat|buatkan|bikin|tambah|tambahkan|tulis|tuliskan|ketik|add|create|write)\b',
      ).hasMatch(lower) &&
      !RegExp(
        r'\b(efek|effect|glow|blur|shake|vignette|invert|zoom|fade|transisi|jadi|menjadi|nama|rename)\b',
      ).hasMatch(lower)) {
    return true;
  }
  if (RegExp(r'^(tulis|tuliskan|ketik)\s+(?!ulang\b)\S+').hasMatch(lower) &&
      !RegExp(
        r'\b(efek|warna|ukuran|posisi|durasi|kecepatan|speed|opacity|glow|blur|shake|zoom|fade|transisi|jj|nama)\b',
      ).hasMatch(lower)) {
    return true;
  }
  return false;
}

class _FxParamDef {
  const _FxParamDef(this.name, this.kind, this.value);
  final String name;
  final String kind;
  final List<double> value;
}

class _FxDef {
  const _FxDef(this.id, this.label, this.params);
  final String id;
  final String label;
  final List<_FxParamDef> params;

  List<Map<String, Object?>> addParams(Map<String, List<double>> overrides) => [
    for (final p in params)
      {
        'name': p.name,
        'kind': p.kind,
        'value': [
          for (final v in (overrides[p.name] ?? p.value))
            v.toDouble(),
        ],
      },
  ];
}

const _fxGlow = _FxDef('com.alightcreative.glow', 'Glow', [
  _FxParamDef('radius', 'float', [100.0]),
  _FxParamDef('alpha', 'float', [0.75]),
  _FxParamDef('hardness', 'float', [0.5]),
  _FxParamDef('color', 'color', [1.0, 1.0, 1.0, 0.667]),
  _FxParamDef('blendMode', 'int', [2.0]),
]);

const _fxBlur = _FxDef('com.alightcreative.effects.gaussianblur', 'Blur', [
  _FxParamDef('strength', 'float', [0.15]),
]);

const _fxShake = _FxDef('com.alightcreative.effects.shake', 'Getar', [
  _FxParamDef('mag', 'float', [50.0]),
  _FxParamDef('speed', 'float', [1.0]),
  _FxParamDef('evolution', 'float', [0.0]),
  _FxParamDef('seed', 'float', [0.0]),
  _FxParamDef('angle', 'float', [45.0]),
  _FxParamDef('slack', 'float', [0.25]),
]);

const _fxVignette = _FxDef('com.alightcreative.effects.vignette', 'Vignette', [
  _FxParamDef('scale', 'float', [0.95]),
  _FxParamDef('roundness', 'float', [1.5]),
  _FxParamDef('feather', 'float', [0.5]),
  _FxParamDef('strength', 'float', [0.8]),
  _FxParamDef('tint', 'float', [0.2]),
  _FxParamDef('overlaycolor', 'color', [0.0, 0.0, 0.0, 1.0]),
  _FxParamDef('punchout', 'bool', [0.0]),
]);

const _fxBrightCont = _FxDef(
  'com.alightcreative.effects.brightcont',
  'Kecerahan & Kontras',
  [
    _FxParamDef('brightness', 'float', [0.0]),
    _FxParamDef('contrast', 'float', [0.0]),
  ],
);

const _fxInvert = _FxDef('com.alightcreative.effects.invert', 'Invert', [
  _FxParamDef('invertRed', 'bool', [1.0]),
  _FxParamDef('invertGreen', 'bool', [1.0]),
  _FxParamDef('invertBlue', 'bool', [1.0]),
]);

const _fxFade = _FxDef('com.alightcreative.effects.fade', 'Fade', [
  _FxParamDef('inTime', 'float', [0.5]),
  _FxParamDef('outTime', 'float', [0.5]),
]);

_FxDef? _fxDefByName(String raw) {
  final n = raw.toLowerCase().trim();
  if (n.isEmpty) return null;
  if (n.contains('glow') || n == 'neon' || n == 'cahaya' || n == 'bersinar') {
    return _fxGlow;
  }
  if (n.contains('gaussian') ||
      n.contains('blur') ||
      n == 'buram' ||
      n == 'kabur') {
    return _fxBlur;
  }
  if (n.contains('shake') ||
      n == 'getar' ||
      n == 'goyang' ||
      n == 'guncang') {
    return _fxShake;
  }
  if (n.contains('vignette')) return _fxVignette;
  if (n.contains('bright') ||
      n == 'kecerahan' ||
      n == 'kontras' ||
      n == 'contrast') {
    return _fxBrightCont;
  }
  if (n.contains('invert') || n == 'negatif' || n == 'negative') {
    return _fxInvert;
  }
  if (n == 'fade' || n == 'pudar') return _fxFade;
  return null;
}

/// Adds an effect on [path] (always a fresh effect; used for newly added layers).
List<Map<String, Object?>> _effectOpsOnPath(
  List<int> path,
  _FxDef fx,
  Map<String, List<double>> overrides,
) => [
  {
    'op': 'add_effect',
    'path': List<int>.from(path),
    'id': fx.id,
    'params': fx.addParams(overrides),
  },
];

/// Adds [fx] when the layer lacks it, or updates its parameters in place.
List<Map<String, Object?>> _effectOps(
  AiLayerRef l,
  _FxDef fx,
  Map<String, List<double>> overrides,
) {
  final idx = l.effects.indexOf(fx.id);
  if (idx < 0) return _effectOpsOnPath(l.path, fx, overrides);
  final ops = <Map<String, Object?>>[];
  final params = <Map<String, Object?>>[];
  for (final p in fx.params) {
    final v = overrides[p.name];
    if (v == null) continue;
    if (p.kind == 'int' || p.kind == 'bool') {
      params.add({
        'name': p.name,
        'kind': p.kind,
        'value': [for (final x in v) x.toDouble()],
      });
    } else {
      ops.addAll(
        _staticOps(l.path, 'effect.$idx.${p.name}', [
          for (final x in v) x.toDouble(),
        ]),
      );
    }
  }
  if (params.isNotEmpty) {
    ops.add({
      'op': 'set_effect',
      'path': List<int>.from(l.path),
      'index': idx,
      'params': params,
    });
  }
  return ops;
}

List<double>? _opColor(Object? v) {
  final d = _doubles(v);
  if (d == null) return null;
  if (d.length == 4) return d;
  if (d.length == 3) return [...d, 1.0];
  return null;
}

List<int> _opPath(Object? v) => _ints(v);

/// Applies planner ops to the lightweight layer snapshot so later clauses of a compound
/// command see the effect of earlier ones (new layer ids, text, timing, selection...).
List<AiLayerRef> _simulateOps(
  List<AiLayerRef> layers,
  List<Map<String, Object?>> ops, {
  int sceneWidth = 1080,
  int sceneHeight = 1920,
  List<int>? selectedPath,
}) {
  var state = [...layers];
  var selected = selectedPath;
  bool isSelected(AiLayerRef l) =>
      selected != null && _samePath(l.path, selected);

  switchOp(AiLayerRef l, Map<String, Object?> op) {
    final name = op['op'];
    switch (name) {
      case 'remove':
        return l;
      case 'set_text':
        return l.copyWith(
          text: op['content']?.toString() ?? l.text,
          textSize: (op['size'] as num?)?.toDouble() ?? l.textSize,
          textAlign: op['align']?.toString() ?? l.textAlign,
          textFont: op['font']?.toString() ?? l.textFont,
        );
      case 'set_label':
        return l.copyWith(label: op['label']?.toString() ?? l.label);
      case 'set_hidden':
        return l.copyWith(hidden: op['hidden'] == true);
      case 'set_timing':
        return l.copyWith(
          startMs: (op['start_ms'] as num?)?.round() ?? l.startMs,
          endMs: (op['end_ms'] as num?)?.round() ?? l.endMs,
        );
      case 'set_speed':
        final sp = (op['speed'] as num?)?.toDouble() ?? l.speed;
        final from = _doubles(op['from']);
        final s0 = from != null && from.isNotEmpty ? from[0] : l.speed;
        final d0 = from != null && from.length > 1
            ? from[1]
            : l.durationMs.toDouble();
        final len = sp > 0 && d0 > 0
            ? math.max(1, (d0 * s0 / sp).round())
            : l.durationMs;
        return l.copyWith(speed: sp, endMs: l.startMs + len);
      case 'translate':
        final by = _doubles(op['by']);
        if (by == null || by.length < 2) return l;
        final loc = l.location.length >= 3
            ? l.location
            : const [0.0, 0.0, 0.0];
        return l.copyWith(
          location: [loc[0] + by[0], loc[1] + by[1], loc[2] + (by.length > 2 ? by[2] : 0.0)],
        );
      case 'scale_by':
        final by = _doubles(op['by']);
        if (by == null || by.length < 2) return l;
        final s = l.scale.length >= 2 ? l.scale : const [1.0, 1.0];
        return l.copyWith(scale: [s[0] * by[0], s[1] * by[1]]);
      case 'set_media_fill':
        return l.copyWith(
          mediaMode: op['mode']?.toString() ?? l.mediaMode,
        );
      case 'move':
        return l;
      case 'set_scene':
        return l;
      case 'duplicate':
        return l;
      case 'set_keyed':
        return l;
      case 'set_value':
        final prop = op['prop']?.toString() ?? '';
        final v = _doubles(op['value']);
        if (v == null) return l;
        if (prop == 'location' && v.length >= 3) {
          return l.copyWith(location: [v[0], v[1], v[2]]);
        }
        if (prop == 'fill_color' && v.length >= 4) {
          return l.copyWith(fillColor: [v[0], v[1], v[2], v[3]]);
        }
        if (prop == 'opacity' && v.isNotEmpty) {
          return l.copyWith(opacity: v[0]);
        }
        if (prop == 'rotation' && v.isNotEmpty) {
          return l.copyWith(rotation: v[0]);
        }
        if (prop == 'scale' && v.length >= 2) {
          return l.copyWith(scale: [v[0], v[1]]);
        }
        return l;
      case 'set_effect':
        return l;
      case 'remove_effect':
        final idx = (op['index'] as num?)?.round() ?? -1;
        if (idx < 0 || idx >= l.effects.length) return l;
        final fx = [...l.effects]..removeAt(idx);
        return l.copyWith(effects: fx);
      default:
        return l;
    }
  }

  for (final op in ops) {
    final name = op['op'];
    if (name == 'remove') {
      final p = _opPath(op['path']);
      if (p.isNotEmpty) {
        state = state.where((l) => !_isPrefixPath(p, l.path)).toList();
        if (selected != null && _isPrefixPath(p, selected)) selected = null;
      }
      continue;
    }
    if (name == 'duplicate') {
      final p = _opPath(op['path']);
      final idx = state.indexWhere((l) => _samePath(l.path, p));
      if (idx < 0) continue;
      final src = state[idx];
      final newId = maxLayerId(state) + 1;
      final copy = src.copyWith(path: [newId], label: '', selected: true);
      state = [
        for (final l in state) l.copyWith(selected: false),
        copy,
      ];
      selected = [newId];
      continue;
    }
    if (name == 'add_text') {
      final newId = maxLayerId(state) + 1;
      final start = (op['start_ms'] as num?)?.round() ?? 0;
      final end = (op['end_ms'] as num?)?.round() ?? (start + 5000);
      final color = _opColor(op['color']) ?? const [1.0, 1.0, 1.0, 1.0];
      final ref = AiLayerRef(
        path: [newId],
        label: '',
        kind: 'text',
        startMs: start,
        endMs: end,
        isMedia: false,
        text: (op['content'] ?? '').toString(),
        textSize: (op['size'] as num?)?.toDouble() ?? 18.0,
        textAlign: (op['align'] ?? 'center').toString(),
        textFont: (op['font'] ?? '').toString(),
        fillColor: color,
        location: [sceneWidth / 2, sceneHeight / 2, 0.0],
        selected: true,
      );
      state = [
        for (final l in state) l.copyWith(selected: false),
        ref,
      ];
      selected = [newId];
      continue;
    }
    if (name == 'move') {
      final p = _opPath(op['path']);
      if (p.isNotEmpty) {
        // The state list is top-first (like v.layers()); core index i maps
        // to display index (len - 1 - i).
        final idx = (op['index'] as num?)?.round() ?? 0;
        final sibs = state
            .where(
                (o) =>
                    o.path.length == p.length &&
                    _samePath(
                      o.path.sublist(0, o.path.length - 1),
                      p.sublist(0, p.length - 1),
                    ),
            )
            .toList();
        var cur = -1;
        for (var i = 0; i < sibs.length; i++) {
          if (_samePath(sibs[i].path, p)) {
            cur = i;
            break;
          }
        }
        if (cur >= 0 && idx >= 0 && idx < sibs.length) {
          final d = sibs.length - 1 - idx;
          final newSibs = [...sibs]..removeAt(cur);
          newSibs.insert(d.clamp(0, newSibs.length), sibs[cur]);
          var k = 0;
          final newState = <AiLayerRef>[];
          for (final l in state) {
            if (sibs.any((s) => _samePath(s.path, l.path))) {
              newState.add(newSibs[k++]);
            } else {
              newState.add(l);
            }
          }
          state = newState;
        }
      }
      continue;
    }
    if (name == 'add_effect') {
      final p = _opPath(op['path']);
      final id = op['id']?.toString() ?? '';
      state = [
        for (final l in state)
          _samePath(l.path, p)
              ? l.copyWith(effects: [...l.effects, id])
              : l,
      ];
      continue;
    }
    state = [
      for (final l in state)
        _samePath(l.path, _opPath(op['path']))
            ? switchOp(l, op)
            : l.copyWith(selected: isSelected(l)),
    ];
  }
  return state;
}

List<AiLayerRef> _poolFor(String category, List<AiLayerRef> layers) {
  switch (category) {
    case 'text':
      return layers.where((l) => l.isText).toList();
    case 'media':
      return layers.where((l) => l.isMedia).toList();
    default:
      return layers.where((l) => l.isVisual).toList();
  }
}

String _inferCategory(List<AiLayerRef> pool) {
  if (pool.isEmpty) return 'visual';
  if (pool.every((l) => l.isText)) return 'text';
  if (pool.every((l) => l.isMedia)) return 'media';
  return 'visual';
}

const _ordinalWords = <String, int>{
  'pertama': 0,
  'first': 0,
  'kedua': 1,
  'second': 1,
  'ketiga': 2,
  'third': 2,
  'keempat': 3,
  'fourth': 3,
  'kelima': 4,
  'fifth': 4,
  'terakhir': -1,
  'terbaru': -1,
  'last': -1,
  'newest': -1,
};

const _mediaRefNouns = r'foto|photo|gambar|image|video|media';
const _textRefNouns = r'teks|text|tulisan|judul|caption|subtitle|kata';
const _thingRefNouns = r'shape|objek|benda|klip|clip';

/// Layers named in [lower]: by id (`layer 4`), by ordinal noun (`foto 1`,
/// `video ke-2`, `teks kedua`, `foto terakhir`), by label, or by text content.
List<AiLayerRef> _mentionedLayers(
  String lower,
  List<AiLayerRef> pool, {
  List<AiLayerRef>? all,
  String? category,
}) {
  final full = all ?? pool;
  final out = <AiLayerRef>[];
  void add(AiLayerRef l) {
    if (!out.any((o) => _samePath(o.path, l.path))) out.add(l);
  }

  // "layer 4" always means the layer with id 4, never the 4th in the pool.
  final idm = RegExp(
    r'\blayer\s*(?:ke\s*[- ]?\s*|nomor\s*|#)?\s*(\d+)\b',
  ).firstMatch(lower);
  if (idm != null) {
    final id = int.parse(idm.group(1)!);
    for (final l in full) {
      if (l.id == id && l.isRoot) add(l);
    }
    if (out.isEmpty) {
      for (final l in full) {
        if (l.id == id) add(l);
      }
    }
    return out;
  }

  final cat = category ?? _inferCategory(pool);
  bool accepts(String c) => cat == 'visual' || cat == c;
  bool inPool(AiLayerRef l) => pool.any((p) => _samePath(p.path, l.path));

  List<AiLayerRef> catPool(String c) {
    switch (c) {
      case 'text':
        return full.where((l) => l.isText && inPool(l)).toList();
      case 'media':
        return full.where((l) => l.isMedia && inPool(l)).toList();
      default:
        return pool;
    }
  }

  // Ordinal noun with a number: "foto 1", "video ke-2", "teks 2".
  final numRe = RegExp(
    '\\b($_mediaRefNouns|$_textRefNouns|$_thingRefNouns)'
    '\\s*(ke\\s*[- ]?\\s*|nomor\\s*|#)?\\s*(\\d+)\\b(?!\\.\\d)(?!,\\d)(?!\\s*[:x×%])',
  );
  var matchedRef = false;
  String? refKind;
  int? refEnd;
  for (final m in numRe.allMatches(lower)) {
    final noun = m.group(1)!;
    final explicit = m.group(2) != null;
    final n = int.parse(m.group(3)!);
    String kind;
    if (RegExp('^(?:$_mediaRefNouns)\$').hasMatch(noun)) {
      kind = 'media';
    } else if (RegExp('^(?:$_textRefNouns)\$').hasMatch(noun)) {
      kind = 'text';
    } else {
      kind = 'thing';
    }
    if (kind == 'media' && !accepts('media')) continue;
    if (kind == 'text' && !accepts('text')) continue;
    if (kind == 'thing' && cat != 'visual') continue;
    // A bare number after a text noun is ambiguous ("ukuran teks 50"):
    // only small numbers are ordinals unless written "ke-/#".
    if (kind == 'text' && !explicit && n > 9) continue;
    if (matchedRef) {
      // Only collect a second ref when the prompt coordinates them:
      // "foto 1 dan foto 2", "transisi foto 1 ke foto 2".
      final gap = lower.substring(refEnd!, m.start);
      if (kind != refKind ||
          !RegExp(
            r'^\s*(?:dan|and|serta|&|,|ke|sampai|hingga|dengan|-)\s*$',
          ).hasMatch(gap)) {
        break;
      }
    }
    matchedRef = true;
    refKind = kind;
    refEnd = m.end;
    if (n <= 0) return out;
    final List<AiLayerRef> list;
    if (kind == 'media') {
      list = _sortByStart(catPool('media'));
    } else if (kind == 'text') {
      list = _sortByStart(catPool('text'));
    } else {
      list = _sortByStart(pool.where((l) => !l.isText).toList());
    }
    if (n <= list.length) add(list[n - 1]);
  }
  if (matchedRef) return out;

  // Ordinal word after a noun: "foto pertama", "teks kedua", "foto terakhir".
  final ordRe = RegExp(
    '\\b($_mediaRefNouns|$_textRefNouns|$_thingRefNouns)\\s+(${_ordinalWords.keys.join('|')})\\b',
  );
  for (final m in ordRe.allMatches(lower)) {
    final noun = m.group(1)!;
    final idx = _ordinalWords[m.group(2)]!;
    String kind;
    if (RegExp('^(?:$_mediaRefNouns)\$').hasMatch(noun)) {
      kind = 'media';
    } else if (RegExp('^(?:$_textRefNouns)\$').hasMatch(noun)) {
      kind = 'text';
    } else {
      kind = 'thing';
    }
    if (kind == 'media' && !accepts('media')) continue;
    if (kind == 'text' && !accepts('text')) continue;
    if (kind == 'thing' && cat != 'visual') continue;
    final List<AiLayerRef> list;
    if (kind == 'media') {
      list = catPool('media');
    } else if (kind == 'text') {
      list = catPool('text');
    } else {
      list = pool.where((l) => !l.isText).toList();
    }
    if (list.isEmpty) continue;
    if (idx < 0) {
      add(_latestById(list));
    } else {
      final sorted = _sortByStart(list);
      if (idx < sorted.length) add(sorted[idx]);
    }
    return out;
  }

  for (final l in pool) {
    final lab = l.label.trim().toLowerCase();
    if (lab.length >= 2 && lower.contains(lab)) {
      add(l);
      continue;
    }
    if (l.isText) {
      final t = l.text.trim().toLowerCase();
      if (t.length >= 2 && lower.contains(t)) {
        add(l);
        continue;
      }
    }
  }
  return out;
}

List<AiLayerRef> _resolveTargets(
  String lower,
  List<AiLayerRef> layers, {
  List<int>? selectedPath,
  String category = 'visual',
  bool allByDefault = false,
  bool preferSelected = true,
  List<List<int>>? focusPaths,
}) {
  final pool = _poolFor(category, layers);
  if (pool.isEmpty) return const [];
  final named = _mentionedLayers(
    lower,
    pool,
    all: layers,
    category: category,
  );
  if (named.isNotEmpty) {
    if (named.length > 1 && selectedPath != null) {
      final sel = named.where((l) => _samePath(l.path, selectedPath)).toList();
      if (sel.isNotEmpty) return sel;
    }
    return named;
  }
  // The user named a specific layer ("foto 5", "layer 4", "teks kedua") that
  // does not exist: report it instead of silently editing a different layer.
  if (_hasExplicitTargetRef(lower)) return const [];
  if (_meansAll(lower)) return pool;
  if (preferSelected && selectedPath != null) {
    final sel = pool.where((l) => _samePath(l.path, selectedPath)).toList();
    if (sel.isNotEmpty) return sel;
  }
  if (focusPaths != null && focusPaths.isNotEmpty) {
    final focused = pool
        .where((l) => focusPaths.any((p) => _samePath(p, l.path)))
        .toList();
    if (focused.isNotEmpty) return focused;
  }
  final sorted = _sortByStart(pool);
  if (_hasWord(lower, ['pertama', 'first'])) return [sorted.first];
  if (_hasWord(lower, ['terakhir', 'last', 'terbaru', 'newest'])) {
    return [_latestById(pool)];
  }
  if (_hasWord(lower, ['kedua', 'second']) && sorted.length > 1) {
    return [sorted[1]];
  }
  if (allByDefault) return pool;
  return [_latestById(pool)];
}

/// Removes layers that are already inside another target layer (a parent removes children).
List<AiLayerRef> _topTargets(List<AiLayerRef> targets) {
  final out = <AiLayerRef>[];
  for (final t in targets) {
    final covered = out.any((o) => _isPrefixPath(o.path, t.path));
    if (!covered) out.add(t);
  }
  return out;
}

String _fmtSecs(int ms) =>
    '${(ms / 1000).toStringAsFixed(ms % 1000 == 0 ? 0 : 1)} dtk';

String _hexColor(List<double> c) {
  String h(double v) =>
      (v.clamp(0.0, 1.0) * 255).round().toRadixString(16).padLeft(2, '0');
  return '#${h(c[0])}${h(c[1])}${h(c[2])}';
}

bool _hasColorCue(String lower) =>
    _hasWord(lower, [
      'warna',
      'warnai',
      'berwarna',
      'color',
      'colour',
      'colored',
      'tint',
      'neon',
      'pewarnaan',
      'diwarnai',
      'mewarnai',
    ]) ||
    RegExp(
      r'\b(?:jadi|menjadi)\s+(?:warna\s+)?(merah|biru|hijau|kuning|putih|hitam|pink|ungu|oranye|orange|emas|gold|cyan|toska|abu-abu|abu|maroon|coklat|cokelat|neon)\b',
    ).hasMatch(lower);

bool _hasNeonCue(String lower) =>
    RegExp(r'\b(neon|glow|glowing|bersinar|bercahaya)\b').hasMatch(lower);

String? _parseTextAlign(String lower) {
  if (RegExp(
    r'\brata\s*[- ]?\s*kiri\b|\balign\s*[=:]?\s*left\b|\bleft\s+align\b|\bjustify\s+left\b',
  ).hasMatch(lower)) {
    return 'left';
  }
  if (RegExp(
    r'\brata\s*[- ]?\s*kanan\b|\balign\s*[=:]?\s*right\b|\bright\s+align\b',
  ).hasMatch(lower)) {
    return 'right';
  }
  if (RegExp(
    r'\brata\s*[- ]?\s*(tengah|center)\b|\balign\s*[=:]?\s*center\b|\bcenter\s+align\b',
  ).hasMatch(lower)) {
    return 'center';
  }
  return null;
}

class _PlaceSpec {
  const _PlaceSpec({this.x, this.y, this.pxX, this.pxY});
  final double? x;
  final double? y;
  final double? pxX;
  final double? pxY;
  bool get isEmpty => x == null && y == null && pxX == null && pxY == null;
}

double? _coordAfter(String s, String axis) {
  final m = RegExp(
    '(?:^|[^a-z])$axis\\s*(?:[:=]|di|ke)?\\s*(-?\\d+(?:[.,]\\d+)?)\\s*(?:px|piksel|pixel)?',
  ).firstMatch(s);
  if (m == null) return null;
  return double.tryParse(m.group(1)!.replaceAll(',', '.'));
}

/// Absolute placement cues (`di atas`, `pojok kanan bawah`, `tengah`, `x=.. y=..`).
_PlaceSpec _parsePlaceSpec(String lower) {
  final s = lower
      .replaceAll(RegExp(r'\brata\s*[- ]?\s*(kiri|kanan|tengah|center)\b'), ' ')
      .replaceAll(RegExp(r'\balign\s*[=:]?\s*(left|right|center)\b'), ' ')
      .replaceAll(RegExp(r'\b(left|right|center)\s+align\b'), ' ');
  final hasLeft = _hasWord(s, ['kiri', 'left']);
  final hasRight = _hasWord(s, ['kanan', 'right']);
  final hasTop = _hasWord(s, ['atas', 'top']);
  final hasBottom = _hasWord(s, ['bawah', 'bottom']);
  final center = _hasWord(s, [
    'tengah',
    'center',
    'tengahin',
    'ketengah',
    'middle',
  ]);
  double? fx;
  double? fy;
  if (hasLeft) {
    fx = 0.2;
  } else if (hasRight) {
    fx = 0.8;
  } else if (center) {
    fx = 0.5;
  }
  if (hasTop) {
    fy = 0.15;
  } else if (hasBottom) {
    fy = 0.85;
  } else if (center) {
    fy = 0.5;
  }
  return _PlaceSpec(
    x: fx,
    y: fy,
    pxX: _coordAfter(s, 'x'),
    pxY: _coordAfter(s, 'y'),
  );
}

String _googleFont(String family, String weight) =>
    'googlefonts?name=$family&weight=$weight';

String _fontFamilyFrom(String font) {
  final m = RegExp(r'name=([^&]+)').firstMatch(font);
  if (m != null) {
    try {
      return Uri.decodeComponent(m.group(1)!);
    } catch (_) {
      return m.group(1)!;
    }
  }
  return 'Roboto';
}

String? _fontWeightFrom(String font) {
  final m = RegExp(r'weight=(\d+)').firstMatch(font);
  return m?.group(1);
}

const _fontFamilies = <String, String>{
  'bebas neue': 'Bebas Neue',
  'permanent marker': 'Permanent Marker',
  'press start 2p': 'Press Start 2P',
  'dancing script': 'Dancing Script',
  'playfair display': 'Playfair Display',
  'great vibes': 'Great Vibes',
  'fjalla one': 'Fjalla One',
  'open sans': 'Open Sans',
  'work sans': 'Work Sans',
  'comic neue': 'Comic Neue',
  'montserrat': 'Montserrat',
  'quicksand': 'Quicksand',
  'pacifico': 'Pacifico',
  'bangers': 'Bangers',
  'satisfy': 'Satisfy',
  'caveat': 'Caveat',
  'poppins': 'Poppins',
  'oswald': 'Oswald',
  'anton': 'Anton',
  'inter': 'Inter',
  'lato': 'Lato',
  'raleway': 'Raleway',
  'lobster': 'Lobster',
  'ubuntu': 'Ubuntu',
  'nunito': 'Nunito',
  'archivo': 'Archivo',
  'rubik': 'Rubik',
  'roboto': 'Roboto',
};

final _fontKeysLongFirst = _fontFamilies.keys.toList()
  ..sort((a, b) => b.length.compareTo(a.length));

String? _fontFamilyCue(String lower) {
  if (!_hasWord(lower, ['font', 'huruf', 'typeface'])) return null;
  for (final k in _fontKeysLongFirst) {
    if (RegExp('(^|[^a-z])${RegExp.escape(k)}([^a-z]|\$)').hasMatch(lower)) {
      return _fontFamilies[k];
    }
  }
  return null;
}

String? _fontWeightCue(String lower) {
  final w = _numAfter(lower, ['weight', 'berat huruf', 'berat font']);
  if (w != null && w >= 100 && w <= 900) return w.round().toString();
  if (_hasWord(lower, ['tebal', 'bold', 'berat', 'heavy', 'black'])) return '900';
  if (_hasWord(lower, ['tipis', 'thin', 'light', 'ringan'])) return '300';
  if (_hasWord(lower, ['regular', 'normal', 'biasa'])) return '400';
  return null;
}

/// True when a percentage names the resulting size ("jadi 80%", "ke 150%").
bool _percentIsResult(String lower) => RegExp(
  r'\b(?:jadi|menjadi|ke|to|hingga|sampai)\s+(?:ukuran\s+|skala\s+|size\s+)?\d+(?:[.,]\d+)?\s*%',
).hasMatch(lower);

double? _xMultiplier(String lower) {
  final m = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*(?:x|kali)\b',
  ).firstMatch(lower);
  if (m == null) return null;
  final v = double.tryParse(m.group(1)!.replaceAll(',', '.'));
  return v != null && v > 0 ? v : null;
}

/// Absolute text size from `ukuran 120`, `perbesar`/`perkecil`, etc.
double? _textSizeFor(String lower, double current) {
  final cur = current > 0 ? current : 72.0;
  final sizeNum = _numAfter(lower, [
    'ukuran huruf',
    'ukuran font',
    'ukuran',
    'size',
  ]);
  if (sizeNum != null && sizeNum >= 8) {
    return sizeNum.clamp(8.0, 400.0).toDouble();
  }
  final enlarge = RegExp(
    r'\b(perbesar|besarkan|besar(?:in)?|gede(?:in)?|jumbo|lebih\s+besar)\b',
  ).hasMatch(lower);
  final shrink = RegExp(
    r'\b(perkecil|kecilkan|kecil(?:in)?|lebih\s+kecil)\b',
  ).hasMatch(lower);
  if (enlarge || shrink) {
    final xf = _xMultiplier(lower);
    double f;
    if (xf != null) {
      f = xf;
    } else {
      final pct = parseAiPercent(lower);
      if (pct != null) {
        if (_percentIsResult(lower)) {
          f = pct;
        } else {
          f = enlarge ? 1 + pct : math.max(0.1, 1 - pct);
        }
      } else {
        f = enlarge ? 1.25 : 0.8;
      }
    }
    return (cur * f).clamp(8.0, 400.0).toDouble();
  }
  return null;
}

int? _startMsFrom(String lower) {
  final m = RegExp(
    r'\b(?:mulai|start|awal(?:nya)?)\s*(?:dari|di|pada|ke)?\s*',
  ).firstMatch(lower);
  if (m == null) return null;
  return parseAiMs(lower.substring(m.end));
}

int? _durationMsFrom(String lower) {
  final m = RegExp(
    r'\b(?:selama|durasi(?:nya)?|duration|panjang(?:nya)?)\s*(?:jadi|menjadi|ke|=|:)?\s*',
  ).firstMatch(lower);
  if (m != null) {
    final ms = parseAiMs(lower.substring(m.end));
    if (ms != null) return ms;
  }
  return parseAiMs(lower);
}

String? _fadeModeIn(String lower) {
  final fade =
      RegExp(r'\bfade\s*-?\s*(in|out)?\b|\bpudar\b').firstMatch(lower) != null;
  if (!fade) return null;
  final hasIn = RegExp(
    r'\bfade\s*-?\s*in\b|\bfadein\b|\bmuncul\b|\bmasuk\b',
  ).hasMatch(lower);
  final hasOut = RegExp(
    r'\bfade\s*-?\s*out\b|\bfadeout\b|\bmenghilang\b|\bkeluar\b',
  ).hasMatch(lower);
  if (hasIn && !hasOut) return 'in';
  if (hasOut && !hasIn) return 'out';
  return 'both';
}

List<(double, double)> _fadeOpacityKeys(int span, int fadeMs, String mode) {
  final frac = (fadeMs / span).clamp(0.03, 0.45);
  return switch (mode) {
    'in' => [(0.0, 0.0), (frac, 1.0)],
    'out' => [(0.0, 1.0), (1.0 - frac, 1.0), (1.0, 0.0)],
    _ => [(0.0, 0.0), (frac, 1.0), (1.0 - frac, 1.0), (1.0, 0.0)],
  };
}

Map<String, Object?> _setTextOp(
  List<int> path, {
  String? content,
  double? size,
  String? align,
  String? font,
}) {
  final op = <String, Object?>{'op': 'set_text', 'path': List<int>.from(path)};
  if (content != null) op['content'] = content;
  if (size != null) op['size'] = size;
  if (align != null) op['align'] = align;
  if (font != null) op['font'] = font;
  return op;
}

List<List<int>> _targetPaths(List<AiLayerRef> targets) => [
  for (final t in targets) List<int>.from(t.path),
];

List<int>? _selectFor(List<AiLayerRef> targets) =>
    targets.length == 1 ? List<int>.from(targets.single.path) : null;

/// Adds a new text layer with the requested style, position, glow and fade.
AiPlan? _planAddText(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required int projectDurationMs,
  required int sceneWidth,
  required int sceneHeight,
}) {
  if (!_isAddTextIntent(p, lower)) return null;
  final content = _extractNewTextContent(p) ?? 'JUDUL';
  final neon = _hasNeonCue(lower);
  var color = const [1.0, 1.0, 1.0, 1.0];
  if (_hasColorCue(lower) || neon) {
    color = List<double>.from(
      parseAiColor(p) ?? (neon ? _neonColor : const [1.0, 1.0, 1.0, 1.0]),
    );
  }
  var size = 72.0;
  final sizeNum = _numAfter(lower, [
    'ukuran huruf',
    'ukuran font',
    'ukuran',
    'size',
  ]);
  if (sizeNum != null && sizeNum >= 8) {
    size = sizeNum;
  } else if (RegExp(r'\b(jumbo|gede|besar banget|sangat besar)\b').hasMatch(lower)) {
    size = 140;
  } else if (_hasWord(lower, ['besar', 'big', 'large'])) {
    size = 100;
  } else if (_hasWord(lower, ['kecil', 'small'])) {
    size = 44;
  }
  size = size.clamp(8.0, 400.0).toDouble();
  final align = _parseTextAlign(lower) ?? 'center';
  final family = _fontFamilyCue(lower) ?? 'Roboto';
  final weight = _fontWeightCue(lower) ?? '900';
  final start = math.max(0, _startMsFrom(lower) ?? 0);
  final durMs = _durationMsFrom(lower);
  var end = durMs != null
      ? start + math.max(100, durMs)
      : math.max(projectDurationMs, 2500);
  if (end <= start) end = start + 500;
  final newId = maxLayerId(layers) + 1;
  final ops = <Map<String, Object?>>[
    {
      'op': 'add_text',
      'parent': const <int>[],
      'start_ms': start,
      'end_ms': end,
      'content': content,
      'size': size,
      'align': align,
      'color': color,
      'font': _googleFont(family, weight),
    },
  ];
  final place = _parsePlaceSpec(lower);
  if (!place.isEmpty) {
    final x = place.pxX ?? (place.x ?? 0.5) * sceneWidth;
    final y = place.pxY ?? (place.y ?? 0.5) * sceneHeight;
    ops.add({
      'op': 'set_value',
      'path': [newId],
      'prop': 'location',
      'value': [x.toDouble(), y.toDouble(), 0.0],
      'at': 0.0,
    });
  }
  if (neon) {
    final radius = _numAfter(lower, ['radius', 'glow', 'cahaya']);
    ops.addAll(
      _effectOpsOnPath([newId], _fxGlow, {
        'radius': [
          radius != null && radius > 0
              ? radius.clamp(10.0, 400.0).toDouble()
              : 90.0,
        ],
        'alpha': [0.95],
        'hardness': [0.5],
        'color': color,
        'blendMode': [2.0],
      }),
    );
  }
  final int span = (end - start).toInt();
  final fadeMs = parseAiMs(lower) ?? 500;
  final fadeMode = _fadeModeIn(lower);
  if (fadeMode != null && span > 0) {
    ops.addAll(
      _opacityOps(
        [newId],
        _fadeOpacityKeys(span, fadeMs.clamp(50, 3000).toInt(), fadeMode),
      ),
    );
  }
  if (_hasWord(lower, ['shake', 'getar', 'goyang'])) {
    ops.addAll(_effectOpsOnPath([newId], _fxShake, const {}));
  }
  final extras = <String>[
    if (neon) 'glow neon',
    if (fadeMode != null)
      fadeMode == 'both'
          ? 'fade in/out'
          : 'fade $fadeMode',
    if (_hasWord(lower, ['shake', 'getar', 'goyang'])) 'getar',
  ];
  return AiPlan(
    steps: [AiPlanStep('AI menambahkan teks "$content"...', ops)],
    summary:
        'Teks "$content" ditambahkan ke project${extras.isEmpty ? '' : ' dengan ${extras.join(', ')}'}.',
    previewAtMs: (start + 300).clamp(0, math.max(start + 1, end - 1)).toInt(),
    selectPath: [newId],
    targets: [
      [newId],
    ],
  );
}

/// Changes the wording and/or style of an existing text layer:
/// `ubah teks "Halo" jadi "Hai"`, `ganti tulisan halo menjadi hai`.
AiPlan? _planEditText(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
  required int sceneWidth,
  required int sceneHeight,
}) {
  if (!_hasTextNoun(lower)) return null;
  if (!RegExp(
    r'\b(ubah|ganti|rubah|edit|change|set|update|gantiin)\b',
  ).hasMatch(lower)) {
    return null;
  }
  final sep = RegExp(
    r'\b(?:jadi|menjadi|jadiin|to)\b',
    caseSensitive: false,
  ).firstMatch(p);
  if (sep == null) return null;
  final left = p.substring(0, sep.start);
  final right = p.substring(sep.end);
  if (RegExp(
    r'\b(warna|warnai|berwarna|ukuran|font|huruf|posisi|letak|opacity|durasi|kecepatan|efek|nama|label|background|latar|skala|scale|style|gaya|rata|align)\b',
  ).hasMatch(left.toLowerCase())) {
    return null; // style/rename command, not a content change
  }
  String content;
  final qRight = _quotedStrings(right);
  if (qRight.isNotEmpty) {
    content = qRight.last.trim();
  } else {
    content = right
        .trim()
        .replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '')
        .trim();
    content = _stripStyleTail(content).trim();
  }
  if (content.isEmpty) return null;
  if (content.length > 120) content = content.substring(0, 120);
  final targetHint = left.toLowerCase();
  final targets = _resolveTargets(
    targetHint,
    layers,
    selectedPath: selectedPath,
    category: 'text',
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Belum ada layer teks yang bisa diubah isinya.',
    );
  }
  final align = _parseTextAlign(lower);
  final colorCue = _hasColorCue(lower);
  final color = colorCue ? parseAiColor(p) : null;
  final neon = _hasNeonCue(lower);
  final place = _parsePlaceSpec(lower);
  final ops = <Map<String, Object?>>[];
  for (final l in targets) {
    final newSize = _textSizeFor(lower, l.textSize);
    final newFont = _fontForExisting(l, lower);
    ops.add(
      _setTextOp(
        l.path,
        content: content,
        size: newSize,
        align: align,
        font: newFont,
      ),
    );
    if (color != null) {
      ops.addAll(_staticOps(l.path, 'fill_color', color));
    }
    if (!place.isEmpty) {
      final cur = l.location.length >= 3
          ? l.location
          : [sceneWidth / 2, sceneHeight / 2, 0.0];
      final x = place.pxX ?? (place.x != null ? place.x! * sceneWidth : cur[0]);
      final y = place.pxY ?? (place.y != null ? place.y! * sceneHeight : cur[1]);
      ops.addAll(_staticOps(l.path, 'location', [x, y, cur[2]]));
    }
    if (neon) {
      final gcolor = color ?? (l.fillColor.length == 4 ? l.fillColor : _neonColor);
      ops.addAll(_effectOps(l, _fxGlow, {'color': gcolor}));
    }
  }
  final first = targets.first.displayName;
  final multi = targets.length > 1;
  final extras = <String>[
    if (align != null) 'rata $align',
    if (color != null) 'warna ${_hexColor(color)}',
    if (neon) 'glow',
    if (!place.isEmpty) 'posisi baru',
  ];
  return AiPlan(
    steps: [
      AiPlanStep(
        multi ? 'AI mengubah ${targets.length} teks...' : 'AI mengubah teks "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '${targets.length} teks diubah menjadi "$content"${extras.isEmpty ? '' : ' (${extras.join(', ')})'}.'
        : 'Teks "$first" diubah menjadi "$content"${extras.isEmpty ? '' : ' (${extras.join(', ')})'}.',
    selectPath: multi ? null : List<int>.from(targets.single.path),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

String? _fontForExisting(AiLayerRef l, String lower) {
  final fam = _fontFamilyCue(lower);
  final wt = _fontWeightCue(lower);
  if (fam == null && wt == null) return null;
  return _googleFont(
    fam ?? _fontFamilyFrom(l.textFont),
    wt ?? _fontWeightFrom(l.textFont) ?? '400',
  );
}

/// Changes the color (and optional glow) of text or media/shape layers.
AiPlan? _planColor(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!_hasColorCue(lower)) return null;
  if (RegExp(r'\b(background|latar(?:\s+belakang)?|bg|kanvas|backdrop)\b').hasMatch(lower)) {
    return null; // background handled separately
  }
  final color = parseAiColor(p);
  if (color == null) return null;
  final neon = _hasNeonCue(lower);
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final ops = <Map<String, Object?>>[];
  for (final l in targets) {
    ops.addAll(_staticOps(l.path, 'fill_color', color));
    if (neon && l.kind != 'audio') {
      final radius = _numAfter(lower, ['radius', 'glow']);
      ops.addAll(
        _effectOps(l, _fxGlow, {
          'color': color,
          'radius': [
            radius != null && radius > 0
                ? radius.clamp(10.0, 400.0).toDouble()
                : 90.0,
          ],
          'alpha': [0.95],
        }),
      );
    }
  }
  final hex = _hexColor(color);
  final multi = targets.length > 1;
  final what = targets.every((t) => t.isText) ? 'Teks' : 'Layer';
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mewarnai ${targets.length} layer...'
            : 'AI mewarnai "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '$what ${targets.map((t) => '"${t.displayName}"').join(', ')} diubah ke warna $hex${neon ? ' dengan glow neon' : ''}.'
        : '$what "$first" diubah ke warna $hex${neon ? ' dengan efek glow neon' : ''}.',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Text alignment, font family/weight and font size for existing text layers.
AiPlan? _planTextStyle(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  final align = _parseTextAlign(lower);
  final family = _fontFamilyCue(lower);
  final weight = _fontWeightCue(lower);
  final hasFontCue =
      _hasWord(lower, ['font', 'huruf', 'typeface']) ||
      family != null ||
      weight != null;
  final hasSizeCue = RegExp(
    r'\b(ukuran|size|perbesar|perkecil|besarkan|kecilkan|besar|kecil|jumbo|gede)\b',
  ).hasMatch(lower);
  if (align == null && !hasFontCue && !hasSizeCue) return null;
  final explicitText =
      _hasTextNoun(lower) || align != null || hasFontCue;
  final category = explicitText ? 'text' : _categoryOf(lower);
  final raw = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: category,
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  final targets = raw.where((l) => l.isText).toList();
  if (targets.isEmpty) {
    if (explicitText && _poolFor('text', layers).isEmpty) {
      return const AiPlan(
        steps: [],
        summary:
            'Belum ada layer teks untuk diatur. Tambahkan teks dulu, misalnya: tambahkan judul "Halo".',
      );
    }
    return null;
  }
  final ops = <Map<String, Object?>>[];
  final changes = <String>[];
  final sizes = <int>[];
  for (final l in targets) {
    final newSize = _textSizeFor(lower, l.textSize);
    final newFont = _fontForExisting(l, lower);
    if (newSize == null && align == null && newFont == null) continue;
    if (newSize != null) sizes.add(newSize.round());
    ops.add(_setTextOp(l.path, size: newSize, align: align, font: newFont));
  }
  if (ops.isEmpty) return null;
  if (align != null) changes.add('rata $align');
  if (sizes.isNotEmpty) {
    changes.add(
      sizes.length > 1
          ? 'ukuran ${sizes.join(', ')}'
          : 'ukuran ${sizes.first}',
    );
  }
  if (family != null || weight != null) {
    final fam = family ?? _fontFamilyFrom(targets.first.textFont);
    final wt = weight ?? _fontWeightFrom(targets.first.textFont) ?? '400';
    changes.add('font $fam $wt');
  }
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mengatur gaya ${targets.length} teks...'
            : 'AI mengatur gaya teks "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '${targets.length} teks diperbarui (${changes.join(', ')}).'
        : 'Teks "$first" diperbarui (${changes.join(', ')}).',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Moves layers: relative (`geser kanan 100`) or absolute (`taruh di tengah`).
AiPlan? _planPosition(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
  required int sceneWidth,
  required int sceneHeight,
}) {
  final s = lower
      .replaceAll(RegExp(r'\brata\s*[- ]?\s*(kiri|kanan|tengah|center)\b'), ' ')
      .replaceAll(RegExp(r'\balign\s*[=:]?\s*(left|right|center)\b'), ' ')
      .replaceAll(RegExp(r'\b(left|right|center)\s+align\b'), ' ');
  final isRelative =
      RegExp(
        r'\b(geser|geserkan|geserin|shift|dorong|move\s+by)\b',
      ).hasMatch(s) ||
      RegExp(
        r'\b(naik(?:kan)?|turun(?:kan)?|up|down)\b\s*(?:sekitar\s*)?\d',
      ).hasMatch(s) ||
      (RegExp(r'\b(kanan|kiri|right|left)\b\s*\d').hasMatch(s) &&
          !RegExp(r'\b(ke|di)\b').hasMatch(s));
  final hasXY =
      RegExp(
        r'(?:^|[^a-z])x\s*(?:[:=]|di|ke)?\s*-?\d+(?:[.,]\d+)?',
      ).hasMatch(s) &&
      RegExp(
        r'(?:^|[^a-z])y\s*(?:[:=]|di|ke)?\s*-?\d+(?:[.,]\d+)?',
      ).hasMatch(s);
  final hasPlacement =
      RegExp(
        r'\b(pindah(?:kan)?|taruh(?:kan)?|letak(?:kan)?|posisi(?:kan)?|move|place|put|center(?:kan)?|tengahin)\b',
      ).hasMatch(s) ||
      RegExp(
        r'\b(ke|di)\s+(kiri|kanan|atas|bawah|tengah|pojok|center|top|bottom|left|right)\b',
      ).hasMatch(s) ||
      hasXY;
  if (!isRelative && !hasPlacement) return null;
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final multi = targets.length > 1;

  if (isRelative) {
    var dx = 0.0;
    var dy = 0.0;
    final defaultX = math.max(24.0, sceneWidth * 0.1);
    final defaultY = math.max(24.0, sceneHeight * 0.1);
    final shiftAmt = _numAfter(s, [
      'geser',
      'geserkan',
      'geserin',
      'shift',
      'dorong',
    ]);
    final dirRe = RegExp(
      r'\b(kanan|kiri|atas|bawah|naik|turun|right|left|up|down)\b(?:\s*(?:sekitar|sebesar|jauh))?\s*(\d+(?:[.,]\d+)?)?\s*(?:px|piksel|pixel)?',
    );
    var usedShift = false;
    var any = false;
    for (final m in dirRe.allMatches(s)) {
      final d = m.group(1)!;
      final horiz =
          d == 'kanan' || d == 'kiri' || d == 'right' || d == 'left';
      double? amt = double.tryParse((m.group(2) ?? '').replaceAll(',', '.'));
      if (amt == null && shiftAmt != null && !usedShift) {
        amt = shiftAmt;
        usedShift = true;
      }
      final a = amt ?? (horiz ? defaultX : defaultY);
      any = true;
      switch (d) {
        case 'kanan':
        case 'right':
          dx += a;
        case 'kiri':
        case 'left':
          dx -= a;
        case 'turun':
        case 'down':
          dy += a;
        default:
          dy -= a; // atas / naik / up
      }
    }
    if (!any) {
      for (final m in RegExp(
        r'\b(naik(?:kan)?|turun(?:kan)?)\b\s*(?:sekitar\s*)?(-?\d+(?:[.,]\d+)?)',
      ).allMatches(s)) {
        final v = double.tryParse(m.group(2)!.replaceAll(',', '.'))?.abs();
        final up = m.group(1)!.startsWith('naik');
        dy += up ? -(v ?? defaultY) : (v ?? defaultY);
        any = true;
      }
    }
    if (!any || (dx == 0 && dy == 0)) return null;
    final ops = [
      for (final l in targets)
        {
          'op': 'translate',
          'path': List<int>.from(l.path),
          'by': [dx, dy, 0.0],
        },
    ];
    final first = targets.first.displayName;
    return AiPlan(
      steps: [
        AiPlanStep(
          multi
              ? 'AI menggeser ${targets.length} layer...'
              : 'AI menggeser "$first"...',
          ops,
        ),
      ],
      summary: multi
          ? '${targets.length} layer digeser (${dx.round()}, ${dy.round()}) px.'
          : 'Layer "$first" digeser (${dx.round()}, ${dy.round()}) px.',
      selectPath: _selectFor(targets),
      clearSelection: multi,
      targets: _targetPaths(targets),
      previewAtMs: null,
    );
  }

  final place = _parsePlaceSpec(lower);
  if (place.isEmpty) return null;
  final ops = <Map<String, Object?>>[];
  for (final l in targets) {
    final cur = l.location.length >= 3
        ? l.location
        : [sceneWidth / 2, sceneHeight / 2, 0.0];
    final x = place.pxX ?? (place.x != null ? place.x! * sceneWidth : cur[0]);
    final y = place.pxY ?? (place.y != null ? place.y! * sceneHeight : cur[1]);
    ops.addAll(_staticOps(l.path, 'location', [x, y, cur[2]]));
  }
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI memindahkan ${targets.length} layer...'
            : 'AI memindahkan "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '${targets.length} layer dipindahkan ke posisi baru.'
        : 'Layer "$first" dipindahkan ke posisi baru.',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Relative scale for non-text layers (or `skala`/`scale` on anything).
AiPlan? _planSizeScale(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  final cue = RegExp(
    r'\b(perbesar|perkecil|besarkan|kecilkan|besarin|kecilin|skala|scale|zoom\s+in|zoom\s+out|lebih\s+besar|lebih\s+kecil)\b',
  ).hasMatch(lower);
  if (!cue) return null;
  final shrinkCue = RegExp(
    r'\b(perkecil|kecilkan|kecilin|zoom\s+out|mengecil|lebih\s+kecil)\b',
  ).hasMatch(lower);
  final enlargeCue = RegExp(
    r'\b(perbesar|besarkan|besarin|zoom\s+in|membesar|lebih\s+besar)\b',
  ).hasMatch(lower);
  final xf = _xMultiplier(lower);
  final pct = parseAiPercent(lower);
  final bare = _numAfter(lower, [
    'skala',
    'scale',
    'perbesar',
    'perkecil',
    'besarkan',
    'kecilkan',
  ]);
  double? factor;
  if (xf != null) {
    factor = xf;
  } else if (pct != null) {
    if (_percentIsResult(lower)) {
      factor = pct;
    } else if (enlargeCue && !shrinkCue) {
      factor = 1 + pct;
    } else if (shrinkCue && !enlargeCue) {
      factor = math.max(0.05, 1 - pct);
    } else {
      factor = pct;
    }
  } else if (bare != null && bare > 0) {
    factor = bare > 10 ? bare / 100.0 : bare;
  } else if (enlargeCue && !shrinkCue) {
    factor = 1.25;
  } else if (shrinkCue && !enlargeCue) {
    factor = 0.8;
  }
  if (factor == null || !factor.isFinite || factor <= 0) return null;
  factor = factor.clamp(0.05, 20.0).toDouble();
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final ops = [
    for (final l in targets)
      {
        'op': 'scale_by',
        'path': List<int>.from(l.path),
        'by': [factor, factor],
      },
  ];
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  final what = factor >= 1 ? 'diperbesar' : 'diperkecil';
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI menskalakan ${targets.length} layer...'
            : 'AI menskalakan "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '${targets.length} layer $what ${factor.toStringAsFixed(2)}x.'
        : 'Layer "$first" $what ${factor.toStringAsFixed(2)}x.',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Opacity / transparency changes.
AiPlan? _planOpacity(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!RegExp(
    r'\b(opacity|opasitas|transparan|transparansi|transparency|alpha|tembus|solid|pekat)\b',
  ).hasMatch(lower)) {
    return null;
  }
  final pct = parseAiPercent(lower);
  final numv = _numAfter(lower, [
    'opacity',
    'opasitas',
    'alpha',
    'transparansi',
    'transparency',
  ]);
  double? absValue;
  if (pct != null) {
    absValue = pct;
  } else if (numv != null) {
    absValue = numv > 1 ? numv / 100.0 : numv;
  } else if (_hasWord(lower, ['solid', 'pekat', 'penuh'])) {
    absValue = 1.0;
  }
  final relativeReduce =
      absValue == null &&
      (RegExp(
            r'\b(lebih\s+transparan|semi\s+transparan|agak\s+transparan|tembus)\b',
          ).hasMatch(lower) ||
          (RegExp(r'\b(kurangi|kurangin|turunkan)\b').hasMatch(lower) &&
              _hasPart(lower, ['opacity', 'opasitas', 'alpha'])));
  final relativeIncrease =
      absValue == null &&
      (RegExp(r'\b(kurangi|kurangin)\s+transparan\w*\b').hasMatch(lower) ||
          (RegExp(r'\b(tambah|tambahkan|naikkan)\b').hasMatch(lower) &&
              _hasPart(lower, ['opacity', 'opasitas', 'alpha'])));
  final bareTransparent =
      absValue == null &&
      _hasWord(lower, ['transparan', 'transparency', 'transparansi', 'tembus']);
  if (absValue == null &&
      !relativeReduce &&
      !relativeIncrease &&
      !bareTransparent) {
    return null;
  }
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final ops = <Map<String, Object?>>[];
  for (final l in targets) {
    final cur = l.opacity.clamp(0.0, 1.0).toDouble();
    double v;
    if (absValue != null) {
      v = absValue;
    } else if (relativeReduce) {
      v = (l.opacity > 0 ? l.opacity : 1.0) * 0.6;
    } else if (relativeIncrease) {
      v = (l.opacity > 0 ? l.opacity : 1.0) * 1.4;
    } else {
      v = 0.4;
    }
    v = v.clamp(0.0, 1.0).toDouble();
    if ((v - cur).abs() < 0.005) continue;
    ops.addAll(_staticOps(l.path, 'opacity', [v]));
  }
  if (ops.isEmpty) {
    final first = targets.first.displayName;
    final curPct = (targets.first.opacity.clamp(0.0, 1.0) * 100).round();
    return AiPlan(
      steps: const [],
      summary: targets.length == 1
          ? 'Opacity "$first" sudah $curPct% (tidak ada perubahan).'
          : 'Opacity ${targets.length} layer sudah sesuai (tidak ada perubahan).',
    );
  }
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  final shown = absValue != null
      ? '${(absValue.clamp(0.0, 1.0) * 100).round()}%'
      : relativeReduce
      ? 'lebih transparan'
      : relativeIncrease
      ? 'lebih solid'
      : 'transparan';
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mengatur opacity ${targets.length} layer...'
            : 'AI mengatur opacity "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? 'Opacity ${targets.length} layer diubah ($shown).'
        : 'Opacity "$first" diubah ($shown).',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

int? _durMsAfterCue(String lower) {
  final m = RegExp(
    r'\b(?:selama|durasi(?:nya)?|duration|panjang(?:nya)?)\s*(?:(?:jadi|menjadi|ke|=|:)\s*)?',
  ).firstMatch(lower);
  if (m == null) return null;
  return parseAiMs(lower.substring(m.end));
}

int? _deltaMsAfter(String lower, String cuePattern) {
  final m = RegExp(
    '(?:$cuePattern)\\b\\s*(?:durasi(?:nya)?\\s*)?(?:(?:jadi|menjadi|ke|=|:|selama)\\s*)?',
    caseSensitive: false,
  ).firstMatch(lower);
  if (m == null) return null;
  return parseAiMs(lower.substring(m.end));
}

int? _endMsFrom(String lower) {
  final m = RegExp(
    r'\b(?:selesai|berakhir|akhir(?:nya)?|end)\b\s*(?:di|pada|ke|at|=)?\s*',
  ).firstMatch(lower);
  if (m == null) return null;
  return parseAiMs(lower.substring(m.end));
}

/// Real timeline edits: absolute duration, extend/shorten, move start, set end.
AiPlan? _planTiming(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!RegExp(
    r'\b(durasi|duration|selama|perpanjang|panjangkan|perpendek|pendekkan|lebih\s+lama|lebih\s+pendek|lebih\s+singkat|tambah(?:kan)?\s+(?:durasi|waktu)|kurangi\s+(?:durasi|waktu)|longer|shorter|extend|shorten|mulai|start|selesai|berakhir|akhir(?:nya)?|end\s+at|timing|waktu\s+tayang)\b',
  ).hasMatch(lower)) {
    return null;
  }
  final durCue = RegExp(
    r'\b(perpanjang|panjangkan|lebih\s+lama|longer|extend|tambah(?:kan)?\s+(?:durasi|waktu))\b',
  ).hasMatch(lower);
  final shortCue = RegExp(
    r'\b(perpendek|perpendekkan|pendekkan|lebih\s+pendek|lebih\s+singkat|shorter|shorten|kurangi\s+(?:durasi|waktu))\b',
  ).hasMatch(lower);
  final startCue = RegExp(r'\b(mulai|start)\b').hasMatch(lower);
  final endCue = RegExp(
    r'\b(selesai|berakhir|akhir(?:nya)?|end\s+at)\b',
  ).hasMatch(lower);
  final absStart = startCue ? _startMsFrom(lower) : null;
  final absEnd = endCue ? _endMsFrom(lower) : null;
  final absDur = _durMsAfterCue(lower);
  final extendBy = durCue && !shortCue
      ? (_deltaMsAfter(
              lower,
              r'perpanjang|panjangkan|lebih\s+lama|longer|extend|tambah(?:kan)?\s+(?:durasi|waktu)',
            ) ??
            1000)
      : null;
  final shortenBy = shortCue && !durCue
      ? (_deltaMsAfter(
              lower,
              r'perpendek|perpendekkan|pendekkan|lebih\s+pendek|lebih\s+singkat|shorter|shorten|kurangi\s+(?:durasi|waktu)',
            ) ??
            1000)
      : null;
  if (absStart == null &&
      absEnd == null &&
      absDur == null &&
      extendBy == null &&
      shortenBy == null) {
    return null;
  }
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower) ||
        _hasWord(lower, ['semua', 'seluruh', 'semuanya']),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final ops = <Map<String, Object?>>[];
  final spans = <int>[];
  for (final l in targets) {
    var start = l.startMs;
    var end = l.endMs > l.startMs ? l.endMs : l.startMs + 1000;
    final oldDur = end - start;
    if (extendBy != null) {
      end = start + oldDur + math.min(math.max(10, extendBy), 3600000);
    } else if (shortenBy != null) {
      end = start + math.max(150, oldDur - shortenBy);
    } else if (absStart != null) {
      start = absStart;
      end = start + (absDur != null ? math.max(100, absDur) : oldDur);
    } else if (absDur != null) {
      end = start + math.max(100, absDur);
    } else if (absEnd != null) {
      end = absEnd;
      if (end <= start) {
        start = math.max(0, end - math.max(100, math.min(oldDur, 1000)));
        if (end <= start) end = start + 100;
      }
    }
    start = math.max(0, start);
    if (end <= start) end = start + 100;
    ops.add({
      'op': 'set_timing',
      'path': List<int>.from(l.path),
      'start_ms': start,
      'end_ms': end,
    });
    spans.add(end - start);
  }
  final multi = targets.length > 1;
  final first = targets.first;
  final s0 = ops.first['start_ms'] as int;
  final e0 = ops.first['end_ms'] as int;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mengatur durasi ${targets.length} layer...'
            : 'AI mengatur durasi "${first.displayName}"...',
        ops,
      ),
    ],
    summary: multi
        ? 'Durasi ${targets.length} layer diperbarui (${_fmtSecs(spans.reduce(math.min))}–${_fmtSecs(spans.reduce(math.max))}).'
        : 'Durasi "${first.displayName}" diatur ke ${_fmtSecs(spans.single)} (mulai ${_fmtSecs(s0)}, selesai ${_fmtSecs(e0)}).',
    previewAtMs: multi
        ? null
        : (s0 + math.min(300, math.max(1, spans.single ~/ 2)))
              .clamp(s0, math.max(s0, e0 - 1))
              .toInt(),
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Playback speed changes (Time Remapping): result is verified against the layer.
AiPlan? _planSpeed(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!RegExp(
    r'\b(kecepatan|speed|percepat|percepatan|perlambat|perlambatan|lebih\s+cepat|lebih\s+lambat|slowmo|slow\s+mo|slow|time\s*remap|retime|speed\s*up|faster|slower)\b',
  ).hasMatch(lower)) {
    return null;
  }
  final speedWord =
      RegExp(r'\b(kecepatan|speed(?!\s*up)|time\s*remap|retime)\b').hasMatch(lower);
  final faster = RegExp(
    r'\b(percepat|percepatan|lebih\s+cepat|speed\s*up|faster|cepatkan)\b',
  ).hasMatch(lower);
  final slower = RegExp(
    r'\b(perlambat|perlambatan|lebih\s+lambat|slowmo|slow\s+mo|slow|pelankan|lambatkan|slower)\b',
  ).hasMatch(lower);
  final absNum = _numAfter(lower, ['kecepatan', 'speed']);
  final pct = parseAiPercent(lower);
  final xf = _xMultiplier(lower);
  if (absNum == null && pct == null && xf == null && !faster && !slower) {
    return null;
  }
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final ops = <Map<String, Object?>>[];
  final speeds = <double>[];
  final durations = <int>[];
  for (final l in targets) {
    final cur = l.speed > 0 ? l.speed : 1.0;
    double? next;
    if (speedWord && absNum != null) {
      next = absNum > 10 ? absNum / 100.0 : absNum;
    } else if (speedWord && pct != null) {
      next = pct;
    } else if (xf != null) {
      next = cur * xf;
    } else if (pct != null) {
      next = faster
          ? cur * (1 + pct)
          : slower
          ? cur * math.max(0.1, 1 - pct)
          : cur * pct;
    } else if (faster) {
      next = cur * 1.5;
    } else if (slower) {
      next = cur * 0.7;
    }
    if (next == null || !next.isFinite) return null;
    final sp = next.clamp(0.05, 8.0).toDouble();
    final dur0 = l.durationMs > 0 ? l.durationMs : 1000;
    ops.add({
      'op': 'set_speed',
      'path': List<int>.from(l.path),
      'speed': sp,
      'from': [cur, dur0],
    });
    speeds.add(sp);
    durations.add(math.max(1, (dur0 * cur / sp).round()));
  }
  final multi = targets.length > 1;
  final first = targets.first;
  final sp0 = speeds.first;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mengubah kecepatan ${targets.length} layer...'
            : 'AI mengubah kecepatan "${first.displayName}"...',
        ops,
      ),
    ],
    summary: multi
        ? 'Kecepatan ${targets.length} layer diubah ke ${speeds.map((s) => '${s.toStringAsFixed(2)}x').join(', ')}.'
        : 'Kecepatan "${first.displayName}" diubah ke ${sp0.toStringAsFixed(2)}x (durasi ${_fmtSecs(durations.single)}).',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Project background color.
AiPlan? _planBackground(String p, String lower) {
  if (!RegExp(
    r'\b(background|bg|latar(?:\s+belakang)?|kanvas|backdrop)\b',
  ).hasMatch(lower)) {
    return null;
  }
  final color = parseAiColor(p);
  if (color == null) return null;
  return AiPlan(
    steps: [
      AiPlanStep('AI mengganti background project...', [
        {'op': 'set_scene', 'background': color},
      ]),
    ],
    summary: 'Background project diubah ke ${_hexColor(color)}.',
  );
}

/// Project title (`rename project jadi X`, `ganti nama project X`).
AiPlan? _planRenameProject(String p) {
  final patterns = <String>[
    r'\b(?:ganti|ubah|rubah|rename|set)\s+(?:nama|judul|title)\s+(?:project|proyek)\s*(?:jadi|menjadi|ke|to|=|:)?\s*(.+)$',
    r'\b(?:rename|set)\s+(?:project|proyek)\s*(?:jadi|menjadi|ke|to|=|:)?\s*(.+)$',
    r'\b(?:ganti|ubah|rubah)\s+(?:project|proyek)\s+(?:jadi|menjadi|ke|to)\s*(.+)$',
    r'\b(?:ganti|ubah|rubah)\s+judul\s+video\s+(?:jadi|menjadi|ke|to)\s*(.+)$',
  ];
  String? title;
  for (final pat in patterns) {
    final m = RegExp(pat, caseSensitive: false).firstMatch(p);
    if (m != null) {
      title = m.group(1)?.trim();
      break;
    }
  }
  if (title == null || title.isEmpty) return null;
  title = title
      .replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '')
      .trim();
  final q = _quotedStrings(p);
  if (q.isNotEmpty && p.contains(q.last)) title = q.last.trim();
  if (title.isEmpty) return null;
  if (title.length > 80) title = title.substring(0, 80);
  return AiPlan(
    steps: [
      AiPlanStep('AI mengganti nama project...', [
        {'op': 'set_scene', 'title': title},
      ]),
    ],
    summary: 'Nama project diubah menjadi "$title".',
  );
}

/// Layer label (`rename layer jadi X`, `ganti nama teks X jadi Y`).
AiPlan? _planRenameLayer(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  final m = RegExp(
    r'''(?:\b(?:rename|namai|beri\s+nama|kasih\s+nama)\b|\b(?:ganti|ubah|rubah)\s+nama\b)\s*(?:(?:layer|teks|tulisan|foto|video|gambar)\s*(?:#?\s*\d+)?\s*)?(?:(?:ini|itu|tersebut|terpilih|yang\s+(?:dipilih|terpilih))\s*)?(?:jadi|menjadi|ke|to|=|:)?\s*(.+)$''',
    caseSensitive: false,
  ).firstMatch(p);
  if (m == null) return null;
  final labelStart = math.max(0, m.end - (m.group(1) ?? '').length);
  var raw = (m.group(1) ?? '').trim();
  if (raw.isEmpty) return null;
  var label = raw
      .replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '')
      .trim();
  final q = _quotedStrings(raw);
  if (q.isNotEmpty) label = q.last.trim();
  if (label.isEmpty) return null;
  if (label.length > 60) label = label.substring(0, 60);
  final hint = p.substring(0, labelStart).toLowerCase();
  final category = _hasTextNoun(hint) ? 'text' : 'visual';
  final targets = _resolveTargets(
    hint,
    layers,
    selectedPath: selectedPath,
    category: category,
    allByDefault: _meansAll(hint),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak ada layer yang bisa diganti namanya.',
    );
  }
  final ops = [
    for (final l in targets)
      {
        'op': 'set_label',
        'path': List<int>.from(l.path),
        'label': label,
      },
  ];
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mengganti nama ${targets.length} layer...'
            : 'AI mengganti nama layer "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '${targets.length} layer dinamai "$label".'
        : 'Layer "$first" diganti namanya menjadi "$label".',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

AiPlan? _planDuplicate(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!RegExp(
    r'\b(duplikat|duplikasi|gandakan|copy|salin|clone|dobel|duplicate|perbanyak)\b',
  ).hasMatch(lower)) {
    return null;
  }
  if (_hasColorCue(lower) &&
      !_hasTextNoun(lower) &&
      !_hasMediaNoun(lower) &&
      !RegExp(r'\blayer\b').hasMatch(lower)) {
    return null;
  }
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final cntMatch =
      RegExp(r'(\d+)\s*(?:x|kali)\b').firstMatch(lower) ??
      RegExp(
        r'\b(?:jadi|menjadi)\s*(\d+)\s*(?:salinan|copy|duplikat)\b',
      ).firstMatch(lower);
  final count = (int.tryParse(cntMatch?.group(1) ?? '') ?? 1).clamp(1, 6);
  final ops = <Map<String, Object?>>[];
  var nextId = maxLayerId(layers);
  final created = <List<int>>[];
  for (final t in targets) {
    for (var i = 0; i < count; i++) {
      ops.add({'op': 'duplicate', 'path': List<int>.from(t.path)});
      nextId += 1;
      created.add([nextId]);
    }
  }
  final summary = created.length == 1
      ? 'Layer "${targets.first.displayName}" diduplikasi (layer baru #${created.single.last}).'
      : '${created.length} salinan dibuat dari ${targets.length} layer.';
  return AiPlan(
    steps: [AiPlanStep('AI menduplikasi layer...', ops)],
    summary: summary,
    selectPath: List<int>.from(created.last),
    targets: created,
  );
}

AiPlan? _planDelete(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!RegExp(
    r'\b(hapus|hapuskan|delete|remove|buang|singkirkan|hilangkan|hilangin|bersihkan|coret)\b',
  ).hasMatch(lower)) {
    return null;
  }
  if (RegExp(
    r'\b(efek|effect|efeknya|keyframe|animasi|background|latar|warna|durasi|kecepatan|opacity)\b',
  ).hasMatch(lower)) {
    return null;
  }
  final raw = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  final targets = _topTargets(raw);
  if (targets.isEmpty) return null;
  final named = _mentionedLayers(lower, layers);
  final selectedHit =
      selectedPath != null &&
      targets.any((t) => _isPrefixPath(t.path, selectedPath));
  final explicit =
      named.isNotEmpty ||
      selectedHit ||
      _meansAll(lower) ||
      _hasTextNoun(lower) ||
      _hasMediaNoun(lower) ||
      RegExp(r'\b(ini|itu|terpilih|tersebut)\b').hasMatch(lower);
  if (!explicit) return null;
  final ops = [
    for (final t in targets)
      {'op': 'remove', 'path': List<int>.from(t.path)},
  ];
  final removedSelected =
      selectedPath != null &&
      targets.any((t) => _isPrefixPath(t.path, selectedPath));
  final names = targets
      .take(4)
      .map((t) => '"${t.displayName}"')
      .join(', ');
  return AiPlan(
    steps: [
      AiPlanStep(
        targets.length == 1
            ? 'AI menghapus layer "${targets.single.displayName}"...'
            : 'AI menghapus ${targets.length} layer...',
        ops,
      ),
    ],
    summary: targets.length == 1
        ? 'Layer "${targets.single.displayName}" dihapus.'
        : '${targets.length} layer dihapus ($names${targets.length > 4 ? ', ...' : ''}).',
    clearSelection: removedSelected,
    clearFocus: true,
  );
}

AiPlan? _planHideShow(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (RegExp(r'\b(efek|effect|efeknya)\b').hasMatch(lower)) return null;
  final show = RegExp(
    r'\b(tampilkan|tunjukkan|munculkan|perlihatkan|show|unhide|aktifkan\s+layer|tampil\s+lagi)\b',
  ).hasMatch(lower);
  final hide = RegExp(
    r'\b(sembunyikan|sembunyiin|hide|nonaktifkan\s+layer|matikan\s+layer|disembunyikan)\b',
  ).hasMatch(lower);
  if (!show && !hide) return null;
  if (show && hide) return null;
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  if (!_meansAll(lower) &&
      _mentionedLayers(lower, layers).isEmpty &&
      selectedPath == null &&
      (focusPaths == null || focusPaths.isEmpty) &&
      !RegExp(r'\b(layer|ini|itu|tersebut|terpilih)\b').hasMatch(lower)) {
    // "tampilkan foto" with nothing selected still targets the newest photo,
    // which is useful and predictable.
  }
  final ops = [
    for (final t in targets)
      {
        'op': 'set_hidden',
        'path': List<int>.from(t.path),
        'hidden': hide,
      },
  ];
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  final verb = hide ? 'disembunyikan' : 'ditampilkan';
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI ${hide ? 'menyembunyikan' : 'menampilkan'} ${targets.length} layer...'
            : 'AI ${hide ? 'menyembunyikan' : 'menampilkan'} "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? '${targets.length} layer $verb.'
        : 'Layer "$first" $verb.',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

AiPlan? _planReorder(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  final front = RegExp(
    r'\b(paling\s+depan|ke\s+depan|bring\s+to\s+front|to\s+front|paling\s+atas|di\s+atas\s+semua|kedepan|ke\s+layer\s+teratas|terdepan|bawa\s+ke\s+depan)\b',
  ).hasMatch(lower);
  final back = RegExp(
    r'\b(paling\s+belakang|ke\s+belakang|send\s+to\s+back|to\s+back|paling\s+bawah|di\s+belakang(?:\s+semua)?|kebelakang|terbelakang|bawa\s+ke\s+belakang)\b',
  ).hasMatch(lower);
  if (!front && !back) return null;
  if (front && back) return null;
  final targets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (targets.isEmpty) return null;
  final ops = <Map<String, Object?>>[];
  var unchanged = 0;
  for (final t in targets) {
    final parent = t.path.sublist(0, t.path.length - 1);
    final sibs = layers
        .where(
          (o) =>
              o.path.length == t.path.length &&
              _samePath(o.path.sublist(0, o.path.length - 1), parent),
        )
        .toList();
    if (sibs.length < 2) {
      unchanged++;
      continue;
    }
    final idx = front ? sibs.length - 1 : 0;
    // The sibling list is top-first, so "already in this position" means
    // front -> display index 0, back -> display index len-1.
    final cur = sibs.indexWhere((o) => _samePath(o.path, t.path));
    if (cur < 0 || (front ? cur == 0 : cur == sibs.length - 1)) {
      unchanged++;
      continue;
    }
    ops.add({
      'op': 'move',
      'path': List<int>.from(t.path),
      'index': idx,
    });
  }
  final pos = front ? 'paling depan' : 'paling belakang';
  if (ops.isEmpty) {
    return AiPlan(
      steps: const [],
      summary:
          'Layer "${targets.first.displayName}" sudah berada di $pos.',
    );
  }
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI memindahkan ${ops.length} layer ke $pos...'
            : 'AI memindahkan "$first" ke $pos...',
        ops,
      ),
    ],
    summary: multi
        ? '${ops.length} layer dipindah ke $pos${unchanged > 0 ? ' ($unchanged sudah di posisi)' : ''}.'
        : 'Layer "$first" dipindah ke $pos.',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

AiPlan? _planMediaFill(
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  String? mode;
  if (RegExp(
    r'\b(stretch|regangkan|melar|paksa\s+penuh)\b',
  ).hasMatch(lower)) {
    mode = 'stretch';
  } else if (RegExp(r'\bfit\b').hasMatch(lower)) {
    mode = 'fit';
  } else if (RegExp(r'\bfill\b|\bpenuhi\b').hasMatch(lower)) {
    mode = 'fill';
  }
  if (mode == null) return null;
  if (_hasColorCue(lower) && !_hasMediaNoun(lower)) return null;
  final media = layers.where((l) => l.isMedia).toList();
  final label = mode == 'fit'
      ? 'Fit'
      : mode == 'fill'
      ? 'Fill'
      : 'Stretch';
  if (media.isEmpty) {
    return AiPlan(
      steps: const [],
      summary: 'Tidak ada foto/video untuk diubah ke mode $label.',
    );
  }
  final named = _mentionedLayers(lower, media);
  final sel = selectedPath == null
      ? const <AiLayerRef>[]
      : media.where((l) => _samePath(l.path, selectedPath)).toList();
  final focus = focusPaths == null
      ? const <AiLayerRef>[]
      : media
            .where(
              (l) => focusPaths.any((p) => _samePath(p, l.path)),
            )
            .toList();
  List<AiLayerRef> targets;
  if (named.isNotEmpty) {
    targets = named;
  } else if (_meansAll(lower)) {
    targets = media;
  } else if (sel.isNotEmpty) {
    targets = sel;
  } else if (focus.isNotEmpty) {
    targets = focus;
  } else {
    final roots = media.where((l) => l.isRoot).toList();
    targets = roots.isNotEmpty ? roots : media;
  }
  final ops = [
    for (final t in targets)
      {
        'op': 'set_media_fill',
        'path': List<int>.from(t.path),
        'mode': mode,
      },
  ];
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI mengubah mode media ${targets.length} layer ke $label...'
            : 'AI mengubah mode media "$first" ke $label...',
        ops,
      ),
    ],
    summary: multi
        ? 'Mode media ${targets.length} layer diubah ke $label.'
        : 'Mode media "$first" diubah ke $label.',
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Zoom animation (pulse) on photos or the selected layer.
AiPlan? _planZoom(
  String lower,
  List<AiLayerRef> layers, {
  required int projectDurationMs,
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  if (!RegExp(
    r'\bzoom\b|\bzoomin\b|\bzoom\s+in\b|\bzoom\s+out\b|\bken\s*burns\b',
  ).hasMatch(lower)) {
    return null;
  }
  final out = RegExp(r'\bzoom\s*-?\s*out\b').hasMatch(lower);
  final xf = _xMultiplier(lower);
  final pct = parseAiPercent(lower);
  double amount = 1.08;
  if (xf != null) {
    amount = xf.clamp(0.3, 3.0).toDouble();
  } else if (pct != null) {
    amount = _percentIsResult(lower)
        ? pct
        : out
        ? math.max(0.2, 1 - pct)
        : 1 + pct;
  } else if (out) {
    amount = 0.92;
  }
  final mediaRoots = layers.where((l) => l.isMedia && l.isRoot).toList();
  final named = _mentionedLayers(
    lower,
    layers.where((l) => l.isVisual).toList(),
    all: layers,
  );
  List<AiLayerRef> targets;
  if (named.isNotEmpty) {
    targets = named;
  } else if (_hasTextNoun(lower)) {
    targets = _resolveTargets(
      lower,
      layers,
      selectedPath: selectedPath,
      category: 'text',
      allByDefault: _meansAll(lower),
      focusPaths: focusPaths,
    );
  } else if (_meansAll(lower)) {
    targets = mediaRoots.isNotEmpty
        ? mediaRoots
        : layers.where((l) => l.isVisual && l.isRoot).toList();
  } else if (selectedPath != null) {
    final sel = layers
        .where((l) => l.isVisual && _samePath(l.path, selectedPath))
        .toList();
    targets = sel.isNotEmpty ? sel : mediaRoots;
  } else if (focusPaths != null &&
      layers.any(
        (l) => l.isVisual && focusPaths.any((p) => _samePath(p, l.path)),
      )) {
    targets = layers
        .where(
          (l) => l.isVisual && focusPaths.any((p) => _samePath(p, l.path)),
        )
        .toList();
  } else {
    targets = mediaRoots.isNotEmpty
        ? mediaRoots
        : layers.where((l) => l.isVisual && l.isRoot).toList();
  }
  if (targets.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak ada foto/video untuk diberi animasi zoom.',
    );
  }
  final ops = <Map<String, Object?>>[];
  for (final l in targets) {
    final s = l.scale.length >= 2
        ? [l.scale[0].clamp(0.1, 10.0), l.scale[1].clamp(0.1, 10.0)]
        : const [1.0, 1.0];
    ops.addAll(
      _keyedOps(l.path, 'scale', [
        (0.0, [s[0], s[1]]),
        (0.5, [s[0] * amount, s[1] * amount]),
        (1.0, [s[0], s[1]]),
      ]),
    );
  }
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  return AiPlan(
    steps: [
      AiPlanStep(
        multi
            ? 'AI menambahkan animasi zoom ke ${targets.length} layer...'
            : 'AI menambahkan animasi zoom ke "$first"...',
        ops,
      ),
    ],
    summary: multi
        ? 'Animasi zoom ${amount >= 1 ? 'in' : 'out'} diterapkan ke ${targets.length} layer.'
        : 'Animasi zoom ${amount >= 1 ? 'in' : 'out'} diterapkan ke "$first".',
    previewAtMs: projectDurationMs > 0
        ? (projectDurationMs * 0.5).round()
        : null,
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

/// Fade in / fade out via opacity keyframes.
AiPlan? _planFade(
  String lower,
  List<AiLayerRef> layers, {
  required int projectDurationMs,
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  final mode = _fadeModeIn(lower);
  if (mode == null) return null;
  if (RegExp(r'\b(antar(?:a)?|between)\b').hasMatch(lower)) return null;
  final fadeMs = (parseAiMs(lower) ?? 500).clamp(50, 3000);
  final category = _categoryOf(lower);
  final pool = _poolFor(category, layers);
  final hasExplicit =
      _hasTextNoun(lower) ||
      _hasMediaNoun(lower) ||
      _meansAll(lower) ||
      _mentionedLayers(lower, pool, all: layers, category: category)
          .isNotEmpty ||
      (selectedPath != null &&
          pool.any((l) => _samePath(l.path, selectedPath))) ||
      (focusPaths != null &&
          pool.any(
            (l) => focusPaths.any((p) => _samePath(p, l.path)),
          ));
  List<AiLayerRef> targets;
  if (hasExplicit) {
    targets = _resolveTargets(
      lower,
      layers,
      selectedPath: selectedPath,
      category: category,
      allByDefault: _meansAll(lower),
      focusPaths: focusPaths,
    );
  } else {
    targets = _rootMediaFirst(layers.where((l) => l.isMedia).toList());
  }
  targets = targets.where((l) => l.endMs > l.startMs).toList();
  if (targets.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Tidak ada layer untuk diberi efek fade.',
    );
  }
  final ops = <Map<String, Object?>>[];
  for (final l in targets) {
    ops.addAll(
      _opacityOps(
        l.path,
        _fadeOpacityKeys(l.endMs - l.startMs, fadeMs, mode),
      ),
    );
  }
  final which = mode == 'in'
      ? 'fade in'
      : mode == 'out'
      ? 'fade out'
      : 'fade in/out';
  final multi = targets.length > 1;
  final first = targets.first.displayName;
  return AiPlan(
    steps: [AiPlanStep('AI menambahkan efek $which...', ops)],
    summary: multi
        ? 'Efek $which diterapkan ke ${targets.length} layer.'
        : 'Efek $which diterapkan ke "$first".',
    previewAtMs: projectDurationMs > 0
        ? (projectDurationMs * 0.5).round()
        : null,
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

_FxDef? _fxMentioned(String lower) {
  if (RegExp(r'\b(glow|glowing|bersinar|bercahaya)\b').hasMatch(lower)) {
    return _fxGlow;
  }
  if (RegExp(r'\b(blur|buram|kabur|gaussian)\b').hasMatch(lower)) {
    return _fxBlur;
  }
  if (RegExp(r'\b(shake|getar|goyang|guncang)\b').hasMatch(lower)) {
    return _fxShake;
  }
  if (RegExp(r'\bvignette\b').hasMatch(lower)) return _fxVignette;
  if (RegExp(r'\b(invert|negative|negatif)\b').hasMatch(lower)) {
    return _fxInvert;
  }
  if (RegExp(
    r'\b(brightcont|brightness|kecerahan|kontras|contrast|lebih\s+terang|lebih\s+gelap)\b',
  ).hasMatch(lower)) {
    return _fxBrightCont;
  }
  return null;
}

String _fxParamSummary(Map<String, List<double>> o) => o.entries.map((e) {
  if (e.key == 'color' || e.key == 'overlaycolor') {
    return '${e.key} ${_hexColor(e.value)}';
  }
  return '${e.key} ${e.value.map((v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2)).join('/')}';
}).join(', ');

Map<String, List<double>> _fxOverridesFromText(
  _FxDef fx,
  String p,
  String lower,
) {
  final o = <String, List<double>>{};
  if (fx.id == _fxGlow.id) {
    final r = _numAfter(lower, ['radius', 'glow', 'cahaya']);
    if (r != null && r > 0) {
      o['radius'] = [r.clamp(5.0, 500.0).toDouble()];
    }
    if (RegExp(
      r'\b(lebih\s+terang|lebih\s+kuat|lebih\s+tebal|tambah\s+glow|perbesar\s+glow|kencang)\b',
    ).hasMatch(lower)) {
      o['alpha'] = [1.0];
      o.putIfAbsent('radius', () => [140.0]);
    } else if (RegExp(
      r'\b(kurangi|kurangin|redup|lembut|tipis|perkecil)\b',
    ).hasMatch(lower)) {
      o['alpha'] = [0.5];
      o.putIfAbsent('radius', () => [60.0]);
    }
    if (RegExp(r'\b(keras|tajam|tegas)\b').hasMatch(lower)) {
      o['hardness'] = [0.85];
    }
    final c = parseAiColor(p);
    if (c != null && (_hasColorCue(lower) || RegExp(r'\bglow\b').hasMatch(lower))) {
      o['color'] = c;
    }
  } else if (fx.id == _fxBlur.id) {
    final v = _numAfter(lower, ['strength', 'kekuatan', 'blur', 'level']);
    final pct = parseAiPercent(lower);
    double? s;
    if (v != null) {
      s = v > 1 ? v / 100.0 : v;
    } else if (pct != null) {
      s = pct;
    } else if (RegExp(
      r'\b(lebih\s+blur|lebih\s+buram|perbesar|tambah\s+blur|kencang)\b',
    ).hasMatch(lower)) {
      s = 0.35;
    } else if (RegExp(
      r'\b(kurangi|kurangin|perkecil|lembut|sedikit)\b',
    ).hasMatch(lower)) {
      s = 0.08;
    }
    if (s != null) o['strength'] = [s.clamp(0.0, 1.0).toDouble()];
  } else if (fx.id == _fxShake.id) {
    final mag = _numAfter(lower, ['mag', 'magnitude', 'kekuatan', 'kencang', 'shake']);
    final sp = _numAfter(lower, ['speed', 'kecepatan']);
    if (mag != null) o['mag'] = [mag.clamp(0.0, 500.0).toDouble()];
    if (sp != null) o['speed'] = [sp.clamp(0.0, 10.0).toDouble()];
    if (RegExp(
      r'\b(lebih\s+kencang|lebih\s+kuat|kencang|tambah\s+shake)\b',
    ).hasMatch(lower)) {
      o.putIfAbsent('mag', () => [80.0]);
      o.putIfAbsent('speed', () => [1.5]);
    } else if (RegExp(
      r'\b(lebih\s+pelan|lembut|kurangi|kecil)\b',
    ).hasMatch(lower)) {
      o.putIfAbsent('mag', () => [25.0]);
      o.putIfAbsent('speed', () => [0.6]);
    }
  } else if (fx.id == _fxVignette.id) {
    final s = _numAfter(lower, ['strength', 'kekuatan', 'vignette', 'level']);
    final pct = parseAiPercent(lower);
    if (s != null) {
      o['strength'] = [s.clamp(0.0, 1.0).toDouble()];
    } else if (pct != null) {
      o['strength'] = [pct.clamp(0.0, 1.0).toDouble()];
    } else if (RegExp(
      r'\b(lebih\s+gelap|lebih\s+kuat|tambah|kencang|pekat)\b',
    ).hasMatch(lower)) {
      o['strength'] = [1.0];
    } else if (RegExp(
      r'\b(kurangi|lembut|ringan|tipis)\b',
    ).hasMatch(lower)) {
      o['strength'] = [0.4];
    }
    if (_hasColorCue(lower)) {
      final c = parseAiColor(p);
      if (c != null) o['overlaycolor'] = c;
    }
  } else if (fx.id == _fxBrightCont.id) {
    final br = _numAfter(lower, ['brightness', 'kecerahan']);
    final ct = _numAfter(lower, ['contrast', 'kontras']);
    if (br != null) {
      o['brightness'] = [br > 1 ? br / 100.0 : br.clamp(-1.0, 1.0).toDouble()];
    }
    if (ct != null) {
      o['contrast'] = [ct > 1 ? ct / 100.0 : ct.clamp(-1.0, 1.0).toDouble()];
    }
    if (RegExp(r'\b(lebih\s+terang|lebih\s+cerah|cerahkan|lebih\s+terang)\b').hasMatch(lower)) {
      o.putIfAbsent('brightness', () => [0.2]);
    }
    if (RegExp(r'\b(lebih\s+gelap|gelapkan|redup)\b').hasMatch(lower)) {
      o.putIfAbsent('brightness', () => [-0.2]);
    }
    if (RegExp(r'\b(lebih\s+kontras|pertajam|tajamkan)\b').hasMatch(lower)) {
      o.putIfAbsent('contrast', () => [0.25]);
    }
    if (RegExp(r'\b(kurangi\s+kontras|lembut|flat)\b').hasMatch(lower)) {
      o.putIfAbsent('contrast', () => [-0.2]);
    }
  }
  return o;
}

/// Adds, updates, hides or removes an effect on the targeted layers.
AiPlan? _planEffect(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
}) {
  final effectWord = RegExp(r'\b(efek|effect|efeknya)\b').hasMatch(lower);
  final fx = _fxMentioned(lower);
  final removeCue =
      RegExp(
        r'\b(hapus|hapuskan|hilangkan|hilangin|buang|remove|tanpa)\b',
      ).hasMatch(lower) ||
      RegExp(r'\bno\s+(?:glow|blur|shake|vignette|invert)\b').hasMatch(lower);
  final hideCue = RegExp(
    r'\b(sembunyikan|sembunyiin|hide|matikan|nonaktifkan)\b',
  ).hasMatch(lower);
  final showCue = RegExp(
    r'\b(tampilkan|tunjukkan|aktifkan|nyalakan|show|unhide)\b',
  ).hasMatch(lower);

  if (fx == null) {
    if (!effectWord || !(removeCue || hideCue || showCue)) return null;
    final raw = _resolveTargets(
      lower,
      layers,
      selectedPath: selectedPath,
      category: _categoryOf(lower),
      allByDefault: _meansAll(lower),
      focusPaths: focusPaths,
    );
    final pool = raw
        .where((l) => l.kind != 'audio' && l.effects.isNotEmpty)
        .toList();
    if (pool.isEmpty) {
      return const AiPlan(
        steps: [],
        summary: 'Tidak ada efek untuk diubah pada layer yang dipilih.',
      );
    }
    final ops = <Map<String, Object?>>[];
    if (removeCue) {
      for (final l in pool) {
        for (var i = l.effects.length - 1; i >= 0; i--) {
          ops.add({
            'op': 'remove_effect',
            'path': List<int>.from(l.path),
            'index': i,
          });
        }
      }
    } else {
      final hidden = hideCue;
      for (final l in pool) {
        for (var i = 0; i < l.effects.length; i++) {
          ops.add({
            'op': 'set_effect',
            'path': List<int>.from(l.path),
            'index': i,
            'hidden': hidden,
            'params': const <Map<String, Object?>>[],
          });
        }
      }
    }
    final multi = pool.length > 1;
    final first = pool.first.displayName;
    final verb = removeCue
        ? 'dihapus'
        : hideCue
        ? 'dimatikan'
        : 'diaktifkan';
    return AiPlan(
      steps: [
        AiPlanStep(
          removeCue
              ? 'AI menghapus efek dari layer...'
              : 'AI ${hideCue ? 'mematikan' : 'mengaktifkan'} efek...',
          ops,
        ),
      ],
      summary: multi
          ? 'Semua efek di ${pool.length} layer $verb.'
          : 'Semua efek (${pool.single.effects.length}) di "$first" $verb.',
      selectPath: _selectFor(pool),
      clearSelection: multi,
      targets: _targetPaths(pool),
    );
  }

  final rawTargets = _resolveTargets(
    lower,
    layers,
    selectedPath: selectedPath,
    category: _categoryOf(lower),
    allByDefault: _meansAll(lower),
    focusPaths: focusPaths,
  );
  if (rawTargets.isEmpty) return null;
  final targets = rawTargets
      .where((l) => l.kind != 'audio' && l.kind != 'camera' && l.kind != 'null')
      .toList();
  if (targets.isEmpty) {
    return const AiPlan(
      steps: [],
      summary: 'Layer suara tidak bisa diberi efek.',
    );
  }
  final multi = targets.length > 1;
  final first = targets.first.displayName;

  if (removeCue && !hideCue) {
    final ops = <Map<String, Object?>>[];
    final hitNames = <String>[];
    for (final l in targets) {
      final idx = l.effects.lastIndexOf(fx.id);
      if (idx >= 0) {
        ops.add({
          'op': 'remove_effect',
          'path': List<int>.from(l.path),
          'index': idx,
        });
        hitNames.add(l.displayName);
      }
    }
    if (ops.isEmpty) {
      return AiPlan(
        steps: const [],
        summary:
            'Efek ${fx.label} tidak ditemukan pada ${multi ? 'layer yang dipilih' : '"$first"'}.',
      );
    }
    return AiPlan(
      steps: [
        AiPlanStep('AI menghapus efek ${fx.label}...', ops),
      ],
      summary: hitNames.length == 1
          ? 'Efek ${fx.label} dihapus dari "${hitNames.single}".'
          : 'Efek ${fx.label} dihapus dari ${hitNames.length} layer.',
      selectPath: _selectFor(targets),
      clearSelection: multi,
      targets: _targetPaths(targets),
    );
  }

  if (hideCue || showCue) {
    final hidden = hideCue;
    final ops = <Map<String, Object?>>[];
    for (final l in targets) {
      final idx = l.effects.lastIndexOf(fx.id);
      if (idx >= 0) {
        ops.add({
          'op': 'set_effect',
          'path': List<int>.from(l.path),
          'index': idx,
          'hidden': hidden,
          'params': const <Map<String, Object?>>[],
        });
      }
    }
    if (ops.isEmpty) {
      return AiPlan(
        steps: const [],
        summary: 'Efek ${fx.label} tidak ditemukan pada "$first".',
      );
    }
    return AiPlan(
      steps: [
        AiPlanStep(
          'AI ${hidden ? 'mematikan' : 'mengaktifkan'} efek ${fx.label}...',
          ops,
        ),
      ],
      summary: targets.length == 1
          ? 'Efek ${fx.label} di "$first" ${hidden ? 'dimatikan' : 'diaktifkan'}.'
          : 'Efek ${fx.label} ${hidden ? 'dimatikan' : 'diaktifkan'} di ${targets.length} layer.',
      selectPath: _selectFor(targets),
      clearSelection: multi,
      targets: _targetPaths(targets),
    );
  }

  if (!effectWord && fx.id == _fxBrightCont.id) {
    final overrides = _fxOverridesFromText(fx, p, lower);
    if (overrides.isEmpty) return null;
  }
  final overrides = _fxOverridesFromText(fx, p, lower);
  final ops = <Map<String, Object?>>[];
  var added = 0;
  var updated = 0;
  for (final l in targets) {
    final has = l.effects.contains(fx.id);
    if (has && overrides.isEmpty) continue;
    final fxOps = _effectOps(l, fx, overrides);
    if (fxOps.isEmpty) continue;
    ops.addAll(fxOps);
    if (has) {
      updated++;
    } else {
      added++;
    }
  }
  if (ops.isEmpty) {
    return AiPlan(
      steps: const [],
      summary:
          'Efek ${fx.label} sudah terpasang di "${targets.first.displayName}".',
    );
  }
  final paramText = overrides.isEmpty ? '' : ' (${_fxParamSummary(overrides)})';
  final String summary;
  if (targets.length == 1) {
    summary = added > 0
        ? 'Efek ${fx.label} ditambahkan ke "$first"$paramText.'
        : 'Efek ${fx.label} di "$first" diperbarui$paramText.';
  } else {
    summary =
        'Efek ${fx.label} diterapkan ke ${added + updated} layer${added > 0 && updated > 0 ? ' ($added baru, $updated diperbarui)' : ''}$paramText.';
  }
  return AiPlan(
    steps: [
      AiPlanStep(
        added > 0 && updated == 0
            ? 'AI menambahkan efek ${fx.label}...'
            : 'AI memperbarui efek ${fx.label}...',
        ops,
      ),
    ],
    summary: summary,
    selectPath: _selectFor(targets),
    clearSelection: multi,
    targets: _targetPaths(targets),
  );
}

AiPlan? _planTransition(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required List<int>? selectedPath,
}) {
  final trig =
      _hasWord(lower, ['transisi', 'transition', 'crossfade', 'xfade']) ||
      (RegExp(r'\bfade\b').hasMatch(lower) &&
          RegExp(r'\b(antar(?:a)?|between)\b').hasMatch(lower));
  if (!trig) return null;
  final media = layers.where((l) => l.isMedia).toList();
  final ms = parseAiMs(p);
  var overlap = ms ?? 500;
  if (ms == null) {
    if (RegExp(r'\b(cepat|quick|fast)\b').hasMatch(lower)) {
      overlap = 300;
    } else if (RegExp(r'\b(lambat|halus|smooth|slow)\b').hasMatch(lower)) {
      overlap = 800;
    }
  }
  final named = _mentionedLayers(
    lower,
    media,
    all: layers,
    category: 'media',
  );
  List<int>? first;
  List<int>? second;
  if (named.length >= 2) {
    final sorted = _sortByStart(named);
    first = List<int>.from(sorted[0].path);
    second = List<int>.from(sorted[1].path);
  } else if (named.length == 1) {
    first = List<int>.from(named.first.path);
  }
  return buildTransitionPlan(
    media,
    selectedPath: selectedPath,
    overlapMs: overlap,
    firstPath: first,
    secondPath: second,
  );
}

AiPlan? _planJj(
  String p,
  String lower,
  List<AiLayerRef> layers, {
  required int projectDurationMs,
  required int sceneWidth,
  required int sceneHeight,
  required List<int>? selectedPath,
}) {
  if (!_hasWord(lower, ['jj', 'jedag', 'jedug']) &&
      !lower.contains('jedag') &&
      !lower.contains('jedug')) {
    return null;
  }
  final media = layers.where((l) => l.isMedia).toList();
  return buildJjPlan(
    media,
    projectDurationMs: projectDurationMs,
    sceneWidth: sceneWidth,
    sceneHeight: sceneHeight,
    maxLayerId: maxLayerId(layers),
    prompt: p,
    selectedPath: selectedPath,
  );
}

/// Plans a single edit clause. Returns null when the clause is not recognised,
/// or an [AiPlan] without edits when it is recognised but cannot be done.
AiPlan? _planClause(
  String clause,
  List<AiLayerRef> layers, {
  required int projectDurationMs,
  required List<int>? selectedPath,
  required List<List<int>>? focusPaths,
  required int sceneWidth,
  required int sceneHeight,
}) {
  final p = clause.trim();
  if (p.isEmpty) return null;
  final lower = p.toLowerCase();
  return _planRenameProject(p) ??
      _planTransition(p, lower, layers, selectedPath: selectedPath) ??
      _planJj(
        p,
        lower,
        layers,
        projectDurationMs: projectDurationMs,
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
        selectedPath: selectedPath,
      ) ??
      _planAddText(
        p,
        lower,
        layers,
        projectDurationMs: projectDurationMs,
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
      ) ??
      _planRenameLayer(
        p,
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planBackground(p, lower) ??
      _planDelete(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planHideShow(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planDuplicate(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planEditText(
        p,
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
      ) ??
      _planReorder(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planMediaFill(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planZoom(
        lower,
        layers,
        projectDurationMs: projectDurationMs,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planFade(
        lower,
        layers,
        projectDurationMs: projectDurationMs,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planOpacity(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planColor(
        p,
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planTextStyle(
        p,
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planEffect(
        p,
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planTiming(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planSpeed(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planSizeScale(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
      ) ??
      _planPosition(
        lower,
        layers,
        selectedPath: selectedPath,
        focusPaths: focusPaths,
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
      );
}

final _editCueRe = RegExp(
  r'\b(hapus\w*|hilang\w*|buang|singkir\w*|coret|pindah\w*|geser\w*|ubah|rubah|ganti|atur|set|sembunyi\w*|tampil\w*|tunjuk\w*|muncul\w*|duplikat\w*|gandakan|copy|salin|clone|perbesar|perkecil|besar\w*|kecil\w*|skala|scale|zoom|warnai|warna\w*|kasih|beri\w*|tambah\w*|buat\w*|bikin\w*|putar|speed|kecepatan|durasi|opacity|transparan\w*|fade|blur|glow|shake|vignette|invert|kontras|miring\w*|rotate|rename|namai|potong|trim|fit|fill|stretch|rata|font|huruf|nonaktif\w*|aktif\w*|matikan)\b',
);

/// Friendly no-edit answer when the prompt explicitly names a layer that is
/// not in the project ("hapus layer 9", "perbesar foto 5").
AiPlan? _missingTargetPlan(String clause, List<AiLayerRef> layers) {
  final lower = clause.toLowerCase().trim();
  if (lower.endsWith('?') || !_editCueRe.hasMatch(lower)) return null;
  final idm = RegExp(
    r'\blayer\s*(?:ke\s*[- ]?\s*|nomor\s*|#)?\s*(\d+)\b',
  ).firstMatch(lower);
  if (idm != null) {
    final id = int.parse(idm.group(1)!);
    if (!layers.any((l) => l.id == id)) {
      return AiPlan(
        steps: const [],
        summary: 'Layer $id tidak ditemukan di project ini.',
      );
    }
  }
  final media = _sortByStart(layers.where((l) => l.isMedia).toList());
  final numRe = RegExp(
    '\\b($_mediaRefNouns|$_textRefNouns)\\s*(ke\\s*[- ]?\\s*|nomor\\s*|#)?\\s*(\\d+)\\b(?!\\.\\d)(?!,\\d)(?!\\s*[:x×%])',
  );
  for (final m in numRe.allMatches(lower)) {
    final noun = m.group(1)!;
    final explicit = m.group(2) != null;
    final n = int.parse(m.group(3)!);
    if (RegExp('^(?:$_mediaRefNouns)\$').hasMatch(noun)) {
      if (n > media.length) {
        return AiPlan(
          steps: const [],
          summary: media.isEmpty
              ? 'Belum ada foto/video di project ini.'
              : 'Foto/video ke-$n tidak ditemukan. Project ini punya ${media.length} foto/video.',
        );
      }
      return null;
    }
    if (!explicit && n > 9) continue;
    if (RegExp('^(?:$_textRefNouns)\$').hasMatch(noun)) {
      final textCount = layers.where((l) => l.isText).length;
      if (n > textCount) {
        return AiPlan(
          steps: const [],
          summary: textCount == 0
              ? 'Belum ada layer teks di project ini.'
              : 'Teks ke-$n tidak ditemukan. Project ini punya $textCount teks.',
        );
      }
      return null;
    }
  }
  return null;
}

/// Turns a prompt into an edit plan without an LLM. Supports compound and
/// follow-up commands: clauses separated by `lalu`, `terus`, `kemudian`,
/// `setelah itu`, new lines, `;`, or comma/`dan` before a new command are planned
/// in order against a simulated project so later clauses see earlier edits.
AiPlan? heuristicPlan(
  String prompt,
  List<AiLayerRef> layers, {
  int projectDurationMs = 3000,
  List<int>? selectedPath,
  int sceneWidth = 1080,
  int sceneHeight = 1920,
  List<List<int>>? focusPaths,
}) {
  final clauses = splitAiClauses(prompt);
  if (clauses.isEmpty) return null;
  if (clauses.length == 1) {
    final c = clauses.first;
    return _planClause(
          c,
          layers,
          projectDurationMs: projectDurationMs,
          selectedPath: selectedPath,
          focusPaths: focusPaths,
          sceneWidth: sceneWidth,
          sceneHeight: sceneHeight,
        ) ??
        _missingTargetPlan(c, layers);
  }
  var state = layers;
  var sel = selectedPath;
  List<List<int>>? focus = focusPaths;
  final steps = <AiPlanStep>[];
  final summaries = <String>[];
  int? previewAt;
  List<int>? verifyA;
  List<int>? verifyB;
  List<int>? selectPath;
  var clearSelection = false;
  for (final clause in clauses) {
    final plan =
        _planClause(
          clause,
          state,
          projectDurationMs: projectDurationMs,
          selectedPath: sel,
          focusPaths: focus,
          sceneWidth: sceneWidth,
          sceneHeight: sceneHeight,
        ) ??
        _missingTargetPlan(clause, state);
    if (plan == null) return null;
    if (!plan.hasEdits) {
      final prefix = summaries.isEmpty ? '' : '${summaries.join(' ')} ';
      return AiPlan(
        steps: const [],
        summary: '$prefix${plan.summary}'.trim(),
        previewAtMs: previewAt,
        verifyA: verifyA,
        verifyB: verifyB,
      );
    }
    steps.addAll(plan.steps);
    summaries.add(plan.summary);
    previewAt = plan.previewAtMs ?? previewAt;
    verifyA = plan.verifyA ?? verifyA;
    verifyB = plan.verifyB ?? verifyB;
    if (plan.selectPath != null) {
      selectPath = plan.selectPath;
      clearSelection = false;
      sel = plan.selectPath;
    } else if (plan.clearSelection) {
      selectPath = null;
      clearSelection = true;
      sel = null;
    }
    if (plan.clearFocus) {
      focus = null;
    } else if (plan.targets.isNotEmpty) {
      focus = plan.targets;
    } else if (plan.clearSelection) {
      focus = null;
    } else if (plan.selectPath != null) {
      focus = [plan.selectPath!];
    }
    final allOps = <Map<String, Object?>>[
      for (final s in plan.steps) ...s.ops,
    ];
    state = _simulateOps(
      state,
      allOps,
      sceneWidth: sceneWidth,
      sceneHeight: sceneHeight,
      selectedPath: sel,
    );
  }
  return AiPlan(
    steps: steps,
    summary: summaries.join(' '),
    previewAtMs: previewAt,
    verifyA: verifyA,
    verifyB: verifyB,
    selectPath: selectPath,
    clearSelection: clearSelection,
    targets: focus ?? const [],
    clearFocus: focus == null && selectPath == null && clearSelection,
  );
}

// ---------------------------------------------------------------------------
// LLM JSON plan parsing
// ---------------------------------------------------------------------------

double? _jsonNum(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) {
    return double.tryParse(v.trim().replaceAll('%', '').replaceAll(',', '.'));
  }
  return null;
}

List<double>? _jsonColor(Object? v) {
  if (v == null) return null;
  if (v is List) {
    final d = _doubles(v);
    if (d == null || (d.length != 3 && d.length != 4)) return null;
    final maxV = d.fold<double>(0.0, math.max);
    final scale = maxV > 1.0 ? 255.0 : 1.0;
    final out = [for (final x in d) (x / scale).clamp(0.0, 1.0).toDouble()];
    if (out.length == 3) out.add(1.0);
    return out;
  }
  if (v is String) {
    final s = v.trim();
    if (s.isEmpty) return null;
    final withHash = s.startsWith('#') ? s : '#$s';
    if (RegExp(
      r'^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$',
    ).hasMatch(withHash)) {
      return parseAiColor(withHash.toLowerCase());
    }
    return parseAiColor(s.toLowerCase());
  }
  return null;
}

String _jsonCategory(Map<String, dynamic> a) {
  final raw = (a['category'] ?? '').toString().trim().toLowerCase();
  if (raw.isNotEmpty) {
    if (const {
      'text',
      'teks',
      'tulisan',
      'judul',
      'caption',
      'subtitle',
      'font',
    }.contains(raw)) {
      return 'text';
    }
    if (const {
      'media',
      'foto',
      'photo',
      'video',
      'gambar',
      'image',
    }.contains(raw)) {
      return 'media';
    }
    if (const {
      'visual',
      'layer',
      'all',
      'semua',
      'shape',
    }.contains(raw)) {
      return 'visual';
    }
  }
  final t = (a['target'] ?? '').toString().toLowerCase();
  if (_hasTextNoun(t)) return 'text';
  if (_hasMediaNoun(t)) return 'media';
  return 'visual';
}

String? _jsonTextAlign(Object? v) {
  final s = v?.toString().trim().toLowerCase() ?? '';
  if (const {'left', 'kiri'}.contains(s)) return 'left';
  if (const {'right', 'kanan'}.contains(s)) return 'right';
  if (const {'center', 'tengah'}.contains(s)) return 'center';
  return null;
}

bool _jsonHasTarget(Map<String, dynamic> a) {
  for (final k in const [
    'target',
    'targets',
    'layer',
    'layer_id',
    'layer_ids',
    'id',
    'ids',
    'path',
    'paths',
    'target_id',
    'category',
  ]) {
    if (a[k] != null) return true;
  }
  return false;
}

/// Resolves the layers an LLM action talks about.
List<AiLayerRef> _jsonTargets(
  Map<String, dynamic> a,
  List<AiLayerRef> state, {
  List<int>? selectedPath,
  List<List<int>>? focusPaths,
  String category = 'visual',
  String extraHint = '',
}) {
  final explicit = <List<int>>[];
  void addPath(Object? v) {
    if (v == null) return;
    if (v is num) {
      explicit.add([v.round()]);
    } else if (v is List) {
      if (v.isNotEmpty && v.every((e) => e is num)) {
        explicit.add([for (final e in v) (e as num).round()]);
      } else {
        for (final e in v) {
          addPath(e);
        }
      }
    }
  }

  for (final k in const [
    'path',
    'paths',
    'id',
    'ids',
    'layer_id',
    'layer_ids',
    'target_id',
  ]) {
    addPath(a[k]);
  }
  final t = a['target'] ?? a['targets'] ?? a['layer'] ?? a['layer_name'];

  // A bare numeric id/path with no `target` string is handled above; a single
  // int `target` is also an id.
  if (t is num) addPath(t);
  if (explicit.isNotEmpty) {
    final hits = <AiLayerRef>[];
    for (final p in explicit) {
      for (final l in state) {
        if (_samePath(l.path, p) || (p.length == 1 && l.id == p.first)) {
          if (!hits.any((h) => _samePath(h.path, l.path))) hits.add(l);
        }
      }
    }
    if (hits.isNotEmpty) return hits;
  }

  var hint = extraHint;
  var cat = category;
  final catRaw = (a['category'] ?? '').toString().trim().toLowerCase();
  if (catRaw.isNotEmpty) {
    if (const {
      'text',
      'teks',
      'tulisan',
      'judul',
      'caption',
    }.contains(catRaw)) {
      cat = 'text';
    } else if (const {
      'media',
      'foto',
      'photo',
      'video',
      'gambar',
      'image',
    }.contains(catRaw)) {
      cat = 'media';
    } else if (const {'visual', 'layer', 'all', 'semua'}.contains(catRaw)) {
      cat = 'visual';
    }
  }
  if (t != null) {
    if (t is List) {
      hint = '$hint ${t.join(' ')}'.trim();
    } else {
      final tl = t.toString().trim().toLowerCase();
      if (const {'all', 'semua', 'semuanya', 'every'}.contains(tl)) {
        return _poolFor(cat, state);
      }
      if (const {
        'selected',
        'selection',
        'terpilih',
        'selected_layer',
        'layer_terpilih',
      }.contains(tl)) {
        if (selectedPath != null) {
          final hit = state
              .where(
                (l) =>
                    _samePath(l.path, selectedPath) ||
                    _isPrefixPath(selectedPath, l.path),
              )
              .toList();
          if (hit.isNotEmpty) return _topTargets(hit);
        }
        return const [];
      }
      if (const {'latest', 'terbaru', 'last', 'terakhir'}.contains(tl)) {
        final p = _poolFor(cat, state);
        return p.isEmpty ? const [] : [_latestById(p)];
      }
      if (const {'text', 'teks', 'tulisan', 'judul', 'caption'}.contains(tl)) {
        cat = 'text';
      } else if (const {
        'media',
        'foto',
        'photo',
        'video',
        'gambar',
        'image',
      }.contains(tl)) {
        cat = 'media';
      } else if (const {'visual', 'layer', 'shape', 'semua_layer'}.contains(tl)) {
        cat = 'visual';
      } else {
        hint = '$hint $tl'.trim();
      }
    }
  }
  if (hint.isEmpty) {
    final pool = _poolFor(cat, state);
    if (pool.isEmpty) return const [];
    if (selectedPath != null) {
      final sel = pool
          .where(
            (l) =>
                _samePath(l.path, selectedPath) ||
                _isPrefixPath(selectedPath, l.path),
          )
          .toList();
      if (sel.isNotEmpty) return _topTargets(sel);
    }
    if (focusPaths != null && focusPaths.isNotEmpty) {
      final f = pool
          .where((l) => focusPaths.any((p) => _samePath(p, l.path)))
          .toList();
      if (f.isNotEmpty) return f;
    }
    return [_latestById(pool)];
  }
  return _resolveTargets(
    hint,
    state,
    selectedPath: selectedPath,
    category: cat,
    allByDefault: _meansAll(hint),
    focusPaths: focusPaths,
  );
}

/// Media-first default for fade/zoom when the action names no target.
List<AiLayerRef> _jsonTargetsVisualDefault(
  Map<String, dynamic> a,
  List<AiLayerRef> state, {
  List<int>? selectedPath,
  List<List<int>>? focusPaths,
}) {
  final cat = _jsonCategory(a);
  final pool = _poolFor(cat, state);
  final selHit =
      selectedPath != null &&
      pool.any((l) => _samePath(l.path, selectedPath));
  final focusHit =
      focusPaths != null &&
      pool.any((l) => focusPaths.any((p) => _samePath(p, l.path)));
  if (_jsonHasTarget(a) || selHit || focusHit) {
    return _jsonTargets(
      a,
      state,
      selectedPath: selectedPath,
      focusPaths: focusPaths,
      category: cat,
    );
  }
  final roots = _rootMediaFirst(state.where((l) => l.isMedia).toList());
  if (roots.isNotEmpty) return roots;
  return state.where((l) => l.isVisual && l.isRoot).toList();
}

double? _jsonBoolNum(Object? v) {
  if (v is bool) return v ? 1.0 : 0.0;
  if (v is num) return v == 0 ? 0.0 : 1.0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (const {'true', 'yes', 'ya', 'on', '1'}.contains(s)) return 1.0;
    if (const {'false', 'no', 'tidak', 'off', '0'}.contains(s)) return 0.0;
  }
  return null;
}

Map<String, List<double>> _jsonFxOverrides(
  _FxDef fx,
  Map<String, dynamic> a,
) {
  final o = <String, List<double>>{};
  final raw = a['params'] ?? a['parameters'] ?? a['values'];
  if (raw is Map) {
    for (final e in raw.entries) {
      final key = e.key.toString().trim().toLowerCase();
      _FxParamDef? def;
      for (final p in fx.params) {
        if (p.name.toLowerCase() == key) def = p;
      }
      if (def == null) continue;
      if (def.kind == 'color') {
        final c = _jsonColor(e.value);
        if (c != null) o[def.name] = c;
      } else if (def.kind == 'bool') {
        final n = _jsonBoolNum(e.value);
        if (n != null) o[def.name] = [n];
      } else {
        final n = _jsonNum(e.value);
        if (n != null) o[def.name] = [n];
      }
    }
  }
  void numAt(String param, List<String> keys, {double Function(double)? conv}) {
    for (final k in keys) {
      final n = _jsonNum(a[k]);
      if (n != null) {
        o.putIfAbsent(param, () => [conv != null ? conv(n) : n]);
        return;
      }
    }
  }

  final c0 = _jsonColor(a['color'] ?? a['overlay_color'] ?? a['overlayColor']);
  if (fx.id == _fxGlow.id) {
    numAt('radius', ['radius', 'glow_radius', 'glowRadius']);
    numAt('alpha', ['alpha']);
    numAt('hardness', ['hardness']);
    if (c0 != null) o.putIfAbsent('color', () => c0);
  } else if (fx.id == _fxBlur.id) {
    numAt(
      'strength',
      ['strength', 'amount', 'blur', 'level'],
      conv: (n) => (n > 1 ? n / 100 : n).clamp(0.0, 1.0).toDouble(),
    );
  } else if (fx.id == _fxShake.id) {
    numAt('mag', ['mag', 'magnitude', 'strength', 'amount', 'kekuatan']);
    numAt('speed', ['speed', 'kecepatan']);
    numAt('angle', ['angle']);
    numAt('slack', ['slack']);
    numAt('evolution', ['evolution']);
    numAt('seed', ['seed']);
  } else if (fx.id == _fxVignette.id) {
    numAt('strength', ['strength', 'amount', 'level']);
    numAt('scale', ['scale']);
    numAt('roundness', ['roundness']);
    numAt('feather', ['feather']);
    numAt('tint', ['tint']);
    if (c0 != null) o.putIfAbsent('overlaycolor', () => c0);
  } else if (fx.id == _fxBrightCont.id) {
    numAt(
      'brightness',
      ['brightness', 'kecerahan'],
      conv: (n) => (n > 1 ? n / 100 : n).clamp(-1.0, 1.0).toDouble(),
    );
    numAt(
      'contrast',
      ['contrast', 'kontras'],
      conv: (n) => (n > 1 ? n / 100 : n).clamp(-1.0, 1.0).toDouble(),
    );
  } else if (fx.id == _fxInvert.id) {
    final r = _jsonBoolNum(a['red'] ?? a['invert_red'] ?? a['invertRed']);
    final g = _jsonBoolNum(a['green'] ?? a['invert_green'] ?? a['invertGreen']);
    final b = _jsonBoolNum(a['blue'] ?? a['invert_blue'] ?? a['invertBlue']);
    if (r != null) o.putIfAbsent('invertRed', () => [r]);
    if (g != null) o.putIfAbsent('invertGreen', () => [g]);
    if (b != null) o.putIfAbsent('invertBlue', () => [b]);
  } else if (fx.id == _fxFade.id) {
    numAt('inTime', ['in_time', 'inTime', 'fade_in']);
    numAt('outTime', ['out_time', 'outTime', 'fade_out']);
  }
  return o;
}

String _jsonFontFrom(
  Map<String, dynamic> a, {
  String fallbackFamily = 'Roboto',
  String fallbackWeight = '400',
  String fallbackFont = '',
}) {
  var fam = (a['font_family'] ?? a['fontFamily'] ?? a['family'] ?? '')
      .toString()
      .trim();
  var wt = (a['font_weight'] ?? a['fontWeight'] ?? a['weight'] ?? '')
      .toString()
      .replaceAll(RegExp(r'[^0-9]'), '');
  if (a['bold'] == true && wt.isEmpty) wt = '900';
  final raw = (a['font'] ?? '').toString().trim();
  if (raw.isNotEmpty) {
    if (raw.contains('name=')) {
      if (fam.isEmpty) fam = _fontFamilyFrom(raw);
      if (wt.isEmpty) wt = _fontWeightFrom(raw) ?? '';
    } else {
      fam = _fontFamilies[raw.toLowerCase()] ?? raw;
    }
  }
  if (fam.isEmpty) {
    fam = fallbackFont.isNotEmpty ? _fontFamilyFrom(fallbackFont) : fallbackFamily;
  }
  if (wt.isEmpty) {
    wt = fallbackFont.isNotEmpty
        ? (_fontWeightFrom(fallbackFont) ?? fallbackWeight)
        : fallbackWeight;
  }
  return _googleFont(fam, wt);
}

/// Parses the JSON answer of an LLM into validated edit steps.
///
/// Accepts `{"reply": "...", "actions": [...]}` (optionally wrapped in a
/// ```json fence). Unknown or malformed actions become notes instead of
/// crashing, and every action is applied to a simulated snapshot so later
/// actions see earlier edits. Returns null when [raw] is not a JSON plan.
AiPlan? parseAiJsonPlan(
  String raw,
  List<AiLayerRef> layers, {
  int projectDurationMs = 3000,
  List<int>? selectedPath,
  int sceneWidth = 1080,
  int sceneHeight = 1920,
  List<List<int>>? focusPaths,
}) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  final fenced = RegExp(
    r'```(?:json|JSON)?\s*([\s\S]*?)```',
  ).firstMatch(text);
  if (fenced != null) text = fenced.group(1)!.trim();
  final open = text.indexOf('{');
  final close = text.lastIndexOf('}');
  if (open < 0 || close <= open) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(text.substring(open, close + 1));
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final map = Map<String, dynamic>.from(decoded);
  final reply = (map['reply'] ?? map['message'] ?? map['jawaban'] ?? '')
      .toString()
      .trim();
  final rawActions = map['actions'] ?? map['ops'] ?? map['edits'];
  final actions = <Map<String, dynamic>>[];
  if (rawActions is List) {
    for (final a in rawActions) {
      if (a is Map) actions.add(Map<String, dynamic>.from(a));
    }
  }
  if (actions.isEmpty) {
    if (reply.isEmpty) return null;
    return AiPlan(steps: const [], summary: reply);
  }

  var state = layers;
  List<int>? sel = selectedPath;
  List<List<int>>? focus = focusPaths;
  final steps = <AiPlanStep>[];
  final summaries = <String>[];
  final notes = <String>[];
  final chats = <String>[];
  int? previewAt;
  List<int>? verifyA;
  List<int>? verifyB;
  List<int>? selectPath;
  var clearSelection = false;
  var deleted = false;
  var focusChanged = false;

  for (final a in actions) {
    final typeRaw = (a['type'] ?? a['action'] ?? a['op'] ?? a['intent'] ?? '')
        .toString()
        .trim();
    final type = typeRaw.toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    final act = (a['action'] ?? a['operation'] ?? a['mode'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final ops = <Map<String, Object?>>[];
    List<AiPlanStep>? planSteps;
    String? status;
    String? summary;
    List<AiLayerRef> targets = const [];
    List<List<int>>? focusAfter;
    List<int>? select;
    var clearSel = false;
    var dropFocus = false;
    var affectsFocus = true;
    int? preview;
    List<int>? vA;
    List<int>? vB;

    if (const {
          'transition',
          'transisi',
          'crossfade',
          'xfade',
        }.contains(type) ||
        type == 'fade_transition') {
      final media = state.where((l) => l.isMedia).toList();
      final msRaw = _jsonNum(
        a['duration_ms'] ??
            a['durationMs'] ??
            a['ms'] ??
            a['overlap_ms'] ??
            a['overlapMs'] ??
            a['overlap'],
      );
      final secRaw = _jsonNum(a['duration'] ?? a['seconds']);
      int? overlap;
      if (msRaw != null) {
        overlap = msRaw.round().clamp(50, 3000);
      } else if (secRaw != null) {
        overlap = (secRaw * 1000).round().clamp(50, 3000);
      }
      final tp = buildTransitionPlan(
        media,
        selectedPath: sel,
        overlapMs: overlap ?? 500,
      );
      if (tp.hasEdits) {
        planSteps = tp.steps;
        ops.addAll([for (final s in tp.steps) ...s.ops]);
        status = tp.steps.first.status;
        summary = tp.summary;
        vA = tp.verifyA;
        vB = tp.verifyB;
        preview = tp.previewAtMs;
        select = tp.selectPath;
      } else {
        summary = tp.summary;
      }
    } else if (type == 'jj' ||
        type == 'jedag_jedug' ||
        type == 'jj_video' ||
        type == 'beat_sync') {
      final media = state.where((l) => l.isMedia).toList();
      final jp = buildJjPlan(
        media,
        projectDurationMs: projectDurationMs,
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
        maxLayerId: maxLayerId(state),
        prompt: (a['prompt'] ?? '').toString(),
        selectedPath: sel,
      );
      if (jp.hasEdits) {
        planSteps = jp.steps;
        ops.addAll([for (final s in jp.steps) ...s.ops]);
        status = jp.steps.first.status;
        summary = jp.summary;
        preview = jp.previewAtMs;
        select = jp.selectPath;
      } else {
        summary = jp.summary;
      }
    } else if (type == 'chat' ||
        type == 'reply' ||
        type == 'say' ||
        type == 'answer' ||
        type == 'none' ||
        type == 'message' ||
        (type == 'add_text' && (a['content'] ?? a['text']) == null)) {
      final t = (a['text'] ?? a['message'] ?? a['reply'] ?? a['content'] ?? '')
          .toString()
          .trim();
      if (t.isNotEmpty) chats.add(t);
    } else if (type == 'add_text' ||
        type == 'add_title' ||
        type == 'title' ||
        type == 'text_title') {
      final content = (a['content'] ?? a['text'] ?? a['value'] ?? '')
          .toString()
          .trim();
      if (content.isEmpty) {
        summary = 'Teks baru tidak punya isi.';
      } else {
        final sizeN = _jsonNum(a['size'] ?? a['font_size'] ?? a['fontSize']);
        final size = (sizeN ?? 72.0).clamp(8.0, 400.0).toDouble();
        final neon =
            a['neon'] == true ||
            a['glow'] == true ||
            (a['effects'] is List &&
                (a['effects'] as List).any(
                  (e) => e.toString().toLowerCase().contains('glow'),
                ));
        final color =
            _jsonColor(
              a['color'] ??
                  a['fill_color'] ??
                  a['fillColor'] ??
                  a['hex'],
            ) ??
            (neon ? _neonColor : const [1.0, 1.0, 1.0, 1.0]);
        final align = _jsonTextAlign(a['align'] ?? a['alignment']) ?? 'center';
        final font = _jsonFontFrom(
          a,
          fallbackWeight: '900',
          fallbackFamily: 'Roboto',
        );
        final int startMs = (_jsonNum(a['start_ms'] ?? a['startMs']) ?? 0)
            .round()
            .clamp(0, 3600000)
            .toInt();
        final endRaw = _jsonNum(a['end_ms'] ?? a['endMs'] ?? a['end']);
        final durMsRaw = _jsonNum(a['duration_ms'] ?? a['durationMs'] ?? a['ms']);
        final durSecRaw = _jsonNum(a['duration'] ?? a['seconds']);
        final durMs = durMsRaw?.round() ??
            (durSecRaw != null ? (durSecRaw * 1000).round() : null);
        var end = endRaw != null
            ? math.max((startMs + 100).toInt(), endRaw.round())
            : durMs != null
            ? math.max(startMs + 100, startMs + math.max(100, durMs))
            : math.max(projectDurationMs, startMs + 2500);
        end = math.max(end, startMs + 100);
        final newId = maxLayerId(state) + 1;
        ops.add({
          'op': 'add_text',
          'parent': const <int>[],
          'start_ms': startMs,
          'end_ms': end,
          'content': content,
          'size': size,
          'align': align,
          'color': [for (final c in color) c.clamp(0.0, 1.0).toDouble()],
          'font': font,
        });
        double? fx;
        double? fy;
        final xN = _jsonNum(a['x']);
        final yN = _jsonNum(a['y']);
        if (xN != null) fx = xN.abs() <= 1.0 ? xN : xN / sceneWidth;
        if (yN != null) fy = yN.abs() <= 1.0 ? yN : yN / sceneHeight;
        final posRaw = (a['position'] ?? a['place'] ?? '').toString();
        if (posRaw.isNotEmpty) {
          final ps = _parsePlaceSpec(posRaw.toLowerCase());
          fx ??= ps.x ?? (ps.pxX != null ? ps.pxX! / sceneWidth : null);
          fy ??= ps.y ?? (ps.pxY != null ? ps.pxY! / sceneHeight : null);
        }
        if (fx != null || fy != null) {
          ops.add({
            'op': 'set_value',
            'path': [newId],
            'prop': 'location',
            'value': [
              (fx ?? 0.5).clamp(-0.5, 1.5) * sceneWidth,
              (fy ?? 0.5).clamp(-0.5, 1.5) * sceneHeight,
              0.0,
            ],
            'at': 0.0,
          });
        }
        if (neon) {
          final rN = _jsonNum(a['glow_radius'] ?? a['radius']) ?? 90.0;
          ops.addAll(
            _effectOpsOnPath([newId], _fxGlow, {
              'radius': [rN.clamp(10.0, 400.0).toDouble()],
              'alpha': [0.95],
              'hardness': [0.5],
              'color': color,
              'blendMode': [2.0],
            }),
          );
        }
        final fadeOn =
            a['fade'] == true ||
            a['fade'] == 'in' ||
            a['fade'] == 'out' ||
            a['fade'] == 'both';
        final fadeMsRaw = _jsonNum(a['fade_ms'] ?? a['fadeMs']);
        if (fadeOn || fadeMsRaw != null) {
          final int span = (end - startMs).toInt();
          var fmode = 'both';
          if (a['fade'] == 'in') fmode = 'in';
          if (a['fade'] == 'out') fmode = 'out';
          final fms = (fadeMsRaw ?? 500).round().clamp(50, 3000).toInt();
          if (span > 0) {
            ops.addAll(
              _opacityOps([newId], _fadeOpacityKeys(span, fms, fmode)),
            );
          }
        }
        select = [newId];
        preview = (startMs + 300).clamp(startMs, math.max(startMs, end - 1)).toInt();
        status = 'AI menambahkan teks "$content"...';
        summary = 'Teks "$content" ditambahkan ke project.';
      }
    } else if (type == 'set_text' ||
        type == 'edit_text' ||
        type == 'update_text' ||
        type == 'change_text' ||
        type == 'text_content') {
      targets = _jsonTargets(
        a,
        state,
        selectedPath: sel,
        focusPaths: focus,
        category: 'text',
      ).where((l) => l.isText).toList();
      if (targets.isEmpty) {
        summary = 'Tidak ada teks yang cocok untuk diubah.';
      } else {
        final contentRaw =
            a['content'] ?? a['text'] ?? a['value'] ?? a['new_text'] ?? a['to'];
        final content = contentRaw?.toString();
        final sizeN = _jsonNum(a['size'] ?? a['font_size'] ?? a['fontSize']);
        final size = sizeN?.clamp(8.0, 400.0).toDouble();
        final align = _jsonTextAlign(a['align'] ?? a['alignment']);
        final hasFontCue =
            a['font'] != null ||
            a['font_family'] != null ||
            a['fontFamily'] != null ||
            a['family'] != null ||
            a['font_weight'] != null ||
            a['fontWeight'] != null ||
            a['weight'] != null ||
            a['bold'] == true;
        if (content == null &&
            contentRaw == null &&
            size == null &&
            align == null &&
            !hasFontCue) {
          summary = 'Perubahan teks tidak lengkap.';
        } else {
          for (final t in targets) {
            ops.add(
              _setTextOp(
                t.path,
                content: content,
                size: size,
                align: align,
                font: hasFontCue ? _jsonFontFrom(a, fallbackFont: t.textFont) : null,
              ),
            );
          }
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI mengubah ${targets.length} teks...'
              : 'AI mengubah teks "${targets.first.displayName}"...';
          summary = multi
              ? '${targets.length} teks diperbarui.'
              : 'Teks "${targets.first.displayName}" diperbarui.';
        }
      }
    } else if (type == 'delete' ||
        type == 'remove' ||
        type == 'delete_layer' ||
        type == 'remove_layer') {
      final raw = _jsonTargets(
        a,
        state,
        selectedPath: sel,
        focusPaths: focus,
        category: _jsonCategory(a),
      );
      targets = _topTargets(raw);
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang bisa dihapus.';
      } else {
        for (final t in targets) {
          ops.add({'op': 'remove', 'path': List<int>.from(t.path)});
        }
        dropFocus = true;
        if (sel != null && targets.any((t) => _isPrefixPath(t.path, sel!))) {
          clearSel = true;
        }
        status = targets.length == 1
            ? 'AI menghapus layer "${targets.first.displayName}"...'
            : 'AI menghapus ${targets.length} layer...';
        summary = targets.length == 1
            ? 'Layer "${targets.first.displayName}" dihapus.'
            : '${targets.length} layer dihapus.';
      }
    } else if (type == 'hide' ||
        type == 'show' ||
        type == 'set_hidden' ||
        type == 'visibility') {
      final hidden = type == 'hide' ||
          a['hidden'] == true ||
          a['visible'] == false ||
          a['visible'] == 'false';
      targets = _jsonTargets(
        a,
        state,
        selectedPath: sel,
        focusPaths: focus,
        category: _jsonCategory(a),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang cocok.';
      } else {
        for (final t in targets) {
          ops.add({
            'op': 'set_hidden',
            'path': List<int>.from(t.path),
            'hidden': hidden,
          });
        }
        final multi = targets.length > 1;
        select = multi ? null : List<int>.from(targets.single.path);
        clearSel = multi;
        status = multi
            ? 'AI ${hidden ? 'menyembunyikan' : 'menampilkan'} ${targets.length} layer...'
            : 'AI ${hidden ? 'menyembunyikan' : 'menampilkan'} "${targets.first.displayName}"...';
        summary = multi
            ? '${targets.length} layer ${hidden ? 'disembunyikan' : 'ditampilkan'}.'
            : 'Layer "${targets.first.displayName}" ${hidden ? 'disembunyikan' : 'ditampilkan'}.';
      }
    } else if (type == 'duplicate' ||
        type == 'duplikat' ||
        type == 'copy' ||
        type == 'clone') {
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        ),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang bisa diduplikasi.';
      } else {
        final count = (_jsonNum(
                  a['count'] ?? a['times'] ?? a['repeat'] ?? a['copies'],
                ) ??
                1)
            .round()
            .clamp(1, 8);
        var nextId = maxLayerId(state);
        final created = <List<int>>[];
        for (final t in targets) {
          for (var i = 0; i < count; i++) {
            ops.add({'op': 'duplicate', 'path': List<int>.from(t.path)});
            nextId += 1;
            created.add([nextId]);
          }
        }
        focusAfter = created;
        select = List<int>.from(created.last);
        status = 'AI menduplikasi layer...';
        summary = created.length == 1
            ? 'Layer "${targets.first.displayName}" diduplikasi (layer baru #${created.single.last}).'
            : '${created.length} salinan dibuat dari ${targets.length} layer.';
      }
    } else if (type == 'rename' ||
        type == 'rename_layer' ||
        type == 'set_label' ||
        type == 'rename_project' ||
        type == 'set_title' ||
        type == 'project_title') {
      final targetStr = (a['target'] ?? '').toString().trim().toLowerCase();
      final isProject =
          type == 'rename_project' ||
          type == 'set_title' ||
          type == 'project_title' ||
          const {'project', 'proyek', 'video', 'title', 'judul_project'}
              .contains(targetStr) ||
          a['project'] == true;
      if (isProject) {
        var title = (a['title'] ?? a['name'] ?? a['label'] ?? a['to'] ?? a['value'] ?? '')
            .toString()
            .trim();
        title = title
            .replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '')
            .trim();
        if (title.isEmpty) {
          summary = 'Nama project baru kosong.';
        } else {
          if (title.length > 80) title = title.substring(0, 80);
          ops.add({'op': 'set_scene', 'title': title});
          affectsFocus = false;
          status = 'AI mengganti nama project...';
          summary = 'Nama project diubah menjadi "$title".';
        }
      } else {
        var label = (a['label'] ?? a['name'] ?? a['new_name'] ?? a['to'] ?? a['value'] ?? '')
            .toString()
            .trim();
        label = label
            .replaceAll(RegExp(r'''^["\u201c\u201d']|["\u201c\u201d']$'''), '')
            .trim();
        if (label.isEmpty) {
          summary = 'Nama baru kosong.';
        } else {
          if (label.length > 60) label = label.substring(0, 60);
          final rawT = _jsonTargets(
            a,
            state,
            selectedPath: sel,
            focusPaths: focus,
            category: _jsonCategory(a),
          );
          targets = rawT;
          if (targets.isEmpty) {
            summary = 'Tidak ada layer yang bisa diganti namanya.';
          } else {
            for (final t in targets) {
              ops.add({
                'op': 'set_label',
                'path': List<int>.from(t.path),
                'label': label,
              });
            }
            final multi = targets.length > 1;
            select = multi ? null : List<int>.from(targets.single.path);
            clearSel = multi;
            status = multi
                ? 'AI mengganti nama ${targets.length} layer...'
                : 'AI mengganti nama layer "${targets.first.displayName}"...';
            summary = multi
                ? '${targets.length} layer dinamai "$label".'
                : 'Layer "${targets.first.displayName}" diganti namanya menjadi "$label".';
          }
        }
      }
    } else if (type == 'text_style' ||
        type == 'style_text' ||
        type == 'format_text' ||
        type == 'font' ||
        type == 'font_style') {
      targets = _jsonTargets(
        a,
        state,
        selectedPath: sel,
        focusPaths: focus,
        category: 'text',
      ).where((l) => l.isText).toList();
      if (targets.isEmpty) {
        summary = 'Tidak ada teks yang bisa diatur.';
      } else {
        final sizeN = _jsonNum(a['size'] ?? a['font_size'] ?? a['fontSize']);
        final size = sizeN?.clamp(8.0, 400.0).toDouble();
        final align = _jsonTextAlign(a['align'] ?? a['alignment']);
        final hasFontCue =
            a['font'] != null ||
            a['font_family'] != null ||
            a['fontFamily'] != null ||
            a['family'] != null ||
            a['font_weight'] != null ||
            a['fontWeight'] != null ||
            a['weight'] != null ||
            a['bold'] == true;
        if (size == null && align == null && !hasFontCue) {
          summary = 'Tidak ada perubahan gaya teks yang disebutkan.';
        } else {
          for (final t in targets) {
            ops.add(
              _setTextOp(
                t.path,
                size: size,
                align: align,
                font: hasFontCue ? _jsonFontFrom(a, fallbackFont: t.textFont) : null,
              ),
            );
          }
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          final parts = <String>[
            if (size != null) 'ukuran ${size.round()}',
            if (align != null) 'rata $align',
            if (hasFontCue) 'font',
          ];
          status = multi
              ? 'AI mengatur gaya ${targets.length} teks...'
              : 'AI mengatur gaya teks "${targets.first.displayName}"...';
          summary = multi
              ? '${targets.length} teks diperbarui (${parts.join(', ')}).'
              : 'Teks "${targets.first.displayName}" diperbarui (${parts.join(', ')}).';
        }
      }
    } else if (type == 'position' ||
        type == 'move' ||
        type == 'place' ||
        type == 'set_position' ||
        type == 'translate' ||
        type == 'set_location') {
      final toRaw = (a['to'] ?? '').toString().trim().toLowerCase();
      final isZ =
          const {
            'front',
            'back',
            'forward',
            'backward',
            'depan',
            'belakang',
            'top_layer',
            'bottom_layer',
          }.contains(toRaw) &&
          a['x'] == null &&
          a['y'] == null &&
          a['dx'] == null &&
          a['dy'] == null &&
          a['by'] == null &&
          a['position'] == null &&
          a['place'] == null;
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        ),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang bisa dipindah.';
      } else if (isZ) {
        final front = const {'front', 'forward', 'depan', 'top_layer'}
            .contains(toRaw);
        var unchanged = 0;
        for (final t in targets) {
          final parent = t.path.sublist(0, t.path.length - 1);
          final sibs = state
              .where(
                (o) =>
                    o.path.length == t.path.length &&
                    _samePath(o.path.sublist(0, o.path.length - 1), parent),
              )
              .toList();
          if (sibs.length < 2) {
            unchanged++;
            continue;
          }
          final idx = front ? sibs.length - 1 : 0;
          final cur = sibs.indexWhere((o) => _samePath(o.path, t.path));
          if (cur < 0 || (front ? cur == 0 : cur == sibs.length - 1)) {
            unchanged++;
            continue;
          }
          ops.add({
            'op': 'move',
            'path': List<int>.from(t.path),
            'index': idx,
          });
        }
        if (ops.isEmpty) {
          summary =
              'Layer "${targets.first.displayName}" sudah berada di ${front ? 'paling depan' : 'paling belakang'}.';
        } else {
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          final pos = front ? 'paling depan' : 'paling belakang';
          status = multi
              ? 'AI memindahkan ${ops.length} layer ke $pos...'
              : 'AI memindahkan "${targets.first.displayName}" ke $pos...';
          summary = multi
              ? '${ops.length} layer dipindah ke $pos${unchanged > 0 ? ' ($unchanged sudah di posisi)' : ''}.'
              : 'Layer "${targets.first.displayName}" dipindah ke $pos.';
        }
      } else {
        final dx = _jsonNum(a['dx'] ?? a['move_x'] ?? a['moveX']);
        final dy = _jsonNum(a['dy'] ?? a['move_y'] ?? a['moveY']);
        final dz = _jsonNum(a['dz']);
        final by = _doubles(a['by']);
        final relX = dx ?? (by != null && by.isNotEmpty ? by[0] : null);
        final relY = dy ?? (by != null && by.length > 1 ? by[1] : null);
        final relZ = dz ?? (by != null && by.length > 2 ? by[2] : null);
        final xN = _jsonNum(a['x']);
        final yN = _jsonNum(a['y']);
        final posRaw = (a['position'] ?? a['place'] ?? a['to'] ?? '')
            .toString()
            .trim();
        final place = posRaw.isEmpty ? const _PlaceSpec() : _parsePlaceSpec(posRaw.toLowerCase());
        if (relX != null || relY != null || relZ != null) {
          for (final t in targets) {
            ops.add({
              'op': 'translate',
              'path': List<int>.from(t.path),
              'by': [relX ?? 0.0, relY ?? 0.0, relZ ?? 0.0],
            });
          }
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI menggeser ${targets.length} layer...'
              : 'AI menggeser "${targets.first.displayName}"...';
          summary = multi
              ? '${targets.length} layer digeser (${(relX ?? 0).round()}, ${(relY ?? 0).round()}) px.'
              : 'Layer "${targets.first.displayName}" digeser (${(relX ?? 0).round()}, ${(relY ?? 0).round()}) px.';
        } else if (xN != null || yN != null || !place.isEmpty) {
          for (final t in targets) {
            final cur = t.location.length >= 3
                ? t.location
                : [sceneWidth / 2, sceneHeight / 2, 0.0];
            double nx;
            if (xN != null) {
              nx = xN.abs() <= 1.0 ? xN * sceneWidth : xN;
            } else if (place.pxX != null) {
              nx = place.pxX!;
            } else if (place.x != null) {
              nx = place.x! * sceneWidth;
            } else {
              nx = cur[0];
            }
            double ny;
            if (yN != null) {
              ny = yN.abs() <= 1.0 ? yN * sceneHeight : yN;
            } else if (place.pxY != null) {
              ny = place.pxY!;
            } else if (place.y != null) {
              ny = place.y! * sceneHeight;
            } else {
              ny = cur[1];
            }
            ops.addAll(_staticOps(t.path, 'location', [nx, ny, cur[2]]));
          }
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI memindahkan ${targets.length} layer...'
              : 'AI memindahkan "${targets.first.displayName}"...';
          summary = multi
              ? '${targets.length} layer dipindahkan ke posisi baru.'
              : 'Layer "${targets.first.displayName}" dipindahkan ke posisi baru.';
        } else {
          summary = 'Posisi tujuan tidak disebutkan.';
        }
      }
    } else if (type == 'size' || type == 'set_size' || type == 'scale' || type == 'resize') {
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        ),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang bisa diubah ukurannya.';
      } else {
        final sizeN = _jsonNum(
          a['size'] ?? a['font_size'] ?? a['fontSize'] ?? a['value'],
        );
        final byList = _doubles(a['by']);
        double? factor = _jsonNum(
          a['factor'] ?? a['scale'] ?? a['ratio'] ?? a['multiplier'],
        );
        final pctN = _jsonNum(a['percent']);
        if (factor == null && pctN != null) factor = pctN / 100.0;
        if (factor == null && byList != null && byList.isNotEmpty) {
          factor = byList.first;
        }
        if (sizeN != null) {
          final fs = sizeN.clamp(8.0, 400.0).toDouble();
          for (final t in targets) {
            if (t.isText) {
              ops.add(_setTextOp(t.path, size: fs));
            } else {
              final f = factor ?? (sizeN > 10 ? sizeN / 100.0 : sizeN);
              if (f > 0) {
                ops.add({
                  'op': 'scale_by',
                  'path': List<int>.from(t.path),
                  'by': [f, f],
                });
              }
            }
          }
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI mengubah ukuran ${targets.length} layer...'
              : 'AI mengubah ukuran "${targets.first.displayName}"...';
          summary = multi
              ? 'Ukuran ${targets.length} layer diperbarui.'
              : 'Ukuran "${targets.first.displayName}" diperbarui.';
        } else if (factor != null && factor > 0) {
          final f = factor.clamp(0.01, 20.0).toDouble();
          if (type == 'scale' || type == 'resize') {
            for (final t in targets) {
              if (t.isText) {
                final base = t.textSize > 0 ? t.textSize : 72.0;
                ops.add(
                  _setTextOp(
                    t.path,
                    size: (base * f).clamp(8.0, 400.0).toDouble(),
                  ),
                );
              } else {
                ops.add({
                  'op': 'scale_by',
                  'path': List<int>.from(t.path),
                  'by': [f, f],
                });
              }
            }
          } else {
            for (final t in targets) {
              if (t.isText) {
                final base = t.textSize > 0 ? t.textSize : 72.0;
                ops.add(
                  _setTextOp(
                    t.path,
                    size: (base * f).clamp(8.0, 400.0).toDouble(),
                  ),
                );
              } else {
                ops.add({
                  'op': 'scale_by',
                  'path': List<int>.from(t.path),
                  'by': [f, f],
                });
              }
            }
          }
          final multi = targets.length > 1;
          final what = f >= 1 ? 'diperbesar' : 'diperkecil';
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI menskalakan ${targets.length} layer...'
              : 'AI menskalakan "${targets.first.displayName}"...';
          summary = multi
              ? '${targets.length} layer $what ${f.toStringAsFixed(2)}x.'
              : 'Layer "${targets.first.displayName}" $what ${f.toStringAsFixed(2)}x.';
        } else {
          summary = 'Ukuran atau faktor skala tidak disebutkan.';
        }
      }
    } else if (type == 'duration' ||
        type == 'set_duration' ||
        type == 'timing' ||
        type == 'set_timing' ||
        type == 'set_time' ||
        type == 'trim') {
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        ),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang durasinya bisa diatur.';
      } else {
        final startN = _jsonNum(a['start_ms'] ?? a['startMs']);
        final endN = _jsonNum(a['end_ms'] ?? a['endMs'] ?? a['end']);
        final durMsN = _jsonNum(a['duration_ms'] ?? a['durationMs'] ?? a['ms']);
        final durSecN = _jsonNum(a['duration'] ?? a['seconds']);
        final deltaN = _jsonNum(a['delta_ms'] ?? a['deltaMs'] ?? a['delta']);
        final absDur = durMsN?.round() ??
            (durSecN != null ? (durSecN * 1000).round() : null);
        final delta = deltaN?.round();
        if (startN == null &&
            endN == null &&
            absDur == null &&
            delta == null) {
          summary = 'Durasi tidak disebutkan.';
        } else {
          for (final t in targets) {
            var s = t.startMs;
            var e = t.endMs > t.startMs ? t.endMs : t.startMs + 1000;
            var handledDelta = false;
            if (delta != null) {
              e = s + math.max(100, (e - s) + delta);
              handledDelta = true;
            }
            if (startN != null) {
              final dur = absDur ?? (e - s);
              s = startN.round();
              e = s + dur;
            }
            if (absDur != null) {
              e = s + math.max(100, absDur);
            }
            if (endN != null && absDur == null && !handledDelta) {
              e = math.max(endN.round(), s + 100);
            }
            if (s < 0) s = 0;
            if (e <= s) e = s + 100;
            ops.add({
              'op': 'set_timing',
              'path': List<int>.from(t.path),
              'start_ms': s,
              'end_ms': e,
            });
          }
          final multi = targets.length > 1;
          final first = targets.first;
          select = multi ? null : List<int>.from(first.path);
          clearSel = multi;
          final s0 = ops.first['start_ms'] as int;
          final e0 = ops.first['end_ms'] as int;
          status = multi
              ? 'AI mengatur durasi ${targets.length} layer...'
              : 'AI mengatur durasi "${first.displayName}"...';
          summary = multi
              ? 'Durasi ${targets.length} layer diperbarui.'
              : 'Durasi "${first.displayName}" diatur ke ${_fmtSecs(e0 - s0)} (mulai ${_fmtSecs(s0)}, selesai ${_fmtSecs(e0)}).';
          if (!multi) {
            preview = (s0 + math.min(300, math.max(1, (e0 - s0) ~/ 2)))
                .clamp(s0, math.max(s0, e0 - 1))
                .toInt();
          }
        }
      }
    } else if (type == 'speed' ||
        type == 'set_speed' ||
        type == 'playback_speed' ||
        type == 'retime') {
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        ),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang kecepatannya bisa diubah.';
      } else {
        final spN = _jsonNum(a['speed'] ?? a['value'] ?? a['rate'] ?? a['factor']);
        final pctN = _jsonNum(a['percent']);
        var dir = (a['direction'] ?? a['mode'] ?? '').toString().trim().toLowerCase();
        if (dir.isEmpty) {
          if (a['faster'] == true) dir = 'faster';
          if (a['slower'] == true || a['slowmo'] == true || a['slow'] == true) {
            dir = 'slower';
          }
        }
        final faster = const {'faster', 'up', 'percepat', 'increase', 'speed_up'}
            .contains(dir);
        final slower = const {
          'slower',
          'down',
          'perlambat',
          'decrease',
          'slowmo',
          'slow',
          'slow_mo',
        }.contains(dir);
        final speeds = <double>[];
        for (final t in targets) {
          final cur = t.speed > 0 ? t.speed : 1.0;
          double? next;
          if (spN != null) {
            next = spN > 10 ? spN / 100.0 : spN;
          } else if (pctN != null) {
            final p = pctN / 100.0;
            if (faster) {
              next = cur * (1 + p);
            } else if (slower) {
              next = cur * math.max(0.1, 1 - p);
            } else {
              next = cur * p;
            }
          } else if (faster) {
            next = cur * 1.5;
          } else if (slower) {
            next = cur * 0.7;
          }
          if (next == null || !next.isFinite || next <= 0) continue;
          final sp = next.clamp(0.05, 8.0).toDouble();
          final dur0 = t.durationMs > 0 ? t.durationMs : 1000;
          ops.add({
            'op': 'set_speed',
            'path': List<int>.from(t.path),
            'speed': sp,
            'from': [cur, dur0],
          });
          speeds.add(sp);
        }
        if (ops.isEmpty) {
          summary = 'Kecepatan baru tidak disebutkan.';
        } else {
          final multi = targets.length > 1;
          final first = targets.first;
          select = multi ? null : List<int>.from(first.path);
          clearSel = multi;
          status = multi
              ? 'AI mengubah kecepatan ${targets.length} layer...'
              : 'AI mengubah kecepatan "${first.displayName}"...';
          summary = multi
              ? 'Kecepatan ${targets.length} layer diubah ke ${speeds.map((s) => '${s.toStringAsFixed(2)}x').join(', ')}.'
              : 'Kecepatan "${first.displayName}" diubah ke ${speeds.first.toStringAsFixed(2)}x.';
        }
      }
    } else if (type == 'opacity' ||
        type == 'set_opacity' ||
        type == 'transparency' ||
        type == 'alpha') {
      targets = _jsonTargets(
        a,
        state,
        selectedPath: sel,
        focusPaths: focus,
        category: _jsonCategory(a),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada layer yang opacity-nya bisa diatur.';
      } else {
        final vRaw = a['value'] ?? a['opacity'] ?? a['alpha'];
        double? absV;
        if (vRaw is String) {
          final s = vRaw.trim();
          final n = _jsonNum(s);
          if (n != null) {
            absV = s.endsWith('%') || n > 1 ? n / 100.0 : n;
          }
        } else {
          final n = _jsonNum(vRaw);
          if (n != null) absV = n > 1 ? n / 100.0 : n;
        }
        final pctN = _jsonNum(a['percent']);
        if (absV == null && pctN != null) absV = pctN / 100.0;
        final deltaV = _jsonNum(a['delta']);
        final rel = (a['relative'] ?? a['mode'] ?? '').toString().trim().toLowerCase();
        final more = const {'more', 'increase', 'up', 'naik', 'tambah'}.contains(rel);
        final less = const {'less', 'decrease', 'down', 'turun', 'kurang'}.contains(rel);
        for (final t in targets) {
          double v;
          if (deltaV != null) {
            v = t.opacity + deltaV;
          } else if (more) {
            v = t.opacity * 1.25;
          } else if (less) {
            v = t.opacity * 0.75;
          } else if (absV != null) {
            v = absV;
          } else {
            continue;
          }
          ops.addAll(
            _staticOps(t.path, 'opacity', [v.clamp(0.0, 1.0).toDouble()]),
          );
        }
        if (ops.isEmpty) {
          summary = 'Nilai opacity tidak disebutkan.';
        } else {
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI mengatur opacity ${targets.length} layer...'
              : 'AI mengatur opacity "${targets.first.displayName}"...';
          summary = multi
              ? 'Opacity ${targets.length} layer diubah.'
              : 'Opacity "${targets.first.displayName}" diubah.';
        }
      }
    } else if (type == 'color' ||
        type == 'set_color' ||
        type == 'fill_color' ||
        type == 'recolor' ||
        type == 'tint') {
      final color = _jsonColor(
        a['color'] ?? a['fill_color'] ?? a['fillColor'] ?? a['value'] ?? a['hex'],
      );
      final targetStr = (a['target'] ?? '').toString().trim().toLowerCase();
      final isBg =
          a['background'] == true ||
          const {'background', 'bg', 'latar', 'latar_belakang', 'canvas'}
              .contains(targetStr);
      if (color == null) {
        summary = 'Warna tidak valid.';
      } else if (isBg) {
        ops.add({'op': 'set_scene', 'background': color});
        affectsFocus = false;
        status = 'AI mengganti background project...';
        summary = 'Background project diubah ke ${_hexColor(color)}.';
      } else {
        targets = _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        );
        if (targets.isEmpty) {
          summary = 'Tidak ada layer yang bisa diwarnai.';
        } else {
          final neon = a['glow'] == true || a['neon'] == true;
          for (final t in targets) {
            ops.addAll(_staticOps(t.path, 'fill_color', color));
            if (neon && t.kind != 'audio' && t.kind != 'camera') {
              ops.addAll(_effectOps(t, _fxGlow, {'color': color}));
            }
          }
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI mewarnai ${targets.length} layer...'
              : 'AI mewarnai "${targets.first.displayName}"...';
          summary = multi
              ? '${targets.length} layer diubah ke warna ${_hexColor(color)}.'
              : 'Layer "${targets.first.displayName}" diubah ke warna ${_hexColor(color)}${neon ? ' dengan glow' : ''}.';
        }
      }
    } else if (type == 'background' ||
        type == 'set_background' ||
        type == 'bg' ||
        type == 'background_color') {
      final color = _jsonColor(a['color'] ?? a['background'] ?? a['value'] ?? a['hex']);
      if (color == null) {
        summary = 'Warna background tidak valid.';
      } else {
        ops.add({'op': 'set_scene', 'background': color});
        affectsFocus = false;
        status = 'AI mengganti background project...';
        summary = 'Background project diubah ke ${_hexColor(color)}.';
      }
    } else if (type == 'media_fill' ||
        type == 'set_media_fill' ||
        type == 'fill_mode' ||
        type == 'media_mode') {
      final modeRaw = (a['mode'] ?? a['value'] ?? a['fill'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final mode = const {'fit', 'fill', 'stretch'}.contains(modeRaw)
          ? modeRaw
          : modeRaw == 'contain'
          ? 'fit'
          : modeRaw == 'cover'
          ? 'fill'
          : null;
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: 'media',
        ).where((l) => l.isMedia).toList(),
      );
      if (mode == null) {
        summary = 'Mode media harus fit, fill, atau stretch.';
      } else if (targets.isEmpty) {
        summary = 'Tidak ada foto/video untuk diubah modenya.';
      } else {
        for (final t in targets) {
          ops.add({
            'op': 'set_media_fill',
            'path': List<int>.from(t.path),
            'mode': mode,
          });
        }
        final multi = targets.length > 1;
        final label = mode == 'fit'
            ? 'Fit'
            : mode == 'fill'
            ? 'Fill'
            : 'Stretch';
        select = multi ? null : List<int>.from(targets.single.path);
        clearSel = multi;
        status = multi
            ? 'AI mengubah mode media ${targets.length} layer ke $label...'
            : 'AI mengubah mode media "${targets.first.displayName}" ke $label...';
        summary = multi
            ? 'Mode media ${targets.length} layer diubah ke $label.'
            : 'Mode media "${targets.first.displayName}" diubah ke $label.';
      }
    } else if (type == 'effect' ||
        type == 'add_effect' ||
        type == 'set_effect' ||
        type == 'update_effect' ||
        type == 'remove_effect' ||
        type == 'delete_effect' ||
        type == 'hide_effect' ||
        type == 'show_effect' ||
        type == 'toggle_effect') {
      final nameRaw = (a['name'] ??
              a['effect'] ??
              a['effect_id'] ??
              a['effect_name'] ??
              '')
          .toString()
          .trim();
      final fx = _fxDefByName(nameRaw) ?? _fxMentioned(nameRaw.toLowerCase());
      final isRemove = type == 'remove_effect' ||
          type == 'delete_effect' ||
          const {'remove', 'delete', 'hapus'}.contains(act);
      final isHide = type == 'hide_effect' ||
          const {'hide', 'disable', 'off', 'matikan'}.contains(act);
      final isShow = type == 'show_effect' ||
          const {'show', 'enable', 'on', 'nyalakan'}.contains(act);
      targets = _topTargets(
        _jsonTargets(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
          category: _jsonCategory(a),
        ).where(
          (l) => l.kind != 'audio' && l.kind != 'camera' && l.kind != 'null',
        ).toList(),
      );
      if (nameRaw.isEmpty && isRemove) {
        if (targets.isEmpty) {
          summary = 'Tidak ada layer yang efeknya bisa dihapus.';
        } else {
          for (final t in targets) {
            for (var i = t.effects.length - 1; i >= 0; i--) {
              ops.add({
                'op': 'remove_effect',
                'path': List<int>.from(t.path),
                'index': i,
              });
            }
          }
          if (ops.isEmpty) {
            summary = 'Tidak ada efek pada layer yang dipilih.';
          } else {
            final multi = targets.length > 1;
            select = multi ? null : List<int>.from(targets.single.path);
            clearSel = multi;
            status = 'AI menghapus efek...';
            summary = multi
                ? 'Semua efek di ${targets.length} layer dihapus.'
                : 'Semua efek di "${targets.first.displayName}" dihapus.';
          }
        }
      } else if (fx == null) {
        summary = 'Efek "${nameRaw.isEmpty ? '?' : nameRaw}" tidak dikenali.';
      } else if (targets.isEmpty) {
        summary = 'Tidak ada layer untuk diberi efek.';
      } else if (isRemove || isHide || isShow) {
        for (final t in targets) {
          final idx = t.effects.lastIndexOf(fx.id);
          if (idx < 0) continue;
          if (isRemove) {
            ops.add({
              'op': 'remove_effect',
              'path': List<int>.from(t.path),
              'index': idx,
            });
          } else {
            ops.add({
              'op': 'set_effect',
              'path': List<int>.from(t.path),
              'index': idx,
              'hidden': isHide,
              'params': const <Map<String, Object?>>[],
            });
          }
        }
        if (ops.isEmpty) {
          summary = 'Efek ${fx.label} tidak ditemukan pada layer target.';
        } else {
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          status = multi
              ? 'AI mengubah efek ${fx.label} di ${targets.length} layer...'
              : 'AI mengubah efek ${fx.label}...';
          summary = isRemove
              ? (multi
                  ? 'Efek ${fx.label} dihapus dari ${targets.length} layer.'
                  : 'Efek ${fx.label} dihapus dari "${targets.first.displayName}".')
              : (multi
                  ? 'Efek ${fx.label} ${isHide ? 'dimatikan' : 'diaktifkan'} di ${targets.length} layer.'
                  : 'Efek ${fx.label} di "${targets.first.displayName}" ${isHide ? 'dimatikan' : 'diaktifkan'}.');
        }
      } else {
        final ov = _jsonFxOverrides(fx, a);
        var added = 0;
        var updated = 0;
        for (final t in targets) {
          final has = t.effects.contains(fx.id);
          if (has && ov.isEmpty) continue;
          final fops = _effectOps(t, fx, ov);
          if (fops.isEmpty) continue;
          ops.addAll(fops);
          if (has) {
            updated++;
          } else {
            added++;
          }
        }
        if (ops.isEmpty) {
          summary = 'Efek ${fx.label} sudah terpasang dan tidak ada perubahan.';
        } else {
          final multi = targets.length > 1;
          select = multi ? null : List<int>.from(targets.single.path);
          clearSel = multi;
          final paramText = ov.isEmpty ? '' : ' (${_fxParamSummary(ov)})';
          status = added > 0 && updated == 0
              ? 'AI menambahkan efek ${fx.label}...'
              : 'AI memperbarui efek ${fx.label}...';
          summary = multi
              ? 'Efek ${fx.label} diterapkan ke ${added + updated} layer$paramText.'
              : added > 0
              ? 'Efek ${fx.label} ditambahkan ke "${targets.first.displayName}"$paramText.'
              : 'Efek ${fx.label} di "${targets.first.displayName}" diperbarui$paramText.';
        }
      }
    } else if (type == 'zoom' ||
        type == 'zoom_in' ||
        type == 'zoom_out' ||
        type == 'ken_burns') {
      final out = type == 'zoom_out' ||
          (a['direction'] ?? '').toString().toLowerCase() == 'out';
      double amount = 1.08;
      final explicit = _jsonNum(
        a['amount'] ?? a['factor'] ?? a['scale'] ?? a['zoom'] ?? a['value'],
      );
      final pctN = _jsonNum(a['percent']);
      if (explicit != null) {
        amount = explicit;
      } else if (pctN != null) {
        final p = pctN / 100.0;
        amount = out ? math.max(0.2, 1 - p) : 1 + p;
      } else if (out) {
        amount = 0.92;
      }
      amount = amount.clamp(0.2, 3.0).toDouble();
      targets = _topTargets(
        _jsonTargetsVisualDefault(
          a,
          state,
          selectedPath: sel,
          focusPaths: focus,
        ).where((l) => l.isVisual).toList(),
      );
      if (targets.isEmpty) {
        summary = 'Tidak ada foto/video untuk diberi animasi zoom.';
      } else {
        for (final t in targets) {
          final s = t.scale.length >= 2
              ? [
                  t.scale[0].clamp(0.1, 10.0).toDouble(),
                  t.scale[1].clamp(0.1, 10.0).toDouble(),
                ]
              : const [1.0, 1.0];
          ops.addAll(
            _keyedOps(t.path, 'scale', [
              (0.0, [s[0], s[1]]),
              (0.5, [s[0] * amount, s[1] * amount]),
              (1.0, [s[0], s[1]]),
            ]),
          );
        }
        final multi = targets.length > 1;
        select = multi ? null : List<int>.from(targets.single.path);
        clearSel = multi;
        status = multi
            ? 'AI menambahkan animasi zoom ke ${targets.length} layer...'
            : 'AI menambahkan animasi zoom ke "${targets.first.displayName}"...';
        summary = multi
            ? 'Animasi zoom ${amount >= 1 ? 'in' : 'out'} diterapkan ke ${targets.length} layer.'
            : 'Animasi zoom ${amount >= 1 ? 'in' : 'out'} diterapkan ke "${targets.first.displayName}".';
        preview = projectDurationMs > 0
            ? (projectDurationMs * 0.5).round()
            : null;
      }
    } else if (type == 'fade' ||
        type == 'fade_in' ||
        type == 'fade_out' ||
        type == 'fade_in_out' ||
        type == 'set_fade') {
      var mode = 'both';
      final mRaw = (a['mode'] ?? a['direction'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (type == 'fade_in' || mRaw == 'in' || mRaw == 'fade_in') {
        mode = 'in';
      } else if (type == 'fade_out' || mRaw == 'out' || mRaw == 'fade_out') {
        mode = 'out';
      }
      int fadeMs = 500;
      final msN = _jsonNum(a['ms'] ?? a['duration_ms'] ?? a['durationMs'] ?? a['fade_ms']);
      final secN = _jsonNum(a['duration'] ?? a['seconds']);
      if (msN != null) {
        fadeMs = msN.round();
      } else if (secN != null) {
        fadeMs = (secN * 1000).round();
      }
      fadeMs = fadeMs.clamp(50, 3000);
      targets = _jsonTargetsVisualDefault(
        a,
        state,
        selectedPath: sel,
        focusPaths: focus,
      ).where((l) => l.endMs > l.startMs).toList();
      if (targets.isEmpty) {
        summary = 'Tidak ada layer untuk diberi efek fade.';
      } else {
        for (final t in targets) {
          ops.addAll(
            _opacityOps(
              t.path,
              _fadeOpacityKeys(t.endMs - t.startMs, fadeMs, mode),
            ),
          );
        }
        final which = mode == 'in'
            ? 'fade in'
            : mode == 'out'
            ? 'fade out'
            : 'fade in/out';
        final multi = targets.length > 1;
        select = multi ? null : List<int>.from(targets.single.path);
        clearSel = multi;
        status = 'AI menambahkan efek $which...';
        summary = multi
            ? 'Efek $which diterapkan ke ${targets.length} layer.'
            : 'Efek $which diterapkan ke "${targets.first.displayName}".';
        preview = projectDurationMs > 0
            ? (projectDurationMs * 0.5).round()
            : null;
      }
    } else if (type.isEmpty) {
      final t = (a['text'] ?? a['message'] ?? a['reply'] ?? '').toString().trim();
      if (t.isNotEmpty) {
        chats.add(t);
      } else {
        notes.add('Aksi tanpa tipe tidak dikenali.');
      }
    } else {
      notes.add('Aksi "$typeRaw" tidak dikenali.');
    }

    if (ops.isNotEmpty) {
      final selAfter = select ?? (clearSel ? null : sel);
      state = _simulateOps(
        state,
        ops,
        sceneWidth: sceneWidth,
        sceneHeight: sceneHeight,
        selectedPath: selAfter,
      );
      sel = selAfter;
      if (planSteps != null) {
        final cleaned = planSteps.where((s) => s.ops.isNotEmpty).toList();
        if (cleaned.isNotEmpty) {
          steps.addAll(cleaned);
        } else {
          steps.add(AiPlanStep(status ?? 'AI menerapkan perubahan...', ops));
        }
      } else {
        steps.add(AiPlanStep(status ?? 'AI menerapkan perubahan...', ops));
      }
      if (summary != null && summary.isNotEmpty) summaries.add(summary);
      if (select != null) {
        selectPath = List<int>.from(select);
        clearSelection = false;
      } else if (clearSel) {
        selectPath = null;
        clearSelection = true;
      }
      if (dropFocus) {
        focus = null;
        deleted = true;
        focusChanged = true;
      } else if (affectsFocus) {
        final paths =
            focusAfter ??
            (targets.isNotEmpty
                ? _targetPaths(targets)
                : (select != null ? [List<int>.from(select)] : null));
        if (paths != null && paths.isNotEmpty) {
          focus = paths;
          focusChanged = true;
        }
      }
      if (preview != null) previewAt = preview;
      if (vA != null) verifyA = vA;
      if (vB != null) verifyB = vB;
    } else if (summary != null && summary.isNotEmpty) {
      notes.add(summary);
    }
  }

  final parts = <String>[
    if (reply.isNotEmpty) reply,
    ...chats,
    ...summaries,
    ...notes,
  ];
  return AiPlan(
    steps: steps,
    summary: parts.isEmpty ? 'Tidak ada perubahan.' : parts.join(' '),
    previewAtMs: previewAt,
    verifyA: verifyA,
    verifyB: verifyB,
    selectPath: selectPath,
    clearSelection: clearSelection,
    targets: focusChanged && focus != null ? focus : const [],
    clearFocus: deleted && focus == null,
  );
}

/// Builds the prompt sent to an LLM so it can answer with a JSON edit plan.
///
/// [layers] is the complete layer tree (text, photos, shapes...). [history]
/// holds the earlier chat turns as `{role, text}` so follow-up commands such
/// as "buat lebih besar" or "ganti warnanya" can be understood in context.
String aiPlanPrompt({
  required String userPrompt,
  List<AiLayerRef>? layers,
  List<AiLayerRef>? media,
  int projectDurationMs = 3000,
  List<int>? selectedPath,
  int sceneWidth = 1080,
  int sceneHeight = 1920,
  List<Map<String, String>> history = const [],
}) {
  final all = layers ?? media ?? const <AiLayerRef>[];
  final selected = selectedPath == null
      ? 'tidak ada'
      : '#${selectedPath.last} (path ${selectedPath.join('.')})';
  final buf = StringBuffer()
    ..writeln(
      'Kamu adalah AI editor video di CatsLoveCut, editor video vertikal. '
      'Pahami permintaan pengguna (Indonesia/Inggris, termasuk perintah '
      'gabungan dan lanjutan) lalu ubah project yang AKTIF memakai aksi edit.',
    )
    ..writeln()
    ..writeln(
      'Balas HANYA dengan satu objek JSON valid (tanpa penjelasan di luar JSON):',
    )
    ..writeln('{"reply": "balasan singkat", "actions": [ ...aksi... ]}')
    ..writeln(
      'Jika tidak ada yang perlu diedit (pertanyaan/obrolan), kirim '
      '"actions": []. JANGAN mengaku sudah mengubah sesuatu tanpa memasukkannya '
      'ke actions. Jangan mengarang id layer; pakai layer dari daftar di bawah.',
    )
    ..writeln()
    ..writeln('PROJECT:')
    ..writeln(
      '- Scene ${sceneWidth}x$sceneHeight, durasi project ${projectDurationMs}ms, '
      'layer terpilih: $selected',
    )
    ..writeln(
      '- Layer (urut dari bawah ke atas; path=[id] untuk layer root, '
      'children = isi grup):',
    );
  if (all.isEmpty) {
    buf.writeln('  (project masih kosong)');
  } else {
    for (final l in all) {
      buf.writeln('  ${jsonEncode(l.toContext())}');
    }
  }
  buf
    ..writeln()
    ..writeln('ATURAN TARGET:')
    ..writeln(
      '- Tiap aksi boleh punya "target": "selected" | "all" | "latest" | nama/label '
      'layer (mis. "teks 1", "foto 2") | id angka, atau pakai "id"/"path" langsung.',
    )
    ..writeln(
      '- Tanpa target: pakai layer terpilih; jika tidak ada, pakai layer yang '
      'diedit aksi sebelumnya / perintah sebelumnya; jika tetap tidak ada, '
      'layer terbaru. Untuk transisi/jj/zoom/fade tanpa target dipakai semua foto/video.',
    )
    ..writeln(
      '- Perintah lanjutan (mis. "perbesar lagi", "ganti warnanya", "hapus efeknya") '
      'merujuk layer yang baru diedit sebelumnya atau yang sedang terpilih.',
    )
    ..writeln()
    ..writeln('SATUAN:')
    ..writeln(
      '- Koordinat x/y absolut: pecahan 0..1 dari scene (0.5,0.5 = tengah) atau '
      'piksel. dx/dy = geser relatif dalam piksel. Ukuran teks = poin (mis. 72).',
    )
    ..writeln(
      '- Warna: nama ("merah", "neon pink"), "#RRGGBB", atau [r,g,b,a] 0..1. '
      'Durasi/waktu dalam milidetik (ms). Kecepatan 1 = normal, 2 = 2x.',
    )
    ..writeln()
    ..writeln('AKSI YANG DIDUKUNG (field "type"):')
    ..writeln(
      '- transition {duration_ms?: 500} : crossfade antar 2 foto (timing overlap + opacity).',
    )
    ..writeln(
      '- jj : jedag jedug (potong foto per beat + zoom + crossfade + teks JJ).',
    )
    ..writeln(
      '- add_text {content, size?, color?, align? "left|center|right", font_family?, '
      'font_weight? "300".."900", x?, y?, start_ms?, end_ms?, duration_ms?, '
      'neon?, glow?, fade? "in|out|both", position? "top|center|bottom|top left|..."}',
    )
    ..writeln(
      '- set_text {target?, content?, size?, align?, font_family?, font_weight?, bold?} '
      ': ubah isi dan/atau gaya teks yang sudah ada.',
    )
    ..writeln(
      '- text_style {target?, size?, align?, font_family?, font_weight?, bold?}',
    )
    ..writeln(
      '- rename {target?, name?} : ganti nama/label layer. Untuk nama project: '
      'rename_project {title} atau target "project".',
    )
    ..writeln(
      '- position {target?, dx?, dy?} relatif (px), atau {x?, y?} absolut (0..1 / px), '
      'atau {position?: "center|top|bottom|left|right|top left|bottom right|..."}. '
      'Urutan lapisan: move {target?, to: "front"|"back"}.',
    )
    ..writeln(
      '- size {target?, size?} : ukuran font teks, atau persen ukuran asli foto '
      '(120 = 1.2x). scale {target?, factor? | percent?} : perkalian relatif.',
    )
    ..writeln(
      '- duration {target?, duration_ms?, start_ms?, end_ms?, delta_ms?} : ubah timing layer.',
    )
    ..writeln(
      '- speed {target?, speed? | percent?, direction? "faster"|"slower"} : percepat/perlambat.',
    )
    ..writeln(
      '- opacity {target?, value? (0..1 atau "50%"), percent?, delta?, mode? "more"|"less"}',
    )
    ..writeln(
      '- color {target?, color, glow?} : warna layer/teks. background {color} : '
      'warna latar project.',
    )
    ..writeln('- media_fill {target?, mode: "fit"|"fill"|"stretch"} : mode isi foto/video.')
    ..writeln(
      '- effect {target?, name: "glow"|"blur"|"shake"|"vignette"|"invert"|'
      '"brightcont"|"fade", action?: "add"|"remove"|"hide"|"show", params?: {...}, '
      'radius?, alpha?, hardness?, color?, strength?, brightness?, contrast?, mag?, speed?} '
      ': tambah/ubah/hapus efek. params memakai nama parameter efek.',
    )
    ..writeln(
      '- zoom {target?, amount? (default 1.08; <1 = zoom out), percent?, direction?} '
      ': animasi zoom pulse.',
    )
    ..writeln(
      '- fade {target?, mode: "in"|"out"|"both", duration_ms?} : fade opacity.',
    )
    ..writeln('- delete {target?} : hapus layer. hide {target?} / show {target?}.')
    ..writeln('- duplicate {target?, count?} : salin layer.')
    ..writeln('- chat {text} : balasan tanpa edit (atau cukup isi "reply").')
    ..writeln()
    ..writeln('CONTOH:')
    ..writeln(
      'Permintaan: "buat transisi 2 foto lalu tambahkan judul \'Halo\' warna neon pink di atas"',
    )
    ..writeln(
      '{"reply":"Siap, transisi dan judul dibuat.","actions":['
      '{"type":"transition","duration_ms":500},'
      '{"type":"add_text","content":"Halo","position":"top","color":"neon pink",'
      '"neon":true,"size":96}]}',
    )
    ..writeln(
      'Permintaan: "perbesar judulnya 1.5x lalu warnai kuning dan kasih glow"',
    )
    ..writeln(
      '{"reply":"Judul diperbesar dan diberi warna kuning glowing.","actions":['
      '{"type":"text_style","target":"selected","size":108},'
      '{"type":"color","target":"selected","color":"kuning","glow":true}]}',
    );
  if (history.isNotEmpty) {
    buf
      ..writeln()
      ..writeln('RIWAYAT PERCAKAPAN (terlama ke terbaru):');
    for (final t in history) {
      final role = (t['role'] ?? 'user').trim();
      final text = (t['text'] ?? '').trim();
      if (text.isEmpty) continue;
      buf.writeln('${role == 'assistant' ? 'AI' : 'User'}: ${text.length > 400 ? '${text.substring(0, 400)}...' : text}');
    }
  }
  buf
    ..writeln()
    ..writeln('PERMINTAAN PENGGUNA SAAT INI:')
    ..writeln(userPrompt.trim().isEmpty ? '(kosong)' : userPrompt.trim())
    ..writeln()
    ..writeln('Jawab hanya dengan JSON.');
  return buf.toString();
}
