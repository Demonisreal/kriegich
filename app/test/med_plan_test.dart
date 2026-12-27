import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/med_plan.dart';
import 'package:schritt/features/history/labels.dart' show doseChangeStep;
import 'package:schritt/features/meds/med_editor_screen.dart';
import 'package:schritt/features/meds/meds_screen.dart';
import 'package:schritt/features/meds/slot_sheet.dart';
import 'package:schritt/features/meds/switch_sheet.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/tasks/labels.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const early = 8 * 60, noon = 12 * 60, late = 20 * 60;

void main() {
  late DatedDb db;
  late String today;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tzdata.initializeTimeZones();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    rootBundle.clear();
  });
  tearDown(() => db.close());

  String ago(int days) => daysBefore(today, days);

  Future<String> add(List<int> slots, {List<double>? pieces, double each = 1, double? count, int since = 20}) =>
      db.saveMed(
        MedsCompanion(
          name: const Value('Mittel A'),
          dose: const Value('50 mg'),
          perIntake: Value(each),
          startDay: Value(ago(since)),
        ),
        slots,
        pieces: pieces,
        count: count,
      );

  Future<void> change(String id, List<int> slots, List<double> pieces, {int? from, String? dose}) => db.saveMed(
    MedsCompanion(id: Value(id), perIntake: Value(pieces.first), dose: Value.absentIfNull(dose)),
    slots,
    pieces: pieces,
    doseFrom: from == null ? null : ago(from),
  );

  Future<MedFacts> facts(String id) async => (await db.medFacts()).firstWhere((f) => f.id == id);

  // was an dem Tag galt, je Uhrzeit
  Future<List<double>> on(String id, int daysAgo, [List<int> slots = const [early, late]]) async {
    final med = await facts(id);
    return [for (final s in slots) piecesAt(med: med, day: ago(daysAgo), slotMin: s)];
  }

  Future<Stock> left(String id) async =>
      (await stock(med: await facts(id), nowMs: DateTime.now().millisecondsSinceEpoch, day: today))!;

  Future<List<List<Object?>>> rows(String id) async => [
    for (final s in await db.select(db.medSlots).get())
      if (s.medId == id) [s.fromDay, jsonDecode(s.slots), s.pieces == null ? null : readPieces(s.pieces!)],
  ]..sort((a, b) => '${a.first}'.compareTo('${b.first}'));

  Future<List<String>> steps(String id) async => [
    for (final c in await db.doseChangesOf(id)) doseChangeStep(c).replaceAll('\u00a0', ' '),
  ];

  group('Speichern', () {
    test('verschiedene Zahlen: 30 Stück reichen 10 Tage, Abhaken zieht 1 und dann 2 ab', () async {
      final id = await add([early, late], pieces: [1, 2], count: 30);
      expect(await rows(id), [
        [
          ago(20),
          [early, late],
          [1.0, 2.0],
        ],
      ]);
      expect((await db.med(id)).perIntake, 1);
      expect(((await left(id)).left, (await left(id)).daysLeft), (30, 10));

      // Zählung und Einnahme in derselben Millisekunde gelten nicht als „danach“
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.setMedsOn(true, ago(20));
      for (final (slot, rest) in [(early, 29.0), (late, 27.0)]) {
        final med = (await loadToday(db, today)).meds.single;
        await db.take(id, today, slot, med.piecesAt(slot));
        expect((await left(id)).left, rest);
      }
      await db.undoTake(id, today, late);
      expect((await left(id)).left, 29);
    });

    test('gleiche Zahlen und eine einzige Zeit bleiben eine Zahl', () async {
      final id = await add([early, late], pieces: [2, 2], each: 2);
      expect(await rows(id), [
        [
          ago(20),
          [early, late],
          null,
        ],
      ]);
      expect((await db.med(id)).perIntake, 2);
    });

    test('verschobene Zeit nimmt ihre Zahl mit und ist keine Dosis-Änderung', () async {
      final id = await add([early, late], pieces: [1, 2]);
      await change(id, [early, 21 * 60], [1, 2]);
      expect(await rows(id), [
        [
          ago(20),
          [early, late],
          [1.0, 2.0],
        ],
        [
          today,
          [early, 21 * 60],
          [1.0, 2.0],
        ],
      ]);
      expect(await steps(id), isEmpty);
    });

    test('nur andere Zahlen bei gleichen Zeiten werden gespeichert', () async {
      final id = await add([early, late]);
      await change(id, [early, late], [1, 2], from: 0);
      expect(await on(id, 0), [1, 2]);
      expect(await on(id, 1), [1, 1]);
      await change(id, [early, late], [1, 3], from: 0);
      expect(await on(id, 0), [1, 3]);
      expect(await steps(id), ['08:00 1 Stück, 20:00 1 Stück auf 08:00 1 Stück, 20:00 3 Stück']);
    });

    test('rückwirkend: ab dem Tag neu, davor alt, Einnahmen und Tag bleiben', () async {
      final id = await add([early, late]);
      await db.setMedsOn(true, ago(20));
      await db.setGoal(1, ago(20));
      for (final slot in [early, late]) {
        await db.take(id, ago(5), slot, 1);
      }
      Future<DayStatus> status() async {
        return (await standing(input: (await motivationInput(db, ago(5)))!)).today;
      }

      final before = await status();
      await change(id, [early, late], [1, 2], from: 7);
      expect(
        [await on(id, 8), await on(id, 7), await on(id, 0)],
        [
          [1, 1],
          [1, 2],
          [1, 2],
        ],
      );
      expect([for (final t in (await facts(id)).intakes) t.amount], [1, 1]);
      expect(await status(), before);
    });

    test('Streichen einer Zeit lässt die Restzahl stehen, ohne Dosis-Änderung', () async {
      final id = await add([early, late], pieces: [1, 2], count: 30);
      await change(id, [late], [2]);
      expect((await rows(id)).last, [
        today,
        [late],
        [2.0],
      ]);
      expect((await db.med(id)).perIntake, 1);
      expect(await steps(id), isEmpty);
      expect(await on(id, 3), [1, 2]);
      expect((await left(id)).daysLeft, 15);
      // von dort weiter: die alte Zahl steht im Verlauf, nicht die einheitliche
      await change(id, [late], [3], from: 0);
      expect(await steps(id), ['2 Stück auf 3 Stück']);
      expect((await rows(id)).last, [
        today,
        [late],
        null,
      ]);
      expect(await on(id, 3), [1, 2]);
    });

    test('zurück auf überall gleich', () async {
      final id = await add([early, late], pieces: [1, 2]);
      await change(id, [early, late], [2, 2], from: 3);
      expect((await db.med(id)).perIntake, 2);
      expect(
        [await on(id, 4), await on(id, 3), await on(id, 0)],
        [
          [1, 2],
          [2, 2],
          [2, 2],
        ],
      );
      expect(await steps(id), ['08:00 1 Stück, 20:00 2 Stück auf 08:00 2 Stück, 20:00 2 Stück']);
    });

    test('zweite Änderung am selben Tag: gleiche Zahlen löschen sie, andere berichtigen sie', () async {
      final id = await add([early, late]);
      await change(id, [early, late], [3, 3], from: 4);
      // von 1 und 1 über 3 und 3 auf 1 und 2
      await change(id, [early, late], [1, 2], from: 4);
      expect(await steps(id), ['08:00 1 Stück, 20:00 1 Stück auf 08:00 1 Stück, 20:00 2 Stück']);
      expect(
        [await on(id, 5), await on(id, 0)],
        [
          [1, 1],
          [1, 2],
        ],
      );
      await change(id, [early, late], [1, 1], from: 4);
      expect(await steps(id), isEmpty);
      expect(
        [await on(id, 5), await on(id, 0)],
        [
          [1, 1],
          [1, 1],
        ],
      );
    });

    test('zurück auf verschiedene Zahlen holt auch die einheitliche Zahl zurück', () async {
      final id = await add([early, late]);
      await change(id, [early, noon, late], [1, 2, 1]);
      await change(id, [early, noon, late], [3, 3, 3], from: 0);
      await change(id, [early, noon, late], [1, 2, 1], from: 0);
      expect(await steps(id), isEmpty);
      expect((await db.med(id)).perIntake, 1);
      expect(await on(id, 9), [1, 1]);
      expect(await on(id, 0, [early, noon, late]), [1, 2, 1]);
    });

    test('scheinbarer Wechsel von 1 und 1 auf 1 und 2 ohne frühere Änderung', () async {
      final id = await add([early, late]);
      await change(id, [early, late], [1, 2], from: 2);
      expect((await db.doseChangesOf(id)).single.day, ago(2));
      // verschoben und mit neuer Stärke zurück: dieselben Zahlen, also nur die Stärke
      await change(id, [early, 21 * 60], [1, 2], from: 1, dose: '75 mg');
      final last = (await db.doseChangesOf(id)).last;
      expect((last.fromDose, last.toDose), ('50 mg', '75 mg'));
      await change(id, [early, 22 * 60], [1, 2], from: 1, dose: '50 mg');
      expect(await db.doseChangesOf(id), hasLength(1));
    });

    test('die Grenze in Stück fällt auch bei neuen Zahlen je Uhrzeit weg', () async {
      final id = await add([early, late]);
      await db.saveMed(MedsCompanion(id: Value(id), maxIn24h: const Value(4)), [early, late]);
      await change(id, [early, late], [1, 2], from: 0);
      expect((await db.med(id)).maxIn24h, isNull);
    });
  });

  group('Tage vor heute', () {
    test('„Nur Schreibweise geändert“ schreibt die Zahlen in jede Zeile', () async {
      final id = await add([early, late]);
      await change(id, [early, 21 * 60], [1, 1]);
      await change(id, [early, 21 * 60], [1, 2]);
      expect(await steps(id), isEmpty);
      expect(await rows(id), [
        [
          ago(20),
          [early, late],
          [1.0, 2.0],
        ],
        [
          today,
          [early, 21 * 60],
          [1.0, 2.0],
        ],
      ]);
    });

    test('nach einer Dosis-Änderung gilt sie nur bis dorthin zurück', () async {
      final id = await add([early, late]);
      await change(id, [early, late], [2, 2], from: 6);
      await change(id, [early, late], [2, 3]);
      expect(
        [await on(id, 7), await on(id, 6), await on(id, 0)],
        [
          [1, 1],
          [2, 3],
          [2, 3],
        ],
      );
      expect(await steps(id), ['1 Stück auf 2 Stück']);
    });

    test('„Tag ändern“ nimmt die Zahlen der Tage mit, in beide Richtungen', () async {
      final id = await add([early, late]);
      await change(id, [early, late], [1, 2], from: 5);
      Future<String> only() async => (await db.doseChangesOf(id)).single.id;

      await db.moveDoseChange(await only(), ago(9));
      expect(
        [await on(id, 10), await on(id, 9), await on(id, 4)],
        [
          [1, 1],
          [1, 2],
          [1, 2],
        ],
      );
      await db.moveDoseChange(await only(), ago(2));
      expect(
        [await on(id, 9), await on(id, 3), await on(id, 2)],
        [
          [1, 1],
          [1, 1],
          [1, 2],
        ],
      );
      expect(await steps(id), ['08:00 1 Stück, 20:00 1 Stück auf 08:00 1 Stück, 20:00 2 Stück']);
    });

    test('„Tag ändern“ über eine verschobene Zeit hinweg', () async {
      const moved = [early, 21 * 60];
      final id = await add([early, late]);
      await db
          .into(db.medSlots)
          .insert(
            MedSlotsCompanion.insert(
              id: 'verschoben',
              medId: id,
              fromDay: ago(7),
              slots: jsonEncode(moved),
              updatedAt: DateTime.now(),
            ),
          );
      await change(id, moved, [1, 2], from: 5);
      expect(
        [await on(id, 8), await on(id, 7, moved), await on(id, 5, moved)],
        [
          [1, 1],
          [1, 1],
          [1, 2],
        ],
      );
      await db.moveDoseChange((await db.doseChangesOf(id)).single.id, ago(9));
      expect(await on(id, 10), [1, 1]);
      expect(await on(id, 7, moved), [1, 2]);
      expect((await facts(id)).slots, hasLength(4));
      await db.moveDoseChange((await db.doseChangesOf(id)).single.id, ago(2));
      expect(
        [await on(id, 9), await on(id, 7, moved), await on(id, 2, moved)],
        [
          [1, 1],
          [1, 1],
          [1, 2],
        ],
      );
    });

    test('„Tag ändern“ von verschieden auf gleich', () async {
      final id = await add([early, late], pieces: [1, 2]);
      await change(id, [early, late], [2, 2], from: 5);
      await db.moveDoseChange((await db.doseChangesOf(id)).single.id, ago(8));
      expect(
        [await on(id, 9), await on(id, 8), await on(id, 0)],
        [
          [1, 2],
          [2, 2],
          [2, 2],
        ],
      );
      await db.moveDoseChange((await db.doseChangesOf(id)).single.id, ago(1));
      expect(
        [await on(id, 8), await on(id, 2), await on(id, 1)],
        [
          [1, 2],
          [1, 2],
          [2, 2],
        ],
      );
    });

    test('„Löschen“ und Rückgängig', () async {
      final id = await add([early, late]);
      await change(id, [early, late], [1, 2], from: 5);
      final only = (await db.doseChangesOf(id)).single.id;
      await db.deleteDoseChange(only);
      expect(
        [await on(id, 9), await on(id, 0)],
        [
          [1, 2],
          [1, 2],
        ],
      );
      await db.deleteDoseChange(only, deleted: false);
      expect(
        [await on(id, 6), await on(id, 5)],
        [
          [1, 1],
          [1, 2],
        ],
      );
    });
  });

  group('Heute verschoben oder gestrichen', () {
    // bis zum 23. gilt die alte Regel
    setUp(() => db.day = today = '2026-12-28');

    // zu slot gehörig, wirklich genommen um clock
    Future<String> taken(String id, int slot, int clock) async {
      final row = await db.take(id, today, slot, 1);
      await (db.update(db.intakes)..where((t) => t.id.equals(row))).write(
        IntakesCompanion(takenAt: Value(DateTime(2026, 12, 28, clock ~/ 60, clock % 60))),
      );
      return row;
    }

    Future<List<int>> open(String id) async => openSlots(med: await facts(id), day: today, dayStartMin: 240);

    Future<String> counted() async {
      final id = await add([early, late], pieces: [1, 2], count: 30);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return id;
    }

    test('morgens vergessen, 20:00 genommen und dann auf 21:00 verschoben: nur 08:00 ist offen', () async {
      final id = await counted();
      final undo = await db.take(id, today, late, 2);
      await change(id, [early, 21 * 60], [1, 2]);
      expect(await open(id), [early]);
      expect([for (final t in (await facts(id)).intakes) (t.slotMin, t.amount)], [(21 * 60, 2.0)]);
      expect((await left(id)).left, 28);
      // ein zweites Mal verschoben
      await change(id, [early, 22 * 60], [1, 2]);
      expect(await open(id), [early]);
      // „Rückgängig“ von vor dem Verschieben meint dieselbe Einnahme
      expect(await db.undoIntake(undo), isTrue);
      expect(await open(id), [early, 22 * 60]);
      expect((await left(id)).left, 30);
    });

    test('08:00 genommen und dann gestrichen: 20:00 bleibt offen', () async {
      final id = await counted();
      await db.take(id, today, early, 1);
      await change(id, [late], [2]);
      expect(await open(id), [late]);
      expect((await left(id)).left, 29);
    });

    test('am ersten Tag des Mittels dasselbe', () async {
      final id = await add([early, late], since: 0);
      await taken(id, early, early);
      await change(id, [late], [1]);
      expect(await open(id), [late]);
      await change(id, [21 * 60], [1]);
      await db.take(id, today, 21 * 60, 1);
      await change(id, [22 * 60], [1]);
      expect(await open(id), isEmpty);
    });

    test('die Haken von gestern bleiben bei ihrer Zeit', () async {
      final id = await add([early, late], pieces: [1, 2]);
      await db.take(id, ago(1), late, 2);
      await change(id, [early, 21 * 60], [1, 2]);
      expect((await facts(id)).intakes.single.slotMin, late);
    });

    for (final (name, from, at, to, moved) in [
      ('nach dem Aufwachen um 07:30, dann 08:00 und 20:00', [wakeSlot], 7 * 60 + 30, [early, late], early),
      ('08:00, dann nach dem Aufwachen und 20:00', [early], early, [wakeSlot, late], wakeSlot),
      ('08:00 erst um 13:00, dann 14:00 und 21:00', [early], 13 * 60, [14 * 60, 21 * 60], 14 * 60),
    ]) {
      test('$name: dieselbe Einnahme, nicht noch eine', () async {
        final id = await add(from);
        final row = await taken(id, from.single, at);
        final before = await db.select(db.intakes).getSingle();
        await change(id, to, [1, 1]);
        final after = await db.select(db.intakes).getSingle();
        expect(await open(id), [to.last]);
        expect((after.id, after.slotMin), (row, moved));
        // davon hängt der Bestand ab
        expect((after.takenAt, after.amount), (before.takenAt, before.amount));
        expect(await db.undoIntake(row), isTrue);
        expect(await open(id), to);
      });
    }

    test('erst gestrichen, dann kommt eine nahe Zeit dazu', () async {
      final id = await add([early, late]);
      await taken(id, early, early);
      await change(id, [late], [1]);
      await change(id, [9 * 60, late], [1, 1]);
      expect(await open(id), [late]);
      expect((await facts(id)).intakes.single.slotMin, 9 * 60);
    });

    test('erst eine Zeit dazu, dann die genommene gestrichen, und umgekehrt: die neue bleibt offen', () async {
      for (final (between, last) in [
        ([early, 14 * 60, late], [14 * 60, late]),
        ([late], [late, 22 * 60]),
      ]) {
        final id = await add([early, late]);
        await taken(id, early, early);
        await change(id, between, [for (final _ in between) 1]);
        await change(id, last, [1, 1]);
        expect(await open(id), last);
      }
    });

    test('Dosis-Änderung, ihr Verschieben, Löschen und Rückgängig lassen Genommenes genommen', () async {
      final id = await add([early, late]);
      await taken(id, early, early);
      await change(id, [9 * 60, late], [2, 2], from: 0, dose: '100 mg');
      expect(await open(id), [late]);
      var dose = (await db.doseChangesOf(id)).single;
      await db.deleteDoseChange(dose.id);
      expect(await open(id), [late]);
      await db.deleteDoseChange(dose.id, deleted: false);
      expect(await open(id), [late]);
      for (final day in [ago(1), today]) {
        await db.moveDoseChange(dose.id, day);
        expect(await open(id), [late], reason: day);
        dose = (await db.doseChangesOf(id)).single;
      }
    });

    test('auf Bedarf und zurück, abgesetzt und wieder aufgenommen: 08:00 bleibt genommen', () async {
      final id = await add([early, late]);
      await taken(id, early, early);
      final need = await db.switchMed(id, asNeeded: true, at: DateTime(2026, 12, 28, 9));
      final back = await db.switchMed(need, asNeeded: false, slots: [early, late], at: DateTime(2026, 12, 28, 10));
      expect(await open(back), [late]);
      await db.stopMed(back);
      final again = await db.restartMed(back);
      expect(await open(again), [late]);
      await change(again, [9 * 60, late], [1, 1]);
      expect(await open(again), [late]);
    });

    test('eine gestrichene Einnahme deckt nicht die nächste', () async {
      final id = await add([early, late]);
      await taken(id, early, early);
      await change(id, [late], [1]);
      expect(await open(id), [late]);
    });
  });

  group('Gestrichene Zeiten und kaputte Zahlen', () {
    test('Löschen einer Dosis-Änderung und Rückgängig lassen der gestrichenen Zeit ihre Zahl', () async {
      final id = await add([early, late], pieces: [1, 2], since: 22);
      final day = ago(18);
      // vor 18 Tagen fiel 08:00 weg
      await db.customStatement(
        "INSERT INTO med_slots (id, med_id, from_day, slots, pieces, updated_at) SELECT 'b', med_id, ?, '[$late]', '[2.0]', updated_at FROM med_slots",
        [day],
      );
      await change(id, [late], [3], from: 13);
      expect((await on(id, 22), await on(id, 13, [late])).toString(), ([1.0, 2.0], [3.0]).toString());

      final dose = (await db.doseChangesOf(id)).single;
      await db.deleteDoseChange(dose.id);
      expect(await on(id, 22), [1, 3]);
      await db.deleteDoseChange(dose.id, deleted: false);
      expect(await on(id, 22), [1, 2]);
      expect(await on(id, 18, [late]), [2]);
      expect(await on(id, 13, [late]), [3]);
    });

    test('gestrichen bis auf eine gleiche Zahl: auch dann', () async {
      final id = await add([early, late], pieces: [1, 3], since: 22);
      await db.customStatement(
        "INSERT INTO med_slots (id, med_id, from_day, slots, pieces, updated_at) SELECT 'b', med_id, ?, '[$early]', NULL, updated_at FROM med_slots",
        [ago(18)],
      );
      await change(id, [early], [2], from: 13);
      final dose = (await db.doseChangesOf(id)).single;
      await db.deleteDoseChange(dose.id);
      expect(await on(id, 22), [2, 3]);
      await db.deleteDoseChange(dose.id, deleted: false);
      expect(await on(id, 22), [1, 3]);
    });

    test('eine zu kurze Liste gilt wie keine', () async {
      final id = await add([early, late], pieces: [1, 2]);
      for (final broken in ['[2.0]', '[]', '[1.0,0.0]']) {
        await db.customStatement('UPDATE med_slots SET pieces = ?', [broken]);
        await change(id, [early, late], [1, 1]);
        expect(await on(id, 0), [1, 1], reason: broken);
      }
    });
  });

  group('Wechsel', () {
    test('Wiederaufnehmen übernimmt die Zahlen', () async {
      final id = await add([early, late], pieces: [1, 2]);
      await db.stopMed(id);
      final next = await db.restartMed(id);
      expect(await rows(next), [
        [
          today,
          [early, late],
          [1.0, 2.0],
        ],
      ]);
      final single = await add([early, late], pieces: [1, 2]);
      await change(single, [late], [2]);
      await db.stopMed(single);
      final again = await db.restartMed(single);
      expect(await on(again, 0, [late]), [2]);
      expect((await db.med(again)).perIntake, 2);
    });

    test('auf Bedarf gilt eine Zahl, nie eine, die nicht mehr genommen wird', () async {
      final id = await add([early, late], pieces: [1, 2]);
      final need = await db.switchMed(id, asNeeded: true, at: DateTime.now());
      expect((await db.med(need)).perIntake, 1);

      final old = await add([early, late], each: 3);
      await change(old, [early, late], [1, 2], from: 2);
      expect((await db.med(old)).perIntake, 3);
      final less = await db.switchMed(old, asNeeded: true, at: DateTime.now());
      expect((await db.med(less)).perIntake, 1);
    });
  });

  group('Oberfläche', () {
    late FakeNotifier notifier;
    setUp(() => notifier = FakeNotifier());

    // Laden heißt hier viele Abfragen hintereinander, jede braucht echte Zeit und danach einen Frame
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    var look = Brightness.light;
    Widget app(Widget home) => MaterialApp(
      theme: buildTheme(look),
      builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
      locale: const Locale('de'),
      supportedLocales: const [Locale('de')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

    void large(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }

    Future<String> showToday(WidgetTester tester, List<double> pieces, {bool earlyTaken = false}) async {
      final id = (await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
        await db.setGoal(1, today);
        await db.setMedsOn(true, today);
        final slots = [early, late, 22 * 60].take(pieces.length).toList();
        final id = await add(slots, pieces: pieces, each: pieces.first, count: 30, since: 0);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (earlyTaken) await db.take(id, today, early, pieces.first);
        return id;
      }))!;
      await tester.pumpWidget(
        app(
          Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, FakeCalendars()),
          ),
        ),
      );
      await settle(tester);
      return id;
    }

    Future<List<(int, double)>> taken(WidgetTester tester, String id) async => [
      for (final t in (await tester.runAsync(() => facts(id)))!.intakes) (t.slotMin, t.amount),
    ];

    testWidgets('Heute: morgens vergessen, abends 2 genommen, erst die Zeit wählen', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await showToday(tester, [1, 2]);
      expect(find.text('50 mg · 08:00\u00a01\u00a0Stück, 20:00\u00a02\u00a0Stück'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen'));
      await settle(tester);
      expect(find.text('Welche Einnahme?'), findsOneWidget);
      expect(await taken(tester, id), isEmpty);
      // Schließen bucht nichts
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      expect(await taken(tester, id), isEmpty);

      await tester.tap(find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen'));
      await settle(tester);
      await tester.tap(find.text('20:00'));
      await settle(tester);
      expect(await taken(tester, id), [(late, 2.0)]);
      expect((await tester.runAsync(() => left(id)))!.left, 28);
      expect(find.text('Genommen: Mittel A, 20:00, 2\u00a0Stück'), findsOneWidget);
      expect(find.text('50 mg · 08:00\u00a01\u00a0Stück · 1 von 2 genommen'), findsOneWidget);
      expect(find.bySemanticsLabel('Mittel A um 08:00 abhaken'), findsOneWidget);

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect((await tester.runAsync(() => left(id)))!.left, 30);
      semantics.dispose();
    });

    testWidgets('Heute: nur noch eine Zeit offen, ein Tipp reicht', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await showToday(tester, [1, 2], earlyTaken: true);
      await tester.tap(find.bySemanticsLabel('Mittel A um 20:00 abhaken'));
      await settle(tester);
      expect(find.text('Welche Einnahme?'), findsNothing);
      expect(await taken(tester, id), unorderedEquals([(early, 1.0), (late, 2.0)]));
      semantics.dispose();
    });

    testWidgets('Heute: ein schneller zweiter Tipp fragt nicht noch einmal, eine schnelle Wahl zählt', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await showToday(tester, [1, 2, 3]);
      final ring = find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen');
      await tester.tap(ring);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('20:00'));
      await settle(tester);
      expect(await taken(tester, id), [(late, 2.0)]);
      await tester.tap(ring);
      await tester.pumpAndSettle();
      expect(find.text('Welche Einnahme?'), findsNothing);
      semantics.dispose();
    });

    testWidgets('Heute: ein Doppeltipp auf den Haken trifft weder eine Zeile noch den Hintergrund', (tester) async {
      tester.view.physicalSize = const Size(393, 851);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      final id = await showToday(tester, [1, 2, 3]);
      final ring = tester.getCenter(find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen'));
      // die Zeile fährt unter den Finger, je nach Höhe eine andere
      for (final at in [ring, const Offset(350, 640), const Offset(350, 700), const Offset(350, 40)]) {
        await tester.tapAt(ring);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.tapAt(at);
        await settle(tester);
        expect(await taken(tester, id), isEmpty, reason: '$at');
        expect(find.text('Welche Einnahme?'), findsOneWidget, reason: '$at');
        await tester.pump(const Duration(seconds: 1));
        Navigator.pop(tester.element(find.text('Welche Einnahme?')));
        await settle(tester);
      }
      semantics.dispose();
    });

    testWidgets('Heute: wechselt der Tag bei offener Auswahl, bucht sie nichts auf gestern', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await showToday(tester, [1, 2]);
      await tester.runAsync(() async {
        await db.setMedsOn(true, ago(3));
        await db.customStatement('UPDATE meds SET start_day = ?', [ago(3)]);
        await db.customStatement('UPDATE med_slots SET from_day = ?', [ago(3)]);
      });
      // zwischen diesen Zonen liegen 26 Stunden, also immer ein Tageswechsel
      Future<void> zone(String name) => tester.runAsync(() => db.savePrefs(SettingsCompanion(timeZone: Value(name))));
      await zone('Etc/GMT+12');
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen'));
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Welche Einnahme?'), findsOneWidget);
      await zone('Pacific/Kiritimati');
      // noch vor dem Neuladen getippt
      await tester.tap(find.text('20:00').last);
      await settle(tester);
      expect(await taken(tester, id), isEmpty);
      expect(find.text(newDayTap), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await zone('Etc/GMT+12');
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen'));
      await settle(tester);
      expect(find.text('Welche Einnahme?'), findsOneWidget);
      await zone('Pacific/Kiritimati');
      await settle(tester);
      expect(find.text('Welche Einnahme?'), findsNothing);
      semantics.dispose();
    });

    testWidgets('Heute: gleiche Zahlen, ein Tipp reicht und die Snackbar nennt keine Menge', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await showToday(tester, [2, 2]);
      expect(find.text('50 mg · 2 Stück · 08:00 · 0 von 2 genommen'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Mittel A um 08:00 abhaken'));
      await settle(tester);
      expect(await taken(tester, id), [(early, 2.0)]);
      expect(find.text('Genommen: Mittel A, 08:00'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('Heute: die Auswahl passt bei 200 % Schrift', (tester) async {
      large(tester);
      final semantics = tester.ensureSemantics();
      await showToday(tester, [1, 2]);
      final ring = find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen');
      // abends steht die Frage nach dem Tag darüber und schiebt die Zeile aus dem Bild
      await tester.scrollUntilVisible(ring, 200, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(ring);
      await settle(tester);
      expect(find.text('2\u00a0Stück'), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    Future<Med> openEditor(WidgetTester tester, List<int> slots, List<double> pieces, {int since = 20}) async {
      tester.view.physicalSize = const Size(1080, 6000);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      final med = (await tester.runAsync(() async => db.med(await add(slots, pieces: pieces, since: since))))!;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => MedEditorScreen(db: db, med: med),
                ),
              ),
              child: const Text('öffnen'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('öffnen'));
      await settle(tester);
      return med;
    }

    const split = 'Je Uhrzeit verschieden', even = 'Überall gleich';
    Finder stepper(String label) => find.byWidgetPredicate((w) => w is CountStepper && w.label == label);
    int halves(WidgetTester tester, String label) => tester.widget<CountStepper>(stepper(label)).count!;
    Future<void> more(WidgetTester tester, String label) async {
      await tester.tap(find.descendant(of: stepper(label), matching: find.byTooltip('Ein halbes mehr')));
      await tester.pump();
    }

    testWidgets('Editor: mit einer Zeit kein neuer Knopf', (tester) async {
      await openEditor(tester, [early], [1]);
      expect(find.text(split), findsNothing);
      expect(stepper('Stück pro Einnahme'), findsOneWidget);
    });

    testWidgets('Editor: aufteilen, erhöhen, mit Tag speichern', (tester) async {
      final med = await openEditor(tester, [early, late], [1, 1]);
      await tester.tap(find.text(split));
      await tester.pump();
      expect((halves(tester, 'Stück um 08:00'), halves(tester, 'Stück um 20:00')), (2, 2));
      await more(tester, 'Stück um 20:00');
      await more(tester, 'Stück um 20:00');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(
        find.text(
          '08:00\u00a01\u00a0Stück, 20:00\u00a01\u00a0Stück auf 08:00\u00a01\u00a0Stück, 20:00\u00a02\u00a0Stück',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Speichern').last);
      await settle(tester);
      expect(find.byType(MedEditorScreen), findsNothing);
      expect(await tester.runAsync(() => on(med.id, 0)), [1, 2]);
      expect(await tester.runAsync(() => on(med.id, 1)), [1, 1]);
    });

    testWidgets('Editor: geladen wie gespeichert, Zurück fragt nur nach einer Änderung', (tester) async {
      await openEditor(tester, [early, late], [1, 2]);
      expect((halves(tester, 'Stück um 08:00'), halves(tester, 'Stück um 20:00')), (2, 4));
      await more(tester, 'Stück um 08:00');
      await tester.tap(find.byTooltip('Zurück'));
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: stepper('Stück um 08:00'), matching: find.byTooltip('Ein halbes weniger')));
      await tester.pump();
      await tester.tap(find.byTooltip('Zurück'));
      await tester.pumpAndSettle();
      expect(find.byType(MedEditorScreen), findsNothing);
    });

    testWidgets('Editor: „Überall gleich“ nimmt die Zahl der ersten Zeit und fragt nach dem Tag', (tester) async {
      final med = await openEditor(tester, [early, late], [1, 2]);
      await tester.tap(find.text(even));
      await tester.pump();
      expect(halves(tester, 'Stück pro Einnahme'), 2);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      await tester.tap(find.text('Speichern').last);
      await settle(tester);
      expect(await tester.runAsync(() => on(med.id, 0)), [1, 1]);
      expect(await tester.runAsync(() => on(med.id, 1)), [1, 2]);
    });

    testWidgets('Editor: eine Zeit streichen speichert ohne Frage, die andere behält ihre 2', (tester) async {
      final med = await openEditor(tester, [early, late], [1, 2]);
      await tester.tap(find.byTooltip('Einnahme um 08:00 entfernen'));
      await tester.pump();
      expect(find.text(even), findsNothing);
      expect(halves(tester, 'Stück pro Einnahme'), 4);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.byType(MedEditorScreen), findsNothing);
      expect(await tester.runAsync(() => on(med.id, 0, [late])), [2]);
      expect(await tester.runAsync(() => steps(med.id)), isEmpty);
    });

    testWidgets('Editor: verschobene Zeit nimmt ihre Zahl mit, eine neue bekommt die der letzten', (tester) async {
      final med = await openEditor(tester, [early, late], [1, 2]);
      Future<void> pick(Finder open, TimeOfDay at) async {
        await tester.tap(open);
        await tester.pumpAndSettle();
        Navigator.pop(tester.element(find.byType(TimePickerDialog)), at);
        await tester.pumpAndSettle();
      }

      await pick(find.widgetWithText(ActionChip, '20:00'), const TimeOfDay(hour: 21, minute: 0));
      expect((halves(tester, 'Stück um 08:00'), halves(tester, 'Stück um 21:00')), (2, 4));
      await pick(find.byTooltip('Einnahmezeit hinzufügen'), const TimeOfDay(hour: 14, minute: 0));
      expect(halves(tester, 'Stück um 14:00'), 4);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.byType(MedEditorScreen), findsNothing);
      expect(await tester.runAsync(() => on(med.id, 0, [early, 14 * 60, 21 * 60])), [1, 2, 2]);
    });

    testWidgets('Editor und Liste passen bei 200 % Schrift', (tester) async {
      await loadFonts(always: true);
      await openEditor(tester, [wakeSlot, early, late], [0.5, 1, 2.5]);
      large(tester);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() => db.setMedsOn(true, today));
      // sonst bliebe der Editor oben
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(MedsScreen(db: db, live: ValueNotifier(null))));
      await settle(tester);
      expect(
        find.textContaining('nach dem Aufwachen\u00a0½\u00a0Stück, 08:00\u00a01\u00a0Stück, 20:00\u00a02½\u00a0Stück'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Umstellen auf Bedarf nennt die eine Zahl, die dann gilt', (tester) async {
      final med = (await tester.runAsync(() async => db.med(await add([early, late], pieces: [1, 2]))))!;
      await tester.pumpWidget(
        app(
          Scaffold(
            body: SwitchSheet(db: db, med: med),
          ),
        ),
      );
      await settle(tester);
      expect(
        find.text('Bei Bedarf trägst du dann 1\u00a0Stück ein. Ändern kannst du das danach beim Medikament.'),
        findsOneWidget,
      );
    });

    for (final (name, brightness, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('gross', Brightness.light, 2.0),
    ]) {
      testWidgets('Tippflächen und Kontrast: $name', (tester) async {
        await loadFonts(always: true);
        look = brightness;
        addTearDown(() => look = Brightness.light);
        final semantics = tester.ensureSemantics();
        large(tester);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        Future<void> check(String what) async {
          expect(tester.takeException(), isNull, reason: what);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await takePicture(tester, 'stueck_${what}_$name');
        }

        final id = await showToday(tester, [0.5, 2]);
        final ring = find.bySemanticsLabel('Mittel A abhaken, Uhrzeit wählen');
        await tester.ensureVisible(ring);
        await tester.pumpAndSettle();
        await takePicture(tester, 'stueck_heute_$name');
        await tester.tap(ring);
        await settle(tester);
        await check('auswahl');
        Navigator.pop(tester.element(find.text('Welche Einnahme?')));
        await tester.pumpAndSettle();

        final med = (await tester.runAsync(() => db.med(id)))!;
        await tester.pumpWidget(app(MedEditorScreen(db: db, med: med)));
        await settle(tester);
        await tester.scrollUntilVisible(find.text(even), 200, scrollable: find.byType(Scrollable).first);
        Scrollable.ensureVisible(tester.element(find.text(even)), alignment: 0.8);
        await tester.pumpAndSettle();
        await check('editor');
        await tester.tap(find.text(even));
        await tester.pumpAndSettle();
        await check('editor_gleich');

        await tester.pumpWidget(app(MedsScreen(db: db, live: ValueNotifier(null))));
        await settle(tester);
        await takePicture(tester, 'stueck_liste_$name');
        await tester.pumpWidget(
          app(
            Scaffold(
              body: SwitchSheet(db: db, med: med),
            ),
          ),
        );
        await settle(tester);
        await check('umstellen');
        semantics.dispose();
      });
    }
  });
}
