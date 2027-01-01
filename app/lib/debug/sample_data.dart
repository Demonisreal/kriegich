import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show BooleanExpressionOperators, ComparableExpr, Value;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../data/bath.dart';
import '../data/cabinet.dart';
import '../data/car_tables.dart';
import '../data/db.dart';
import '../data/gifts.dart';
import '../data/ideas.dart';
import '../data/learn.dart';
import '../data/outing_tables.dart';
import '../data/plants.dart';
import '../data/proofs.dart';
import '../data/pulse_tables.dart';
import '../data/savings_tables.dart';
import '../data/signs.dart';
import '../data/walks.dart';
import '../data/wardrobe.dart';
import '../data/receipts.dart';
import '../data/stash.dart';
import '../features/food/food.dart';
import '../features/household/rooms.dart';
import '../features/ideas/ideas.dart';
import '../features/learn/packs.dart';
import '../features/proof/labels.dart' show noteChips;
import '../features/tasks/templates.dart';
import '../features/therapy/questionnaires.dart';
import '../features/today/today.dart';
import '../features/wardrobe/wardrobe.dart';
import '../src/rust/api/bath.dart' show BathLength;
import '../src/rust/api/energy.dart' show MeterKind, MeterPurpose, MeterUnit, ReadingMark;
import '../src/rust/api/food.dart' show Effort;
import '../src/rust/api/gifts.dart' show GiftState;
import '../src/rust/api/money.dart' show MoneyFlow;
import '../src/rust/api/signs.dart' show SignKind;
import '../src/rust/api/tasks.dart' show RepeatKind;
import '../src/rust/api/therapy.dart';
import '../src/rust/api/walks.dart' show NewWalk;
import '../src/rust/api/wardrobe.dart' show ClothAct;

// ASCII, damit sich mit strings prüfen lässt, dass der Generator nicht im Release landet
const sampleMarker = 'schritt-sample-data';

String _after(String day, int n) => daysBefore(day, -n);

const _words = ['Spaziergang', 'Sonne', 'müde', 'ruhig', 'gekocht', 'Regen', 'lange geschlafen', 'Film geschaut'];

