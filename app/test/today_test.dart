import 'dart:io';

import 'package:drift/drift.dart' show OrderingTerm, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/tasks/labels.dart';
import 'package:schritt/features/tasks/templates.dart';
import 'package:schritt/features/today/onboarding.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

// 2026-12-07 ist ein Montag
const mo = '2026-12-07', di = '2026-12-08', mi = '2026-12-09';

TasksCompanion plain(String title, RepeatKind kind, {int weekdays = 0, int perWeek = 0, int everyN = 0}) =>
    TasksCompanion(
      title: Value(title),
      repeatKind: Value(kind),
      weekdays: Value(weekdays),
      perWeek: Value(perWeek),
      everyN: Value(everyN),
      startDay: const Value(mo),
    );

List<String> titles(List<TodayTask> list) => [for (final t in list) t.task.title];

void main() {
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  test('Fälligkeit kommt aus Rust, mit den Daten aus der DB', () async {
    await db.saveTask(plain('Zähne putzen', RepeatKind.daily), []);
    await db.saveTask(plain('Einkaufen', RepeatKind.weekdays, weekdays: 1 | 1 << 3), []);
    final wash = await db.saveTask(plain('Wäsche', RepeatKind.perWeek, perWeek: 1), []);
    await db.saveTask(plain('Post öffnen', RepeatKind.once), []);

    var today = await loadToday(db, di);
    expect(titles(today.open), ['Zähne putzen', 'Wäsche', 'Post öffnen']);

    await db.complete(wash, di, 'Europe/Berlin');
    today = await loadToday(db, di);
    expect(titles(today.done), ['Wäsche']);

    today = await loadToday(db, mi);
    expect(titles(today.open), ['Zähne putzen', 'Post öffnen']);
  });

  test('Regeländerung gilt ab heute, die alten Tage behalten ihre Regel', () async {
    final id = await db.saveTask(plain('Wäsche', RepeatKind.daily), []);
    await db.setGoal(1, mo);
    final today = await db.today();

    await db.saveTask(TasksCompanion(id: Value(id), title: const Value('Wäsche waschen')), []);
    expect(await db.ruleRows(), hasLength(1));

    // zweimal am selben Tag: der zweite Stand ersetzt den ersten
    for (final n in [1, 2]) {
      await db.saveTask(
        TasksCompanion(id: Value(id), repeatKind: const Value(RepeatKind.perWeek), perWeek: Value(n)),
        [],
      );
    }

    final input = (await motivationInput(db, today))!;
    expect(input.tasks.single.rules, [
      const RuleFrom(
        fromDay: mo,
        rule: RepeatRule(kind: RepeatKind.daily, weekdays: 0, perWeek: 0, everyN: 0),
      ),
      RuleFrom(
        fromDay: today,
        rule: const RepeatRule(kind: RepeatKind.perWeek, weekdays: 0, perWeek: 2, everyN: 0),
      ),
    ]);
  });

  test('liegt startDay noch vorn, gilt auch die geänderte Regel erst ab startDay', () async {
    final today = await db.today();
    final start = nextDay(nextDay(today));
    final id = await db.saveTask(
      TasksCompanion(
        title: const Value('Umzug packen'),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(start),
      ),
      [],
    );
    await db.saveTask(
      TasksCompanion(id: Value(id), repeatKind: const Value(RepeatKind.perWeek), perWeek: const Value(3)),
      [],
    );

    final rules = await db.ruleRows();
    expect([for (final r in rules) (r.fromDay, r.repeatKind, r.perWeek)], [(start, RepeatKind.perWeek, 3)]);
  });

  test('Abhaken und Rückgängig', () async {
    final id = await db.saveTask(plain('Lüften', RepeatKind.daily), []);
    await db.setGoal(1, di);

    await db.complete(id, di, 'Europe/Berlin');
    var today = await loadToday(db, di);
    expect(today.open, isEmpty);
    expect(today.done.single.task.id, id);
    expect(today.standing!.total, 1);

    await db.undo(id, di);
    today = await loadToday(db, di);
    expect(today.open.single.task.id, id);
    expect(today.standing!.total, 0);

    // Tombstone wird beim erneuten Abhaken wiederbelebt, keine zweite Zeile
    await db.complete(id, di, 'Europe/Berlin');
    expect((await db.liveCompletions()).length, 1);
    expect((await loadToday(db, di)).done.length, 1);
  });

  test('Teilschritte fangen mit der Periode aus Rust neu an', () async {
    final daily = await db.saveTask(plain('Spülen', RepeatKind.daily), [StepDraft('Wasser'), StepDraft('Spülen')]);
    final once = await db.saveTask(plain('Arzttermin', RepeatKind.once), [StepDraft('Praxis'), StepDraft('Anrufen')]);
    final weekly = await db.saveTask(plain('Wäsche', RepeatKind.perWeek, perWeek: 1), [
      StepDraft('Sortieren'),
      StepDraft('Aufhängen'),
    ]);

    Future<Map<String, List<bool>>> doneOn(String day) async {
      final today = await loadToday(db, day);
      return {for (final t in today.open) t.task.id: t.steps.map(t.stepDone).toList()};
    }

    // abhaken wie die Oberfläche: mit dem Periodenschlüssel des Tages
    for (final t in (await loadToday(db, di)).open) {
      await db.markStep(t.steps.first.id, t.period);
    }

    var done = await doneOn(di);
    expect(done[daily], [true, false]);
    expect(done[once], [true, false]);
    expect(done[weekly], [true, false]);

    done = await doneOn(mi);
    expect(done[daily], [false, false]);
    expect(done[once], [true, false]);
    expect(done[weekly], [true, false]);

    expect((await doneOn('2026-12-13'))[weekly], [true, false]);
    expect((await doneOn('2026-12-14'))[weekly], [false, false]);
    expect((await doneOn('2026-12-14'))[once], [true, false]);
  });

  test('Bei 2× pro Woche beginnt nach dem ersten Durchgang ein neuer', () async {
    final id = await db.saveTask(plain('Laufen', RepeatKind.perWeek, perWeek: 2), [
      StepDraft('Schuhe'),
      StepDraft('Runde'),
    ]);
    Future<TodayTask?> on(String day) async {
      final today = await loadToday(db, day);
      return [...today.open, ...today.done].where((t) => t.task.id == id).firstOrNull;
    }

    final first = (await on(mo))!;
    for (final s in first.steps) {
      await db.markStep(s.id, first.period);
    }
    await db.complete(id, mo, 'Europe/Berlin');

    // am selben Tag bleibt alles abgehakt
    final same = (await on(mo))!;
    expect(same.steps.map(same.stepDone), [true, true]);

    final second = (await on(di))!;
    expect((await loadToday(db, di)).open.map((t) => t.task.id), contains(id));
    expect(second.steps.map(second.stepDone), [false, false]);

    await db.complete(id, di, 'Europe/Berlin');
    expect(await on(mi), isNull);
  });

  test('alle 7 Tage zählt ab dem letzten Erledigen, die Zeile sagt wann', () async {
    final bath = await db.saveTask(
      plain('Bad putzen', RepeatKind.everyNDays, everyN: 7).copyWith(startDay: const Value('2026-11-23')),
      [StepDraft('Waschbecken'), StepDraft('Toilette')],
    );
    await db.complete(bath, '2026-11-30', 'Europe/Berlin');

    Future<TodayTask?> on(String day) async {
      final today = await loadToday(db, day);
      return [...today.open, ...today.done].where((t) => t.task.id == bath).firstOrNull;
    }

    expect(await on('2026-12-02'), isNull);
    final wedInfo = dueInfo(
      rule: ruleOf(await db.task(bath)),
      start: '2026-11-23',
      day: '2026-12-02',
      done: ['2026-11-30'],
      aways: const [],
    );
    expect(metaLine(await db.task(bath), wedInfo, '2026-12-02'), 'Sonstiges · alle 7 Tage · in 5 Tagen');

    final open = (await loadToday(db, di)).open.single;
    expect(metaLine(open.task, open.due, di), 'Sonstiges · alle 7 Tage');

    // Teilschritte bleiben am Tag des Erledigens stehen und sind beim nächsten Mal wieder leer
    await db.markStep(open.steps.first.id, open.period);
    await db.complete(bath, di, 'Europe/Berlin');
    final done = (await loadToday(db, di)).done.single;
    expect(done.steps.map(done.stepDone), [true, false]);
    expect(metaLine(done.task, done.due, di), 'Sonstiges · alle 7 Tage');

    expect(await on('2026-12-14'), isNull);
    final next = (await loadToday(db, '2026-12-15')).open.single;
    expect(next.steps.map(next.stepDone), [false, false]);
    expect(metaLine(next.task, next.due, '2026-12-15'), 'Sonstiges · alle 7 Tage · zuletzt vor 7 Tagen');
    for (final later in ['2026-12-16', '2026-12-22']) {
      expect(
        metaLine(next.task, (await loadToday(db, later)).open.single.due, later),
        'Sonstiges · alle 7 Tage',
        reason: later,
      );
    }
  });

  test('einen Tag vor der Fälligkeit heißt es „morgen“, andere Regeln bekommen keine Zeitangabe', () async {
    final water = await db.saveTask(plain('Pflanzen gießen', RepeatKind.everyNDays, everyN: 3), []);
    final air = await db.saveTask(plain('Lüften', RepeatKind.daily), []);
    await db.complete(water, mo, 'Europe/Berlin');
    await db.complete(air, mo, 'Europe/Berlin');

    final plant = await db.task(water);
    final info = dueInfo(rule: ruleOf(plant), start: mo, day: '2026-12-09', done: [mo], aways: const []);
    expect(metaLine(plant, info, '2026-12-09'), 'Sonstiges · alle 3 Tage · morgen');

    final daily = (await loadToday(db, di)).open.single;
    expect(daily.due.lastDone, mo);
    expect(metaLine(daily.task, daily.due, di), 'Sonstiges · täglich');
  });

  test('ein neues N kommt in die Regelhistorie', () async {
    final id = await db.saveTask(plain('Staubsaugen', RepeatKind.everyNDays, everyN: 7), []);
    await db.saveTask(TasksCompanion(id: Value(id), everyN: const Value(14)), []);

    final rules = await db.ruleRows();
    expect(
      [for (final r in rules) (r.repeatKind, r.everyN)],
      [(RepeatKind.everyNDays, 7), (RepeatKind.everyNDays, 14)],
    );
    await db.setGoal(1, mo);
    final input = (await motivationInput(db, await db.today()))!;
    expect(input.tasks.single.rules.map((r) => r.rule.everyN), [7, 14]);
  });

  test('Ein neues Tagesziel gilt erst ab morgen', () async {
    final a = await db.saveTask(plain('Lüften', RepeatKind.daily), []);
    final b = await db.saveTask(plain('Gießen', RepeatKind.daily), []);
    await db.setGoal(1, mo);
    await db.complete(a, mo, 'Europe/Berlin');
    Future<int> total() async => (await loadToday(db, di)).standing!.total;
    expect(await total(), 1);

    await db.setGoal(2, di);
    expect(await db.goalOn(mo), 1);
    expect(await db.goalOn(di), 2);
    expect(await total(), 1);

    await db.complete(a, di, 'Europe/Berlin');
    expect(await total(), 1);
    await db.complete(b, di, 'Europe/Berlin');
    expect(await total(), 2);
    expect((await loadToday(db, di)).goal, 2);
  });

  test('Onboarding legt die Vorlagen an und setzt das Ziel ab heute, Stimmung und „Mein Plan“ bleiben aus', () async {
    final groups = parseTemplates(File('assets/templates/de.json').readAsStringSync());
    final picked = [
      for (final g in groups)
        for (final t in g.templates)
          if (t.title == 'Lüften' || t.title == 'Zähne putzen') t,
    ];
    await db.savePrefs(const SettingsCompanion(moodOn: Value(true), signsOn: Value(true)));
    await startWith(db, picked, 2, mo);

    final today = await loadToday(db, mo);
    expect(titles(today.open)..sort(), ['Lüften', 'Zähne putzen']);
    expect(today.goal, 2);
    expect(await db.goalOn(mo), 2);
    final prefs = await db.prefs();
    expect((prefs.onboarded, prefs.moodOn, prefs.signsOn), (true, false, false));
  });

  test('nach dem ersten Start ist nichts von Gesundheit und Therapie an', () async {
    final fresh = AppDb(NativeDatabase.memory());
    addTearDown(fresh.close);
    await startWith(fresh, const [], 1, mo);
    final p = await fresh.prefs();
    expect([
      p.moodOn, p.sleepOn, p.sleepPlanOn, p.sleepDiaryOn, p.healthOn, p.pulseOn, p.signsOn, p.bodyOn, //
      p.symptomsOn, p.consumptionOn, p.anxietyOn, p.sessionOn, p.homeworkOn, p.situationsOn, p.ratingsOn, p.dbtOn,
      p.questionnairesOn, p.activitiesOn,
      await fresh.medsOn(mo),
    ], everyElement(isFalse));
  });

  test('Zweimal am selben Tag umgestellt: der zweite Wert gilt', () async {
    await db.setGoal(3, di);
    await db.setGoal(2, di);
    expect(await db.goalOn(di), 2);
    expect((await db.prefs()).dailyGoal, 2);
  });

  test('Bearbeiten sortiert und löscht Teilschritte', () async {
    final id = await db.saveTask(plain('Kochen', RepeatKind.daily), [StepDraft('a'), StepDraft('b'), StepDraft('c')]);
    final old = await db.steps(taskId: id);

    await db.saveTask(plain('Kochen', RepeatKind.daily).copyWith(id: Value(id)), [
      StepDraft('c', id: old[2].id),
      StepDraft('a', id: old[0].id),
      StepDraft('neu'),
    ]);

    expect((await db.steps(taskId: id)).map((s) => s.title), ['c', 'a', 'neu']);
    expect((await db.task(id)).version, 2);
  });

  test('Gelöschte Aufgabe verschwindet und kommt mit Rückgängig zurück', () async {
    final id = await db.saveTask(plain('Bett machen', RepeatKind.daily), []);
    await db.deleteTask(id);
    expect((await loadToday(db, di)).hasTasks, isFalse);
    expect((await db.task(id)).deletedDay, await db.today());
    await db.restoreTask(id);
    expect(titles((await loadToday(db, di)).open), ['Bett machen']);
    expect((await db.task(id)).deletedDay, isNull);
  });

  test('Eingabe für Rust: gelöschte Aufgaben bleiben, stornierte Ereignisse fehlen, seq nach Anlage', () async {
    expect(await motivationInput(db, di), isNull);
    expect((await loadToday(db, di)).standing, isNull);

    await db.setGoal(1, mo);
    final kept = await db.saveTask(plain('Lüften', RepeatKind.daily), []);
    final gone = await db.saveTask(plain('Gießen', RepeatKind.daily), []);
    await db.complete(kept, mo, 'Europe/Berlin');
    await (db.update(
      db.completions,
    )..where((c) => c.taskId.equals(kept))).write(const CompletionsCompanion(proofType: Value(Proof.photo)));
    await db.complete(gone, mo, 'Europe/Berlin');
    await (db.update(db.tasks)..where((t) => t.id.equals(gone))).write(
      TasksCompanion(deletedAt: Value(DateTime(2026, 12, 8)), deletedDay: const Value(di)),
    );
    await db.setAuto(false, di);

    final t0 = DateTime(2026, 12, 8, 9);
    Future<void> event(String id, TokenKind kind, String forDay, DateTime at) => db
        .into(db.tokenEvents)
        .insert(TokenEventsCompanion.insert(id: id, kind: kind, forDay: forDay, onDay: di, createdAt: at));
    await event('b', TokenKind.rest, di, t0.add(const Duration(minutes: 2)));
    await event('c', TokenKind.rescue, mo, t0);
    await event('a', TokenKind.rest, mi, t0);
    await db.cancelRest(mi, today: di);

    final input = (await motivationInput(db, di))!;
    expect(input.firstDay, mo);
    expect(input.today, di);
    expect(input.tasks.map((t) => t.deletedDay), [null, di]);
    expect(input.tasks.first.done, [const DoneDay(day: mo, withProof: true)]);
    expect(input.tasks.last.done, [const DoneDay(day: mo, withProof: false)]);
    expect(input.goals, [const GoalFrom(fromDay: mo, goal: 1)]);
    expect(input.auto, [const AutoFrom(fromDay: di, enabled: false)]);
    // a ist storniert, c vor b wegen created_at
    expect(input.events, [
      const MotivationEvent(kind: EventKind.rescue, forDay: mo, onDay: di, seq: 0),
      const MotivationEvent(kind: EventKind.rest, forDay: di, onDay: di, seq: 1),
    ]);

    final today = await loadToday(db, di);
    final direct = await standing(input: input);
    expect(today.standing!.total, direct.total);
    expect(today.standing!.streak, direct.streak);
    expect(today.standing!.tokens, direct.tokens);
    expect(today.standing!.today, direct.today);
    expect(today.autoOn, isFalse);
    expect(today.tomorrowOff, isFalse);
  });

  test('Aktionen aus dem Token-Sheet schreiben die passenden Ereignisse', () async {
    final act = tokenActions(db, di);
    await act.rescue(mo);
    await act.restToday();
    await act.restTomorrow();
    await act.setAuto(false);

    var events = await db.liveTokenEvents();
    expect(
      [for (final e in events) (e.kind, e.forDay, e.onDay)],
      [(TokenKind.rescue, mo, di), (TokenKind.rest, di, di), (TokenKind.rest, mi, di)],
    );
    expect(await db.restPlanned(mi), isTrue);
    expect(await db.autoOn(di), isFalse);
    expect(await db.autoOn(mo), isTrue);

    await act.cancelTomorrow();
    events = await db.liveTokenEvents();
    expect(events.map((e) => e.forDay), [mo, di]);
    expect(await db.restPlanned(mi), isFalse);
  });

  test('Erster Tag ist das früheste Ziel', () async {
    expect(await db.firstDay(), isNull);
    await db.setGoal(2, di);
    await db.setGoal(1, mo);
    expect(await db.firstDay(), mo);
  });

  test('Morgen frei lässt sich zurücknehmen, heute nicht', () async {
    final rescue = await db.addTokenEvent(TokenKind.rescue, forDay: mo, onDay: di);
    final today = await db.addTokenEvent(TokenKind.rest, forDay: di, onDay: di);
    final tomorrow = await db.addTokenEvent(TokenKind.rest, forDay: mi, onDay: di);

    await db.cancelRest(di, today: di);
    await db.cancelRest(mi, today: di);
    await db.cancelRest(mo, today: di);

    final events = {for (final e in await db.select(db.tokenEvents).get()) e.id: e};
    expect(events[rescue]!.kind, TokenKind.rescue);
    expect(events[rescue]!.deletedAt, isNull);
    expect(events[today]!.deletedAt, isNull);
    expect(events[tomorrow]!.deletedAt, isNotNull);
    expect(events[tomorrow]!.onDay, di);
  });

  test('Automatik: der letzte Stand eines Tages gilt, frühere Tage bleiben', () async {
    await db.setAuto(false, mo);
    await db.setAuto(true, di);
    await db.setAuto(false, di);
    final rows = await (db.select(db.autoRescue)..orderBy([(r) => OrderingTerm.asc(r.fromDay)])).get();
    expect([for (final r in rows) (r.fromDay, r.on)], [(mo, false), (di, false)]);
  });

  test('Vorlage wird zur Aufgabe mit Teilschritten', () async {
    final groups = parseTemplates(File('assets/templates/de.json').readAsStringSync());
    final all = [for (final g in groups) ...g.templates];
    expect(all.length, 25);
    // Räume, Pflanzen und Tiere kommen ohne Teilschritte, bis auf „Bad putzen“
    expect(all.every((t) => t.steps.isEmpty || t.steps.length >= 2 && t.steps.length <= 5), isTrue);

    final wash = all.firstWhere((t) => t.title == 'Wäsche waschen');
    await wash.addTo(db, mo);

    final entry = (await loadToday(db, di)).open.single;
    expect(entry.task.title, 'Wäsche waschen');
    expect(ruleOf(entry.task), const RepeatRule(kind: RepeatKind.perWeek, weekdays: 0, perWeek: 1, everyN: 0));
    expect(entry.task.proofMode, Proof.photo);
    expect(entry.task.area, Area.haushalt);
    expect(entry.steps.map((s) => s.title), ['Wäsche sortieren', 'Maschine anmachen', 'Aufhängen', 'Wegräumen']);

    final shopping = all.firstWhere((t) => t.title == 'Einkaufen');
    expect(shopping.rule.weekdays, 1 | 1 << 3);

    final bath = all.firstWhere((t) => t.title == 'Bad putzen');
    expect(bath.rule, const RepeatRule(kind: RepeatKind.everyNDays, weekdays: 0, perWeek: 0, everyN: 7));
    expect(bath.steps, ['Waschbecken', 'Toilette', 'Boden']);
    final id = await bath.addTo(db, mo);
    expect((await db.task(id)).everyN, 7);

    expect(
      {for (final g in groups) g.name: g.area},
      {
        'Haushalt': Area.haushalt,
        'Räume': Area.haushalt,
        'Pflanzen und Tiere': Area.haushalt,
        'Essen': Area.essen,
        'Körper': Area.koerper,
        'Kontakt & Termine': Area.kontakt,
      },
    );
    expect(
      [
        for (final g in groups.where((g) => g.name == 'Räume' || g.name == 'Pflanzen und Tiere'))
          for (final t in g.templates) '${t.title} ${repeatLabel(t.rule)}',
      ],
      [
        'Bad putzen alle 7 Tage',
        'Küche wischen alle 3 Tage',
        'Staubsaugen alle 7 Tage',
        'Bettwäsche wechseln alle 14 Tage',
        'Kühlschrank durchsehen alle 14 Tage',
        'Pflanzen gießen alle 3 Tage',
        'Tier füttern täglich',
        'Katzenklo täglich',
        'Wassernapf täglich',
      ],
    );
  });
}
