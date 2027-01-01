// Drives the editor against the real renderer through FFI. Needs `cargo build --release` in
// render/, AM's extracted assets in re/ and the converted icons in assets/am/icons (all
// git-ignored); skipped without them.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_effects.dart';
import 'package:catslovecut/am_panels.dart';
import 'package:catslovecut/am_settings.dart';
import 'package:catslovecut/am_timeline.dart';
import 'package:catslovecut/am_transform.dart';
import 'package:catslovecut/am_ui.dart';
import 'package:catslovecut/core/am_render.dart';
import 'package:catslovecut/editor_page.dart';
import 'package:catslovecut/media_import.dart';

void main() {
  const assets = '../re/extracted/assets';
  final skip =
      Directory(assets).existsSync() &&
          File('assets/am/icons/ac_ic_play.svg').existsSync()
      ? false
      : 'no $assets or converted icons';

  Uint8List scene(String body) => Uint8List.fromList(
    utf8.encode(
      '<scene title="t" width="40" height="20" fps="10">$body</scene>',
    ),
  );

  Future<void> open(
    WidgetTester t,
    Uint8List xml, {
    ProjectSaver? saver,
    Future<void> Function(Uint8List)? onChanged,
    String? mediaDir,
    MediaPicker? mediaPicker,
    Size size = const Size(400, 860),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: EditorPage(
          name: 't.xml',
          bytes: xml,
          opener: (b, _) => Viewer.open(b, assets),
          saver: saver ?? (_, _) async => true,
          onChanged: onChanged ?? (_) async {},
          mediaDir: mediaDir,
          mediaPicker: mediaPicker ?? (_) async => null,
        ),
      ),
    );
  }

  // Lets FFI calls on background isolates finish, then rebuilds, until `done` holds. Up to
  // 5 s: a first render compiles shaders, which on a busy machine took over 2 s.
  Future<void> settle(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 250 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
    }
    expect(done(), isTrue);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump();
  }

  bool shows(String text) => find.text(text).evaluate().isNotEmpty;
  bool tip(String text) => find.byTooltip(text).evaluate().isNotEmpty;

  // The first row's bar, just right of the playhead at time 0.
  Future<void> tapFirstBar(WidgetTester t) async {
    final page = t.getRect(find.byType(EditorPage));
    await t.tapAt(Offset(page.center.dx + 5, page.bottom - 280 + 42 + 14));
    await t.pump();
  }

  /// Types [text] on AM's keypad and presses Done.
  Future<void> answer(WidgetTester t, String text) async {
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 400));
    final pad = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_Keypad',
    );
    for (final c in text.split('')) {
      await t.tap(
        c == '-'
            ? find.descendant(
                of: pad,
                matching: find.byWidgetPredicate(
                  (w) => w is AmIcon && w.name == 'ic_plus_minus',
                ),
              )
            : find.descendant(of: pad, matching: find.text(c)).last,
      );
      await t.pump();
    }
    await t.tap(
      find.byWidgetPredicate((w) => w is AmIcon && w.name == 'ic_done2'),
    );
    await t.pumpAndSettle();
  }

  testWidgets('a layer scaled down to nothing can be made larger again', (
    t,
  ) async {
    final kept = <String>[];
    await open(
      t,
      // The rect is 20 x 20 at scale 1.
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect">'
        '<transform><location value="20.0,10.0,0.0" />'
        '<scale value="0.000000,0.000000" /></transform>'
        '<property name="size" type="vec2" value="10.0,10.0" /></shape>',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await t.tap(find.byTooltip('Move & Transform'));
    await t.pump();
    await t.tap(find.byTooltip('Scale'));
    await settle(t, () => shows('0.0'));
    await t.tap(find.text('0.0').first);
    await answer(t, '30');
    bool has(String scale) =>
        kept.isNotEmpty && kept.last.contains('<scale value="$scale" />');
    await settle(t, () => has('1.500000,1.500000'));

    // The spinner, too, by whole pixels.
    await settle(t, () => shows('30.0'));
    await t.tap(find.text('30.0').first);
    await answer(t, '0');
    await settle(t, () => has('0.000000,0.000000') && shows('0.0'));
    await t.drag(find.byType(AmValueSpinner), const Offset(-60, 0));
    await settle(t, () => !has('0.000000,0.000000'));
    await t.pump(const Duration(milliseconds: 400));
    final scale = RegExp(r'<scale value="([\d.]+),\1" />');
    final grown = double.parse(scale.firstMatch(kept.last)!.group(1)!);
    expect(grown, greaterThan(0));
    expect(grown * 20, closeTo((grown * 20).round(), 1e-3));
  });

  testWidgets('adds, edits, keyframes, undoes and saves a layer', (t) async {
    String? saved;
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect">'
        '<transform><location value="20.0,10.0,0.0" /></transform></shape>',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
      saver: (name, bytes) async {
        saved = utf8.decode(bytes);
        return true;
      },
    );
    await settle(t, () => tip('Add layer'));

    await t.tap(find.byTooltip('Add layer'));
    await settle(t, () => tip('Add circle'));
    await t.tap(find.byTooltip('Add circle'));
    await settle(t, () => find.byTooltip('Hide').evaluate().length == 2);

    // The new circle is the top row; select it and drop it again.
    await tapFirstBar(t);
    expect(find.text('(Unnamed Layer)'), findsOneWidget);
    await t.tap(find.byTooltip('Delete'));
    // 'Add layer' shows once nothing is selected; a selected layer shows only its own row.
    await settle(
      t,
      () => tip('Add layer') && find.byTooltip('Hide').evaluate().length == 1,
    );

    await tapFirstBar(t);
    expect(find.text('box'), findsOneWidget);
    await t.tap(find.byTooltip('Blending & Opacity'));
    await t.pump();
    // The value box opens the keypad; the text is padded with figure spaces as in AM.
    await t.tap(find.text('100%'));
    await answer(t, '25');
    await settle(t, () => shows('\u200725%'));
    // Opening Darken shows its thumbnails; a pick writes the mode and labels the card.
    await t.tap(find.text('Darken'));
    await t.pumpAndSettle();
    await t.tap(find.text('Multiply'));
    await settle(t, () => find.text('Multiply').evaluate().length == 2);

    // Animate rotation: a keyframe at 0, then 90° one frame later with an easing.
    await t.tap(find.byTooltip('Back').first);
    await t.pump();
    await t.tap(find.byTooltip('Move & Transform'));
    await t.pump();
    await t.tap(find.byTooltip('Rotate'));
    await t.pump();
    await t.tap(find.byTooltip('Add keyframe'));
    await settle(t, () => tip('Remove keyframe'));
    await t.tap(find.byTooltip('Next frame'));
    await settle(t, () => tip('Add keyframe'));
    // A tap on the dial opens the keypad, which counts counter-clockwise as the dial does.
    await t.tap(find.byType(AmRotateView));
    await answer(t, '90');
    await settle(t, () => tip('Remove keyframe'));
    await t.tap(find.byTooltip('Easing'));
    await t.pumpAndSettle();
    await t.tap(find.text('Ease out').last);
    // Each step waits for its edit to be kept: an Undo before the easing lands would undo the
    // keyframe instead.
    bool eased() => kept.isNotEmpty && kept.last.contains('cubicBezier');
    await settle(t, eased);
    await t.tap(find.byTooltip('Undo'));
    await settle(t, () => !eased());
    await t.tap(find.byTooltip('Redo'));
    await settle(t, eased);

    await t.tap(find.byTooltip('Back').first);
    await t.pump();
    await t.tap(find.byTooltip('Back to layers'));
    await t.pump();
    await t.tap(find.byTooltip('Export & Share'));
    // The page opens once the project's XML size is known.
    await settle(t, () => find.text('XML').evaluate().isNotEmpty);
    await t.pumpAndSettle();
    await t.tap(find.text('XML'));
    await t.pump();
    await t.tap(find.text('Export'));
    await settle(t, () => saved != null);
    expect(saved, contains('<opacity value="0.250000" />'));
    expect(saved, contains('blending="multiply"'));
    expect(saved, contains('e="cubicBezier 0.0 0.0 0.58 1.0"'));
    expect(saved, contains('-90'));
    expect(saved, isNot(contains('.circle')));
    expect(find.text('Saved t.xml'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('plays from the playhead, pauses, and stops at the end', (
    t,
  ) async {
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
    );
    await settle(t, () => tip('Play (Space)'));

    await t.tap(find.byTooltip('Play (Space)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('00:00:04'), findsOneWidget);
    await t.tap(find.byTooltip('Pause (Space)'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('00:00:04'), findsOneWidget);

    // Space plays on from there, and playback stops on the last millisecond.
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pump();
    await t.pump(const Duration(milliseconds: 900));
    expect(find.text('00:00:09'), findsOneWidget);
    expect(find.byTooltip('Play (Space)'), findsOneWidget);

    await settle(t, () => true);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('back closes the tool, then the layer; every edit is kept', (
    t,
  ) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect">'
        '<transform><location value="20.0,10.0,0.0" /></transform></shape>',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => tip('Move & Transform'));
    await t.tap(find.byTooltip('Move & Transform'));
    await t.pump();
    expect(tip('Add keyframe'), isTrue);

    await t.binding.handlePopRoute();
    await t.pump();
    expect(tip('Add keyframe'), isFalse);
    expect(tip('Back to layers'), isTrue);

    await t.tap(find.byTooltip('Delete'));
    await settle(t, () => !tip('Back to layers'));

    // Each change is kept at once, as AM saves after every edit.
    await settle(t, () => kept.isNotEmpty);
    expect(kept.last, isNot(contains('label="box"')));
    await t.tap(find.byTooltip('Undo'));
    await settle(t, () => kept.length == 2);
    expect(kept.last, contains('label="box"'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('splits the selected layer at the playhead', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />'
        '<bookmark t="100" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Next frame'));
    // Trimming and splitting need the playhead inside the layer, not on its start; the skip
    // button goes to the next bookmark, as AM's does.
    await t.tap(find.byTooltip('Next frame'));
    await settle(t, () => shows('00:00:01'));
    await tapFirstBar(t);
    await settle(t, () => tip('Split'));
    await t.tap(find.byTooltip('Split'));
    await settle(t, () => kept.isNotEmpty);
    expect(
      kept.last,
      contains('id="1" label="box" startTime="0" endTime="100"'),
    );
    expect(
      kept.last,
      contains('id="2" label="box" startTime="100" endTime="1000"'),
    );

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets(
    'switches on a shadow and adds, edits and deletes a border',
    (t) async {
      final kept = <String>[];
      await open(
        t,
        scene(
          '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
        ),
        onChanged: (xml) async => kept.add(utf8.decode(xml)),
      );
      await settle(t, () => tip('Hide'));
      await tapFirstBar(t);
      await settle(t, () => tip('Border & Shadow'));
      await t.tap(find.byTooltip('Border & Shadow'));
      await t.pump();
      final semantics = t.ensureSemantics();
      // A shape gets AM's three tabs, the stroke first.
      expect(find.text('Stroke'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Cap square'));
      await settle(t, () => kept.isNotEmpty);
      expect(kept.last, contains('cap="square"'));

      await t.tap(find.byTooltip('Shadow'));
      await t.pump();
      await t.tap(find.byType(AmSwitch));
      await settle(t, () => kept.length == 2);
      expect(kept.last, contains('<shadow direction="outside" />'));

      await t.tap(find.byTooltip('Borders'));
      await t.pump();
      await t.tap(find.text('Add Border'));
      await settle(t, () => kept.length == 3 && tip('Delete border'));
      expect(kept.last, contains('<border direction="inside" id="1" />'));
      await t.tap(find.text('OUTSIDE'));
      await settle(t, () => kept.length == 4);
      // A new border is 6 px; its value box asks for another.
      await t.tap(find.text('6'));
      await answer(t, '9');
      await settle(t, () => kept.length == 5);
      expect(kept.last, contains('<border direction="outside" id="1">'));
      expect(kept.last, contains('<size value="9.000000" />'));
      await t.tap(find.byTooltip('Delete border'));
      await settle(t, () => kept.length == 6 && shows('Add Border'));
      expect(kept.last, isNot(contains('<border')));
      semantics.dispose();

      await t.pumpWidget(const SizedBox());
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
    skip: skip != false,
  );

  testWidgets('copies, pastes, links, speeds up and changes the project', (
    t,
  ) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    Future<void> menu(String tooltip, String item) async {
      await t.tap(find.byTooltip(tooltip));
      await t.pumpAndSettle();
      await t.tap(find.text(item).last);
      await t.pump();
    }

    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => tip('Speed'));
    await menu('Copy and paste', 'Copy Layer');
    await settle(t, () => shows('Layer copied'));
    await menu('Copy and paste', 'Paste Layer');
    await settle(t, () => kept.isNotEmpty);
    expect(kept.last, contains('id="2" label="box"'));

    // The selected layer (1) links to the pasted one (2), once the layers are read again.
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await t.pump();
    await menu('Parent', 'box');
    await settle(t, () => kept.length == 2);
    expect(kept.last, contains('parent="2"'));

    await t.tap(find.byTooltip('Speed'));
    await t.pump();
    // Time Remapping has no keypad: the slider sets the speed, and the length follows.
    await t.drag(find.byType(AmSlider), const Offset(120, 0));
    await settle(t, () => kept.length == 3);
    expect(kept.last, contains('speed'));
    // AM's Speed panel has no More menu (only Move & Transform and Effects do).
    expect(find.byTooltip('More'), findsNothing);

    await t.tap(find.byTooltip('Back').first);
    await t.pump();
    await t.tap(find.byTooltip('Back to layers'));
    await t.pump();
    await t.tap(find.byTooltip('Project settings'));
    await settle(t, () => shows('Frame Rate'));
    await t.pumpAndSettle();
    // Edits started the clock; AM drops the hours under one.
    expect(
      find.textContaining(RegExp(r'^Total Edit Time: \d\d:\d\d$')),
      findsOneWidget,
    );
    // The 40 × 20 scene matches no preset: AM's custom size, and a ratio puts 20p (unlisted)
    // back at 1080.
    expect(find.text('40'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Aspect ratio 16:9'));
    await settle(t, () => kept.length == 4);
    expect(kept.last, contains('width="1920" height="1080"'));
    await t.tap(find.byTooltip('Close'));
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('Preview modes'));
    await t.pump();
    await t.tap(find.byTooltip('Zoom in'));
    await t.pump();
    // AM's zoom steps: 100% -> 150%.
    expect(find.text('150%'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('adds, sets, hides and deletes an effect', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => shows('Effects'));
    await t.tap(find.text('Effects'));
    await settle(t, () => shows('Add Effect'));
    await t.tap(find.text('Add Effect'));
    await t.pumpAndSettle();
    expect(find.text('Distortion/Warp'), findsOneWidget);
    await t.tap(find.byTooltip('Search'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'bend name');
    await t.pumpAndSettle();
    // AM's names come from strings.json, which only the app's assets hold. A result opens
    // the effect's card; Standard Settings adds it.
    await t.tap(find.text('effect bend name', findRichText: true));
    await t.pumpAndSettle();
    await t.tap(find.text('Standard Settings'));
    await settle(t, () => kept.isNotEmpty);
    expect(
      kept.last,
      contains('<effect id="com.alightcreative.effects.bendwarp"'),
    );
    expect(kept.last, contains('name="originType" type="int" value="3"'));
    // A layer's first effect opens by itself, growing out of its row.
    // AM's radio buttons are textAllCaps.
    await settle(t, () => shows('EFFECT PARAM RIGHT'));
    await t.pumpAndSettle();
    await t.tap(find.text('EFFECT PARAM RIGHT'));
    await settle(t, () => kept.length == 2);
    expect(kept.last, contains('name="originType" type="int" value="1"'));

    // One drag of a spinner is one edit.
    await t.drag(find.byType(AmValueSpinner).first, const Offset(-40, 0));
    await settle(t, () => kept.length >= 3);
    // Lets the dragged value's 300 ms hold run out.
    await t.pump(const Duration(milliseconds: 400));
    expect(kept.length, 3);
    kept.removeLast();

    // A tap on the header closes it; the row's eye hides it.
    final name = find.text('effect bend name').hitTestable();
    await t.tap(name);
    await t.pumpAndSettle();
    await t.tap(
      find.descendant(
        of: find.byType(AmEffectsPanel),
        matching: find.byWidgetPredicate(
          (w) => w is AmIcon && w.name == 'ic_visibility',
        ),
      ),
    );
    await settle(t, () => kept.length == 3);
    expect(kept.last, contains('hidden="true"'));

    await t.tap(name);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Delete effect'));
    await settle(t, () => kept.length == 4);
    expect(kept.last, isNot(contains('<effect')));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('edits a live shape', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => shows('Edit Shape'));
    await t.tap(find.text('Edit Shape'));
    // Opening edits nothing: the shape got AM's default size when it was read.
    await settle(t, () => find.text('100').evaluate().length == 2);
    expect(kept, isEmpty);
    // The X box comes first and is lit, so one tap asks for its number.
    await t.tap(find.text('100').first);
    await answer(t, '150');
    // Each key edits, so "15" may be kept first; the save after it holds 150.
    await settle(
      t,
      () => kept.any((x) => x.contains('value="150.000000,100.000000"')),
    );
    expect(kept.last, contains('value="150.000000,100.000000"'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('draws a vector path with Edit Points', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Add layer'));
    await t.tap(find.byTooltip('Add layer'));
    await settle(t, () => shows('Vector Drawing'));
    await t.tap(find.text('Vector Drawing'));
    const guide =
        'Swipe here to position next point, then tap here to place it';
    await settle(t, () => shows(guide) && kept.isNotEmpty);
    expect(kept.last, contains('label="Shape 1"'));
    final pad = t.getCenter(find.text(guide));
    // Tap places a knot at the crosshair; a swipe moves the crosshair first.
    for (final move in const [Offset.zero, Offset(30, 0), Offset(0, 30)]) {
      if (move != Offset.zero) {
        final g = await t.startGesture(pad);
        await g.moveBy(move);
        await t.pump();
        await g.up();
        await t.pump();
      }
      final n = kept.length;
      await t.tapAt(pad);
      await settle(t, () => kept.length > n);
    }
    expect(kept.last, contains('<path d="M '));
    expect(RegExp(r'<path d="[^"]*"').firstMatch(kept.last)![0], contains('L'));

    // The first knot, then the curve button makes it smooth.
    final view = t.getRect(find.byType(AspectRatio).first);
    await t.tapAt(view.center);
    await settle(t, () => tip('Make smooth'));
    final n = kept.length;
    await t.tap(find.byTooltip('Make smooth'));
    await settle(t, () => kept.length > n);
    expect(RegExp(r'<path d="[^"]*"').firstMatch(kept.last)![0], contains('C'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('draws a freehand stroke with Edit Drawing', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Add layer'));
    await t.tap(find.byTooltip('Add layer'));
    await settle(t, () => shows('Freehand Drawing'));
    await t.tap(find.text('Freehand Drawing'));
    await settle(t, () => tip('Brush') && kept.isNotEmpty);
    expect(kept.last, contains('label="Drawing 1"'));
    await t.tap(find.byTooltip('Brush'));
    await t.pump();
    // One drag on the preview is one stroke with every sample.
    final view = t.getRect(find.byType(AspectRatio).first);
    final n = kept.length;
    final g = await t.startGesture(view.center);
    for (var i = 0; i < 3; i++) {
      await g.moveBy(const Offset(10, 5));
      await t.pump();
    }
    await g.up();
    await settle(t, () => kept.length > n);
    final stroke = RegExp(r'<stroke [^>]*>').firstMatch(kept.last)![0]!;
    expect(stroke, contains('type="brush"'));
    expect(';'.allMatches(stroke).length, 3);

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('selects, moves and opens a layer from the preview', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect">'
        '<transform><location value="20.0,10.0,0.0" /></transform>'
        '<property name="size" type="vec2" value="5.0,5.0" /></shape>',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    final view = t.getRect(find.byType(AspectRatio).first);
    // The 40 x 20 scene fills the preview's width; the box covers its middle quarter.
    final corner = view.topLeft + Offset(view.width / 20, view.height / 10);
    await t.tapAt(corner);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await t.pump();
    expect(shows('Edit Shape'), isFalse, reason: 'nothing under the tap');
    await t.tapAt(view.center);
    await settle(t, () => shows('Edit Shape'));

    // A drag past the touch slop moves it, as one kept edit.
    final g = await t.startGesture(view.center);
    await g.moveBy(Offset(view.width / 4, 0));
    await t.pump();
    await g.moveBy(Offset(view.width / 4, 0));
    await g.up();
    await settle(t, () => kept.isNotEmpty);
    expect(
      kept.last,
      contains('<location value="40.000000,10.000000,0.000000"'),
    );

    // A tap off the layer clears the selection.
    await t.tapAt(corner);
    await settle(t, () => !shows('Edit Shape'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets(
    'puts the layer panel in a desk inspector beside the preview',
    (t) async {
      await open(
        t,
        scene(
          '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect">'
          '<transform><location value="20.0,10.0,0.0" /></transform>'
          '<property name="size" type="vec2" value="5.0,5.0" /></shape>',
        ),
        size: const Size(1400, 900),
      );
      await settle(t, () => tip('Hide'));
      // Nothing selected: no inspector, only the timeline's splitter.
      expect(find.byType(AmSplitter), findsOneWidget);
      await t.tapAt(t.getRect(find.byType(AspectRatio).first).center);
      await settle(t, () => shows('Edit Shape'));
      await t.pump(
        const Duration(milliseconds: 300),
      ); // the inspector slides in
      // The panel sits right of the preview, over the timeline's top, which stays visible.
      final view = t.getRect(find.byType(AspectRatio).first);
      final panel = t.getRect(find.byType(AmElementPanel));
      final timeline = t.getRect(find.byType(AmTimeline));
      expect(panel.left, greaterThan(view.right));
      expect(panel.bottom, lessThanOrEqualTo(timeline.top));
      expect(panel.width, 400);

      // Dragging the splitter left widens the inspector, up to 560 dp.
      await t.drag(find.byType(AmSplitter).first, const Offset(-300, 0));
      await t.pump();
      expect(t.getRect(find.byType(AmElementPanel)).width, 560);

      // Each tool is a section: its header opens the panel under it, a second tap closes it.
      final header = find.descendant(
        of: find.byType(AmInspectorSection),
        matching: find.text('Move & Transform'),
      );
      expect(find.byType(AmInspectorSection), findsWidgets);
      expect(find.byType(AmSettingsFrame), findsNothing);
      await t.tap(header);
      await t.pump();
      expect(find.byType(AmSettingsFrame), findsOneWidget);
      expect(
        t.getRect(find.byType(AmSettingsFrame)).top,
        greaterThan(t.getRect(header).bottom),
      );
      await t.tap(header);
      await t.pump();
      expect(find.byType(AmSettingsFrame), findsNothing);

      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump(
        const Duration(milliseconds: 300),
      ); // the inspector slides out
      await settle(t, () => !shows('Edit Shape'));

      // A click in the timeline beside the bars closes it too.
      await t.pump(const Duration(seconds: 1)); // not a double tap
      await t.tapAt(t.getRect(find.byType(AspectRatio).first).center);
      await settle(t, () => shows('Edit Shape'));
      final rows = t.getRect(find.byType(AmTimeline));
      await t.tapAt(Offset(rows.center.dx, rows.bottom - 40));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await settle(t, () => !shows('Edit Shape'));

      await t.pumpWidget(const SizedBox());
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
    skip:
        skip != false ||
        !(Platform.isMacOS || Platform.isWindows || Platform.isLinux),
  );

  testWidgets(
    'types Backspace and Space into the title instead of running desk keys',
    (t) async {
      await open(
        t,
        scene(
          '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect">'
          '<property name="size" type="vec2" value="5.0,5.0" /></shape>',
        ),
        size: const Size(1400, 900),
      );
      await settle(t, () => tip('Hide'));
      final field = find.byType(TextField).first;
      expect(t.getRect(field).width, lessThanOrEqualTo(320));
      await t.tap(field);
      await t.pump();
      final text = t.widget<TextField>(field).controller!;
      text.selection = TextSelection.collapsed(offset: text.text.length);
      await t.sendKeyEvent(LogicalKeyboardKey.backspace);
      await t.pump();
      expect(text.text, '', reason: "'t' loses its last letter");
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(tip('Pause'), isFalse, reason: 'Space does not start playback');

      await t.pumpWidget(const SizedBox());
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
    skip:
        skip != false ||
        !(Platform.isMacOS || Platform.isWindows || Platform.isLinux),
  );

  testWidgets('selects all layers and groups them', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="a" startTime="0" endTime="1000" s=".rect" />'
        '<shape id="2" label="b" startTime="500" endTime="2000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await t.tap(find.byTooltip('Copy and paste'));
    await t.pumpAndSettle();
    await t.tap(find.text('Select All Layers'));
    await t.pumpAndSettle();
    await settle(t, () => shows('2 layers selected'));
    expect(tip('Add layer'), isFalse, reason: 'the add button hides');
    await t.tap(find.byTooltip('Group'));
    await settle(t, () => kept.isNotEmpty);
    expect(kept.last, contains('label="Group 1"'));
    expect(shows('2 layers selected'), isFalse, reason: 'grouping ends it');

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('flips and tags a layer from its menu', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => tip('More'));
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    expect(find.text('Create Clipping Mask'), findsOneWidget);
    await t.tap(find.text('Flip Horizontally'));
    await settle(t, () => kept.isNotEmpty);
    expect(kept.last, contains('<scale value="-1.000000,1.000000"'));

    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('red'));
    await settle(t, () => kept.length == 2);
    expect(kept.last, contains('tag="+red"'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('adds text from the add menu and edits it', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<shape id="1" label="box" startTime="0" endTime="1000" s=".rect" />',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Add layer'));
    await t.tap(find.byTooltip('Add layer'));
    await settle(t, () => tip('Text'));
    await t.tap(find.byTooltip('Text'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Hello');
    await t.tap(find.byTooltip('Align left'));
    await t.pump();
    await t.tap(find.byTooltip('OK'));
    await settle(t, () => kept.isNotEmpty);
    expect(kept.last, contains('align="center"'));
    expect(kept.last, contains('<content>Hello</content>'));

    // The new text is the top row.
    await settle(t, () => shows('Hello') || tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => shows('Edit Text'));
    await t.tap(find.text('Edit Text'));
    await t.pumpAndSettle();
    expect(find.text('Hello'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Bye');
    await t.tap(find.byTooltip('OK'));
    await settle(t, () => kept.length == 2);
    expect(kept.last, contains('<content>Bye</content>'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('opens a group, adds a layer in it and leaves it', (t) async {
    final kept = <String>[];
    await open(
      t,
      scene(
        '<embedScene id="1" label="grp" startTime="0" endTime="1000">'
        '<scene width="40" height="20" fps="10">'
        '<shape id="2" label="inner" startTime="0" endTime="1000" s=".rect" />'
        '</scene></embedScene>',
      ),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
    );
    await settle(t, () => tip('Hide'));
    await tapFirstBar(t);
    await settle(t, () => shows('Edit Group'));
    await t.tap(find.text('Edit Group'));
    await settle(t, () => tip('Leave group'));
    // The timeline now holds the group's rect.
    await tapFirstBar(t);
    await settle(t, () => shows('Edit Shape'));
    await t.tap(find.byTooltip('Back to layers'));
    await settle(t, () => tip('Add layer'));

    await t.tap(find.byTooltip('Add layer'));
    await settle(t, () => tip('Text'));
    await t.tap(find.byTooltip('Text'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'In');
    await t.tap(find.byTooltip('OK'));
    await settle(t, () => kept.isNotEmpty);
    expect(
      kept.last,
      matches(
        RegExp(r'<embedScene[\s\S]*<content>In</content>[\s\S]*</embedScene>'),
      ),
    );

    // Leaving selects the group again.
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Leave group'));
    await settle(t, () => shows('Edit Group'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);

  testWidgets('adds a picked image as a media layer', (t) async {
    final kept = <String>[];
    final dir = Directory.systemTemp.createTempSync('media');
    addTearDown(() => dir.deleteSync(recursive: true));
    // A 1 × 1 PNG.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
    );
    await open(
      t,
      scene(''),
      onChanged: (xml) async => kept.add(utf8.decode(xml)),
      mediaDir: '${dir.path}/media',
      mediaPicker: (sound) async =>
          sound ? null : (name: 'dot.png', data: Stream.value(png)),
    );
    await settle(t, () => tip('Add layer'));
    await t.tap(find.byTooltip('Add layer'));
    await settle(t, () => tip('Media'));
    await t.tap(find.byTooltip('Media'));
    await settle(t, () => shows('View All'));
    await t.tap(find.text('View All'));
    await settle(t, () => kept.isNotEmpty);
    expect(File('${dir.path}/media/dot.png').readAsBytesSync(), png);
    // As large as fits the 40 × 20 scene: 20 × 20, so half sizes of 10.
    expect(kept.last, contains('fillType="media" fillImage="amproj:dot.png"'));
    expect(kept.last, contains('value="10.000000,10.000000"'));
    expect(kept.last, contains('<media uri="amproj:dot.png"'));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: skip != false);
}
