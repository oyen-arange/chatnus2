import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/motive_settings.dart';

void main() {
  test('appVersion follows pubspec.yaml', () {
    final line = File(
      'pubspec.yaml',
    ).readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(line.split(':').last.trim().split('+').first, appVersion);
  });

  test('a release is newer only by its numbers', () {
    expect(isNewer('v0.2.0', '0.1.0'), isTrue);
    expect(isNewer('v0.1.0', '0.1.0'), isFalse);
    expect(isNewer('0.1.1', '0.1.0'), isTrue);
    expect(isNewer('v0.0.9', '0.1.0'), isFalse);
    expect(isNewer('v1.0', '0.9.9'), isTrue);
    expect(isNewer('nightly', '0.1.0'), isFalse);
  });

  test('counts layers and effects in project XML', () {
    const xml = '''
<scene><shape id="1"><effect id="com.alightcreative.effects.tile" locallyApplied="false"/>
<effect id="com.alightcreative.effects.tile"/></shape>
<text id="2"><effect id="com.alightcreative.effects.gaussianblur"/></text>
<embedScene id="3"><audio id="4"/></embedScene></scene>''';
    final c = countXml(xml);
    expect(c.layers, 4);
    expect(c.effects, {'tile': 2, 'gaussianblur': 1});
  });

  test('labels sizes and durations', () {
    expect(bytesLabel(512 * 1024), '512 KB');
    expect(bytesLabel(3 * 1024 * 1024 + 1024 * 512), '3.5 MB');
    expect(bytesLabel(2 << 30), '2.00 GB');
    expect(durationLabel(5 * 60000), '5 m');
    expect(durationLabel(125 * 60000), '2 h 5 m');
  });

  test('Indonesian falls back to English for words it lacks', () {
    expect(tr('Storage'), 'Storage');
    setIndonesianForTest(true);
    expect(tr('Storage'), 'Penyimpanan');
    expect(tr('Not translated'), 'Not translated');
    setIndonesianForTest(false);
  });
}
