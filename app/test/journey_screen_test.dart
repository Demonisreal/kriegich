import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/features/journey/journey_screen.dart';
import 'package:schritt/features/journey/journey_sheet.dart' show alsoInTrips;
import 'package:schritt/features/journey/journeys_screen.dart';
import 'package:schritt/features/journey/med_pack_card.dart';
import 'package:schritt/features/journey/packing.dart';
import 'package:schritt/features/shell/section_page.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/shell/tick_list.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/today/today.dart' show daysBefore, loadToday;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(journeyOn: Value(true)));
    await db.savePrefs(
      SettingsCompanion(timeZone: Value(noonZone()), onboarded: const Value(true), notifyAsked: const Value(true)),
    );
    today = await db.today();
    await db.setGoal(1, today);
    await db.setMedsOn(true, daysBefore(today, 40));
  });
  tearDown(() => db.close());

  String day(int ahead) => daysBefore(today, -ahead);

  Future<String> med(String name, {double? count, List<int> slots = const [480], bool asNeeded = false}) => db.saveMed(
    MedsCompanion(
      name: Value(name),
      dose: const Value('50 mg'),
      perIntake: const Value(1),
      startDay: Value(today),
      asNeeded: Value(asNeeded),
    ),
    slots,
    count: count,
  );

  Future<Journey> trip({String place = 'Hamburg', int from = 6, int to = 11, bool lists = false}) async {
    await db.addJourney(JourneysCompanion(place: Value(place), startDay: Value(day(from)), endDay: Value(day(to))));
    final j = (await db.liveJourneys()).firstWhere((j) => j.place == place);
    if (lists) {
      await db.acceptTicks(j.id, TickPart.packing, const [
        (name: 'Unterwäsche', count: 7, group: 'Kleidung', done: false, cloth: null),
        (name: 'Zahnbürste', count: null, group: 'Bad', done: false, cloth: null),
        (name: 'Ausweis', count: null, group: 'Papiere', done: false, cloth: null),
      ]);
      await db.acceptTicks(j.id, TickPart.leaving, leaveProposal());
    }
    return (await db.journey(j.id))!;
  }

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    ThemeMode look = ThemeMode.light,
    double scale = 1,
    Size size = const Size(360, 3600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: look,
          debugShowCheckedModeBanner: false,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: true),
            child: child!,
          ),
          home: page,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pumpAndSettle();
    await tester.tap(what);
    await settle(tester);
  }

  Future<void> full() =>
      db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON journeys BEGIN SELECT RAISE(ABORT, 'voll'); END");
  Future<void> space() => db.customStatement('DROP TRIGGER voll');

  Finder sentence(String text) => find.text(text.replaceAll(' Stück', '\u00a0Stück'));

  testWidgets('Seite: Medikamente zuerst, dann Packliste, dann der Aufbruch', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 10);
      final stopped = await med('Mittel B');
      await db.stopMed(stopped);
      await med('Mittel C', asNeeded: true, slots: const []);
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(
      sentence('Mittel A: 8 Stück einpacken. Laut Zählung sind bis dahin noch 4 da, es fehlen 4.'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Gerechnet mit dem, was heute eingetragen ist: 1\u00a0Stück zu 50 mg, einmal am Tag. Dazu 2\u00a0Tage Reserve.',
      ),
      findsOneWidget,
    );
    expect(find.text('Mittel C ist bei Bedarf eingetragen.'), findsOneWidget);
    expect(find.text('Abgesetzt oder pausiert: Mittel B. Dafür rechne ich nichts.'), findsOneWidget);
    expect(find.text('Rezept holen'), findsOneWidget);
    expect(find.text('Eigene Stückzahl'), findsNWidgets(2));
    double top(Finder f) => tester.getTopLeft(f.first).dy;
    expect(top(find.text('Packliste')), greaterThan(top(find.textContaining('Mittel C'))));
    expect(top(find.text('Es fehlen noch Tabletten.')), greaterThan(top(find.text('Packliste'))));
    expect(top(find.text('Bevor du gehst')), greaterThan(top(find.text('Das wäre mein Vorschlag'))));
    // die feste Zeile nennt keinen Namen und lässt sich nicht löschen
    expect(find.widgetWithText(TickRow, 'Medikamente'), findsOneWidget);
    expect(find.byTooltip('Medikamente von der Liste nehmen'), findsNothing);
    await takePicture(tester, 'reise-hell');
  });

  testWidgets('Vorschlag übernehmen, abhaken, Doppeltipp, zurück', (tester) async {
    final j = (await tester.runAsync(trip))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(find.text('Übernehmen'), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, 'Übernehmen'), findsOneWidget);
    await tap(tester, find.text('Übernehmen').first);
    expect(find.widgetWithText(FilledButton, 'Übernehmen'), findsOneWidget);
    expect(find.text('Unterwäsche, 7'), findsOneWidget);
    expect(find.text('Übernommen'), findsOneWidget);
    final box = find.bySemanticsLabel('Unterwäsche, 7 abhaken');
    await tester.ensureVisible(box);
    await tester.tap(box);
    await tester.tap(box);
    await settle(tester);
    final list = tickList((await tester.runAsync(() => db.journey(j.id)))!.packing);
    expect(list.first.done, isTrue);
    expect(find.bySemanticsLabel('Unterwäsche, 7, abgehakt. Zurücknehmen'), findsOneWidget);
  });

  testWidgets('wegwischen, zurückholen; lässt es sich nicht speichern, steht die Zeile wieder da', (tester) async {
    final j = (await tester.runAsync(() => trip(lists: true)))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tester.drag(find.text('Zahnbürste'), const Offset(500, 0));
    await tester.pumpAndSettle();
    await settle(tester);
    expect(find.text('Zahnbürste'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Zahnbürste'), findsOneWidget);

    await tester.runAsync(full);
    await tap(tester, find.byTooltip('Ausweis von der Liste nehmen'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Ausweis'), findsOneWidget);
    await tester.runAsync(space);
    await tester.pump(const Duration(seconds: 1));
    await tap(tester, find.bySemanticsLabel('Ausweis abhaken'));
    expect(find.bySemanticsLabel('Ausweis, abgehakt. Zurücknehmen'), findsOneWidget);
  });

  testWidgets('alles abgehakt, aber es fehlen Tabletten: der Satz bleibt über der Liste', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 3);
      final j = await trip(lists: true);
      for (final t in tickList(j.packing)) {
        await db.tick(j.id, TickPart.packing, t.name, done: true);
      }
      await db.packMeds(j.id, done: true);
      return j;
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(find.bySemanticsLabel(RegExp(r'^(Medikamente|Unterwäsche|Zahnbürste|Ausweis).* abhaken$')), findsNothing);
    expect(find.text('Es fehlen noch Tabletten.'), findsOneWidget);
    expect(find.textContaining('Schon bis zur Abreise fehlen 3, für die Reise 8.'), findsOneWidget);
  });

  testWidgets('dazuschreiben: Vorschlag in seine Gruppe, Eigenes unter Sonstiges, Doppeltes nicht', (tester) async {
    final j = (await tester.runAsync(() => trip(lists: true)))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tap(tester, find.text('Etwas dazuschreiben').first);
    await tap(tester, find.widgetWithText(MarkedChip, 'Powerbank'));
    await tester.enterText(find.byType(TextField), 'Geige');
    await tester.pump();
    await tap(tester, find.text('Anlegen'));
    final list = tickList((await tester.runAsync(() => db.journey(j.id)))!.packing);
    expect([for (final t in list.skip(3)) (t.name, t.group)], [('Powerbank', 'Technik'), ('Geige', 'Sonstiges')]);
    await tap(tester, find.text('Etwas dazuschreiben').first);
    await tester.enterText(find.byType(TextField), 'geige');
    await tester.pump();
    await tap(tester, find.text('Anlegen'));
    expect(find.text('geige steht schon auf der Liste.'), findsOneWidget);
  });

  testWidgets('eigene Stückzahl: Feld leer, nur ganze Zahlen, bleibt bei einem Fehler offen, geht zurück', (
    tester,
  ) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 40);
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tap(tester, find.text('Eigene Stückzahl'));
    final field = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    for (final typed in ['', '2,5', '-3', 'viele']) {
      await tester.enterText(field, typed);
      await tap(tester, find.text('Speichern'));
      expect(find.text('Schreib eine ganze Zahl.'), findsOneWidget, reason: typed);
    }
    await tester.enterText(field, '12');
    await tester.runAsync(full);
    await tap(tester, find.text('Speichern'));
    expect(find.text(notSaved), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, '12');
    await tester.runAsync(space);
    await tap(tester, find.text('Speichern'));
    expect(
      sentence('Mittel A: 12 Stück einpacken, deine Zahl. Gerechnet sind es 8. Laut Zählung reicht es.'),
      findsOneWidget,
    );
    await tap(tester, find.text('Rückgängig'));
    expect(sentence('Mittel A: 8 Stück einpacken. Laut Zählung reicht es.'), findsOneWidget);

    await tester.runAsync(() async => db.setOwnPieces(j.id, (await db.liveMeds()).single.id, 12));
    await settle(tester);
    await tap(tester, find.text('Eigene Stückzahl'));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tap(tester, find.text('Ohne eigene Zahl'));
    expect(sentence('Mittel A: 8 Stück einpacken. Laut Zählung reicht es.'), findsOneWidget);
  });

  testWidgets('nicht gezählt: zählen, dann reicht es, und zurück', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A');
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(sentence('Mittel A: 8 Stück einpacken. Wie viele noch da sind, hast du nicht eingetragen.'), findsOneWidget);
    await tap(tester, find.text('Zählen'));
    await tester.enterText(find.byType(TextField).last, '30');
    await tester.pump();
    await tap(tester, find.text('Speichern'));
    expect(sentence('Mittel A: 8 Stück einpacken. Laut Zählung reicht es.'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Zählen'), findsOneWidget);
  });

  testWidgets('Rezept holen: eine Aufgabe, auch bei zwei Tipps, danach steht dort „Zählen“', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 3);
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tester.ensureVisible(find.text('Rezept holen'));
    await tester.tap(find.text('Rezept holen'));
    await tester.tap(find.text('Rezept holen'));
    await settle(tester);
    final tasks = (await tester.runAsync(() => db.select(db.tasks).get()))!;
    expect(
      [for (final t in tasks) (t.title, t.area, t.startDay, t.reminderLevel)],
      [('Rezept holen: Mittel A', Area.koerper, today, Reminder.off)],
    );
    // die Meldung selbst nennt kein Mittel
    expect(find.text('Angelegt: Rezept holen'), findsOneWidget);
    expect(find.text('Zählen'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Rezept holen'), findsNothing);
    final row = (await tester.runAsync(() => loadToday(db, today)))!;
    expect(row.titles, contains('Rezept holen: Mittel A'));
  });

  testWidgets('ohne Einnahmezeit, Bereich aus, nichts eingetragen', (tester) async {
    final j = (await tester.runAsync(trip))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(find.text('In Kriegich stehen keine Medikamente.'), findsOneWidget);
    expect(find.widgetWithText(TickRow, 'Medikamente'), findsNothing);

    await tester.runAsync(() => med('Mittel A', slots: const []));
    await settle(tester);
    expect(find.text('Mittel A: Es steht keine Einnahmezeit da, deshalb kann ich nichts ausrechnen.'), findsOneWidget);
    expect(find.text('Eintragen'), findsOneWidget);
    expect(find.byType(CountStepper), findsNothing);

    await tester.runAsync(() => db.setMedsOn(false, today));
    await settle(tester);
    expect(find.text('Der Bereich Medikamente ist aus, deshalb rechne ich hier nichts.'), findsOneWidget);
    expect(find.byType(MedPackCard), findsNothing);
    expect(find.text('Bereiche öffnen'), findsOneWidget);
    expect(find.widgetWithText(TickRow, 'Medikamente'), findsOneWidget);
  });

  testWidgets('Bereich aus: auch ein abgesetztes Mittel steht nicht mit Namen da', (tester) async {
    final j = (await tester.runAsync(() async {
      await db.stopMed(await med('Mittel B'));
      await db.setMedsOn(false, today);
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(find.textContaining('Mittel B'), findsNothing);
    expect(find.text('Der Bereich Medikamente ist aus, deshalb rechne ich hier nichts.'), findsOneWidget);
  });

  testWidgets('eigene Zahl zu klein: die Karte ist hervorgehoben', (tester) async {
    final j = (await tester.runAsync(() async {
      final m = await med('Mittel A', count: 40);
      final j = await trip();
      await db.setOwnPieces(j.id, m, 3);
      return j;
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(sentence('Mittel A: 8 Stück einpacken. Deine Zahl ist kleiner: 3. Laut Zählung reicht es.'), findsOneWidget);
    bool due() => tester.widget<Panel>(find.descendant(of: find.byType(MedPackCard), matching: find.byType(Panel))).due;
    expect(due(), isTrue);
    await tester.runAsync(() async => db.setOwnPieces(j.id, (await db.liveMeds()).single.id, 12));
    await settle(tester);
    expect(due(), isFalse);
  });

  testWidgets('andere Dosis, während die Seite offen ist: Zahl und Haken ziehen nach', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 60);
      final j = await trip();
      await db.packMeds(j.id, done: true);
      return j;
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(find.bySemanticsLabel('Medikamente, abgehakt. Zurücknehmen'), findsOneWidget);
    await tester.runAsync(() async {
      final m = (await db.liveMeds()).single;
      await db.saveMed(MedsCompanion(id: Value(m.id), perIntake: const Value(2)), const [480], doseFrom: today);
    });
    await settle(tester);
    expect(find.textContaining('16\u00a0Stück einpacken.'), findsOneWidget);
    await tap(tester, find.bySemanticsLabel('Medikamente abhaken'));
    expect(find.bySemanticsLabel('Medikamente, abgehakt. Zurücknehmen'), findsOneWidget);
  });

  testWidgets('bei Bedarf fehlt etwas zur eigenen Zahl: „Zählen“ steht da, „Rezept holen“ nicht', (tester) async {
    final j = (await tester.runAsync(() async {
      final m = await med('Mittel A', count: 2, asNeeded: true, slots: const []);
      final j = await trip();
      await db.setOwnPieces(j.id, m, 5);
      return j;
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    expect(find.textContaining('es fehlen 3.'), findsOneWidget);
    expect(find.text('Zählen'), findsOneWidget);
    expect(find.text('Rezept holen'), findsNothing);
  });

  testWidgets('neu laden scheitert: der alte Stand bleibt, aber nicht ohne Hinweis', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 40);
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tester.runAsync(() async {
      await db.customStatement('UPDATE journeys SET spare_days = -1');
      await med('Mittel B');
    });
    await settle(tester);
    expect(find.textContaining('Mittel A:'), findsOneWidget);
    expect(find.text('Noch mal versuchen'), findsOneWidget);
    await tester.runAsync(() => db.customStatement('UPDATE journeys SET spare_days = 2'));
    await tap(tester, find.text('Noch mal versuchen'));
    expect(find.textContaining('Mittel B:'), findsOneWidget);
    expect(find.text('Noch mal versuchen'), findsNothing);
  });

  testWidgets('daneben getippt, während gespeichert wird: „Rückgängig“ ist trotzdem da', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A');
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    for (final (button, typed, said) in [
      ('Zählen', '30', 'Gezählt: Mittel A'),
      ('Eigene Stückzahl', '12', 'Eigene Zahl für Mittel A: 12'),
    ]) {
      await tap(tester, find.text(button));
      await tester.enterText(find.byType(TextField).last, typed);
      await tester.pump();
      final slow = Completer<void>();
      unawaited(db.transaction(() => slow.future));
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      slow.complete();
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(said), findsOneWidget);
      expect(find.text('Rückgängig'), findsOneWidget);
    }
  });

  testWidgets('die Tastatur soll Ziel und Packliste nicht lernen', (tester) async {
    final j = (await tester.runAsync(() => trip(lists: true)))!;
    bool learns() => tester.widget<TextField>(find.byType(TextField).first).enableIMEPersonalizedLearning;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tap(tester, find.text('Etwas dazuschreiben').first);
    expect(learns(), isFalse);
    await show(tester, JourneysScreen(db: db));
    expect(find.bySemanticsLabel('Reise planen'), findsOneWidget);
    await tap(tester, find.text('Reise'));
    expect(learns(), isFalse);
  });

  testWidgets('Reserve ändert die Zahl', (tester) async {
    final j = (await tester.runAsync(() async {
      await med('Mittel A', count: 40);
      return trip();
    }))!;
    await show(tester, JourneyScreen(db: db, id: j.id));
    await tap(tester, find.byTooltip('Mehr Reserve'));
    expect(find.textContaining('9\u00a0Stück einpacken.'), findsOneWidget);
    expect(find.textContaining('Dazu 3\u00a0Tage Reserve.'), findsOneWidget);
    // zwei schnelle Tipps, bevor neu geladen ist
    await tester.tap(find.byTooltip('Mehr Reserve'));
    await tester.tap(find.byTooltip('Mehr Reserve'));
    await settle(tester);
    expect(find.textContaining('Dazu 5\u00a0Tage Reserve.'), findsOneWidget);
  });

  testWidgets('gelöscht: die Seite geht zu, „Rückgängig“ holt die Reise zurück', (tester) async {
    await tester.runAsync(trip);
    await show(tester, JourneysScreen(db: db));
    await tap(tester, find.text('Hamburg'));
    expect(find.byType(JourneyScreen), findsOneWidget);
    await tap(tester, find.text('Reise löschen'));
    await settle(tester);
    expect(find.byType(JourneyScreen), findsNothing);
    expect(find.text('Noch keine Reise. Trag Ziel und Tage ein, den Rest schlage ich vor.'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Hamburg'), findsOneWidget);
  });

  Future<void> pick(WidgetTester tester, String button, int ahead) async {
    await tap(tester, find.textContaining(RegExp('^$button')).last);
    final wanted = DateTime.parse(day(ahead));
    await tester.tap(find.byIcon(Icons.edit_outlined).last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).last,
      '${wanted.month.toString().padLeft(2, '0')}/${wanted.day.toString().padLeft(2, '0')}/${wanted.year}',
    );
    await tester.tap(find.text('OK'));
    await settle(tester);
  }

  testWidgets('anlegen: Pflicht sind nur die Tage, falsche Tage sagt das Blatt', (tester) async {
    await show(tester, JourneysScreen(db: db), size: const Size(360, 1400));
    expect(find.text('Nichts geplant'), findsOneWidget);
    await tap(tester, find.text('Reise'));
    FilledButton save() =>
        tester.widget(find.ancestor(of: find.text('Speichern'), matching: find.byType(FilledButton)));
    expect(save().onPressed, isNull);
    await pick(tester, 'Von', 5);
    await pick(tester, 'Bis', 3);
    expect(find.text('Die Rückreise liegt vor der Abreise.'), findsOneWidget);
    expect(save().onPressed, isNull);
    await pick(tester, 'Von', -5);
    await pick(tester, 'Bis', -3);
    expect(find.text('Die Reise ist schon vorbei.'), findsOneWidget);
    await pick(tester, 'Bis', 3);
    await tap(tester, find.text('Meer'));
    await tap(tester, find.text('Warm'));
    await takePicture(tester, 'reise-blatt');

    await tester.runAsync(
      () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON journeys BEGIN SELECT RAISE(ABORT, 'voll'); END"),
    );
    await tap(tester, find.text('Speichern'));
    expect(find.text(notSaved), findsOneWidget);
    await tester.runAsync(space);
    await tap(tester, find.text('Speichern'));
    final j = (await tester.runAsync(db.liveJourneys))!.single;
    expect(
      (j.place, j.startDay, j.endDay, j.feel, j.rain, j.leaveMin),
      ('Meer', day(-5), day(3), Feel.warm, null, null),
    );
    expect(find.text('Angelegt: Meer'), findsOneWidget);
  });

  testWidgets('ist „Losgehen“ aus, verspricht das Blatt keine Meldung', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(tripsOn: Value(false))));
    await show(tester, JourneysScreen(db: db), size: const Size(360, 1400));
    await tap(tester, find.text('Reise'));
    await tap(tester, find.text('Uhrzeit wählen'));
    await tap(tester, find.text('OK'));
    expect(find.text(alsoInTrips), findsNothing);
    expect(find.text('„Losgehen“ ist aus, es kommt keine Meldung.'), findsOneWidget);
  });

  testWidgets('mit Uhrzeit sagt das Blatt, wo die Abfahrt noch steht', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(tripsOn: Value(true))));
    await show(tester, JourneysScreen(db: db), size: const Size(360, 1400));
    await tap(tester, find.text('Reise'));
    await pick(tester, 'Von', 5);
    await pick(tester, 'Bis', 7);
    expect(find.text(alsoInTrips), findsNothing);
    await tap(tester, find.text('Uhrzeit wählen'));
    await tap(tester, find.text('OK'));
    expect(find.text(alsoInTrips), findsOneWidget);
    await takePicture(tester, 'reise-blatt-uhrzeit');
    await tap(tester, find.text('Speichern'));
    final trip = (await tester.runAsync(() => db.select(db.trips).get()))!.single;
    expect((trip.title, trip.at.hour), ('Reise', 9));
    await tap(tester, find.text('Rückgängig'));
    expect((await tester.runAsync(() => db.select(db.trips).get()))!.single.deletedAt, isNotNull);
  });

  testWidgets('Früher: noch mal so packen nimmt die Liste ohne Haken', (tester) async {
    await tester.runAsync(() async {
      final j = await trip(from: -9, to: -4, lists: true);
      await db.tick(j.id, TickPart.packing, 'Ausweis', done: true);
      await db.tick(j.id, TickPart.packing, 'Unterwäsche', done: true);
    });
    await show(tester, JourneysScreen(db: db), size: const Size(360, 1400));
    await tap(tester, find.text('Früher'));
    expect(
      tester.getSemantics(find.bySemanticsLabel(RegExp('^Hamburg'))),
      isSemantics(isButton: true, hasTapAction: true),
    );
    await tap(tester, find.text('Noch mal so packen'));
    await pick(tester, 'Von', 5);
    await pick(tester, 'Bis', 6);
    await tap(tester, find.text('Speichern'));
    final all = (await tester.runAsync(db.liveJourneys))!;
    final list = tickList(all.last.packing);
    expect((all.length, all.last.place), (2, 'Hamburg'));
    expect(list.every((t) => !t.done), isTrue);
    // zwei Tage statt sechs
    expect(tickText(list.first), 'Unterwäsche, 3');
    expect(tickList(all.last.leaving), hasLength(9));
  });

  testWidgets('Bereich aus: nur der Schalter', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(journeyOn: Value(false))));
    await show(tester, JourneysScreen(db: db), size: const Size(360, 900));
    expect(find.text('Aus'), findsOneWidget);
    expect(find.text('Reise'), findsNothing);
    await tap(tester, find.byType(Switch));
    expect(find.text('Reise'), findsOneWidget);
  });

  for (final (look, scale) in [(ThemeMode.light, 1.0), (ThemeMode.dark, 1.0), (ThemeMode.light, 2.0)]) {
    testWidgets('lange Namen, ${look.name}, Schrift $scale: nichts läuft über, Kontrast und Ziele stimmen', (
      tester,
    ) async {
      final j = (await tester.runAsync(() async {
        await med('Mittel A mit einem ziemlich langen Namen', count: 3);
        await med('Mittel B', count: 100);
        final gone = await med('Mittel C');
        await db.stopMed(gone);
        final j = await trip(place: 'Oberammergau und danach noch weiter', to: 16, lists: true);
        await db.addTick(j.id, TickPart.packing, (
          name: 'Verpackungsverordnungsunterlagen für die Rückfahrt',
          count: null,
          group: packRest,
          done: false,
          cloth: null,
        ));
        await db.tick(j.id, TickPart.packing, 'Ausweis', done: true);
        return j;
      }))!;
      final handle = tester.ensureSemantics();
      await show(
        tester,
        JourneyScreen(db: db, id: j.id),
        look: look,
        scale: scale,
        size: Size(360, scale == 2 ? 7000 : 3600),
      );
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await takePicture(tester, 'reise-${look.name}-$scale');
      await show(
        tester,
        JourneysScreen(db: db),
        look: look,
        scale: scale,
        size: const Size(360, 900),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(Panel), findsOneWidget);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, 'reisen-${look.name}-$scale');
      handle.dispose();
    });
  }
}
