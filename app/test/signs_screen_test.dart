import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/help/plan_screen.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/signs/my_plan_edit.dart';
import 'package:schritt/features/signs/my_plan_screen.dart';
import 'package:schritt/features/signs/notice_row.dart';
import 'package:schritt/features/signs/signs.dart';
import 'package:schritt/features/signs/signs_screen.dart';
import 'package:schritt/features/signs/small_view.dart';
import 'package:schritt/features/today/today.dart' show calmOpenKey, daysBefore, nextDay, weekdayOf;
import 'package:schritt/src/rust/api/signs.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const hintText = 'In den letzten 7 Tagen kamen zwei deiner Zeichen zusammen: mehr Angst und Rückzug.';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(signsOn: Value(true), anxietyOn: Value(true)));
    today = await db.today();
    await db.setGoal(1, daysBefore(today, 60));
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  // übliche Handybreite
  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 3000),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scale == 1 ? null : AndroidScaler(scale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle(tester);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  Future<void> blockWrites(WidgetTester tester, String on, String table) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Future<void> add(PlanStage stage, PlanKind kind, String body, [String? phone]) =>
      db.savePlanItem(stage: stage, kind: kind, body: body, phone: phone);

  Future<void> elevatedOn() => db.saveDiagnose(
    const DiagnosesCompanion(key: Value('bipolar'), label: Value('bipolar'), suspected: Value(false)),
  );

  Future<void> fill() async {
    await add(PlanStage.early, PlanKind.help, 'Kurz rausgehen');
    await add(
      PlanStage.early,
      PlanKind.help,
      'Morgens zuerst das Fenster auf, dann Tee, und alles andere darf bis zum Nachmittag warten',
    );
    await add(PlanStage.early, PlanKind.skip, 'Schlagzeilen lesen');
    await add(PlanStage.early, PlanKind.person, 'Meine Praxis', '0000 1234');
    await add(PlanStage.early, PlanKind.person, 'Ein Freund');
    await db.addOwnSign('Rückzug', ask: true, today: daysBefore(today, 20));
    await db.addOwnSign('Ich grüble viel', ask: false, today: today);
    await db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: daysBefore(today, 20));
    await db.saveSign(kind: SignKind.sleepShort, bound: 330, days: 3, today: daysBefore(today, 20));
  }

  Future<void> fillHigh() async {
    await elevatedOn();
    await add(PlanStage.high, PlanKind.help, 'Feste Schlafenszeit');
    await add(PlanStage.high, PlanKind.skip, 'Große Käufe');
  }

  void numbers() {
    for (final number in ['0800 111 0 111', '0800 111 0 222', '112']) {
      expect(find.text(number), findsOneWidget, reason: number);
    }
  }

  group('Mein Plan', () {
    testWidgets('leer: ein Satz, ein Knopf, darüber „Wenn es akut ist“, unten „Hilfe“', (tester) async {
      await show(tester, MyPlanScreen(db: db));
      expect(find.text('Du hast noch nichts aufgeschrieben. Heute reicht eine Sache.'), findsOneWidget);
      expect(tester.getTopLeft(find.text(planRow)).dy, lessThan(tester.getTopLeft(find.text('Aufschreiben')).dy));
      expect(find.text(highTitle), findsNothing);
      expect(find.text('Hält das länger an, ist deine Praxis die richtige Stelle.'), findsOneWidget);
      await tap(tester, find.text('Hilfe'));
      numbers();
    });

    testWidgets('aus: unter dem Schalter steht der Plan zum Lesen, die Nummer lässt sich antippen', (tester) async {
      await tester.runAsync(() async {
        await fill();
        await fillHigh();
        await db.setSignsOn(false, today: today);
      });
      await show(tester, MyPlanScreen(db: db));
      final order = [
        find.text(planRow),
        find.widgetWithText(SwitchListTile, myPlan),
        find.text(earlyTitle),
        find.text('Kurz rausgehen'),
        find.text(highTitle),
        find.text('Große Käufe'),
        find.text('Rückzug'),
      ];
      final tops = [for (final f in order) tester.getTopLeft(f).dy];
      expect(tops, [...tops]..sort());
      expect(find.bySemanticsLabel(RegExp('^Meine Praxis anrufen')), findsOneWidget);
      // gemessene Zeichen und alles, was der Bereich tut, ruhen
      for (final gone in ['Bearbeiten', 'Zeichen bearbeiten', 'Mehr Angst', '3 Tage', 'Aufschreiben']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      await tap(tester, find.widgetWithText(SwitchListTile, myPlan));
      expect((await tester.runAsync(db.prefs))!.signsOn, isTrue);
      expect(find.text('Zeichen bearbeiten'), findsOneWidget);
    });

    testWidgets('aus und nichts aufgeschrieben: nur „Wenn es akut ist“ und der Schalter', (tester) async {
      await tester.runAsync(() => db.setSignsOn(false, today: today));
      await show(tester, MyPlanScreen(db: db));
      expect(find.text(planRow), findsOneWidget);
      expect(find.widgetWithText(SwitchListTile, myPlan), findsOneWidget);
      expect(find.byType(Heading), findsNothing);
      expect(find.text('Du hast noch nichts aufgeschrieben. Heute reicht eine Sache.'), findsNothing);
    });

    testWidgets('von „Heute“ in zwei Tipps bei den Nummern, auch mit leerem Sicherheitsplan', (tester) async {
      await show(
        tester,
        Scaffold(
          body: SignsRow(db: db, day: today, hint: (text: hintText, kind: NoticeKind.together, ids: const ['x'])),
        ),
      );
      await tester.pump(const Duration(milliseconds: 450));
      await tap(tester, find.text(myPlan));
      await tap(tester, find.text(planRow));
      numbers();
      expect(find.byType(PlanScreen), findsOneWidget);
    });

    testWidgets('lässt sich der Plan nicht lesen, bleiben beide Wege zu den Nummern', (tester) async {
      await tester.runAsync(() => db.customStatement('DROP TABLE plan_items'));
      await show(tester, MyPlanScreen(db: db));
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      await tap(tester, find.text(planRow));
      numbers();
      await tester.pageBack();
      await settle(tester);
      await tap(tester, find.text('Hilfe'));
      numbers();
    });

    testWidgets('zeigt Listen, Personen mit Nummer als Anruf und die eigenen Zeichen', (tester) async {
      await tester.runAsync(fill);
      await show(tester, MyPlanScreen(db: db));
      for (final text in [
        'Das hast du dir für solche Tage aufgeschrieben.',
        helpPart,
        skipPart,
        personHeading,
        'Hält das länger an, ist deine Praxis die richtige Stelle.',
        'Rückzug',
        'Ich grüble viel',
        'ab Stärke 5, an 4 von 7 Tagen',
        'Schlaf unter 5 h 30, an 3 von 7 Tagen',
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.byType(CallCard), findsOneWidget);
      expect(find.text(highTitle), findsNothing);
    });

    testWidgets('„Aufgedreht“ nur mit der Frage im Abend-Check, über den Hinweis steht es vorn', (tester) async {
      await tester.runAsync(fill);
      await tester.runAsync(fillHigh);
      double at(String text) => tester.getTopLeft(find.text(text)).dy;
      await show(tester, MyPlanScreen(db: db));
      expect(at(highTitle), greaterThan(at(earlyTitle)));
      await show(tester, MyPlanScreen(db: db, high: true));
      expect(at(highTitle), lessThan(at(earlyTitle)));
    });

    testWidgets('Aufgeschriebenes zu „Aufgedreht“ bleibt da und änderbar, auch ohne die Frage', (tester) async {
      await tester.runAsync(fillHigh);
      await tester.runAsync(() => add(PlanStage.high, PlanKind.person, 'Meine Praxis', '0000 1234'));
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(false))));
      await show(tester, MyPlanScreen(db: db));
      expect(find.text(highTitle), findsOneWidget);
      expect(find.text('Große Käufe'), findsOneWidget);
      expect(find.byType(CallCard), findsOneWidget);
      await show(tester, MyPlanEditScreen(db: db));
      expect(find.text('Große Käufe'), findsOneWidget);
    });

    testWidgets('ohne Einträge und ohne die Frage kein Abschnitt „Aufgedreht“', (tester) async {
      await tester.runAsync(fill);
      await show(tester, MyPlanScreen(db: db, high: true));
      expect(find.text(highTitle), findsNothing);
      await show(tester, MyPlanEditScreen(db: db));
      expect(find.text(highTitle), findsNothing);
    });

    testWidgets('Aufschreiben: Chip trägt ein, Löschen lässt sich zurücknehmen', (tester) async {
      await show(tester, MyPlanScreen(db: db));
      await tap(tester, find.text('Aufschreiben'));
      expect(find.text('Kriegich liest das nicht mit. Wenn es akut ist, ist Hilfe hier.'), findsOneWidget);
      await tap(tester, find.text('Was hilft'));
      await tap(tester, find.text('Musik hören'));
      expect((await read(tester, () => db.livePlanItems(PlanStage.early))).single.body, 'Musik hören');
      expect(await read(tester, () => db.livePlanItems(PlanStage.crisis)), isEmpty);
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.text('Löschen'));
      expect(await read(tester, () => db.livePlanItems(PlanStage.early)), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect(await read(tester, () => db.livePlanItems(PlanStage.early)), hasLength(1));
    });

    testWidgets('scheitert das Speichern, bleibt der Text im Feld', (tester) async {
      await show(tester, MyPlanEditScreen(db: db));
      await tap(tester, find.text('Was ich weglasse'));
      await tester.enterText(find.byType(TextField), 'Spät noch Mails');
      await blockWrites(tester, 'INSERT', 'plan_items');
      await tap(tester, find.text('Anlegen'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Spät noch Mails'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Anlegen'));
      expect((await read(tester, () => db.livePlanItems(PlanStage.early))).single.kind, PlanKind.skip);
    });
  });

  group('Hinweiszeile', () {
    Widget row({NoticeKind kind = NoticeKind.together}) => Scaffold(
      body: SignsRow(db: db, day: today, hint: (text: hintText, kind: kind, ids: const ['a', 'b'])),
    );
    Future<List<SignNote>> notes(WidgetTester tester) => read(tester, () => db.select(db.signNotes).get());

    testWidgets('öffnet nichts von selbst; „Nein danke“ sagt den Abstand, Rückgängig nimmt es zurück', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(signsRest: Value(10))));
      await show(tester, row());
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byType(MyPlanScreen), findsNothing);
      await tester.tap(find.text('Nein danke'));
      await tester.tap(find.text('Nein danke'));
      await settle(tester);
      expect(find.text('Für 10 Tage ausgeblendet.'), findsOneWidget);
      final (:answer, :day, :deletedAt) = switch ((await notes(tester)).single) {
        final n => (answer: n.answer, day: n.day, deletedAt: n.deletedAt),
      };
      expect((answer, day, deletedAt), (SignAnswer.no, today, null));
      await tap(tester, find.text('Rückgängig'));
      expect((await notes(tester)).single.deletedAt, isNotNull);
    });

    testWidgets('„Mein Plan“ schreibt schon mit dem Tipp und öffnet einmal', (tester) async {
      await show(tester, row(kind: NoticeKind.high));
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(find.text(myPlan));
      await tester.tap(find.text(myPlan), warnIfMissed: false);
      await settle(tester);
      expect((await notes(tester)).single.answer, SignAnswer.plan);
      expect(tester.widget<MyPlanScreen>(find.byType(MyPlanScreen)).high, isTrue);
    });

    testWidgets('ohne Speichern: der Plan geht trotzdem auf, „Nein danke“ sagt Bescheid', (tester) async {
      await show(tester, row());
      await blockWrites(tester, 'INSERT', 'sign_notes');
      await tester.pump(const Duration(milliseconds: 450));
      await tap(tester, find.text('Nein danke'));
      expect(find.text(notSaved), findsOneWidget);
      await tap(tester, find.text(myPlan));
      expect(find.byType(MyPlanScreen), findsOneWidget);
    });
  });

  group('Zeichen', () {
    Future<Sign> only(WidgetTester tester) async => (await read(tester, db.liveSigns)).single;

    testWidgets('nichts vorgewählt; ein Chip setzt das Zeichen, der Stepper ändert es', (tester) async {
      await show(tester, SignsScreen(db: db));
      expect(find.textContaining('heißt das nicht, dass alles gut ist'), findsOneWidget);
      expect(find.text('Wann ein Hinweis kommt'), findsNothing);
      expect(find.text('Aufgedreht'), findsNothing);
      await tap(tester, find.text('Mehr Angst'));
      final fresh = await only(tester);
      expect((fresh.kind, fresh.bound, fresh.days, fresh.fromDay), (SignKind.anxious, 5, 4, today));
      expect(find.text('ab Stärke 5'), findsOneWidget);
      expect(find.text('Für „Mehr Angst“ gibt es noch zu wenig Einträge.'), findsOneWidget);
    });

    testWidgets('„Hilfe“ steht auch hier unten, selbst wenn sich nichts lesen lässt', (tester) async {
      await tester.runAsync(() => db.customStatement('DROP TABLE plan_items'));
      await show(tester, SignsScreen(db: db));
      expect(find.text('Noch mal versuchen'), findsOneWidget);
      await tap(tester, find.text('Hilfe'));
      numbers();
    });

    testWidgets('Anzahl und Abstand der Hinweise: „Rückgängig“ holt den alten Stand', (tester) async {
      await tester.runAsync(() => db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: today));
      await show(tester, SignsScreen(db: db));
      Future<(int, int)> kept() async => switch (await read(tester, db.prefs)) {
        final prefs => (prefs.signsNeed, prefs.signsRest),
      };
      await tap(tester, find.byTooltip('Ein Zeichen mehr'));
      expect(await kept(), (3, 14));
      await tap(tester, find.text('Rückgängig'));
      expect(await kept(), (2, 14));
      expect(find.text('2 Zeichen'), findsOneWidget);
      final more = find.byTooltip('Ein Tag mehr Abstand');
      for (var i = 0; i < 3; i++) {
        await tester.tap(more);
        await tester.pump();
      }
      await settle(tester);
      expect(await kept(), (2, 17));
      await tap(tester, find.text('Rückgängig'));
      expect(await kept(), (2, 14));
      expect(find.text('14 Tage'), findsOneWidget);
    });

    testWidgets('schnelle Tipps gehen nicht verloren, „Rückgängig“ führt vor die ganze Reihe', (tester) async {
      await tester.runAsync(() => db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: daysBefore(today, 20)));
      await show(tester, SignsScreen(db: db));
      final more = find.byTooltip('Stärke höher, Mehr Angst');
      for (var i = 0; i < 3; i++) {
        await tester.tap(more);
        await tester.pump();
      }
      await settle(tester);
      final changed = await only(tester);
      expect((changed.bound, changed.fromDay), (8, today));
      expect(find.text('Geändert. Mehr Angst zählt ab heute neu.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      final back = await only(tester);
      expect((back.bound, back.fromDay), (5, daysBefore(today, 20)));
      expect(find.text('ab Stärke 5'), findsOneWidget);
    });

    testWidgets('scheitert das Speichern, steht wieder der alte Wert da', (tester) async {
      await tester.runAsync(() => db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: today));
      await show(tester, SignsScreen(db: db));
      await blockWrites(tester, 'UPDATE', 'signs');
      await tap(tester, find.byTooltip('Stärke höher, Mehr Angst'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('ab Stärke 5'), findsOneWidget);
    });

    testWidgets('Entfernen lässt sich zurücknehmen', (tester) async {
      await tester.runAsync(() => db.saveSign(kind: SignKind.silent, days: 5, today: today));
      await show(tester, SignsScreen(db: db));
      expect(find.text('nach 5 leeren Tagen'), findsOneWidget);
      await tap(tester, find.text('Entfernen'));
      expect(find.text('nach 5 leeren Tagen'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('nach 5 leeren Tagen'), findsOneWidget);
    });

    testWidgets('ein neues Zeichen nimmt das alte „Rückgängig“ mit', (tester) async {
      await tester.runAsync(() => db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: today));
      await show(tester, SignsScreen(db: db));
      await tap(tester, find.text('Entfernen'));
      expect(find.text('Entfernt: Mehr Angst'), findsOneWidget);
      await tap(tester, find.text('Mehr Angst'));
      expect(await read(tester, db.liveSigns), hasLength(1));
      expect(find.text('Rückgängig'), findsNothing);
      expect(find.text(notSaved), findsNothing);

      await tap(tester, find.text('Entfernen'));
      await tap(tester, find.text('Eigenes'));
      await tester.enterText(find.byType(TextField), 'Ich esse kaum');
      await tap(tester, find.text('Anlegen'));
      expect(find.text('Rückgängig'), findsNothing);
    });

    testWidgets('mit nur einem Zeichen steht da, dass eines reicht', (tester) async {
      await tester.runAsync(() => db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: today));
      await show(tester, SignsScreen(db: db));
      expect(find.text('Gerade reicht ein Zeichen für den Hinweis.'), findsOneWidget);
      await tester.runAsync(() => db.saveSign(kind: SignKind.driveLow, bound: 2, days: 4, today: today));
      await settle(tester);
      expect(find.textContaining('Gerade reich'), findsNothing);
    });

    testWidgets('„Rückzug“ wird gleich abends gefragt, „Ich grüble viel“ nicht, mehr als drei nie', (tester) async {
      await show(tester, SignsScreen(db: db));
      await tap(tester, find.text(withdrawal));
      expect((await only(tester)).label, withdrawal);
      expect(
        find.text('Der Abend-Check fragt, ob es zutraf. Ohne Abend-Check zählt der Tag nicht mit.'),
        findsOneWidget,
      );
      await tap(tester, find.text(brooding));
      expect(await read(tester, db.liveSigns), hasLength(1));
      expect(find.text('Steht nur in deinem Plan und zählt nicht mit.'), findsOneWidget);
      await tester.runAsync(() async {
        await db.addOwnSign('b', ask: true, today: today);
        await db.addOwnSign('c', ask: true, today: today);
      });
      await settle(tester);
      expect(
        find.text('Der Abend-Check fragt schon nach drei Zeichen. Dieses steht nur in deinem Plan.'),
        findsOneWidget,
      );
      await tap(tester, find.byType(Switch).first);
      expect(await read(tester, db.liveSigns), hasLength(2));
      await tap(tester, find.text('Rückgängig'));
      expect(await read(tester, db.liveSigns), hasLength(3));
    });

    testWidgets('ruht ein Zeichen, steht es da, auch dass gerade eines reicht', (tester) async {
      await tester.runAsync(() async {
        await fill();
        await db.savePrefs(const SettingsCompanion(sleepOn: Value(false), moodOn: Value(false)));
        await db.savePrefs(const SettingsCompanion(consumptionOn: Value(false)));
      });
      await show(tester, SignsScreen(db: db));
      expect(find.text('Schlaf ist unter „Bereiche“ aus. Dieses Zeichen ruht.'), findsOneWidget);
      expect(find.text('Der Abend-Check ist unter „Bereiche“ aus. Dieses Zeichen ruht.'), findsOneWidget);
      expect(find.text('Gerade reicht ein Zeichen für den Hinweis.'), findsOneWidget);
    });

    testWidgets('Probe mit genug Einträgen, und wenn die Regel scheitert', (tester) async {
      await tester.runAsync(() async {
        await db.saveSign(kind: SignKind.driveLow, bound: 2, days: 4, today: today);
        for (var n = 1; n <= 28; n++) {
          await db.saveDayLog(daysBefore(today, n), const DayLogDraft(drive: 1));
        }
      });
      await show(tester, SignsScreen(db: db));
      expect(
        find.text('In den letzten 90 Tagen wäre der Hinweis 2-mal gekommen. Das zählt nur, was eingetragen war.'),
        findsOneWidget,
      );
      await tester.runAsync(() => db.customStatement("UPDATE signs SET from_day = 'neulich'"));
      await show(tester, SignsScreen(db: db));
      expect(find.text('Das ließ sich gerade nicht prüfen.'), findsOneWidget);
    });
  });

  group('Abend-Check', () {
    late String own;

    Future<void> open(WidgetTester tester, {bool signs = true}) async {
      own = (await tester.runAsync(() => db.addOwnSign('Rückzug', ask: true, today: daysBefore(today, 3))))!;
      await tester.runAsync(() => db.savePrefs(SettingsCompanion(signsOn: Value(signs))));
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () => showEveningCheck(context, db, today), child: const Text('auf')),
          ),
        ),
      );
      await tap(tester, find.text('auf'));
    }

    Future<Map<String, bool>> answers(WidgetTester tester) =>
        read(tester, () async => {for (final d in await db.signDaysOn(today)) d.signId: d.yes});

    testWidgets('nicht angetippt heißt nein, angetippt ja, Rückgängig nimmt beides zurück', (tester) async {
      await open(tester);
      expect(find.text('Traf heute etwas davon zu?'), findsOneWidget);
      await tap(tester, find.text('Fertig'));
      expect(await answers(tester), {own: false});
      await tap(tester, find.text('auf'));
      await tap(tester, find.text('Rückzug'));
      await tap(tester, find.text('Fertig'));
      expect(await answers(tester), {own: true});
      await tap(tester, find.text('Rückgängig'));
      expect(await answers(tester), {own: false});
    });

    testWidgets('ohne „Fertig“ steht nichts da, der Tag zählt dann nicht', (tester) async {
      await open(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(await answers(tester), isEmpty);
    });

    testWidgets('ist der Bereich aus, fragt er nicht', (tester) async {
      await open(tester, signs: false);
      expect(find.text('Traf heute etwas davon zu?'), findsNothing);
      await tap(tester, find.text('Fertig'));
      expect(await answers(tester), isEmpty);
    });
  });

  group('Kleinere Ansicht', () {
    Future<SmallView?> running(WidgetTester tester) => read(tester, () => db.smallView(today));

    testWidgets('starten, beenden, beides mit Rückgängig', (tester) async {
      await show(tester, MyPlanScreen(db: db));
      expect(
        find.text(
          '„Heute“ räumt die Aufgaben weg. Medikamente, „Rezept holen“ und Hilfe bleiben. '
          'Erinnerungen an Aufgaben kommen so lange nicht, an Medikamente und Termine schon. '
          'Kein Tag zählt gegen dich, und die Ansicht endet von selbst.',
        ),
        findsOneWidget,
      );
      await tap(tester, find.text('3 Tage'));
      final until = daysBefore(today, -2);
      expect((await running(tester))!.toDay, until);
      expect(find.text('Bis ${weekdayOf(until)}'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await running(tester), isNull);

      await tap(tester, find.text('7 Tage'));
      expect((await running(tester))!.toDay, daysBefore(today, -6));
      await tap(tester, find.text('Beenden'));
      expect(await running(tester), isNull);
      expect(await read(tester, () => db.dismissedHints(today)), contains(calmOpenKey));
      await tap(tester, find.text('Rückgängig'));
      expect((await running(tester))!.toDay, daysBefore(today, -6));
      expect(await read(tester, () => db.dismissedHints(today)), isNot(contains(calmOpenKey)));
    });

    testWidgets('auf „Heute“: Zeile, „Mein Plan“, „Doch etwas machen“, „Beenden“', (tester) async {
      await tester.runAsync(() => db.startSmallView(today, 3));
      final view = (await running(tester))!;
      var unfolded = 0;
      await show(
        tester,
        Scaffold(
          body: SmallDay(db: db, view: view, onUnfold: () => unfolded++),
        ),
      );
      expect(find.text('Kleinere Ansicht bis ${weekdayOf(view.toDay)}'), findsOneWidget);
      await tap(tester, find.text('Doch etwas machen'));
      expect(unfolded, 1);
      await tap(tester, find.text('Beenden'));
      expect(await running(tester), isNull);
      expect(find.text('Kleinere Ansicht beendet. Aufgaben erinnern ab morgen wieder.'), findsOneWidget);
    });

    testWidgets('nach Westen gereist startet sie ohne Fehlermeldung', (tester) async {
      await tester.runAsync(() => db.startSmallView(nextDay(today), 3));
      await show(tester, MyPlanScreen(db: db));
      await tap(tester, find.text('3 Tage'));
      expect(find.text(notSaved), findsNothing);
      expect((await running(tester))!.fromDay, today);
    });

    testWidgets('eine Seite von vorgestern: „Beenden“ schützt nichts nach, „Rückkehr“ räumt auf', (tester) async {
      await tester.runAsync(() => db.startSmallView(today, 3));
      await show(tester, MyPlanScreen(db: db));
      final past = [
        for (final n in [6, 5, 4]) daysBefore(today, n),
      ];
      Future<void> over() => tester.runAsync(
        // an drift vorbei, so meldet sich wie beim Tageswechsel nichts
        () => db.customStatement("UPDATE small_views SET from_day = '${past.first}', to_day = '${past.last}'"),
      );
      await over();
      await tap(tester, find.text('Beenden'));
      expect(await read(tester, db.smallDays), past);
      expect(find.text('Die kleinere Ansicht ist schon vorbei.'), findsOneWidget);
      expect(find.text('3 Tage'), findsOneWidget);

      await tap(tester, find.text('3 Tage'));
      expect(find.text('Beenden'), findsOneWidget);
      await tester.runAsync(
        () => db.customStatement("UPDATE small_views SET from_day = '2026-01-01', to_day = '2026-01-03'"),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(find.text('Beenden'), findsNothing);
      expect(find.text('3 Tage'), findsOneWidget);
    });

    testWidgets('scheitert das Speichern, bleibt alles wie es war', (tester) async {
      await show(tester, MyPlanScreen(db: db));
      await blockWrites(tester, 'INSERT', 'small_views');
      await tap(tester, find.text('3 Tage'));
      expect(find.text(notSaved), findsOneWidget);
      expect(await running(tester), isNull);
    });
  });

  final states = <String, (Widget Function(), Future<void> Function()?)>{
    'plan_leer': (() => MyPlanScreen(db: db), null),
    'plan': (() => MyPlanScreen(db: db), () => fill()),
    'plan_hoch': (
      () => MyPlanScreen(db: db, high: true),
      () async {
        await fill();
        await fillHigh();
        await db.startSmallView(today, 3);
      },
    ),
    'plan_bearbeiten': (
      () => MyPlanEditScreen(db: db),
      () async {
        await fill();
        await fillHigh();
      },
    ),
    'zeichen_leer': (() => SignsScreen(db: db), null),
    'zeichen': (
      () => SignsScreen(db: db),
      () async {
        await fill();
        await elevatedOn();
        await db.saveSign(kind: SignKind.elevated, days: 2, today: today);
        await db.savePrefs(const SettingsCompanion(sleepOn: Value(false)));
      },
    ),
    'zeile': (
      () => Scaffold(
        body: SafeArea(
          minimum: const EdgeInsets.fromLTRB(20, 40, 20, 0),
          child: SignsRow(db: db, day: today, hint: (text: hintText, kind: NoticeKind.together, ids: const ['x'])),
        ),
      ),
      null,
    ),
    'klein_heute': (
      () => Scaffold(
        body: SafeArea(
          child: SmallDay(
            db: db,
            view: SmallView(id: 'v', fromDay: '2026-12-22', toDay: '2026-12-24', updatedAt: DateTime(2026)),
            onUnfold: () {},
          ),
        ),
      ),
      null,
    ),
    'abend': (
      () => Scaffold(
        body: Builder(
          builder: (context) =>
              TextButton(onPressed: () => showEveningCheck(context, db, today), child: const Text('auf')),
        ),
      ),
      () async {
        await db.addOwnSign('Rückzug', ask: true, today: today);
        await db.addOwnSign('Ich sage Treffen ab und melde mich bei niemandem mehr', ask: true, today: today);
      },
    ),
  };

  for (final MapEntry(key: name, value: (page, before)) in states.entries) {
    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('Bild $name, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        if (before != null) await tester.runAsync(before);
        final small = ['zeile', 'klein_heute'].contains(name);
        final high = name == 'abend'
            ? (scale == 2 ? 2000.0 : 1100.0)
            : small
            ? 420.0
            : (scale == 2 ? 4200.0 : 2400.0);
        await show(tester, page(), look: look, scale: scale, size: Size(360, high));
        if (name == 'abend') {
          await tap(tester, find.text('auf'));
          await tester.ensureVisible(find.text('Rückzug'));
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        // mit echter Schrift misst sie bei 13 dp nur die Kantenglättung
        if (pictures == null && name != 'abend') await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, '${name}_$kind');
        semantics.dispose();
      });
    }
  }
}
