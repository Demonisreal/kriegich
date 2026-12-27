import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

import '../../data/db.dart';
import '../../data/plants.dart';
import '../../src/rust/api/plants.dart';
import '../../sync/api.dart' show Species;
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show dayAndMonth;

const plantsHeading = 'Pflanzen';
const plantsOff = 'Aus heißt: keine Pflanzen in Heute. Deine Pflanzen bleiben gespeichert.';
const plantRowKey = 'plant-row';

const plantPlaces = ['Wohnzimmer', 'Schlafzimmer', 'Küche', 'Bad', 'Flur', 'Fensterbank', 'Balkon', 'Schreibtisch'];

const plantTroubles = {
  'Gelbe Blätter': 'Oft ist es zu viel Wasser, manchmal zu wenig. Fühl in den Topf. Ein einzelnes altes Blatt unten ist meist normal.',
  'Braune Spitzen': 'Oft liegt es an unregelmäßigem Gießen oder trockener Heizungsluft. Auch pralle Sonne oder zu viel Dünger können es sein.',
  'Hängende Blätter': 'Fühl tief in den Topf. Trocken: gießen. Nass: nicht gießen und Wasser aus dem Übertopf leeren.',
  'Kleine Fliegen': 'Kommen sie aus der Erde, lass sie oben antrocknen und steck eine Gelbtafel in den Topf.',
  'Klebrig oder Belag':
      'Das können Schädlinge oder Mehltau sein. Stell sie allein. Glatte Blätter kannst du feucht abwischen.',
  'Wächst nicht':
      'Im Winter ist das normal. Wächst sie auch im Sommer nicht, prüf Licht, Gießen und ob der Topf zu eng ist.',
};

// der Rat zum Chip, bei manchen Arten ein eigener
String? troubleHelp(String? word, {String? kind, required String day}) {
  final winter = const ['11', '12', '01', '02'].contains(day.substring(5, 7));
  return switch ((word, kind)) {
    ('Hängende Blätter', 'Kaktus') when winter =>
      'Im Winter braucht er kaum Wasser. Ist die Erde noch feucht, gieß gar nicht.',
    ('Hängende Blätter', 'Orchidee') => 'Schau nach den Wurzeln. Sind sie braun und weich, war es zu nass.',
    ('Kleine Fliegen', 'Calathea' || 'Basilikum') =>
      'Kommen sie aus der Erde, steck eine Gelbtafel in den Topf. '
          'Lass nur die Oberfläche antrocknen, nie den ganzen Ballen.',
    ('Wächst nicht', 'Calathea') => '${plantTroubles[word]} Direkte Sonne mag sie nicht.',
    _ => plantTroubles[word],
  };
}

const plantWaters = {'wenig': 'Wenig', 'mittel': 'Mittel', 'viel': 'Viel'};

const lastWateredLabels = {
  LastWatered.today: 'Heute',
  LastWatered.fewDays: 'Vor ein paar Tagen',
  LastWatered.unknown: 'Weiß ich nicht',
};

// true giftig, false laut Quelle nicht, null nicht belegt
typedef Toxic = ({bool? cat, bool? dog, bool? human});
typedef PlantKind = ({String name, String botanical, int summer, int winter, String light, Toxic toxic});

const _unknown = (cat: null, dog: null, human: null);

class PlantKinds {
  PlantKinds(this.kinds);

  factory PlantKinds.read(String json) {
    bool? toxic(Object? word) => switch (word) {
      'yes' => true,
      'no' => false,
      _ => null,
    };
    return PlantKinds([
      for (final k in ((jsonDecode(json) as Map)['arten'] as List).cast<Map<String, dynamic>>())
        (
          name: k['name'] as String,
          botanical: k['botanisch'] as String,
          summer: k['sommer'] as int,
          winter: k['winter'] as int,
          light: k['licht'] as String,
          toxic: (cat: toxic(k['toxic']['cat']), dog: toxic(k['toxic']['dog']), human: toxic(k['toxic']['human'])),
        ),
    ]);
  }

  final List<PlantKind> kinds;

  // nur bei gleichem Namen, sonst bekäme „Efeutute“ die Angaben von Efeu
  PlantKind? named(String? name) {
    final plain = name?.trim().toLowerCase();
    return kinds.where((k) => k.name.toLowerCase() == plain).firstOrNull;
  }

  // „Monstera 2“ bleibt beim Umbenennen eine Monstera, „Monstera und Efeu“ nicht
  PlantKind? renamed(String name, {required String? was}) {
    final kept = named(was);
    if (kept == null) return named(name);
    return named(name) ?? (_stands(kept.name, name) && _others(name, kept).isEmpty ? kept : null);
  }

