import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/history/charts.dart' show MoodChart;
import 'package:schritt/features/history/day_grid.dart';
import 'package:schritt/features/history/history.dart' show statsInput;
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/milestone_sheet.dart';
import 'package:schritt/features/history/review_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/src/rust/api/motivation.dart' show DayStatus;
import 'package:schritt/src/rust/api/stats.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

// widgetWithText fände die Karte „Stimmung“ über die Legende ein zweites Mal
Finder card(String heading) => find.byWidgetPredicate((w) => w is SectionCard && w.heading == heading);

// oben im Bild läge das Ziel unter der durchsichtigen Leiste
Future<void> toMiddle(WidgetTester tester, Finder finder) =>
    Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    today = await db.today();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(finder, findsWidgets);
  }

  Future<void> open(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: screen));
    await settle(tester);
  }

  test('TalkBack je Woche: Tage ohne erreichtes Ziel und Teile mit 0 fehlen', () {
    const week = [
      DayStatus.reached,
      DayStatus.missed,
      DayStatus.rescued,
      DayStatus.reached,
      DayStatus.free,
      DayStatus.pause,
      DayStatus.rest,
    ];
    expect(
      weekLabel('2026-11-30', week),
      'Woche ab 30.\u00a0November: 2 erreicht, 1 gerettet, 2 Ruhetag oder Pause, 1 frei',
    );
    expect(
      weekLabel('2026-12-07', [DayStatus.missed, DayStatus.open, null, null, null, null, null]),
      'Woche ab 7.\u00a0Dezember',
    );
    expect(
      weekLabel('2026-12-07', [null, null, DayStatus.reached, null, null, null, null]),
      'Woche ab 7.\u00a0Dezember: 1 erreicht',
    );
  });

  test('Woche aus der Liste ab dem ersten Tag, ohne Zeichen davor und nach heute', () {
    const statuses = [DayStatus.reached, DayStatus.missed, DayStatus.open];
    // erster Tag Mittwoch, heute Freitag
    expect(weekOf(statuses, '2026-12-02', '2026-11-30'), [
      null,
      null,
      DayStatus.reached,
      DayStatus.missed,
      DayStatus.open,
      null,
      null,
    ]);
    expect(todayIn('2026-11-30', '2026-12-04'), 4);
    expect(todayIn('2026-11-30', '2026-12-07'), isNull);
    expect(mondayOf('2026-12-06'), '2026-11-30');
    expect(mondayOf('2026-12-07'), '2026-12-07');
  });

  testWidgets('Raster über 90 Tage: eine Zeile je Woche, die Tief-Woche mit Rettung und Pause', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() => fillSample(db, today: today));
    final input = (await tester.runAsync(() => statsInput(db, today, today)))!;
    final statuses = (await tester.runAsync(() => stats(input: input)))!.statuses;
    expect(statuses, hasLength(90));
    await open(tester, GridScreen(db: db, statuses: statuses, today: today));

    final weeks = tester.widget<ListView>(find.byType(ListView)).childrenDelegate.estimatedChildCount;
    expect(weeks, inInclusiveRange(13, 14));
    expect(find.bySemanticsLabel(RegExp('^${weekdayOf(today)}, ${dayAndMonth(today)}')), findsOneWidget);

    final low = mondayOf(daysBefore(today, 40));
    final lowWeek = find.byWidgetPredicate((w) => w is WeekCells && w.monday == low);
    await tester.scrollUntilVisible(lowWeek, 200);
    Finder said(String word) => find.descendant(of: lowWeek, matching: find.bySemanticsLabel(RegExp(word)));
    expect(said('gerettet'), findsOneWidget);
    expect(said('Ruhetag oder Pause'), findsOneWidget);
    expect(said('verpasst'), findsNothing);
    semantics.dispose();
  });

  testWidgets('Monatsname über der Woche, deren Donnerstag im neuen Monat liegt', (tester) async {
    tester.view
      ..physicalSize = const Size(400, 2400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 29. Oktober bis 9. Dezember 2026
    final statuses = List.filled(42, DayStatus.reached);
    await open(tester, GridScreen(db: db, statuses: statuses, today: '2026-12-09'));
    double top(Finder f) => tester.getTopLeft(f).dy;
    Finder week(String monday) => find.byWidgetPredicate((w) => w is WeekCells && w.monday == monday);

    expect(find.text('Oktober 2026'), findsOneWidget);
    expect(find.text('November 2026'), findsOneWidget);
    final december = top(find.text('Dezember 2026'));
    // die Woche ab 30. November hat schon den 1. Dezember und den Donnerstag im Dezember
    expect(december, lessThan(top(week('2026-11-30'))));
    expect(december, greaterThan(top(week('2026-11-23'))));
    expect(top(find.text('November 2026')), greaterThan(top(week('2026-10-26'))));
  });

  testWidgets('erster Tag Samstag, 1. Februar: Februar steht nur einmal', (tester) async {
    tester.view
      ..physicalSize = const Size(400, 2400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 1. Februar bis 5. März 2025, die erste Woche hat ihren Donnerstag noch im Januar
    final statuses = List.filled(33, DayStatus.reached);
    await open(tester, GridScreen(db: db, statuses: statuses, today: '2025-03-05'));
    expect(find.text('Februar 2025'), findsOneWidget);
    expect(find.text('Januar 2025'), findsNothing);
    expect(find.text('März 2025'), findsOneWidget);
  });

  testWidgets('Wochenrückblick letzte Woche: Zeile, Zahl ohne 0, guter Moment nur ab „geht so“', (tester) async {
    await tester.runAsync(() => fillSample(db, today: today));
    final monday = daysBefore(mondayOf(today), 7);
    final input = (await tester.runAsync(() => statsInput(db, today, monday)))!;
    final review = (await tester.runAsync(() => weekReview(input: input, monday: monday)))!;
    await open(tester, ReviewScreen(db: db, monday: monday));
    await until(tester, find.byType(WeekCells));

    expect(find.text(lastWeekName), findsOneWidget);
    expect(find.text(weekSpan(monday)), findsOneWidget);
    expect(find.textContaining(RegExp(r'^0 Aufgaben')), findsNothing);
    if (review.done > 0) expect(find.text(weekDoneText(review.done)), findsOneWidget);
    final word = review.good?.word;
    if (word != null) {
      await tester.scrollUntilVisible(find.textContaining('Ein guter Moment'), 200);
      expect(find.text(goodMomentText(word.day, word.word)), findsOneWidget);
    }
    expect(find.textContaining('Woche davor'), findsNothing);
  });

  testWidgets('Wochenrückblick: Stimmungsbogen als Satz für TalkBack, ohne Stimmung kein Wort', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() => fillSample(db, today: today));
    final monday = daysBefore(mondayOf(today), 7);
    final input = (await tester.runAsync(() => statsInput(db, today, monday)))!;
    final review = (await tester.runAsync(() => weekReview(input: input, monday: monday)))!;
    await open(tester, ReviewScreen(db: db, monday: monday));
    await until(tester, find.byType(WeekCells));
    final said = weekMoodText(monday, review.moods);
    expect(said, matches(RegExp(r'^Stimmung: (Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag) ')));
    expect(said, isNot(contains('null')));
    expect(find.bySemanticsLabel(said), findsOneWidget);
    expect(
      weekMoodText('2026-11-30', [3, null, 1, null, null, null, 5]),
      'Stimmung: Montag geht so, Mittwoch sehr schwer, Sonntag sehr gut.',
    );

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(false))));
    await tester.pumpWidget(const SizedBox());
    await open(tester, ReviewScreen(db: db, monday: monday));
    await until(tester, find.byType(WeekCells));
    expect(find.byType(MoodChart), findsNothing);
    expect(find.textContaining('‚'), findsNothing);
    semantics.dispose();
  });

  testWidgets('Verlauf: „Diese Woche“ öffnet den Rückblick, „Alle Tage“ das Raster', (tester) async {
    await tester.runAsync(() => fillSample(db, today: today));
    await open(tester, HistoryScreen(db: db));
    await until(tester, find.byType(ChoiceChip));
    await tester.scrollUntilVisible(find.text('Ansehen'), 200);
    await toMiddle(tester, find.text('Ansehen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ansehen'));
    await until(tester, find.descendant(of: find.byType(ReviewScreen), matching: find.byType(WeekCells)));
    expect(find.text(weekHeading), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await settle(tester);

    await tester.scrollUntilVisible(find.text('Alle Tage'), 300);
    await toMiddle(tester, find.text('Alle Tage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alle Tage'));
    await settle(tester);
    expect(find.byType(GridScreen), findsOneWidget);
  });

  testWidgets('Meilenstein-Sheet bei 200 % Schrift und schmalem Bildschirm ohne Überlauf', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(2)),
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showMilestoneSheet(context, 365, 'Ein Wochenende am Meer mit Übernachtung'),
                child: const Text('auf'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await tester.pumpAndSettle();
    expect(find.text('365'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Schön'), 100);
    expect(tester.takeException(), isNull);
  });

  test('Texte ohne Wertung und ohne Vergleich', () {
    final texts = [
      weekHeading,
      lastWeekName,
      lookBackHeading,
      weekRowText,
      weekReviewOff,
      ...cellNames,
      weekLabel('2026-11-30', [DayStatus.reached, DayStatus.rescued, DayStatus.rest, DayStatus.free, null, null, null]),
      weekSpan('2026-11-30'),
      monthLabel('2026-12-01'),
      weekDoneText(1),
      weekDoneText(12),
      goodMomentText('2026-12-02', 'Sonne'),
      milestoneTitle(30),
      rewardText('Kino'),
      milestoneLine(100, '2026-12-01'),
    ];
    final banned = RegExp(
      r'verpasst|nicht geschafft|schlecht|%|!|als letzte|als vorige|mehr als|weniger als|besser als',
    );
    for (final t in texts) {
      expect(banned.hasMatch(t), isFalse, reason: t);
    }
    expect(goodMomentText('2026-12-02', 'Sonne'), 'Ein guter Moment: Mittwoch, ‚Sonne‘.');
    expect(milestoneLine(30, '2026-10-12'), '30 Tage geschafft am 12.\u00a0Oktober 2026.');
    expect(monthLabel('2027-01-04'), 'Januar 2027');
  });
}
