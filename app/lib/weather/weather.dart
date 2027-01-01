import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../data/key.dart';
import '../src/rust/api/sky.dart' show CloudHour;
import '../src/rust/api/weather.dart';
import '../src/rust/api/weather.dart' as rust show dayWeather;

// lat und lon nur auf eine Nachkommastelle, rund 10 km
typedef Place = ({String name, String region, String country, double lat, double lon});

// die Zone des Orts, start ungerechnet aus der Antwort
typedef Forecast = ({String zone, List<DayForecast> days});

// clouds braucht nur der Himmel heute Nacht, leer heißt: keine da
typedef Sky = ({int code, List<SunTimes> sun, Forecast? forecast, List<CloudHour> clouds});

// code und gusts braucht nur der Ausflug, Rust rechnet weiter mit den vier anderen
class WideDay extends DayForecast {
  const WideDay({required super.startS, super.max, super.min, super.rain, this.code, this.gusts});

  final int? code;
  // km/h
  final double? gusts;
}

// setS ist der Sonnenuntergang
typedef DayAhead = ({double? max, bool? rain, int? code, double? gusts, int? setS});

// weiter sieht nur der Ausflug
const _soon = 2;
const _ahead = 7;
// bis zum Ende des nächsten Abends
const _cloudHours = 48;

abstract class WeatherService {
  Future<Sky> sky(Place place);

  // leer heißt: den Ort kennt der Dienst nicht
  Future<List<Place>> find(String name);
}

const _maxReply = 64 << 10;

class OpenMeteo implements WeatherService {
  OpenMeteo({Uri? forecast, Uri? search, this.within = const Duration(seconds: 5)})
    : forecast = forecast ?? Uri.https('api.open-meteo.com', '/v1/forecast'),
      search = search ?? Uri.https('geocoding-api.open-meteo.com', '/v1/search');

  final Uri forecast;
  final Uri search;
  // für die ganze Anfrage, nicht je Schritt
  final Duration within;

  @override
  Future<Sky> sky(Place place) async => readSky(
    await _get(forecast, {
      'latitude': '${place.lat}',
      'longitude': '${place.lon}',
      'current': 'weather_code',
      'daily':
          'sunrise,sunset,temperature_2m_max,temperature_2m_min,precipitation_probability_max,'
          'weather_code,wind_gusts_10m_max',
      'hourly': 'cloud_cover',
      'forecast_days': '$_ahead',
      'forecast_hours': '$_cloudHours',
      'timeformat': 'unixtime',
      'timezone': 'auto',
    }),
  );

  @override
  Future<List<Place>> find(String name) async =>
      readPlaces(await _get(search, {'name': name, 'count': '5', 'language': 'de', 'format': 'json'}));

  Future<List<int>> _get(Uri base, Map<String, String> query) async {
    final client = HttpClient()..userAgent = null;
    try {
      return await () async {
        final request = await client.getUrl(base.replace(queryParameters: query));
        request.followRedirects = false;
        final reply = await request.close();
        if (reply.statusCode != HttpStatus.ok) throw HttpException('Status ${reply.statusCode}');
        final bytes = BytesBuilder(copy: false);
        await for (final piece in reply) {
          bytes.add(piece);
          if (bytes.length > _maxReply) throw const FormatException('Antwort ist zu groß');
        }
        return bytes.takeBytes();
      }().timeout(within);
    } finally {
      client.close(force: true);
    }
  }
}

// beide werfen FormatException, wenn die Antwort nicht passt
Sky readSky(List<int> bytes) {
  final reply = jsonDecode(utf8.decode(bytes));
  if (reply
      case {
        'current': {'weather_code': final int code},
        'daily': {'sunrise': final List<Object?> rise, 'sunset': final List<Object?> set},
      }
      when code >= 0 && code <= 99 && rise.length == set.length && rise.length <= _ahead) {
    return (
      code: code,
      sun: _sunTimes([
        for (final (i, r) in rise.indexed) [r, set[i]],
      ]),
      forecast: _forecast(reply['timezone'], reply['daily']),
      clouds: _clouds(reply['hourly']),
    );
  }
  throw const FormatException('Wetter passt nicht');
}