// Testdaten für eine leere DB, nur aus dem Debug-Build; ob ein Tag als geschafft zählt, rechnet Rust
// split nur in der App, die eingefrorenen PDFs kennen eine Zahl für alle Zeiten
Future<void> fillSample(
  AppDb db, {
  required String today,
  int days = 90,
  int seed = 7,
  bool split = false,
  LoadBoegen boegen = loadQuestionnaires,
}) async {
  debugPrint(sampleMarker);
  final rnd = Random(seed);
  final templates = {
    for (final g in await loadTemplates())
      for (final t in g.templates) t.title: t,
  };
  final core = [
    for (final b in await boegen())
      if (coreBoegen.contains(b.id)) b,
  ];
  final zone = (await db.prefs()).timeZone;
  tzdata.initializeTimeZones();
  final where = tz.getLocation(zone);
  final first = daysBefore(today, days - 1);

  // Tief-Woche: die ISO-Woche mit today − 40, Mo bis So
  final low = daysBefore(today, 40);
  final monday = daysBefore(low, DateTime.parse(low).weekday - 1);
  final week = [monday];
  while (week.length < 7) {
    week.add(nextDay(week.last));
  }
  final missed = {week[1], week[4]};
  final rescued = week[2];
  final paused = week[5];
  // ohne jede Erledigung und nur mit der Einnahme um 08:00
  final blank = {...missed, rescued, paused};

  // in der Zone der App, sonst passen Stempel und Uhrzeit auf einem Rechner in anderer Zone nicht zusammen
  DateTime at(String day, int hour, int min) {
    final d = DateTime.parse(day);
    // TZDateTime schreibt drift als Text mit Zone, den es selbst nicht mehr liest
    return DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(where, d.year, d.month, d.day, hour, min).millisecondsSinceEpoch,
    );
  }

  // mindestens 60 % am Nachmittag, damit „Tageszeit“ etwas zu sagen hat
  DateTime doneAt(String day) {
    final hour = rnd.nextDouble() < 0.7
        ? 14 + rnd.nextInt(4)
        : const [7, 9, 11, 12, 13, 18, 19, 20, 21][rnd.nextInt(9)];
    return at(day, hour, rnd.nextInt(60));
  }

  await db.transaction(() async {
    if ((await db.liveTasks()).isNotEmpty) throw StateError('Nur mit leerer Datenbank.');
    await db.setGoal(1, first);
    // nur die eigenen Ereignisse sollen gelten, ab heute wieder wie ab Werk
    await db.setAuto(false, first);
    await db.setAuto(true, today);
    await db.setMedsOn(true, first);

    Future<String> add(String title) => templates[title]!.addTo(db, first);
    Future<String> asking(String title, Proof proof) => db.saveTask(
      templates[title]!.toTask(first).copyWith(proofMode: Value(proof), timerMin: const Value(10)),
      [for (final s in templates[title]!.steps) StepDraft(s)],
    );
    final teeth = await asking('Zähne putzen', Proof.note);
    final walk = await asking('10 Minuten rausgehen', Proof.timer);
    final laundry = await add('Wäsche waschen');
    final trash = await add('Müll rausbringen');
    final bath = await add('Bad putzen');
    final plants = await add('Pflanzen gießen');
    final ideas = await loadRoomIdeas();
    for (final name in ['Küche', 'Schlafzimmer']) {
      await addRoom(db, name, ideas.named(name)!.chores);
    }
    final med = await db.saveMed(
      MedsCompanion(
        name: const Value('Metoprolol'),
        dose: const Value('50 mg'),
        perIntake: const Value(1),
        startDay: Value(first),
      ),
      [8 * 60, 20 * 60],
      count: 60,
    );

    Future<void> done(String task, String day, [ProofDraft proof = ProofDraft.none]) =>
        db.complete(task, day, zone, proof: proof, doneAt: doneAt(day));

    // eigener Würfel, sonst fiele alles andere hinter dem ersten Nachweis neu
    final half = Random(seed + 1);
    ProofDraft maybe(ProofDraft Function() proof) => half.nextBool() ? proof() : ProofDraft.none;

    Future<void> take(String med, String day, int slot, Random dice) {
      final t = at(day, slot ~/ 60, dice.nextInt(20));
      return db
          .into(db.intakes)
          .insert(
            IntakesCompanion.insert(
              id: newId(),
              medId: med,
              localDay: day,
              slotMin: slot,
              amount: 1,
              takenAt: t,
              updatedAt: t,
            ),
          );
    }

    var bathDue = first;
    // alle 3 Tage fällig, immer genau 3 Tage zu spät: eine Fälligkeit alle 6 Tage, alle liegen geblieben
    var plantsLate = _after(first, 3);
    var washDay = 0;
    var trashDays = <int>{};
    final now = DateTime.now();

    for (var day = first, i = 0; day != today; day = nextDay(day), i++) {
      final weekday = DateTime.parse(day).weekday;
      if (weekday == 1 || day == first) {
        washDay = 1 + rnd.nextInt(7);
        trashDays = {1 + rnd.nextInt(3), 4 + rnd.nextInt(4)};
      }

      var walked = false;
      if (blank.contains(day)) {
        await take(med, day, 8 * 60, rnd);
        if (day == rescued) await db.addTokenEvent(TokenKind.rescue, forDay: day, onDay: nextDay(day));
        if (day == paused) await db.addTokenEvent(TokenKind.pause, forDay: day, onDay: day);
      } else {
        await done(teeth, day, maybe(() => ProofDraft.note(noteChips[half.nextInt(noteChips.length)])));
        if (rnd.nextInt(3) < 2) {
          walked = true;
          await done(walk, day, maybe(() => const ProofDraft.timer(10)));
        }
        if (weekday == washDay && rnd.nextDouble() < 0.9) await done(laundry, day);
        if (trashDays.contains(weekday)) await done(trash, day);
        if (day.compareTo(bathDue) >= 0 && (day != bathDue || rnd.nextDouble() < 0.8)) {
          await done(bath, day);
          bathDue = _after(day, 7);
        }
        if (day.compareTo(plantsLate) >= 0) {
          await done(plants, day);
          plantsLate = _after(day, 6);
        }
        await take(med, day, 8 * 60, rnd);
        if (rnd.nextDouble() < 0.9) await take(med, day, 20 * 60, rnd);
      }

      // an Tagen ohne Erledigung fehlt die Stimmung öfter
      if (rnd.nextDouble() < (blank.contains(day) ? 0.3 : 0.85)) {
        final mood = week.contains(day)
            ? 1 + rnd.nextInt(2)
            : (walked ? const [2, 3, 3, 4, 4] : const [1, 2, 2, 3, 3])[rnd.nextInt(5)];
        final drive = rnd.nextDouble() < 0.7 ? (mood + rnd.nextInt(3) - 1).clamp(1, 5) : null;
        final word = rnd.nextDouble() < 0.2 ? _words[rnd.nextInt(_words.length)] : null;
        await db
            .into(db.moods)
            .insert(
              MoodsCompanion.insert(
                id: newId(),
                day: day,
                mood: Value(mood),
                drive: Value(drive),
                word: Value(word),
                updatedAt: now,
              ),
            );
      }
      if (i.isEven) {
        await db
            .into(db.sleep)
            .insert(SleepCompanion.insert(id: newId(), day: day, minutes: (10 + rnd.nextInt(7)) * 30, updatedAt: now));
      }
    }

    await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
    await db.saveReward(30, 'Kino');

    // zwölf Angst-Einträge, sechs davon in den letzten 30 Tagen
    await db.savePrefs(const SettingsCompanion(anxietyOn: Value(true), activitiesOn: Value(true)));
    const triggers = ['Arbeit', 'Supermarkt', 'Bahn', 'Bahn'];
    const helped = ['Atmen', 'Rausgehen', null];
    for (final (i, back) in [85, 78, 70, 62, 51, 40, 28, 21, 15, 9, 5, 2].indexed) {
      if (back >= days) continue;
      await db.addAnxiety(
        at: at(daysBefore(today, back), 8 + rnd.nextInt(12), rnd.nextInt(60)),
        strength: 3 + rnd.nextInt(6),
        minutes: i.isEven ? 10 + rnd.nextInt(4) * 10 : null,
        trigger: triggers[i % 4],
        helped: helped[i % 3],
      );
    }

    // 15 Einträge in den letzten 30 Tagen, drei ohne „nachher“, keiner heute
    final kinds = [
      (await db.addActivity('Spazieren'), 2),
      (await db.addActivity('Lesen'), 1),
      (await db.addActivity('Musik hören'), 0),
    ];
    for (var i = 0; i < 15; i++) {
      if (29 - 2 * i >= days) continue;
      final day = daysBefore(today, 29 - 2 * i);
      final (id, lift) = kinds[i % 3];
      final before = 2 + rnd.nextInt(2);
      final started = at(day, 15, 30);
      await db
          .into(db.activityLog)
          .insert(
            ActivityLogCompanion.insert(
              id: newId(),
              activityId: id,
              day: day,
              startedAt: started,
              before: Value(before),
              after: Value(const {2, 7, 12}.contains(i) ? null : (before + lift - rnd.nextInt(2)).clamp(1, 5)),
              updatedAt: started,
            ),
          );
    }
    for (final back in [40, 12, -3]) {
      await db.saveAppointment(title: 'Dr. Berg', at: at(daysBefore(today, back), 10, 30), kind: ApptKind.psychiatry);
    }
    // jeden Dienstag, auch der nächste
    const session = 'Psychotherapie Frau Kranz';
    for (var back = days - 1; back > -7; back--) {
      final day = daysBefore(today, back);
      if (DateTime.parse(day).weekday != DateTime.tuesday) continue;
      await db.saveAppointment(
        title: session,
        at: at(day, 15, 0),
        kind: apptKind(title: session),
      );
    }
    for (final body in ['Fragen zur neuen Dosis', 'Neues Rezept für Metoprolol', 'Müde am Nachmittag']) {
      await db.addNote(body);
    }
    final checked = at(daysBefore(today, 1), 18, 0);
    await db
        .into(db.appointmentNotes)
        .insert(
          AppointmentNotesCompanion.insert(
            id: newId(),
            body: 'Termin fürs Blutbild',
            doneAt: Value(checked),
            createdAt: checked,
            updatedAt: checked,
          ),
        );
    for (final (back, what, strength) in [(30, 'Übelkeit', 1), (9, 'Kopfschmerzen', 2), (4, 'Müdigkeit', 1)]) {
      await db.addSideEffect(medId: med, day: daysBefore(today, back), what: what, strength: strength);
    }

    // eigener Zufall, damit die Daten darüber gleich bleiben
    final dice = Random(seed + 1);
    if (days > 45) {
      const slots = [8 * 60, 20 * 60];
      await db.saveMed(
        MedsCompanion(id: Value(med), dose: const Value('100 mg')),
        slots,
        doseFrom: daysBefore(today, 45),
      );
      if (split) {
        final from = daysBefore(today, 10);
        await db.saveMed(
          MedsCompanion(id: Value(med)),
          slots,
          pieces: [1, 2],
          doseFrom: from,
        );
        await (db.update(
              db.intakes,
            )..where((t) => t.medId.equals(med) & t.slotMin.equals(slots.last) & t.localDay.isBiggerOrEqualValue(from)))
            .write(const IntakesCompanion(amount: Value(2)));
      }
    }
    if (days > 80) {
      final stopped = daysBefore(today, 30);
      final again = daysBefore(today, 10);
      MedsCompanion captopril(String start) => MedsCompanion(
        name: const Value('Captopril'),
        dose: const Value('25 mg'),
        perIntake: const Value(1),
        startDay: Value(start),
      );
      final old = await db.saveMed(captopril(daysBefore(today, 80)), [21 * 60]);
      await (db.update(db.meds)..where((m) => m.id.equals(old))).write(
        MedsCompanion(deletedDay: Value(stopped), deletedAt: Value(at(stopped, 12, 0))),
      );
      // restartMed beginnt immer heute
      final next = await db.saveMed(captopril(again).copyWith(restartOf: Value(old)), [21 * 60]);
      for (var back = 80; back > 0; back--) {
        final day = daysBefore(today, back);
        if (back <= 30 && back > 10 || blank.contains(day) || dice.nextDouble() >= 0.9) continue;
        await take(back > 30 ? old : next, day, 21 * 60, dice);
      }
    }

    await db.saveDiagnose(
      const DiagnosesCompanion(key: Value('depression'), label: Value('Depression'), suspected: Value(false)),
    );
    await db.savePrefs(
      SettingsCompanion(
        questionnairesOn: Value(core.isNotEmpty),
        questionnaires: Value(jsonEncode([for (final b in core) b.id])),
      ),
    );
    // alle 14 Tage, je Bogen um einen Tag versetzt; heute ist der WHO-5 dran
    final answer = Random(seed + 2);
    for (final (i, b) in core.indexed) {
      final values = [for (final o in b.options) o.value]..sort();
      for (var back = 14 - i; back < days; back += 14) {
        final day = daysBefore(today, back);
        // der Bogen fragt nach zwei Wochen, die Tief-Woche wirkt also nach
        final heavy = day.compareTo(week.first) >= 0 && day.compareTo(_after(week.last, 13)) <= 0;
        // beim WHO-5 sind schwere Tage niedrige Werte
        final high = heavy != (b.id == 'who5');
        final filled = at(day, 19, answer.nextInt(60));
        await db
            .into(db.questionnaireAnswers)
            .insert(
              QuestionnaireAnswersCompanion.insert(
                id: newId(),
                bogenId: b.id,
                version: b.version,
                day: day,
                at: filled,
                answers: jsonEncode({
                  for (final item in b.items)
                    // Sicherheitsfragen immer 0, Testdaten sollen keine Hilfe-Seite auslösen
                    item.id: b.safety.contains(item.id)
                        ? 0
                        : high
                        ? values[values.length - 1 - answer.nextInt(2)]
                        : values[answer.nextInt(2)],
                }),
                complete: true,
                updatedAt: filled,
              ),
            );
      }
    }

    await db.savePrefs(
      const SettingsCompanion(
        consumptionOn: Value(true),
        symptomsOn: Value(true),
        bodyOn: Value(true),
        sleepDiaryOn: Value(true),
      ),
    );
    final fields = Random(seed + 4);
    final recent = daysBefore(today, 14);
    final slept = {for (final s in await db.sleepBetween(first, today)) s.day: s.minutes};
    for (var day = first, i = 0; day != today; day = nextDay(day), i++) {
      if (fields.nextDouble() < 0.8) {
        final drunk = {
          Substance.caffeine: 1 + fields.nextInt(4),
          Substance.alcohol: DateTime.parse(day).weekday > 4 ? fields.nextInt(4) : 0,
        };
        for (final MapEntry(key: kind, value: amount) in drunk.entries) {
          await db
              .into(db.consumption)
              .insert(ConsumptionCompanion.insert(id: newId(), day: day, kind: kind, amount: amount, updatedAt: now));
        }
      }
      if (i % 4 == 1) {
        final kind = Complaint.values[fields.nextInt(Complaint.values.length)];
        await db
            .into(db.symptoms)
            .insert(
              SymptomsCompanion.insert(
                id: newId(),
                day: day,
                kind: kind,
                strength: 1 + fields.nextInt(week.contains(day) ? 3 : 2),
                updatedAt: now,
              ),
            );
      }
      if (i.isOdd) {
        await db
            .into(db.appetite)
            .insert(
              AppetiteCompanion.insert(
                id: newId(),
                day: day,
                level: week.contains(day) ? 1 + fields.nextInt(2) : 2 + fields.nextInt(3),
                updatedAt: now,
              ),
            );
      }
      if (i % 7 == 6) await db.saveWeight(day, 71400 - i * 10 + fields.nextInt(7) * 100);
      // jede zweite Nacht, zuletzt jede fürs Schlafprogramm; die Bettzeit ergibt sich aus der Dauer
      if (slept[day] case final minutes? when i % 4 == 0 || day.compareTo(recent) > 0) {
        final latency = 5 + fields.nextInt(8) * 5;
        final awake = fields.nextInt(4) * 5;
        final up = at(day, 7, fields.nextInt(4) * 15);
        await db.saveSleepDiary(
          day,
          SleepTimes(
            bedAtMs: up.subtract(Duration(minutes: minutes + latency + awake)).millisecondsSinceEpoch,
            upAtMs: up.millisecondsSinceEpoch,
            minutes: minutes,
          ),
          latencyMin: latency,
          wakings: awake ~/ 5,
          awakeMin: awake,
          rested: 2 + fields.nextInt(3),
          own: true,
        );
      }
    }

    await db.savePrefs(
      const SettingsCompanion(
        sessionOn: Value(true),
        homeworkOn: Value(true),
        situationsOn: Value(true),
        ratingsOn: Value(true),
      ),
    );
    final talk = Random(seed + 5);
    final protocol = await db.saveTask(
      TasksCompanion(
        title: const Value('Gedankenprotokoll'),
        area: const Value(Area.kontakt),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(first),
        homework: const Value(true),
      ),
      const [],
    );
    for (var day = first; day != today; day = nextDay(day)) {
      if (week.contains(day)) continue;
      await db
          .into(db.completions)
          .insert(
            CompletionsCompanion.insert(
              id: newId(),
              taskId: protocol,
              localDay: day,
              timeZone: zone,
              // am Nachmittag wie die meisten anderen, sonst verschwände der Hinweis zur Tageszeit
              doneAt: at(day, 14 + talk.nextInt(4), talk.nextInt(60)),
            ),
          );
    }
    const kept = ['Gedanken aufschreiben hilft mir.', 'Kleine Pausen einplanen.', 'Nein sagen ist erlaubt.'];
    const went = [
      'Ging leichter als letzte Woche.',
      'Abends war ich zu müde für lange Sätze.',
      'Einmal im Bus geschrieben.',
    ];
    final sessions = [
      for (final a in await db.liveAppointments())
        if (a.kind == ApptKind.therapy && a.at.isBefore(at(today, 0, 0))) a,
    ];
    for (final (i, a) in sessions.indexed) {
      await db.saveSessionReview(
        a.id,
        understood: 3 + talk.nextInt(3),
        topics: 3 + talk.nextInt(3),
        approach: 2 + talk.nextInt(4),
        overall: 3 + talk.nextInt(3),
        takeaway: kept[i % 3],
      );
      final eve = daysBefore(a.at.toIso8601String().substring(0, 10), 1);
      if (i % 3 == 2 && !week.contains(eve)) await db.saveTaskNote(protocol, eve, went[i ~/ 3 % 3]);
    }
    for (final (back, situation, feeling, strength, thought, behavior) in [
      (74, 'Streit am Telefon', 'Angst', 7, 'Das war unfair', 'Aufgelegt'),
      (55, 'Zug verpasst', 'Ärger', 6, 'Jetzt komme ich zu spät', 'Den nächsten genommen'),
      (33, 'Regen beim Ausflug', 'Enttäuschung', 8, 'Der Tag ist gelaufen', null),
      (19, 'Paket kam nicht an', 'Ärger', 5, 'Immer passiert mir das', 'Beim Absender gefragt'),
      (11, 'Blumen bekommen', 'Freude', null, null, 'Danke gesagt'),
      (3, 'Vortrag gehalten', 'Angst', 4, 'Ich verspreche mich', 'Trotzdem fertig vorgetragen'),
    ]) {
      if (back >= days) continue;
      await db.addSituation(
        at: at(daysBefore(today, back), 9 + talk.nextInt(9), talk.nextInt(60)),
        situation: situation,
        feeling: feeling,
        strength: strength,
        thought: thought,
        behavior: behavior,
      );
    }
    for (final (i, a) in (await db.activityLogBetween(first, today)).indexed) {
      if (i.isOdd) continue;
      await db.rate(Rated(logId: a.id), (mastery: 2 + talk.nextInt(6), pleasure: 3 + talk.nextInt(7)));
    }
    for (final (i, a) in (await db.anxietyBetween(first, today)).indexed) {
      if (a.helped != 'Atmen' && i % 6 != 1) continue;
      await (db.update(
        db.anxietyLog,
      )..where((x) => x.id.equals(a.id))).write(AnxietyLogCompanion(after: Value(a.strength - 1 - talk.nextInt(3))));
    }

    await db.setDbtOn(true);
    for (final (name, high) in [
      ('Treppen steigen', true),
      ('Kühlpack', true),
      ('Kalt duschen', true),
      ('Spaziergang', false),
      ('Musik mit Kopfhörern', false),
    ]) {
      await db.addSkill(name, high: high);
    }
    final dbt = Random(seed + 6);
    final skills = await db.liveSkills();
    final onCard = await db.liveDiaryFields();
    for (var back = days - 1; back >= 0; back--) {
      final day = daysBefore(today, back);
      if (back % 3 == 1) {
        for (var i = 2 + dbt.nextInt(2); i > 0; i--) {
          await db.addTension(at(day, 9 + dbt.nextInt(12), dbt.nextInt(60)), 20 + 10 * dbt.nextInt(8));
        }
      }
      if (back == 0 || dbt.nextInt(10) >= 7) continue;
      // Drang bleibt niedrig und nie „gehandelt“, das sind nur Beispieldaten
      final card = {
        for (final f in onCard) f.id: f.kind == DiaryKind.urge ? max(0, dbt.nextInt(5) - 2) : 1 + dbt.nextInt(4),
      };
      await db
          .into(db.diaryCards)
          .insert(
            DiaryCardsCompanion.insert(
              id: newId(),
              day: day,
              values: jsonEncode(card),
              acted: '[]',
              skills: jsonEncode([if (dbt.nextBool()) skills[dbt.nextInt(skills.length)].id]),
              updatedAt: at(day, 21, 0),
            ),
          );
    }

    final plate = Random(seed + 7);
    final menu = await loadFoodIdeas();
    for (final name in menu.starters(each: 4)) {
      await addIdea(db, menu.named(name)!);
    }
    final dishes = await db.liveDishes();
    for (var back = days - 1; back > 0; back--) {
      final day = daysBefore(today, back);
      // nicht jeder Tag ist eingetragen
      if (plate.nextInt(10) >= 6) continue;
      final dish = dishes[plate.nextInt(dishes.length)];
      final pot = dish.effort == Effort.cook ? await db.cook(dish, day) : null;
      final hour = 12 + plate.nextInt(8);
      await db.saveMeal(
        MealsCompanion(
          day: Value(day),
          at: Value(plate.nextBool() ? at(day, hour, 0) : null),
          name: Value(dish.name),
          dishId: Value(dish.id),
          potId: Value(pot?.id),
          share: Value(pot == null ? null : 1),
          shareKind: Value(pot == null ? null : ShareKind.portion),
          liked: Value(plate.nextInt(3) == 0 ? 1 + plate.nextInt(3) : null),
        ),
      );
    }
    final soup = dishes.firstWhere((d) => d.effort == Effort.cook);
    await db.planDish(nextDay(today), soup.id);
    final lines = await db.dishLines(soup.id);
    await db.putOnList([
      for (final i in lines) (name: i.name, amount: i.amount, unit: i.unit, kind: menu.kindOf(i.name), line: i.id),
    ], plan: (await db.planBetween(nextDay(today), nextDay(today))).single.$1);

    // nur Rollen, keine Namen
    for (final (name, away, christmas, budget, things) in [
      ('Mama', 16, true, 5000, [('Buch', 1800, GiftState.got), ('Blumen', null, GiftState.idea)]),
      ('Ein Freund', 95, false, null, [('Konzertkarten', 4500, GiftState.idea)]),
      ('Oma', null, true, 2500, [('Kerze', 1200, GiftState.got), ('Pflanze', null, GiftState.idea)]),
    ]) {
      final date = away == null ? null : DateTime.parse(_after(today, away));
      final person = await db.saveGiftPerson(
        GiftPeopleCompanion(
          name: Value(name),
          birthMonth: Value(date?.month),
          birthDay: Value(date?.day),
          christmas: Value(christmas),
          budgetCents: Value(budget),
        ),
      );
      for (final (what, cents, state) in things) {
        final gift = await db.saveGift(GiftsCompanion(what: Value(what), personId: Value(person), cents: Value(cents)));
        if (state != GiftState.idea) await db.markGift(gift, state);
      }
    }
    for (final wish in ['Kopfhörer', 'Ein Ausflug']) {
      await db.saveGift(GiftsCompanion(what: Value(wish)));
    }

    for (final (i, t) in ideaTemplates.where((t) => t.cost == 0).take(12).indexed) {
      final idea = await db.saveIdea(ideaRow(t));
      if (i.isOdd || i >= days) continue;
      await db
          .into(db.ideaLog)
          .insert(
            IdeaLogCompanion.insert(
              id: newId(),
              ideaId: idea,
              day: daysBefore(today, i + 1),
              liked: Value(1 + i % 3),
              asked: const Value(true),
              updatedAt: at(daysBefore(today, i + 1), 20, 0),
            ),
          );
    }

    final worn = <String>[];
    for (final name in ['T-Shirt', 'Hoodie', 'Jeans', 'Sneaker', 'Regenjacke', 'Wollpullover']) {
      worn.add(await db.addCloth(clothFrom(clothIdea(name)!, today: first)));
    }
    await db.wear(worn.take(4).toList(), daysBefore(today, 5));
    await db.markClothes([worn.last], daysBefore(today, 2), ClothAct.basket);
    await db.keepMatches(worn.take(5).toList(), [
      (ids: worn.take(4).toList(), why: 'Der Hoodie über dem Shirt passt gut zur schlichten Jeans.', style: 8),
      (ids: [worn[0], worn[2], worn[3]], why: 'Shirt, Jeans und Sneaker sind alle schlicht.', style: 7),
    ]);

    for (final (name, summer, winter, back) in [('Monstera', 7, 14, 14), ('Grünlilie', 6, 10, 3)]) {
      await db.addPlant(
        PlantsCompanion(
          name: Value(name),
          species: Value(name),
          light: const Value('hell'),
          summerDays: Value(summer),
          winterDays: Value(winter),
          addedDay: Value(first),
        ),
        watered: daysBefore(today, back),
      );
    }
    await _fillHome(db, today);
    await _fillCabinet(db, today);
    await _fillStash(db, today, soup);

    for (final (kind, body) in const [
      (PlanKind.help, 'Kurz rausgehen'),
      (PlanKind.help, 'Eine Sache am Tag reicht'),
      (PlanKind.skip, 'Schlagzeilen lesen'),
      (PlanKind.person, 'Ein Freund'),
    ]) {
      await db.savePlanItem(stage: PlanStage.early, kind: kind, body: body);
    }
    final own = await db.addOwnSign('Rückzug', ask: true, today: first);
    await db.saveSign(kind: SignKind.anxious, bound: 5, days: 4, today: first);
    for (var back = 1; back <= 40; back++) {
      await db.saveSignDays(daysBefore(today, back), asked: [own], yes: {if (back % 3 == 0) own});
    }

    await db.openBathSteps();
    for (var back = days - 1; back > 0; back -= 4) {
      final day = daysBefore(today, back);
      await db
          .into(db.bathRounds)
          .insert(
            BathRoundsCompanion.insert(
              id: newId(),
              day: day,
              length: BathLength.values[back % 3],
              doneAt: at(day, 9, 0),
              updatedAt: at(day, 9, 0),
            ),
          );
    }
    await db.startTopic(learnPacks.first);
    for (final (i, back) in const [9, 6, 3].indexed) {
      await (db.update(db.morsels)..where((m) => m.id.equals('weltraum-0${i + 1}'))).write(
        MorselsCompanion(readDay: Value(daysBefore(today, back))),
      );
    }
    for (final (back, title, series) in const [(8, 'Der stille Hafen', null), (4, 'Folge 3', 'Leuchtturm Nord')]) {
      final day = daysBefore(today, back);
      await db
          .into(db.watched)
          .insert(
            WatchedCompanion.insert(
              id: newId(),
              day: day,
              title: title,
              series: Value(series),
              itemId: 'probe-$back',
              updatedAt: at(day, 20, 30),
            ),
          );
    }
    await db
        .into(db.wishes)
        .insert(
          WishesCompanion.insert(
            id: newId(),
            title: 'Nebel über der Marsch',
            year: const Value(2025),
            updatedAt: at(daysBefore(today, 3), 21, 10),
          ),
        );
    await db.addWalk(
      newId(),
      NewWalk(
        startedMs: at(daysBefore(today, 2), 17, 10).millisecondsSinceEpoch,
        line: '[[[0.01,0.02],[0.01,0.0204]]]',
      ),
    );
    await _fillSavings(db, today, at);
    await _fillEnergy(db, today, at);
    await _fillClimb(db, today, at);
    await _fillPlans(db, today, at, soup);
    await _fillPulse(db, today, at);
  });
}

