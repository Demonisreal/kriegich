import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/ask/ask_screen.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const helpText = 'Geht es dir nicht gut? Hilfe';

void main() {
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(askOn: Value(true), foodOn: Value(true)));
    final day = await db.today();
    await db
        .into(db.meals)
        .insert(
          MealsCompanion.insert(id: newId(), day: daysBefore(day, 17), name: 'Lasagne', updatedAt: DateTime.now()),
        );
  });
  tearDown(() => db.close());

  // ganzer Satz, ganz im Bild, über der Tastatur und wirklich antippbar
  void helpThere(WidgetTester tester, {double keyboard = 0}) {
    final words = find.text(helpText);
    expect(words, findsOne);
    expect(words.hitTestable(), findsOne);
    final knob = tester.getRect(
      find.ancestor(of: words, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)),
    );
    final view = tester.view.physicalSize;
    expect(knob.top, greaterThanOrEqualTo(0));
    expect(knob.left, greaterThanOrEqualTo(0));
    expect(knob.right, lessThanOrEqualTo(view.width));
    expect(knob.bottom, lessThanOrEqualTo(view.height - keyboard));
    expect(knob.height, greaterThanOrEqualTo(48));
    expect(tester.renderObject<RenderBox>(words).size.height, greaterThan(0));
    expect(tester.takeException(), isNull);
  }

  for (final (size, keyboard) in [
    (const Size(360, 640), 300.0),
    (const Size(360, 780), 300.0),
    (const Size(412, 892), 300.0),
    (const Size(780, 360), 200.0),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('tippend: Feld, „Fragen“ und Hilfe, ${size.width} × ${size.height}, Schrift $scale', (tester) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1
          ..padding = const FakeViewPadding(top: 24)
          ..viewPadding = const FakeViewPadding(top: 24);
        tester.platformDispatcher
          ..textScaleFactorTestValue = scale
          // mit TalkBack geht die Leiste nie von selbst
          ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Brightness.light),
            builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
            home: AskScreen(db: db, open: (_) {}, onHelp: () {}),
          ),
        );
        await settled(tester, db);
        snack(tester.element(find.byType(AskScreen)), 'Medikamente sind aus.', undo: () {});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('Medikamente sind aus.'), findsOne);
        await tester.showKeyboard(find.byType(TextField));
        // die Tastatur schiebt sich hoch, sie springt nicht
        for (final part in [0.25, 0.5, 0.75, 1.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard * part);
          tester.view.padding = const FakeViewPadding(top: 24);
          await tester.pump(const Duration(milliseconds: 60));
        }
        tester.testTextInput.enterText('Wann gab es');
        await tester.pumpAndSettle();
        await takePicture(tester, 'tippen-${size.width.toInt()}x${size.height.toInt()}-$scale');
        helpThere(tester, keyboard: keyboard);
        final help = tester.getRect(find.ancestor(of: find.text(helpText), matching: find.byType(SafeArea)).first);
        final words = tester.getRect(find.byType(EditableText));
        expect(words.top, greaterThanOrEqualTo(24));
        expect(words.bottom, lessThanOrEqualTo(help.top));
        expect(find.byType(EditableText).hitTestable(), findsOne);
        expect(find.text('Fragen').hitTestable(), findsOne);
        final field = tester.state<EditableTextState>(find.byType(EditableText));
        expect((field.widget.focusNode.hasFocus, field.textEditingValue.text), (true, 'Wann gab es'));
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Wann gab es');
      });
    }
  }

  final looks = [
    (name: 'hell', brightness: Brightness.light, scale: 1.0, size: const Size(412, 892)),
    (name: 'dunkel', brightness: Brightness.dark, scale: 1.0, size: const Size(412, 892)),
    (name: '360 breit, 200 %', brightness: Brightness.light, scale: 2.0, size: const Size(360, 640)),
    (name: '360 breit, 200 %, dunkel', brightness: Brightness.dark, scale: 2.0, size: const Size(360, 640)),
  ];

  for (final look in looks) {
    group(look.name, () {
      Future<void> show(WidgetTester tester) async {
        tester.view
          ..physicalSize = look.size
          ..devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = look.scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(look.brightness),
            locale: const Locale('de'),
            supportedLocales: const [Locale('de')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Builder(
              builder: (context) => AskScreen(
                db: db,
                open: (_) async {},
                onHelp: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => HelpScreen(db: db, today: ValueNotifier<Today?>(null)),
                  ),
                ),
              ),
            ),
          ),
        );
        await settled(tester, db);
      }

      Future<void> ask(WidgetTester tester, String question) async {
        await tester.enterText(find.byType(TextField), question);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settled(tester, db);
      }

      testWidgets('leer', (tester) async {
        await show(tester);
        helpThere(tester);
      });

      testWidgets('tippend mit offener Tastatur', (tester) async {
        await show(tester);
        await tester.showKeyboard(find.byType(TextField));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.enterText(find.byType(TextField), 'Wann gab es zuletzt');
        await tester.pumpAndSettle();
        helpThere(tester, keyboard: 300);
      });

      testWidgets('Antwort', (tester) async {
        await show(tester);
        await ask(tester, 'Wann hatte ich zuletzt Lasagne?');
        expect(find.textContaining('Lasagne, vor 17'), findsOne);
        helpThere(tester);
      });

      testWidgets('Suche mit Treffern', (tester) async {
        await show(tester);
        await ask(tester, 'Mit wem gab es neulich Lasagne?');
        expect(find.textContaining('In Gesundheit und Therapie'), findsOne);
        helpThere(tester);
      });

      testWidgets('nichts gefunden', (tester) async {
        await show(tester);
        await ask(tester, 'Wer hat die Kreide?');
        expect(find.textContaining('auch nichts gefunden'), findsOne);
        helpThere(tester);
      });

      testWidgets('nur Hilfe und Rat', (tester) async {
        await show(tester);
        for (final words in ['ich will nicht mehr leben', 'Warum spüre ich nichts mehr?', 'Setz Milch auf die Liste']) {
          await ask(tester, words);
          helpThere(tester);
        }
      });

      testWidgets('lädt', (tester) async {
        await show(tester);
        final hold = Completer<void>();
        await tester.runAsync(() async {
          unawaited(db.transaction(() => hold.future));
          await Future<void>.delayed(const Duration(milliseconds: 30));
        });
        await tester.enterText(find.byType(TextField), 'Wann hatte ich zuletzt Lasagne?');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump();
        helpThere(tester);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
        expect(find.text('Ich sehe nach …'), findsOne);
        helpThere(tester);
        hold.complete();
        await settled(tester, db);
        expect(find.text('Ich sehe nach …'), findsNothing);
      });

      testWidgets('Fehler', (tester) async {
        await show(tester);
        await tester.runAsync(() => db.customStatement('ALTER TABLE meals RENAME TO weg'));
        await ask(tester, 'Wann hatte ich zuletzt Lasagne?');
        expect(find.text('Noch mal fragen'), findsOne);
        helpThere(tester);
      });

      testWidgets('Bereich aus', (tester) async {
        await tester.runAsync(() => db.savePrefs(const SettingsCompanion(askOn: Value(false))));
        await show(tester);
        helpThere(tester);
      });

      for (final talkBack in [false, true]) {
        testWidgets('Meldungsleiste${talkBack ? ' mit TalkBack' : ''}', (tester) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
            accessibleNavigation: talkBack,
          );
          await show(tester);
          const said = 'Medikamente sind aus.';
          snack(tester.element(find.byType(AskScreen)), said, undo: () {});
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          expect(find.text(said).hitTestable(), findsOne);
          helpThere(tester);
          await tester.showKeyboard(find.byType(TextField));
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          helpThere(tester, keyboard: 300);
        });
      }

      testWidgets('ein Tipp öffnet die Hilfe-Seite', (tester) async {
        await show(tester);
        await tester.tap(find.text(helpText));
        await settled(tester, db);
        expect(find.byType(HelpScreen), findsOne);
      });
    });
  }
}
