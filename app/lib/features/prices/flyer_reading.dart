import '../../src/rust/api/flyer.dart' as rust;
import '../../src/rust/api/flyer.dart' show FlyerDays, flyerDays;
import '../../src/rust/api/receipt.dart' show shopKey;
import '../../sync/api.dart' show DayMonth, FlyerPage, FlyerRead;
import '../money/amounts.dart' show nearDay;
import '../today/today.dart' show dayAndMonth, daysBefore, weekdayOf;

// so viele nimmt die Fotoauswahl, siehe PhotoPick.kt
const flyerImagesMost = 12;
// mehr Anfragen gehen je Auswahl nicht raus
const flyerAsksMost = 4;
// mehr nimmt der Server je Anfrage nicht an
const _piecesMost = 3;
// länger gilt kein Prospekt, dieselbe Grenze steht in flyer.rs
const _longest = 42;

// Bild und Zahl seiner Stücke; die Stücke eines Bilds bleiben zusammen, die größten zuerst passt am meisten hinein
List<List<int>> batched(Map<int, int> pieces) {
  final asks = <List<int>>[];
  int filled(List<int> ask) => ask.fold(0, (sum, image) => sum + pieces[image]!);
  for (var size = _piecesMost; size > 0; size--) {
    for (final image in pieces.keys.where((image) => pieces[image] == size)) {
      final room = asks.where((ask) => filled(ask) + size <= _piecesMost).firstOrNull;
      room == null ? asks.add([image]) : room.add(image);
    }
  }
  for (final ask in asks) {
    ask.sort();
  }
  return asks..sort((a, b) => a.first.compareTo(b.first));
}

bool twoFlyers(Iterable<FlyerPage> pages) {
  final shops = {for (final p in pages) shopKey(shop: p.shop ?? '')}..remove('');
  final first = {
    for (final p in pages)
      if (p.from case final d?) (d.day, d.month),
  };
  final last = {
    for (final p in pages)
      if (p.until case final d?) (d.day, d.month),
  };
  return shops.any((shop) => !shops.every((other) => _sameShop(shop, other))) || first.length > 1 || last.length > 1;
}

// auf der einen Seite steht „Edeka“, auf der nächsten „Edeka Center“
bool _sameShop(String a, String b) => '$a '.startsWith('$b ') || '$b '.startsWith('$a ');

rust.DayMonth? _day(Iterable<DayMonth?> printed) => switch (printed.nonNulls.firstOrNull) {
  null => null,
  final d => rust.DayMonth(day: d.day, month: d.month),
};

// null, wenn der letzte Tag fehlt oder nicht passen kann
FlyerDays? readDays(Iterable<FlyerPage> pages, String today) =>
    flyerDays(from: _day(pages.map((p) => p.from)), until: _day(pages.map((p) => p.until)), today: today);

String? firstDay(Iterable<FlyerPage> pages, String today) => switch (_day(pages.map((p) => p.from))) {
  null => null,
  final first => flyerDays(from: first, until: first, today: today)?.from,
};

// der Server nennt ein Bild auch mehrmals, einmal unlesbar reicht
List<int> unreadable(Iterable<FlyerPage> pages) => {
  for (final p in pages)
    if (!p.readable) p.image,
}.toList()..sort();

String partsText(List<int> parts) => switch (parts) {
  [final one] => 'Teil $one',
  _ => 'Teil ${parts.take(parts.length - 1).join(', ')} und ${parts.last}',
};

String failedText(int part) => 'Teil $part hat nicht geklappt.';

String missingText(List<int> parts) => '${partsText(parts)} ${parts.length == 1 ? 'fehlt' : 'fehlen'} noch.';

String readingText(int part, int of) => ['Ich lese die Angebote.', if (of > 1) 'Teil $part von $of.'].join(' ');

String _long(String day) => '${weekdayOf(day)}, ${dayAndMonth(day)}';

String validText(FlyerDays days) => days.from == days.until
    ? 'Gilt nur am ${_long(days.from)}.'
    : 'Gilt von ${_long(days.from)}, bis ${_long(days.until)}.';

String overText(FlyerDays days, String today) => 'Dieser Prospekt galt bis ${nearDay(days.until, today)}.';

// der nächste Samstag und der danach, ab heute oder ab dem ersten Tag des Prospekts
(String, String) saturdays(String from) {
  final next = daysBefore(from, -((DateTime.saturday - DateTime.parse(from).weekday) % 7));
  return (next, daysBefore(next, -7));
}

// null, wenn die Tage passen
String? wrongDays(FlyerDays days) => switch (days) {
  _ when days.until.compareTo(days.from) < 0 => 'Der letzte Tag liegt vor dem ersten.',
  _ when daysBefore(days.until, _longest).compareTo(days.from) > 0 => 'Das sind mehr als sechs Wochen.',
  _ => null,
};

// die beiden Fassungen kommen aus dem Server und aus der Brücke
rust.FlyerRead printedOffer(FlyerRead read) => rust.FlyerRead(
  image: read.image,
  raw: read.raw,
  brand: read.brand,
  name: read.name,
  also: read.also,
  cents: read.cents,
  cardCents: read.cardCents,
  startsAt: read.startsAt,
  forPacks: read.forPacks,
  minPacks: read.minPacks,
  per: rust.FlyerPer.values.byName(read.per.name),
  count: read.count,
  size: read.size,
  unit: _same(rust.FlyerUnit.values, read.unit),
  baseCents: read.baseCents,
  basePer: _same(rust.FlyerBase.values, read.basePer),
  wasCents: read.wasCents,
  sure: read.sure,
  from: _day([read.from]),
  until: _day([read.until]),
  fromWeekday: _same(rust.FlyerWeekday.values, read.fromWeekday),
);

T? _same<T extends Enum>(List<T> all, Enum? printed) => printed == null ? null : all.byName(printed.name);