typedef _At = DateTime Function(String day, int hour, int min);

Future<void> _fillSavings(AppDb db, String today, _At at) async {
  final bike = newId(), car = newId();
  final paid = daysBefore(today, 6);
  await db.batch((b) {
    b
      ..insertAll(db.saveGoals, [
        SaveGoalsCompanion.insert(
          id: bike,
          title: 'Fahrrad',
          cents: 60000,
          priceDay: daysBefore(today, 20),
          position: 0,
          updatedAt: at(daysBefore(today, 20), 17, 0),
        ),
        SaveGoalsCompanion.insert(
          id: newId(),
          title: 'Kopfhörer',
          cents: 15000,
          priceDay: daysBefore(today, 9),
          position: 1,
          updatedAt: at(daysBefore(today, 9), 19, 30),
        ),
      ])
      ..insertAll(db.saveSteps, [
        for (final (back, cents, way) in const [
          (15, 5000, PotWay.account),
          (8, 2000, PotWay.other),
          (3, -1000, PotWay.other),
        ])
          SaveStepsCompanion.insert(
            id: newId(),
            goalId: bike,
            at: at(daysBefore(today, back), 12, 0),
            day: daysBefore(today, back),
            cents: cents,
            way: way,
            updatedAt: at(daysBefore(today, back), 12, 0),
          ),
      ])
      ..insert(
        db.cars,
        CarsCompanion.insert(
          id: car,
          title: const Value('Auto'),
          fuel: const Value(CarFuel.e10),
          inspection: Value(_after(today, 150).substring(0, 7)),
          updatedAt: at(daysBefore(today, 40), 11, 0),
        ),
      )
      ..insertAll(db.carLog, [
        for (final (back, km, ml, cents) in const [(34, 41000, 40000, 7196), (20, 41570, 39000, 7016)])
          CarLogCompanion.insert(
            id: newId(),
            carId: car,
            kind: CarEntry.fuel,
            day: daysBefore(today, back),
            km: Value(km),
            ml: Value(ml),
            full: const Value(true),
            cents: Value(cents),
            updatedAt: at(daysBefore(today, back), 17, 20),
          ),
        CarLogCompanion.insert(
          id: newId(),
          carId: car,
          kind: CarEntry.repair,
          day: paid,
          cents: const Value(24000),
          lastsMonths: const Value(12),
          what: const Value('Bremsen'),
          updatedAt: at(paid, 16, 0),
        ),
      ]);
  });
}

