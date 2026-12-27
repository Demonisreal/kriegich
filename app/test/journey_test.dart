import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/data/zone.dart';
import 'package:schritt/features/journey/journey.dart';
import 'package:schritt/features/journey/packing.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/shell/tick_list.dart';
import 'package:schritt/features/trips/trip_pings.dart';
import 'package:schritt/features/trips/trips.dart' show clockOf, dateOf;
import 'package:schritt/src/rust/api/journey.dart';
import 'package:schritt/src/rust/api/rows.dart';
import 'package:schritt/src/rust/api/wardrobe.dart' show ClothPart, TripDay;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const _none = Supply(kind: SupplyKind.enough, leftAtStart: 0, before: 0, trip: 0, open: 0, doseChanged: false);

Supply _of(SupplyKind kind, {int open = 0}) =>
    Supply(kind: kind, leftAtStart: 0, before: 0, trip: 0, open: open, doseChanged: false);

Supply _short(double left, int before, int trip, {int open = 0, bool dose = false}) =>
    Supply(kind: SupplyKind.missing, leftAtStart: left, before: before, trip: trip, open: open, doseChanged: dose);

// geschützte Leerzeichen stören beim Vergleich mit dem Plan
String _plain(String s) => s.replaceAll('\u00a0', ' ');

String _text(Supply supply, {int? pieces = 8, int? need = 8, bool underWay = false, bool strength = false}) => _plain(
  supplyText(
    MedPack(medId: 'm', pieces: pieces, need: need, perIntake: 1, times: 1, supply: supply, newStrength: strength),
    underWay: underWay,
  ),
);

