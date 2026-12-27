import '../../data/db.dart';
import '../../data/fridge.dart';
import '../../src/rust/api/fridge.dart';
import '../food/food.dart';
import '../tasks/labels.dart' show daysFrom;

const fridgeHeading = 'Kühlschrank auf';
const fridgeOff = 'Aus heißt: Die Kachel „Kühlschrank auf“ ist aus. Was du nie essen willst, bleibt gespeichert.';

const fridgeAsk = 'Was geht heute?';
const fridgeEmpty = 'Tipp an, was da ist, dann suche ich etwas dazu.';
const fridgeNothing = 'Damit fällt mir aus deinen Gerichten nichts ein.';
const fridgeQuiet = 'Heute reicht, was gerade da ist.';
// steht immer unter „Was soll zuerst weg?“
const fridgeUnsure = 'Ob etwas noch gut ist, kann ich nicht sehen. Wenn du unsicher bist, lieber weg damit.';
const fridgeOther = 'Auf den Fotos war auch anderes. Davon habe ich nichts übernommen.';
const fromTemplates = 'Aus den Vorlagen';
const fromClaude = 'Idee von Claude, nicht ausprobiert';
const cookThrough = 'Fleisch, Fisch und Eier ganz durchgaren.';

const neverHeading = 'Was ich nie essen will';
const neverNoCheck = 'Das ist keine Prüfung auf Allergien. Was in fertigen Sachen steckt, weiß ich nicht.';
const neverIdeas = ['Oliven', 'Fisch', 'Rosenkohl', 'Koriander', 'Leber', 'Kapern', 'Sellerie', 'Blauschimmelkäse'];

Future<String> fridgeStatus(AppDb db) async {
  final prefs = await db.prefs();
  return prefs.foodOn && prefs.fridgeOn ? fridgeAsk : 'Aus';
}

String rawText(String name, RawMeat raw) => switch (raw) {
  RawMeat.mince =>
    '$name: Schau auf das Verbrauchsdatum. Ist es vorbei, weg damit, auch wenn es gut riecht. '
        'Hackfleisch von der Theke gehört am Kauftag in die Pfanne oder ins Gefrierfach. '
        'Bist du unsicher, weg damit.',
  RawMeat.other =>
    '$name: Schau auf das Verbrauchsdatum. Ist es vorbei, weg damit, auch wenn es gut riecht. '
        'Steht keins drauf und du bist unsicher, auch weg damit.',
};

String thawText(String name) =>
    '$name: Am besten im Kühlschrank auftauen. Ist es schon aufgetaut, gleich ganz durchgaren und nicht wieder '
    'einfrieren. Auftauwasser vorsichtig weggießen, Hände und Flächen gleich reinigen. Bist du unsicher, weg damit.';

// hier zählt der Tag, anders als boughtText wird nie auf Wochen gerundet
String boughtOn(String day, String today) => switch (daysFrom(day, today)) {
  <= 0 => 'heute gekauft',
  1 => 'gestern gekauft',
  final n => 'gekauft vor $n Tagen',
};

// ein Chip samt dem, was „Zuhause“ und „Vorrat“ dazu wissen; ohne beides hat Mika ihn selbst dazugetan
class FridgeChip {
  const FridgeChip(this.thing, {this.home, this.start});

  final FridgeThing thing;
  final HomeFood? home;
  final FridgeStart? start;

  bool get here => thing.here;
  bool get asked => thing.unsure || start != null && start!.here != Here.yes;
  bool get frozen => start?.frozen ?? false;

  RawMeat? raw(FoodIdeas ideas) => rawMeat(name: thing.name, aisle: home?.aisle ?? ideas.aisleNamed(thing.name));

  String label(String today) {
    if (!asked) return home?.frozen ?? false ? '${thing.name}, im Gefrierfach' : thing.name;
    final when = switch (home?.bought) {
      null => thing.name,
      final day => '${thing.name}, ${boughtOn(day, today)}',
    };
    return start?.here == Here.askFrozen ? '$when. Noch gefroren?' : when;
  }

  FridgeFood food(FoodIdeas ideas) => FridgeFood(
    groceryId: thing.groceryId ?? thing.id,
    name: thing.name,
    also: thing.also,
    first: thing.first,
    frozen: frozen,
    raw: raw(ideas),
  );
}

// was heute schon angetippt ist, gilt vor dem, was die Käufe vermuten
List<FridgeChip> fridgeChips(List<HomeFood> home, List<FridgeStart> start, List<FridgeThing> saved) {
  final food = {for (final h in home) h.id: h};
  final kept = {for (final t in saved) t.id: t};
  return [
    for (final s in start)
      if (food[s.id] case final h?)
        FridgeChip(
          kept.remove(s.id) ??
              FridgeThing(id: h.id, name: h.name, groceryId: h.groceryId, here: s.here == Here.yes, first: s.first),
          home: h,
          start: s,
        ),
    // aus „Zuhause“ inzwischen verschwunden ist leer, Getipptes bleibt
    for (final t in saved)
      if (kept.containsKey(t.id) && t.own) FridgeChip(t),
  ];
}

// was „Zuhause“ schon kennt, wird nur markiert; Gefrorenes nicht, das Foto zeigt vielleicht etwas Frisches
List<FridgeThing> withSeen(List<FridgeChip> chips, List<PhotoFood> read, FoodIdeas ideas) {
  final things = {for (final c in chips) c.thing.id: c.thing};
  for (final food in read) {
    final known = chips.where((c) => !c.frozen && sameFood(c.thing.name, food.name)).firstOrNull;
    if (known == null) {
      final raw = rawMeat(name: food.name, aisle: ideas.aisleNamed(food.name)) != null;
      final fresh = FridgeThing.photo(food, raw: raw);
      things[fresh.id] = fresh;
      continue;
    }
    final had = things[known.thing.id]!;
    things[had.id] = had.copyWith(seen: true, also: food.also, here: had.here || food.sure && !known.asked);
  }
  return [...things.values];
}

String seenText(int count) => switch (count) {
  1 => 'Eine Sache gesehen.',
  _ => '$count Sachen gesehen.',
};

// das Älteste, das bald weg sollte; Rohes ist nie dabei
FridgeChip? oldest(List<FridgeChip> chips) => ([
  for (final c in chips)
    if (c.here && (c.start?.first ?? false) && c.home?.bought != null) c,
]..sort((a, b) => a.home!.bought!.compareTo(b.home!.bought!))).firstOrNull;

String missingText(List<String> missing) => switch (missing) {
  [] => 'Alles da',
  _ => 'Fehlt: ${missing.join(', ')}',
};

// „Schnittlauch auf die Einkaufsliste?“
String listAsk(List<String> missing) => '${missing.join(' und ')} auf die Einkaufsliste?';
