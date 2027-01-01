import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/export_result_page.dart';

void main() {
  testWidgets('saves only when asked, once, and shares', (t) async {
    final file = File('${Directory.systemTemp.createTempSync().path}/f.png')
      ..writeAsBytesSync([0]);
    var saves = 0, shares = 0;
    await t.pumpWidget(
      MaterialApp(
        home: ExportResultPage(
          file: file,
          mime: 'image/png',
          onSave: () async {
            saves++;
            return 'Pictures/CatsLoveCut';
          },
          onShare: () async => shares++,
        ),
      ),
    );
    expect(find.text('Share'), findsNWidgets(2));
    expect(saves, 0);

    await t.tap(find.text('Share').last);
    await t.pump();
    expect(shares, 1);

    await t.tap(find.text('Save'));
    await t.pump();
    expect(saves, 1);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Saved to Pictures/CatsLoveCut'), findsOneWidget);
    await t.tap(find.text('Saved'));
    await t.pump();
    expect(saves, 1);
  });
}
