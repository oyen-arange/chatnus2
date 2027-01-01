import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/core/am_core.dart';
import 'package:catslovecut/core/project_source.dart';
import 'package:catslovecut/core/project_store.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/editor_page.dart';
import 'package:catslovecut/main.dart';
import 'package:catslovecut/motive_settings.dart' show Release;
import 'package:catslovecut/new_project.dart';
import 'package:catslovecut/video_tool_page.dart';

class FakeSource implements ProjectSource {
  FakeSource(this.next);
  Future<PickedProject?> Function() next;
  @override
  Future<PickedProject?> pick() => next();

  @override
  Future<PickedProject> link(
    String url, {
    void Function(int received, int? total)? onProgress,
  }) async =>
      PickedProject('linked.xml', Uint8List.fromList('<scene/>'.codeUnits));
}

/// The demo scene; its templateLink is read from [bytes], as the core would.
Inspection sample([Uint8List? bytes]) => Inspection({
  'scene': {
    'template_link': RegExp(
      r'templateLink="([^"]*)"',
    ).firstMatch(String.fromCharCodes(bytes ?? Uint8List(0)))?.group(1),
    'title': 'demo',
    'width': '1080',
    'height': '1920',
    'fps': '60',
    'total_time': '2015',
    'amver': '1028427',
    'amplatform': 'android',
  },
  'layers': [
    {
      'kind': 'shape',
      'id': '1',
      'label': 'box',
      'start_time': '0',
      'end_time': '2015',
      'parent': null,
      'group_depth': 0,
      'effects': <String>[],
      'keyframed': ['transform/location'],
    },
  ],
  'unknown_elements': {'mystery': 2},
});

/// Projects in memory: widget tests run in fake time, where real file reads never finish.
class MemoryStore implements ProjectStore {
  final projects = <String, Uint8List>{};
  var _next = 0;

  @override
  Future<List<StoredProject>> list() async => [
    for (final id in projects.keys.toList().reversed) StoredProject(id),
  ];

  @override
  Future<StoredProject> add(PickedProject picked) async {
    final id = '${_next++}';
    projects[id] = picked.bytes;
    return StoredProject(id);
  }

  @override
  Future<Uint8List> read(StoredProject p) async => projects[p.id]!;

  @override
  Future<void> write(StoredProject p, Uint8List bytes) async =>
      projects[p.id] = bytes;

  @override
  Future<void> delete(StoredProject p) async => projects.remove(p.id);

  @override
  Future<StoredProject> duplicate(StoredProject p, Uint8List xml) =>
      add(PickedProject('copy.xml', xml));

  @override
  Future<Uint8List?> thumbnail(StoredProject p) async => null;

  @override
  Future<void> keepThumbnail(StoredProject p, Uint8List png) async {}

  @override
  Future<List<DateTime>> versions(StoredProject p) async => const [];

  @override
  Future<void> restore(StoredProject p, DateTime version) async {}
}

/// The Import card's file path: Import, then Choose File in its dialog.
Future<void> chooseFile(WidgetTester t) async {
  await t.tap(find.text('Import'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 300));
  await t.tap(find.text('Choose File'));
  await t.pump();
}

/// Tests have no GPU: opening a project for the template editor fails, as it says.
Future<Viewer> noGpu(Uint8List _, String? _) async =>
    throw RenderFailure('no GPU in tests');

Future<void> pump(
  WidgetTester t,
  ProjectSource source,
  Inspector inspector, {
  MemoryStore? store,
}) => t
    .pumpWidget(
      MotiveApp(
        source: source,
        inspector: inspector,
        store: Future.value(store ?? MemoryStore()),
        opener: noGpu,
      ),
    )
    .then((_) => t.pump());

