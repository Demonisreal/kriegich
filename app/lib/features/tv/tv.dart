import 'dart:math' show min;

import '../../data/db.dart';
import '../../src/rust/api/evening.dart';
import '../../src/rust/api/shelf.dart';
import '../../src/rust/api/suggest.dart';
import '../../tv/jellyfin.dart';
import '../../tv/seerr.dart';
import '../../tv/suggest.dart';
import '../../tv/tv_store.dart';
import '../../tv/tv_title.dart';

const tvHeading = 'Heute Abend';
const shelfHeading = 'Filmregal';
const suggestHeading = 'Passt zu dir';
const tvOff = 'Aus heißt: keine Vorschläge aus Jellyfin und kein Filmregal. Was du gesehen hast, bleibt gespeichert.';
const shelfOff = 'Aus heißt: kein Filmregal und nichts für „Heute Abend“. Was du gesehen hast, bleibt gespeichert.';

// null heißt ohne Obergrenze; die Zeiten der Reihe nach, „Mehr Zeit“ geht eins weiter
const tvTimes = <(int?, String)>[
  (20, '20\u00a0Min'),
  (45, '45\u00a0Min'),
  (90, '90\u00a0Min'),
  (null, '2\u00a0Std oder mehr'),
];

const tvMoods = {
  TvMood.any: 'Egal',
  TvMood.light: 'Leicht',
  TvMood.funny: 'Zum Lachen',
  TvMood.tense: 'Spannend',
  TvMood.familiar: 'Vertraut',
  TvMood.new_: 'Neues',
};

String tvFault(TvHitch hitch) => switch (hitch) {
  TvHitch.unreachable => 'Ich erreiche Jellyfin gerade nicht. Bist du im richtigen Netz?',
  TvHitch.signedOut => 'Bitte verbinde Jellyfin noch einmal.',
  TvHitch.unencrypted => 'Diese Adresse ist nicht verschlüsselt. Damit verbinde ich mich nicht.',
  TvHitch.homeOnly => 'Der Server lässt nur dein WLAN zu Hause oder das eingeschaltete VPN durch.',
  TvHitch.quickOff => 'Quick Connect ist in Jellyfin ausgeschaltet. Mit Passwort geht es auch.',
  TvHitch.codeExpired => 'Die Zahl ist abgelaufen.',
  TvHitch.wrongLogin => 'Name oder Passwort stimmt nicht.',
  TvHitch.locked => 'Jellyfin lässt dieses Konto gerade nicht hinein.',
  TvHitch.noTv => 'Ich finde keinen Fernseher. Öffne dort Jellyfin.',
  TvHitch.refused => 'Dort lässt sich das nicht starten.',
  TvHitch.gone => 'Das ist nicht mehr in Jellyfin.',
  TvHitch.listed => 'Das steht schon auf der Liste.',
  TvHitch.unsure => 'Ich weiß nicht, ob der Wunsch angekommen ist.',
};

String seerrFault(TvHitch hitch) => switch (hitch) {
  TvHitch.unreachable => 'Ich erreiche Seerr gerade nicht. Bist du im richtigen Netz?',
  TvHitch.signedOut => 'Bitte verbinde Seerr noch einmal.',
  TvHitch.quickOff => 'Quick Connect geht über Seerr gerade nicht. Versuch es mit Passwort.',
  TvHitch.locked => 'Seerr lässt dieses Konto gerade nicht hinein.',
  TvHitch.refused => 'Seerr nimmt den Wunsch gerade nicht an.',
  _ => tvFault(hitch),
};

String wishWord(WishState state) => switch (state) {
  WishState.asked => 'Angefragt',
  WishState.coming => 'Wird geholt',
  WishState.partly => 'Zum Teil da',
  WishState.there => 'Ist da',
  WishState.declined => 'Nicht angenommen',
  WishState.failed => 'Seerr kommt damit nicht weiter',
  WishState.gone => 'Nicht mehr da',
};

// „Wird geholt, etwa 4 von 11 GB geladen“
String wishLine(Wished wished) => [
  wishWord(wished.state),
  if (wished case Wished(state: WishState.coming || WishState.partly, :final load?)) _loadWord(load),
].join(', ');

String _loadWord(WishLoad load) {
  final whole = (load.size / 1e9).round();
  if (whole == 0) return 'unter 1\u00a0GB';
  final done = min(whole, (load.size - load.left) ~/ 1e9);
  return done <= 0 ? 'etwa $whole\u00a0GB' : 'etwa $done von $whole\u00a0GB geladen';
}

// für die Kacheln unter „Mehr“, sie fragen Jellyfin nicht
Future<String> tvStatus(AppDb db) => _status(db, 'Was läuft');