Future<void> _fillEnergy(AppDb db, String today, _At at) async {
  final deal = newId(), meter = newId(), advance = newId();
  final begun = daysBefore(today, 200);
  await db.batch((b) {
    b
      ..insert(
        db.moneyItems,
        MoneyItemsCompanion.insert(
          id: advance,
          title: 'Strom',
          cents: 7500,
          flow: MoneyFlow.cost,
          anchorDay: begun,
          updatedAt: at(begun, 18, 0),
        ),
      )
      ..insert(
        db.energyDeals,
        EnergyDealsCompanion.insert(
          id: deal,
          itemId: Value(advance),
          startDay: Value(begun),
          advances: Value('[{"from":"$begun","cents":7500}]'),
          updatedAt: at(begun, 18, 0),
        ),
      )
      ..insert(
        db.meters,
        MetersCompanion.insert(
          id: meter,
          title: 'Strom',
          kind: MeterKind.power,
          purpose: MeterPurpose.daily,
          unit: MeterUnit.kwh,
          dealId: Value(deal),
          updatedAt: at(begun, 18, 0),
        ),
      )
      ..insertAll(db.meterReadings, [
        for (final (back, high) in const [(565, 40100000), (200, 42300000), (95, 42930000), (8, 43450000)])
          MeterReadingsCompanion.insert(
            id: newId(),
            meterId: meter,
            day: daysBefore(today, back),
            high: high,
            mark: ReadingMark.read,
            updatedAt: at(daysBefore(today, back), 18, 0),
          ),
      ])
      ..insert(
        db.meterRates,
        MeterRatesCompanion.insert(
          id: newId(),
          meterId: meter,
          fromDay: daysBefore(today, 565),
          high: 34500,
          base: const Value(12000),
          updatedAt: at(begun, 18, 0),
        ),
      );
  });
}

