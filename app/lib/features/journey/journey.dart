import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/wardrobe.dart';
import '../../src/rust/api/journey.dart';
import '../../src/rust/api/motivation.dart' show MedFacts, OnFrom;
import '../../src/rust/api/tag.dart';
import '../meds/med_editor_screen.dart' show pieceText, pieces, planText;
import '../shell/tick_list.dart';
import '../tasks/labels.dart' show clock;
import '../today/today.dart' show dayAndMonth, medWithDose, orderTitle;

const journeysHeading = 'Wegfahren';
const journeysOff = 'Aus heißt: keine Zeile in Heute. Deine Reisen bleiben gespeichert.';
const noJourney = 'Noch keine Reise. Trag Ziel und Tage ein, den Rest schlage ich vor.';
const tabletsMissing = 'Es fehlen noch Tabletten.';

const medsChange =
    'Ändert sich bis zur Rückkehr etwas oder geht ein pausiertes Mittel weiter? Dann stimmt die Zahl nicht. '
    'Frag deine Praxis oder Apotheke.';
const notDaily = 'Nimmst du etwas nicht jeden Tag, ist die Zahl eher zu hoch.';
const abroad =
    'Für manche Medikamente brauchst du eine Bescheinigung, die eine Behörde beglaubigt. Das dauert. '
    'Frag früh in der Praxis.';
final abroadPage = Uri.https(
  'www.bfarm.de',
  '/DE/Bundesopiumstelle/Betaeubungsmittel/Reisen-mit-Betaeubungsmitteln/_node.html',
);
const medsAreaOff = 'Der Bereich Medikamente ist aus, deshalb rechne ich hier nichts.';
const noMedsThere = 'In Kriegich stehen keine Medikamente.';

// die Vorschläge sind keine Orte, „nach Meer“ sagt niemand
const _ways = {
  'Familie': 'zur Familie',
  'Freunde': 'zu Freunden',
  'Meer': 'ans Meer',
  'Berge': 'in die Berge',
  'Stadt': 'in die Stadt',
  'Festival': 'zum Festival',
};

String _forTrip(String place) => place.isEmpty || _ways.containsKey(place) ? 'die Reise' : place;

String journeyName(Journey j) => j.place.isEmpty ? 'Reise' : j.place;

String spanText(Journey j) => [
  j.startDay == j.endDay ? dayAndMonth(j.startDay) : '${dayAndMonth(j.startDay)} bis ${dayAndMonth(j.endDay)}',
  if (j.leaveMin case final min?) 'los um ${clock(min)}\u00a0Uhr',
].join(', ');

bool journeyOver(Journey j, String today) => j.endDay.compareTo(today) < 0;

String journeysLine(List<Journey> all, String today) {
  final next = all.where((j) => !journeyOver(j, today)).firstOrNull;
  if (next == null) return 'Nichts geplant';
  return next.startDay.compareTo(today) < 0
      ? '${journeyName(next)} bis ${dayAndMonth(next.endDay)}'
      : '${journeyName(next)} ab ${dayAndMonth(next.startDay)}';
}

String _dayOf(DateTime now, Setting prefs) =>
    dayAt(atMs: now.millisecondsSinceEpoch, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);

Future<String> journeyDay(AppDb db, DateTime now) async => _dayOf(now, await db.prefs());

// Stand der Kachel „Wegfahren“; hervorgehoben, solange auf „Heute“ etwas dazu stünde
Future<({String text, bool due})> journeyStatus(AppDb db, {required DateTime now}) async {
  final prefs = await db.prefs();
  if (!prefs.journeyOn) return (text: 'Aus', due: false);
  final day = _dayOf(now, prefs);
  return (
    text: journeysLine(await db.liveJourneys(), day),
    due: (await journeysDue(db, now: now, dismissed: await db.dismissedHints(day))).isNotEmpty,
  );
}

