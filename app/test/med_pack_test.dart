import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/features/journey/journey.dart';
import 'package:schritt/features/today/today.dart' show daysBefore, orderTitle;
import 'package:schritt/src/rust/api/journey.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const eight = 8 * 60, twenty = 20 * 60;

void main() {
  late AppDb db;
  late DateTime now;
  late String today;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(journeyOn: Value(true)));
    // dort ist es gerade Mittag, eine Einnahme um 08:00 liegt also immer hinter und 20:00 vor uns
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone())));
    now = DateTime.now();
    today = await db.today();
    await db.setMedsOn(true, daysBefore(today, 40));
  });
  tearDown(() => db.close());

  String day(int ahead) => daysBefore(today, -ahead);

  // Uhrzeit in der Zone der App
  DateTime at(int ahead, int min) => now
      .toUtc()
      .copyWith(hour: 0, minute: 0, second: 0, millisecond: 0, microsecond: 0)
      .add(Duration(days: ahead, minutes: min + (now.toUtc().hour - 12) * 60));

  Future<String> med({String name = 'Mittel A', double perIntake = 1, List<int> slots = const [eight]}) => db.saveMed(
    MedsCompanion(
      name: Value(name),
      dose: const Value('50 mg'),
      perIntake: Value(perIntake),
      startDay: Value(day(-30)),
    ),
    slots,
  );

  Future<void> count(String id, double amount, {int ahead = -10, int min = twenty}) => db
      .into(db.medCounts)
      .insert(
        MedCountsCompanion.insert(
          id: newId(),
          medId: id,
          amount: amount,
          countedAt: at(ahead, min),
          updatedAt: at(ahead, min),
        ),
      );

  Future<void> taken(String id, Iterable<int> days, {double amount = 1}) async {
    for (final d in days) {
      await db
          .into(db.intakes)
          .insert(
            IntakesCompanion.insert(
              id: newId(),
              medId: id,
              localDay: day(d),
              slotMin: eight,
              amount: amount,
              takenAt: at(d, eight),
              updatedAt: at(d, eight),
            ),
          );
    }
  }

  const nine = [-9, -8, -7, -6, -5, -4, -3, -2, -1];

  Future<String> trip({int from = 6, int to = 11, int? leaveMin}) async {
    await db.addJourney(
      JourneysCompanion(
        place: const Value('Hamburg'),
        startDay: Value(day(from)),
        endDay: Value(day(to)),
        leaveMin: Value(leaveMin),
      ),
    );
    return (await db.liveJourneys()).last.id;
  }

  Future<JourneyStand> stand(String id) async => (await loadJourney(db, id, DateTime.now()))!;
  Future<MedPack> pack(String id) async => (await stand(id)).meds.single.pack;

  Future<void> change(String id, double perIntake, {required int from}) =>
      db.saveMed(MedsCompanion(id: Value(id), perIntake: Value(perIntake)), const [eight], doseFrom: day(from));

  test('Haken fehlen: reicht es nur laut Haken, soll Mika nachzählen', () async {
    final m = await med();
    await count(m, 20);
    await taken(m, const [-9, -7, -5, -3, -1]);
    final j = await trip();
    final p = await pack(j);
    expect((p.pieces, p.need, p.supply.kind, p.supply.open), (8, 8, SupplyKind.recount, 4));
    await taken(m, const [-8, -6, -4, -2]);
    // 20 − 9 − 6 = 5
    final after = (await pack(j)).supply;
    expect((after.kind, after.trip, after.open), (SupplyKind.missing, 3, 0));
  });

  test('zählen, Haken auslassen, Dosis ändern: nachzählen', () async {
    final m = await med();
    await count(m, 48);
    await taken(m, const [-9, -7, -5, -3, -1]);
    final j = await trip();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await change(m, 2, from: -5);
    final p = await pack(j);
    // laut Haken 48 − 5 − 12 = 31, vorsichtig 48 − 8 − 8 − 12 = 20: beides reicht für 16
    expect((p.need, p.supply.kind), (16, SupplyKind.enough));
    await count(m, 38, min: twenty + 1);
    final tight = await pack(j);
    expect((tight.need, tight.supply.kind, tight.supply.open), (16, SupplyKind.recount, 4));
  });

  test('Erhöhung rückwirkend eingetragen, alles abgehakt: nachzählen auch mit open 0', () async {
    final m = await med();
    await count(m, 40);
    await taken(m, nine);
    final j = await trip();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await change(m, 2, from: -9);
    final p = await pack(j);
    expect((p.need, p.supply.kind, p.supply.open), (16, SupplyKind.recount, 0));
    expect(
      supplyText(p, underWay: false),
      '16\u00a0Stück einpacken. Seit der letzten Zählung hat sich die Dosis geändert. Zähl kurz nach.',
    );
  });

  test('ebenso, und es fehlt schon laut Haken: die App sagt, dass die Zahl falsch sein kann', () async {
    final m = await med();
    await count(m, 36);
    await taken(m, nine);
    await change(m, 2, from: -9);
    final s = (await pack(await trip())).supply;
    expect((s.kind, s.trip, s.open, s.doseChanged), (SupplyKind.missing, 1, 0, true));
  });

  test('Senkung: die offenen Einnahmen davor zählen mit der alten, höheren Stückzahl', () async {
    final m = await med(perIntake: 2);
    await count(m, 31);
    await taken(m, const [-9, -7, -5, -3, -1]);
    await change(m, 1, from: -2);
    final j = await trip();
    // 31 − 5 − 4 (Haken zu klein) − 8 (offen) − 6 = 8, genau genug
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await count(m, 30, min: twenty + 1);
    final p = await pack(j);
    expect((p.need, p.supply.kind, p.supply.open), (8, SupplyKind.recount, 4));
  });

  test('Senkung rückwirkend eingetragen, alles abgehakt: die Zahl kann falsch sein', () async {
    final m = await med(perIntake: 2);
    await count(m, 24);
    await taken(m, nine, amount: 2);
    await change(m, 1, from: -9);
    final s = (await pack(await trip())).supply;
    expect((s.kind, s.trip, s.doseChanged), (SupplyKind.missing, 8, true));
  });

  test('Tag der Dosis-Änderung verschoben oder gelöscht: die Reise rechnet mit dem neuen Stand', () async {
    final m = await med();
    await count(m, 40);
    await taken(m, nine);
    await change(m, 2, from: 0);
    final j = await trip();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await db.moveDoseChange((await db.select(db.doseChanges).get()).single.id, day(-9));
    expect((await pack(j)).supply.kind, SupplyKind.recount);
    Future<String> changed() async =>
        (await (db.select(db.doseChanges)..where((c) => c.deletedAt.isNull())).getSingle()).id;
    await db.moveDoseChange(await changed(), today);
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    // ohne die Änderung hätten immer schon zwei gegolten, die Haken sind dann alle zu klein
    await db.deleteDoseChange(await changed());
    expect((await pack(j)).supply.kind, SupplyKind.recount);
  });

  test('verschiedene Stückzahlen je Uhrzeit: die Reise zählt sie einzeln', () async {
    final m = await med(slots: const [eight, twenty]);
    // heute abend noch 2, dann 5 Tage mit 3: 17 bis zur Abreise, 24 für die Reise
    await db.countMed(m, 41);
    await db.saveMed(
      MedsCompanion(id: Value(m), perIntake: const Value(1)),
      const [eight, twenty],
      pieces: [1, 2],
      doseFrom: day(-3),
    );
    await db.take(m, today, eight, 1);
    final j = await trip();
    var p = await pack(j);
    expect((p.need, p.perIntake), (24, 1));
    expect(p.plan, [(eight, 1), (twenty, 2)]);
    expect((p.supply.kind, p.supply.leftAtStart), (SupplyKind.missing, 23));

    // gezählt vor zehn Tagen, morgens überall abgehakt: abends fehlen zehn Haken
    await db.delete(db.medCounts).go();
    await count(m, 71);
    await taken(m, nine);
    // 71 − 9 − 1 = 61, davon 17 und 24, bleiben 20 für zehn Abende zu höchstens 2
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    // nach dem ersten Abend gezählt: neun offene brauchen 18
    await count(m, 68, min: twenty + 1);
    p = await pack(j);
    expect((p.supply.kind, p.supply.open), (SupplyKind.recount, 9));
    await count(m, 69, min: twenty + 2);
    expect((await pack(j)).supply.kind, SupplyKind.enough);
  });

  test('Einnahmezeiten geändert: die höchste Zahl bis zur Rückkehr gilt, ohne Zeit rechnet nichts', () async {
    final m = await med();
    await count(m, 100);
    await taken(m, nine);
    final j = await trip();
    await db
        .into(db.medSlots)
        .insert(
          MedSlotsCompanion.insert(id: newId(), medId: m, fromDay: day(8), slots: '[$eight,$twenty]', updatedAt: now),
        );
    var s = await stand(j);
    expect((s.meds.single.pack.need, s.meds.single.pack.times, s.meds.single.slots), (16, 2, 1));
    expect(
      reckoning(s.meds.single.pack, dose: '', slots: 1, spare: 2),
      'Deine Einnahmezeiten ändern sich bis zur Rückkehr. '
      'Gerechnet für alle Reisetage mit der höheren Zahl: 1\u00a0Stück, zweimal am Tag. Dazu 2\u00a0Tage Reserve.',
    );
    await db.saveMed(MedsCompanion(id: Value(m)), const [eight, twenty]);
    s = await stand(j);
    expect((s.meds.single.pack.need, s.meds.single.slots), (16, 2));
    await db.saveMed(MedsCompanion(id: Value(m)), const []);
    expect((await pack(j)).supply.kind, SupplyKind.noTimes);
  });

  test('abgesetzt: keine Zahl, nur der Name; weiter genommen rechnet sie wieder', () async {
    final m = await med();
    await count(m, 40);
    final j = await trip();
    await db.stopMed(m);
    var s = await stand(j);
    expect(s.meds, isEmpty);
    expect((s.stopped.single, s.anyMeds), ('Mittel A', false));
    await db.resumeMed(m);
    s = await stand(j);
    expect(s.meds.single.pack.need, 8);
    expect(s.stopped, isEmpty);
  });

  test('auf Bedarf umgestellt: keine Zahl, bis Mika eine schreibt; zurück auf feste Zeiten muss er zählen', () async {
    final m = await med();
    await count(m, 100);
    await taken(m, nine);
    final j = await trip();
    final need = await db.switchMed(m, asNeeded: true, at: now);
    var s = await stand(j);
    expect(s.meds.single.med.id, need);
    expect(s.stopped, isEmpty);
    var p = s.meds.single.pack;
    expect((p.pieces, p.need, reckoning(p, dose: '', slots: 0, spare: 2)), (null, null, null));
    expect(p.supply.kind, SupplyKind.asNeeded);
    await db.setOwnPieces(j, need, 5);
    p = await pack(j);
    expect((p.pieces, p.need), (5, null));
    expect(supplyText(p, underWay: false), startsWith('5\u00a0Stück einpacken, deine Zahl.'));
    final fixed = await db.switchMed(need, asNeeded: false, slots: const [eight], at: now);
    s = await stand(j);
    expect((s.meds.single.med.id, s.meds.single.pack.need), (fixed, 8));
    // der Bestand davor gehört zum alten Eintrag, die eigene Zahl auch
    expect((s.meds.single.pack.pieces, s.meds.single.pack.supply.kind), (8, SupplyKind.notCounted));
  });

  test('Bereich aus: gerechnet wird nichts, auf Heute steht nichts zu Tabletten', () async {
    await med();
    final j = await trip(from: 4, to: 8);
    expect(await journeysDue(db, now: now, dismissed: const {}), hasLength(1));
    await db.setMedsOn(false, today);
    expect((await pack(j)).supply.kind, SupplyKind.areaOff);
    expect((await stand(j)).anyMeds, isTrue);
    expect(await journeysDue(db, now: now, dismissed: const {}), isEmpty);
  });

  test('gezählt: gilt sofort, „Rückgängig“ nimmt genau diese Zählung weg', () async {
    final m = await med();
    await count(m, 100, ahead: -2);
    final j = await trip();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    final undo = await db.countMed(m, 6);
    expect((await pack(j)).supply.kind, SupplyKind.missing);
    await undo();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    final left = await (db.select(db.medCounts)..where((c) => c.deletedAt.isNull())).get();
    expect([for (final c in left) c.amount], [100]);
  });

  test('mehr mitzunehmen: „Medikamente“ ist wieder offen, sonst bleibt der Haken', () async {
    final m = await med();
    final j = await trip();
    Future<bool> packed() async => (await db.journey(j))!.medsPackedAt != null;
    await db.packMeds(j, done: true);
    await db.changeJourney(j, const JourneysCompanion(place: Value('Bremen')));
    expect(await packed(), isTrue);
    final undo = await db.changeJourney(j, const JourneysCompanion(spareDays: Value(4)));
    expect(await packed(), isFalse);
    await undo();
    expect(await packed(), isTrue);
    await db.setOwnPieces(j, m, 12);
    expect(await packed(), isFalse);
  });

  test('Rezept geholt: zählt nach der letzten Zählung und in den letzten 14 Tagen', () async {
    final m = await med();
    await count(m, 3);
    final j = await trip();
    final row = (await db.liveMeds()).single;
    Future<bool> ordered() async => (await stand(j)).meds.single.ordered;
    expect(await ordered(), isFalse);
    Future<String?> order() => db.orderMed(m, orderTitle(row), today: today, later: false);
    final task = (await order())!;
    expect((await (db.select(db.tasks)..where((t) => t.id.equals(task))).getSingle()).title, orderTitle(row));
    expect(await ordered(), isTrue);
    // ein zweiter Tipp, bevor die Seite neu geladen hat
    expect(await order(), isNull);
    expect(await db.select(db.tasks).get(), hasLength(1));
    await db.deleteTask(task);
    expect(await ordered(), isFalse);
  });

  Future<void> strength(String id, String dose, {int from = 0}) =>
      db.saveMed(MedsCompanion(id: Value(id), dose: Value(dose)), const [eight], doseFrom: day(from));

  test('andere Stärke, gleiche Stückzahl: der alte Bestand zählt nicht, bis Mika neu zählt', () async {
    final m = await med();
    await count(m, 40);
    await taken(m, nine);
    final j = await trip();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await strength(m, '100 mg');
    var p = await pack(j);
    expect((p.need, p.supply.kind, p.supply.open, p.newStrength), (8, SupplyKind.recount, 0, true));
    expect(
      supplyText(p, underWay: false),
      '8\u00a0Stück einpacken. Seit der letzten Zählung hat sich die Stärke geändert. '
      'Zähl kurz nach, aber nur Tabletten der neuen Stärke.',
    );
    await db.countMed(m, 30);
    p = await pack(j);
    expect((p.supply.kind, p.newStrength), (SupplyKind.enough, false));
  });

  test('Stärke am selben Tag hin und zurück, dazwischen die neuen gezählt: nachzählen', () async {
    final m = await med();
    await strength(m, '100 mg');
    await db.countMed(m, 40);
    final j = await trip();
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await strength(m, '50 mg');
    expect(await db.doseChangesOf(m), isEmpty);
    expect((await pack(j)).supply.kind, SupplyKind.recount);
  });

  test('Eintrag zur neuen Stärke gelöscht: gezählt sind trotzdem die alten Tabletten', () async {
    final m = await med();
    await count(m, 40);
    await taken(m, nine);
    await strength(m, '100 mg');
    await db.deleteDoseChange((await db.select(db.doseChanges).get()).single.id);
    expect((await pack(await trip())).supply.kind, SupplyKind.recount);
  });

  test('andere Stärke, rückwirkend vor die Zählung eingetragen, und bei Bedarf mit eigener Zahl', () async {
    final m = await med();
    await count(m, 40);
    await taken(m, nine);
    final j = await trip();
    await strength(m, '100 mg', from: -12);
    expect((await pack(j)).supply.kind, SupplyKind.recount);

    final need = await db.switchMed(m, asNeeded: true, at: now);
    await db.countMed(need, 20);
    await db.setOwnPieces(j, need, 5);
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    await db.saveMed(
      MedsCompanion(id: Value(need), dose: const Value('150 mg')),
      const [],
      doseFrom: today,
    );
    expect((await pack(j)).supply.kind, SupplyKind.recount);
  });

  Future<String> packedTrip({int from = 1, int to = 6}) async {
    final j = await trip(from: from, to: to);
    await db.acceptTicks(j, TickPart.packing, const [
      (name: 'Deo', count: null, group: 'Bad', done: true, cloth: null),
    ]);
    await db.packMeds(j, done: true);
    return j;
  }

  test('„Medikamente“ abgehakt, danach ändert sich die Menge: wieder offen, am Vorabend steht die Zeile da', () async {
    final m = await med();
    await count(m, 90);
    await taken(m, nine);
    final evening = at(0, 17 * 60 + 5);
    Future<List<bool>> rows() async => [
      for (final d in await journeysDue(db, now: evening, dismissed: const {})) d.row.pack,
    ];
    final j = await packedTrip();
    expect((await stand(j)).packed, isTrue);
    expect(await rows(), isEmpty);
    await change(m, 2, from: 0);
    expect((await pack(j)).supply.kind, SupplyKind.enough);
    expect((await stand(j)).packed, isFalse);
    expect(await rows(), [true]);
    await db.packMeds(j, done: true);
    expect((await stand(j)).packed, isTrue);
    expect(await rows(), isEmpty);
  });

  test('ebenso bei neuer Einnahmezeit, neuem und wieder aufgenommenem Mittel und anderen Tagen', () async {
    final m = await med();
    final gone = await med(name: 'Mittel B');
    await db.stopMed(gone);
    final j = await packedTrip();
    Future<void> reopens(String why, Future<void> Function() change) async {
      await db.packMeds(j, done: true);
      expect((await stand(j)).packed, isTrue, reason: why);
      await change();
      expect((await stand(j)).packed, isFalse, reason: why);
    }

    await reopens('Einnahmezeit', () => db.saveMed(MedsCompanion(id: Value(m)), const [eight, twenty]));
    await reopens('wieder aufgenommen', () => db.resumeMed(gone));
    await reopens('neues Mittel', () => med(name: 'Mittel C'));
    await reopens('Tage', () => db.changeJourney(j, JourneysCompanion(endDay: Value(day(9)))));
    // abgesetzt heißt weniger, der Haken bleibt
    await db.packMeds(j, done: true);
    await db.stopMed(gone);
    expect((await stand(j)).packed, isTrue);
  });

  test(
    'nur einen Teil eingepackt und abgehakt, dann Rezept geholt und gezählt: „Medikamente“ ist wieder offen',
    () async {
      final m = await med();
      await count(m, 6, ahead: -1);
      final j = await packedTrip();
      final evening = at(0, 17 * 60 + 5);
      Future<List<bool>> rows() async => [
        for (final d in await journeysDue(db, now: evening, dismissed: const {})) d.row.pack,
      ];
      expect((await pack(j)).supply.kind, SupplyKind.missing);
      expect(await rows(), [false]);
      await db.countMed(m, 30);
      expect((await stand(j)).packed, isFalse);
      expect(await rows(), [true]);
    },
  );

  test('Abfahrt auf vor die Nachtdosis gelegt: „Medikamente“ ist wieder offen', () async {
    await med(slots: const [120]);
    final j = await packedTrip();
    await db.changeJourney(j, const JourneysCompanion(leaveMin: Value(600)));
    await db.packMeds(j, done: true);
    expect((await stand(j)).packed, isTrue);
    await db.changeJourney(j, const JourneysCompanion(leaveMin: Value(60)));
    expect((await stand(j)).packed, isFalse);
  });

  test('Abfahrt nachts vor der Einnahme: die Nachtdosis kommt mit', () async {
    final m = await med(slots: const [120]);
    await count(m, 100);
    expect((await pack(await trip(leaveMin: 60))).need, 9);
    expect((await pack(await trip(leaveMin: 180))).need, 8);
  });

  test('Rezept steht für alle fehlenden Mittel auf der Liste: Heute schweigt bis vier Tage vor der Abreise', () async {
    final a = await med();
    final b = await med(name: 'Mittel B');
    await count(a, 2, ahead: -1);
    await count(b, 2, ahead: -1);
    await packedTrip(from: 8, to: 12);
    Future<List<String>> texts(DateTime when) async => [
      for (final d in await journeysDue(db, now: when, dismissed: const {})) journeyText(d),
    ];
    const missing = ['Für Hamburg fehlen Tabletten.'];
    final task = (await db.orderMed(a, 'Rezept holen: Mittel A', today: today, later: false))!;
    expect(await texts(now), missing);
    await db.orderMed(b, 'Rezept holen: Mittel B', today: today, later: false);
    expect(await texts(now), isEmpty);
    expect(await texts(at(3, twenty)), isEmpty);
    expect(await texts(at(4, eight)), missing);
    // geholt, aber nicht gezählt
    await db.complete(task, today, noonZone());
    expect(await texts(now), missing);
  });

  test('zwei gleichnamige Mittel: „Rezept holen“ nennt die Stärke und gilt nur für eins', () async {
    final a = await med();
    final b = await med();
    await db.saveMed(MedsCompanion(id: Value(b), dose: const Value('100 mg')), const [eight]);
    await db.countMed(a, 2);
    await db.countMed(b, 2);
    final j = await trip();
    final first = (await stand(j)).meds.firstWhere((x) => x.med.id == a);
    expect(first.order, 'Rezept holen: Mittel A 50 mg');
    await db.orderMed(a, first.order, today: today, later: false);
    expect({for (final x in (await stand(j)).meds) x.med.id: x.ordered}, {a: true, b: false});
  });

  test('kaputte Reise: „Heute“ bekommt keine Zeile statt eines Fehlers', () async {
    await med();
    await trip(from: 4, to: 8);
    expect(await journeysDue(db, now: now, dismissed: const {}), hasLength(1));
    await trip(from: 5, to: 9);
    for (final broken in ["packing = '{'", "feel = 'Sturm'"]) {
      await db.customStatement('UPDATE journeys SET $broken WHERE start_day = ?', [day(4)]);
      final left = await journeysDue(db, now: now, dismissed: const {});
      expect([for (final d in left) d.journey.startDay], [day(5)], reason: broken);
      await db.customStatement("UPDATE journeys SET packing = '[]', feel = NULL");
    }
    await db.customStatement("UPDATE journeys SET packing = '{'");
    expect(await journeysDue(db, now: now, dismissed: const {}), isEmpty);
    await db.customStatement("UPDATE journeys SET packing = '[]', feel = 'Sturm'");
    expect(await journeysDue(db, now: now, dismissed: const {}), isEmpty);
  });

  test('unsinnige Zahlen aus einer Sicherung: keine falsche Packzahl', () async {
    final m = await med();
    final j = await trip();
    await db.customStatement("UPDATE journeys SET med_pieces = ?", ['{"$m":-5}']);
    expect((await pack(j)).pieces, 8);
    await db.customStatement('UPDATE journeys SET spare_days = -1');
    expect(stand(j), throwsA('Reserve außerhalb 0–14: 65535'));
  });
}
