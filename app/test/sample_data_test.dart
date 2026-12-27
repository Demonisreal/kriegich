import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart' show appDayOf;
import 'package:schritt/data/db.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/data/sleep_plan.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/history/history.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/questionnaire.dart';
import 'package:schritt/src/rust/api/sleep_plan.dart';
import 'package:schritt/src/rust/api/stats.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
  });
  tearDown(() => db.close());

  test('90 Tage ab today − 89, Auto-Rettung aus und ab heute wieder an, Medikamente an', () async {
    await fillSample(db, today: today);
    final first = daysBefore(today, 89);
    expect(await db.firstDay(), first);
    expect([for (final a in await db.autoRows()) (a.fromDay, a.on)]..sort((a, b) => a.$1.compareTo(b.$1)), [
      (first, false),
      (today, true),
    ]);
    expect([for (final a in await db.medsOnRows()) (a.fromDay, a.on)], [(first, true)]);
    expect([for (final r in await db.liveRooms()) r.name], ['Küche', 'Schlafzimmer']);
    expect((await db.liveTasks()).where((t) => t.roomId == null).map((t) => t.title).toSet(), {
      'Zähne putzen',
      '10 Minuten rausgehen',
      'Wäsche waschen',
      'Müll rausbringen',
      'Bad putzen',
      'Pflanzen gießen',
      'Gedankenprotokoll',
    });

    final days = {for (final c in await db.liveCompletions()) c.localDay};
    expect(days.reduce((a, b) => a.compareTo(b) < 0 ? a : b), first);
    expect(days, isNot(contains(today)));
    expect((await db.moodsBetween(first, today)).length, greaterThan(60));
    expect((await db.sleepBetween(first, today)).length, 45);
    expect((await loadToday(db, today)).standing!.total, greaterThan(30));
  });

  test('Notizen beim Zähneputzen und Timer beim Rausgehen, je an rund der Hälfte der erledigten Tage', () async {
    await fillSample(db, today: today);
    final tasks = await db.liveTasks();
    for (final (title, kind) in [('Zähne putzen', Proof.note), ('10 Minuten rausgehen', Proof.timer)]) {
      final task = tasks.firstWhere((t) => t.title == title);
      expect(askedProof(task), kind);
      final proofs = await db.proofsOf(task.id);
      final days = (await db.liveCompletions()).where((c) => c.taskId == task.id).length;
      expect(proofs.length / days, inInclusiveRange(0.3, 0.7), reason: title);
      expect(proofs.map((p) => p.kind).toSet(), {kind});
      if (kind == Proof.note) expect(proofs.map((p) => p.note), everyElement(isNotEmpty));
      if (kind == Proof.timer) expect(proofs.map((p) => p.minutes).toSet(), {10});
    }
  });

  test('genug eigene Nächte, damit das Schlafprogramm anfangen kann', () async {
    await fillSample(db, today: today);
    final nights = await db.sleepBetween(daysBefore(today, 14), today);
    final start = sleepStart(
      nights: [for (final n in nights) planNight(n)],
      earlier: await db.sleepFloors(),
      today: today,
      timeZone: (await db.prefs()).timeZone,
    );
    expect(start.base, isNotNull);
  });

  test('Tief-Woche: vier Tage ohne Erledigung, eine Rettung und eine Pause', () async {
    await fillSample(db, today: today);
    final low = daysBefore(today, 40);
    final monday = daysBefore(low, DateTime.parse(low).weekday - 1);
    final week = [for (var i = 0; i < 7; i++) daysBefore(monday, -i)];
    final done = {for (final c in await db.liveCompletions()) c.localDay};
    expect([for (final d in week) done.contains(d)], [true, false, false, true, false, false, true]);
    expect(
      [for (final e in await db.liveTokenEvents()) (e.kind, e.forDay, e.onDay)],
      [(TokenKind.rescue, week[2], week[3]), (TokenKind.pause, week[5], week[5])],
    );
  });

  test('Rust sieht die Tief-Woche und die Muster für die Hinweise', () async {
    await fillSample(db, today: today);
    final history = (await loadHistory(db, today, HistoryRange.month))!;
    final stats = history.stats;
    final low = daysBefore(today, 40);
    final monday = daysBefore(low, DateTime.parse(low).weekday - 1);
    final first = DateTime.parse(daysBefore(today, 89));
    final at = DateTime.parse(monday).difference(first).inDays;
    final week = stats.statuses.sublist(at, at + 7);
    expect(week.where((d) => d == DayStatus.missed).length, 2);
    expect(week.where((d) => d == DayStatus.rescued).length, 1);
    expect(week.where((d) => d == DayStatus.pause).length, 1);
    expect(week.where((d) => d == DayStatus.reached).length, 3);

    final titles = history.titles;
    expect([for (final l in stats.links) titles[l.taskId]], contains('10 Minuten rausgehen'));
    expect(stats.timeOfDay, DayPart.afternoon);
    expect(stats.waits, isNotEmpty);
  });

  test('Metoprolol mit Dosis-Änderung, Captopril als Kette mit Pause', () async {
    await fillSample(db, today: today);
    final change = (await db.doseChangesBetween(daysBefore(today, 89), today)).single;
    expect((change.day, change.fromDose, change.toDose), (daysBefore(today, 45), '50 mg', '100 mg'));
    expect((await db.med(change.medId)).dose, '100 mg');

    final history = (await loadHistory(db, today, HistoryRange.quarter))!;
    final again = (await db.liveMeds()).singleWhere((m) => m.name == 'Captopril');
    final pause = history.therapy.pauses.single;
    expect((pause.rootId, pause.from, pause.to), (again.restartOf, daysBefore(today, 30), daysBefore(today, 11)));
    final chain = history.stats.adherence.singleWhere((a) => a.latestId == again.id);
    expect((chain.medId, chain.due), (again.restartOf, 60));
    expect(chain.taken, inInclusiveRange(40, 59));
    expect(await db.stoppedMeds(), isEmpty);
  });

  test('in der App nimmt Metoprolol abends seit zehn Tagen zwei', () async {
    await fillSample(db, today: today, split: true);
    final med = (await db.liveMeds()).singleWhere((m) => m.name == 'Metoprolol');
    final change = (await db.doseChangesOf(med.id)).last;
    expect(
      (change.day, change.fromPlan, change.toPlan),
      (daysBefore(today, 10), '[[480,1.0],[1200,1.0]]', '[[480,1.0],[1200,2.0]]'),
    );
    final evenings =
        await (db.select(db.intakes)
              ..where((t) => t.medId.equals(med.id))
              ..where((t) => t.slotMin.equals(1200)))
            .get();
    for (final t in evenings) {
      expect(t.amount, t.localDay.compareTo(change.day) < 0 ? 1 : 2);
    }
    expect({for (final t in evenings) t.amount}, {1.0, 2.0});
  });

  test('Kernbögen alle 14 Tage versetzt, nach der Tief-Woche höher, Frage 9 immer 0', () async {
    await fillSample(db, today: today, boegen: testBoegen);
    expect((await db.liveDiagnoses()).single.key, 'depression');
    expect(pickedBoegen(await db.prefs()), coreBoegen);
    expect(await db.lastFills(), {
      'who5': daysBefore(today, 14),
      'phq9': daysBefore(today, 13),
      'gad7': daysBefore(today, 12),
    });

    final rows = await db.liveAnswers();
    final low = daysBefore(today, 40);
    final monday = daysBefore(low, DateTime.parse(low).weekday - 1);
    for (final b in (await testBoegen()).where((b) => coreBoegen.contains(b.id))) {
      final series = await questionnaireSeries(
        json: b.json,
        answers: [
          for (final r in rows)
            if (r.bogenId == b.id) answerOf(r),
        ],
      );
      expect(series, hasLength(6), reason: b.id);
      bool after(QPoint p) => p.day.compareTo(monday) >= 0 && p.day.compareTo(daysBefore(monday, -19)) <= 0;
      final heavy = [
        for (final p in series)
          if (after(p)) p.total,
      ];
      final rest = [
        for (final p in series)
          if (!after(p)) p.total,
      ];
      final (upper, lower) = b.id == 'who5' ? (rest, heavy) : (heavy, rest);
      expect(upper.reduce(min), greaterThan(lower.reduce(max)), reason: b.id);
    }
    for (final r in rows.where((r) => r.bogenId == 'phq9')) {
      expect((jsonDecode(r.answers) as Map)['9'], 0);
      expect(r.safetyMax, isNull);
    }
  });

  test('ohne Bögen bleibt der Bereich aus und niemand hat etwas ausgefüllt', () async {
    await fillSample(db, today: today);
    final prefs = await db.prefs();
    expect(prefs.questionnairesOn, isFalse);
    expect(pickedBoegen(prefs), isEmpty);
    expect(await db.liveAnswers(), isEmpty);
  });

  test('Dr. Berg ist Psychiater, Frau Kranz jeden Dienstag Psychotherapie', () async {
    await fillSample(db, today: today);
    final appts = await db.liveAppointments();
    final berg = [
      for (final a in appts)
        if (a.title == 'Dr. Berg') a,
    ];
    expect(
      [for (final a in berg) (appDayOf(a.at, 240), a.kind)],
      [
        for (final back in [40, 12, -3]) (daysBefore(today, back), ApptKind.psychiatry),
      ],
    );
    final kranz = [
      for (final a in appts)
        if (a.title == 'Psychotherapie Frau Kranz') a,
    ];
    expect({for (final a in kranz) a.kind}, {ApptKind.therapy});
    final tuesdays = [
      for (var back = 89; back > -7; back--)
        if (DateTime.parse(daysBefore(today, back)).weekday == DateTime.tuesday) daysBefore(today, back),
    ];
    expect([for (final a in kranz) appDayOf(a.at, 240)], tuesdays);
    expect(appts, hasLength(berg.length + kranz.length));
  });

  test('Tagesfelder an, mit Einträgen; das Schlaftagebuch ändert keine Schlafdauer', () async {
    await fillSample(db, today: today);
    final first = daysBefore(today, 89);
    final prefs = await db.prefs();
    expect([prefs.consumptionOn, prefs.symptomsOn, prefs.bodyOn, prefs.sleepDiaryOn], everyElement(isTrue));
    expect({for (final c in await db.consumptionBetween(first, today)) c.day}.length, inInclusiveRange(55, 85));
    expect(await db.symptomsBetween(first, today), hasLength(22));
    expect(await db.appetiteBetween(first, today), hasLength(44));
    expect(await db.weightsBetween(first, today), hasLength(12));

    final nights = await db.sleepBetween(first, today);
    final diary = [
      for (final n in nights)
        if (n.source == SleepSource.diary) n,
    ];
    expect((nights.length, diary.length), (45, 26));
    for (final n in diary) {
      expect(n.upAt!.difference(n.bedAt!).inMinutes - n.latencyMin! - n.awakeMin!, n.minutes);
    }
    expect((await loadToday(db, today)).day, today);
  });

  test('Therapie an, mit Rückblicken, Notizen, Situationen und Bewertungen', () async {
    await fillSample(db, today: today);
    final prefs = await db.prefs();
    expect([prefs.sessionOn, prefs.homeworkOn, prefs.situationsOn, prefs.ratingsOn], everyElement(isTrue));
    final first = daysBefore(today, 89);
    final kept = [
      for (final (a, review) in await db.pastSessions(DateTime.now()))
        if (appDayOf(a.at, 240) != today) review?.takeaway,
    ];
    expect(kept, hasLength(greaterThan(10)));
    expect(kept, everyElement(isNotEmpty));
    expect(await db.taskNotesBetween(first, today), hasLength(greaterThan(2)));
    expect(await db.situationsBetween(first, today), hasLength(6));
    final log = await db.activityLogBetween(first, today);
    expect(log.where((a) => a.mastery != null), hasLength(8));
    final fear = await db.anxietyBetween(first, today);
    expect(fear.where((a) => a.after != null), hasLength(6));
    expect(fear.where((a) => a.after != null && a.after! < 0), isEmpty);

    final all = (await loadHistory(db, today, HistoryRange.all))!;
    expect(all.stats.anxiety!.helped.single.word, 'Atmen');
    final homework = all.therapy.homework.single;
    expect(all.titles[homework.taskId], 'Gedankenprotokoll');
    // 89 Tage ohne die Tief-Woche
    expect(homework.done, 82);
  });

  test('DBT an, mit Skills, Spannung und Tagebuchkarten; Drang niedrig und nie „gehandelt“', () async {
    await fillSample(db, today: today);
    final first = daysBefore(today, 89);
    expect((await db.prefs()).dbtOn, isTrue);
    expect({for (final s in await db.liveSkills()) s.high}, {true, false});
    final tension = await db.tensionBetween(first, today);
    expect({for (final t in tension) t.day}, hasLength(30));
    expect(tension.map((t) => t.value), everyElement(inInclusiveRange(20, 90)));
    expect(tension.where((t) => t.value % 10 != 0), isEmpty);

    final urges = {
      for (final f in await db.liveDiaryFields())
        if (f.kind == DiaryKind.urge) f.id,
    };
    expect(urges, hasLength(3));
    final cards = [for (final c in await db.diaryCardsBetween(first, today)) diaryOf(c)];
    expect(cards, hasLength(inInclusiveRange(50, 75)));
    expect(cards.expand((c) => c.acted), isEmpty);
    expect([
      for (final c in cards)
        for (final id in urges) c.values[id],
    ], everyElement(inInclusiveRange(0, 2)));
  });

  test('gleicher Seed, gleiche Daten', () async {
    await fillSample(db, today: today);
    final other = AppDb(NativeDatabase.memory());
    addTearDown(other.close);
    await fillSample(other, today: today);
    List<(String, int?, int?, String?)> moods(List<Mood> rows) => [
      for (final m in rows) (m.day, m.mood, m.drive, m.word),
    ];
    expect(moods(await other.moodsBetween('2000-01-01', today)), moods(await db.moodsBetween('2000-01-01', today)));
  });

  test('zweiter Aufruf wirft und schreibt nichts', () async {
    await fillSample(db, today: today);
    final before = (await db.liveCompletions()).length;
    await expectLater(fillSample(db, today: today), throwsStateError);
    expect((await db.liveCompletions()).length, before);
  });
}
