import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/sleep_plan.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/history/review_screen.dart';
import 'package:schritt/features/history/sleep_diary.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/sleep/labels.dart';
import 'package:schritt/features/sleep/sleep_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/sleep_plan.dart';
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const day = '2026-12-08';
const long = 'Beispiel für eine eigene Regel, die das Feld ganz ausfüllt, 60';

void main() {
  late AppDb db;
  late DateTime now;
  late int woke;
  late List<int> asked;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(sleepOn: Value(true), sleepDiaryOn: Value(true), sleepPlanOn: Value(true)),
    );
    now = berlin(day, 9);
    woke = 0;
    asked = [];
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  // 23:00 bis 08:00, Nacht auf den Tag vor back Tagen
  Future<void> night(int back, {int upMin = 480, int inBed = 540, int slept = 480, bool own = true, int? rested}) {
    final d = daysBefore(day, back);
    final up = berlin(d, upMin ~/ 60, upMin % 60);
    return db.saveSleepDiary(
      d,
      SleepTimes(
        bedAtMs: up.subtract(Duration(minutes: inBed)).millisecondsSinceEpoch,
        upAtMs: up.millisecondsSinceEpoch,
        minutes: slept,
      ),
      own: own,
      rested: rested,
    );
  }

  Future<void> nights(WidgetTester tester, int n, {int from = 0, int slept = 480, int? rested}) =>
      run(tester, () async {
        for (var i = from; i < from + n; i++) {
          await night(i, slept: slept, rested: rested);
        }
      });

  Future<String> begin(WidgetTester tester, {int back = 0, int up = 1230, List<String> rules = const []}) => run(
    tester,
    () => db.startProgram(
      day: daysBefore(day, back),
      until: daysBefore(day, back - 41),
      up: up,
      floor: 540,
      rules: rules,
    ),
  );

  Future<SleepProgram?> running(WidgetTester tester) => run(tester, () => db.runningProgram());

  Future<void> open(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 3200),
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
        home: const Scaffold(body: Text('Mehr')),
      ),
    );
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) => SleepScreen(db: db, onWake: () => woke++, onNewAlarm: asked.add, now: () => now),
          ),
        );
    await settled(tester, db);
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  Future<void> undo(WidgetTester tester) async {
    await tester.tap(find.text('Rückgängig'));
    await settled(tester, db);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Future<void> block(WidgetTester tester, String on, String table) => run(
    tester,
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );

  // die Zeitwahl hat nur das Zifferblatt, deshalb gibt der Test die Uhrzeit direkt zurück
  Future<void> dial(WidgetTester tester, int hour, int minute) async {
    await tap(tester, find.text(ownTime));
    final dialog = tester.widget<TimePickerDialog>(find.byType(TimePickerDialog));
    expect(dialog.initialEntryMode, TimePickerEntryMode.dialOnly);
    expect(find.byType(TimePickerDialog).evaluate(), hasLength(1));
    Navigator.pop(tester.element(find.byType(TimePickerDialog)), TimeOfDay(hour: hour, minute: minute));
    await settled(tester, db);
  }

  final startButton = find.widgetWithText(FilledButton, 'Anfangen');

  testWidgets('vier eigene Nächte: kein „Anfangen“, keine Zeiten', (tester) async {
    await nights(tester, 4, from: 1);
    await run(tester, () => night(0, own: false));
    await open(tester);
    expect(find.text(notStarted), findsOneWidget);
    expect(find.text('Noch eine Nacht mit deinen Zeiten, dann kann es losgehen.'), findsOneWidget);
    expect(startButton, findsNothing);
    // Uhrzeiten nur in den Nächten selbst
    for (final t in tester.widgetList<Text>(find.textContaining(RegExp(r'\d\d:\d\d')))) {
      expect(t.data, matches(RegExp(r'^\d\d:\d\d bis \d\d:\d\d')));
    }
    expect(find.text(watchKnows), findsNothing);
    expect(find.text(praxisHeading), findsOneWidget);
    await tap(tester, find.text(addNight));
    expect(find.text(nightQuestion), findsOneWidget);
    await close(tester);
  });

  testWidgets('leer: drei Sätze davor, die Uhr wird erklärt, sobald sie Nächte kennt', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(true))));
    await open(tester);
    for (final text in [planIntro, stayLonger, seeDoctor, watchKnows, praxisLimits]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.text('Noch 5 Nächte mit deinen Zeiten, dann kann es losgehen.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('ist die letzte Nacht schon da, fehlt der Knopf dafür', (tester) async {
    await nights(tester, 2);
    await open(tester);
    expect(find.text(nightThere), findsOneWidget);
    expect(find.text(addNight), findsNothing);
    await close(tester);
  });

  testWidgets('anfangen mit der üblichen Zeit, doppelt getippt, Rückgängig', (tester) async {
    await nights(tester, 5);
    await open(tester);
    expect(find.text('Zuletzt bist du meist um 08:00 aufgestanden und warst 9\u00a0h im Bett.'), findsOneWidget);
    expect(find.text(notShorter), findsOneWidget);
    expect(
      [for (final c in tester.widgetList<PickChip>(find.byType(PickChip)).take(3)) c.text],
      ['08:00', '08:30', '09:00'],
    );
    await tap(tester, find.text(sleepRules.first));
    await tester.ensureVisible(startButton);
    await tester.pumpAndSettle();
    await tester.tap(startButton);
    await tester.tap(startButton);
    await settled(tester, db);
    expect(find.text('Woche 1 von 6'), findsOneWidget);
    expect(find.text('Aufstehen ab 08:00'), findsOneWidget);
    expect(find.text(sleepRules.first), findsOneWidget);
    final p = (await running(tester))!;
    expect((p.startDay, p.untilDay, p.upMin, p.floorMin), (day, '2027-01-18', 1200, 540));
    await undo(tester);
    expect(find.text(notStarted), findsOneWidget);
    expect(await running(tester), isNull);
    await close(tester);
  });

  testWidgets('früher als üblich geht nicht, später schon', (tester) async {
    await nights(tester, 5);
    await open(tester);
    await dial(tester, 7, 0);
    expect(find.text(notEarlier(1200, 540)), findsOneWidget);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, '08:00')).selected, isTrue);
    await dial(tester, 10, 15);
    expect(find.text(notEarlier(1200, 540)), findsNothing);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, '10:15')).selected, isTrue);
    await tap(tester, startButton);
    expect((await running(tester))!.upMin, 1335);
    await close(tester);
  });

  testWidgets('die Untergrenze eines früheren Programms hebt die Zeit an', (tester) async {
    await nights(tester, 5);
    await run(tester, () async {
      final id = await db.startProgram(day: '2026-10-01', until: '2026-11-11', up: 1260, floor: 600, rules: []);
      await db.dropProgram(id);
    });
    await open(tester);
    expect(find.text(notEarlier(1260, 600)), findsOneWidget);
    expect(find.widgetWithText(PickChip, '08:00'), findsNothing);
    await tap(tester, startButton);
    final p = (await running(tester))!;
    expect((p.upMin, p.floorMin), (1260, 600));
    await close(tester);
  });

  testWidgets('drei Regeln, die vierte wartet, auch die selbst getippte', (tester) async {
    await nights(tester, 5);
    await open(tester);
    for (final r in sleepRules.take(3)) {
      await tap(tester, find.text(r));
    }
    expect(find.text(rulesFull), findsNothing);
    await tap(tester, find.text(sleepRules[3]));
    expect(find.text(rulesFull), findsOneWidget);
    final full = tester.getSemantics(find.text(rulesFull));
    expect((full.label, full.flagsCollection.isTextField), (rulesFull, false));
    await tester.enterText(find.byType(TextField), 'Fenster auf');
    await tester.pump();
    await tap(tester, startButton);
    expect(await running(tester), isNull);
    expect(find.text('Fenster auf'), findsOneWidget);
    await tap(tester, find.text(sleepRules.first));
    expect(find.text(rulesFull), findsNothing);
    await tap(tester, startButton);
    expect((await running(tester))!.ruleList, [sleepRules[1], sleepRules[2], 'Fenster auf']);
    await close(tester);
  });

  testWidgets('das eigene Feld zeigt den Fokus am Rand', (tester) async {
    await nights(tester, 5);
    await open(tester);
    await tap(tester, find.byType(TextField));
    final frame = tester.widget<InputDecorator>(find.byType(InputDecorator));
    expect(frame.isFocused, isTrue);
    expect(frame.decoration.focusedBorder!.borderSide.width, greaterThan(0));
    await close(tester);
  });

  testWidgets('Speichern scheitert beim Anfangen: alles bleibt stehen', (tester) async {
    await nights(tester, 5);
    await open(tester);
    await tap(tester, find.widgetWithText(PickChip, '09:00'));
    await tap(tester, find.text(sleepRules[1]));
    await block(tester, 'INSERT', 'sleep_programs');
    await tap(tester, startButton);
    expect(find.text(notSaved), findsOneWidget);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, '09:00')).selected, isTrue);
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, sleepRules[1])).selected, isTrue);
    await run(tester, () => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, startButton);
    expect((await running(tester))!.upMin, 1260);
    await close(tester);
  });

  testWidgets('„Einschalten“ schaltet Schlaf und Tagebuch ein, Rückgängig beides zurück', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(sleepOn: Value(false), sleepDiaryOn: Value(false))));
    await open(tester);
    expect(find.text(diaryNeeded), findsOneWidget);
    expect(find.text(addNight), findsNothing);
    await tap(tester, find.text('Einschalten'));
    Future<(bool, bool)> stand() async {
      final p = await run(tester, () => db.prefs());
      return (p.sleepOn, p.sleepDiaryOn);
    }

    expect(await stand(), (true, true));
    expect(find.text(diaryNeeded), findsNothing);
    await undo(tester);
    expect(await stand(), (false, false));
    await close(tester);
  });

  testWidgets('ausgeschaltet: nur der Schalter', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(false))));
    await begin(tester);
    await open(tester);
    expect(find.text(notStarted), findsNothing);
    expect(find.text(sleepPlanOff), findsOneWidget);
    expect(find.text(praxisHeading), findsNothing);
    await tap(tester, find.byType(Switch));
    expect(find.text('Aufstehen ab 08:30'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Weckerzeile nur bei früherem Wecker', (tester) async {
    await begin(tester);
    final id = await run(tester, () async {
      await db
          .into(db.wakeTargets)
          .insert(WakeTargetsCompanion.insert(id: 't', name: 'Zahnbürste', threshold: 0.5, updatedAt: now));
      return db.saveAlarm(const AlarmsCompanion(timeMin: Value(540), weekdays: Value(127), targetId: Value('t')));
    });
    await open(tester);
    expect(find.textContaining('Dein Wecker'), findsNothing);
    await run(tester, () => db.saveAlarm(AlarmsCompanion(id: Value(id), timeMin: const Value(450))));
    await settled(tester, db);
    expect(find.text('Dein Wecker klingelt um 07:30, früher als 08:30.'), findsOneWidget);
    await tap(tester, find.text('Wecker ansehen'));
    expect(woke, 1);
    expect(find.byType(SleepScreen), findsNothing);
    await close(tester);
  });

  testWidgets('ohne Wecker zur Aufstehzeit führt ein Knopf zum neuen, gestellt ist damit nichts', (tester) async {
    await begin(tester);
    await open(tester);
    await takePicture(tester, 'schlaf-wecker');
    await tap(tester, find.text('Wecker für 08:30 anlegen'));
    expect(asked, [8 * 60 + 30]);
    expect(woke, 0);
    expect(find.byType(SleepScreen), findsNothing);
    expect(await run(tester, db.liveAlarms), isEmpty);
    await run(tester, () async {
      await db
          .into(db.wakeTargets)
          .insert(WakeTargetsCompanion.insert(id: 't', name: 'Zahnbürste', threshold: 0.5, updatedAt: now));
      // eine Reihe ab 08:20, an anderen Tagen als morgen
      await db.saveAlarm(
        const AlarmsCompanion(
          timeMin: Value(500),
          weekdays: Value(1),
          count: Value(3),
          gapMin: Value(5),
          targetId: Value('t'),
        ),
      );
    });
    await open(tester);
    expect(find.textContaining('anlegen'), findsNothing);
    await close(tester);
  });

  testWidgets('in der Nacht auf die Sommerzeit steht die verschobene Zeit da', (tester) async {
    await begin(tester);
    now = berlin('2027-03-27', 23);
    await open(tester);
    expect(find.text('Aufstehen ab 09:30'), findsOneWidget);
    now = berlin('2027-03-28', 12);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settled(tester, db);
    expect(find.text('Aufstehen ab 08:30'), findsOneWidget);
    await close(tester);
  });

  testWidgets('letzte Woche ab Tag 8, frühere Wochen ab Tag 15', (tester) async {
    await nights(tester, 14, from: 1, rested: 3);
    await begin(tester, back: 6, up: 1200);
    await open(tester);
    expect(find.text(lastWeekHeading), findsNothing);
    expect(find.text(badNights), findsOneWidget);

    now = berlin(daysBefore(day, -1), 9);
    await open(tester);
    expect(find.text('Woche 2 von 6'), findsOneWidget);
    expect(find.text(lastWeekHeading), findsOneWidget);
    expect(find.text('5 Nächte eingetragen.'), findsOneWidget);
    expect(find.text('An 5 Tagen wie geplant aufgestanden.'), findsOneWidget);
    expect(find.text('Im Bett meist 9\u00a0h, geschlafen meist 8\u00a0h.'), findsOneWidget);
    expect(find.text('Erholung im Schnitt: etwas.'), findsOneWidget);
    expect(find.text(earlierWeeks), findsNothing);

    now = berlin(daysBefore(day, -8), 9);
    await open(tester);
    expect(find.text(weekNote(WeekNote.thin, 540)!), findsOneWidget);
    await tap(tester, find.text(earlierWeeks));
    expect(find.text('5 Nächte eingetragen.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('14 Tage nichts eingetragen', (tester) async {
    await nights(tester, 5, from: 14);
    await begin(tester, back: 18);
    await open(tester);
    expect(find.text('Hier ist länger nichts dazugekommen. Die Zeit bleibt bei 08:30.'), findsOneWidget);
    expect(find.text(lastWeekHeading), findsNothing);
    await close(tester);
  });

  testWidgets('nach sechs Wochen: verlängern, zurück, beenden, zurück', (tester) async {
    await begin(tester, back: 42);
    await open(tester);
    expect(find.text(planOver), findsOneWidget);
    expect(find.text('Woche 6 von 6'), findsOneWidget);
    await tap(tester, find.text(planLonger));
    expect(find.text('Woche 7 von 12'), findsOneWidget);
    expect(find.text(planOver), findsNothing);
    await undo(tester);
    expect(find.text(planOver), findsOneWidget);
    await tap(tester, find.text('Beenden'));
    expect(find.text(notStarted), findsOneWidget);
    await undo(tester);
    expect(find.text(planOver), findsOneWidget);
    await close(tester);
  });

  testWidgets('am letzten Tag läuft es noch', (tester) async {
    await begin(tester, back: 41);
    await open(tester);
    expect(find.text(planOver), findsNothing);
    await close(tester);
  });

  testWidgets('Regeln ändern, scheitern, zurücknehmen', (tester) async {
    await begin(tester, rules: ['Fenster auf']);
    await open(tester);
    await tap(tester, find.text('Ändern'));
    await tap(tester, find.widgetWithText(PickChip, sleepRules.first));
    await block(tester, 'UPDATE', 'sleep_programs');
    await tap(tester, find.text('Speichern'));
    expect(tester.widget<PickChip>(find.widgetWithText(PickChip, sleepRules.first)).selected, isTrue);
    expect(find.text(notSaved), findsOneWidget);
    await run(tester, () => db.customStatement('DROP TRIGGER voll'));
    await tap(tester, find.text('Speichern'));
    expect((await running(tester))!.ruleList, ['Fenster auf', sleepRules.first]);
    await undo(tester);
    expect((await running(tester))!.ruleList, ['Fenster auf']);
    await close(tester);
  });

  testWidgets('Hinweis zur Praxis: „Gelesen“ blendet ihn 28 Tage aus', (tester) async {
    final text = reasonText(PraxisReason.shortNights);
    await nights(tester, 3, slept: 200);
    await open(tester);
    expect(find.text(text), findsOneWidget);
    expect(find.text('Gelesen'), findsNothing);
    await tap(tester, find.text('Hilfe'));
    expect(find.byType(HotlinesPage), findsOneWidget);
    await close(tester);

    final id = await begin(tester, back: 1);
    await open(tester);
    await tap(tester, find.text('Gelesen'));
    expect(find.text(text), findsNothing);
    await undo(tester);
    expect(find.text(text), findsOneWidget);
    for (final (back, seen) in [(27, findsNothing), (28, findsOneWidget)]) {
      await run(tester, () => db.setQuiet(id, {PraxisReason.shortNights.name: daysBefore(day, back)}));
      await settled(tester, db);
      expect(find.text(text), seen, reason: '$back Tage');
    }
    await close(tester);
  });

  testWidgets('„Gelesen“ gilt nach dem Beenden und nach einem neuen Start weiter', (tester) async {
    final text = reasonText(PraxisReason.shortNights);
    await nights(tester, 5, slept: 200);
    final id = await begin(tester, back: 1);
    await run(tester, () => db.endProgram(id, day));
    await open(tester);
    expect(find.text(text), findsOneWidget);
    await tap(tester, find.text('Gelesen'));
    expect(find.text(text), findsNothing);
    await tap(tester, startButton);
    expect((await running(tester))!.quietDays, {PraxisReason.shortNights.name: day});
    expect(find.text(text), findsNothing);
    await close(tester);
  });

  for (final (reason, count, back) in [
    (PraxisReason.longStretch, 90, null),
    (PraxisReason.noChange, 14, 42),
    (PraxisReason.unrested, 14, null),
  ]) {
    testWidgets('Hinweis zur Praxis aus den geladenen Nächten: ${reason.name}', (tester) async {
      await nights(tester, count, rested: 1);
      if (back != null) await begin(tester, back: back);
      await open(tester);
      expect(find.text(reasonText(reason)), findsOneWidget);
      await close(tester);
    });
  }

  testWidgets('zwischen 00:00 und 04:00 gilt noch der Tag davor', (tester) async {
    await run(tester, () => night(1));
    await begin(tester, back: 7);
    now = berlin(day, 2);
    await open(tester);
    expect(find.text('Woche 1 von 6'), findsOneWidget);
    expect(find.text('Aufstehen ab 08:30'), findsOneWidget);
    expect(find.text(addNight), findsNothing);
    now = berlin(day, 4);
    await open(tester);
    expect(find.text('Woche 2 von 6'), findsOneWidget);
    expect(find.text(addNight), findsOneWidget);
    await close(tester);
  });

  testWidgets('oft kürzer im Bett als geplant: der Satz nennt die Grenze', (tester) async {
    await run(tester, () async {
      for (var i = 0; i < 6; i++) {
        await night(i, inBed: 480);
      }
    });
    await begin(tester, back: 7);
    await open(tester);
    expect(
      find.text('An einigen Tagen warst du weniger als 9\u00a0h im Bett. Bleib morgens ruhig länger liegen.'),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('nach kurzen Nächten nennt der Satz die sieben Stunden', (tester) async {
    await run(tester, () async {
      for (var i = 0; i < 5; i++) {
        await night(i, inBed: 300, slept: 280);
      }
    });
    await open(tester);
    expect(find.text('Früher als 10:00 geht hier nicht, damit du mindestens 7\u00a0h im Bett bist.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('13 stille Tage zeigen die Woche, 14 den Hinweis, frühere Wochen bleiben erreichbar', (tester) async {
    await nights(tester, 5, from: 13);
    await begin(tester, back: 18);
    await open(tester);
    expect(find.text(lastWeekHeading), findsOneWidget);
    now = berlin(daysBefore(day, -1), 9);
    await open(tester);
    expect(find.text(lastWeekHeading), findsNothing);
    expect(find.text('Hier ist länger nichts dazugekommen. Die Zeit bleibt bei 08:30.'), findsOneWidget);
    await tap(tester, find.text(earlierWeeks));
    expect(find.text('5 Nächte eingetragen.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Laden scheitert, „Noch mal versuchen“ holt die Seite', (tester) async {
    await run(tester, () => db.customStatement('ALTER TABLE sleep_programs RENAME TO weg'));
    await open(tester);
    expect(find.text('Noch mal versuchen'), findsOneWidget);
    await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO sleep_programs'));
    await tap(tester, find.text('Noch mal versuchen'));
    expect(find.text(planIntro), findsOneWidget);
    await close(tester);
  });

  testWidgets('der Wochenrückblick bekommt einen Satz dazu', (tester) async {
    final today = await run(tester, () => db.today());
    final monday = daysBefore(today, DateTime.parse(today).weekday + 6);
    await run(tester, () async {
      await db.startProgram(day: monday, until: today, up: 1200, floor: 540, rules: []);
      final tuesday = daysBefore(monday, -1);
      final up = berlin(tuesday, 8).millisecondsSinceEpoch;
      await db.saveSleepDiary(tuesday, SleepTimes(bedAtMs: up - 540 * 60000, upAtMs: up, minutes: 480), own: true);
    });
    tester.view
      ..physicalSize = const Size(412, 4000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ReviewScreen(db: db, monday: monday),
      ),
    );
    await settled(tester, db);
    expect(find.text('Schlaf: eine Nacht, an einem Tag wie geplant aufgestanden.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('nichts bewegt sich von selbst', (tester) async {
    await nights(tester, 5);
    await open(tester);
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await close(tester);
  });

  test('die Texte bleiben ruhig', () {
    for (final f in Directory('lib/features/sleep').listSync().whereType<File>()) {
      for (final string in RegExp(r"'([^']*)'").allMatches(f.readAsStringSync())) {
        for (final word in ['!', 'Warnung', 'Risiko', 'Therapie', 'schritt']) {
          expect(string[1], isNot(contains(word)), reason: f.path);
        }
      }
    }
    for (final r in sleepRules) {
      expect(r.length, lessThanOrEqualTo(60), reason: r);
    }
    expect({...sleepRules}, hasLength(11));
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 892)),
  ]) {
    testWidgets('Tippflächen, Kontrast, lange Texte: $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      final full = size.width == 360 ? const Size(360, 6400) : const Size(412, 2600);
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'schlaf_${name}_$kind');
      }

      Future<void> page(String name, [Size? high]) async {
        await open(tester, look: look, scale: scale, size: high ?? full);
        await check(name);
      }

      await run(tester, () => db.savePrefs(const SettingsCompanion(watchOn: Value(true))));
      await page('leer');
      await close(tester);
      await nights(tester, 5, slept: 200, rested: 1);
      await page('start');
      await close(tester);
      final id = await begin(tester, back: 43, rules: [long.substring(0, 60), sleepRules.first]);
      await run(tester, () async {
        for (var i = 5; i < 40; i++) {
          await night(i, slept: 300, rested: 1);
        }
        await db
            .into(db.wakeTargets)
            .insert(WakeTargetsCompanion.insert(id: 't', name: 'Zahnbürste', threshold: 0.5, updatedAt: now));
        await db.saveAlarm(const AlarmsCompanion(timeMin: Value(450), weekdays: Value(127), targetId: Value('t')));
      });
      await page('laeuft_oben', size);
      await page('laeuft');
      await tap(tester, find.text('Ändern'));
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      await check('regeln');
      await close(tester);
      await run(tester, () => db.endProgram(id, day));
      await run(tester, () => db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(false))));
      await page('aus', size);
      semantics.dispose();
      await close(tester);
    });
  }
}
