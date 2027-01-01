import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/ai_floating.dart';

void main() {
  testWidgets('floating AI starts as a bubble, opens on tap, stops via Stop', (
    t,
  ) async {
    var stopped = 0;
    String? applied;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              AiFloatingPanel(
                onStop: () => stopped++,
                onApply: (prompt, onStatus) async {
                  applied = prompt;
                  return 'ok:$prompt';
                },
              ),
            ],
          ),
        ),
      ),
    );
    await t.pump();

    // Default state: only the minimized CatsLoveCut bubble, no chat panel.
    expect(find.byKey(const ValueKey('ai-floating-bubble')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-floating-panel')), findsNothing);
    expect(find.byKey(const ValueKey('ai-stop')), findsNothing);

    // Tapping the bubble expands the draggable chat panel with Stop and input.
    await t.tap(find.byKey(const ValueKey('ai-floating-bubble')));
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('ai-floating-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-stop')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-floating-input')), findsOneWidget);

    // Sending a quick chip calls onApply and renders the answer.
    await t.tap(find.text('Transisi'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(applied, 'buatkan transisi dari 2 foto');
    expect(find.text('ok:buatkan transisi dari 2 foto'), findsOneWidget);

    // Stop asks the editor to remove the floating window/icon.
    await t.tap(find.byKey(const ValueKey('ai-stop')));
    await t.pump();
    expect(stopped, 1);
  });

  testWidgets('AI start sheet shows API-key setup and Mulai button', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: const ValueKey('open-sheet'),
                onPressed: () => showAiStartSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.byKey(const ValueKey('open-sheet')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    await t.pump(const Duration(milliseconds: 2200));
    expect(find.byKey(const ValueKey('ai-start-sheet')), findsOneWidget);
    // Without a saved key the setup is shown with the key field.
    expect(find.byKey(const ValueKey('ai-start-key')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-start-go')), findsOneWidget);
    expect(find.text('Mulai'), findsOneWidget);
  });
  testWidgets('Enter sends the chat prompt', (t) async {
    String? applied;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              AiFloatingPanel(
                onStop: () {},
                onApply: (prompt, onStatus) async {
                  applied = prompt;
                  return 'ok:$prompt';
                },
              ),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    await t.tap(find.byKey(const ValueKey('ai-floating-bubble')));
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('ai-floating-input')), findsOneWidget);

    final input = find.byKey(const ValueKey('ai-floating-input'));
    await t.enterText(input, 'buatkan transisi dari 2 foto');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(applied, 'buatkan transisi dari 2 foto');
    final tf = t.widget<TextField>(find.byType(TextField));
    expect(tf.controller!.text, '');
  });

}