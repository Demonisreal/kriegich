import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart' show StringCharacters;

import '../../data/db.dart';
import '../../data/wardrobe.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../sync/api.dart' show GarmentResp;
import '../../symbols.dart';
import '../tasks/labels.dart' show daysFrom;

const wardrobeHeading = 'Kleiderschrank';
const wardrobeOff = 'Aus heißt: kein Vorschlag zum Anziehen und kein Wäschekorb. Deine Sachen bleiben gespeichert.';
const nothingOwned = 'Noch keine Sachen eingetragen.';
const wardrobeEmpty = 'Fang mit fünf Sachen an, die du oft trägst. Mehr muss nicht sein.';

// so kommt das Tageswetter an, rain null heißt unbekannt
typedef DaySky = ({double? max, double? min, bool? rain});

typedef ClothIdea = ({String name, ClothPart part, int warmth, int wears, bool rain});

const partLabels = {
  ClothPart.top: 'Oberteil',
  ClothPart.layer: 'Darüber',
  ClothPart.bottom: 'Hose oder Rock',
  ClothPart.whole: 'Kleid oder Overall',
  ClothPart.jacket: 'Jacke',
  ClothPart.shoes: 'Schuhe',
  ClothPart.extra: 'Zubehör',
};
const partHeadings = {
  ClothPart.top: 'Oberteile',
  ClothPart.layer: 'Darüber',
  ClothPart.bottom: 'Hosen und Röcke',
  ClothPart.whole: 'Kleider und Overalls',
  ClothPart.jacket: 'Jacken',
  ClothPart.shoes: 'Schuhe',
  ClothPart.extra: 'Zubehör',
};
// so heißt eine Reihe beim Kombinieren: Name, zurück, weiter, noch nichts da, alles in der Wäsche
const shelfWords = {
  ClothPart.top: (
    name: 'Oberteil',
    back: 'Voriges Oberteil',
    next: 'Nächstes Oberteil',
    none: 'Noch keine Oberteile eingetragen.',
    dirty: 'Alle Oberteile sind in der Wäsche.',
  ),
  ClothPart.layer: (
    name: 'Darüber',
    back: 'Voriges Teil darüber',
    next: 'Nächstes Teil darüber',
    none: 'Noch nichts für darüber eingetragen.',
    dirty: 'Alles für darüber ist in der Wäsche.',
  ),
  ClothPart.bottom: (
    name: 'Hose',
    back: 'Vorige Hose',
    next: 'Nächste Hose',
    none: 'Noch keine Hosen eingetragen.',
    dirty: 'Alle Hosen sind in der Wäsche.',
  ),
  ClothPart.whole: (
    name: 'Kleid',
    back: 'Voriges Kleid',
    next: 'Nächstes Kleid',
    none: 'Noch keine Kleider eingetragen.',
    dirty: 'Alle Kleider sind in der Wäsche.',
  ),
  ClothPart.jacket: (
    name: 'Jacke',
    back: 'Vorige Jacke',
    next: 'Nächste Jacke',
    none: 'Noch keine Jacken eingetragen.',
    dirty: 'Alle Jacken sind in der Wäsche.',
  ),
  ClothPart.shoes: (
    name: 'Schuhe',
    back: 'Vorige Schuhe',
    next: 'Nächste Schuhe',
    none: 'Noch keine Schuhe eingetragen.',
    dirty: 'Alle Schuhe sind in der Wäsche.',
  ),
  ClothPart.extra: (
    name: 'Zubehör',
    back: 'Voriges Zubehör',
    next: 'Nächstes Zubehör',
    none: 'Noch kein Zubehör eingetragen.',
    dirty: 'Alles Zubehör ist in der Wäsche.',
  ),
};
const partSyms = {
  ClothPart.top: Sym.shirt,
  ClothPart.layer: Sym.hoodie,
  ClothPart.bottom: Sym.trousers,
  ClothPart.whole: Sym.dress,
  ClothPart.jacket: Sym.jacket,
  ClothPart.shoes: Sym.shoe,
  ClothPart.extra: Sym.hat,
};