// leer, wenn die Reise vorbei ist; Abgesetztes fehlt
List<MedPack> medPacks(Journey j, List<MedFacts> facts, List<AreaSwitch> switches, Setting prefs, DateTime now) {
  final own = ownPieces(j);
  return [
    for (final f in facts)
      ?medPack(
        ask: PackAsk(
          med: f,
          switches: [for (final a in switches) OnFrom(fromDay: a.fromDay, enabled: a.on)],
          own: own[f.id],
          startDay: j.startDay,
          endDay: j.endDay,
          spare: j.spareDays,
          leaveMin: j.leaveMin,
          nowMs: now.millisecondsSinceEpoch,
          timeZone: prefs.timeZone,
          today: _dayOf(now, prefs),
          dayStartMin: prefs.dayStartMin,
        ),
      ),
  ];
}

// ein Haken von vor der letzten Änderung sagt nichts mehr über die Menge
bool medsPacked(Journey j, DateTime? touched) =>
    touched != null && j.medsPackedAt != null && j.medsPackedAt!.isAfter(touched);

// die feste Zeile „Medikamente“ zählt mit, solange ein Mittel läuft; vor dem Übernehmen ist noch alles offen
bool packingOpen(Journey j, DateTime? touched) {
  final list = tickList(j.packing);
  return list.isEmpty || list.any((t) => !t.done) || (touched != null && !medsPacked(j, touched));
}

bool _twice(Med m, List<Med> live) => live.where((o) => o.name == m.name).length > 1;

String _orderOf(Med m, List<Med> live) => orderTitle(m, dose: _twice(m, live));

typedef JourneyDue = ({Journey journey, JourneyRow row});

// Zeilen auf „Heute“, die frühere Reise zuerst; was für heute weggetippt ist, fehlt
Future<List<JourneyDue>> journeysDue(
  AppDb db, {
  required DateTime now,
  required Set<String> dismissed,
  List<MedFacts>? facts,
}) async {
  final prefs = await db.prefs();
  if (!prefs.journeyOn) return const [];
  try {
    return await _due(db, prefs, now, dismissed, facts);
  } catch (e) {
    // ohne die Zeile lädt „Heute“ trotzdem
    logCause('Reisen für heute nicht geprüft', e);
    return const [];
  }
}

Future<List<JourneyDue>> _due(
  AppDb db,
  Setting prefs,
  DateTime now,
  Set<String> dismissed,
  List<MedFacts>? facts,
) async {
  final today = _dayOf(now, prefs);
  final ahead = await db.journeysFrom(today);
  if (ahead.isEmpty) return const [];
  final meds = facts ?? await db.medFacts();
  final touched = await db.medsTouched();
  final live = await db.liveMeds();
  final ordered = {
    for (final m in live)
      if (await db.orderOpen(_orderOf(m, live))) m.id,
  };
  final switches = await db.medsOnRows();
  final rows = <JourneyDue>[];
  for (final id in ahead) {
    try {
      final j = (await db.journey(id))!;
      final row = journeyRow(
        ask: JourneyAsk(
          nowMs: now.millisecondsSinceEpoch,
          timeZone: prefs.timeZone,
          dayStartMin: prefs.dayStartMin,
          startDay: j.startDay,
          leaveMin: j.leaveMin,
          open: packingOpen(j, touched),
          meds: [
            for (final m in medPacks(j, meds, switches, prefs, now))
              MedStand(supply: m.supply, ordered: ordered.contains(m.medId)),
          ],
        ),
      );
      if (row == null) continue;
      final due = (journey: j, row: row);
      if (!dismissed.contains(journeyKey(due))) rows.add(due);
    } catch (e) {
      // eine kaputte Reise nimmt den anderen nicht die Zeile
      logCause('Reise für heute nicht geprüft', e);
    }
  }
  return rows;
}

// wer die Tabletten wegtippt, soll abends trotzdem ans Packen erinnert werden und erfahren, wenn doch welche fehlen
String journeyKey(JourneyDue due) => [
  due.row.pack ? 'journey-pack' : 'journey-meds',
  if (due.row.meds == MedHint.short) '-short',
  ':${due.journey.id}',
].join();

