import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/project_source.dart';
import 'package:catslovecut/am_home.dart' show versionLabel;
import 'package:catslovecut/core/project_store.dart';

Uint8List _xml(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('store'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('keeps one version per few minutes and restores it', () async {
    final store = DiskProjectStore(Directory('${tmp.path}/projects'));
    final p = await store.add(PickedProject('a.xml', _xml('v1')));
    await store.write(p, _xml('v2'));
    await store.write(p, _xml('v3'));
    final vs = await store.versions(p);
    expect(vs, hasLength(1), reason: 'the second save is too soon for a copy');
    await store.restore(p, vs.single);
    expect(utf8.decode(await store.read(p)), 'v1');
    final after = await store.versions(p);
    expect(after, hasLength(2), reason: 'the restore kept v3 first');
    await store.restore(p, after.first);
    expect(utf8.decode(await store.read(p)), 'v3');
  });

  test('keeps at most $versionsKept versions', () async {
    final store = DiskProjectStore(Directory('${tmp.path}/projects'));
    final p = await store.add(PickedProject('a.xml', _xml('v0')));
    await store.write(p, _xml('v1'));
    for (var i = 0; i < versionsKept + 5; i++) {
      await store.restore(p, (await store.versions(p)).last);
    }
    expect(await store.versions(p), hasLength(versionsKept));
  });

  test('labels versions by day', () {
    final now = DateTime(2026, 12, 13, 18);
    expect(versionLabel(DateTime(2026, 12, 13, 15, 42), now), 'Today 15:42');
    expect(versionLabel(DateTime(2026, 12, 12, 9, 5), now), 'Yesterday 09:05');
    expect(versionLabel(DateTime(2026, 11, 2, 7, 0), now), '2 Nov 2026 07:00');
  });
}