  List<PlantKind> _others(String name, PlantKind? but) => [
    for (final k in kinds)
      if (k != but && _stands(k.name, name)) k,
  ];

  // die Art, die Mika zu einem Foto gewählt hat
  PlantGuess? guessOf(Plant plant) {
    final json = plant.fromPhoto;
    if (json == null) return null;
    Object? kept;
    try {
      kept = jsonDecode(json);
    } on FormatException {
      kept = null;
    }
    // ohne Namen bleibt die Art unbekannt, eine Warnung zur gespeicherten Art aber stehen
    final name = switch (kept) {
      {'name': final String name} => name,
      _ => '',
    };
    final kind = named(name) ?? named(plant.species);
    final days = switch (kept) {
      {'summer': final int summer, 'winter': final int winter} => (summer: summer, winter: winter),
      _ => null,
    };
    return PlantGuess(
      name: name,
      kind: kind,
      light: kind?.light ?? plant.light,
      water: plant.water,
      days: kind == null ? days : (summer: kind.summer, winter: kind.winter),
    );
  }

  // vom Foto: Warnungen bleiben immer, „nicht giftig“ nur mit Vorbehalt und wenn die Art im Namen steht
  List<String> toxicFor(String name, PlantKind? kind, PlantGuess? guess) {
    if (guess == null) return toxicLines(kind?.toxic);
    final others = _others(name, kind);
    final fits = others.isEmpty && guess.name.isNotEmpty && _stands(guess.name, name);
    bool? of(bool? Function(Toxic toxic) who) {
      if ([?kind, ...others].any((k) => who(k.toxic) ?? false)) return true;
      return fits && kind != null ? who(kind.toxic) : null;
    }

    return toxicLines((cat: of((t) => t.cat), dog: of((t) => t.dog), human: of((t) => t.human)), art: guess.name);
  }

  // höchstens drei zur Wahl; was die Liste kennt, gilt vor dem, was die KI meint
  List<PlantGuess> guesses(List<Species> seen) {
    final found = <String, PlantGuess>{};
    for (final s in seen) {
      final kind =
          named(s.name) ??
          kinds.where((k) => k.botanical.toLowerCase() == s.botanical?.trim().toLowerCase()).firstOrNull;
      final name = kind?.name ?? s.name.trim().characters.take(40).toString();
      final summer = kind?.summer ?? s.summerDays?.clamp(1, 90);
      final winter = kind?.winter ?? s.winterDays?.clamp(1, 90);
      if (name.isEmpty) continue;
      found.putIfAbsent(
        name,
        () => PlantGuess(
          name: name,
          kind: kind,
          botanical: s.botanical,
          light: kind?.light ?? s.light,
          water: plantWaters.containsKey(s.water) ? s.water : null,
          days: summer == null || winter == null ? null : (summer: summer, winter: winter),
        ),
      );
    }
    return found.values.take(3).toList();
  }
}

// als ganzes Wort, „Efeu“ steht nicht in „Efeutute“
bool _stands(String word, String text) =>
    RegExp('(^|[^\\p{L}])${RegExp.escape(word)}(\$|[^\\p{L}])', caseSensitive: false, unicode: true).hasMatch(text);

// eine Art, die auf dem Foto sein könnte
class PlantGuess {
  const PlantGuess({required this.name, this.kind, this.botanical, this.light, this.water, this.days});

  final String name;
  // null: nicht in der Liste, dann ist alles geschätzt
  final PlantKind? kind;
  final String? botanical;
  final String? light;
  final String? water;
  final ({int summer, int winter})? days;

  // die Tage der Liste stehen dort
  String toJson() => jsonEncode({
    'name': name,
    if (kind == null) ...{'summer': ?days?.summer, 'winter': ?days?.winter},
  });
}

const guessedNote = 'Diese Angaben sind geschätzt.';

String everyDays(int n) => n == 1 ? 'etwa jeden Tag' : 'etwa alle $n Tage';

// water und days sind, was gespeichert wird; own: Mika hat davon Tage selbst eingestellt
String guessText(
  PlantGuess guess, {
  required String? water,
  required ({int summer, int winter}) days,
  required bool own,
}) {
  final told = [
    if (water != null) 'Wasserbedarf: $water.',
    if (own || guess.days != null) 'Gießen im Sommer ${everyDays(days.summer)}, im Winter ${everyDays(days.winter)}.',
    if (guess.light case final light?) 'Steht gern $light.',
  ];
  return [
    if (guess.botanical case final botanical? when botanical != guess.name) '$botanical.',
    ...told,
    if (guess.kind == null && told.isNotEmpty) guessedNote,
    if (guess.kind != null && water != null && water == guess.water) 'Der Wasserbedarf ist geschätzt.',
    if (own) 'Deine eigenen Tage bleiben.',
  ].join(' ');
}

