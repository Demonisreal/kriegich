import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/therapy/dictation.dart';
import 'package:schritt/features/therapy/session_sheet.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  late AppDb db;
  late Appointment appt;
  late FakeDictation dictation;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    dictation = FakeDictation();
    final id = await db.saveAppointment(
      title: 'Frau Kranz',
      at: berlin(daysBefore(await db.today(), 1), 14),
      kind: ApptKind.therapy,
    );
    appt = (await db.liveAppointments()).firstWhere((a) => a.id == id);
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> open(
    WidgetTester tester, {
    double width = 412,
    double height = 780,
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSessionSheet(context, db, appt, dictation: dictation),
              child: const Text('auf'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    for (var i = 0; i < 50 && find.byType(BottomSheet).evaluate().isEmpty; i++) {
      await settle(tester);
    }
    await settle(tester);
  }

  final field = find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == takeawayQuestion),
    matching: find.byType(TextField),
  );
  final dictate = find.widgetWithText(OutlinedButton, 'Diktieren');
  final done = find.widgetWithText(FilledButton, 'Fertig');
  final save = find.widgetWithText(FilledButton, 'Speichern');
  final micOn = find.text('Das Mikrofon ist an. Sprich einfach los.');

  String text(WidgetTester tester) => tester.widget<TextField>(field).controller!.text;

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> hear(WidgetTester tester, String said) async {
    dictation.mic.add(said);
    await tester.pumpAndSettle();
  }

  Future<void> begin(WidgetTester tester) async {
    await tap(tester, dictate);
    await hear(tester, '');
  }

  Future<void> stop(WidgetTester tester, [MicOff? why]) async {
    if (why != null) dictation.mic.addError(why);
    dictation.mic.close();
    await tester.pumpAndSettle();
  }

  group('Schreibstelle', () {
    String joined(String lead, String said, [String tail = '']) {
      final at = withSaid(lead, said, tail);
      return '${at.text.substring(0, at.selection.end)}|${at.text.substring(at.selection.end)}';
    }

    test('genau ein Leerzeichen davor und dahinter', () {
      expect(joined('', 'Ruhe'), 'Ruhe|');
      expect(joined('Mehr', 'Ruhe'), 'Mehr Ruhe|');
      expect(joined('Mehr ', 'Ruhe'), 'Mehr Ruhe|');
      expect(joined('Mehr\n', 'Ruhe'), 'Mehr\nRuhe|');
      expect(joined('Mehr', 'Ruhe', 'am Abend'), 'Mehr Ruhe| am Abend');
      expect(joined('Mehr', 'Ruhe', ' am Abend'), 'Mehr Ruhe| am Abend');
      expect(joined('Mehr', 'Ruhe', '. Und Schlaf'), 'Mehr Ruhe|. Und Schlaf');
      expect(joined('Mehr', 'Ruhe', 'Übung'), 'Mehr Ruhe| Übung');
    });

    test('ohne ein Wort bleibt alles, wie es war', () {
      expect(joined('Mehr', '', 'Schlaf'), 'Mehr|Schlaf');
    });
  });

  group('Knopf', () {
    testWidgets('fehlt, wenn das Handy es nicht selbst kann', (tester) async {
      dictation.now = SpeechState.none;
      await open(tester);
      expect(field, findsOneWidget);
      expect(dictate, findsNothing);
      expect(dictation.calls, isEmpty);
    });

    testWidgets('fehlt, wenn die Frage danach scheitert', (tester) async {
      dictation.broken = true;
      await open(tester);
      expect(dictate, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('fragt erst beim Tipp nach dem Recht', (tester) async {
      await open(tester);
      expect(dictate, findsOneWidget);
      expect(dictation.calls, isEmpty);
      await tap(tester, dictate);
      expect(dictation.calls, ['ask', 'listen']);
    });

    testWidgets('ein Doppeltipp hört nur einmal zu', (tester) async {
      dictation.holdAsk = Completer();
      await open(tester);
      await tester.ensureVisible(dictate);
      await tester.pumpAndSettle();
      await tester.tap(dictate);
      await tester.tap(dictate);
      await tester.pump();
      await tester.tap(dictate, warnIfMissed: false);
      dictation.holdAsk!.complete();
      await tester.pumpAndSettle();
      await tester.tap(dictate, warnIfMissed: false);
      expect(dictation.calls, ['ask', 'listen']);
    });

    testWidgets('ohne Recht: ein Satz und der Weg zu Android', (tester) async {
      dictation.grants = false;
      await open(tester);
      await tap(tester, dictate);
      expect(find.text('Kriegich darf das Mikrofon nicht nutzen.'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'In Android öffnen'));
      expect(dictation.calls, ['ask', 'settings']);

      dictation.grants = true;
      await begin(tester);
      expect(micOn, findsOneWidget);
    });
  });

  group('Zuhören', () {
    testWidgets('sagt erst, dass das Mikrofon an ist, wenn es an ist', (tester) async {
      await open(tester);
      await tap(tester, dictate);
      expect(micOn, findsNothing);
      expect(tester.widget<OutlinedButton>(dictate).onPressed, isNull);
      await hear(tester, '');
      expect(micOn, findsOneWidget);
      expect(done, findsOneWidget);
      expect(save, findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('Zwischenergebnis steht im Feld, das Endgültige ersetzt es', (tester) async {
      await open(tester);
      await begin(tester);
      await hear(tester, 'kleine schritte');
      expect(text(tester), 'kleine schritte');
      await tap(tester, done);
      expect(dictation.calls.last, 'finish');
      expect(micOn, findsNothing);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      await hear(tester, 'Kleine Schritte zählen.');
      expect(micOn, findsNothing);
      await stop(tester);
      expect(text(tester), 'Kleine Schritte zählen.');
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

      await tester.enterText(field, 'Kleine Schritte zählen auch.');
      await tap(tester, save);
      await settle(tester);
      final kept = await tester.runAsync(() => db.sessionReview(appt.id));
      expect(kept!.takeaway, 'Kleine Schritte zählen auch.');
    });

    testWidgets('zweimal diktiert: der erste Text bleibt', (tester) async {
      await open(tester);
      for (final said in ['Kleine Schritte zählen.', 'Pausen auch.']) {
        await begin(tester);
        await hear(tester, said);
        await tap(tester, done);
        await stop(tester);
      }
      expect(text(tester), 'Kleine Schritte zählen. Pausen auch.');
    });

    testWidgets('schreibt an die Schreibstelle, die Tastatur geht zu', (tester) async {
      await open(tester);
      await tester.ensureVisible(field);
      await tester.enterText(field, 'Mehr am Abend');
      tester.widget<TextField>(field).controller!.selection = const TextSelection.collapsed(offset: 4);
      await tester.pump();
      await begin(tester);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.widget<TextField>(field).readOnly, isTrue);
      await hear(tester, 'Ruhe');
      expect(text(tester), 'Mehr Ruhe am Abend');
      await tap(tester, done);
      await stop(tester);
      expect(tester.widget<TextField>(field).readOnly, isFalse);
    });

    testWidgets('langer Text: die letzte Zeile bleibt zu sehen', (tester) async {
      await open(tester, width: 320, scale: 2);
      await begin(tester);
      await hear(tester, 'Kleine Schritte zählen. ' * 30);
      expect(tester.getBottomLeft(field).dy, lessThan(tester.getTopLeft(micOn).dy));
      expect(done.hitTestable(), findsOneWidget);
    });
  });

  group('Mikrofon aus', () {
    for (final (why, line) in [
      (MicOff.busy, 'Das Mikrofon wird gerade woanders gebraucht.'),
      (MicOff.silent, 'Eine Weile war nichts zu hören, darum ist das Mikrofon aus.'),
      (MicOff.away, 'Das Mikrofon ist aus. Tipp auf „Diktieren“, wenn du weitersprechen magst.'),
      (MicOff.alarm, 'Der Wecker klingelt gerade. Danach kannst du diktieren.'),
      (MicOff.failed, 'Das Diktieren klappt gerade nicht.'),
    ]) {
      testWidgets('${why.name}: ein Satz, der Text bleibt', (tester) async {
        await open(tester);
        await begin(tester);
        await hear(tester, 'Kleine Schritte');
        await stop(tester, why);
        expect(find.text(line), findsOneWidget);
        expect(micOn, findsNothing);
        expect(text(tester), 'Kleine Schritte');
        expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
        expect(tester.widget<OutlinedButton>(dictate).onPressed, isNotNull);
      });
    }

    testWidgets('nichts gehört', (tester) async {
      await open(tester);
      await begin(tester);
      await tap(tester, done);
      await stop(tester);
      expect(find.text('Es war nichts zu hören.'), findsOneWidget);
      expect(text(tester), isEmpty);
    });

    testWidgets('schon die Frage beim Schließen macht es aus', (tester) async {
      await open(tester);
      await begin(tester);
      await hear(tester, 'Kleine Schritte');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      expect(dictation.calls.last, 'off');
      await tap(tester, find.text('Weiter bearbeiten'));
      expect(text(tester), 'Kleine Schritte');
      expect(micOn, findsNothing);
    });

    testWidgets('Blatt zu: aus', (tester) async {
      await open(tester);
      await begin(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(dictation.calls.where((c) => c == 'off'), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  });

  group('Deutsch laden', () {
    final load = find.widgetWithText(OutlinedButton, 'Deutsch laden');

    testWidgets('erst nach dem Tipp erklärt, erst nach dem zweiten geladen', (tester) async {
      dictation.now = SpeechState.unloaded;
      await open(tester);
      expect(load, findsNothing);
      await tap(tester, dictate);
      expect(find.textContaining('Was du sprichst, bleibt auf dem Handy.'), findsOneWidget);
      expect(dictation.calls, isEmpty);

      await tap(tester, load);
      expect(dictation.calls, ['load']);
      expect(find.text('Deutsch wird geladen. Das kann ein paar Minuten dauern.'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(load).onPressed, isNull);

      dictation.loading!.complete(SpeechLoad.ready);
      await tester.pumpAndSettle();
      expect(find.text('Deutsch ist da. Du kannst jetzt diktieren.'), findsOneWidget);
      await begin(tester);
      expect(micOn, findsOneWidget);
    });

    testWidgets('misslingt es, geht es noch mal', (tester) async {
      dictation.now = SpeechState.unloaded;
      await open(tester);
      await tap(tester, dictate);
      await tap(tester, load);
      dictation.loading!.complete(SpeechLoad.failed);
      await tester.pumpAndSettle();
      expect(find.text('Das Laden hat nicht geklappt. Bist du mit dem Internet verbunden?'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(load).onPressed, isNotNull);
    });

    for (final (now, line) in [
      (SpeechState.ready, 'Deutsch ist da. Du kannst jetzt diktieren.'),
      (SpeechState.loading, 'Android lädt Deutsch, sobald es passt. Versuch es später noch mal.'),
      (SpeechState.unloaded, 'Zum Diktieren braucht dein Handy noch Deutsch.'),
    ]) {
      testWidgets('zurück in der App ohne Antwort, jetzt ${now.name}: hängt nicht', (tester) async {
        dictation.now = SpeechState.unloaded;
        await open(tester);
        await tap(tester, dictate);
        await tap(tester, load);
        for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        dictation.now = now;
        for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pumpAndSettle();
        expect(find.textContaining(line), findsOneWidget);
        expect(find.text('Deutsch wird geladen. Das kann ein paar Minuten dauern.'), findsNothing);
        final pill = now == SpeechState.unloaded ? load : dictate;
        expect(tester.widget<OutlinedButton>(pill).onPressed, isNotNull);

        dictation.loading!.complete(SpeechLoad.ready);
        await tester.pumpAndSettle();
        expect(find.text('Deutsch ist da. Du kannst jetzt diktieren.'), findsOneWidget);
      });
    }

    testWidgets('vorgemerkt: später noch mal', (tester) async {
      dictation.now = SpeechState.loading;
      await open(tester);
      await tap(tester, dictate);
      expect(find.text('Android lädt Deutsch, sobald es passt. Versuch es später noch mal.'), findsOneWidget);
      expect(dictation.calls, isEmpty);

      dictation.now = SpeechState.ready;
      await begin(tester);
      expect(micOn, findsOneWidget);
    });
  });

  group('Kanal', () {
    const said = EventChannel('schritt/dictation/said');

    test('Text und Grund kommen an, auch ein unbekannter', () async {
      final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      addTearDown(() => messenger.setMockStreamHandler(said, null));
      for (final (code, why) in [('silent', MicOff.silent), ('neu', MicOff.failed)]) {
        messenger.setMockStreamHandler(
          said,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              sink
                ..success('')
                ..success('Ruhe')
                ..error(code: code)
                ..endOfStream();
            },
          ),
        );
        await expectLater(const PhoneDictation().listen(), emitsInOrder(['', 'Ruhe', emitsError(why), emitsDone]));
      }
    });
  });

  for (final width in [320.0, 412.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final brightness in Brightness.values) {
        testWidgets('${width.round()} dp, Schrift $scale, ${brightness.name}: passt, beschriftet, tippbar', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          Future<void> check(String what) async {
            expect(tester.takeException(), isNull, reason: what);
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: what);
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: what);
            await expectLater(tester, meetsGuideline(textContrastGuideline), reason: what);
          }

          dictation.now = SpeechState.unloaded;
          // so hoch, dass keine Pille am Rand abgeschnitten und dann als zu klein gemeldet wird
          await open(tester, width: width, height: 4000, scale: scale, brightness: brightness);
          await tester.ensureVisible(dictate);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(find.bySemanticsLabel('Diktieren')),
            isSemantics(isButton: true, hasTapAction: true, isEnabled: true),
          );
          await check('Diktieren');

          await tap(tester, dictate);
          await tester.ensureVisible(find.text('Deutsch laden'));
          await tester.pumpAndSettle();
          expect(tester.getSemantics(find.textContaining('Zum Diktieren braucht')), isSemantics(isLiveRegion: true));
          await check('Deutsch fehlt');

          await tap(tester, find.text('Deutsch laden'));
          dictation.loading!.complete(SpeechLoad.ready);
          await tester.pumpAndSettle();
          await begin(tester);
          await hear(tester, 'Kleine Schritte zählen.');
          expect(find.bySemanticsLabel('Das Mikrofon ist an. Sprich einfach los.'), findsOneWidget);
          expect(
            tester.getSemantics(find.bySemanticsLabel('Fertig')),
            isSemantics(isButton: true, hasTapAction: true, isEnabled: true),
          );
          await check('Mikrofon an');

          await stop(tester);
          dictation.grants = false;
          await tap(tester, dictate);
          await tester.ensureVisible(find.text('In Android öffnen'));
          await tester.pumpAndSettle();
          await check('kein Recht');
          semantics.dispose();
        });
      }
    }
  }
}