const feelLabels = {ClothFeel.cold: 'Kalt', ClothFeel.cool: 'Kühl', ClothFeel.mild: 'Mild', ClothFeel.warm: 'Warm'};
const atHome = 1;
const everyday = 2;
const atOffice = 16;
const occasionLabels = {atHome: 'Zuhause', everyday: 'Alltag', atOffice: 'Büro', 4: 'Schick', 8: 'Sport'};
// so heißen sie auf dem Server
const occasionWords = {atHome: 'home', everyday: 'everyday', atOffice: 'office', 4: 'smart', 8: 'sport'};
const officeLabels = {Office.easy: 'Locker', Office.neat: 'Ordentlich', Office.smart: 'Schick'};
const formalLabels = {1: 'Entspannt', 2: 'Locker', 3: 'Ordentlich', 4: 'Schick', 5: 'Festlich'};
const warmthLabels = {1: 'Dünn', 2: 'Mittel', 3: 'Warm'};
const toneLabels = {Tone.light: 'Hell', Tone.dark: 'Dunkel', Tone.color: 'Bunt'};
const careLabels = {
  Care.c30: '30 Grad',
  Care.c40: '40 Grad',
  Care.c60: '60 Grad',
  Care.gentle: 'Schonwäsche',
  Care.hand: 'Nur Handwäsche',
  Care.clean: 'Reinigung',
};

ClothIdea _idea(String name, ClothPart part, int warmth, int wears, {bool rain = false}) =>
    (name: name, part: part, warmth: warmth, wears: wears, rain: rain);

final clothesIdeas = [
  _idea('T-Shirt', ClothPart.top, 1, 1),
  _idea('Top', ClothPart.top, 1, 1),
  _idea('Hemd', ClothPart.top, 1, 2),
  _idea('Bluse', ClothPart.top, 1, 2),
  _idea('Langarmshirt', ClothPart.top, 2, 1),
  _idea('Rollkragen', ClothPart.top, 3, 2),
  _idea('Pullover', ClothPart.layer, 2, 4),
  _idea('Hoodie', ClothPart.layer, 2, 3),
  _idea('Strickjacke', ClothPart.layer, 2, 4),
  _idea('Fleecejacke', ClothPart.layer, 3, 5),
  _idea('Wollpullover', ClothPart.layer, 3, 6),
  _idea('Jeans', ClothPart.bottom, 2, 5),
  _idea('Stoffhose', ClothPart.bottom, 2, 3),
  _idea('Jogginghose', ClothPart.bottom, 2, 3),
  _idea('Leggings', ClothPart.bottom, 2, 1),
  _idea('Shorts', ClothPart.bottom, 1, 2),
  _idea('Rock', ClothPart.bottom, 1, 3),
  _idea('Kleid', ClothPart.whole, 1, 2),
  _idea('Overall', ClothPart.whole, 2, 3),
  _idea('Übergangsjacke', ClothPart.jacket, 2, 0),
  _idea('Regenjacke', ClothPart.jacket, 2, 0, rain: true),
  _idea('Winterjacke', ClothPart.jacket, 3, 0),
  _idea('Sneaker', ClothPart.shoes, 2, 0),
  _idea('Sandalen', ClothPart.shoes, 1, 0),
  _idea('Winterschuhe', ClothPart.shoes, 3, 0, rain: true),
  _idea('Halbschuhe', ClothPart.shoes, 2, 0),
  _idea('Mütze', ClothPart.extra, 3, 0),
  _idea('Schal', ClothPart.extra, 3, 0),
  _idea('Handschuhe', ClothPart.extra, 3, 0),
];

const clothesColors = {
  'Schwarz': Tone.dark,
  'Weiß': Tone.light,
  'Grau': Tone.dark,
  'Blau': Tone.dark,
  'Grün': Tone.color,
  'Rot': Tone.color,
  'Beige': Tone.light,
  'Bunt': Tone.color,
};

ClothIdea? clothIdea(String name) {
  final plain = name.trim().toLowerCase();
  return clothesIdeas.where((i) => i.name.toLowerCase() == plain).firstOrNull;
}

// noch ohne ID, die gibt es erst mit dem Speichern
ClothRow draftCloth(String name, ClothPart? part, {required String photo, required String today}) => ClothRow(
  id: '',
  name: name,
  part: part ?? ClothPart.top,
  warmth: 2,
  wears: 1,
  rain: false,
  occasions: 3,
  many: false,
  delicate: false,
  photo: photo,
  addedDay: today,
  updatedAt: DateTime.now(),
);

// für Eigenes ohne Vorlage
ClothIdea ownCloth(String name, ClothPart part) => (
  name: name,
  part: part,
  warmth: 2,
  wears: switch (part) {
    ClothPart.top => 1,
    ClothPart.layer || ClothPart.bottom => 3,
    ClothPart.whole => 2,
    _ => 0,
  },
  rain: false,
);