Future<PlantKinds> loadPlantKinds() async => PlantKinds.read(await rootBundle.loadString('assets/plants/de.json'));

String _and(List<String> words) =>
    words.length < 2 ? words.join() : '${words.take(words.length - 1).join(', ')} und ${words.last}';

// art: vom Foto, dann gilt „nicht giftig“ nur, wenn sie stimmt
List<String> toxicLines(Toxic? toxic, {String? art}) {
  final (:cat, :dog, :human) = toxic ?? _unknown;
  List<String> who(bool? is_) => [if (cat == is_) 'Katzen', if (dog == is_) 'Hunde', if (human == is_) 'Menschen'];
  final open = who(null);
  if (open.length == 3) return const ['Ob sie giftig ist, ist nicht belegt.'];
  return [
    if (who(true) case final yes when yes.isNotEmpty) 'Giftig für ${_and(yes)}.',
    if (who(false) case final no when no.isNotEmpty)
      art == null
          ? 'Laut Quelle nicht giftig für ${_and(no)}.'
          : 'Stimmt die Art $art, ist sie laut Quelle nicht giftig für ${_and(no)}. Ein Foto kann täuschen.',
    if (open.isNotEmpty) 'Ob sie für ${_and(open)} giftig ist, ist nicht belegt.',
  ];
}

// nie eine Zahl der Tage, das läse sich wie ein Vorwurf
String wateredText(String last, String day) {
  if (last == day) return 'heute gegossen';
  final year = daysFrom(last, day) > 300 ? ' ${last.substring(0, 4)}' : '';
  return 'zuletzt gegossen am ${dayAndMonth(last)}$year';
}

String moreText(int more) => more >= 10 ? 'und weitere' : 'und $more weitere';

const _der = {
  'Monstera',
  'Efeutute',
  'Grünlilie',
  'Glücksfeder',
  'Calathea',
  'Pilea',
  'Orchidee',
  'Aloe vera',
  'Yucca',
};
const _dem = {
  'Einblatt',
  'Bogenhanf',
  'Philodendron',
  'Drachenbaum',
  'Gummibaum',
  'Kaktus',
  'Geldbaum',
  'Efeu',
  'Basilikum',
};

// dritter Fall: „der Monstera“, „dem Efeu“, „„Fensterpflanze““
String _dative(String name) => switch (name) {
  _ when _der.contains(name) => 'der $name',
  _ when _dem.contains(name) => 'dem $name',
  _ => '„$name“',
};

// was heute zu fühlen ist, name nur bei genau einer
typedef PlantAsk = ({int count, String? name});

extension PlantAskText on PlantAsk {
  String get text => switch (name) {
    final name? => 'Fühl mal bei ${_dative(name)}, ob die Erde trocken ist.',
    null => '$count Pflanzen könnten Wasser brauchen.',
  };
}

PlantAsk? _askOf(List<Plant> plants, List<PlantEvent> log, String day) {
  final feel = plantsToFeel(
    plants: [for (final p in plants) plantFact(p)],
    log: [for (final e in log) plantMark(e)],
    today: day,
  );
  return askFrom(feel, {for (final p in plants) p.id: p});
}

// Kandidat für „Heute“, null heißt keine Zeile
Future<PlantAsk?> plantAsk(AppDb db, String day) async {
  if (!(await db.prefs()).plantsOn || (await db.dismissedHints(day)).contains(plantRowKey)) return null;
  return _askOf(await db.livePlants(), await db.plantEvents(), day);
}

// Kachel unter „Mehr“
Future<({String text, bool due})> plantsStatus(AppDb db, String day) async {
  if (!(await db.prefs()).plantsOn) return (text: 'Aus', due: false);
  final plants = await db.livePlants();
  if (plants.isEmpty) return (text: plantsLine(plants, null), due: false);
  final ask = _askOf(plants, await db.plantEvents(), day);
  final quiet = (await db.dismissedHints(day)).contains(plantRowKey);
  return (text: plantsLine(plants, ask), due: ask != null && !quiet);
}

String plantsLine(List<Plant> plants, PlantAsk? ask) => switch (ask) {
  _ when plants.isEmpty => 'Noch keine',
  null => 'Alle versorgt',
  (count: _, name: final name?) => 'Mal nach ${_dative(name)} schauen',
  _ => 'Mal bei den Pflanzen fühlen',
};

PlantAsk? askFrom(ToFeel feel, Map<String, Plant> plants) => switch (feel.shown.length + feel.more) {
  0 => null,
  1 => (count: 1, name: plants[feel.shown.single]!.name),
  final n => (count: n, name: null),
};
