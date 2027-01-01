import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../src/rust/api/sky.dart';
import '../../weather/weather.dart';
import '../today/today.dart' show weekdayOf;
import '../trips/trips.dart' show clockOf;

const skyHeading = 'Himmel';
const skyTitle = 'Himmel heute Nacht';
const skyOff = 'Aus heißt: keine Seite „Himmel“ und keine Zeile auf „Heute“. Dein Ort bleibt beim Wetter gespeichert.';
const skyRowKey = 'sky-row';

const noPlace =
    'Ohne Ort rechne ich mit der Mitte von Deutschland. Die Zeiten können eine Dreiviertelstunde danebenliegen.';
const needsPlace = 'Für den Rest brauche ich einen ungefähren Ort.';
const farPlace = 'Dein Ort liegt weit weg von hier. Für den Rest brauche ich einen in der Nähe.';

// nach der NASA, bleibt Wort für Wort so und steht nie zugeklappt da
const eclipseSafety =
    'Schau die ganze Zeit nur durch eine geprüfte Sonnenfinsternis-Brille (ISO 12312-2) ohne Kratzer und Risse. '
    'Eine Sonnenbrille reicht nicht. Schau nie durch Kamera, Fernglas oder Fernrohr, auch nicht mit der Brille.';

const _noDark = 'Heute wird es nicht richtig dunkel.';
const _cloudy = 'Heute ist es wohl bewölkt.';
const _freeView = 'Dafür brauchst du freie Sicht.';

const _planets = {
  Wanderer.mercury: 'Merkur',
  Wanderer.venus: 'Venus',
  Wanderer.mars: 'Mars',
  Wanderer.jupiter: 'Jupiter',
  Wanderer.saturn: 'Saturn',
};

const _looks = {
  Wanderer.venus: 'Sie ist heller als jeder Stern.',
  Wanderer.mars: 'Er schimmert rötlich.',
  Wanderer.jupiter: 'Er ist heller als jeder Stern.',
  Wanderer.saturn: 'Er leuchtet ruhig und gelblich.',
};

const _figures = {
  SkyFigure.plough: ('Großer Wagen', 'Sieben helle Sterne, wie ein Topf mit Stiel.'),
  SkyFigure.cassiopeia: ('Kassiopeia', 'Fünf Sterne, wie ein großes W.'),
  SkyFigure.orion: ('Orion', 'Drei Sterne dicht in einer Reihe sind sein Gürtel.'),
  SkyFigure.vega: ('Wega', 'Der hellste Stern dort, bläulich weiß.'),
  SkyFigure.arcturus: ('Arktur', 'Ein heller Stern, leicht orange.'),
  SkyFigure.regulus: ('Regulus', 'Der hellste Stern im Löwen.'),
  SkyFigure.capella: ('Capella', 'Ein heller Stern, leicht gelblich.'),
  SkyFigure.sirius: ('Sirius', 'Der hellste Stern am Nachthimmel, er funkelt stark.'),
  SkyFigure.pegasus: ('Pegasus', 'Vier Sterne, wie ein großes Viereck.'),
};

const _meteors = {Meteors.perseids: 'Perseiden', Meteors.geminids: 'Geminiden'};

const _facings = {
  Facing.n: 'Norden',
  Facing.ne: 'Nordosten',
  Facing.e: 'Osten',
  Facing.se: 'Südosten',
  Facing.s: 'Süden',
  Facing.sw: 'Südwesten',
  Facing.w: 'Westen',
  Facing.nw: 'Nordwesten',
};

// ohne „Wetterfoto“ gehen keine Wolken mit, der Ort schon
SkyAsk skyAsk(Setting prefs, Weather? weather, DateTime now) {
  final clouds = weather?.clouds;
  return SkyAsk(
    nowMs: now.millisecondsSinceEpoch,
    timeZone: prefs.timeZone,
    dayStartMin: prefs.dayStartMin,
    lat: weather?.place?.lat,
    lon: weather?.place?.lon,
    clouds: clouds?.hours ?? const [],
    cloudsMs: clouds?.fetchedAt,
  );
}

// night fehlt ohne brauchbaren Ort, dann bleiben Mondform und Sternschnuppen
typedef SkyPage = ({
  bool on,
  DateTime now,
  String heading,
  Place? place,
  SkyNight? night,
  SunEclipse? sun,
  SkyMoon moon,
  Meteors? meteors,
});

Future<SkyPage> skyPage(AppDb db, Weather? weather, DateTime now) async {
  final prefs = await db.prefs();
  await weather?.ready;
  final ask = skyAsk(prefs, weather, now);
  return (
    on: prefs.skyOn,
    now: now,
    // nach Mitternacht gilt weiter dieselbe Nacht
    heading: now.hour * 60 + now.minute < prefs.dayStartMin ? 'Heute Nacht' : 'Heute Abend',
    place: weather?.place,
    night: skyNight(ask: ask),
    sun: skySunEclipse(ask: ask),
    moon: skyMoon(nowMs: ask.nowMs),
    meteors: skyShower(nowMs: ask.nowMs, timeZone: ask.timeZone, dayStartMin: ask.dayStartMin),
  );
}

