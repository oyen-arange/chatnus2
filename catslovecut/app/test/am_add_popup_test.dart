import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_add_popup.dart';
import 'package:catslovecut/media_import.dart';

void main() {
  testWidgets('the Media tab lists the phone media and adds a tapped one', (
    t,
  ) async {
    final added = <String>[];
    var picker = 0;
    Future<List<DeviceMedia>> list({required bool audio}) async => [
      (
        uri: 'content://x/1',
        name: audio ? 'song.mp3' : 'clip.mp4',
        mime: audio ? 'audio/mpeg' : 'video/mp4',
        width: 4,
        height: 2,
        ms: 65000,
      ),
    ];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: AmAddPopup(
              shapes: const [],
              onShape: (_) {},
              onText: () {},
              onMedia: () => picker++,
              onSound: () => picker++,
              onClose: () {},
              onCamera: () {},
              onNull: () {},
              onEmptyGroup: () {},
              onVector: () {},
              onFreehand: () {},
              listMedia: list,
              onDeviceMedia: (m, audio) => added.add('${m.name} $audio'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.byTooltip('Media'));
    await t.pumpAndSettle();
    expect(find.text('1:05'), findsOneWidget, reason: 'the video length');
    await t.tap(find.byTooltip('Add clip.mp4'));
    await t.tap(find.text('View All'));
    expect(added, ['clip.mp4 false']);
    expect(picker, 1);

    await t.tap(find.byTooltip('Audio'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Add song.mp3'));
    expect(added.last, 'song.mp3 true');
  });
}