ClothesCompanion clothFrom(ClothIdea idea, {required String today}) => ClothesCompanion(
  name: Value(idea.name),
  part: Value(idea.part),
  warmth: Value(idea.warmth),
  wears: Value(idea.wears),
  rain: Value(idea.rain),
  addedDay: Value(today),
);

const shotName = 'Neue Sache';

// aus „Mehrere fotografieren“ und noch nicht ausgefüllt
bool isShot(ClothRow c) => c.name == shotName && c.occasions == 0 && c.photo != null;

ClothesCompanion shotCloth(String photo, {required String today}) => ClothesCompanion(
  name: const Value(shotName),
  part: const Value(ClothPart.top),
  warmth: const Value(2),
  wears: const Value(1),
  rain: const Value(false),
  occasions: const Value(0),
  photo: Value(photo),
  addedDay: Value(today),
);

// null: ohne Art hilft der Rest nicht weiter
ClothesCompanion? fromGarment(GarmentResp seen) {
  final name = seen.name?.trim() ?? '';
  final part = ClothPart.values.asNameMap()[seen.part] ?? clothIdea(name)?.part;
  if (part == null) return null;
  final idea = switch (clothIdea(name)) {
    final idea? when idea.part == part => idea,
    _ => ownCloth(name.isEmpty ? partLabels[part]! : name.characters.take(40).toString(), part),
  };
  final color = clothesColors.containsKey(seen.color) ? seen.color : null;
  return ClothesCompanion(
    name: Value(idea.name),
    part: Value(part),
    warmth: Value(warmthLabels.containsKey(seen.warmth) ? seen.warmth! : idea.warmth),
    wears: Value(idea.wears),
    rain: Value(idea.rain),
    occasions: const Value(1 | everyday),
    color: Value(color),
    tone: Value(clothesColors[color]),
    formal: Value(formalLabels.containsKey(seen.formal) ? seen.formal : null),
    delicate: Value(seen.delicate ?? false),
  );
}

// ein Kleid nimmt den Platz von Oberteil und Hose
bool sameSpot(ClothPart a, ClothPart b) =>
    a == b ||
    a == ClothPart.whole && (b == ClothPart.top || b == ClothPart.bottom) ||
    b == ClothPart.whole && (a == ClothPart.top || a == ClothPart.bottom);

// weniger lässt sich weder speichern noch ablehnen
bool wholeLook(Iterable<ClothRow> clothes) {
  final parts = {for (final c in clothes) c.part};
  return parts.contains(ClothPart.whole) || parts.containsAll([ClothPart.top, ClothPart.bottom]);
}

List<ClothRow> lookOf(List<ClothRow> clothes) => [
  for (final c in clothes)
    if (!_besides.contains(c.part) || clothes.any((c) => c.part == ClothPart.whole)) c,
];

const _fromTop = [
  ClothPart.top,
  ClothPart.whole,
  ClothPart.layer,
  ClothPart.bottom,
  ClothPart.jacket,
  ClothPart.shoes,
  ClothPart.extra,
];

// in der Reihenfolge, in der auch die Regel aufzählt
List<ClothRow> headToToe(Iterable<ClothRow> clothes) => [
  for (final part in _fromTop)
    for (final c in clothes)
      if (c.part == part) c,
];

const _titleParts = {ClothPart.top, ClothPart.whole, ClothPart.bottom};

// Oberteil und Hose, sonst alles, was da ist
List<ClothRow> titlePieces(List<ClothRow> clothes) {
  final main = [
    for (final c in clothes)
      if (_titleParts.contains(c.part)) c,
  ];
  return main.isEmpty ? clothes : main;
}

String namesOf(List<ClothRow> clothes) => clothes.map((c) => c.name).join(', ');

String? umbrellaText(List<ClothRow> clothes, {required bool rain, required int occasion}) =>
    !rain || occasion == atHome || clothes.any((c) => c.part == ClothPart.jacket && c.rain)
    ? null
    : 'Regen angesagt. Nimm einen Schirm mit.';

// abgerundet, sonst stünde bei 7,9 Grad „8 °C, kalt“
String? skyText(DaySky? sky) => switch (sky?.max) {
  null => null,
  final max => '${max.floor()}\u00a0°C, ${feelLabels[clothFeel(max: max)]!.toLowerCase()}',
};