Future<String> skyStatus(AppDb db, {Weather? weather, required DateTime now}) async {
  final prefs = await db.prefs();
  if (!prefs.skyOn) return 'Aus';
  await weather?.ready;
  return skyShort(skyNight(ask: skyAsk(prefs, weather, now)));
}

String skyShort(SkyNight? night) {
  if (night == null) return 'Mondphase';
  if (night.clouds == SkyClouds.overcast) return 'Wohl bewölkt';
  final names = _names(night, _clears).take(2);
  if (names.isNotEmpty) return names.join(' und ').replaceFirst('der ', '');
  return night.starsMs == null ? 'Bleibt hell' : 'Sterne';
}

// die seltene Zeile auf „Heute“, null an gewöhnlichen Abenden
String? skyRowText(SkyAsk ask) => switch (skyRow(ask: ask)) {
  null => null,
  SkyRow(:final planet?) => _nearText(planet),
  SkyRow(:final meteors?) => showerText(meteors),
  _ => _eclipseText(skyNight(ask: ask)!.eclipse!, ask.nowMs),
};

String skyLead(SkyNight night, DateTime now) {
  if (night.clouds == SkyClouds.overcast) return _cloudy;
  if (night.eclipse case final eclipse?) return _eclipseText(eclipse, now.millisecondsSinceEpoch);
  if (night.shower case SkyShower(brightMoon: false, :final meteors)) return showerText(meteors);
  if (night.nearMoon case final near?) return _nearText(near.planet);
  final clear = _names(night, _clears);
  if (clear.isNotEmpty) return 'Zu sehen ${clear.length == 1 ? 'ist' : 'sind'} ${_list(clear)}.';
  final low = _names(night, (_) => true);
  if (low.isNotEmpty) return 'Tief am Horizont ${_stand(low)} ${_list(low)}. $_freeView';
  return night.starsMs == null ? _noDark : 'Heute sind es einfach die Sterne.';
}

// was unter dem ersten Satz steht
List<String> skyNotes(SkyNight night, DateTime now) {
  if (night.clouds == SkyClouds.overcast) {
    final above = _names(night, _clears);
    return [if (above.isNotEmpty) 'Über den Wolken ${_stand(above)} ${_list(above)}.'];
  }
  final dark = _darkness(night, now.millisecondsSinceEpoch);
  return [
    if (dark != skyLead(night, now)) dark,
    if (night.clouds case final clouds?) clouds == SkyClouds.clear ? 'Es wird wohl klar.' : 'Mal Wolken, mal Lücken.',
  ];
}

String _darkness(SkyNight night, int nowMs) {
  final stars = night.starsMs;
  if (stars == null) return _noDark;
  if (stars <= nowMs) return 'Für Sterne ist es schon dunkel genug.';
  if (!night.lateStars) return 'Sterne siehst du ab etwa ${_time(stars)}.';
  final early = _names(night, (seen) => (seen.fromMs ?? 0) < stars);
  final them = early.isEmpty ? '' : _list(early);
  return [
    'Sterne siehst du heute erst gegen ${_time(stars)}.',
    if (early.isNotEmpty)
      '${them[0].toUpperCase()}${them.substring(1)} ${early.length == 1 ? 'ist' : 'sind'} schon vorher da.',
  ].join(' ');
}

typedef SkySpot = ({String name, String text});

List<SkySpot> skySpots(SkyNight night, DateTime now) => [
  (name: 'Mond', text: _moonText(night, now)),
  for (final SkyPlanet(:planet, :seen) in night.planets)
    (
      name: _planets[planet]!,
      text: [
        // Merkur steht nie lange da
        planet == Wanderer.mercury && seen.fromMs == null && seen.untilMs != null
            ? '${_where(seen.height, seen.facing)}, nur kurz bis gegen ${_time(seen.untilMs!)}.'
            : _spotText(seen),
        ?_looks[planet],
        if (!seen.clears) _freeView,
      ].join(' '),
    ),
  for (final SkyStars(:figure, :facing, :height) in night.figures)
    (name: _figures[figure]!.$1, text: '${_where(height, facing)}. ${_figures[figure]!.$2}'),
  if (night.shower case final shower? when night.clouds != SkyClouds.overcast)
    (
      name: _meteors[shower.meteors]!,
      text: shower.brightMoon
          ? 'Heute fallen mehr Sternschnuppen als sonst. Der Mond ist aber so hell, dass man nur wenige sieht.'
          : 'Such dir eine dunkle Ecke und schau einfach nach oben, die Richtung ist egal. '
                'Oft vergehen ein paar Minuten bis zur ersten.',
    ),
];