// was hier fehlt oder nicht passt, fehlt nur; das Wetterfoto braucht es nicht
Forecast? _forecast(Object? zone, Object? daily) {
  if (zone is! String || daily is! Map) return null;
  final starts = daily['time'];
  if (starts is! List) return null;
  double? at(String key, int i) => switch (daily[key]) {
    final List<Object?> column when column.length == starts.length => _number(column[i]),
    _ => null,
  };
  return (
    zone: zone,
    days: [
      for (final (i, start) in starts.indexed)
        if (start is int)
          WideDay(
            startS: start,
            max: at('temperature_2m_max', i),
            min: at('temperature_2m_min', i),
            rain: at('precipitation_probability_max', i),
            code: at('weather_code', i)?.toInt(),
            gusts: at('wind_gusts_10m_max', i),
          ),
    ],
  );
}

List<CloudHour> _clouds(Object? hourly) => switch (hourly) {
  {'time': final List<Object?> hours, 'cloud_cover': final List<Object?> covers}
      when hours.length == covers.length && hours.length <= _cloudHours =>
    _cloudPairs([
      for (final (i, at) in hours.indexed) [at, covers[i]],
    ]),
  _ => const [],
};

// bis 9999, mit einer unsinnigen Zeit rechnet Rust gar nicht erst
const _lastHour = 253402300799;

// eine Stunde ohne Wert fehlt, dann sagt Rust an dem Abend nichts zu den Wolken
List<CloudHour> _cloudPairs(List<Object?> pairs) => [
  for (final pair in pairs)
    if (pair case [final int at, final num cover] when at >= 0 && at <= _lastHour && cover >= 0 && cover <= 100)
      CloudHour(atMs: at * 1000, cover: cover.round()),
];

double? _number(Object? n) => n is num && n.isFinite ? n.toDouble() : null;

List<SunTimes> _sunTimes(List<Object?> pairs) => [
  for (final pair in pairs)
    if (pair case [final int rise, final int set])
      SunTimes(riseS: rise, setS: set)
    else
      throw const FormatException('Sonnenzeiten passen nicht'),
];

List<Place> readPlaces(List<int> bytes) {
  final reply = jsonDecode(utf8.decode(bytes));
  if (reply is! Map) throw const FormatException('Ortssuche passt nicht');
  return switch (reply['results']) {
    // ohne Treffer fehlt der Schlüssel ganz
    null => const [],
    final List<Object?> hits => [
      for (final hit in hits.take(5))
        if (hit case {'name': final String name, 'latitude': final num lat, 'longitude': final num lon})
          _placeAt(name, hit['admin1'], hit['country'], lat, lon)
        else
          throw const FormatException('Ort passt nicht'),
    ],
    _ => throw const FormatException('Ortssuche passt nicht'),
  };
}

Place _placeAt(String name, Object? region, Object? country, num lat, num lon) {
  if (name.isEmpty || lat.abs() > 90 || lon.abs() > 180) throw const FormatException('Ort passt nicht');
  return (
    name: name,
    region: region is String ? region : '',
    country: country is String ? country : '',
    lat: (lat * 10).round() / 10,
    lon: (lon * 10).round() / 10,
  );
}

// einer für die ganze App, „Heute“ und die Einstellungen zeigen denselben Stand
class Weather extends ChangeNotifier {
  Weather(this.service, {this.now = DateTime.now});

  final WeatherService service;
  final DateTime Function() now;

  bool get on => _on;
  var _on = true;
  Place? get place => _place;
  Place? _place;
  List<SunTimes> get sun => _on ? [..._sun.take(_soon)] : const [];

  int? _code;
  List<SunTimes> _sun = const [];
  Forecast? _days;
  List<CloudHour> _cover = const [];
  int? _fetchedAt;
  int? _triedAt;
  int _asks = 0;
  late final Future<void> _loaded = _read();

  // kurz, der Keystore darf „Heute“ nicht aufhalten
  Future<void> get ready => _loaded.timeout(const Duration(milliseconds: 300), onTimeout: () {});

  WeatherScene scene(String timeZone) => weatherScene(
    input: WeatherInput(
      on_: _on,
      hasPlace: _place != null,
      code: _code,
      sun: sun,
      fetchedAtMs: _fetchedAt,
      triedAtMs: _triedAt,
      nowMs: now().millisecondsSinceEpoch,
      timeZone: timeZone,
    ),
  );

  // heute oder morgen, null ohne Ort, ohne Stand oder nach 24 Stunden ohne Netz
  DayWeather? dayWeather(String day) => switch (_days) {
    final f? when _on => rust.dayWeather(
      days: [...f.days.take(_soon)],
      fetchedAtMs: _fetchedAt,
      nowMs: now().millisecondsSinceEpoch,
      timeZone: f.zone,
      day: day,
    ),
    _ => null,
  };