String clothCount(int n) => switch (n) {
  0 => 'Noch keine Sachen',
  1 => '1 Sache',
  _ => '$n Sachen',
};

String fullLoads(int n) => n == 1 ? 'Eine Ladung Wäsche ist voll.' : '$n Ladungen Wäsche sind voll.';

String freshText(int fresh, int outfits) => switch ((fresh, outfits)) {
  (1, _) => '1 neue Sache, noch nicht kombiniert.',
  (> 1, _) => '$fresh neue Sachen, noch nicht kombiniert.',
  (_, 0) => 'Alle Sachen sind schon kombiniert.',
  _ => '${outfitCount(outfits)} gespeichert.',
};

String styleText(int style, [List<String> judged = const []]) =>
    'Passt zusammen: $style\u00a0von\u00a010${judged.isEmpty ? '' : ' (${listed(judged)})'}';

String fitText(int style) => 'Passt: $style\u00a0von\u00a010';

String listed(List<String> names) =>
    names.length < 2 ? names.join() : '${names.take(names.length - 1).join(', ')} und ${names.last}';

const _besides = {ClothPart.jacket, ClothPart.shoes, ClothPart.extra};

// null, wenn keins der Teile fürs Büro zählt
String? officeText(List<ClothRow> shown, Office office) {
  final (from, to) = officeSpan(office);
  final verdict = clothDress(
    pieces: [
      for (final c in shown)
        if (!_besides.contains(c.part) && c.occasions & atOffice == 0)
          DressPiece(id: c.id, formal: formalOf(c.name, c.formal)),
    ],
    officeFrom: from,
    officeTo: to,
  );
  final off = shown.where((c) => c.id == verdict?.id).firstOrNull?.name;
  return switch (verdict?.fit) {
    null => null,
    DressFit.fits => 'Passt fürs Büro.',
    DressFit.tooEasy => 'Fürs Büro eher zu entspannt: $off.',
    DressFit.tooSmart => 'Fürs Büro eher zu schick: $off.',
  };
}

const matchGone = 'Kommt nicht mehr als Vorschlag.';

// ohne „Passt nicht“ und ohne die, zu denen inzwischen ein Teil fehlt
List<MatchRow> wearable(List<MatchRow> matches, Map<String, ClothRow> clothes) => [
  for (final m in matches)
    if (!m.refused && matchPieces(m).every(clothes.containsKey)) m,
];

// ohne Note zählt es wie bei der Regel als 6, bei gleicher Note kommt das neueste zuerst
List<MatchRow> bestFirst(List<MatchRow> matches) =>
    [...matches]
      ..sort((a, b) => (b.style ?? 6) != (a.style ?? 6) ? (b.style ?? 6) - (a.style ?? 6) : b.id.compareTo(a.id));

String outfitCount(int n) => n == 1 ? '1 Outfit' : '$n Outfits';

// „Darüber“ sagt im Satz nicht, was fehlt
String _named(List<ClothPart> parts) =>
    [for (final p in parts) p == ClothPart.layer ? 'Pullover oder Strickjacke' : partLabels[p]!].join(', ');

String nothingClean(List<ClothPart> parts) => 'Nichts Sauberes eingetragen: ${_named(parts)}.';

String lacking(List<ClothPart> parts) => 'Es fehlt: ${_named(parts)}.';

String nothingLeft(List<ClothPart> parts) => 'Dafür ist nichts Sauberes mehr da: ${_named(parts)}.';

String notOwned(List<ClothPart> parts) => 'Im Kleiderschrank noch nicht eingetragen: ${_named(parts)}.';

String loadTitle(Tone tone, Care care) => '${toneLabels[tone]}, ${careLabels[care]}';

String? wornText(String? last, String day) => switch (last == null ? null : daysFrom(last, day)) {
  null => null,
  <= 0 => 'heute getragen',
  1 => 'zuletzt gestern',
  final n when n < 14 => 'zuletzt vor $n Tagen',
  final n when n < 60 => 'zuletzt vor ${n ~/ 7} Wochen',
  final n => 'zuletzt vor ${n ~/ 30} Monaten',
};

// Kachel unter „Mehr“, nie hervorgehoben
Future<({String text, bool due})> wardrobeStatus(AppDb db, {DaySky? sky}) async {
  if (!(await db.prefs()).wardrobeOn) return (text: 'Aus', due: false);
  final clothes = await db.liveClothes();
  return (text: clothes.isEmpty ? clothCount(0) : skyText(sky) ?? clothCount(clothes.length), due: false);
}