String journeyText(JourneyDue due) {
  final (:journey, :row) = due;
  final place = journey.place.trim();
  if (row.pack) {
    final day = row.days == 0 ? 'Heute' : 'Morgen';
    return [
      place.isEmpty ? '$day fährst du los.' : '$day geht es ${_ways[place] ?? 'nach $place'}.',
      ...switch (row.meds) {
        MedHint.short => const ['Dafür fehlen noch Tabletten.'],
        MedHint.count => const ['Zähl vorher kurz deine Tabletten.'],
        MedHint.times => const ['Trag vorher deine Einnahmezeiten ein.'],
        null => const <String>[],
      },
    ].join(' ');
  }
  final trip = _forTrip(place);
  return switch (row.meds!) {
    MedHint.short => 'Für $trip fehlen Tabletten.',
    MedHint.count => 'Zähl kurz deine Tabletten für $trip.',
    MedHint.times => 'Trag kurz deine Einnahmezeiten ein, dann rechne ich für $trip.',
  };
}

typedef JourneyMed = ({
  Med med,
  // mit Stärke, wenn zwei gleich heißen
  String name,
  MedPack pack,
  // wie oft heute
  int slots,
  // Titel der Aufgabe „Rezept holen“
  String order,
  bool ordered,
});

typedef JourneyStand = ({
  Journey journey,
  Setting prefs,
  String today,
  List<JourneyMed> meds,
  List<String> stopped,
  bool anyMeds,
  bool medsOn,
  bool packed,
  // aus dem Kleiderschrank gibt es etwas auszusuchen
  bool outfits,
});

// null heißt, die Reise ist gelöscht
Future<JourneyStand?> loadJourney(AppDb db, String id, DateTime now) => db.transaction(() async {
  final journey = await db.journey(id);
  if (journey == null) return null;
  final prefs = await db.prefs();
  final today = _dayOf(now, prefs);
  final live = await db.liveMeds();
  final facts = await db.medFacts();
  final packs = {for (final m in medPacks(journey, facts, await db.medsOnRows(), prefs, now)) m.medId: m};
  final slots = await db.medSlotsOn(today);
  final counted = {
    for (final f in facts) f.id: f.counts.fold(0, (at, c) => c.countedAtMs.toInt() > at ? c.countedAtMs.toInt() : at),
  };
  return (
    journey: journey,
    prefs: prefs,
    today: today,
    meds: [
      for (final m in live)
        if (packs[m.id] case final pack?)
          (
            med: m,
            name: _twice(m, live) ? medWithDose(m) : m.name,
            pack: pack,
            slots: slots[m.id]?.length ?? 0,
            order: _orderOf(m, live),
            ordered: await db.orderedSince(_orderOf(m, live), counted[m.id]!, today),
          ),
    ],
    stopped: [for (final m in await db.stoppedMeds()) m.name],
    anyMeds: live.isNotEmpty,
    medsOn: await db.medsOn(today),
    packed: medsPacked(journey, await db.medsTouched()),
    outfits: prefs.wardrobeOn && journey.startDay.compareTo(today) >= 0 && (await db.liveClothes()).isNotEmpty,
  );
});

String _packed(int count) => '${pieceText(count.toDouble())} einpacken';

// eine alte eigene Zahl soll keine größere gerechnete verdecken
bool ownTooSmall(MedPack m) => m.pieces != null && m.need != null && m.pieces! < m.need!;

// was Mika über dieses Mittel liest, ohne den Namen davor
String supplyText(MedPack m, {required bool underWay}) {
  final MedPack(:pieces, :need) = m;
  final own = pieces != null && pieces != need;
  final head = [
    if (ownTooSmall(m)) ...[
      '${_packed(need!)}.',
      'Deine Zahl ist kleiner: $pieces.',
    ] else if (own) ...[
      '${_packed(pieces)}, deine Zahl.',
      if (need != null) 'Gerechnet ${need == 1 ? 'ist' : 'sind'} es $need.',
    ] else if (pieces != null)
      '${_packed(pieces)}.',
  ];
  return [
    ...switch (m.supply.kind) {
      SupplyKind.enough => [...head, 'Laut Zählung reicht es.'],
      SupplyKind.missing => _missing(m, head, own: own, underWay: underWay),
      SupplyKind.recount => [
        ...head,
        if (m.supply.open == 0 || m.newStrength)
          '${_changed(m)}.'
        else
          'Seit der letzten Zählung ${_unticked(m.supply.open)}.',
        _again(m),
      ],
      SupplyKind.notCounted => [...head, 'Wie viele noch da sind, hast du nicht eingetragen.'],
      SupplyKind.noTimes => [...head, 'Es steht keine Einnahmezeit da, deshalb kann ich nichts ausrechnen.'],
      SupplyKind.asNeeded => head,
      SupplyKind.areaOff => const <String>[],
    },
  ].join(' ');
}

