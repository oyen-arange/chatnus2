import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/project_stats.dart';

/// A layer as `am_viewer_layers` describes it.
Map<String, dynamic> layer(
  int id, {
  String kind = 'shape',
  List<(String, bool)> fx = const [],
  Map<String, dynamic> fill = const {},
  List<Map<String, dynamic>> children = const [],
  int keys = 0,
  bool hidden = false,
}) => {
  'path': [id],
  'label': 'l$id',
  'kind': kind,
  'hidden': hidden,
  'start_ms': 0,
  'end_ms': 1000,
  'blending': 'normal',
  'fill': fill,
  'effects': [
    for (final (id, off) in fx)
      {'id': id, 'hidden': off, 'props': <String, dynamic>{}},
  ],
  'props': {
    'opacity': {
      'value': [1],
      'keyed': keys > 0,
      'keys': [
        for (var i = 0; i < keys; i++)
          {
            't': i,
            'easing': 'linear',
            'value': [1],
          },
      ],
    },
  },
  'children': children,
};

void main() {
  test('counts layers, effects and keyframes, groups included', () {
    final s = projectStats([
      for (final j in [
        layer(1, fx: [('a', false), ('b', false), ('a', true)], keys: 3),
        layer(2, fill: {'type': 'media'}, fx: [('a', false)]),
        layer(3, kind: 'audio', hidden: true),
        layer(
          4,
          kind: 'group',
          children: [
            layer(5, kind: 'text', fx: [('b', false)]),
          ],
        ),
      ])
        Layer(j),
    ]);
    expect(s.layers, 5);
    expect(s.hidden, 1);
    expect(s.kinds, {
      'shape': 1,
      'media': 1,
      'audio': 1,
      'group': 1,
      'text': 1,
    });
    expect(s.effects, 4, reason: 'a hidden effect does not count');
    expect(s.effectUse, {'a': 2, 'b': 2});
    expect(s.keyframes, 3);
    expect(s.heaviest.first.$1.label, 'l1');
    expect(s.heaviest.first.$2, 2);
  });
}
