import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/sky.dart' show CloudHour;
import 'package:schritt/src/rust/api/weather.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/weather/weather.dart';

import 'fakes.dart';

const zone = 'Europe/Berlin';
const Place berlinMitte = (name: 'Berlin', region: 'Berlin', country: 'Deutschland', lat: 52.5, lon: 13.4);
const Place garmisch = (name: 'Garmisch', region: 'Bayern', country: 'Deutschland', lat: 47.5, lon: 11.1);

// ohne Wettercode und Böen, die nur der Ausflug liest
DayForecast plain(DayForecast d) => DayForecast(startS: d.startS, max: d.max, min: d.min, rain: d.rain);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  Map<String, Object?> forecast([Map<String, Object?> other = const {}]) => {
    'current': {'time': 1797906600, 'interval': 900, 'weather_code': 61},
    'daily': {
      'time': [1797894000, 1797980400],
      'sunrise': [1797922855, 1798009283],
      'sunset': [1797953299, 1798039731],
    },
    ...other,
  };

  group('OpenMeteo', () {
    late HttpServer server;
    late OpenMeteo meteo;
    late void Function(HttpRequest request) serve;
    final asked = <HttpRequest>[];

    setUp(() async {
      // die Testumgebung beantwortet sonst jede Anfrage selbst mit 400
      HttpOverrides.global = null;
      asked.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        asked.add(request);
        serve(request);
      });
      final base = Uri.parse('http://127.0.0.1:${server.port}');
      meteo = OpenMeteo(
        forecast: base.resolve('/v1/forecast'),
        search: base.resolve('/v1/search'),
        within: const Duration(milliseconds: 400),
      );
    });
    tearDown(() => server.close(force: true));

    void answer(Object? json) => serve = (request) => request.response
      ..write(json is String ? json : jsonEncode(json))
      ..close().ignore();

    test('fragt nur nach gerundeter Lage, ohne eigenen Namen', () async {
      answer(forecast());
      final sky = await meteo.sky(garmisch);
      expect(sky.code, 61);
      expect(sky.sun, const [
        SunTimes(riseS: 1797922855, setS: 1797953299),
        SunTimes(riseS: 1798009283, setS: 1798039731),
      ]);
      final request = asked.single;
      expect(request.uri.path, '/v1/forecast');
      expect(request.uri.queryParameters, {
        'latitude': '47.5',
        'longitude': '11.1',
        'current': 'weather_code',
        'daily':
            'sunrise,sunset,temperature_2m_max,temperature_2m_min,precipitation_probability_max,'
            'weather_code,wind_gusts_10m_max',
        'hourly': 'cloud_cover',
        'forecast_days': '7',
        'forecast_hours': '48',
        'timeformat': 'unixtime',
        'timezone': 'auto',
      });
      expect(request.headers.value(HttpHeaders.userAgentHeader), isNull);
    });

    test('Ortssuche: Umlaute, fehlendes Bundesland, gerundet vor dem Speichern', () async {
      answer({
        'results': [
          {
            'name': 'Göttingen',
            'latitude': 51.53333,
            'longitude': 9.93,
            'admin1': 'Niedersachsen',
            'country': 'Deutschland',
          },
          {'name': 'Göttingen', 'latitude': -1, 'longitude': -0.04},
        ],
      });
      final hits = await meteo.find('Göttingen & Umland');
      expect(asked.single.uri.queryParameters, {
        'name': 'Göttingen & Umland',
        'count': '5',
        'language': 'de',
        'format': 'json',
      });
      expect(hits.first, (name: 'Göttingen', region: 'Niedersachsen', country: 'Deutschland', lat: 51.5, lon: 9.9));
      expect((hits.last.region, hits.last.country, hits.last.lat), ('', '', -1.0));
    });

    test('ohne Treffer fehlt „results“ ganz', () async {
      answer({'generationtime_ms': 0.08});
      expect(await meteo.find('Qwxyzzz'), isEmpty);
    });

    test('kaputte Antworten werfen', () async {
      for (final reply in <Object?>[
        '',
        '{',
        '[]',
        'null',
        {'current': {}},
        forecast({
          'current': {'weather_code': '61'},
        }),
        forecast({
          'current': {'weather_code': 100},
        }),
        forecast({
          'current': {'weather_code': -1},
        }),
        forecast({
          'daily': {
            'sunrise': [1],
            'sunset': [1, 2],
          },
        }),
        forecast({
          'daily': {
            'sunrise': ['2026-12-22'],
            'sunset': ['2026-12-22'],
          },
        }),
        jsonEncode(forecast()) + ' ' * (64 << 10),
      ]) {
        answer(reply);
        await expectLater(meteo.sky(berlinMitte), throwsFormatException, reason: '$reply');
      }
      for (final reply in <Object?>[
        '[]',
        {'results': 'x'},
        {
          'results': [7],
        },
        {
          'results': [
            {'name': 'X', 'latitude': 90.1, 'longitude': 0},
          ],
        },
        '{"results":[{"name":"X","latitude":0,"longitude":1e999}]}',
      ]) {
        answer(reply);
        await expectLater(meteo.find('X'), throwsFormatException, reason: '$reply');
      }
    });

    test('Fehler und Weiterleitung vom Dienst, ohne ihr zu folgen', () async {
      for (final status in [302, 400, 429, 500]) {
        asked.clear();
        serve = (request) => request.response
          ..statusCode = status
          ..headers.set(HttpHeaders.locationHeader, '/anderswo')
          ..close().ignore();
        await expectLater(meteo.sky(berlinMitte), throwsA(isA<HttpException>()), reason: '$status');
        expect(asked, hasLength(1));
      }
    });

    test('Zeitlimit gilt für die ganze Anfrage, auch wenn ständig etwas kommt', () async {
      serve = (_) {};
      await expectLater(meteo.sky(berlinMitte), throwsA(isA<TimeoutException>()));

      Timer? drip;
      serve = (request) {
        request.response.bufferOutput = false;
        drip = Timer.periodic(const Duration(milliseconds: 50), (_) => request.response.write(' '));
      };
      final watch = Stopwatch()..start();
      await expectLater(meteo.sky(berlinMitte), throwsA(isA<TimeoutException>()));
      drip?.cancel();
      expect(watch.elapsedMilliseconds, lessThan(2000));
    });

    test('Tageswetter kommt mit, was daran fehlt oder kaputt ist, lässt das Foto heil', () async {
      Map<String, Object?> days(Map<String, Object?> more) => {
        ...forecast()['daily']! as Map<String, Object?>,
        'temperature_2m_max': [7.9, 12],
        'temperature_2m_min': [-1.5, null],
        'precipitation_probability_max': [80, 49],
        ...more,
      };
      Future<Forecast?> read(Object? daily, {Object? zone = zone}) async {
        answer(forecast({'daily': daily, 'timezone': ?zone}));
        final sky = await meteo.sky(berlinMitte);
        expect((sky.code, sky.sun.length), (61, 2));
        return sky.forecast;
      }

      final whole = (await read(days({})))!;
      expect(whole.zone, zone);
      expect(whole.days.map(plain), const [
        DayForecast(startS: 1797894000, max: 7.9, min: -1.5, rain: 80),
        DayForecast(startS: 1797980400, max: 12, rain: 49),
      ]);
      expect([for (final d in whole.days.cast<WideDay>()) (d.code, d.gusts)], [(null, null), (null, null)]);
      expect(await read(days({}), zone: null), isNull);
      expect(await read(days({'time': null})), isNull);
      final short = (await read(
        days({
          'temperature_2m_max': [1],
          'temperature_2m_min': 'x',
          'precipitation_probability_max': ['viel', 50],
        }),
      ))!;
      expect(short.days.map(plain), const [DayForecast(startS: 1797894000), DayForecast(startS: 1797980400, rain: 50)]);
      final windy = (await read(
        days({
          'weather_code': [61, 'x'],
          'wind_gusts_10m_max': [70.2, null],
        }),
      ))!;
      expect([for (final d in windy.days.cast<WideDay>()) (d.code, d.gusts)], [(61, 70.2), (null, null)]);
    });

    test('Wolken je Stunde, ohne oder mit kaputtem Feld bleibt der Rest heil', () async {
      Future<List<CloudHour>> read(Object? hourly) async {
        answer(forecast({'hourly': ?hourly, 'timezone': zone}));
        final sky = await meteo.sky(berlinMitte);
        expect((sky.code, sky.sun.length, sky.forecast?.days.length), (61, 2, 2));
        return sky.clouds;
      }

      const hours = [1797904800, 1797908400, 1797912000];
      expect(
        await read({
          'time': hours,
          'cloud_cover': [0, 55, 100],
        }),
        const [
          CloudHour(atMs: 1797904800000, cover: 0),
          CloudHour(atMs: 1797908400000, cover: 55),
          CloudHour(atMs: 1797912000000, cover: 100),
        ],
      );
      expect(
        await read({
          'time': hours,
          'cloud_cover': [null, 101, 40],
        }),
        const [CloudHour(atMs: 1797912000000, cover: 40)],
      );
      // die Brücke macht aus -1 sonst 255, also bedeckt
      expect(
        await read({
          'time': hours,
          'cloud_cover': [-1, 40, 256],
        }),
        const [CloudHour(atMs: 1797908400000, cover: 40)],
      );
      expect(
        await read({
          'time': [-1, 1797908400, 9000000000000000],
          'cloud_cover': [40, 40, 40],
        }),
        const [CloudHour(atMs: 1797908400000, cover: 40)],
      );
      for (final broken in <Object?>[
        null,
        'x',
        {'time': hours},
        {'time': hours, 'cloud_cover': 7},
        {
          'time': hours,
          'cloud_cover': [1, 2],
        },
        {'time': List.filled(49, 1797904800), 'cloud_cover': List.filled(49, 1)},
      ]) {
        expect(await read(broken), isEmpty, reason: '$broken');
      }
    });

    test('kein Netz', () async {
      await server.close(force: true);
      await expectLater(meteo.sky(berlinMitte), throwsA(isA<SocketException>()));
    });
  });

  group('Stand', () {
    late Map<String, String> store;
    late FakeWeather service;
    late DateTime now;
    var sealed = false;

    setUp(() {
      store = {};
      sealed = false;
      service = FakeWeather();
      now = DateTime.utc(2026, 12, 22, 11);
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        switch (call.method) {
          case 'read':
            if (sealed) throw PlatformException(code: 'Exception encountered');
            return store[args['key']];
          case 'write':
            store[args['key'] as String] = args['value'] as String;
            return null;
          default:
            throw UnimplementedError(call.method);
        }
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Weather start() => Weather(service, now: () => now);
    Photo? photo(Weather w) => w.scene(zone).photo;

    test('ohne Ort die Jahreszeit und keine Anfrage', () async {
      final w = start();
      await w.refresh();
      expect(photo(w), Photo.winter);
      expect(service.asked, isEmpty);
      expect(store, isEmpty);
    });

    test('neuer Ort fragt sofort und übersteht einen Neustart', () async {
      final w = start();
      service.next = (
        code: 71,
        sun: const [SunTimes(riseS: 1797922855, setS: 1797953299)],
        forecast: null,
        clouds: const [],
      );
      await w.setPlace(garmisch);
      expect(service.asked, [garmisch]);
      expect(photo(w), Photo.snow);
      expect(store.keys, ['weather']);

      final again = start();
      expect(photo(again), Photo.winter);
      await again.refresh();
      expect(again.place, garmisch);
      expect(photo(again), Photo.snow);
      expect(service.asked, hasLength(1));
    });

    test('höchstens ein Versuch je Stunde, auch wenn er scheitert und die App neu startet', () async {
      service.broken = true;
      final w = start();
      await w.setPlace(garmisch);
      await w.refresh();
      await start().refresh();
      now = now.add(const Duration(minutes: 59));
      await w.refresh();
      expect(service.asked, hasLength(1));

      now = now.add(const Duration(minutes: 1));
      service.broken = false;
      await w.refresh();
      expect(service.asked, hasLength(2));
      expect(photo(w), Photo.fog);
    });

    test('ohne Netz gilt der letzte Stand 6 Stunden, danach die Jahreszeit', () async {
      final w = start();
      await w.setPlace(garmisch);
      service.broken = true;
      now = now.add(const Duration(hours: 6));
      await w.refresh();
      expect(photo(w), Photo.fog);
      now = now.add(const Duration(seconds: 1));
      expect(photo(w), Photo.winter);
    });

    test('Tageswetter: heute und morgen, übersteht einen Neustart, gilt 24 Stunden', () async {
      const sky = (
        code: 61,
        sun: <SunTimes>[],
        forecast: (
          zone: zone,
          days: [
            DayForecast(startS: 1797894000, max: 7.9, min: 2, rain: 50),
            DayForecast(startS: 1797980400, max: 16, min: 9, rain: 49),
          ],
        ),
        clouds: <CloudHour>[],
      );
      final w = start();
      expect(w.dayWeather('2026-12-22'), isNull);
      service.next = sky;
      await w.setPlace(garmisch);
      const today = DayWeather(max: 7.9, min: 2, rain: true, feel: Feel.cold);
      expect(w.dayWeather('2026-12-22'), today);
      expect(w.dayWeather('2026-12-23'), const DayWeather(max: 16, min: 9, rain: false, feel: Feel.mild));
      expect(w.dayWeather('2026-12-24'), isNull);

      service.broken = true;
      final again = start();
      await again.refresh();
      expect(again.dayWeather('2026-12-22'), today);
      now = now.add(const Duration(hours: 24));
      expect(again.dayWeather('2026-12-22'), today);
      now = now.add(const Duration(seconds: 1));
      expect(again.dayWeather('2026-12-22'), isNull);
    });

    test('sieben Tage sieht nur der Ausflug, Heute und Losgehen weiter heute und morgen', () async {
      const day = 24 * 3600;
      const start0 = 1797894000;
      final w = start();
      service.next = (
        code: 61,
        sun: [for (var i = 0; i < 7; i++) SunTimes(riseS: 1797922855 + i * day, setS: 1797953299 + i * day)],
        forecast: (
          zone: zone,
          days: [
            for (var i = 0; i < 7; i++)
              WideDay(startS: start0 + i * day, max: 5.0 + i, min: 0, rain: i == 3 ? 80 : 10, code: i, gusts: 20.0 + i),
          ],
        ),
        clouds: const [],
      );
      await w.setPlace(garmisch);

      Future<void> sees(Weather w) async {
        expect(w.sun, hasLength(2));
        expect(w.dayWeather('2026-12-22')?.max, 5);
        expect(w.dayWeather('2026-12-23')?.max, 6);
        expect(w.dayWeather('2026-12-24'), isNull);
        expect(w.dayAhead('2026-12-22'), (max: 5.0, rain: false, code: 0, gusts: 20.0, setS: 1797953299));
        expect(w.dayAhead('2026-12-25'), (max: 8.0, rain: true, code: 3, gusts: 23.0, setS: 1797953299 + 3 * day));
        expect(w.dayAhead('2026-12-28')?.max, 11);
        expect(w.dayAhead('2026-12-29'), isNull);
      }

      await sees(w);
      service.broken = true;
      final again = start();
      await again.refresh();
      await sees(again);
      await again.setOn(false);
      expect(again.dayAhead('2026-12-22'), isNull);
      await again.setOn(true);
      now = now.add(const Duration(hours: 24, seconds: 1));
      expect(again.dayAhead('2026-12-24'), isNull);
    });

    test('ein Stand aus der Fassung davor, ohne Code und Böen, gilt weiter', () async {
      store['weather'] = jsonEncode({
        'on': true,
        'place': {'name': 'Garmisch', 'region': 'Bayern', 'country': 'Deutschland', 'lat': 47.5, 'lon': 11.1},
        'code': 61,
        'sun': [
          [1797922855, 1797953299],
        ],
        'zone': zone,
        'days': [
          [1797894000, 7.9, 2, 50],
        ],
        'fetchedAt': now.millisecondsSinceEpoch,
        'triedAt': now.millisecondsSinceEpoch,
      });
      final w = start();
      await w.refresh();
      expect(service.asked, isEmpty);
      expect(w.dayWeather('2026-12-22')?.max, 7.9);
      expect(w.dayAhead('2026-12-22'), (max: 7.9, rain: true, code: null, gusts: null, setS: 1797953299));
      expect(w.clouds?.hours, isEmpty);
    });

    test('Wolken überstehen einen Neustart, fehlen bei „Aus“ und gehen mit dem Ort', () async {
      const cover = [CloudHour(atMs: 1797951600000, cover: 20), CloudHour(atMs: 1797955200000, cover: 90)];
      final w = start();
      expect(w.clouds, isNull);
      service.next = (code: 61, sun: const [], forecast: null, clouds: cover);
      await w.setPlace(garmisch);
      expect(w.clouds?.hours, cover);

      final again = start();
      await again.refresh();
      expect(again.clouds?.hours, cover);
      expect(again.clouds?.fetchedAt, now.millisecondsSinceEpoch);

      store['weather'] = store['weather']!.replaceFirst('[1797951600,20]', '[1797951600,-1]');
      final odd = start();
      await odd.refresh();
      expect(odd.clouds?.hours, [cover.last]);

      await again.setOn(false);
      expect(again.clouds, isNull);
      await again.setOn(true);
      expect(again.clouds?.hours, cover);
      await again.setPlace(null);
      expect(again.clouds, isNull);
      expect(store['weather'], isNot(contains('clouds')));
    });

    test('Tageswetter fehlt nach „Aus“, nach neuem Ort und mit unbekannter Zone, alter Stand bleibt lesbar', () async {
      Sky sky(String zone) => (
        code: 61,
        sun: const [],
        forecast: (zone: zone, days: const [DayForecast(startS: 1797894000, max: 20)]),
        clouds: const [],
      );
      final w = start();
      service.next = sky(zone);
      await w.setPlace(garmisch);
      await w.setOn(false);
      expect(w.dayWeather('2026-12-22'), isNull);
      await w.setOn(true);
      expect(w.dayWeather('2026-12-22')?.feel, Feel.mild);
      service.broken = true;
      await w.setPlace(berlinMitte);
      expect(w.dayWeather('2026-12-22'), isNull);
      expect(store['weather'], isNot(contains(zone)));

      service
        ..broken = false
        ..next = sky('Mond/Krater');
      await w.setPlace(garmisch);
      expect(w.dayWeather('2026-12-22'), isNull);

      final old = jsonDecode(store['weather']!) as Map
        ..remove('zone')
        ..remove('days');
      store['weather'] = jsonEncode(old);
      final again = start();
      await again.refresh();
      expect(photo(again), Photo.rain);
      expect(again.dayWeather('2026-12-22'), isNull);
    });

    test('verspätete Antwort zum alten Ort zählt nicht mehr', () async {
      final w = start();
      final late = service.hold = Completer();
      service.next = (code: 95, sun: const [], forecast: null, clouds: const []);
      final first = w.setPlace(berlinMitte);
      await pumpEventQueue();
      service.hold = null;
      service.next = (code: 61, sun: const [], forecast: null, clouds: const []);
      await w.setPlace(garmisch);
      expect(photo(w), Photo.rain);

      late.complete();
      await first;
      expect(photo(w), Photo.rain);
      expect(jsonDecode(store['weather']!)['code'], 61);
    });

    test('neuer Ort leert den Stand, „Ort entfernen“ auch; eine späte Antwort holt ihn nicht zurück', () async {
      final w = start();
      await w.setPlace(berlinMitte);
      service.broken = true;
      await w.setPlace(garmisch);
      expect(photo(w), Photo.winter);
      final kept = jsonDecode(store['weather']!) as Map;
      expect(kept.containsKey('code') || kept.containsKey('fetchedAt'), isFalse);

      service.broken = false;
      final late = service.hold = Completer();
      final asking = w.setPlace(berlinMitte);
      await pumpEventQueue();
      await w.setPlace(null);
      late.complete();
      await asking;
      expect(w.place, isNull);
      expect(jsonDecode(store['weather']!), {'on': true, 'sun': []});
    });

    test('Schalter aus: kein Foto, keine Anfrage, bleibt aus', () async {
      final w = start();
      await w.setPlace(garmisch);
      await w.setOn(false);
      now = now.add(const Duration(hours: 2));
      await w.refresh();
      expect(photo(w), isNull);
      final again = start();
      await again.refresh();
      expect((again.on, again.place), (false, garmisch));
      expect(service.asked, hasLength(1));

      await again.setOn(true);
      expect(service.asked, hasLength(2));
    });

    test('unlesbarer oder kaputter Eintrag heißt: kein Ort', () async {
      for (final raw in [
        '{',
        '[]',
        'null',
        '{"place":7,"code":61,"sun":[],"fetchedAt":1}',
        '{"place":{"name":"X","lat":91,"lon":0}}',
        '{"place":{"name":"X","lat":"1","lon":0}}',
      ]) {
        store['weather'] = raw;
        final w = start();
        await w.refresh();
        expect(w.place, isNull, reason: raw);
        expect(photo(w), Photo.winter, reason: raw);
      }
      sealed = true;
      final w = start();
      await w.refresh();
      expect(photo(w), Photo.winter);
      expect(service.asked, isEmpty);
    });
  });
}