Future<void> _fillClimb(AppDb db, String today, _At at) => db.batch((b) {
  final begun = daysBefore(today, 9);
  b
    ..insertAll(db.climbDays, [
      for (final (back, steps) in const [(9, 3200), (8, 1100), (6, 5400), (5, 2300), (2, 4100), (1, 900)])
        ClimbDaysCompanion.insert(
          day: daysBefore(today, back),
          steps: steps,
          updatedAt: at(daysBefore(today, back), 21, 0),
        ),
    ])
    ..insert(
      db.climbPicks,
      ClimbPicksCompanion.insert(seq: const Value(1), peak: 'brocken', atM: 0, day: begun, updatedAt: at(begun, 18, 0)),
    )
    ..insertAll(db.hutDays, [
      for (final (back, hands) in const [(9, 1), (8, 2), (7, 0), (6, 3), (5, 1)])
        HutDaysCompanion.insert(
          day: daysBefore(today, back),
          hands: hands,
          updatedAt: at(daysBefore(today, back), 21, 0),
        ),
    ])
    ..insert(
      db.hutPicks,
      HutPicksCompanion.insert(
        seq: const Value(1),
        part: 'lantern',
        atHands: 0,
        day: begun,
        updatedAt: at(begun, 18, 5),
      ),
    );
});

