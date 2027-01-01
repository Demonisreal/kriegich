import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/features/health/checkup_row.dart';
import 'package:schritt/features/health/health.dart';
import 'package:schritt/features/health/health_screen.dart';
import 'package:schritt/features/settings/backup_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/today/today.dart' show daysBefore, nextDay;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), healthOn: const Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<List<Checkup>> all(WidgetTester tester) async => (await tester.runAsync(db.liveCheckups))!;

  Future<Checkup> only(WidgetTester tester) async => (await all(tester)).single;

  Future<void> frame(
    WidgetTester tester,
    Widget home, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: home,
      ),
    );
    await settle(tester);
  }

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1800),
  }) => frame(
    tester,
    HealthScreen(
      db: db,
      kit: PhotoKit(waker: FakeWaker()),
    ),
    scale: scale,
    look: look,
    size: size,
  );

  Future<void> tap(WidgetTester tester, Finder f) async {
    if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  // im Kalender den Tag eintippen statt zu blättern
  Future<void> typeDay(WidgetTester tester, String to) async {
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    final [y, m, d] = to.split('-');
    await tester.enterText(find.byType(TextField).last, '$d.$m.$y');
    await tester.tap(find.text('OK'));
    await settle(tester);
  }

  Future<void> full(WidgetTester tester) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON checkups BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> space(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  Future<void> dentistLast(WidgetTester tester, String last) =>
      tester.runAsync(() async => db.wasThere((await db.liveCheckups()).single.id, last));

  testWidgets('ab Werk: Zahnarzt ohne Datum, der Hinweis zur Sicherung steht da', (tester) async {
    await open(tester);
    expect(find.text('Noch leer'), findsOneWidget);
    expect(find.text('Zahnarzt'), findsOneWidget);
    expect(find.text('Noch kein Datum'), findsOneWidget);
    expect(find.text('Termin steht'), findsNothing);
    expect(find.text(healthSaved), findsOneWidget);
    await takePicture(tester, 'akte_neu');
  });

  testWidgets('ganz leer sagt es, womit es losgeht', (tester) async {
    await tester.runAsync(() async => db.dropCheckup((await db.liveCheckups()).single.id));
    await open(tester);
    expect(find.text('Noch nichts eingetragen. Fang mit dem Zahnarzt an.'), findsOneWidget);
    expect(find.text('Einträge'), findsNothing);
  });

  testWidgets('„War dort“ mit einem Tipp auf Heute, Rückgängig nimmt es zurück', (tester) async {
    await open(tester);
    await tap(tester, find.text('War dort'));
    expect(find.text('Wann warst du dort?'), findsOneWidget);
    await takePicture(tester, 'akte_war_dort');
    await tap(tester, find.text('Heute'));
    expect((await only(tester)).lastDay, day);
    expect(find.text('Nichts dran'), findsOneWidget);
    expect(find.textContaining('Zuletzt ${fullDate(day)}, wieder ab'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect((await only(tester)).lastDay, isNull);
    expect(find.text('Noch kein Datum'), findsOneWidget);
  });

  testWidgets('„War dort“ in der Zukunft geht nicht und sagt warum', (tester) async {
    await open(tester);
    await tap(tester, find.text('War dort'));
    await tap(tester, find.text('Anderer Tag'));
    await typeDay(tester, nextDay(day));
    expect(find.text('Der Tag liegt noch vor dir.'), findsOneWidget);
    expect((await only(tester)).lastDay, isNull);
    await tap(tester, find.text('Anderer Tag'));
    await typeDay(tester, daysBefore(day, 3));
    expect((await only(tester)).lastDay, daysBefore(day, 3));
  });

  testWidgets('scheitert das Speichern, bleibt der Tag stehen und „Noch mal versuchen“ geht', (tester) async {
    await open(tester);
    await full(tester);
    await tap(tester, find.text('War dort'));
    await tap(tester, find.text('Heute'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text(fullDate(day)), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('Noch mal versuchen'));
    expect((await only(tester)).lastDay, day);
    expect(find.text('Wann warst du dort?'), findsNothing);
  });

  testWidgets('„Termin steht“: ruhig bis zum Tag danach, Vergangenes geht nicht', (tester) async {
    await dentistLast(tester, daysBefore(day, 200));
    await open(tester);
    expect(find.text('Etwas steht an'), findsOneWidget);
    await takePicture(tester, 'akte_faellig');
    await tap(tester, find.text('Termin steht'));
    expect(find.text('An welchem Tag?'), findsOneWidget);
    await tap(tester, find.text('Tag wählen'));
    await typeDay(tester, daysBefore(day, 1));
    expect(find.text('Der Tag ist schon vorbei.'), findsOneWidget);
    await tap(tester, find.text('Anderer Tag'));
    final appointment = daysBefore(day, -20);
    await typeDay(tester, appointment);
    final until = nextDay(appointment);
    expect((await only(tester)).quietUntil, until);
    expect(find.text('Ruhig bis ${fullDate(until)}'), findsNWidgets(2));
    expect(find.text('Nichts dran'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect((await only(tester)).quietUntil, isNull);
    expect(find.text('Etwas steht an'), findsOneWidget);
  });

  testWidgets('die nächsten zwei stehen oben, die früheste zuerst, jeder Eintrag einmal', (tester) async {
    await tester.runAsync(() async {
      for (final (title, next) in [('Drittes', -300), ('Erstes', -40), ('Zweites', -90)]) {
        await db.addCheckup(CheckupsCompanion(title: Value(title), nextDay: Value(daysBefore(day, next))));
      }
    });
    await open(tester);
    double at(String text) => tester.getTopLeft(find.text(text)).dy;
    final order = ['Als Nächstes', 'Erstes', 'Zweites', 'Weitere Einträge', 'Drittes', 'Zahnarzt'];
    expect([...order]..sort((a, b) => at(a).compareTo(at(b))), order);
  });

  testWidgets('neu: ein Tipp auf die Vorlage füllt den Abstand vor, Rückgängig entfernt sie', (tester) async {
    await open(tester);
    expect(find.bySemanticsLabel('Vorsorge eintragen'), findsOneWidget);
    await tap(tester, find.text('Vorsorge'));
    await tap(tester, find.text('Tetanus und Diphtherie'));
    expect(find.text('alle 10 Jahre'), findsOneWidget);
    await takePicture(tester, 'akte_editor');
    await tap(tester, find.text('Speichern'));
    final made = (await all(tester)).last;
    expect((made.title, made.preset, made.months, made.lastDay), ('Tetanus und Diphtherie', 'tetanus', 120, null));
    expect(find.text('Eingetragen: Tetanus und Diphtherie'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(await all(tester), hasLength(1));
  });

  testWidgets('gibt es die Vorlage schon, öffnet Chip und Tippen den Eintrag', (tester) async {
    await dentistLast(tester, '2026-07-14');
    await open(tester);
    await tap(tester, find.text('Vorsorge'));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Zahnarzt'));
    expect(find.text('Den Eintrag gibt es schon. Hier kannst du ihn ändern.'), findsOneWidget);
    expect(find.text(fullDate('2026-07-14')), findsOneWidget);
    await tap(tester, find.byType(BackButton));
    expect(find.text('Änderungen verwerfen?'), findsNothing);

    await tap(tester, find.text('Vorsorge'));
    await tester.enterText(find.byType(TextField), ' zahnarzt');
    await tap(tester, find.text('Speichern'));
    expect(find.text('Den Eintrag gibt es schon. Hier kannst du ihn ändern.'), findsOneWidget);
    await tap(tester, find.text('Speichern'));
    final still = await only(tester);
    expect((still.title, still.lastDay), ('Zahnarzt', '2026-07-14'));
  });

  testWidgets('was vor der Vorlage schon eingetragen war, bleibt, beim Tippen und beim Chip', (tester) async {
    await tester.runAsync(
      () async => db.changeCheckup(
        (await db.liveCheckups()).single.id,
        const CheckupsCompanion(lastDay: Value('2025-01-10'), nextDay: Value('2027-03-01')),
      ),
    );
    for (final (typed, ago) in [(true, 5), (false, 3)]) {
      await open(tester);
      await tap(tester, find.text('Vorsorge'));
      await tap(tester, find.text('Tag wählen'));
      await typeDay(tester, daysBefore(day, ago));
      await tap(tester, find.text('Jedes Jahr'));
      if (typed) {
        await tester.enterText(find.byType(TextField), 'Zahnarzt');
        await tap(tester, find.text('Speichern'));
      } else {
        await tap(tester, find.widgetWithText(ChoiceChip, 'Zahnarzt'));
      }
      expect(find.text('Den Eintrag gibt es schon. Hier kannst du ihn ändern.'), findsOneWidget);
      expect(find.text(fullDate(daysBefore(day, ago))), findsOneWidget);
      await tap(tester, find.byType(BackButton));
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Weiter bearbeiten'));
      await tap(tester, find.text('Speichern'));
      final saved = await only(tester);
      expect((saved.lastDay, saved.months, saved.nextDay), (daysBefore(day, ago), 12, '2027-03-01'));
    }
  });

  testWidgets('ein festes Datum gilt nicht mehr, wenn der letzte Besuch am selben Tag oder später war', (tester) async {
    Future<void> planned(String next) => tester.runAsync(
      () async => db.changeCheckup(
        (await db.liveCheckups()).single.id,
        CheckupsCompanion(lastDay: const Value(null), nextDay: Value(next)),
      ),
    );
    final fixed = daysBefore(day, 5);
    for (final (ago, next) in [(5, null), (3, null), (6, fixed)]) {
      await planned(fixed);
      await open(tester);
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.text('Tag wählen'));
      await typeDay(tester, daysBefore(day, ago));
      await tap(tester, find.text('Speichern'));
      expect((await only(tester)).nextDay, next, reason: 'bearbeitet, vor $ago Tagen');

      await planned(fixed);
      await open(tester);
      await tap(tester, find.text('Vorsorge'));
      await tap(tester, find.text('Tag wählen'));
      await typeDay(tester, daysBefore(day, ago));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Zahnarzt'));
      await tap(tester, find.text('Speichern'));
      final saved = await only(tester);
      expect((saved.lastDay, saved.nextDay), (daysBefore(day, ago), next), reason: 'Vorlage, vor $ago Tagen');
    }
  });

  testWidgets('selbst geleerter Abstand bleibt leer, auch wenn die Vorlage einen hat', (tester) async {
    await open(tester);
    await tap(tester, find.text('Vorsorge'));
    await tap(tester, find.text('Jedes Jahr'));
    await tap(tester, find.text('Leeren'));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Zahnarzt'));
    await tap(tester, find.text('Speichern'));
    expect((await only(tester)).months, isNull);
  });

  testWidgets('wer weitertippt, nimmt „Rückgängig“ vom letzten Eintrag weg', (tester) async {
    await dentistLast(tester, daysBefore(day, 100));
    await open(tester);
    for (final (button, back) in [('Ändern', BackButton), ('War dort', null), ('Termin steht', null)]) {
      await tap(tester, find.text('War dort'));
      await tap(tester, find.text('Heute'));
      expect(find.text('Rückgängig'), findsOneWidget, reason: button);
      await tap(tester, find.text(button));
      expect(find.text('Rückgängig'), findsNothing, reason: button);
      back == null ? await tester.tapAt(const Offset(20, 20)) : await tester.tap(find.byType(back));
      await settle(tester);
    }
  });

  testWidgets('ein neues Datum oder ein neuer Abstand beendet die Ruhe, ein neuer Name nicht', (tester) async {
    late String id;
    await tester.runAsync(() async {
      await db.dropCheckup((await db.liveCheckups()).single.id);
      await db.addCheckup(
        const CheckupsCompanion(title: Value('Ohrenarzt'), lastDay: Value('2026-01-10'), months: Value(6)),
      );
      id = (await db.liveCheckups()).single.id;
    });
    Future<void> quiet() => tester.runAsync(() => db.quietCheckup(id, '2036-02-09'));
    Future<void> edit(Future<void> Function() change) async {
      await quiet();
      await open(tester);
      await tap(tester, find.text('Ändern'));
      await change();
      await tap(tester, find.text('Speichern'));
    }

    await edit(() => tester.enterText(find.byType(TextField), 'Ohrenärztin'));
    expect((await only(tester)).quietUntil, '2036-02-09');
    await edit(() async {
      await tap(tester, find.text('Nächstes Datum'));
      await typeDay(tester, daysBefore(day, -10));
    });
    expect((await only(tester)).quietUntil, isNull);
    await tap(tester, find.text('Rückgängig'));
    expect((await only(tester)).quietUntil, '2036-02-09');
    await edit(() => tap(tester, find.text('Jedes Jahr')));
    expect((await only(tester)).quietUntil, isNull);
    await edit(() => tap(tester, find.text('Weiß ich nicht')));
    expect((await only(tester)).quietUntil, isNull);
  });

  testWidgets('ohne Abstand sagt die Karte, dass sich nichts meldet', (tester) async {
    await dentistLast(tester, daysBefore(day, 100));
    await open(tester);
    expect(find.text('Ohne Abstand, meldet sich nicht'), findsNothing);
    await tester.runAsync(
      () async => db.changeCheckup((await db.liveCheckups()).single.id, const CheckupsCompanion(months: Value(null))),
    );
    await settle(tester);
    expect(find.text('Ohne Abstand, meldet sich nicht'), findsOneWidget);
    // ohne Datum steht schon „Noch kein Datum“ da
    await tester.runAsync(
      () async => db.changeCheckup((await db.liveCheckups()).single.id, const CheckupsCompanion(lastDay: Value(null))),
    );
    await settle(tester);
    expect(find.text('Ohne Abstand, meldet sich nicht'), findsNothing);
  });

  testWidgets('ein eigener Eintrag wird nicht zur zweiten Vorlage', (tester) async {
    await tester.runAsync(() async {
      await db.addCheckup(const CheckupsCompanion(title: Value('Zähne'), lastDay: Value('2026-07-14')));
    });
    await open(tester);
    await tap(tester, find.text('Ändern').last);
    await tester.enterText(find.byType(TextField), 'zahnarzt');
    await tap(tester, find.text('Speichern'));
    expect(find.text('Zahnarzt gibt es schon. Nimm einen anderen Namen.'), findsOneWidget);
    expect([for (final c in await all(tester)) c.title], ['Zahnarzt', 'Zähne']);
    await tester.enterText(find.byType(TextField), 'Augenarzt');
    await tester.pumpAndSettle();
    expect(find.textContaining('gibt es schon'), findsNothing);
    await tap(tester, find.text('Speichern'));
    expect([for (final c in await all(tester)) c.preset], ['dentist', 'eyes']);
  });

  testWidgets('der Kalender markiert den App-Tag, auch vor vier Uhr früh', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(13 * 60))));
    await open(tester);
    await tap(tester, find.text('War dort'));
    await tap(tester, find.text('Anderer Tag'));
    final calendar = tester.widget<CalendarDatePicker>(find.byType(CalendarDatePicker));
    expect(calendar.currentDate, DateTime.parse(daysBefore(day, 1)));
  });

  testWidgets('TalkBack hört, wofür ein Datum steht, und die Tastatur lernt nichts', (tester) async {
    await tester.runAsync(
      () async => db.addCheckup(
        const CheckupsCompanion(title: Value('Ohren'), lastDay: Value('2026-07-14'), nextDay: Value('2027-01-14')),
      ),
    );
    final semantics = tester.ensureSemantics();
    await open(tester);
    await tap(tester, find.text('Ändern').first);
    expect(find.bySemanticsLabel('Zuletzt: ${fullDate('2026-07-14')}'), findsOneWidget);
    expect(find.bySemanticsLabel('Nächstes Datum: ${fullDate('2027-01-14')}'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enableIMEPersonalizedLearning, isFalse);
    semantics.dispose();
  });

  testWidgets('lässt sich der Tag nicht lesen, sagt der Datumsknopf es', (tester) async {
    await open(tester);
    await tap(tester, find.text('Vorsorge'));
    await tester.runAsync(() => db.customStatement('ALTER TABLE settings RENAME TO weg'));
    await tap(tester, find.text('Tag wählen'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.byType(DatePickerDialog), findsNothing);
  });

  testWidgets('eigener Eintrag mit festem Datum, ohne Namen fehlt etwas', (tester) async {
    await open(tester);
    await tap(tester, find.text('Vorsorge'));
    await tap(tester, find.text('Speichern'));
    expect(find.text('Schreib noch dazu, worum es geht.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Ohrenarzt');
    await tap(tester, find.text('Nächstes Datum'));
    await typeDay(tester, daysBefore(day, -10));
    await tap(tester, find.text('Speichern'));
    final own = (await all(tester)).last;
    expect((own.title, own.preset, own.months, own.nextDay), ('Ohrenarzt', null, null, daysBefore(day, -10)));
    expect(find.text('Etwas steht an'), findsOneWidget);
    expect(find.text('Wieder ab ${fullDate(daysBefore(day, -10))}'), findsOneWidget);
  });

  testWidgets('ändern: Abstand, „Weiß ich nicht“, Zukunft, dann scheitert das Speichern', (tester) async {
    await dentistLast(tester, '2026-07-14');
    await open(tester);
    await tap(tester, find.text('Ändern'));
    expect(find.byType(TextField), findsNothing);
    await tap(tester, find.text('Jedes Jahr'));
    await tap(tester, find.text(fullDate('2026-07-14')));
    await typeDay(tester, nextDay(day));
    expect(find.text('Der Tag liegt noch vor dir.'), findsOneWidget);
    await tap(tester, find.text('Weiß ich nicht'));
    await full(tester);
    await tap(tester, find.text('Speichern'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('jedes Jahr'), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('Speichern'));
    final now = await only(tester);
    expect((now.months, now.lastDay), (12, null));
    await tap(tester, find.text('Rückgängig'));
    final back = await only(tester);
    expect((back.months, back.lastDay), (6, '2026-07-14'));
  });

  testWidgets('löschen und zurück', (tester) async {
    await dentistLast(tester, daysBefore(day, 100));
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.text('Vorsorge löschen'));
    expect(find.text('Gelöscht: Zahnarzt'), findsOneWidget);
    expect(await all(tester), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    expect((await only(tester)).lastDay, daysBefore(day, 100));
  });

  testWidgets('Doppeltipp öffnet nur ein Blatt', (tester) async {
    await open(tester);
    final at = tester.getCenter(find.text('War dort'));
    await tester.tapAt(at);
    await tester.tapAt(at);
    await settle(tester);
    expect(find.text('Wann warst du dort?'), findsOneWidget);
  });

  testWidgets('aus zeigt nur den Schalter, an bringt die Einträge zurück', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(healthOn: Value(false))));
    await open(tester);
    expect(find.text('Zahnarzt'), findsNothing);
    expect(find.text(healthOff), findsOneWidget);
    await tap(tester, find.byType(Switch));
    expect(find.text('Zahnarzt'), findsOneWidget);
  });

  testWidgets('nach der Tagesgrenze steht etwas an, ohne dass sich ein Eintrag ändert', (tester) async {
    await tester.runAsync(() async {
      // die Zone steht auf Mittag, mit Tagesbeginn 13 Uhr ist noch gestern
      await db.savePrefs(const SettingsCompanion(dayStartMin: Value(13 * 60)));
      await db.changeCheckup(
        (await db.liveCheckups()).single.id,
        CheckupsCompanion(nextDay: Value(daysBefore(day, -28))),
      );
    });
    await open(tester);
    expect(find.text('Nichts dran'), findsOneWidget);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(4 * 60))));
    await settle(tester);
    expect(find.text('Etwas steht an'), findsOneWidget);
  });

  testWidgets('Zeile für „Heute“: „Später“ gibt 30 Tage Ruhe, der Doppeltipp zählt nicht', (tester) async {
    await dentistLast(tester, daysBefore(day, 200));
    final ask = (await tester.runAsync(() => checkupAsk(db, day)))!;
    var shown = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                CheckupRow(ask: ask, onShow: () => shown++, onLater: () => quietCheckupRow(context, db, ask)),
          ),
        ),
      ),
    );
    expect(find.text('Zeit für einen Zahnarzttermin.'), findsOneWidget);
    await tester.tap(find.text('Später'));
    await settle(tester);
    expect((await only(tester)).quietUntil, isNull);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Ansehen'));
    expect(shown, 1);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await full(tester);
    await tap(tester, find.text('Später'));
    expect(find.text(notSaved), findsOneWidget);
    await space(tester);
    await tap(tester, find.text('Später'));
    final until = daysBefore(day, -30);
    expect((await only(tester)).quietUntil, until);
    expect(await tester.runAsync(() => checkupAsk(db, day)), isNull);
    expect(find.text('Ruhig bis ${fullDate(until)}'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect((await only(tester)).quietUntil, isNull);
  });

  testWidgets('die Seite „Sicherung“ sagt, dass die Akte mitkommt', (tester) async {
    await frame(tester, BackupScreen(db), size: const Size(360, 1400), scale: 2);
    expect(find.text('Mit Hausapotheke, Gesundheitsakte und den Fotos der Akte.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await takePicture(tester, 'akte_sicherung');
  });

  testWidgets('hell, dunkel, 200 %, lange Namen: nichts läuft über, Kontrast und Tippflächen stimmen', (tester) async {
    await tester.runAsync(() async {
      await db.wasThere((await db.liveCheckups()).single.id, daysBefore(day, 170));
      await db.addCheckup(
        CheckupsCompanion(
          title: const Value('Schilddrüsenuntersuchungstermin in der S'),
          nextDay: Value(daysBefore(day, -5)),
          quietUntil: Value(daysBefore(day, -20)),
        ),
      );
      await db.addCheckup(
        const CheckupsCompanion(
          title: Value('Tetanus und Diphtherie'),
          preset: Value('tetanus'),
          lastDay: Value('2020-03-02'),
          months: Value(120),
        ),
      );
    });
    final semantics = tester.ensureSemantics();
    for (final (name, scale, look, size) in [
      ('akte_hell', 1.0, Brightness.light, const Size(360, 1300)),
      ('akte_dunkel', 1.0, Brightness.dark, const Size(360, 1300)),
      ('akte_200', 2.0, Brightness.light, const Size(360, 3000)),
    ]) {
      await open(tester, scale: scale, look: look, size: size);
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, name);
      await tap(tester, find.text('Termin steht').first);
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, '${name}_termin');
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      await tap(tester, find.text('Vorsorge'));
      expect(tester.takeException(), isNull, reason: name);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, '${name}_editor');
    }
    semantics.dispose();
  });
}
