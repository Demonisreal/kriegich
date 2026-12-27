import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions, Value;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/history/charts.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/therapy/questionnaire_screen.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/therapy/boegen_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<List<Bogen>> forms([String dir = 'questionnaires']) => loadQuestionnaires(dir: Directory('test/assets/$dir'));

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Widget app(Widget home) => MaterialApp(theme: buildTheme(Brightness.light), home: home);

  group('PHQ-9', () {
    late Bogen phq9;
    final help = find.byType(HotlinesPage);
    // so lange nimmt eine neue Frage noch keine Antwort an
    const lock = Duration(milliseconds: 300);

    // über einen Knopf geöffnet, damit Schließen und „Fertig“ irgendwohin zurückführen
    Future<void> open(
      WidgetTester tester, {
      String dir = 'questionnaires',
      SafetyCheck? safety,
      Future<void> Function(QuestionnaireAnswersCompanion)? save,
    }) async {
      phq9 = (await tester.runAsync(() => forms(dir)))!.singleWhere((b) => b.id == 'phq9');
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  fullscreenDialog: true,
                  builder: (_) => safety == null
                      ? QuestionnaireScreen(db: db, bogen: phq9, save: save)
                      : QuestionnaireScreen(db: db, bogen: phq9, safety: safety, save: save),
                ),
              ),
              child: const Text('öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('öffnen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anfangen'));
      await tester.pumpAndSettle();
      await tester.pump(lock);
    }

    Future<void> tap(WidgetTester tester, int value) async {
      await tester.tap(find.text(phq9.options[value].text));
      await tester.pump(const Duration(milliseconds: 250));
      await settle(tester);
      await tester.pump(lock);
    }

    Future<void> toNine(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tap(tester, 1);
      }
      expect(find.text('Platzhalter 9'), findsOneWidget);
    }

    Future<void> goOn(WidgetTester tester) async {
      expect(help, findsOneWidget);
      expect(find.text(safetyLead), findsOneWidget);
      await tester.tap(find.text('Weiter zum Fragebogen'));
      await tester.pumpAndSettle();
      await tester.pump(lock);
      expect(help, findsNothing);
    }

    Future<void> backToNine(WidgetTester tester) async {
      await tester.tap(find.text('Zurück'));
      await tester.pumpAndSettle();
      await tester.pump(lock);
      expect(find.text('Platzhalter 9'), findsOneWidget);
    }

    Future<List<QuestionnaireAnswer>> rows(WidgetTester tester) async => (await tester.runAsync(db.liveAnswers))!;

    Map<String, dynamic> answers(QuestionnaireAnswer row) => jsonDecode(row.answers) as Map<String, dynamic>;

    testWidgets('Frage 9: erster Treffer, gleich, höher, niedriger, 0', (tester) async {
      await open(tester);
      await toNine(tester);
      expect(help, findsNothing);
      expect(await rows(tester), isEmpty);

      await tap(tester, 1);
      await goOn(tester);
      expect(find.text('Platzhalter 10'), findsOneWidget);

      for (final (value, opens) in [(1, false), (2, true), (2, false), (1, false), (0, false), (2, false), (3, true)]) {
        await backToNine(tester);
        await tap(tester, value);
        expect(help, opens ? findsOneWidget : findsNothing, reason: '$value');
        if (opens) await goOn(tester);
        expect(find.text('Platzhalter 10'), findsOneWidget);
      }
    });

    testWidgets('0 öffnet nichts und speichert nichts, auch nicht beim Schließen', (tester) async {
      await open(tester);
      await toNine(tester);
      await tap(tester, 0);
      expect(help, findsNothing);
      expect(find.text('Platzhalter 10'), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await settle(tester);
      expect(await rows(tester), isEmpty);
    });

    testWidgets('nach „Weiter zum Fragebogen“ sind alle Antworten da, „Fertig“ beendet dieselbe Zeile', (tester) async {
      await open(tester);
      await toNine(tester);
      await tap(tester, 2);
      final kept = (await rows(tester)).single;
      expect((kept.complete, kept.safetyMax), (false, 2));
      await goOn(tester);
      await tap(tester, 3);
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect(find.byType(QuestionnaireScreen), findsNothing);

      final row = (await rows(tester)).single;
      expect((row.id, row.complete, row.safetyMax, row.version), (kept.id, true, 2, 1));
      expect(row.day, await tester.runAsync(db.today));
      expect(answers(row), {for (var i = 1; i <= 8; i++) '$i': 1, '9': 2, '10': 3});
    });

    testWidgets('Korrektur auf 0 und Schließen: Antwort 0, höchster Wert 2 bleibt', (tester) async {
      await open(tester);
      await toNine(tester);
      await tap(tester, 2);
      await goOn(tester);
      await backToNine(tester);
      await tap(tester, 0);
      await tester.tap(find.byType(CloseButton));
      await settle(tester);
      final row = (await rows(tester)).single;
      expect((answers(row)['9'], answers(row)['10'], row.safetyMax, row.complete), (0, null, 2, false));
    });

    testWidgets('Frage 9 als letzte: zurück bei Frage 9 mit „Fertig“, die Antworten stehen', (tester) async {
      await open(tester, dir: 'questionnaires_ohne_10');
      await toNine(tester);
      final done = find.widgetWithText(FilledButton, 'Fertig');
      expect(tester.widget<FilledButton>(done).onPressed, isNull);
      await tap(tester, 1);
      await goOn(tester);
      expect(find.text('Platzhalter 9'), findsOneWidget);
      await tap(tester, 1);
      expect(help, findsNothing);
      await tap(tester, 2);
      await goOn(tester);
      await tester.tap(done);
      await settle(tester);
      final row = (await rows(tester)).single;
      expect((row.complete, row.safetyMax), (true, 2));
      expect(answers(row), {for (var i = 1; i <= 8; i++) '$i': 1, '9': 2});
    });

    testWidgets('Bridge wirft: Hilfe bei Frage 9 und nur bei höherem Wert, bei Frage 8 nicht', (tester) async {
      // Error statt Exception, auch der muss gefangen werden
      await open(tester, safety: (_, _, _, _) => throw StateError('Bridge weg'));
      await toNine(tester);
      expect(help, findsNothing);
      await tap(tester, 0);
      expect(help, findsNothing);
      for (final (value, opens) in [(1, true), (1, false), (2, true), (1, false)]) {
        await backToNine(tester);
        await tap(tester, value);
        expect(help, opens ? findsOneWidget : findsNothing, reason: '$value');
        if (opens) await goOn(tester);
        expect(find.text('Platzhalter 10'), findsOneWidget);
      }
      expect((await rows(tester)).single.safetyMax, 2);
    });

    testWidgets('zwei schnelle Tipps: eine Hilfe-Seite, eine Zeile', (tester) async {
      await open(tester);
      await toNine(tester);
      final low = tester.getCenter(find.text(phq9.options[1].text));
      final high = tester.getCenter(find.text(phq9.options[2].text));
      await tester.tapAt(low);
      await tester.tapAt(high);
      await settle(tester);
      expect(help, findsOneWidget);
      await goOn(tester);
      expect(find.text('Platzhalter 10'), findsOneWidget);
      expect((await rows(tester)), hasLength(1));
    });

    testWidgets('Doppeltipp beantwortet nicht die nächste Frage', (tester) async {
      await open(tester);
      final spot = tester.getCenter(find.text(phq9.options[1].text));
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Platzhalter 2'), findsOneWidget);
    });

    testWidgets('Tipp während „Fertig“ speichert, macht den Bogen nicht wieder offen', (tester) async {
      final gate = Completer<void>();
      final kept = <bool>[];
      await open(
        tester,
        save: (row) {
          kept.add(row.complete.value);
          return row.complete.value ? gate.future : Future.value();
        },
      );
      await toNine(tester);
      await tap(tester, 1);
      await goOn(tester);
      await tap(tester, 0);
      await tester.tap(find.text('Fertig'));
      await tester.pump();
      await tester.tap(find.text(phq9.options[1].text));
      await tester.pump(const Duration(milliseconds: 250));
      expect(kept.last, isTrue);
      gate.complete();
      await settle(tester);
      expect(find.byType(QuestionnaireScreen), findsNothing);
    });

    testWidgets('260 ms Abstand auf Frage 8 öffnet keine Hilfe, der nächste Tipp auf Frage 9 schon', (tester) async {
      await open(tester);
      for (var i = 0; i < 7; i++) {
        await tap(tester, 1);
      }
      expect(find.text('Platzhalter 8'), findsOneWidget);
      final spot = tester.getCenter(find.text(phq9.options[2].text));
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.text('Platzhalter 9'), findsOneWidget);
      await tester.tapAt(spot);
      // die Frage steht seit höchstens 260 ms, bei 310 ms ist die Sperre vorbei
      await tester.pump(const Duration(milliseconds: 250));
      expect(help, findsNothing);
      expect(await rows(tester), isEmpty);

      await tester.tapAt(spot);
      await settle(tester);
      expect(help, findsOneWidget);
      expect((await rows(tester)).single.safetyMax, 2);
    });

    testWidgets('Schließen, während „Fertig“ speichert, lässt die Seite darunter stehen', (tester) async {
      final gate = Completer<void>();
      await open(tester, save: (_) => gate.future);
      await toNine(tester);
      await tap(tester, 0);
      await tap(tester, 0);
      await tester.tap(find.text('Fertig'));
      await tester.pump();
      await tester.tap(find.byType(CloseButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      gate.complete();
      await settle(tester);
      expect(find.text('öffnen'), findsOneWidget);
    });

    testWidgets('Speichern wirft: Hilfe öffnet trotzdem, „Fertig“ bleibt offen und sagt es', (tester) async {
      await open(tester, save: (_) => throw StateError('DB weg'));
      await toNine(tester);
      await tap(tester, 1);
      await goOn(tester);
      await tap(tester, 0);
      await tester.tap(find.text('Fertig'));
      await settle(tester);
      expect(find.byType(QuestionnaireScreen), findsOneWidget);
      expect(find.text('Das hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);
    });
  });

  test('der App liegt kein Bogen bei, eigene laden mit dem Kern zuerst und Frage 9 als Sicherheitsfrage', () async {
    expect(await loadQuestionnaires(), isEmpty);
    final boegen = await forms();
    expect([for (final b in boegen) b.id], ['who5', 'phq9', 'gad7']);
    expect(boegen[1].safety, {'9'});
  });

  test('falscher Dateiname, kaputtes JSON und PHQ-9 ohne Sicherheitsfrage fehlen, der Rest lädt', () async {
    final dir = Directory.systemTemp.createTempSync('boegen');
    addTearDown(() => dir.deleteSync(recursive: true));
    String form(String id) => File('test/assets/questionnaires/$id.json').readAsStringSync();
    void put(String name, String text) => File('${dir.path}/$name.json').writeAsStringSync(text);
    put('gad7', form('gad7'));
    put('anders', form('who5'));
    put('who5', '{');
    put('phq9', jsonEncode({...jsonDecode(form('phq9')) as Map<String, dynamic>, 'safety': <Object>[]}));
    expect([for (final b in await loadQuestionnaires(dir: dir)) b.id], ['gad7']);
  });

  test('Vorschläge: nur vorhandene Bögen, eigene Diagnosen schlagen nichts vor', () async {
    Diagnose row(String? key, String label) =>
        Diagnose(id: label, key: key, label: label, icd: '', suspected: false, updatedAt: DateTime(2026));
    final by = suggestionsFor(
      [row('depression', 'Depression'), row('bipolar', 'Bipolar'), row('adhd', 'ADHS'), row(null, 'Heuschnupfen')],
      await loadDiagnoses(),
      await forms(),
    );
    expect(by, {
      'who5': ['Depression'],
      'phq9': ['Depression', 'Bipolar'],
    });
  });

  test('Punkte als Text: ganzzahlig, beim Mittel mit einer Nachkommastelle', () async {
    final phq9 = (await forms()).singleWhere((b) => b.id == 'phq9');
    expect(pointsText(phq9, 11), '11\u00a0von\u00a027');
    final j = jsonDecode(phq9.json) as Map<String, dynamic>;
    final mean = Bogen.parse(
      jsonEncode({
        ...j,
        'scoring': {'kind': 'mean'},
        'range': [0, 4],
      }),
    );
    expect(pointsText(mean, 1.4), '1,4\u00a0von\u00a04');
  });

  group('Therapie-Bildschirm', () {
    Future<void> filled(int times) async {
      final today = await db.today();
      await db.savePrefs(
        const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["phq9","gad7","weg"]')),
      );
      for (var i = 0; i < times; i++) {
        await db
            .into(db.questionnaireAnswers)
            .insert(
              QuestionnaireAnswersCompanion.insert(
                id: newId(),
                bogenId: 'phq9',
                version: 1,
                day: daysBefore(today, 14 * i),
                at: DateTime.now(),
                // 8 + 3 = 11 Punkte, je Ausfüllen davor einer weniger
                answers: jsonEncode({for (var n = 1; n <= 8; n++) '$n': 1, '9': 3 - i % 4}),
                complete: i < 5,
                updatedAt: DateTime.now(),
              ),
            );
      }
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('fünf Punkte ohne Zahl, „Punkte zeigen“ zeigt „11 von 27“, Schrift $scale', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 2.75;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        // das sechste ist nicht beendet und fehlt in der Kurve
        await tester.runAsync(() => filled(6));
        await tester.pumpWidget(app(BoegenScreen(db: db, boegen: forms)));
        for (var i = 0; i < 50 && find.text('Depression').evaluate().isEmpty; i++) {
          await settle(tester);
        }
        await tester.scrollUntilVisible(find.text('WEG ist in dieser Version nicht dabei.'), 200);
        await tester.ensureVisible(find.text('Depression'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Depression'));
        await tester.pumpAndSettle();
        expect(tester.widget<PointChart>(find.byType(PointChart)).points, hasLength(5));
        expect(find.textContaining('von\u00a027'), findsNothing);
        await tester.ensureVisible(find.text('Punkte zeigen'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Punkte zeigen'));
        await tester.pumpAndSettle();
        expect(find.textContaining('von\u00a027', skipOffstage: false), findsNWidgets(5));
        expect(find.textContaining('11\u00a0von\u00a027', skipOffstage: false), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('nur der fällige ist dran und lässt sich gleich ausfüllen, nach dem Ausfüllen keiner', (tester) async {
      final there = (await tester.runAsync(forms))!;
      Future<void> show(int times) async {
        await tester.runAsync(() => filled(times));
        await tester.pumpWidget(app(BoegenScreen(key: UniqueKey(), db: db, boegen: () async => there)));
        for (var i = 0; i < 20 && find.text('Depression').evaluate().isEmpty; i++) {
          await settle(tester);
        }
      }

      await show(0);
      expect(find.text('Heute dran: Depression'), findsOneWidget);
      expect(find.text('Angst'), findsOneWidget);
      expect(
        tester
            .widgetList<Text>(find.descendant(of: find.byType(FilledButton), matching: find.byType(Text)))
            .single
            .semanticsLabel,
        'Depression ausfüllen',
      );

      // höchstens einer je App-Tag, wie auf Heute und der Kachel
      await show(1);
      expect(find.text('Heute ist keiner dran'), findsOneWidget);
      expect(find.textContaining('Zuletzt am'), findsNWidgets(1));
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('steht nicht mehr im Verlauf, auch ausgefüllt und ohne beiliegenden Bogen nicht', (tester) async {
      await tester.runAsync(() => filled(2));
      await tester.pumpWidget(app(HistoryScreen(db: db)));
      await settle(tester);
      expect(find.textContaining('Abend-Check'), findsOneWidget);
      expect(find.text('Therapie'), findsNothing);
      expect(find.textContaining('Depression'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('bis geladen ist, steht nichts von „Aus“ oder „0 gewählt“ da', (tester) async {
      final there = (await tester.runAsync(forms))!;
      await tester.runAsync(() => filled(0));
      final slow = Completer<List<Bogen>>();
      await tester.pumpWidget(app(BoegenScreen(db: db, boegen: () => slow.future)));
      await settle(tester);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.textContaining('Aus'), findsNothing);
      expect(find.textContaining('gewählt'), findsNothing);
      slow.complete(there);
      for (var i = 0; i < 20 && find.text('Depression').evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(find.text('Heute dran: Depression'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
    });

    testWidgets('aus: der Schalter steht da und wählt beim ersten Mal den Kern vor', (tester) async {
      final there = (await tester.runAsync(forms))!;
      await tester.pumpWidget(app(BoegenScreen(db: db, boegen: () async => there)));
      await settle(tester);
      expect(find.byType(PointChart), findsNothing);
      expect(find.text('Ausfüllen'), findsNothing);
      await tester.tap(find.byType(SwitchListTile));
      await settle(tester);
      await settle(tester);
      final prefs = (await tester.runAsync(db.prefs))!;
      expect(prefs.questionnairesOn, isTrue);
      expect(pickedBoegen(prefs), ['who5', 'phq9', 'gad7']);
      await settle(tester);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.text('Wohlbefinden'), findsOneWidget);
    });

    testWidgets('„Auswahl und Diagnosen“ ändert, was auf der Seite steht', (tester) async {
      final there = (await tester.runAsync(forms))!;
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["phq9"]'))),
      );
      await tester.pumpWidget(app(BoegenScreen(db: db, boegen: () async => there)));
      await settle(tester);
      await settle(tester);
      expect(find.text('Depression'), findsOneWidget);
      await tester.ensureVisible(find.text('Auswahl und Diagnosen'));
      await tester.tap(find.text('Auswahl und Diagnosen'));
      await settle(tester);
      await settle(tester);
      await tester.ensureVisible(find.text('Depression (PHQ-9)'));
      await tester.tap(find.text('Depression (PHQ-9)'));
      await settle(tester);
      await tester.pageBack();
      await settle(tester);
      await settle(tester);
      expect(find.text('Depression'), findsNothing);
      expect(find.text('Kein Fragebogen gewählt. Das geht unter „Auswahl und Diagnosen“.'), findsOneWidget);
    });
  });

  testWidgets('bei 200 % Schrift laufen Bogen und Hilfe-Seite nicht über, Antworten ab 48 hoch', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.75;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final short = (await tester.runAsync(forms))!.singleWhere((b) => b.id == 'phq9');
    // so lang wie die längste Frage und Antwort in einem echten Bogen
    String long(String start, int length) => start.padRight(length, ' und noch ein paar Wörter').substring(0, length);
    final file = jsonDecode(short.json) as Map<String, dynamic>;
    final phq9 = Bogen.parse(
      jsonEncode({
        ...file,
        'items': [
          for (final i in (file['items'] as List).cast<Map<String, dynamic>>())
            {...i, 'text': long(i['text'] as String, 200)},
        ],
        'options': [
          for (final o in (file['options'] as List).cast<Map<String, dynamic>>())
            {...o, 'label': long(o['label'] as String, 32)},
        ],
      }),
    );
    await tester.pumpWidget(app(QuestionnaireScreen(db: db, bogen: phq9)));
    await tester.tap(find.text('Anfangen'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 9; i++) {
      final answer = find.text(phq9.options[1].text, skipOffstage: false);
      for (var n = 0; n < 10 && answer.evaluate().isEmpty; n++) {
        await tester.drag(find.byType(ListView), const Offset(0, -200));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(answer);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.ancestor(of: answer, matching: find.byType(InkWell))).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(answer);
      await tester.pump(const Duration(milliseconds: 250));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Weiter zum Fragebogen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
