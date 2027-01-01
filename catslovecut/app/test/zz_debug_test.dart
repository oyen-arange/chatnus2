import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/ai_studio_page.dart';
import 'package:catslovecut/clc_ai.dart';
import 'package:catslovecut/clc_theme.dart';
import 'package:catslovecut/core/am_core.dart';
import 'package:catslovecut/core/project_source.dart';
import 'package:catslovecut/core/project_store.dart';
import 'package:catslovecut/main.dart';
import 'package:catslovecut/video_tool_page.dart';

class _EmptySource implements ProjectSource {
  @override
  Future<PickedProject?> pick() async => null;

  @override
  Future<PickedProject> link(
    String url, {
    void Function(int received, int? total)? onProgress,
  }) async => throw UnimplementedError();
}

class _EmptyStore implements ProjectStore {
  @override
  Future<List<StoredProject>> list() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _FakeAiService extends AiService {
  const _FakeAiService();

  @override
  Future<List<String>> fetchModels({
    required AiProviderInfo provider,
    required String baseUrl,
    required String apiKey,
    AiAttachment? probe,
  }) async {
    if (apiKey != 'sk-test') throw const AiApiException('Akses ditolak (401)');
    return ['gpt-4o-mini', 'gpt-4.1'];
  }
}

Inspection _inspectEmpty(Uint8List bytes) => Inspection({
  'scene': {'title': '', 'width': '1080', 'height': '1920', 'fps': '60', 'total_time': '0'},
  'layers': <Object?>[],
});

Widget _app() => MotiveApp(
  source: _EmptySource(),
  inspector: (b) async => _inspectEmpty(b),
  store: Future.value(_EmptyStore()),
);

void main() {
  setUp(() {
    clcThemeMode.value = ThemeMode.dark;
    aiConfigNotifier.value = null;
  });

  test('dark and light are separate neon palettes with one design system', () {
    expect(ClcColors.dark.isDark, isTrue);
    expect(ClcColors.light.isDark, isFalse);
    expect(ClcColors.dark.bg, isNot(ClcColors.light.bg));
    expect(ClcColors.dark.ink, isNot(ClcColors.light.ink));
    expect(ClcColors.dark.acid.g, greaterThan(0.9));
    expect(ClcColors.light.acid.g, greaterThan(0.9));

    final dark = clcDarkTheme();
    final light = clcLightTheme();
    expect(dark.brightness, Brightness.dark);
    expect(light.brightness, Brightness.light);
    expect(dark.extension<ClcColors>(), same(ClcColors.dark));
    expect(light.extension<ClcColors>(), same(ClcColors.light));
    expect(dark.scaffoldBackgroundColor, ClcColors.dark.bg);
    expect(light.scaffoldBackgroundColor, ClcColors.light.bg);
  });

  testWidgets('top bar: AI sits just left of the settings gear; drawer toggles themes and hides removed rows', (
    t,
  ) async {
    await t.pumpWidget(_app());
    await t.pumpAndSettle();

    final aiKey = find.byKey(const ValueKey('top-ai'));
    final gearKey = find.byKey(const ValueKey('top-settings'));
    expect(aiKey, findsOneWidget);
    expect(gearKey, findsOneWidget);
    final ai = t.getRect(aiKey);
    final gear = t.getRect(gearKey);
    expect(ai.right, lessThanOrEqualTo(gear.left));
    expect(gear.left - ai.right, lessThanOrEqualTo(12), reason: 'AI is immediately left of the gear');
    expect(t.getCenter(aiKey).dy, closeTo(t.getCenter(gearKey).dy, 0.5));

    await t.tap(gearKey);
    await t.pumpAndSettle();
    expect(find.text('Theme'), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-dark')), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-light')), findsOneWidget);
    for (final removed in ['Developer', 'Open Source Libraries']) {
      expect(find.text(removed), findsNothing, reason: removed);
    }
    expect(find.text('Language'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('theme-light')));
    await t.pumpAndSettle();
    expect(clcThemeMode.value, ThemeMode.light);
    final lightCtx = t.element(find.text('Theme'));
    expect(Theme.of(lightCtx).brightness, Brightness.light);
    expect(Theme.of(lightCtx).extension<ClcColors>()!.isDark, isFalse);
    expect(find.text('No projects... yet!'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('theme-dark')));
    await t.pumpAndSettle();
    expect(clcThemeMode.value, ThemeMode.dark);
    final darkCtx = t.element(find.text('Theme'));
    expect(Theme.of(darkCtx).brightness, Brightness.dark);
  });

  testWidgets('bottom bar has Home, a raised central plus and Tools', (t) async {
    await t.pumpWidget(_app());
    await t.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Tools'), findsOneWidget);
    expect(find.byTooltip('New project'), findsOneWidget);
    final home = t.getCenter(find.text('Home'));
    final tools = t.getCenter(find.text('Tools'));
    final plus = t.getCenter(find.byTooltip('New project'));
    expect(plus.dx, greaterThan(home.dx));
    expect(plus.dx, lessThan(tools.dx));
    expect(plus.dy, lessThan(home.dy), reason: 'the plus button sits raised above the bar');

    await t.tap(find.text('Tools'));
    await t.pumpAndSettle();
    for (final tool in VideoTool.values) {
      expect(find.text(tool.title), findsOneWidget);
    }
    expect(find.text('Import project'), findsNothing);
    await t.tap(find.text('Home'));
    await t.pumpAndSettle();
    expect(find.text('Import project'), findsOneWidget);
    expect(find.byKey(const ValueKey('top-ai')), findsOneWidget);
  });

  testWidgets('AI icon opens AI Studio setup when nothing is configured', (t) async {
    await t.pumpWidget(_app());
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('top-ai')));
    await t.pumpAndSettle();
    expect(find.byType(AiStudioPage), findsOneWidget);
    expect(find.text('AI STUDIO'), findsOneWidget);
  });

  testWidgets('saved AI config shows commands and local commands launch the video tools', (
    t,
  ) async {
    final dir = Directory.systemTemp.createTempSync('clc-ai-ui-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final opened = <VideoTool>[];
    final store = AiConfigStore(directory: () async => dir);
    const cfg = AiConfig(
      providerId: 'openai',
      model: 'gpt-4o-mini',
      apiKey: 'sk-test',
    );
    await t.pumpWidget(
      MaterialApp(
        theme: clcDarkTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AiStudioPage(
                      initialConfig: cfg,
                      store: store,
                      onOpenTool: opened.add,
                    ),
                  ),
                ),
                child: const Text('open-ai'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open-ai'));
    await t.pumpAndSettle();

    expect(find.text('What are we making?'), findsOneWidget);
    expect(find.text('gpt-4o-mini'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-cmd-edit_photo')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-cmd-clip_video')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-cmd-join_video')), findsOneWidget);

    // An AI command opens the composer with its attachment and prompt controls.
    await t.tap(find.byKey(const ValueKey('ai-cmd-edit_photo')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-prompt')), findsOneWidget);
    expect(find.text('Lampirkan foto'), findsOneWidget);
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    // Clip is a local command: AI Studio closes and hands the tool to Home.
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('ai-cmd-clip_video')),
      120,
    );
    await t.tap(find.byKey(const ValueKey('ai-cmd-clip_video')));
    await t.pumpAndSettle();
    expect(opened, [VideoTool.trim]);
    expect(find.text('open-ai'), findsOneWidget, reason: 'AI Studio popped back to Home');
  });

  testWidgets('setup fetches models automatically and picks one only from the picker', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(480, 1100));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final dir = Directory.systemTemp.createTempSync('clc-ai-setup-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = AiConfigStore(directory: () async => dir);
    await t.pumpWidget(
      MaterialApp(
        theme: clcDarkTheme(),
        home: AiStudioPage(store: store, service: const _FakeAiService()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Connect provider'), findsOneWidget);
    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('Anthropic'), findsOneWidget);
    expect(find.text('Other / Custom'), findsOneWidget);
    expect(find.text('Models appear here automatically'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-save')), findsOneWidget);
    // No API key: saving is disabled and no manual model field exists.
    expect(find.byType(TextField), findsOneWidget, reason: 'only the API key field');
    final save = t.widget<FilledButton>(find.byKey(const ValueKey('ai-save')));
    expect(save.onPressed, isNull);

    await t.enterText(find.byKey(const ValueKey('ai-api-key')), 'sk-test');
    await t.pump(const Duration(milliseconds: 700));
    await t.pumpAndSettle();
    expect(find.text('2 ready'), findsOneWidget);
    expect(find.text('Choose a model'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('ai-model-picker')));
    await t.pumpAndSettle();
    expect(find.text('AVAILABLE MODELS'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'Search models...'), '4.1');
    await t.pumpAndSettle();
    expect(find.text('gpt-4o-mini'), findsNothing);
    expect(find.text('gpt-4.1'), findsOneWidget);
    await t.tap(find.text('gpt-4.1'));
    await t.pumpAndSettle();
    expect(find.text('gpt-4.1'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('ai-save')));
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(aiConfigNotifier.value?.providerId, 'openai');
    expect(aiConfigNotifier.value?.model, 'gpt-4.1');
    expect(find.text('What are we making?'), findsOneWidget);
    expect(find.text('gpt-4.1'), findsOneWidget);
    final saved = await t.runAsync(() => store.load());
    expect(saved?.model, 'gpt-4.1');
    aiConfigNotifier.value = null;
  });
}
