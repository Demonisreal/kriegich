import 'dart:math' as math;

import '../../data/db.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../src/rust/api/journey.dart' show clothCount;
import '../../src/rust/api/wardrobe.dart' show ClothPart, TripDay;
import '../shell/suggestions.dart';
import '../shell/tick_list.dart';

const packGroups = ['Kleidung', 'Bad', 'Technik', 'Papiere', packRest];
const packRest = 'Sonstiges';

const _always = {
  'Bad': ['Zahnbürste', 'Zahnpasta', 'Deo', 'Duschgel'],
  'Technik': ['Ladekabel'],
  'Papiere': ['Ausweis', 'Krankenkassenkarte', 'Geld und Karte', 'Hausschlüssel'],
};

const _maybe = {
  'Bad': ['Shampoo', 'Handtuch', 'Rasierer', 'Kamm', 'Kontaktlinsen', 'Pflaster'],
  'Technik': ['Powerbank', 'Kopfhörer', 'Uhr-Ladegerät'],
  'Papiere': ['Ticket', 'Medikamentenplan'],
  packRest: ['Trinkflasche', 'Snacks', 'Buch', 'Tüte für Schmutzwäsche', 'Schlafmaske'],
};

const _cold = {
  'Kleidung': ['Mütze', 'Schal', 'Handschuhe'],
};

const _warm = {
  'Kleidung': ['Badesachen'],
  'Bad': ['Sonnencreme'],
  packRest: ['Sonnenbrille'],
};

const _clinic = {
  'Kleidung': ['Hausschuhe', 'Bademantel', 'Bequeme Kleidung'],
  'Papiere': ['Einweisung'],
};

List<TickItem> _clothes(String startDay, String endDay, Feel? feel) {
  final n = clothCount(startDay: startDay, endDay: endDay, feel: feel);
  return [
    for (final (name, count) in [
      ('Unterwäsche', n.underwear),
      ('Socken', n.underwear),
      ('Oberteile', n.tops),
      ('Hosen', n.bottoms),
      ('Warme Schicht', n.layers),
    ])
      (name: name, count: count, group: 'Kleidung', done: false, cloth: null),
  ];
}

// was zu Dauer, Wetter und Art passt; der Rest steht darunter zum Antippen
List<TickItem> packProposal(Journey j) => [
  ..._clothes(j.startDay, j.endDay, j.feel),
  for (final list in [
    if (j.feel == Feel.cold) _cold,
    if (j.feel == Feel.warm) _warm,
    if (j.kind == clinicKind) _clinic,
    _always,
    if (j.rain ?? false)
      const {
        packRest: ['Regenschirm'],
      },
  ])
    for (final MapEntry(key: group, value: names) in list.entries)
      for (final name in names) (name: name, count: null, group: group, done: false, cloth: null),
];

List<TickItem> leaveProposal() => [
  for (final name in leaveHome) (name: name, count: null, group: null, done: false, cloth: null),
];

// alles, was auf keiner Liste fehlt, auch das Wetter kann anders kommen
final packIdeas = [
  for (final list in [_always, _maybe, _cold, _warm, _clinic]) ...list.values.expand((names) => names),
  'Regenschirm',
];

String groupOf(String name) => [_always, _maybe, _cold, _warm, _clinic]
    .expand((list) => list.entries)
    .firstWhere((e) => e.value.contains(name), orElse: () => const MapEntry(packRest, []))
    .key;

Map<String, int> _wanted(String startDay, String endDay, Feel? feel) => {
  for (final t in _clothes(startDay, endDay, feel)) t.name: t.count!,
};

const _lineOf = {
  ClothPart.top: 'Oberteile',
  ClothPart.whole: 'Oberteile',
  ClothPart.bottom: 'Hosen',
  ClothPart.layer: 'Warme Schicht',
};

// was zu „Oberteile, 4“ nach den Teilen aus dem Schrank noch fehlt
int _open(int wanted, String line, List<TickItem> list) {
  final taken = [
    for (final t in list)
      if (t.cloth case final c? when _lineOf[c.part] == line) c.count,
  ].fold(0, (sum, n) => sum + n);
  return math.max(0, wanted - taken);
}

