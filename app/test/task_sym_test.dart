import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/task_sym.dart';
import 'package:schritt/features/tasks/templates.dart';
import 'package:schritt/features/today/onboarding.dart';
import 'package:schritt/features/today/player.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

const _templateSyms = {
  'Wäsche waschen': Sym.washer,
  'Spülen': Sym.dishes,
  'Müll rausbringen': Sym.bin,
  'Lüften': Sym.window,
  'Bett machen': Sym.bed,
  'Bad putzen': Sym.toilet,
  'Küche wischen': Sym.spray,
  'Staubsaugen': Sym.vacuum,
  'Bettwäsche wechseln': Sym.bed,
  'Kühlschrank durchsehen': Sym.fridge,
  'Pflanzen gießen': Sym.plant,
  'Tier füttern': Sym.bowl,
  'Katzenklo': Sym.cat,
  'Wassernapf': Sym.bowl,
  'Einkaufen': Sym.cart,
  'Kochen': Sym.pot,
  'Etwas essen': Sym.cutlery,
  'Wasser trinken': Sym.glass,
  'Duschen': Sym.shower,
  'Zähne putzen': Sym.toothbrush,
  'Medikamente nehmen': Sym.pill,
  '10 Minuten rausgehen': Sym.shoe,
  'Jemanden anrufen': Sym.phone,
  'Arzttermin machen': Sym.doctor,
  'Post öffnen': Sym.letter,
};