void main() {
  late AppDb db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(journeyOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<Journey> journey({
    String place = 'Hamburg',
    String start = '2026-12-28',
    String end = '2027-01-02',
    int? leaveMin,
    Feel? feel,
    String kind = '',
    bool? rain,
  }) async {
    final had = {for (final j in await db.liveJourneys()) j.id};
    await db.addJourney(
      JourneysCompanion(
        place: Value(place),
        startDay: Value(start),
        endDay: Value(end),
        leaveMin: Value(leaveMin),
        feel: Value(feel),
        kind: Value(kind),
        rain: Value(rain),
      ),
    );
    return (await db.liveJourneys()).firstWhere((j) => !had.contains(j.id));
  }

  test('Sätze zu den Medikamenten', () {
    expect(_text(_none), '8 Stück einpacken. Laut Zählung reicht es.');
    expect(_text(_short(4, 0, 4)), '8 Stück einpacken. Laut Zählung sind bis dahin noch 4 da, es fehlen 4.');
    expect(_text(_short(-3, 3, 8)), 'Schon bis zur Abreise fehlen 3, für die Reise 8.');
    expect(
      _text(_short(1, 0, 7, open: 4)),
      '8 Stück einpacken. Laut Zählung fehlen 7. Seit der letzten Zählung sind 4 Einnahmen nicht abgehakt, '
      'es können also mehr fehlen. Zähl kurz nach.',
    );
    expect(
      _text(_short(-3, 3, 8, open: 4)),
      'Schon bis zur Abreise fehlen 3, für die Reise 8. Seit der letzten Zählung sind 4 Einnahmen nicht abgehakt, '
      'es können also mehr fehlen. Zähl kurz nach.',
    );
    expect(
      _text(_short(15, 0, 1, dose: true), pieces: 16, need: 16),
      '16 Stück einpacken. Laut Zählung fehlt 1. Seit der letzten Zählung hat sich die Dosis geändert, '
      'die Zahl kann falsch sein. Zähl kurz nach.',
    );
    expect(
      _text(_short(4, 0, 4, open: 4, dose: true)),
      '8 Stück einpacken. Laut Zählung fehlen 4. Seit der letzten Zählung hat sich die Dosis geändert und '
      '4 Einnahmen sind nicht abgehakt, die Zahl kann falsch sein. Zähl kurz nach.',
    );
    expect(_text(_short(4, 0, 4, open: 1, dose: true)), contains('und 1 Einnahme ist nicht abgehakt, die Zahl'));
    expect(
      _text(_of(SupplyKind.recount, open: 4)),
      '8 Stück einpacken. Seit der letzten Zählung sind 4 Einnahmen nicht abgehakt. Zähl kurz nach.',
    );
    expect(
      _text(_of(SupplyKind.recount, open: 1)),
      '8 Stück einpacken. Seit der letzten Zählung ist 1 Einnahme nicht abgehakt. Zähl kurz nach.',
    );
    expect(
      _text(_of(SupplyKind.recount)),
      '8 Stück einpacken. Seit der letzten Zählung hat sich die Dosis geändert. Zähl kurz nach.',
    );
    expect(_text(_of(SupplyKind.notCounted)), '8 Stück einpacken. Wie viele noch da sind, hast du nicht eingetragen.');
    const noTimes = 'Es steht keine Einnahmezeit da, deshalb kann ich nichts ausrechnen.';
    expect(_text(_of(SupplyKind.noTimes), pieces: null, need: null), noTimes);
    expect(_text(_of(SupplyKind.noTimes), pieces: 5, need: null), '5 Stück einpacken, deine Zahl. $noTimes');
    expect(_text(_of(SupplyKind.asNeeded), pieces: null, need: null), '');
    expect(_text(_of(SupplyKind.asNeeded), pieces: 5, need: null), '5 Stück einpacken, deine Zahl.');
    expect(_text(_none, pieces: 5, need: null), '5 Stück einpacken, deine Zahl. Laut Zählung reicht es.');
    expect(
      _text(_short(2, 0, 3), pieces: 5, need: null),
      '5 Stück einpacken, deine Zahl. Laut Zählung sind noch 2 da, es fehlen 3.',
    );
    expect(_text(_none, pieces: 12), '12 Stück einpacken, deine Zahl. Gerechnet sind es 8. Laut Zählung reicht es.');
  });

  test('andere Stärke: nachzählen heißt nur die neuen', () {
    const again = 'Zähl kurz nach, aber nur Tabletten der neuen Stärke.';
    expect(
      _text(_of(SupplyKind.recount, open: 4), strength: true),
      '8 Stück einpacken. Seit der letzten Zählung hat sich die Stärke geändert und '
      '4 Einnahmen sind nicht abgehakt. $again',
    );
    expect(
      _text(_short(4, 0, 4, dose: true), strength: true),
      '8 Stück einpacken. Laut Zählung fehlen 4. Seit der letzten Zählung hat sich die Stärke geändert, '
      'die Zahl kann falsch sein. $again',
    );
    expect(
      _text(_of(SupplyKind.recount), pieces: 5, need: null, strength: true),
      '5 Stück einpacken, deine Zahl. Seit der letzten Zählung hat sich die Stärke geändert. $again',
    );
  });

  test('eigene Zahl zu klein: die gerechnete steht vorn', () {
    expect(_text(_none, pieces: 8, need: 16), '16 Stück einpacken. Deine Zahl ist kleiner: 8. Laut Zählung reicht es.');
    expect(
      _text(_short(-3, 3, 8), pieces: 3),
      '8 Stück einpacken. Deine Zahl ist kleiner: 3. Schon bis zur Abreise fehlen 3, für die Reise 8.',
    );
  });

  test('Einzahl, halbe Stück, nichts mehr da, unterwegs', () {
    expect(_text(_short(7, 0, 1)), endsWith('Laut Zählung sind bis dahin noch 7 da, es fehlt 1.'));
    expect(_text(_short(.5, 0, 8)), endsWith('Laut Zählung ist bis dahin noch ½ da, es fehlen 8.'));
    expect(_text(_short(1.5, 0, 1)), endsWith('Laut Zählung sind bis dahin noch 1½ da, es fehlt 1.'));
    expect(_text(_short(0, 0, 8)), endsWith('Laut Zählung ist bis dahin nichts mehr da, es fehlen 8.'));
    expect(_text(_short(3, 0, 5), underWay: true), endsWith('Laut Zählung sind noch 3 da, es fehlen 5.'));
    expect(_text(_short(-1, 1, 8)), 'Schon bis zur Abreise fehlt 1, für die Reise 8.');
    expect(_text(_none, pieces: 3, need: 1), startsWith('3 Stück einpacken, deine Zahl. Gerechnet ist es 1.'));
  });

  test('eigene Zahl bleibt sichtbar, auch wenn es schon vor der Abreise nicht reicht', () {
    expect(
      _text(_short(-3, 3, 12), pieces: 12),
      '12 Stück einpacken, deine Zahl. Gerechnet sind es 8. Schon bis zur Abreise fehlen 3, für die Reise 12.',
    );
  });

  test('Rechenweg', () {
    MedPack pack({double perIntake = 1, int times = 1, int? need = 8}) => MedPack(
      medId: 'm',
      pieces: need,
      need: need,
      perIntake: perIntake,
      times: times,
      supply: _none,
      newStrength: false,
    );
    String? how(MedPack m, {String dose = '', int slots = 1, int spare = 2}) =>
        switch (reckoning(m, dose: dose, slots: slots, spare: spare)) {
          null => null,
          final s => _plain(s),
        };
    const today = 'Gerechnet mit dem, was heute eingetragen ist:';
    expect(how(pack()), '$today 1 Stück, einmal am Tag. Dazu 2 Tage Reserve.');
    expect(how(pack(perIntake: .5, times: 2), slots: 2, spare: 0), '$today ½ Stück, zweimal am Tag.');
    expect(how(pack(times: 5), slots: 5, spare: 1), '$today 1 Stück, 5-mal am Tag. Dazu 1 Tag Reserve.');
    expect(
      how(pack(times: 2)),
      'Deine Einnahmezeiten ändern sich bis zur Rückkehr. Gerechnet für alle Reisetage mit der höheren Zahl: '
      '1 Stück, zweimal am Tag. Dazu 2 Tage Reserve.',
    );
    expect(how(pack(), dose: '100 mg'), '$today 1 Stück zu 100 mg, einmal am Tag. Dazu 2 Tage Reserve.');
    expect(how(pack(times: 2), dose: '100 mg', spare: 0), endsWith('1 Stück zu 100 mg, zweimal am Tag.'));
    expect(how(pack(need: null)), isNull);
    const split = MedPack(
      medId: 'm',
      pieces: 15,
      need: 15,
      perIntake: 1,
      plan: [(480, 1), (1200, 2)],
      times: 2,
      supply: _none,
      newStrength: false,
    );
    expect(how(split, slots: 2, spare: 0), '$today 3 Stück am Tag: 08:00 1 Stück, 20:00 2 Stück.');
  });

  test('Zeilen auf Heute', () async {
    final hamburg = await journey();
    final nowhere = await journey(place: '');
    final sea = await journey(place: 'Meer');
    String text(Journey j, {int days = 4, bool pack = false, MedHint? meds}) =>
        journeyText((journey: j, row: JourneyRow(days: days, pack: pack, meds: meds)));
    expect(text(hamburg, meds: MedHint.short), 'Für Hamburg fehlen Tabletten.');
    expect(text(hamburg, meds: MedHint.count), 'Zähl kurz deine Tabletten für Hamburg.');
    expect(text(hamburg, meds: MedHint.times), 'Trag kurz deine Einnahmezeiten ein, dann rechne ich für Hamburg.');
    expect(text(hamburg, days: 1, pack: true), 'Morgen geht es nach Hamburg.');
    expect(text(hamburg, days: 0, pack: true), 'Heute geht es nach Hamburg.');
    const start = 'Morgen geht es nach Hamburg.';
    expect(text(hamburg, days: 1, pack: true, meds: MedHint.short), '$start Dafür fehlen noch Tabletten.');
    expect(text(hamburg, days: 1, pack: true, meds: MedHint.count), '$start Zähl vorher kurz deine Tabletten.');
    expect(text(hamburg, days: 1, pack: true, meds: MedHint.times), '$start Trag vorher deine Einnahmezeiten ein.');
    expect(text(nowhere, meds: MedHint.short), 'Für die Reise fehlen Tabletten.');
    expect(text(nowhere, days: 1, pack: true), 'Morgen fährst du los.');
    expect(text(sea, days: 1, pack: true), 'Morgen geht es ans Meer.');
    expect(text(sea, meds: MedHint.short), 'Für die Reise fehlen Tabletten.');
    // jeder Vorschlag ergibt einen Satz
    for (final place in journeyPlaces) {
      final j = hamburg.copyWith(place: place);
      expect(text(j, days: 0, pack: true), isNot(contains('nach $place')), reason: place);
    }
  });

  test('Heute: die frühere zuerst, weggetippt gilt je Reise, am Vorabend steht der ganze Satz wieder da', () async {
    await db.setMedsOn(true, '2026-12-01');
    await db.saveMed(
      const MedsCompanion(
        name: Value('Mittel A'),
        dose: Value('50 mg'),
        perIntake: Value(1),
        startDay: Value('2026-12-01'),
      ),
      const [480],
    );
    final later = await journey(place: 'Bremen', start: '2026-12-30');
    final first = await journey();
    final morning = DateTime.utc(2026, 12, 27, 9);
    Future<List<String>> texts(DateTime now, [Set<String> dismissed = const {}]) async => [
      for (final due in await journeysDue(db, now: now, dismissed: dismissed)) journeyText(due),
    ];
    expect(await texts(morning), ['Zähl kurz deine Tabletten für Hamburg.', 'Zähl kurz deine Tabletten für Bremen.']);
    final gone = {journeyKey((await journeysDue(db, now: morning, dismissed: const {})).first)};
    expect(gone, {'journey-meds:${first.id}'});
    expect(await texts(morning, gone), ['Zähl kurz deine Tabletten für Bremen.']);
    expect(
      (await texts(DateTime.utc(2026, 12, 27, 16), gone)).first,
      'Morgen geht es nach Hamburg. Zähl vorher kurz deine Tabletten.',
    );
    // elf Tage vorher noch nichts, und ohne den Bereich gar nichts
    expect(await texts(DateTime.utc(2026, 12, 17, 9)), isEmpty);
    await db.savePrefs(const SettingsCompanion(journeyOn: Value(false)));
    expect(await texts(morning), isEmpty);
    expect(later.place, 'Bremen');
    for (final text in await texts(morning)) {
      expect(text, isNot(contains('Mittel A')));
    }
  });

  test('morgens die Zählung weggetippt: dass etwas fehlt, steht trotzdem da', () async {
    final j = await journey();
    String key({required bool pack, MedHint? meds}) =>
        journeyKey((journey: j, row: JourneyRow(days: 1, pack: pack, meds: meds)));
    final keys = [
      for (final pack in [false, true]) ...[key(pack: pack, meds: MedHint.count), key(pack: pack, meds: MedHint.short)],
    ];
    expect(keys.toSet(), hasLength(4));
    expect(key(pack: false, meds: MedHint.times), key(pack: false, meds: MedHint.count));
    expect(key(pack: true), key(pack: true, meds: MedHint.count));
  });

  test('Heute: Packliste erst offen, dann abgehakt, die Zeile „Medikamente“ zählt mit', () async {
    final evening = DateTime.utc(2026, 12, 27, 17);
    final j = await journey();
    Future<int> rows() async => (await journeysDue(db, now: evening, dismissed: const {})).length;
    expect(await rows(), 1);
    await db.acceptTicks(j.id, TickPart.packing, const [
      (name: 'Deo', count: null, group: 'Bad', done: false, cloth: null),
    ]);
    expect(await rows(), 1);
    await db.tick(j.id, TickPart.packing, 'Deo', done: true);
    expect(await rows(), 0);
    await db.saveMed(
      const MedsCompanion(name: Value('Mittel A'), perIntake: Value(1), startDay: Value('2026-12-01')),
      const [480],
    );
    expect(await rows(), 1);
    await db.packMeds(j.id, done: true);
    expect(await rows(), 0);
  });

  test('Abreise nach der Zeitumstellung: die Tage stimmen', () async {
    await journey(start: '2027-03-28', end: '2027-03-30', leaveMin: 150);
    Future<List<int>> days(DateTime now) async => [
      for (final d in await journeysDue(db, now: now, dismissed: const {})) d.row.days,
    ];
    // 17:00 in Berlin, noch Winterzeit
    expect(await days(DateTime.utc(2027, 3, 27, 15, 59)), isEmpty);
    expect(await days(DateTime.utc(2027, 3, 27, 16)), [1]);
  });

  test('Kachel: Stand', () async {
    Future<String> line(DateTime now) async => _plain((await journeyStatus(db, now: now)).text);
    Future<bool> due(DateTime now) async => (await journeyStatus(db, now: now)).due;
    expect(await line(DateTime.utc(2026, 12, 22, 11)), 'Nichts geplant');
    await journey();
    expect(await line(DateTime.utc(2026, 12, 22, 11)), 'Hamburg ab 28. Dezember');
    expect(await line(DateTime.utc(2026, 12, 30, 11)), 'Hamburg bis 2. Januar');
    expect(await line(DateTime.utc(2027, 1, 3, 11)), 'Nichts geplant');
    await journey(place: '', start: '2027-02-01', end: '2027-02-02');
    expect(await line(DateTime.utc(2027, 1, 3, 11)), 'Reise ab 1. Februar');
    expect([await due(DateTime.utc(2027, 1, 31, 11)), await due(DateTime.utc(2027, 1, 31, 17))], [false, true]);
    await db.savePrefs(const SettingsCompanion(journeyOn: Value(false)));
    expect(await journeyStatus(db, now: DateTime.utc(2027, 1, 31, 17)), (text: 'Aus', due: false));
  });

  test('Vorschlag passt zu Dauer, Wetter und Art, und jeder Name steht nur einmal da', () async {
    final plain = packProposal(await journey());
    expect(
      [for (final t in plain.take(5)) tickText(t)],
      ['Unterwäsche, 7', 'Socken, 7', 'Oberteile, 6', 'Hosen, 3', 'Warme Schicht, 2'],
    );
    List<String> names(List<TickItem> list) => [for (final t in list) t.name];
    expect(names(plain), isNot(contains('Regenschirm')));
    final cold = names(packProposal(await journey(feel: Feel.cold, rain: true)));
    expect(cold, containsAll(['Mütze', 'Schal', 'Handschuhe', 'Regenschirm']));
    final clinic = names(packProposal(await journey(feel: Feel.warm, kind: clinicKind)));
    expect(clinic, containsAll(['Sonnencreme', 'Badesachen', 'Hausschuhe', 'Einweisung']));
    for (final list in [cold, clinic, packIdeas]) {
      expect(list.toSet(), hasLength(list.length));
    }
    for (final t in packProposal(await journey(feel: Feel.warm, kind: clinicKind))) {
      expect(packGroups, contains(t.group));
      if (t.count == null) expect(groupOf(t.name), t.group);
    }
  });

  test('Liste: abhaken, zwei auf einmal, dazuschreiben, weg und zurück an den alten Platz', () async {
    final j = await journey();
    Future<List<TickItem>> list() async => tickList((await db.journey(j.id))!.packing);
    final undo = await db.acceptTicks(j.id, TickPart.packing, packProposal(j));
    final all = await list();
    await Future.wait([
      db.tick(j.id, TickPart.packing, 'Socken', done: true),
      db.tick(j.id, TickPart.packing, 'Deo', done: true),
    ]);
    expect(
      [
        for (final t in await list())
          if (t.done) t.name,
      ],
      ['Socken', 'Deo'],
    );

    expect(
      await db.addTick(j.id, TickPart.packing, (name: ' deo', count: null, group: null, done: false, cloth: null)),
      isNull,
    );
    final added = await db.addTick(j.id, TickPart.packing, (
      name: 'Geige',
      count: null,
      group: packRest,
      done: false,
      cloth: null,
    ));
    expect((await list()).last.name, 'Geige');
    await added!();
    expect(await list(), hasLength(all.length));

    final back = await db.dropTick(j.id, TickPart.packing, 'Socken');
    expect([for (final t in await list()) t.name], isNot(contains('Socken')));
    await back();
    await back();
    expect((await list())[1], (name: 'Socken', count: 7, group: 'Kleidung', done: true, cloth: null));

    await undo();
    expect(await list(), isEmpty);
  });

  TickItem row(String name, int? count, {bool done = false, ClothPart? from, int cloth = 1}) => (
    name: name,
    count: count,
    group: 'Kleidung',
    done: done,
    cloth: from == null ? null : (part: from, count: cloth),
  );

  test('andere Tage: die Zahlen ziehen nach, mehr als vorher ist wieder offen', () async {
    final list = refit(
      [row('Unterwäsche', 4, done: true), row('Hosen', 2, done: true), row('Geige', null, done: true)],
      await journey(end: '2026-12-30'),
      startDay: '2026-12-28',
      endDay: '2027-01-01',
      feel: null,
    );
    expect(list, [row('Unterwäsche', 6), row('Hosen', 2, done: true), row('Geige', null, done: true)]);
  });

  test('Teile aus dem Schrank ersetzen die Anzahl, auch wenn sich die Tage noch ändern', () async {
    const shirt = (name: 'T-Shirt', part: ClothPart.top);
    final j = await journey(end: '2026-12-30');
    final list = withPieces(
      [row('Oberteile', 3, done: true), row('Hosen', 2), row('Warme Schicht', 1), row('Mütze', null, done: true)],
      const [
        shirt,
        (name: 'Hemd', part: ClothPart.top),
        shirt,
        (name: 'Jeans', part: ClothPart.bottom),
        (name: 'Sneaker', part: ClothPart.shoes),
        (name: 'Mütze', part: ClothPart.extra),
      ],
      j,
    );
    expect(list, [
      row('Oberteile', 0, done: true),
      row('Hosen', 1),
      row('Warme Schicht', 1),
      row('Mütze', null, done: true),
      row('T-Shirt', 2, from: ClothPart.top, cloth: 2),
      row('Hemd', null, from: ClothPart.top),
      row('Jeans', null, from: ClothPart.bottom),
      row('Sneaker', null, from: ClothPart.shoes),
    ]);
    expect(tickList(tickJson(list)), list);

    List<TickItem> until(String end) => refit(list, j, startDay: j.startDay, endDay: end, feel: null);
    expect(until('2027-01-01').first, row('Oberteile', 2));
    final shorter = until('2026-12-29');
    expect(shorter.first, row('Oberteile', 0, done: true));
    // „Noch mal so packen“ lässt nichts Unsichtbares offen
    expect(unticked(shorter).where((t) => t.done), [row('Oberteile', 0, done: true), row('Hosen', 0, done: true)]);
  });

  test('mehr Oberteile als Tage: nie unter null, und erst das letzte fehlende zählt wieder', () async {
    final j = await journey(end: '2026-12-29');
    final list = withPieces(
      [row('Oberteile', 2)],
      [
        for (final name in ['A', 'B', 'C']) (name: name, part: ClothPart.top),
      ],
      j,
    );
    expect(list.first, row('Oberteile', 0, done: true));
    final two = withoutTick(list, 'A', j);
    expect(two.first, row('Oberteile', 0, done: true));
    expect(withoutTick(two, 'B', j).first, row('Oberteile', 1));
  });

  test('noch mal übernehmen: Altes weg, Abgehaktes und selbst Geschriebenes bleibt', () async {
    final j = await journey(end: '2026-12-29');
    final before = [
      row('Oberteile', 0, done: true),
      row('Hemd', null, from: ClothPart.top),
      row('Bluse', null, done: true, from: ClothPart.top),
      row('T-Shirt', 2, from: ClothPart.top),
      row('Gürtel', null),
    ];
    expect(withPieces(before, const [(name: 'Top', part: ClothPart.top)], j), [
      row('Oberteile', 0, done: true),
      row('Bluse', null, done: true, from: ClothPart.top),
      row('T-Shirt', null),
      row('Gürtel', null),
      row('Top', null, from: ClothPart.top),
    ]);
  });

  test('eine Liste von vorher ohne Vermerk: gelesen wie bisher, nichts wird ersetzt', () async {
    final j = await journey(end: '2026-12-29');
    final old = tickList(
      '[{"name":"Oberteile","count":0,"group":"Kleidung","done":true},'
      '{"name":"Hemd","group":"Kleidung","done":false}]',
    );
    expect(old, [row('Oberteile', 0, done: true), row('Hemd', null)]);
    expect(withPieces(old, const [(name: 'Hemd', part: ClothPart.top)], j), old);
    expect(withoutTick(old, 'Hemd', j), [row('Oberteile', 0, done: true)]);
  });

  test('heißen Teile gleich, zählt nichts doppelt', () async {
    final j = await journey(end: '2026-12-29');
    final list = withPieces(
      [row('Hosen', 1), row('Oberteile', 2)],
      const [
        (name: 'Hosen', part: ClothPart.bottom),
        (name: 'Adler', part: ClothPart.top),
        (name: 'Adler', part: ClothPart.shoes),
      ],
      j,
    );
    expect(list, [row('Hosen', 1), row('Oberteile', 2), row('Adler', 2, from: ClothPart.extra, cloth: 2)]);
  });

  test('gleiche Oberteile kommen so oft mit, wie sie dran sind, eine Hose nur einmal', () {
    ClothRow cloth(String id, ClothPart part, {bool many = false}) => ClothRow(
      id: id,
      name: id,
      part: part,
      warmth: 1,
      wears: 1,
      rain: false,
      occasions: 2,
      many: many,
      delicate: false,
      addedDay: '2026-12-01',
      updatedAt: DateTime(2026, 12),
    );
    final clothes = {
      for (final c in [
        cloth('shirts', ClothPart.top, many: true),
        cloth('hosen', ClothPart.bottom, many: true),
        cloth('hemd', ClothPart.top),
      ])
        c.id: c,
    };
    TripDay on(List<String> ids) => TripDay(day: '2026-12-28', ids: ids, missing: const [], again: false);
    final days = [
      on(['shirts', 'hosen']),
      on(['hemd', 'hosen']),
      on(['shirts', 'hosen']),
      on(['hemd', 'hosen']),
    ];
    expect([for (final p in tripPieces(days, clothes)) p.name], ['shirts', 'hosen', 'hemd', 'shirts']);
  });

  test('übernehmen und zurück: seitdem Abgehaktes bleibt, eine leere Zeile lässt sich wieder dazuschreiben', () async {
    final j = await journey(end: '2026-12-28');
    Future<List<TickItem>> list() async => tickList((await db.journey(j.id))!.packing);
    await db.acceptTicks(j.id, TickPart.packing, [row('Oberteile', 1, done: true), row('Deo', null)]);
    List<TickItem> pack(List<TickItem> now, Journey j) =>
        withPieces(now, const [(name: 'Hemd', part: ClothPart.top)], j);
    final undo = await db.changeTicks(j.id, TickPart.packing, pack);
    expect(await list(), [row('Oberteile', 0, done: true), row('Deo', null), row('Hemd', null, from: ClothPart.top)]);
    expect(await db.changeTicks(j.id, TickPart.packing, pack), isNull);
    await db.tick(j.id, TickPart.packing, 'Deo', done: true);
    await undo!();
    expect(await list(), [row('Oberteile', 1, done: true), row('Deo', null, done: true)]);

    await db.changeTicks(j.id, TickPart.packing, pack);
    for (final name in ['oberteile', 'Oberteile']) {
      final before = await list();
      final own = await db.addTick(j.id, TickPart.packing, row(name, null));
      expect((await list()).last, row(name, null));
      await own!();
      expect(await list(), unorderedEquals(before), reason: name);
    }
  });

  test('ändern und zurück: was seitdem abgehakt wurde, bleibt', () async {
    final j = await journey();
    await db.acceptTicks(j.id, TickPart.packing, packProposal(j));
    final undo = await db.changeJourney(j.id, const JourneysCompanion(place: Value('Bremen')));
    await db.tick(j.id, TickPart.packing, 'Deo', done: true);
    await undo();
    final now = (await db.journey(j.id))!;
    expect(now.place, 'Hamburg');
    expect(tickList(now.packing).firstWhere((t) => t.name == 'Deo').done, isTrue);
  });

  test('löschen und zurück', () async {
    final j = await journey();
    final undo = await db.dropJourney(j.id);
    expect(await db.liveJourneys(), isEmpty);
    await undo();
    expect(await db.liveJourneys(), hasLength(1));
  });

  test('30 Tage nach dem Löschen bleibt nur eine leere Zeile', () async {
    final kept = await journey(place: 'Bremen');
    final gone = await journey(kind: clinicKind, feel: Feel.cold, rain: true, leaveMin: 615);
    await db.acceptTicks(gone.id, TickPart.packing, packProposal(gone));
    await db.acceptTicks(gone.id, TickPart.leaving, leaveProposal());
    await db.setOwnPieces(gone.id, 'm', 5);
    await db.packMeds(gone.id, done: true);
    final undo = await db.dropJourney(gone.id);
    final dropped = DateTime.now();
    Future<Journey> row(String id) => (db.select(db.journeys)..where((j) => j.id.equals(id))).getSingle();

    await db.clearOldJourneys(dropped.add(const Duration(days: 29)));
    await undo();
    expect((await db.journey(gone.id))!.place, 'Hamburg');
    await db.dropJourney(gone.id);

    final before = await row(gone.id);
    final late = dropped.add(const Duration(days: 31));
    await db.clearOldJourneys(late);
    final bare = await row(gone.id);
    expect((bare.place, bare.kind, bare.packing, bare.leaving, bare.medPieces), ('', '', '[]', '[]', '{}'));
    expect((bare.startDay, bare.endDay, bare.leaveMin), ('1970-01-01', '1970-01-01', null));
    expect((bare.feel, bare.rain, bare.medsPackedAt), (null, null, null));
    expect(bare.deletedAt, isNotNull);
    // Aufräumen ist kein Eintrag, beim Einspielen zählt der letzte von Mika
    expect(bare.updatedAt, before.updatedAt);
    expect((await row(kept.id)).place, 'Bremen');
    // beim nächsten Start nicht noch einmal
    await db.clearOldJourneys(late.add(const Duration(days: 1)));
    expect((await row(gone.id)).updatedAt, bare.updatedAt);
  });

  group('Abfahrt in „Losgehen“', () {
    final before = DateTime(2026, 12, 20, 12);
    Future<List<Trip>> trips() => db.tripsAfter(before);
    Future<(String, DateTime, int, int)?> shown() async => switch (await trips()) {
      [] => null,
      [final t] => (t.title, t.at, t.wayMin, t.bufferMin),
      _ => fail('mehr als ein Weg'),
    };

    test('„Wann musst du los?“ legt den Weg an, ohne Uhrzeit gibt es keinen', () async {
      await journey(place: 'Bremen');
      expect(await trips(), isEmpty);
      final j = await journey(leaveMin: 555);
      expect(await shown(), ('Hamburg', DateTime(2026, 12, 28, 9, 15), 0, 0));
      final trip = (await trips()).single;
      expect((j.tripId, trip.readyMin, trip.breakfastMin, trip.items), (trip.id, 45, 20, '[]'));
      expect(await db.liveWays(), isEmpty);
    });

    test('Vorbereitung wie beim letzten Weg; für den nächsten Weg zählt die Reise nicht', () async {
      await db.saveTrip(
        TripsCompanion(
          title: const Value('Amt'),
          at: Value(DateTime(2026, 12, 21, 9)),
          appointmentId: const Value(null),
          wayMin: const Value(25),
          readyMin: const Value(30),
          breakfastMin: const Value(15),
          bufferMin: const Value(5),
          items: const Value('[]'),
        ),
      );
      final j = await journey(leaveMin: 555);
      final trip = (await trips()).firstWhere((t) => t.id == j.tripId);
      expect((trip.readyMin, trip.breakfastMin), (30, 15));
      expect([for (final t in await db.lastTrips()) t.title], ['Amt']);
    });

    test('Ziel, Tag und Uhrzeit gehen mit, Rückgängig auch; Fertigmachen bleibt, wie Mika es gestellt hat', () async {
      final j = await journey(leaveMin: 555);
      final trip = (await trips()).single;
      await db.saveTrip(trip.toCompanion(false).copyWith(readyMin: const Value(90)));
      final undo = await db.changeJourney(
        j.id,
        const JourneysCompanion(place: Value(''), startDay: Value('2026-12-29'), leaveMin: Value(480)),
      );
      expect(await shown(), ('Reise', DateTime(2026, 12, 29, 8), 0, 0));
      expect(((await trips()).single.id, (await trips()).single.readyMin), (trip.id, 90));
      await undo();
      expect(await shown(), ('Hamburg', DateTime(2026, 12, 28, 9, 15), 0, 0));
      expect((await trips()).single.readyMin, 90);
      expect(await db.liveWays(), isEmpty);
    });

    test('„Ohne Uhrzeit“ nimmt den Weg weg, Rückgängig und eine neue Uhrzeit bringen denselben wieder', () async {
      final j = await journey(leaveMin: 555);
      final undo = await db.changeJourney(j.id, const JourneysCompanion(leaveMin: Value(null)));
      expect(await trips(), isEmpty);
      await undo();
      expect((await trips()).single.id, j.tripId);
      await db.changeJourney(j.id, const JourneysCompanion(leaveMin: Value(null)));
      await db.changeJourney(j.id, const JourneysCompanion(leaveMin: Value(600)));
      expect(((await trips()).single.id, (await trips()).single.at), (j.tripId, DateTime(2026, 12, 28, 10)));
    });

    test('Rückgängig nach dem Anlegen und nach der ersten Uhrzeit', () async {
      final undo = await db.addJourney(
        const JourneysCompanion(startDay: Value('2026-12-28'), endDay: Value('2026-12-28'), leaveMin: Value(555)),
      );
      expect(await trips(), hasLength(1));
      await undo();
      expect([...await trips(), ...await db.liveJourneys()], isEmpty);

      final j = await journey();
      final back = await db.changeJourney(j.id, const JourneysCompanion(leaveMin: Value(555)));
      expect(await trips(), hasLength(1));
      await back();
      expect(await trips(), isEmpty);
      expect((await db.journey(j.id))!.leaveMin, isNull);
    });

    test('Reise löschen löscht den Weg, „Abfahrt entfernen“ lässt die Reise samt Packliste stehen', () async {
      final j = await journey(leaveMin: 555);
      final undo = await db.dropJourney(j.id);
      expect(await trips(), isEmpty);
      await undo();
      expect((await trips()).single.id, j.tripId);

      await db.acceptTicks(j.id, TickPart.packing, const [
        (name: 'Ausweis', count: null, group: null, done: true, cloth: null),
      ]);
      final back = await db.cancelTrip(j.tripId!);
      expect(await trips(), isEmpty);
      final left = (await db.liveJourneys()).single;
      expect((left.id, left.leaveMin, tickList(left.packing).single.name), (j.id, null, 'Ausweis'));
      await back();
      expect(((await trips()).single.id, (await db.liveJourneys()).single.leaveMin), (j.tripId, 555));
    });

    test('„Fällt aus“ bei einem Weg ohne Reise lässt die Reisen in Ruhe', () async {
      final j = await journey(leaveMin: 555);
      await db.saveTrip(
        TripsCompanion(
          title: const Value('Amt'),
          at: Value(DateTime(2026, 12, 21, 9)),
          appointmentId: const Value(null),
          wayMin: const Value(25),
          readyMin: const Value(30),
          breakfastMin: const Value(15),
          bufferMin: const Value(5),
          items: const Value('[]'),
        ),
      );
      final back = await db.cancelTrip((await db.lastTrips()).single.id);
      expect([for (final t in await trips()) t.id], [j.tripId]);
      await back();
      expect(await trips(), hasLength(2));
    });

    test('nach einem Zonenwechsel steht der Weg wieder auf der Uhrzeit der Reise', () async {
      const channel = MethodChannel('flutter_timezone');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final day = DateTime.parse(await db.today());
      String on(int days) => dateOf(DateTime(day.year, day.month, day.day + days));
      final broken = await journey(start: on(2), end: on(3), leaveMin: 555);
      await journey(start: on(5), end: on(6), leaveMin: 555);
      await journey(place: 'Bremen', start: on(-5), end: on(-4), leaveMin: 555);
      await db.customStatement("UPDATE journeys SET feel = 'quatsch' WHERE id = ?", [broken.id]);
      await db.saveTrip(
        TripsCompanion(
          title: const Value('Amt'),
          at: Value(DateTime(day.year, day.month, day.day + 5, 9, 15)),
          appointmentId: const Value(null),
          wayMin: const Value(25),
          readyMin: const Value(30),
          breakfastMin: const Value(15),
          bufferMin: const Value(5),
          items: const Value('[]'),
        ),
      );
      // so stehen die Wege da, wenn die Uhr eine Stunde weiter ist
      for (final t in await db.select(db.trips).get()) {
        await db.update(db.trips).replace(t.copyWith(at: t.at.add(const Duration(hours: 1))));
      }
      messenger.setMockMethodCallHandler(channel, (_) async => 'Atlantic/Azores');
      final longAgo = DateTime(2026, 1, 5);
      await db.update(db.trips).write(TripsCompanion(updatedAt: Value(longAgo)));
      await refreshZone(db);
      expect({for (final t in await db.select(db.trips).get()) t.updatedAt}, {longAgo});
      expect(
        {for (final t in await db.select(db.trips).get()) (t.title, dateOf(t.at), clockOf(t.at))},
        {
          ('Hamburg', on(2), '09:15'),
          ('Hamburg', on(5), '09:15'),
          ('Bremen', on(-5), '10:15'),
          ('Amt', on(5), '10:15'),
        },
      );
    });

    test('scheitert der Weg, ist auch die Reise nicht angelegt', () async {
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON trips BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(journey(leaveMin: 555), throwsA(anything));
      expect(await db.liveJourneys(), isEmpty);
    });

    test('eine Reise von vor Fassung 18 bekommt den Weg erst mit dem Speichern im Blatt', () async {
      final j = await journey();
      await db.customStatement('UPDATE journeys SET leave_min = 555');
      await db.moreSpare(j.id, 1);
      await (await db.setOwnPieces(j.id, 'm', 3))();
      await (await db.dropJourney(j.id))();
      expect(await trips(), isEmpty);
      await db.changeJourney(j.id, const JourneysCompanion(leaveMin: Value(555)));
      expect(await trips(), hasLength(1));
    });

    test('30 Tage nach dem Löschen steht auch im Weg nicht mehr, wohin es ging', () async {
      final j = await journey(leaveMin: 555);
      await db.dropJourney(j.id);
      Future<Trip> row() => (db.select(db.trips)..where((t) => t.id.equals(j.tripId!))).getSingle();
      final was = await row();
      await db.clearOldJourneys(DateTime.now().add(const Duration(days: 31)));
      final bare = await row();
      expect((bare.title, bare.at.year, bare.updatedAt), ('', 1970, was.updatedAt));
      expect(bare.deletedAt, isNotNull);
    });

    test('eine kaputte Reise hält weder „Losgehen“ noch das Aufräumen auf', () async {
      final broken = await journey(leaveMin: 555);
      final j = await journey(place: 'Bremen', leaveMin: 600);
      await db.dropJourney(j.id);
      await db.customStatement("UPDATE journeys SET feel = 'quatsch', deleted_at = updated_at WHERE id = ?", [
        broken.id,
      ]);
      expect(await db.journeyTrips(), {broken.tripId, j.tripId});
      await db.clearOldJourneys(DateTime.now().add(const Duration(days: 31)));
      expect({for (final t in await db.select(db.trips).get()) t.title}, {''});
    });

    test('die Meldung vor dem Losgehen kommt 20 Minuten vor der Uhrzeit der Reise', () async {
      await db.savePrefs(const SettingsCompanion(tripsOn: Value(true)));
      await journey(leaveMin: 555);
      final pings = tripPings(await trips(), await db.prefs(), before, silent: (_) => false);
      expect(pings.last.at, DateTime(2026, 12, 28, 8, 55));
    });
  });

  test('Rang auf Heute: vor „Voller Tag“, am ruhigen Tag nur am Tag davor', () {
    const day = RowCandidate(kind: RowKind.fullDay);
    RowCandidate away(int days) => RowCandidate(kind: RowKind.journey, days: days);
    expect(quietRow(candidates: [day, away(5)], dayIsQuiet: false, backToday: false), 1);
    expect(quietRow(candidates: [away(5)], dayIsQuiet: true, backToday: false), isNull);
    expect(quietRow(candidates: [away(1)], dayIsQuiet: true, backToday: false), 0);
  });

  group('Quelltext', () {
    final sources = {
      for (final f in [
        ...Directory('lib/features/journey').listSync().whereType<File>(),
        File('lib/features/shell/tick_list.dart'),
        File('lib/data/journeys.dart'),
        File('lib/data/journey_tables.dart'),
      ])
        f.path: f.readAsStringSync(),
    };

    test('kein Rat zu Medikamenten', () {
      const allowed = 'Seit der letzten Zählung hat sich die Dosis geändert';
      for (final MapEntry(key: path, value: source) in sources.entries) {
        final words = source.split('\n').where((l) => !l.trim().startsWith('//')).join('\n').replaceAll(allowed, '');
        for (final bad in [
          RegExp(r'\bnimm\b', caseSensitive: false),
          RegExp('solltest', caseSensitive: false),
          RegExp('empfehle', caseSensitive: false),
          RegExp('Dosis'),
        ]) {
          expect(bad.allMatches(words), isEmpty, reason: '$path $bad');
        }
      }
      expect(sources.values.where((s) => s.contains(allowed)), isNotEmpty);
    });

    test('keine Verbindung ins Netz', () {
      for (final MapEntry(key: path, value: source) in sources.entries) {
        final imports = source.split('\n').where((l) => l.startsWith('import '));
        for (final bad in ['dart:io', 'package:http', 'open_food', 'open_meteo', '/weather', '/update', '/food/']) {
          expect(imports.where((l) => l.contains(bad) && !l.contains('src/rust')), isEmpty, reason: '$path $bad');
        }
        expect(source, isNot(contains('HttpClient')), reason: path);
      }
    });

    test('kein Name eines Medikaments im Log oder in der Reise', () {
      for (final MapEntry(key: path, value: source) in sources.entries) {
        for (final line in source.split('\n').where((l) => l.contains('logCause('))) {
          expect(line, isNot(contains(r'$')), reason: '$path $line');
        }
      }
    });
  });
}