  // bis zu sieben Tage, gilt so lange wie dayWeather
  DayAhead? dayAhead(String day) {
    final f = _days;
    if (f == null || !_on) return null;
    for (final d in f.days) {
      final weather = rust.dayWeather(
        days: [d],
        fetchedAtMs: _fetchedAt,
        nowMs: now().millisecondsSinceEpoch,
        timeZone: f.zone,
        day: day,
      );
      if (weather == null) continue;
      final (code, gusts) = d is WideDay ? (d.code, d.gusts) : (null, null);
      final set = _sun.where((s) => s.setS > d.startS && s.setS - d.startS < 24 * 3600).firstOrNull?.setS;
      return (max: weather.max, rain: weather.rain, code: code, gusts: gusts, setS: set);
    }
    return null;
  }

  // ob sie noch gelten, entscheidet Rust
  ({List<CloudHour> hours, int fetchedAt})? get clouds => switch (_fetchedAt) {
    final at? when _on => (hours: _cover, fetchedAt: at),
    _ => null,
  };

  Future<void> _read() async {
    final raw = await readWeather();
    if (raw == null) return;
    try {
      final stand = jsonDecode(raw);
      if (stand is! Map) return;
      _on = stand['on'] != false;
      if (stand['place'] case {'name': final String name, 'lat': final num lat, 'lon': final num lon} && final at) {
        _place = _placeAt(name, at['region'], at['country'], lat, lon);
      }
      if (stand case {'code': final int code, 'sun': final List<Object?> sun, 'fetchedAt': final int fetchedAt}) {
        _sun = _sunTimes(sun);
        _code = code;
        _fetchedAt = fetchedAt;
        if (stand case {'clouds': final List<Object?> clouds}) _cover = _cloudPairs(clouds);
        if (stand case {'zone': final String zone, 'days': final List<Object?> days}) {
          _days = (
            zone: zone,
            days: [
              for (final d in days)
                if (d case [final int start, final max, final min, final rain, ...final more])
                  WideDay(
                    startS: start,
                    max: _number(max),
                    min: _number(min),
                    rain: _number(rain),
                    code: _number(more.elementAtOrNull(0))?.toInt(),
                    gusts: _number(more.elementAtOrNull(1)),
                  ),
            ],
          );
        }
      }
      if (stand case {'triedAt': final int triedAt}) _triedAt = triedAt;
    } on FormatException {
      // was bis hier gelesen ist, gilt; der Rest kommt neu
    }
    notifyListeners();
  }

  void _save() {
    writeWeather(
      jsonEncode({
        'on': _on,
        if (_place case final p?)
          'place': {'name': p.name, 'region': p.region, 'country': p.country, 'lat': p.lat, 'lon': p.lon},
        'code': ?_code,
        'sun': [
          for (final s in _sun) [s.riseS, s.setS],
        ],
        if (_days case final f?) ...{
          'zone': f.zone,
          'days': [
            for (final d in f.days)
              [
                d.startS,
                d.max,
                d.min,
                d.rain,
                if (d is WideDay) ...[d.code, d.gusts],
              ],
          ],
        },
        if (_cover.isNotEmpty)
          'clouds': [
            for (final hour in _cover) [hour.atMs ~/ 1000, hour.cover],
          ],
        'fetchedAt': ?_fetchedAt,
        'triedAt': ?_triedAt,
      }),
    ).ignore();
  }

  // höchstens ein Versuch je Stunde, das entscheidet Rust; Fehler bleiben still
  Future<void> refresh() async {
    await _loaded;
    final at = _place;
    // ob gefragt werden darf, hängt nicht an der Zone
    if (at == null || !scene('Etc/UTC').mayFetch) return;
    final mine = ++_asks;
    _triedAt = now().millisecondsSinceEpoch;
    _save();
    final Sky sky;
    try {
      sky = await service.sky(at);
    } catch (_) {
      return;
    }
    // inzwischen gilt ein anderer Ort
    if (mine != _asks) return;
    _code = sky.code;
    _sun = sky.sun;
    _days = sky.forecast;
    _cover = sky.clouds;
    _fetchedAt = now().millisecondsSinceEpoch;
    _save();
    notifyListeners();
  }

  Future<void> setOn(bool on) async {
    await _loaded;
    _on = on;
    _save();
    notifyListeners();
    await refresh();
  }

  // null entfernt Ort und Wetterstand
  Future<void> setPlace(Place? place) async {
    await _loaded;
    if (place == _place) return;
    _asks++;
    _place = place;
    _code = null;
    _sun = const [];
    _days = null;
    _cover = const [];
    _fetchedAt = null;
    _triedAt = null;
    _save();
    notifyListeners();
    await refresh();
  }
}
