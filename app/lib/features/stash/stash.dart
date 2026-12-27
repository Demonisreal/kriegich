import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/stash.dart';
import '../../src/rust/api/food.dart' show Macros;
import '../../src/rust/api/stash.dart' show Shelf;
import '../../theme.dart';
import '../food/food.dart' show portions;
import '../money/money.dart' show Done;
import '../purchases/purchases.dart' show boughtText, showUndo;
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show dayAndMonth;

const stashHeading = 'Vorrat';
const stashOff = 'Aus heißt: kein „einfrieren“ bei Resten, nichts davon in Heute. Was drinsteht, bleibt gespeichert.';
const stashEmpty =
    'Hier steht, was für schlechte Tage bereitliegt. Beim nächsten Kochen kannst du eine Portion in den Vorrat legen.';
const stashBought = 'Gekauft: Es steht hier, bis du „Leer“ antippst. Kaufst du es neu, ist es wieder da.';
const stashGroups = {StashKind.food: 'Zum Essen', StashKind.thing: 'Sonst griffbereit'};

const maxPortions = 20;

// wohin es meistens kommt
const stashFood = {
  'Suppe': StashPlace.freezer,
  'Eintopf': StashPlace.freezer,
  'Nudelsoße': StashPlace.freezer,
  'Reis': StashPlace.freezer,
  'Brot in Scheiben': StashPlace.freezer,
  'Tiefkühlpizza': StashPlace.freezer,
  'Tiefkühlgemüse': StashPlace.freezer,
  'Müsliriegel': StashPlace.pantry,
  'Nüsse': StashPlace.pantry,
  'Haltbare Milch': StashPlace.pantry,
  'Zwieback': StashPlace.pantry,
  'Dosensuppe': StashPlace.pantry,
};
const stashThings = [
  'Wasser am Bett',
  'Taschentücher',
  'Feuchttücher',
  'Ladekabel',
  'Kopfhörer',
  'Kuscheldecke',
  'Wärmflasche',
  'Frisches Handtuch',
  'Frische Bettwäsche',
];
const stashPlaces = {
  StashPlace.freezer: 'Gefrierfach',
  StashPlace.fridge: 'Kühlschrank',
  StashPlace.pantry: 'Vorratsschrank',
  StashPlace.bedside: 'Nachttisch',
  StashPlace.bag: 'Tasche',
};

Shelf shelfOf(StashPlace place) => switch (place) {
  StashPlace.freezer => Shelf.freezer,
  StashPlace.pantry => Shelf.pantry,
  _ => Shelf.other,
};

String countText(StashKind kind, int n) => kind == StashKind.food ? portions(n.toDouble()) : '$n Stück';

String stashTitle(Stashed s) => [
  s.item.name,
  if (!s.bought && (s.item.kind == StashKind.food || s.item.left > 1)) countText(s.item.kind, s.item.left),
].join(', ');

const _stashIn = {
  StashPlace.freezer: 'im Gefrierfach',
  StashPlace.fridge: 'im Kühlschrank',
  StashPlace.pantry: 'im Vorratsschrank',
  StashPlace.bedside: 'im Nachttisch',
  StashPlace.bag: 'in der Tasche',
};

// „noch 3 im Gefrierfach“
String stashWhere(Stashed s) => [
  'noch ${s.item.left}',
  _stashIn[s.item.place] ?? (s.item.placeName.isEmpty ? 'im Vorrat' : '(${s.item.placeName})'),
].join(' ');

String stashMeta(Stashed s, String today) => [
  if (stashPlaces[s.item.place] ?? s.item.placeName case final place when place.isNotEmpty) place,
  s.bought ? boughtText(s.since, today) : _since(s.since, today),
].join(', ');

String _since(String day, String today) => switch (daysFrom(day, today)) {
  <= 0 => 'seit heute',
  1 => 'seit gestern',
  _ => ['seit ${dayAndMonth(day)}', if (day.substring(0, 4) != today.substring(0, 4)) day.substring(0, 4)].join(' '),
};

// „Chili im Gefrierfach, seit 12. Dezember“
String stashSpot(Stashed s, String today) => [
  [s.item.name, ?_stashIn[s.item.place]].join(' '),
  s.bought ? boughtText(s.since, today) : _since(s.since, today),
].join(', ');

// nur aus dem Topf; roher Lachs bekommt vom gleichnamigen Gericht auch eine dishId
bool isCooked(StashItem item) => item.potId != null;

// die Zeile auf „Heute“, nur für Gefrierfach und Vorratsschrank
String stashRowText(StashItem item) => item.place == StashPlace.freezer
    ? ['Im Gefrierfach: ${item.name}.', if (isCooked(item)) 'Nur warm machen.'].join(' ')
    : 'Im Vorratsschrank: ${item.name}.';

String leftText(String name, StashKind kind, int left) => switch (left) {
  0 => 'Nicht mehr im Vorrat: $name',
  _ => 'Noch ${countText(kind, left)}: $name',
};

// Stand der Kachel
Future<String> stashStatus(AppDb db) async => (await db.prefs()).stashOn ? stashStand(await db.stashed()) : 'Aus';

String stashStand(List<Stashed> all) {
  final eat = [
    for (final s in all)
      if (s.item.kind == StashKind.food && !s.bought) s.item.left,
  ].fold(0, (sum, left) => sum + left);
  if (eat > 0) return portions(eat.toDouble());
  return switch (all.length) {
    0 => 'Noch leer',
    1 => '1 Sache',
    final n => '$n Sachen',
  };
}

Future<Done> eat(
  AppDb db,
  StashItem item, {
  String? day,
  double share = 1,
  int? liked,
  int? kcal,
  Macros macros = const Macros(),
  String? dishId,
}) async {
  final (:left, :undo) = await db.eatStashed(
    item.id,
    day: day,
    share: share,
    liked: liked,
    kcal: kcal,
    macros: macros,
    dishId: dishId,
  );
  return (
    text: ['Eingetragen: ${item.name}', if ((left ?? 0) > 0) 'noch ${countText(item.kind, left!)}'].join(', '),
    undo: undo,
  );
}

// „Nehme ich“ auf „Heute“ und „Davon gegessen“ beim Gericht, context ist der der Seite
Future<void> eatReady(BuildContext context, AppDb db, StashItem item, {String? dishId}) async {
  try {
    final done = await eat(db, item, dishId: dishId);
    if (context.mounted) showUndo(context, done);
  } catch (e) {
    logCause('Vorrat nicht eingetragen', e);
    if (context.mounted) snack(context, notSaved);
  }
}