String _unticked(int open) => open == 1 ? 'ist 1 Einnahme nicht abgehakt' : 'sind $open Einnahmen nicht abgehakt';

String _changed(MedPack m) => [
  m.newStrength
      ? 'Seit der letzten Zählung hat sich die Stärke geändert'
      : 'Seit der letzten Zählung hat sich die Dosis geändert',
  ...switch (m.supply.open) {
    0 => const [],
    1 => const ['und 1 Einnahme ist nicht abgehakt'],
    final open => ['und $open Einnahmen sind nicht abgehakt'],
  },
].join(' ');

// sonst zählte Mika wieder die alten mit
String _again(MedPack m) => m.newStrength ? 'Zähl kurz nach, aber nur Tabletten der neuen Stärke.' : 'Zähl kurz nach.';

String _lacking(int count) => '${count == 1 ? 'fehlt' : 'fehlen'} $count';

List<String> _missing(MedPack m, List<String> head, {required bool own, required bool underWay}) {
  final Supply(:leftAtStart, :before, :trip, :open, :doseChanged) = m.supply;
  final unsure = [
    if (doseChanged)
      '${_changed(m)}, die Zahl kann falsch sein.'
    else if (open > 0)
      'Seit der letzten Zählung ${_unticked(open)}, es können also mehr fehlen.',
    if (doseChanged || open > 0) _again(m),
  ];
  if (before > 0) {
    return [if (own) ...head, 'Schon bis zur Abreise ${_lacking(before)}, für die Reise $trip.', ...unsure];
  }
  if (unsure.isNotEmpty) return [...head, 'Laut Zählung ${_lacking(trip)}.', ...unsure];
  // bei Bedarf und unterwegs geht bis zur Abreise nichts mehr ab
  final by = underWay || m.need == null ? '' : 'bis dahin ';
  final there = leftAtStart <= 0
      ? 'ist ${by}nichts mehr da'
      : '${leftAtStart <= 1 ? 'ist' : 'sind'} ${by}noch ${pieces(leftAtStart)} da';
  return [...head, 'Laut Zählung $there, es ${_lacking(trip)}.'];
}

String _times(int n) => switch (n) {
  1 => 'einmal',
  2 => 'zweimal',
  3 => 'dreimal',
  4 => 'viermal',
  _ => '$n-mal',
};

// null, wenn nichts ausgerechnet wurde
String? reckoning(MedPack m, {required String dose, required int slots, required int spare}) {
  if (m.need == null) return null;
  // liegen zu Hause zwei Stärken, reicht die Stückzahl allein nicht
  final strength = dose.trim().isEmpty ? '' : ' zu ${dose.trim()}';
  final daily = m.plan.isEmpty
      ? '${pieceText(m.perIntake)}$strength, ${_times(m.times)} am Tag.'
      : '${pieceText(m.plan.fold(0, (sum, e) => sum + e.$2))}$strength am Tag: ${planText(m.plan)}.';
  return [
    if (m.times > slots)
      'Deine Einnahmezeiten ändern sich bis zur Rückkehr. '
          'Gerechnet für alle Reisetage mit der höheren Zahl: $daily'
    else
      'Gerechnet mit dem, was heute eingetragen ist: $daily',
    if (spare > 0) 'Dazu ${spareText(spare)} Reserve.',
  ].join(' ');
}

String spareText(int days) => days == 1 ? '1\u00a0Tag' : '$days\u00a0Tage';

String stoppedText(List<String> names) => 'Abgesetzt oder pausiert: ${names.join(', ')}. Dafür rechne ich nichts.';