void main() {
  final bytes = Uint8List.fromList('<scene/>'.codeUnits);

  testWidgets('empty, then loaded', (t) async {
    await pump(
      t,
      FakeSource(() async => PickedProject('a.xml', bytes)),
      (b) async => sample(b),
    );
    expect(find.text('No projects... yet!'), findsOneWidget);
    await chooseFile(t);
    await t.pumpAndSettle();
    // An import is a template; one opens in the template editor, here refused for want of a GPU.
    expect(find.text('Your templates'), findsOneWidget);
    expect(find.text('Could not open demo: no GPU in tests'), findsOneWidget);
    // AM's project card: title, ratio, resolution, file size, frame rate, duration.
    for (final text in ['demo', '9:16', '1080p', '33b', '60fps', '00:00:02']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.byType(RawImage), findsNothing);
  });

  testWidgets('a chip slides past the middle page without lighting it', (
    t,
  ) async {
    await pump(t, FakeSource(() async => null), (b) async => sample(b));
    Color? templates() => t.widget<Text>(find.text('Templates')).style?.color;
    final grey = templates();
    await t.tap(find.text('Elements'));
    for (var i = 0; i < 25; i++) {
      await t.pump(const Duration(milliseconds: 16));
      expect(templates(), grey, reason: 'frame $i');
    }
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text('Elements')).style?.color, Colors.white);
  });

  testWidgets('Home holds the projects and Tools holds the video tools', (
    t,
  ) async {
    await pump(t, FakeSource(() async => null), (b) async => sample(b));
    expect(find.text('Import project'), findsOneWidget);
    expect(find.text('Compress Video'), findsNothing);
    await t.tap(find.text('Tools'));
    await t.pumpAndSettle();
    for (final tool in VideoTool.values) {
      expect(find.text(tool.title), findsOneWidget);
    }
    expect(find.text('Import project'), findsNothing);
    await t.tap(find.text('Home'));
    await t.pumpAndSettle();
    expect(find.text('Import project'), findsOneWidget);
  });

  test('Change Ratio keeps the shorter side and Fill covers the scene', () {
    ToolVideo v(int w, int h) => ToolVideo(
      file: File('v.mp4'),
      name: 'v.mp4',
      mime: 'video/mp4',
      width: w,
      height: h,
      ms: 1000,
      fps: 30,
      bytes: 1,
    );
    expect(toolSceneSize([v(1920, 1080)], null), (1920, 1080));
    expect(toolSceneSize([v(1920, 1080)], (9, 16)), (1080, 1920));
    expect(toolSceneSize([v(1920, 1080)], (1, 1)), (1080, 1080));
    expect(toolSceneSize([v(1080, 1920)], (4, 5)), (1080, 1350));
    expect(toolSceneSize([v(720, 1280)], (16, 9)), (1280, 720));
    // Sides stay even: 9:16 from a 721 short side.
    expect(toolSceneSize([v(1281, 721)], (9, 16)), (722, 1282));
    // A landscape video fitted into 9:16 is scaled by the height ratio to fill.
    expect(
      fillScale(1920, 1080, 1080, 1920),
      closeTo(1920 / 1080 * 1920 / 1080, 1e-9),
    );
    expect(fillScale(1080, 1920, 1080, 1920), 1);
  });

  testWidgets('a package with two projects imports both', (t) async {
    final store = MemoryStore();
    final second = Uint8List.fromList('<scene title="two"/>'.codeUnits);
    await pump(
      t,
      FakeSource(() async => PickedProject('p.amproj', bytes, more: [second])),
      (b) async => sample(b),
      store: store,
    );
    await chooseFile(t);
    await t.pumpAndSettle();
    // Each project as a template; none goes to Projects before the template editor.
    final xmls = store.projects.values.map(String.fromCharCodes).toList();
    expect(xmls, hasLength(2));
    expect(xmls.where((x) => x.contains('title="two"')), hasLength(1));
    expect(
      xmls.where((x) => x.contains('templateLink="package:p.amproj"')),
      hasLength(2),
    );
    expect(find.text('Your templates'), findsOneWidget);
  });

  testWidgets('cancel keeps the empty state', (t) async {
    await pump(t, FakeSource(() async => null), (b) async => sample(b));
    await chooseFile(t);
    await t.pumpAndSettle();
    expect(find.text('Import'), findsOneWidget);
  });

  testWidgets('parse failure shows the reason and a retry', (t) async {
    await pump(
      t,
      FakeSource(() async => PickedProject('bad.xml', bytes)),
      (_) async => throw InspectFailure('DOCTYPE declarations are not allowed'),
    );
    await chooseFile(t);
    await t.pumpAndSettle();
    expect(
      find.textContaining('DOCTYPE declarations are not allowed'),
      findsOneWidget,
    );
    expect(find.text('Import'), findsOneWidget);
  });

  testWidgets('too large file is refused before parsing', (t) async {
    await pump(
      t,
      FakeSource(() async => throw ProjectTooLarge(maxProjectBytes + 1)),
      (_) async => fail('must not parse'),
    );
    await chooseFile(t);
    await t.pumpAndSettle();
    expect(find.textContaining('the limit is'), findsOneWidget);
  });

  testWidgets('shows a loading state while parsing', (t) async {
    await pump(
      t,
      FakeSource(() async => PickedProject('slow.xml', bytes)),
      (b) => Future.delayed(const Duration(seconds: 1), () => sample(b)),
    );
    await chooseFile(t);
    await t.pump();
    expect(find.text('Reading slow.xml…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.pumpAndSettle();
    expect(find.text('demo'), findsOneWidget);
  });

  testWidgets('the card shows the thumbnail once it is drawn', (t) async {
    final image = await t.runAsync(() async {
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(const Color(0xff00ff00), BlendMode.src);
      return r.endRecording().toImage(4, 4);
    });
    await t.pumpWidget(
      MotiveApp(
        store: Future.value(MemoryStore()),
        source: FakeSource(() async => PickedProject('a.xml', bytes)),
        inspector: (b) async => sample(b),
        thumbnailer: (_, _) async => image!.clone(),
        opener: noGpu,
      ),
    );
    await chooseFile(t);
    await t.pumpAndSettle();
    expect(find.byType(RawImage), findsOneWidget);
  });

  testWidgets(
    'editor slides in once the project is open, or shows the failure',
    (t) async {
      final opened = Completer<Viewer>();
      final store = MemoryStore();
      await store.add(PickedProject('a.xml', bytes));
      await t.pumpWidget(
        MotiveApp(
          store: Future.value(store),
          source: FakeSource(() async => null),
          inspector: (b) async => sample(b),
          opener: (_, _) => opened.future,
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('demo'));
      await t.pump(const Duration(milliseconds: 300));
      // As AM: the list stays while the project loads.
      expect(find.byType(EditorPage), findsNothing);
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('Opening demo…'), findsOneWidget);
      opened.completeError(RenderFailure('no GPU adapter'));
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(EditorPage),
          matching: find.text('demo'),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Back to projects'), findsOneWidget);
      expect(find.text('Could not open: no GPU adapter'), findsOneWidget);
      expect(find.text('Opening demo…', skipOffstage: false), findsNothing);
    },
  );

  testWidgets('New project builds AM XML and opens the editor', (t) async {
    Uint8List? inspected, opened;
    await t.pumpWidget(
      MotiveApp(
        store: Future.value(MemoryStore()),
        source: FakeSource(() async => null),
        inspector: (b) async {
          inspected = b;
          return sample();
        },
        opener: (b, _) {
          opened = b;
          return Completer<Viewer>().future;
        },
      ),
    );
    await t.tap(find.byTooltip('New project'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Clip');
    await t.tap(find.bySemanticsLabel('Aspect ratio 9:16'));
    await t.tap(find.byTooltip('Frame Rate'));
    await t.pumpAndSettle();
    await t.tap(find.text('24 fps').last);
    await t.pumpAndSettle();
    await t.tap(find.text('CREATE PROJECT'));
    // The editor's spinner never settles while the fake opener waits.
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 300));
    }
    final xml = String.fromCharCodes(inspected!);
    for (final a in [
      'title="Clip"',
      'width="1080"',
      'height="1920"',
      'fps="24"',
    ]) {
      expect(xml, contains(a));
    }
    expect(opened, same(inspected));
  });

  testWidgets('closing New project changes nothing', (t) async {
    await pump(t, FakeSource(() async => null), (b) async => sample(b));
    await t.tap(find.byTooltip('New project'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Cancel'));
    await t.pumpAndSettle();
    expect(find.text('No projects... yet!'), findsOneWidget);
  });

  testWidgets('New project opens with the last picks', (t) async {
    await pump(t, FakeSource(() async => null), (b) async => sample(b));
    await t.tap(find.byTooltip('New project'));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Aspect ratio 4:5'));
    await t.tap(find.byTooltip('Background'));
    await t.pumpAndSettle();
    await t.tap(find.text('Green').last);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Cancel'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('New project'));
    await t.pumpAndSettle();
    expect(find.text('1080 × 1350'), findsOneWidget);
    expect(find.text('Green'), findsOneWidget);
  });

  testWidgets('lists stored projects and deletes one after asking', (t) async {
    final store = MemoryStore();
    await store.add(PickedProject('a.xml', bytes));
    await pump(
      t,
      FakeSource(() async => null),
      (b) async => sample(b),
      store: store,
    );
    await t.pumpAndSettle();
    expect(find.text('demo'), findsOneWidget);

    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.text('CANCEL'));
    await t.pumpAndSettle();
    expect(store.projects, hasLength(1));

    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(find.text('Delete 1 project'), findsOneWidget);
    await t.tap(find.text('DELETE'));
    await t.pumpAndSettle();
    expect(store.projects, isEmpty);
    expect(find.text('No projects... yet!'), findsOneWidget);
  });

  testWidgets('an upload is kept in the store', (t) async {
    final store = MemoryStore();
    await pump(
      t,
      FakeSource(() async => PickedProject('a.xml', bytes)),
      (b) async => sample(b),
      store: store,
    );
    await chooseFile(t);
    await t.pumpAndSettle();
    // Only the template is kept; Continue to Timeline makes the project.
    expect(store.projects.values.map(String.fromCharCodes), [
      '<scene templateLink="xml:a.xml"/>',
    ]);
    expect(find.text('demo'), findsOneWidget);
    await t.tap(find.text('Templates'));
    await t.pumpAndSettle();
    expect(find.text('Your templates'), findsOneWidget);
    expect(find.text('XML'), findsOneWidget);
  });

  testWidgets('selects by long press, duplicates as AM names copies', (
    t,
  ) async {
    final store = MemoryStore();
    await store.add(
      PickedProject(
        'a.xml',
        Uint8List.fromList('<scene title="demo"/>'.codeUnits),
      ),
    );
    await pump(
      t,
      FakeSource(() async => null),
      (b) async => sample(b),
      store: store,
    );
    await t.pumpAndSettle();
    await t.longPress(find.text('demo'));
    await t.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await t.tap(find.text('Duplicate'));
    await t.pumpAndSettle();
    expect(find.text('Duplicate 1 project'), findsOneWidget);
    await t.tap(find.text('DUPLICATE'));
    await t.pumpAndSettle();
    expect(store.projects, hasLength(2));
    expect(
      String.fromCharCodes(store.projects.values.last),
      '<scene title="demo Copy"/>',
    );
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
  });

  testWidgets('sorts by name without date headers', (t) async {
    final store = MemoryStore();
    await store.add(PickedProject('a.xml', bytes));
    await pump(
      t,
      FakeSource(() async => null),
      (b) async => sample(b),
      store: store,
    );
    await t.pumpAndSettle();
    expect(find.text(longDate(DateTime.now())), findsOneWidget);
    await t.tap(find.text('Sort by Date'));
    await t.pumpAndSettle();
    await t.tap(find.text('Name'));
    await t.pumpAndSettle();
    expect(find.text('Sort by Name'), findsOneWidget);
    expect(find.text(longDate(DateTime.now())), findsNothing);
    // Back to AM's default, so the saved choice does not leak into other tests.
    await t.tap(find.text('Sort by Name'));
    await t.pumpAndSettle();
    await t.tap(find.text('Date'));
    await t.pumpAndSettle();
  });

  test('AM names, sizes and titles', () {
    expect(duplicateTitle('a', {}), 'a Copy');
    expect(duplicateTitle('a', {'a Copy', 'a Copy 2'}), 'a Copy 3');
    expect(newTitle('New Project', {}), 'New Project');
    expect(
      newTitle('New Project', {'New Project', 'New Project 1'}),
      'New Project 2',
    );
    expect(
      [876, 1331, 12288, 1024 * 1024 * 3 / 2].map((b) => sizeLabel(b.toInt())),
      ['876b', '1.2KB', '12KB', '1.5MB'],
    );
    expect(
      String.fromCharCodes(
        retitle(
          Uint8List.fromList('<?xml?><scene a="1" title="x">'.codeUnits),
          'a&"b',
        ),
      ),
      '<?xml?><scene a="1" title="a&amp;&quot;b">',
    );
    expect(
      String.fromCharCodes(
        retitle(Uint8List.fromList('<scene w="1"/>'.codeUnits), 'n'),
      ),
      '<scene title="n" w="1"/>',
    );
    expect(longDate(DateTime(2026, 12, 11)), 'December 11, 2026');
  });

  testWidgets('imports a project from a pasted link', (t) async {
    final store = MemoryStore();
    await pump(
      t,
      FakeSource(() async => null),
      (b) async => sample(b),
      store: store,
    );
    await t.tap(find.text('Import'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.enterText(find.byType(TextField), 'https://example.com/a.xml');
    await t.pump();
    await t.tap(find.widgetWithText(FilledButton, 'Import'));
    await t.pumpAndSettle();
    expect(store.projects, hasLength(1), reason: 'the template only');
  });

  testWidgets('offers a newer release at launch, and Later closes it', (
    t,
  ) async {
    MotiveApp app(Release? r) => MotiveApp(
      key: UniqueKey(),
      source: FakeSource(() async => null),
      inspector: (b) async => sample(b),
      store: Future.value(MemoryStore()),
      opener: noGpu,
      updates: () async => r,
    );
    await t.pumpWidget(app(null));
    await t.pumpAndSettle();
    expect(find.text('Update available'), findsNothing);

    await t.pumpWidget(app((tag: 'v9.0.0', url: 'https://example.com')));
    await t.pumpAndSettle();
    expect(find.textContaining('v9.0.0'), findsOneWidget);
    expect(find.text('OPEN GITHUB'), findsOneWidget);
    await t.tap(find.text('LATER'));
    await t.pumpAndSettle();
    expect(find.text('Update available'), findsNothing);
  });

  test('turns share pages into download links and refuses AM share links', () {
    expect(
      directLink(
        'https://drive.google.com/file/d/ABC/view?usp=sharing',
      ).toString(),
      'https://drive.google.com/uc?export=download&id=ABC',
    );
    expect(
      directLink(
        'https://www.dropbox.com/s/x/a.amproj?dl=0',
      ).queryParameters['dl'],
      '1',
    );
    expect(
      directLink('https://alightcreative.com/am/share/u/U1/p/P-2').toString(),
      'https://firebasestorage.googleapis.com/v0/b/alight-creative.appspot.com/o/'
      'share%2Fu%2FU1%2Fp%2FP-2%2Fprojectfiles.zip?alt=media',
    );
    expect(directLink('http://alight.link/abc').scheme, 'https');
    expect(
      () => directLink('https://alightcreative.com/am/share/x'),
      throwsA(isA<LinkFailure>()),
    );
    expect(() => directLink('not a link'), throwsA(isA<LinkFailure>()));
  });
}