Future<String> shelfStatus(AppDb db) => _status(db, 'Was alles da ist');

Future<String> _status(AppDb db, String connected) async {
  if (!(await db.prefs()).tvOn) return 'Aus';
  return await readTvAccess() == null ? 'Nicht verbunden' : connected;
}

String offerLine(TvItem item, TvOffer offer) => [
  if (item.series != null) item.episode == null ? item.title : 'Folge ${item.episode}',
  offer.source == TvSource.resume ? 'noch ${offer.left}\u00a0Min' : '${offer.left}\u00a0Min',
].join(' · ');

String kindWord(ShelfTitle title) => title.series ? 'Serie' : 'Film';

String progressWord(ShelfTitle title) => switch (shelfProgress(title: title)) {
  ShelfProgress.unseen => 'Noch nicht gesehen',
  ShelfProgress.started => 'Angefangen',
  ShelfProgress.seen => 'Gesehen',
};

// „Film · 2010 · 1 Std 30 Min · FSK 12“
String titleLine(TvTitle title) => [
  kindWord(title.facts),
  if (title.facts.year case final year?) '$year',
  if (title.facts.minutes case final minutes?) title.facts.series ? '${_length(minutes)} je Folge' : _length(minutes),
  if (title.age?.trim() case final age? when age.isNotEmpty) _ageWord(age),
].join(' · ');

// dieselbe Zeile für einen Titel, der noch nicht da ist
String findLine(Find find) => [
  find.id.series ? 'Serie' : 'Film',
  find.film.released.substring(0, 4),
  if (find.minutes case final minutes?) find.id.series ? '${_length(minutes)} je Folge' : _length(minutes),
  if (find.film.age case final age?) 'FSK\u00a0$age',
].join(' · ');

String reasonWord(FilmPick pick) => switch (pick.reason) {
  FilmReason.collection => 'Gehört zur selben Reihe wie „${pick.name}“. Den hast du da.',
  FilmReason.liked => 'Weil du „${pick.name}“ gern mochtest.',
  FilmReason.seen when pick.second != null => 'Weil du „${pick.name}“ und „${pick.second}“ gesehen hast.',
  FilmReason.seen => 'Weil du „${pick.name}“ gesehen hast.',
  FilmReason.started => 'Weil du „${pick.name}“ angefangen hast.',
  FilmReason.owned => 'Weil du „${pick.name}“ da hast.',
  FilmReason.genre => 'Weil du viel ${pick.name} hast.',
  FilmReason.popular => 'Gerade bei vielen beliebt.',
};

// null heißt: dafür ist zu wenig bekannt
String? needWord(Find find, FindDay day) {
  final space = find.id.series ? day.space?.series : day.space?.movies;
  final episodes = find.id.series ? find.episodes : 1;
  if (space == null || find.minutes == null || episodes == null) return null;
  final need = filmSpace(samples: space.samples, minutes: find.minutes! * episodes, free: space.free);
  if (need == null) return null;
  final gb = need.gb == 0 ? 'unter 1\u00a0GB' : 'etwa ${need.gb}\u00a0GB';
  return [
    find.id.series ? 'Staffel\u00a01 braucht $gb.' : 'Braucht $gb.',
    ?switch (need.leftGb) {
      null => null,
      0 => 'So viel ist nicht mehr frei.',
      final left => 'Danach sind noch etwa $left\u00a0GB frei.',
    },
  ].join(' ');
}

String? freeWord(FindDay day) {
  String? gb(TvSpace? space) => space?.free == null ? null : '${(space!.free! / 1e9).round()}\u00a0GB';
  return switch ((gb(day.space?.movies), gb(day.space?.series))) {
    (null, null) => null,
    (final movies?, final series) when movies == series => 'Auf dem Server sind noch etwa $movies frei.',
    (final movies?, final series?) => 'Auf dem Server sind für Filme noch etwa $movies frei, für Serien $series.',
    (final movies?, null) => 'Auf dem Server sind für Filme noch etwa $movies frei.',
    (null, final series?) => 'Auf dem Server sind für Serien noch etwa $series frei.',
  };
}

String _length(int minutes) => [
  if (minutes >= 60) '${minutes ~/ 60}\u00a0Std',
  if (minutes < 60 || minutes % 60 > 0) '${minutes % 60}\u00a0Min',
].join(' ');

// Jellyfin schreibt „FSK-12“ oder „DE-12“, andere Länder bleiben, wie sie sind
String _ageWord(String age) => switch (RegExp(r'^(?:FSK|DE)[-\s]*(\d+)$', caseSensitive: false).firstMatch(age)) {
  final german? => 'FSK\u00a0${german[1]}',
  null => age,
};