Future<void> _fillPlans(AppDb db, String today, _At at, Dish soup) async {
  final room = newId();
  final day = daysBefore(today, 4);
  await db.batch((b) {
    b
      ..insert(
        db.filmMarks,
        FilmMarksCompanion.insert(
          id: newId(),
          kind: 'movie',
          tmdbId: const Value(900001),
          title: 'Der stille Hafen',
          year: const Value(2019),
          genres: const Value('[18]'),
          mark: 3,
          updatedAt: at(daysBefore(today, 8), 22, 30),
        ),
      )
      ..insert(
        db.filmMarks,
        FilmMarksCompanion.insert(
          id: newId(),
          kind: 'tv',
          tmdbId: const Value(900002),
          title: 'Nebel im Tannenwald',
          year: const Value(2021),
          genres: const Value('[80]'),
          mark: 0,
          updatedAt: at(daysBefore(today, 6), 21, 10),
        ),
      )
      ..insert(
        db.cookDays,
        CookDaysCompanion.insert(
          id: newId(),
          day: _after(today, 2),
          days: 4,
          picks: jsonEncode([
            {'dish': soup.id, 'portions': 4},
          ]),
          updatedAt: at(day, 18, 0),
        ),
      )
      ..insert(
        db.outings,
        OutingsCompanion.insert(
          id: newId(),
          day: _after(today, 3),
          title: 'Waldsee',
          kind: const Value('lake'),
          stayMin: 120,
          updatedAt: at(day, 18, 10),
        ),
      )
      ..insert(
        db.outingMarks,
        OutingMarksCompanion.insert(
          spot: 'Q0',
          mark: const Value(SpotMark.saved),
          title: 'Alte Mühle',
          shownOn: Value(day),
          updatedAt: at(day, 18, 12),
        ),
      )
      ..insert(
        db.makeovers,
        MakeoversCompanion.insert(
          id: room,
          kind: 'living',
          wishes: const Value('["brighter"]'),
          budgetCents: 0,
          noDrill: true,
          noPaint: false,
          day: day,
          askedAt: Value(at(day, 15, 0)),
          updatedAt: at(day, 15, 0),
        ),
      )
      ..insert(
        db.makeoverIdeas,
        MakeoverIdeasCompanion.insert(
          id: newId(),
          makeoverId: Value(room),
          position: 0,
          title: 'Sessel ans Fenster',
          effect: 'Du sitzt tagsüber im Hellen.',
          steps: '[{"text":"Platz links neben dem Fenster frei machen","minutes":5}]',
          have: const Value('["Sessel"]'),
          updatedAt: at(day, 15, 1),
        ),
      );
  });
}