// um den Unterschied verschoben, Listen ohne Vermerk behalten so ihre Zahl
TickItem _moved(TickItem t, int by) {
  final had = t.count!;
  if (by == 0) return t;
  final count = math.max(0, had + by);
  return (name: t.name, count: count, group: t.group, done: count == 0 || t.done && count <= had, cloth: t.cloth);
}

// andere Tage, andere Zahl; mehr als vorher ist noch nicht eingepackt
List<TickItem> refit(
  List<TickItem> list,
  Journey old, {
  required String startDay,
  required String endDay,
  required Feel? feel,
}) {
  final before = _wanted(old.startDay, old.endDay, old.feel);
  final wanted = _wanted(startDay, endDay, feel);
  return [
    for (final t in list)
      if (wanted[t.name] case final count? when t.count != null)
        _moved(t, _open(count, t.name, list) - _open(before[t.name]!, t.name, list))
      else
        t,
  ];
}

List<TickItem> unticked(List<TickItem> list) => [
  for (final t in list) (name: t.name, count: t.count, group: t.group, done: !onList(t), cloth: t.cloth),
];

typedef Piece = ({String name, ClothPart part});

// jedes Teil einmal, nur gleiche Oberteile so oft, wie sie dran sind
List<Piece> tripPieces(Iterable<TripDay> days, Map<String, ClothRow> clothes) {
  final packed = <String>{};
  return [
    for (final id in days.expand((d) => d.ids))
      if (clothes[id] case final c?)
        if (packed.add(id) || c.many && (c.part == ClothPart.top || c.part == ClothPart.whole))
          (name: c.name, part: c.part),
  ];
}

typedef _Need = ({String name, ClothPart part, int count});

// ersetzt, was beim letzten Mal übernommen wurde; zwei Teile mit demselben Namen werden eine Zeile mit Zahl
List<TickItem> withPieces(List<TickItem> list, List<Piece> pieces, Journey j) {
  final need = <String, _Need>{};
  for (final (:name, :part) in pieces) {
    final key = nameKey(name: name);
    final had = need[key];
    need[key] = (
      name: had?.name ?? name,
      // heißen Oberteil und Schuhe gleich, zählt es lieber nirgends mit
      part: had == null || had.part == part ? part : ClothPart.extra,
      count: (had?.count ?? 0) + 1,
    );
  }
  final packed = [
    for (final t in list) ?_repacked(t, need.remove(nameKey(name: t.name))),
    for (final (:name, :part, :count) in need.values)
      (name: name, count: count > 1 ? count : null, group: 'Kleidung', done: false, cloth: (part: part, count: count)),
  ];
  return _balanced(list, packed, j);
}

// null heißt, die Zeile kam aus dem Schrank und ist nicht mehr dabei
TickItem? _repacked(TickItem t, _Need? need) {
  // „Hosen, 2“ meint schon irgendeine Hose
  if (_lineOf.containsValue(t.name)) return t;
  final had = t.count ?? 1;
  final cloth = t.cloth?.count ?? 0;
  final own = had - cloth;
  // abgehakt heißt, es liegt schon im Koffer
  final taken = math.max((need?.count ?? 0) - own, t.done ? cloth : 0);
  if (taken == cloth) return t;
  final count = own + taken;
  if (count == 0) return null;
  return (
    name: t.name,
    count: count > 1 ? count : null,
    group: t.group,
    done: t.done && count <= had,
    cloth: taken == 0 ? null : (part: need?.part ?? t.cloth!.part, count: taken),
  );
}

List<TickItem> withoutTick(List<TickItem> list, String name, Journey j) =>
    _balanced(list, list.where((t) => t.name != name).toList(), j);

List<TickItem> _balanced(List<TickItem> before, List<TickItem> after, Journey j) {
  final wanted = _wanted(j.startDay, j.endDay, j.feel);
  return [
    for (final t in after)
      if (wanted[t.name] case final count? when t.count != null)
        _moved(t, _open(count, t.name, after) - _open(count, t.name, before))
      else
        t,
  ];
}
