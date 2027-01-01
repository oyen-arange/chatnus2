import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_multiselect.dart';
import 'package:catslovecut/core/am_render.dart';

// The time bar's and align page's ops are made in Rust (core/src/model/ops.rs `time_ops`,
// `align_ops`) and tested there.

Layer layer(int id, int start, int end) => Layer({
  'path': [id],
  'label': 'l$id',
  'kind': 'shape',
  'hidden': false,
  'start_ms': start,
  'end_ms': end,
  'blending': 'normal',
  'props': <String, dynamic>{},
});

void main() {
  test('time bar mode follows the playhead', () {
    final x = layer(1, 1000, 2000), y = layer(2, 3000, 5000);
    expect(timeBarMode([x, y], 500, 532), TimeBarMode.beforeAll);
    expect(timeBarMode([x, y], 1500, 1532), TimeBarMode.inside);
    expect(timeBarMode([x, y], 6000, 6032), TimeBarMode.afterAll);
  });
}