Future<void> _fillPulse(AppDb db, String today, _At at) {
  final yesterday = daysBefore(today, 1);
  final four = at(yesterday, 4, 0).millisecondsSinceEpoch ~/ Duration.millisecondsPerHour;
  return db.batch(
    (b) => b
      ..insertAll(db.pulseHours, [
        for (final (i, bpm) in const [56, 55, 58, 74, 72, 76, 78, 92, 75].indexed)
          PulseHoursCompanion.insert(hour: Value(four + i), bpm: bpm),
      ])
      ..insert(db.oxygenNights, OxygenNightsCompanion.insert(day: yesterday, percent: 95))
      ..insert(
        db.workouts,
        WorkoutsCompanion.insert(
          id: newId(),
          day: yesterday,
          startAt: at(yesterday, 15, 10),
          endAt: at(yesterday, 15, 45),
          kind: WorkoutKind.walk,
          bpm: const Value(104),
        ),
      ),
  );
}

Future<void> _fillStash(AppDb db, String today, Dish dish) async {
  await db.putAway(
    StashItemsCompanion(
      kind: const Value(StashKind.food),
      name: Value(dish.name),
      dishId: Value(dish.id),
      left: const Value(2),
      place: const Value(StashPlace.freezer),
      sinceDay: Value(daysBefore(today, 12)),
    ),
  );
  await db.putAway(
    const StashItemsCompanion(
      kind: Value(StashKind.thing),
      name: Value('Kuscheldecke'),
      place: Value(StashPlace.other),
      placeName: Value('Neben dem Sofa'),
    ),
  );
}

