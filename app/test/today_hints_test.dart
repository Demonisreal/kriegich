import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/swap.dart' show Swap;
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/features/wake/wake_screen.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/release.dart';
import 'package:schritt/update/update_run.dart';
import 'package:schritt/update/update_screen.dart';
import 'package:schritt/update/updater.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late FakeWaker waker;
  late FakeUpdater fake;
  late UpdateRun run;
  final keystore = Keystore();
  final noon = DateTime.utc(2026, 12, 22, 12);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    waker = FakeWaker();
    fake = FakeUpdater();
    run = UpdateRun(fake);
    keystore
      ..entries.clear()
      ..sealed.clear()
      ..plugIn();
    rootBundle.clear();
  });
  tearDown(() {
    keystore.unplug();
    run.dispose();
    return db.close();
  });

  group('Suche von selbst', () {
    Future<void> after(String? at) async {
      if (at != null) keystore.entries['update_searched'] = at;
      await run.lookUp(noon);
    }

    for (final (name, at, searches) in [
      ('noch nie', null, true),
      ('vor 23 Stunden', '2026-12-21T13:00:00.000Z', false),
      ('vor 25 Stunden', '2026-12-21T11:00:00.000Z', true),
      ('Uhr zurückgestellt', '2026-12-23T12:00:00.000Z', true),
      ('unlesbar notiert', 'gestern', true),
    ]) {
      test(name, () async {
        await after(at);
        expect(fake.calls, searches ? ['check'] : isEmpty);
        expect(run.stage, searches ? isA<Offer>() : isA<Idle>());
      });
    }

    test('gibt der Keystore den Vermerk nicht her, sucht sie trotzdem', () async {
      keystore.entries.addAll({'update_searched': '2026-12-22T11:00:00.000Z', 'update_shown': '1'});
      keystore.sealed.addAll(['update_searched', 'update_shown']);
      await run.lookUp(noon);
      expect(fake.calls, ['check']);
      expect(run.stage, isA<Offer>());
    });

    test('scheitert sie, bleibt es still und der nächste Start versucht es wieder', () async {
      fake.checkFails = const UpdateError(Hitch.offline);
      await run.lookUp(noon);
      expect(run.stage, isA<Idle>());
      expect(keystore.entries, isEmpty);
      fake.checkFails = null;
      await run.lookUp(noon);
      expect(run.stage, isA<Offer>());
    });

    test('sucht Mika währenddessen selbst, erfährt er den Fehler', () async {
      fake
        ..checkFails = const UpdateError(Hitch.offline)
        ..holdCheck = Completer();
      final silent = run.lookUp(noon);
      while (run.stage is! Searching) {
        await Future<void>.delayed(Duration.zero);
      }
      await run.search();
      fake.holdCheck!.complete();
      await silent;
      expect(fake.calls, ['check']);
      expect(run.stage, isA<Stopped>());
    });

    test('ein Fund vom vorigen Start zählt weiter, bis die Version drauf ist', () async {
      keystore.entries.addAll({'update_searched': '2026-12-22T11:00:00.000Z', 'update_shown': '13'});
      await run.lookUp(noon);
      expect(fake.calls, isEmpty);
      expect(run.newer, isTrue);
      fake.state = (code: 13, mayInstall: true, metered: false, wakeSoon: false);
      await run.lookUp(noon);
      expect(run.newer, isFalse);
    });

    test('Neuigkeiten nur zur eigenen Version', () async {
      keystore.entries.addAll({
        'update_searched': '2026-12-22T11:00:00.000Z',
        'update_news': '{"code":13,"news":["Sicherung einspielen"]}',
      });
      await run.lookUp(noon);
      expect(run.news, isNull);
      fake.state = (code: 13, mayInstall: true, metered: false, wakeSoon: false);
      await run.lookUp(noon);
      expect(run.news, ['Sicherung einspielen']);
      await run.closeNews();
      expect(run.news, isNull);
      expect(keystore.entries, isNot(contains('update_news')));
    });
  });

  test('ein kaputter Vermerk hält die Suche nicht auf', () async {
    keystore.entries['update_news'] = '{';
    await run.lookUp(noon);
    expect(run.stage, isA<Offer>());
  });

  group('Heute', () {
    String day() => todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> seed(WidgetTester tester, {bool alarm = false, int since = 0}) => tester.runAsync(() async {
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.setGoal(1, daysBefore(day(), since));
      await db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day())),
        const [],
      );
      if (!alarm) return;
      final kettle = await db.saveTarget(
        name: 'Wasserkocher',
        refs: [
          for (var i = 0; i < 3; i++)
            RefDraft(
              id: newId(),
              thumbPath: 'wake/thumbs/$i.jpg',
              embedding: Float32List.fromList([i.toDouble(), 1, 2]),
              model: 'mnv2-1',
            ),
        ],
        threshold: 0.7,
      );
      await db.saveAlarm(
        AlarmsCompanion(timeMin: const Value(390), weekdays: const Value(127), targetId: Value(kettle)),
      );
    });

    Future<void> show(WidgetTester tester, {Swap? swap, Brightness look = Brightness.light, double scale = 1}) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(look),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Shell(
              db: db,
              notifier: notifier,
              calendars: FakeCalendars(),
              unlocker: FakeUnlocker(),
              replanner: Replanner(
                db,
                notifier,
                FakeCalendars(),
                waker: waker,
                vision: FakeVision(),
                dir: Directory.systemTemp,
              ),
              updates: run,
              swap: swap,
              now: () => berlin(day(), 7),
              boegen: () async => const [],
            ),
          ),
        ),
      );
      await settle(tester);
    }

    Future<void> tap(WidgetTester tester, String word) async {
      if (find.text(word).evaluate().isEmpty) {
        await tester.scrollUntilVisible(find.text(word), 120, scrollable: find.byType(Scrollable).first);
      }
      await tester.ensureVisible(find.text(word));
      await tester.pumpAndSettle();
      await tester.tap(find.text(word));
      await settle(tester);
    }

    testWidgets('nach dem Einspielen steht einmal, wie es ausging', (tester) async {
      await seed(tester);
      await show(tester, swap: Swap.done);
      expect(find.text('Deine Einträge sind wieder da.'), findsOneWidget);
      await tap(tester, 'Schließen');
      expect(find.text('Deine Einträge sind wieder da.'), findsNothing);

      // der Satz bleibt, auch wenn gleich danach etwas in die Akte kommt
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(healthOn: Value(true))));
      await show(tester, swap: Swap.done);
      const without = 'Deine Einträge sind wieder da. In der Gesundheitsakte steht noch nichts.';
      expect(find.text(without), findsOneWidget);
      await tester.runAsync(
        () => db.addCheckup(const CheckupsCompanion(title: Value('Sehtest'), lastDay: Value('2026-12-01'))),
      );
      await settle(tester);
      expect(find.text(without), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await show(tester, swap: Swap.done);
      expect(find.text('Deine Einträge sind wieder da, auch die Gesundheitsakte.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      keystore.entries['health_left'] = 'true';
      await show(tester, swap: Swap.healthLeft);
      expect(
        find.text(
          'Deine Einträge sind wieder da. Die Gesundheitsakte ließ sich nicht ganz übernehmen. '
          'Die alte Datei bleibt auf dem Handy.',
        ),
        findsOneWidget,
      );
      expect(keystore.entries, contains('health_left'));
      await tap(tester, 'Schließen');
      expect(find.textContaining('Gesundheitsakte'), findsNothing);
      expect(keystore.entries, isNot(contains('health_left')));
      await tester.pumpWidget(const SizedBox());
      // fehlt beides, kommt der zweite Satz gleich nach dem ersten
      keystore.entries.addAll({'health_left': 'true', 'join_left': 'true'});
      await show(tester, swap: Swap.healthLeft);
      expect(find.textContaining('Bergtour, Hütte'), findsNothing);
      await tap(tester, 'Schließen');
      await settle(tester);
      expect(
        find.text(
          'Deine Einträge sind wieder da. Bergtour, Hütte, Schlaf, Puls, Training, Wege oder Hausapotheke ließen sich nicht ganz übernehmen. '
          'Heb die Sicherung auf, die alte Datei bleibt auf dem Handy.',
        ),
        findsOneWidget,
      );
      await tap(tester, 'Schließen');
      expect(find.textContaining('Bergtour, Hütte'), findsNothing);
      expect(keystore.entries, isNot(contains('join_left')));
      await tester.pumpWidget(const SizedBox());
      await show(tester, swap: Swap.unusable);
      expect(find.text('Das Einspielen hat nicht geklappt. Deine Einträge sind unverändert.'), findsOneWidget);
    });

    testWidgets('neues Handy mit Wecker: fragt nach Benachrichtigungen, auch ohne Erinnerungen', (tester) async {
      await seed(tester, alarm: true);
      notifier.allowed = false;
      await show(tester);
      expect(find.textContaining('Damit du deinen Wecker siehst und ausschalten kannst'), findsOneWidget);
    });

    testWidgets('ohne Wecker und Erinnerungen fragt niemand', (tester) async {
      await seed(tester);
      notifier.allowed = false;
      await show(tester);
      expect(find.byType(BottomSheet), findsNothing);
    });

    testWidgets('fehlt dem Wecker ein Recht, führt eine Zeile hin, auch an einem ruhigen Tag', (tester) async {
      await seed(tester, alarm: true);
      waker.full = false;
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(notifyAsked: Value(true)));
        await db.addTokenEvent(TokenKind.quiet, forDay: day(), onDay: day());
      });
      await show(tester);
      const line = 'Dein Wecker darf noch nicht alles. Vielleicht siehst du ihn dann nicht.';
      expect(find.text(line), findsOneWidget);
      expect(find.text('Doch etwas machen'), findsOneWidget);
      await tap(tester, 'Wecker ansehen');
      expect(find.byType(WakeScreen).hitTestable(), findsOneWidget);
      await tap(tester, 'Heute');
      await tap(tester, 'Nein danke');
      expect(find.text(line), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(find.text(line), findsNothing);
    });

    testWidgets('die Zeile nennt das Schlimmste, das passieren kann', (tester) async {
      await seed(tester, alarm: true);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(notifyAsked: Value(true))));
      waker
        ..full = false
        ..camera = false;
      notifier.allowed = false;
      await show(tester);
      expect(find.textContaining('öffne Kriegich zum Ausschalten.'), findsOneWidget);

      notifier.allowed = true;
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(find.textContaining('nur über „Geht heute nicht“ aus.'), findsOneWidget);

      waker.dnd = false;
      await tester.pumpWidget(const SizedBox());
      await show(tester);
      expect(find.textContaining('Vielleicht klingelt er dann nicht.'), findsOneWidget);
    });

    testWidgets('darf Kriegich nicht über andere Apps, steht das auch auf „Heute“', (tester) async {
      await seed(tester, alarm: true);
      waker.overlay = false;
      await show(tester);
      expect(
        find.text('Benutzt du dein Handy gerade, hörst du deinen Wecker nur. Ihm fehlt noch ein Recht.'),
        findsOneWidget,
      );
      await tap(tester, 'Wecker ansehen');
      expect(find.byType(WakeScreen).hitTestable(), findsOneWidget);
    });

    testWidgets('mit allen Rechten fehlt die Zeile', (tester) async {
      await seed(tester, alarm: true);
      await show(tester);
      expect(find.text('Wecker ansehen'), findsNothing);
    });

    testWidgets('„Neue Version da“ führt zum Update und schweigt nach „Nein danke“', (tester) async {
      await seed(tester);
      await show(tester);
      expect(find.text('Neue Version da.'), findsNothing);
      await tester.runAsync(() => run.lookUp(noon));
      await settle(tester);
      expect(find.text('Neue Version da.'), findsOneWidget);
      await tap(tester, 'Ansehen');
      expect(find.byType(UpdateScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tap(tester, 'Nein danke');
      expect(find.text('Neue Version da.'), findsNothing);
    });

    testWidgets('„Was ist neu“ steht einmal da', (tester) async {
      keystore.entries['update_news'] = '{"code":12,"news":["Sicherung einspielen","Weckmusik"]}';
      fake.release = const Release(code: 12, name: '1.0.12', file: 'schritt-12.apk', size: 1, sha256: 'ab');
      await seed(tester);
      await tester.runAsync(() => run.lookUp(noon));
      await show(tester);
      expect(find.text('Kriegich ist aktualisiert.'), findsOneWidget);
      await tap(tester, 'Was ist neu');
      expect(find.text('Weckmusik'), findsOneWidget);
      expect(find.text('Kriegich ist aktualisiert.'), findsNothing);
      expect(keystore.entries, isNot(contains('update_news')));
    });

    testWidgets('ohne Neuigkeiten bleibt nur „Schließen“', (tester) async {
      keystore.entries['update_news'] = '{"code":12,"news":[]}';
      fake.checkFails = const UpdateError(Hitch.offline);
      await seed(tester);
      await tester.runAsync(() => run.lookUp(noon));
      await show(tester);
      expect(find.text('Was ist neu'), findsNothing);
      await tap(tester, 'Schließen');
      expect(find.text('Kriegich ist aktualisiert.'), findsNothing);
    });

    for (final (kind, look, scale, size) in [
      ('hell', Brightness.light, 1.0, const Size(412, 892)),
      ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
      ('200', Brightness.light, 2.0, const Size(320, 640)),
    ]) {
      testWidgets('alle Zeilen auf einmal und das Sheet, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        keystore.entries['update_news'] = '{"code":12,"news":["Sicherung einspielen","Weckmusik vom Handy"]}';
        await seed(tester, alarm: true);
        waker.dnd = false;
        notifier.allowed = false;
        await tester.runAsync(() => run.lookUp(noon));
        await show(tester, swap: Swap.done, look: look, scale: scale);
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'heute_benachrichtigungen_$kind');
        await tester.runAsync(() => db.savePrefs(const SettingsCompanion(notifyAsked: Value(true))));
        await tester.binding.handlePopRoute();
        await settle(tester);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, 'heute_$kind');
        await tap(tester, 'Was ist neu');
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'heute_was_ist_neu_$kind');
        semantics.dispose();
      });
    }

    const save = 'Sicherung speichern';

    testWidgets('nach 30 Tagen ohne Sicherung steht eine Zeile da, „Später“ gilt eine Woche', (tester) async {
      await seed(tester, since: 30);
      await show(tester);
      expect(find.text(save), findsOneWidget);
      await tap(tester, 'Später');
      expect(find.text(save), findsNothing);
      await tester.runAsync(() async {
        expect(await db.backupDue(daysBefore(day(), -6)), isFalse);
        expect(await db.backupDue(daysBefore(day(), -7)), isTrue);
      });
    });

    testWidgets('vorher steht nichts da', (tester) async {
      await seed(tester, since: 29);
      await show(tester);
      expect(find.text(save), findsNothing);
    });

    testWidgets('eine neue Version geht vor, und an einem Tag ohne Erinnerungen wartet die Zeile', (tester) async {
      await seed(tester, since: 40);
      await tester.runAsync(() => run.lookUp(noon));
      await show(tester);
      expect(find.text('Neue Version da.'), findsOneWidget);
      expect(find.text(save), findsNothing);
      await tap(tester, 'Nein danke');
      expect(find.text(save), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      run = UpdateRun(FakeUpdater());
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day(), onDay: day()));
      await show(tester);
      expect(find.text(save), findsNothing);
    });

    test('die Frist überlebt das Aufräumen der Hinweise', () async {
      await db.setGoal(1, '2026-10-01');
      await db.quietBackup('2026-12-01');
      await db.dismissHint('2026-12-20', 'week-row');
      expect(await db.backupDue('2026-12-30'), isFalse);
      await db.dismissHint('2027-01-02', 'week-row');
      expect(await db.backupDue('2027-01-02'), isTrue);
    });

    testWidgets('an einem Tag ohne Erinnerungen wartet beides', (tester) async {
      keystore.entries['update_news'] = '{"code":12,"news":["Weckmusik"]}';
      await seed(tester);
      await tester.runAsync(() async {
        await db.addTokenEvent(TokenKind.quiet, forDay: day(), onDay: day());
        await run.lookUp(noon);
      });
      await show(tester);
      expect(run.newer, isTrue);
      expect(find.text('Neue Version da.'), findsNothing);
      expect(find.text('Kriegich ist aktualisiert.'), findsNothing);
      expect(keystore.entries, contains('update_news'));
    });
  });
}
