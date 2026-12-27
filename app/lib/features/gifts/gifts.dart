import '../../data/db.dart';
import '../../data/gifts.dart';
import '../../src/rust/api/gifts.dart';
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart';

const giftsHeading = 'Geschenke';
const giftsOff = 'Aus heißt: kein Hinweis auf Geburtstage in Heute. Deine Einträge bleiben gespeichert.';

const giftPeople = [
  'Mama',
  'Papa',
  'Schwester',
  'Bruder',
  'Oma',
  'Opa',
  'Partnerin',
  'Partner',
  'Beste Freundin',
  'Bester Freund',
];
const giftIdeas = [
  'Buch',
  'Blumen',
  'Gutschein',
  'Schokolade',
  'Kerze',
  'Tee oder Kaffee',
  'Tasse',
  'Spiel',
  'Pflanze',
  'Selbst gebacken',
  'Gemeinsam essen gehen',
  'Kino zu zweit',
  'Foto im Rahmen',
  'Warme Socken',
  'Konzertkarten',
  'Zeit zusammen',
];
const ownWishes = [
  'Buch',
  'Spiel',
  'Kopfhörer',
  'Pullover',
  'Gutschein',
  'Konzertkarten',
  'Etwas für die Küche',
  'Ein Ausflug',
];

typedef GiftStand = ({
  String day,
  bool on,
  List<GiftPerson> people,
  List<Gift> gifts,
  List<GiftCard> cards,
  GiftHint? hint,
});

Future<GiftStand> loadGifts(AppDb db) => db.transaction(() async {
  final day = await db.today();
  final people = await db.liveGiftPeople();
  final gifts = await db.liveGifts();
  final persons = [for (final p in people) personFact(p)];
  final facts = [for (final g in gifts) giftFact(g)];
  return (
    day: day,
    on: (await db.prefs()).giftsOn,
    people: people,
    gifts: gifts,
    cards: giftCards(people: persons, gifts: facts, today: day),
    hint: giftHint(people: persons, gifts: facts, today: day),
  );
});

String euros(int cents) => switch (cents % 100) {
  0 => '${cents ~/ 100}\u00a0€',
  final rest => '${cents ~/ 100},${'$rest'.padLeft(2, '0')}\u00a0€',
};

String _away(String day, String today) => switch (daysFrom(today, day)) {
  0 => 'heute',
  1 => 'morgen',
  final n => 'in $n Tagen',
};

String? _birthday(GiftPerson p) => switch ((p.birthDay, p.birthMonth)) {
  (final day?, final month?) => '$day.\u00a0${monthNames[month - 1]}',
  _ => null,
};

String dateLine(GiftPerson p, GiftFeast? next, String today) {
  final birthday = _birthday(p);
  if (next == null) return 'Geburtstag noch nicht eingetragen';
  final when = _away(next.day, today);
  if (next.occasion == GiftDay.christmas) {
    return ['Weihnachten, $when', if (birthday != null) 'Geburtstag am $birthday'].join(' · ');
  }
  final age = p.birthYear == null ? 0 : int.parse(next.day.substring(0, 4)) - p.birthYear!;
  return ['$birthday', when, if (age > 0) 'wird $age'].join(', ');
}

// ab drei nur die Zahl, sonst wird aus der Zeile eine Liste
String _names(List<String> names) => names.length > 2 ? '${names.length} Leute' : names.join(' und ');

List<String> _namesOf(GiftStand stand, List<String> ids) => [
  for (final p in stand.people)
    if (ids.contains(p.id)) p.name,
];

String _feastText(GiftStand stand, List<String> ids, GiftDay occasion, String day) {
  final when = _away(day, stand.day);
  if (occasion == GiftDay.christmas) return 'Weihnachten ist $when';
  final date = daysFrom(stand.day, day) < 2 ? when : 'am ${dayAndMonth(day)}';
  return '${_names(_namesOf(stand, ids))} ${ids.length == 1 ? 'hat' : 'haben'} $date Geburtstag';
}

({String text, bool due}) giftsState(GiftStand stand) {
  if (!stand.on) return (text: 'Aus', due: false);
  if (stand.hint case final hint?) {
    return (text: _feastText(stand, hint.personIds, hint.occasion, hint.day), due: true);
  }
  if (stand.people.isEmpty) return (text: 'Noch niemand eingetragen', due: false);
  if (stand.cards.first.next case final next?) {
    final ids = [
      for (final c in stand.cards)
        if (c.next == next) c.personId,
    ];
    return (text: _feastText(stand, ids, next.occasion, next.day), due: false);
  }
  return (text: stand.people.length == 1 ? '1 Person' : '${stand.people.length} Personen', due: false);
}

Future<({String text, bool due})> giftsStatus(AppDb db) async => giftsState(await loadGifts(db));

// until ist der Tag des Anlasses, so lange ruht der Hinweis nach „Nein danke“
typedef GiftAsk = ({String text, List<String> people, String until});

GiftAsk? askOf(GiftStand stand) {
  final hint = stand.hint;
  if (!stand.on || hint == null) return null;
  final feast = _feastText(stand, hint.personIds, hint.occasion, hint.day);
  final rest = switch (hint.ideas) {
    _ when hint.occasion == GiftDay.christmas => 'Für ${_names(_namesOf(stand, hint.personIds))} fehlt noch etwas.',
    0 => 'Magst du etwas überlegen?',
    1 => 'Du hast eine Idee.',
    final n => 'Du hast $n Ideen.',
  };
  return (text: '$feast. $rest', people: hint.personIds, until: hint.day);
}

Future<GiftAsk?> giftAsk(AppDb db) async => askOf(await loadGifts(db));

typedef Birthday = ({int month, int day, int? year});

final _typedDay = RegExp(r'^(\d{1,2})[\s./-]+(\d{1,2}|[a-zä]{3,})(?:[\s./-]+(\d{4}|\d{2}))?[\s./-]*$');

// „1.5.“, „1. Mai“ oder „1.5.1980“; null, wenn es den Tag nicht gibt
Birthday? birthdayOf(String typed, String today) {
  final parts = _typedDay.firstMatch(typed.trim().toLowerCase());
  if (parts == null) return null;
  final day = int.parse(parts[1]!);
  final month = int.tryParse(parts[2]!) ?? monthNames.indexWhere((m) => m.toLowerCase().startsWith(parts[2]!)) + 1;
  if (nextBirthday(month: month, day: day, today: today) == null) return null;
  final thisYear = int.parse(today.substring(0, 4));
  final year = switch (parts[3]) {
    null => null,
    // „80“ ist 1980, „20“ ist 2020
    final short when short.length == 2 => int.parse(short) + (int.parse(short) > thisYear % 100 ? 1900 : 2000),
    final whole => int.parse(whole),
  };
  if (year != null && (year < 1900 || year > thisYear)) return null;
  return (month: month, day: day, year: year);
}

// Preise und alles zu anderen bleiben hier
String wishText(List<Gift> gifts) => [
  'Meine Wünsche:',
  for (final g in gifts)
    if (g.personId == null) [g.what, if (g.note.isNotEmpty) g.note].join(', '),
].join('\n');