void main() {
  void maps(Map<String, Sym?> expected) {
    for (final MapEntry(key: title, value: sym) in expected.entries) {
      expect(taskSym(title), sym, reason: title);
    }
  }

  group('Titel zu Symbol', () {
    test('jede Vorlage hat ihr Symbol', () {
      final titles = [
        for (final g in parseTemplates(File('assets/templates/de.json').readAsStringSync()))
          for (final t in g.templates) t.title,
      ];
      expect(titles.toSet(), _templateSyms.keys.toSet());
      maps(_templateSyms);
    });

    test('gängige eigene Aufgaben', () {
      maps({
        'Haare waschen': Sym.comb,
        'Friseurtermin': Sym.comb,
        'Rasieren': Sym.razor,
        'Zimmer aufräumen': Sym.broom,
        'Rechnung bezahlen': Sym.bill,
        'Miete überweisen': Sym.bill,
        'Sport': Sym.dumbbell,
        'Lernen': Sym.book,
        'Lesen': Sym.book,
        'Paket abholen': Sym.parcel,
        'Fenster putzen': Sym.window,
        'Backofen': Sym.spray,
        'Hände waschen': Sym.shower,
        'E-Mails beantworten': Sym.letter,
        'Spazieren gehen': Sym.shoe,
        'Antrag ausfüllen': Sym.form,
      });
    });

    test('Wortformen, Umlaute, Groß und Klein', () {
      maps({
        'Waschmaschine anstellen': Sym.washer,
        'Zähneputzen': Sym.toothbrush,
        'ZÄHNE PUTZEN': Sym.toothbrush,
        'zaehne putzen': Sym.toothbrush,
        // zerlegte Umlaute, wie manche Tastaturen und Kopien sie liefern
        'Za\u0308hne putzen': Sym.toothbrush,
        'Waesche aufhängen': Sym.washer,
        'Müllbeutel wechseln': Sym.bin,
        'Pflanzen giessen': Sym.plant,
        'Briefe öffnen': Sym.letter,
        'Staub saugen': Sym.vacuum,
        'Wocheneinkauf': Sym.cart,
        'Abendspaziergang': Sym.shoe,
        '  Kochen!': Sym.pot,
        'Tabletten (abends)': Sym.pill,
        'Gelben Sack rausstellen': Sym.bin,
        'Psychotherapeutin anrufen': Sym.doctor,
      });
    });

    test('kein Treffer mitten in fremden Wörtern', () {
      maps({
        'Posten sortieren': null,
        'Badminton spielen': null,
        'Betteln': null,
        'Vergessen': null,
        'Urlaub buchen': null,
        'Transport klären': null,
        'Tablet laden': null,
        'Auf Facebook posten': null,
        'Bettina schreiben': null,
        'Kindergarten': null,
        'Verkaufen': null,
        'Hundert Euro abheben': null,
      });
      expect(taskSym('Kompost umsetzen'), isNot(Sym.letter));
      expect(taskSym('Schwarztee trinken'), Sym.glass);
      expect(taskSym('Löwenzahn gießen'), Sym.plant);
      expect(taskSym('Blumenkohl kochen'), Sym.pot);
    });

    test('bei mehreren Treffern gewinnt die Sache, um die es geht', () {
      maps({
        'Bettwäsche waschen': Sym.bed,
        // der Arzt macht die Aufgabe aus, das Telefon ist nur der Weg dahin
        'Arzt anrufen': Sym.doctor,
        'Zahnarzt': Sym.doctor,
        'Zahnarzt anrufen': Sym.doctor,
        'Arztrechnung bezahlen': Sym.bill,
        'Zahnbürste kaufen': Sym.cart,
        'Katzenfutter kaufen': Sym.cart,
        'Paket zur Post bringen': Sym.parcel,
        'Mit dem Hund rausgehen': Sym.shoe,
        'Katze füttern': Sym.cat,
        'Essen kochen': Sym.pot,
        'Nach dem Essen Zähne putzen': Sym.toothbrush,
        'Vor dem Schlafen lesen': Sym.book,
        'Nach dem Sport duschen': Sym.shower,
        'Dusche putzen': Sym.shower,
        'Badewanne putzen': Sym.shower,
        'Waschbecken putzen': Sym.spray,
        'Toilette putzen': Sym.toilet,
        'Waschbecken und Toilette putzen': Sym.toilet,
        'Küche aufräumen': Sym.broom,
        'Kühlschrank putzen': Sym.fridge,
        'Schuhe putzen': Sym.shoe,
        'Auto waschen': Sym.spray,
        'Geschirr wegräumen': Sym.dishes,
        'Waschmaschine laufen lassen': Sym.washer,
        'Müll raus': Sym.bin,
        'E-Mails lesen': Sym.letter,
      });
    });

    test('eine Tätigkeit allein reicht nicht, wenn die Sache nicht passt', () {
      maps({
        'Raus aus dem Bett': Sym.bed,
        'Um 8 aus dem Bett raus': Sym.bed,
        'Wäsche aus der Maschine raus': Sym.washer,
        'Fleisch aus dem Gefrierfach raus': Sym.fridge,
        'Stühle raus': null,
        'Raus': Sym.shoe,
        'Kurz raus': Sym.shoe,
        '10 Minuten raus': Sym.shoe,
        'Raus in den Wald': Sym.shoe,
        'Drucker zum Laufen bringen': null,
        'Laufen': Sym.shoe,
        'Obst waschen': null,
        'Gemüse waschen': null,
        'Fahrrad waschen': Sym.spray,
        'Auto von Papa waschen': Sym.spray,
        'Handtücher waschen': Sym.washer,
        'Dunkle Sachen waschen': Sym.washer,
        'Autogenes Training': null,
        'Skills-Training': null,
        'Skills trainieren': null,
        'Training': Sym.dumbbell,
        'Zum Training': Sym.dumbbell,
        'Heißes Bad': Sym.shower,
        'Bad einlassen': Sym.shower,
        'Fahrt nach Bad Tölz': null,
        'Bad wischen': Sym.toilet,
        'Nase putzen': null,
        'Gemüse putzen': null,
        'Brille putzen': Sym.spray,
        'Zahlen üben': null,
        'Strom zahlen': Sym.bill,
        'Sauerteig füttern': null,
      });
    });

    test('was gelassen werden soll, bekommt kein Symbol', () {
      maps({
        'Kein Handy im Bett': null,
        'Kein Alkohol trinken': null,
        'Weniger trinken': null,
        'Nicht im Bett arbeiten': null,
        'Tabletten nicht vergessen': Sym.pill,
      });
    });

    test('Therapie hat dasselbe Symbol wie ihre Kachel', () {
      maps({
        'Therapie': Sym.therapy,
        'Therapiestunde vorbereiten': Sym.therapy,
        'Verhaltenstherapie': Sym.therapy,
        'Gruppentherapie': Sym.therapy,
        'Physiotherapie': Sym.doctor,
      });
    });

    test('ohne Treffer bleibt es beim Bereich', () {
      maps({'Festplatte sortieren': null, 'Aufgabe 1': null, 'Oma besuchen': null, '': null});
    });
  });

  test('Symbol hält auf jeder Kachel 3:1, der helle Ton im Symbol auch', () {
    double ratio(Color a, Color b) {
      final (la, lb) = (a.computeLuminance(), b.computeLuminance());
      return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
    }

    for (final MapEntry(key: area, value: tile) in areaColors.entries) {
      expect(ratio(onCover, tile), greaterThanOrEqualTo(3), reason: '$area');
    }
    expect(ratio(onCover, Colors.white), greaterThanOrEqualTo(3));
  });

  group('auf dem Bildschirm', () {
    late AppDb db;

    setUpAll(() async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      tzdata.initializeTimeZones();
      await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    });
    setUp(() => db = AppDb(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    Sym symIn(WidgetTester tester, Finder row) =>
        tester.widget<Symbol>(find.descendant(of: row, matching: find.byType(Symbol))).sym;

    testWidgets('Heute, Als Nächstes und Aufgaben zeigen dasselbe Symbol', (tester) async {
      tester.view.physicalSize = const Size(1080, 3600);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      const planned = [
        ('Zähne putzen', Area.koerper, Sym.toothbrush),
        ('Wäsche waschen', Area.haushalt, Sym.washer),
        ('Oma besuchen', Area.kontakt, Sym.people),
        ('Festplatte sortieren', Area.sonstiges, Sym.dots),
      ];
      final day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
        await db.setGoal(1, day);
        for (final (title, area, _) in planned) {
          await db.saveTask(
            TasksCompanion(
              title: Value(title),
              area: Value(area),
              repeatKind: const Value(RepeatKind.daily),
              startDay: Value(day),
            ),
            [],
          );
        }
      });
      final cal = FakeCalendars();
      final notifier = FakeNotifier();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Shell(
            db: db,
            notifier: notifier,
            calendars: cal,
            unlocker: FakeUnlocker(),
            replanner: Replanner(
              db,
              notifier,
              cal,
              waker: FakeWaker(),
              vision: FakeVision(),
              dir: Directory.systemTemp,
            ),
            now: () => berlin(day, 7),
            boegen: () async => const [],
          ),
        ),
      );
      await settle(tester);

      Finder rowIn(Type page, String title) =>
          find.descendant(of: find.byType(page), matching: find.widgetWithText(TrackRow, title));

      for (final (title, _, sym) in planned) {
        expect(symIn(tester, rowIn(TodayScreen, title)), sym, reason: title);
      }
      final next = tester.widget<MiniPlayer>(find.byType(MiniPlayer)).next!.task.title;
      expect(
        symIn(tester, find.descendant(of: find.byType(MiniPlayer), matching: find.byType(AreaCover))),
        planned.firstWhere((t) => t.$1 == next).$3,
      );

      await tester.tap(find.descendant(of: find.byType(SectionBar), matching: find.text('Aufgaben')));
      await settle(tester);
      for (final (title, _, sym) in planned) {
        expect(symIn(tester, rowIn(AllTasksScreen, title)), sym, reason: title);
      }
    });

    testWidgets('Einrichten zeigt dieselben Symbole', (tester) async {
      tester.view.physicalSize = const Size(1080, 3600);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Onboarding(db: db),
        ),
      );
      await settle(tester);
      final rows = tester.widgetList<TrackRow>(find.byType(TrackRow)).toList();
      expect(rows, hasLength(6));
      for (final row in rows) {
        expect(symIn(tester, find.widgetWithText(TrackRow, row.title)), _templateSyms[row.title], reason: row.title);
      }
    });
  });
}
