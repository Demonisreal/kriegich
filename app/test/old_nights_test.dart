import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/naps.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/history/history.dart';
import 'package:schritt/features/settings/export.dart';
import 'package:schritt/features/signs/signs.dart';
import 'package:schritt/features/sleep/labels.dart';
import 'package:schritt/features/sleep/nights_part.dart';
import 'package:schritt/features/sleep/older_nights_screen.dart';
import 'package:schritt/features/sleep/sleep_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/comeback.dart';
import 'package:schritt/src/rust/api/signs.dart' show SignKind;
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes;
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/samsung.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// ein Dienstag
const day = '2026-12-08';

String _utc(DateTime at) => '${at.toUtc().toIso8601String().substring(0, 19).replaceFirst('T', ' ')}.000';

// je Tag eine Nacht von 23:00 bis 06:30, von 02:00 bis 02:15 wach
SamsungFile samsungFile(List<String> days, {bool staged = true}) {
  const sleep = 'com.samsung.health.sleep';
  String nights() => [
    'com.samsung.shealth.sleep,1,14',
    '$sleep.start_time,$sleep.end_time,$sleep.datauuid',
    for (final d in days) '${_utc(berlin(daysBefore(d, 1), 23))},${_utc(berlin(d, 6, 30))},$d,',
  ].join('\n');
  String stages() => [
    'com.samsung.health.sleep_stage,1,3',
    'start_time,end_time,sleep_id,stage',
    for (final d in days) '${_utc(berlin(d, 2))},${_utc(berlin(d, 2, 15))},$d,40001,',
  ].join('\n');
  return (sleep: utf8.encode(nights()), stages: staged ? utf8.encode(stages()) : null);
}

class FakeSamsung implements SamsungSource {
  SamsungFile? file;
  Object? broken;
  // hält das Lesen an, solange der Test es will
  Completer<void>? hold;
  final picked = <SamsungFrom>[];
  var stops = 0;

  @override
  Future<SamsungFile?> pick(SamsungFrom from) async {
    picked.add(from);
    await hold?.future;
    if (broken case final e?) throw e;
    return file;
  }

  @override
  Future<void> stop() async => stops++;
}