String _moonText(SkyNight night, DateTime now) {
  final MoonNight(:shape, :waxing, :seen, :rise, :gone) = night.moon;
  final evening = calendarDay(now) == night.day;
  // „heute“ wäre falsch, bei einer Sonnenfinsternis sieht man ihn am Tag
  if (shape == MoonShape.new_) return 'Neumond, ${evening ? 'am Abend' : 'heute Nacht'} nicht zu sehen.';
  return [
    moonWord(shape, waxing: waxing),
    if (seen != null) ...[
      _spotText(seen),
      if (!seen.clears) _freeView,
    ] else if (rise == null)
      '${evening ? 'Heute Abend' : 'Heute Nacht'} nicht ${gone ? 'mehr ' : ''}zu sehen.'
    else if (evening && calendarDay(DateTime.fromMillisecondsSinceEpoch(rise.atMs)) != night.day)
      'Geht erst nach Mitternacht auf.'
    else
      'Geht gegen ${_time(rise.atMs)} im ${_facings[rise.facing]} auf.',
  ].join(' ');
}

String moonWord(MoonShape shape, {required bool waxing}) {
  final word = switch (shape) {
    MoonShape.new_ => 'Neumond',
    MoonShape.crescent => 'Sichel',
    MoonShape.half => 'Halbmond',
    MoonShape.gibbous => 'Mehr als halb',
    MoonShape.nearlyFull => 'Fast voll',
    MoonShape.full => 'Vollmond',
  };
  if (shape == MoonShape.new_ || shape == MoonShape.full) return '$word.';
  return '$word, ${waxing ? 'zunehmend' : 'abnehmend'}.';
}

String showerText(Meteors meteors) => 'Heute Nacht gibt es mehr Sternschnuppen als sonst, die ${_meteors[meteors]}.';

String sunEclipseText(SunEclipse eclipse, DateTime now) {
  final today = eclipse.day == calendarDay(now);
  final at = _time(eclipse.deepestMs);
  if (today && eclipse.deepestMs < now.millisecondsSinceEpoch) {
    return 'Heute schiebt sich der Mond vor einen Teil der Sonne. Am weitesten war er gegen $at davor.';
  }
  return '${today ? 'Heute' : 'Am ${weekdayOf(eclipse.day)}'} schiebt sich der Mond vor einen Teil der Sonne, '
      'gegen $at am weitesten.${eclipse.low ? ' $_freeView' : ''}';
}

// der erste Satz fehlt, wo die Sonne gar nicht untergeht
List<String> compassNotes(SkyNight night, DateTime now) => [
  if (night.sunset case final set?)
    set.atMs <= now.millisecondsSinceEpoch
        ? 'Die Sonne ist im ${_facings[set.facing]} untergegangen.'
        : 'Die Sonne geht heute im ${_facings[set.facing]} unter.',
  'Schaust du nach Süden, liegt Westen rechts und Osten links.',
  'Für die Höhe streckst du einen Arm aus und machst eine Faust. '
      'Tief heißt: höchstens anderthalb Fäuste über dem Horizont. Halbhoch heißt: höchstens vier.',
];

String _nearText(Wanderer planet) => 'Der Mond steht heute dicht bei ${_planets[planet]}.';

String _eclipseText(MoonEclipse eclipse, int nowMs) {
  final over = eclipse.deepestMs < nowMs;
  return [
    '${eclipse.late_ ? 'In der Nacht' : 'Heute'} wandert der Mond durch den Schatten der Erde.',
    'Am dunkelsten ${over ? 'war' : 'ist'} er gegen ${_time(eclipse.deepestMs)}.',
    if (eclipse.total && !over) 'Dann schimmert er rötlich.',
  ].join(' ');
}

// immer nur eine Uhrzeit, nie von wann bis wann
String _spotText(SkySeen seen) => switch ((seen.fromMs, seen.untilMs)) {
  (null, null) => '${_where(seen.height, seen.facing)}.',
  (null, final until?) => '${_where(seen.height, seen.facing)}, bis gegen ${_time(until)}.',
  (final from?, null) => '${_where(seen.height, seen.facing)}, ab etwa ${_time(from)}.',
  (final from?, _) => '${_where(seen.height, seen.facing)}, ab etwa ${_time(from)}, nicht den ganzen Abend.',
};

String _where(SkyHeight height, Facing facing) => switch (height) {
  SkyHeight.low => 'Tief im ${_facings[facing]}',
  SkyHeight.half => 'Halbhoch im ${_facings[facing]}',
  SkyHeight.high => 'Hoch im ${_facings[facing]}',
  // dort oben hilft die Richtung nicht
  SkyHeight.overhead => 'Fast über dir',
};

bool _clears(SkySeen seen) => seen.clears;

// Merkur steht nur in seiner eigenen Zeile
List<String> _names(SkyNight night, bool Function(SkySeen seen) fits) => [
  if (night.moon.seen case final seen? when fits(seen)) 'der Mond',
  for (final p in night.planets)
    if (p.planet != Wanderer.mercury && fits(p.seen)) _planets[p.planet]!,
];

String _stand(List<String> names) => names.length == 1 ? 'steht' : 'stehen';

String _list(List<String> names) =>
    names.length == 1 ? names.single : '${names.take(names.length - 1).join(', ')} und ${names.last}';

String _time(int ms) {
  final at = DateTime.fromMillisecondsSinceEpoch(ms);
  if (at.minute != 0) return clockOf(at);
  return at.hour == 0 ? 'Mitternacht' : '${at.hour}\u00a0Uhr';
}