// genug Käufe, dass Klopapier beim Öffnen der Liste von selbst dazukommt
Future<void> _fillHome(AppDb db, String today) async {
  await db.putOnList([
    for (final (name, kind) in [
      ('Klopapier', GroceryKind.household),
      ('Milch', GroceryKind.food),
      ('Brot', GroceryKind.food),
    ])
      (name: name, amount: null, unit: null, kind: kind, line: null),
  ]);
  final rows = {for (final (row, g) in await db.shoppingList()) g.name: row};
  for (final (name, ago) in [
    ('Klopapier', [38, 29, 19, 9]),
    ('Milch', [3]),
  ]) {
    await db.deleteItem(rows[name]!.id);
    for (final n in ago) {
      await db
          .into(db.purchases)
          .insert(
            PurchasesCompanion.insert(
              id: newId(),
              groceryId: rows[name]!.groceryId,
              day: daysBefore(today, n),
              updatedAt: DateTime.now(),
            ),
          );
    }
  }
  await db.tickItem(rows['Brot']!.id);
  await db.addDraft(
    jsonEncode({
      'readable': true,
      'shop': 'REWE',
      'date': daysBefore(today, 1),
      'time': '18:24',
      'number': '4711',
      'total_cents': 1158,
      'lines': [
        {'raw': 'BIO MILCH 1,5%', 'kind': 'goods', 'qty': 2, 'unit_cents': 129, 'cents': 258, 'guess': 'Milch'},
        {'raw': 'KLOPAPIER 3LG 8ST', 'kind': 'goods', 'cents': 379, 'guess': 'Klopapier', 'household': true},
        {'raw': 'KAFFEE GEMAHLEN', 'kind': 'goods', 'cents': 649, 'guess': 'Kaffee'},
        {'raw': 'RABATT', 'kind': 'discount', 'cents': -28, 'for_line': 2},
        {'raw': 'LEERGUT', 'kind': 'deposit_return', 'cents': -100},
      ],
    }),
  );
}

// eine abgelaufene Packung, eine Lücke, und jede Art von Ort
Future<void> _fillCabinet(AppDb db, String today) async {
  await db.savePrefs(const SettingsCompanion(cabinetOn: Value(true)));
  String month(int ahead) => _after(today, ahead * 30).substring(0, 7);
  for (final (kind, name, place, placeName, expires) in [
    (CabinetKind.remedy, 'Beispielin 200', CabinetPlace.bath, '', month(-3)),
    (CabinetKind.remedy, 'Nasenspray', CabinetPlace.bedroom, '', month(7)),
    (CabinetKind.remedy, 'Mustertropfen', CabinetPlace.fridge, '', month(20)),
    (CabinetKind.supply, 'Pflaster', CabinetPlace.other, 'Rucksack', null),
    (CabinetKind.supply, 'Fieberthermometer', CabinetPlace.bath, '', null),
    (CabinetKind.supply, 'Mullbinden', CabinetPlace.bath, '', null),
  ]) {
    await db.saveCabinet((kind: kind, name: name, place: place, placeName: placeName, expires: expires));
  }
  await db.missCabinet((await db.liveCabinet()).firstWhere((c) => c.name == 'Mullbinden'));
  // sonst wäre „Heute“ nach dem Eintragen 90 Tage still
  await (await db.quietCabinet(today)).undo();
}