void main() {
  late DatedDb db;
  late FakeSamsung samsung;
  tzdata.initializeTimeZones();
  final now = berlin(day, 9);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true)));
    samsung = FakeSamsung();
  });
  tearDown(() => db.close());

  Future<List<SleepRow>> rows() => db.select(db.sleep).get();
  Future<OldNights> read(List<String> days) async {
    samsung.file = samsungFile(days);
    return (await readOldNights(db, samsung, SamsungFrom.folder, now: now))!;
  }

  Future<int> take(List<String> days) async => (await db.saveOldSleep((await read(days)).missing)).nights.length;

  WatchNight ofWatch(String d, {int from = 23, int to = 6}) => WatchNight(
    day: d,
    bedAtMs: berlin(daysBefore(d, 1), from).millisecondsSinceEpoch,
    upAtMs: berlin(d, to).millisecondsSinceEpoch,
    minutes: 400,
    awakeMin: 20,
  );

  group('Eintragen', () {
    test('eine Nacht steht da wie von der Uhr', () async {
      expect(await take(['2019-06-04']), 1);
      final n = (await rows()).single;
      expect((n.day, n.minutes, n.awakeMin, n.watchMin, n.source), ('2019-06-04', 435, 15, 435, SleepSource.watch));
      expect((n.bedAt, n.upAt), (berlin('2019-06-03', 23), berlin('2019-06-04', 6, 30)));
      expect(n.latencyMin ?? n.wakings ?? n.rested, isNull);
    });

    test('zweimal einlesen ändert nichts', () async {
      final days = [for (var i = 1; i < 40; i++) daysBefore(day, i)];
      expect(await take(days), 39);
      final before = await rows();
      expect((await read(days)).missing.nights, isEmpty);
      expect(await take(days), 0);
      expect(await rows(), before);
    });

    test('nur Tage, zu denen gar nichts dasteht', () async {
      String back(int i) => daysBefore(day, i);
      await db.saveWatchNights([ofWatch(back(1))]);
      await db.saveSleepDiary(
        back(2),
        SleepTimes(
          bedAtMs: berlin(back(3), 23).millisecondsSinceEpoch,
          upAtMs: berlin(back(2), 6).millisecondsSinceEpoch,
          minutes: 300,
        ),
      );
      await db.into(db.sleep).insert(SleepCompanion.insert(id: 'g', day: back(3), minutes: 390, updatedAt: now));
      await db.saveWatchNights([ofWatch(back(4))]);
      await db.restoreSleep(back(4), null);
      final before = await rows();

      final found = await read([for (var i = 0; i < 6; i++) back(i)]);
      expect(found.all, 6);
      expect([for (final n in found.missing.nights) n.day], [back(5), day]);
      expect((await db.saveOldSleep(found.missing)).nights, hasLength(2));
      expect((await rows()).where((r) => before.any((b) => b.id == r.id)), unorderedEquals(before));
    });

    test('kam die Uhr nach dem Einlesen, bleibt ihre Nacht', () async {
      final found = await read([daysBefore(day, 1), daysBefore(day, 2)]);
      await db.saveWatchNights([ofWatch(daysBefore(day, 1))]);
      expect((await db.saveOldSleep(found.missing)).nights, hasLength(1));
      expect((await db.dayLog(daysBefore(day, 1))).$2!.minutes, 400);
    });

    test('dieselbe Nacht am Nachbartag kommt nach einer Reise nicht noch mal', () async {
      final moved = ofWatch(daysBefore(day, 1));
      await db.saveWatchNights([
        WatchNight(day: daysBefore(day, 2), bedAtMs: moved.bedAtMs, upAtMs: moved.upAtMs, minutes: 400, awakeMin: 20),
      ]);
      expect((await read([daysBefore(day, 1)])).missing.nights, isEmpty);
    });

    test('danach bringt die Uhr dieselbe Nacht nicht doppelt, und gelöscht bleibt gelöscht', () async {
      await take([day, daysBefore(day, 1)]);
      await db.restoreSleep(daysBefore(day, 1), null);
      await db.saveWatchNights([ofWatch(day), ofWatch(daysBefore(day, 1))]);
      expect((await rows()).where((r) => r.deletedAt == null).map((r) => (r.day, r.minutes)), [(day, 400)]);
    });

    test('scheitert das Speichern, steht keine einzige da', () async {
      final found = await read([for (var i = 0; i < 5; i++) daysBefore(day, i)]);
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE INSERT ON sleep WHEN NEW.day = '${daysBefore(day, 2)}' "
        "BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
      await expectLater(db.saveOldSleep(found.missing), throwsA(anything));
      expect(await rows(), isEmpty);
    });
  });

  group('Datei', () {
    test('nichts gewählt, falsche Tabelle, ohne Phasen', () async {
      expect(await readOldNights(db, samsung, SamsungFrom.zip, now: now), isNull);
      final good = samsungFile([day]);
      for (final (file, table) in [
        ((sleep: good.stages!, stages: null), SamsungTable.sleep),
        ((sleep: good.sleep, stages: good.sleep), SamsungTable.stages),
      ]) {
        samsung.file = file;
        await expectLater(
          readOldNights(db, samsung, SamsungFrom.zip, now: now),
          throwsA(isA<SamsungRefused>().having((e) => (e.why, e.table), 'Grund', (SamsungFault.unfit, table))),
        );
      }
      samsung.file = samsungFile([day], staged: false);
      final found = (await readOldNights(db, samsung, SamsungFrom.zip, now: now))!;
      expect(
        (found.staged, found.missing.nights.single.minutes, found.missing.nights.single.awakeMin),
        (false, 450, 0),
      );
    });

    test('der Kanal liest Tabellen und Gründe so, wie Kotlin sie schickt', () async {
      const channel = MethodChannel('schritt/samsung');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final calls = <String>[];
      Object? answer;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (answer case final PlatformException e) throw e;
        return answer;
      });
      const source = SamsungHealth();
      expect(await source.pick(SamsungFrom.folder), isNull);
      answer = {
        'sleep': Uint8List.fromList([1]),
      };
      final file = (await source.pick(SamsungFrom.zip))!;
      expect(file.sleep, [1]);
      expect(file.stages, isNull);
      for (final (code, details, why, table) in [
        ('missing', null, SamsungFault.missing, null),
        ('tooBig', 'stages', SamsungFault.tooBig, SamsungTable.stages),
        ('unreadable', 'sleep', SamsungFault.unreadable, SamsungTable.sleep),
        ('error', null, SamsungFault.unreadable, null),
      ]) {
        answer = PlatformException(code: code, details: details);
        await expectLater(
          source.pick(SamsungFrom.zip),
          throwsA(isA<SamsungRefused>().having((e) => (e.why, e.table), code, (why, table))),
        );
      }
      answer = null;
      await source.stop();
      expect(calls, ['folder', 'zip', 'zip', 'zip', 'zip', 'zip', 'stop']);
    });
  });

  group('Viele alte Nächte', () {
    final since = [for (var i = 1; i < 3100; i++) daysBefore(day, i)];

    test('Verlauf, Zeichen, Wiedereinstieg und Export', () async {
      final first = daysBefore(day, 20);
      await db.setGoal(1, first);
      await db.savePrefs(const SettingsCompanion(signsOn: Value(true)));
      await db.saveSign(kind: SignKind.sleepShort, bound: 480, days: 3, today: first);
      final hints = SignsHints(db);
      expect(await hints.load(day, comeback: false), isNull);

      expect(await take(since), since.length);
      expect(await db.firstDay(), first);
      final all = (await loadHistory(db, day, HistoryRange.all))!;
      expect((all.from, all.sleep.length), (first, 20));
      // ein Hinweis, nicht einer je alter Nacht
      expect((await hints.load(day, comeback: false))!.ids, hasLength(1));
      // sonst fragte „Heute“ nach acht Jahren Pause
      expect(await db.traces(''), isEmpty);
      expect(comeback(today: day, traces: await db.traces('')), isFalse);
      final csv = (await exportCsvTexts(db, day)).values.single;
      expect(RegExp('von der Uhr').allMatches(csv), hasLength(since.length));
      expect((await sleepStatus(db, now: now)).text, isNot(contains(lastNightHeading)));
    });

    test('im Abgleich ist jede Nacht ein Eintrag', () async {
      await db.customStatement("UPDATE sync_state SET phase = 'active', epoch = 'e'");
      await take(since.take(500).toList());
      final waiting = await db.customSelect("SELECT count(*) AS n FROM outbox WHERE tbl = 'sleep'").getSingle();
      expect(waiting.read<int>('n'), 500);
    });
  });

  group('Blatt', () {
    Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

    Future<void> calm(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> tap(WidgetTester tester, String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await calm(tester);
    }

    Future<void> open(
      WidgetTester tester, {
      Brightness look = Brightness.light,
      double scale = 1,
      Size size = const Size(412, 892),
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('de')],
          builder: (context, page) => RepaintBoundary(
            key: pictureFrame,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(scale)),
              child: page!,
            ),
          ),
          home: SleepScreen(db: db, onWake: () {}, samsung: samsung, now: () => now),
        ),
      );
      await settled(tester, db);
      await settled(tester, db);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }

    testWidgets('lesen, ansehen, eintragen', (tester) async {
      samsung.file = samsungFile([for (var i = 0; i < 10; i++) daysBefore(day, i), '2019-06-04']);
      await open(tester);
      await tap(tester, readOld);
      expect(find.text(readOldHow), findsOneWidget);
      await tap(tester, 'Ordner auswählen');
      expect(samsung.picked, [SamsungFrom.folder]);
      expect(find.text('11 Nächte seit Juni 2019 gefunden, die noch fehlen.'), findsOneWidget);
      expect(find.text(oldWithoutStages), findsNothing);
      // ohne den Tipp steht noch nichts da
      expect(await run(tester, rows), isEmpty);
      await tap(tester, 'Eintragen');
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('11 Nächte eingetragen.'), findsOneWidget);
      expect(find.text('Im Schnitt 7\u00a0h\u00a015'), findsOneWidget);
      expect(await run(tester, rows), hasLength(11));
      await tap(tester, 'Ansehen');
      expect(find.byType(OlderNightsScreen), findsOneWidget);
      expect(find.text('Juni 2019'), findsOneWidget);
      expect(find.text('Eine Nacht'), findsOneWidget);
      await close(tester);
    });

    testWidgets('ältere Nächte: nach Monaten, nur was zu sehen ist, ein Tipp ändert', (tester) async {
      // dreißig auf der Seite „Schlaf“, 520 davor
      await run(tester, () => take([for (var i = 0; i < 550; i++) daysBefore(day, i)]));
      await open(tester, size: const Size(412, 2300));
      await tap(tester, seeOlder);
      final list = find.byType(OlderNightsScreen);
      Finder inside(Finder f) => find.descendant(of: list, matching: f);
      expect(inside(find.text('November 2026')), findsOneWidget);
      expect(inside(find.text('Im Schnitt 7\u00a0h\u00a015, 8 Nächte')), findsOneWidget);
      // die Nacht der Zeitumstellung ist eine Stunde länger
      expect(inside(find.text('Im Schnitt 7\u00a0h\u00a017, 31 Nächte')), findsOneWidget);
      final first = tester.widget<NightRow>(inside(find.byType(NightRow)).first);
      expect(first.slept.day, daysBefore(day, 30));
      expect(inside(find.byType(NightRow)).evaluate().length, lessThan(60));

      await tester.scrollUntilVisible(
        find.text('Juni 2025'),
        1500,
        scrollable: inside(find.byType(Scrollable)).first,
        maxScrolls: 100,
      );
      expect(inside(find.byType(NightRow)).evaluate().length, lessThan(60));
      final last = daysBefore(day, 549);
      await tester.scrollUntilVisible(
        find.byKey(ValueKey(last)),
        1500,
        scrollable: inside(find.byType(Scrollable)).first,
        maxScrolls: 100,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(last)));
      await calm(tester);
      expect(find.widgetWithText(BottomSheet, nightTo(last, day)), findsOneWidget);
      expect(nightTo(last, day), endsWith(' 2025'));
      await tap(tester, 'Eintrag löschen');
      expect(find.byKey(ValueKey(last)), findsNothing);
      await tap(tester, 'Rückgängig');
      expect((await run(tester, () => db.dayLog(last))).$2!.minutes, 435);
      await close(tester);
    });

    testWidgets('ohne ältere Nächte fehlen Knopf und Weg in der Snackbar', (tester) async {
      samsung.file = samsungFile([for (var i = 0; i < 30; i++) daysBefore(day, i)]);
      await open(tester, size: const Size(412, 2300));
      await tap(tester, readOld);
      await tap(tester, 'Ordner auswählen');
      await tap(tester, 'Eintragen');
      expect(find.text('30 Nächte eingetragen.'), findsOneWidget);
      expect(find.text('Ansehen'), findsNothing);
      expect(find.text(readOld), findsOneWidget);
      expect(find.text(seeOlder), findsNothing);
      await run(tester, () => take([daysBefore(day, 30)]));
      await settled(tester, db);
      await settled(tester, db);
      expect(find.text(seeOlder), findsOneWidget);
      await close(tester);
    });

    testWidgets('„Doch nicht“ trägt nichts ein, eine einzelne Nacht steht mit Datum da', (tester) async {
      samsung.file = samsungFile(['2019-06-04'], staged: false);
      await open(tester);
      await tap(tester, readOld);
      await tap(tester, 'ZIP-Datei auswählen');
      expect(samsung.picked, [SamsungFrom.zip]);
      expect(find.text('Die Nacht zum 4.\u00a0Juni 2019 fehlt noch.'), findsOneWidget);
      expect(find.text(oldWithoutStages), findsOneWidget);
      await tap(tester, 'Doch nicht');
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(await run(tester, rows), isEmpty);
      await close(tester);
    });

    testWidgets('jedes Ende ohne neue Nächte sagt, was war, und lässt noch mal wählen', (tester) async {
      await run(tester, () => take([day]));
      await open(tester);
      await tap(tester, readOld);
      final good = samsungFile([day]);
      for (final (file, broken, said) in [
        (null, null, oldStopped),
        (good, null, oldNothingNew),
        (samsungFile([]), null, oldNoNights),
        ((sleep: good.stages!, stages: null), null, 'Die Tabelle mit deinem Schlaf sieht anders aus als erwartet'),
        (null, const SamsungRefused(SamsungFault.missing), 'In diesem Ordner fehlt die Tabelle mit deinem Schlaf'),
        (
          null,
          const SamsungRefused(SamsungFault.tooBig, SamsungTable.stages),
          'Die Tabelle mit den Schlafphasen ist zu groß',
        ),
        (null, const SamsungRefused(SamsungFault.unreadable), 'Der Ordner ließ sich nicht lesen'),
        (null, StateError('kaputt'), 'Der Ordner ließ sich nicht lesen'),
      ]) {
        samsung
          ..file = file
          ..broken = broken;
        await tap(tester, 'Ordner auswählen');
        expect(find.textContaining(said), findsOneWidget, reason: said);
        expect(find.text('Eintragen'), findsNothing);
      }
      samsung.broken = const SamsungRefused(SamsungFault.missing);
      await tap(tester, 'ZIP-Datei auswählen');
      expect(find.textContaining('Nimm die ZIP-Datei'), findsOneWidget);
      expect(await run(tester, rows), hasLength(1));
      await close(tester);
    });

    testWidgets('abgebrochen kommt nichts mehr nach, auch nicht nach dem Schließen', (tester) async {
      final hold = samsung.hold = Completer();
      samsung.file = samsungFile([day]);
      await open(tester);
      await tap(tester, readOld);
      await tap(tester, 'Ordner auswählen');
      expect(find.text(oldReading), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Ordner auswählen'), findsNothing);
      await tap(tester, 'Abbrechen');
      expect((find.text(oldStopped).evaluate().length, samsung.stops), (1, 1));
      hold.complete();
      await calm(tester);
      expect(find.text(oldStopped), findsOneWidget);
      expect(find.text('Eintragen'), findsNothing);

      samsung.hold = Completer();
      await tap(tester, 'Ordner auswählen');
      await tester.tapAt(const Offset(200, 20));
      await calm(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(samsung.stops, 2);
      samsung.hold!.complete();
      await calm(tester);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('scheitert das Speichern, bleibt das Blatt stehen und der zweite Tipp geht', (tester) async {
      samsung.file = samsungFile([day, daysBefore(day, 1)]);
      await open(tester);
      await run(
        tester,
        () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON sleep BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, readOld);
      await tap(tester, 'Ordner auswählen');
      await tap(tester, 'Eintragen');
      expect(find.text(notSaved), findsOneWidget);
      await run(tester, () => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, 'Eintragen');
      expect(find.text('2 Nächte eingetragen.'), findsOneWidget);
      await close(tester);
    });

    for (final (kind, look, scale, width) in [
      ('hell', Brightness.light, 1.0, 412.0),
      ('dunkel', Brightness.dark, 1.0, 360.0),
      ('200', Brightness.light, 2.0, 360.0),
    ]) {
      testWidgets('Tippflächen, Kontrast, Namen für TalkBack: $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        Future<void> check(String name) async {
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await takePicture(tester, 'alt_${name}_$kind');
        }

        await open(tester, look: look, scale: scale, size: Size(width, 892));
        await tester.ensureVisible(find.text(readOld));
        await tester.pumpAndSettle();
        await check('seite');
        await tap(tester, readOld);
        await check('anfang');
        final hold = samsung.hold = Completer();
        await tap(tester, 'ZIP-Datei auswählen');
        await check('liest');
        samsung.broken = const SamsungRefused(SamsungFault.missing);
        hold.complete();
        await calm(tester);
        await check('fehlt');
        samsung
          ..broken = null
          ..file = samsungFile([for (var i = 0; i < 500; i++) daysBefore(day, i * 6)], staged: false);
        await tap(tester, 'Ordner auswählen');
        expect(
          tester.getSemantics(find.textContaining('500 Nächte')),
          isSemantics(label: '500 Nächte seit September 2018 gefunden, die noch fehlen.', isLiveRegion: true),
        );
        await check('gefunden');
        await tap(tester, 'Eintragen');
        await tap(tester, 'Ansehen');
        await check('liste');
        expect(find.bySemanticsLabel(RegExp(r'^November 2026\nIm Schnitt')), findsOneWidget);
        semantics.dispose();
        await close(tester);
      });
    }
  });
}
