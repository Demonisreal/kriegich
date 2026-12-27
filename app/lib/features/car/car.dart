import '../../data/car.dart';
import '../../data/car_tables.dart';
import '../../data/db.dart';
import '../../src/rust/api/car.dart';
import '../money/amounts.dart';

const carHeading = 'Auto';
const carOff =
    'Aus heißt: keine Zeile zum Auto in Heute und keine Meldung zum TÜV. Deine Einträge bleiben gespeichert.';

const fuelNames = {CarFuel.e5: 'Super', CarFuel.e10: 'E10', CarFuel.diesel: 'Diesel', CarFuel.lpg: 'Autogas'};
const entryNames = {
  CarEntry.fuel: 'Getankt',
  CarEntry.repair: 'Werkstatt',
  CarEntry.service: 'Service',
  CarEntry.inspection: 'TÜV',
  CarEntry.tires: 'Reifen',
  CarEntry.wash: 'Waschen',
  CarEntry.other: 'Anderes',
};
const jobIdeas = ['Bremsen', 'Batterie', 'Ölwechsel', 'Scheibenwischer', 'Reifenwechsel'];
const carNames = ['Golf', 'Polo', 'Corsa', 'Fiesta', 'Fabia', 'Yaris'];

const kmUnclear = 'Den Kilometerstand verstehe ich nicht ganz. Tipp ihn so: 42.400.';

// ein Punkt trennt nur Tausender, 42.5 ist kein Kilometerstand
int? parseKm(String typed) => RegExp(r'^(\d{1,7}|\d{1,3}(\.\d{3}){1,2})$').hasMatch(typed.trim())
    ? int.parse(typed.replaceAll('.', '').trim())
    : null;

// Liter in Milliliter oder Euro je Liter in Zehntelcent, beides hat drei Stellen
int? parseMilli(String typed) {
  final found = RegExp(r'^(\d{1,3})(?:[.,](\d{1,3}))?$').firstMatch(typed.trim());
  if (found == null) return null;
  return int.parse(found[1]!) * 1000 + int.parse((found[2] ?? '').padRight(3, '0'));
}

String priceText(int milli) => '${milli ~/ 1000},${'${milli % 1000}'.padLeft(3, '0')}';

String liters(int ml) => amountOf((ml + 5) ~/ 10);

String kmText(int km) => '${thousands(km)}\u00a0km';

String perHundred(int tenths) => '${tenths ~/ 10},${tenths % 10}';

String _month(String day) => day.split('\u00a0').last;

// das Jahr nur, wenn der Monat sonst auch ein anderer sein könnte
String monthOf(String day, String today) => _month(nearDay(day, today));

String fullMonth(String day) => _month(fullDay(day));

String roughly(String day, String today) {
  final part = switch (int.parse(day.substring(8))) {
    <= 10 => 'Anfang',
    <= 20 => 'Mitte',
    _ => 'Ende',
  };
  return '$part ${monthOf(day, today)}';
}

String plaqueText(CarInspection plaque) =>
    plaque.over ? 'galt bis ${fullMonth(plaque.last)}' : 'bis Ende ${fullMonth(plaque.last)}';

String tiresText(CarRow car) => switch (car) {
  CarRow(seasonTires: false) => 'Ganzjahresreifen',
  CarRow(winterOn: true) => 'Winterreifen sind drauf',
  CarRow(winterOn: false) => 'Sommerreifen sind drauf',
  _ => 'Sommer und Winter',
};

String tiresAsk(CarTires tires) => tires == CarTires.winter
    ? 'Die Nächte werden kalt. Sind die Winterreifen drauf?'
    : 'Es wird wärmer. Sind die Sommerreifen drauf?';

String entryTitle(CarLogRow entry) => switch (entry) {
  CarLogRow(kind: CarEntry.fuel, :final ml?) => 'Getankt, ${liters(ml)}\u00a0l',
  CarLogRow(kind: CarEntry.other, :final what) when what.isNotEmpty => what,
  CarLogRow(:final kind, :final what) when what.isNotEmpty => '${entryNames[kind]}, $what',
  CarLogRow(:final kind) => entryNames[kind]!,
};

String entrySpoken(CarLogRow entry, String today) => [
  if (entry case CarLogRow(kind: CarEntry.fuel, :final ml?)) 'Getankt, ${liters(ml)} Liter' else entryTitle(entry),
  if (entry.cents case final cents?) spokenEuros(cents),
  nearDay(entry.day, today),
  if (entry.km case final km?) '${thousands(km)} Kilometer',
].join(', ');

bool blank(CarPage page) => page.log.isEmpty && page.items.isEmpty && !_known(page.car);

// die Zeile gibt es schon mit dem ersten Eintrag, auch wenn darin noch nichts steht
bool _known(CarRow? car) =>
    car != null &&
    (car.title.isNotEmpty ||
        car.fuel != null ||
        car.inspection != null ||
        car.serviceDay != null ||
        car.serviceKm != null ||
        car.seasonTires != null);

// Stand der Kachel, ohne Betrag; hervorgehoben nur, solange „Heute“ nach dem TÜV fragt
Future<({String text, bool due})> carStatus(AppDb db, {required DateTime now}) async {
  final page = await db.carPage(now);
  if (!page.prefs.carOn) return (text: 'Aus', due: false);
  if (blank(page)) return (text: 'Noch nichts eingetragen', due: false);
  final due = await db.nextCarAsk(now) != null;
  return switch (page.inspection) {
    CarInspection(:final over, :final last) when due || !over => (
      text: 'TÜV ${over ? 'galt ' : ''}bis ${monthOf(last, page.day)}',
      due: due,
    ),
    _ => (text: 'Alles ruhig', due: false),
  };
}
