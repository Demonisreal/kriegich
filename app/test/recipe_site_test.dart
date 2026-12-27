import 'dart:async';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/recipe/recipe_site.dart';
import 'package:schritt/src/rust/frb_generated.dart';

const pages = '../crates/domain/fixtures/food/pages';
final page = Uri.parse('https://kochen.example/suppe');
final outside = InternetAddress('1.2.3.4');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  group('Adresse', () {
    test('aus dem, was man einfügt, tippt oder teilt', () {
      for (final (text, link) in [
        ('https://kochen.example/suppe?id=3&a=b', 'https://kochen.example/suppe?id=3&a=b'),
        ('  https://kochen.example/suppe \n', 'https://kochen.example/suppe'),
        ('Linsensuppe – Testküche\nhttps://kochen.example/suppe#kommentare', 'https://kochen.example/suppe'),
        ('Schau mal: https://kochen.example/suppe.', 'https://kochen.example/suppe'),
        ('„https://kochen.example/suppe“', 'https://kochen.example/suppe'),
        ('http://kochen.example/suppe', 'https://kochen.example/suppe'),
        ('HTTPS://Kochen.example/Suppe', 'https://kochen.example/Suppe'),
        ('kochen.example/suppe', 'https://kochen.example/suppe'),
        ('www.kochen.example', 'https://www.kochen.example'),
        ('(https://kochen.example/suppe)', 'https://kochen.example/suppe'),
        ('Suppe (https://kochen.example/suppe).', 'https://kochen.example/suppe'),
        ('[Suppe](https://kochen.example/suppe)', 'https://kochen.example/suppe'),
        ('(kochen.example/suppe)', 'https://kochen.example/suppe'),
        ('„kochen.example/suppe“', 'https://kochen.example/suppe'),
        ('‚https://kochen.example/suppe‘,', 'https://kochen.example/suppe'),
        ('https://kochen.example/suppe…', 'https://kochen.example/suppe'),
        ('https://kochen.example/suppe_(rot)', 'https://kochen.example/suppe_(rot)'),
        ('kochen.example/suppe_(rot)', 'https://kochen.example/suppe_(rot)'),
        ('(siehe https://kochen.example/suppe_(rot))', 'https://kochen.example/suppe_(rot)'),
        ('köche.example/suppe', 'https://k%C3%B6che.example/suppe'),
      ]) {
        expect('${linkIn(text)}', link, reason: text);
      }
    });

    test('was nur das Teilen zählt, fällt weg, alles andere bleibt', () {
      for (final (query, kept) in [
        ('?utm_source=app&utm_medium=teilen', ''),
        ('?id=3&utm_source=app&a=b&fbclid=x1', '?id=3&a=b'),
        ('?q=%C3%A4+b&igsh=x1', '?q=%C3%A4+b'),
        ('?a&b=&UTM_Campaign=x&gclid=x#oben', '?a&b='),
        ('?utm=1&ref=2&a=utm_source', '?utm=1&ref=2&a=utm_source'),
      ]) {
        expect('${linkIn('https://kochen.example/suppe$query')}', 'https://kochen.example/suppe$kept', reason: query);
      }
    });

    test('alles andere ist keine', () {
      for (final text in [
        '',
        'Suppe',
        'Linsensuppe mit Brot',
        'https://',
        'ftp://kochen.example/suppe',
        'file:///sdcard/suppe.html',
        'javascript:alert(1)',
        'https://mika:geheim@kochen.example/',
        'https://kochen.example/${'a' * 2000}',
      ]) {
        expect(linkIn(text), isNull, reason: text);
      }
    });

    test('ein langer Text aus der Zwischenablage hält nicht auf', () {
      final begin = Stopwatch()..start();
      expect(linkIn('a.b/${')' * 200000} x'), isNull);
      expect(linkIn('https://a.b/${'.' * 1300}a${')' * 650}').toString(), 'https://a.b/${'.' * 1300}a');
      expect(begin.elapsed, lessThan(const Duration(seconds: 1)));
    });

    test('Name der Seite ohne www', () {
      expect(siteName(Uri.parse('https://www.kochen.example/suppe')), 'kochen.example');
      expect(siteName(page), 'kochen.example');
      expect(siteName(linkIn('https://www.köche.example/')!), 'köche.example');
      expect(siteName(Uri.parse('https://%ff.example/')), '%FF.example');
      for (final host in ['good%E2%80%AEmoc.example', 'good.example%2F.evil.example', 'good.example%0A.evil.example']) {
        expect(siteName(Uri.parse('https://$host/')), host);
      }
      expect(siteName(Uri.parse('https://аpple.example/')), isNot(contains('а')), reason: 'kyrillisches а');
    });

    test('Heimnetz, Gerät und Reserviertes sind nicht öffentlich', () {
      for (final ip in [
        '0.0.0.0', '10.0.0.1', '100.64.0.1', '100.127.255.255', '127.0.0.1', '169.254.1.1', '172.16.0.1', //
        '172.31.255.255', '192.0.0.8', '192.0.2.1', '192.168.178.1', '198.18.0.1', '198.19.0.1', '198.51.100.1',
        '203.0.113.9', '224.0.0.251', '255.255.255.255',
        '::', '::1', '::7f00:1', 'fe80::1', 'fd00::1', 'fc00::1', 'ff02::fb', '2001:db8::1', '2001::1',
        '2002:c0a8:1::1', '::ffff:192.168.178.1', '::ffff:127.0.0.1', '64:ff9b::192.168.178.1', '64:ff9b:1::1',
      ]) {
        expect(isPublic(InternetAddress(ip)), isFalse, reason: ip);
      }
      for (final ip in [
        '1.2.3.4', '9.255.255.255', '100.63.0.1', '100.128.0.1', '172.15.0.1', '172.32.0.1', '192.167.0.1', //
        '223.255.255.255', '2a00:1450:4001::1', '2001:4860:4860::8888', '::ffff:1.2.3.4', '64:ff9b::1.2.3.4',
      ]) {
        expect(isPublic(InternetAddress(ip)), isTrue, reason: ip);
      }
    });
  });

  group('Laden', () {
    late HttpServer server;
    late void Function(HttpRequest request) serve;
    final asked = <HttpRequest>[];
    final dialed = <String>[];
    late Map<String, List<InternetAddress>> names;

    // die Seiten kommen vom eigenen Rechner, gewählt wird so, als läge der Name draußen
    WebRecipes site({Duration within = const Duration(seconds: 5)}) => WebRecipes(
      lookup: (host) async =>
          names[host] ?? (throw SocketException("Failed host lookup: '$host'", osError: const OSError('', 7))),
      dial: (at, _) {
        dialed.add(at.address);
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      },
      secure: (plain, _) async => plain,
      within: within,
    );

    Future<RecipeHitch?> hitch(Uri at, {Duration within = const Duration(seconds: 5)}) async {
      try {
        await site(within: within).fetch(at);
        return null;
      } on RecipeError catch (e) {
        return e.hitch;
      }
    }

    void answer(List<int> body, {String type = 'text/html; charset=utf-8', int status = 200}) =>
        serve = (request) => request.response
          ..statusCode = status
          ..headers.set(HttpHeaders.contentTypeHeader, type)
          ..add(body)
          ..close().ignore();

    void redirect(String Function(Uri asked) to, {int status = 302}) => serve = (request) => request.response
      ..statusCode = status
      ..headers.set(HttpHeaders.locationHeader, to(request.uri))
      ..close().ignore();

    List<int> saved(String file) => File('$pages/$file').readAsBytesSync();

    setUp(() async {
      // die Testumgebung beantwortet sonst jede Anfrage selbst mit 400
      HttpOverrides.global = null;
      asked.clear();
      dialed.clear();
      names = {
        'kochen.example': [outside],
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        asked.add(request);
        serve(request);
      });
    });
    tearDown(() => server.close(force: true));

    test('die Beispielseiten kommen als Entwurf an', () async {
      for (final (file, name, servings, ingredients, steps) in [
        ('01_text.html', 'Pfannkuchen & Apfelmus', 4, 4, 3),
        ('02_how_to_step.html', 'Linsensuppe', 3, 3, 3),
        ('03_how_to_section.html', 'Kartoffeln mit Quark', 2, 3, 5),
        ('04_graph.html', 'Tomatensalat', null, 2, 2),
        ('07_erst_kaputt_dann_lesbar.html', 'Brot mit Hummus', 1, 2, 0),
        ('08_leeres_rezept_dann_main_entity.html', '', null, 0, 1),
      ]) {
        answer(saved(file));
        final draft = await site().fetch(page);
        expect(
          (draft.name, draft.servings, draft.ingredients.length, draft.steps.length),
          (name, servings, ingredients, steps),
          reason: file,
        );
      }
      for (final file in ['05_ohne_rezept.html', '06_kaputtes_json.html']) {
        answer(saved(file));
        expect(await hitch(page), RecipeHitch.noRecipe, reason: file);
      }
    });

    test('eine Anfrage, die nichts über Mika oder die App sagt', () async {
      answer(saved('02_how_to_step.html'));
      await site().fetch(page);
      final headers = <String>{};
      asked.single.headers.forEach((name, _) => headers.add(name));
      expect(headers, {'host', 'accept-encoding'});
      expect(asked.single.headers.host, 'kochen.example');
      expect(dialed, ['1.2.3.4']);
    });

    test('kein HTML und eine leere Antwort: kein Rezept', () async {
      for (final type in ['application/pdf', 'image/jpeg', 'application/json']) {
        answer(saved('02_how_to_step.html'), type: type);
        expect(await hitch(page), RecipeHitch.noRecipe, reason: type);
      }
      answer(const []);
      expect(await hitch(page), RecipeHitch.noRecipe);
    });

    test('Sperre und Fehler der Seite', () async {
      for (final status in [401, 403, 404, 410, 429, 451, 500, 503]) {
        answer(saved('02_how_to_step.html'), status: status);
        expect(await hitch(page), RecipeHitch.closed, reason: '$status');
      }
    });

    test('3 MB gehen, ein Byte mehr nicht, auch nicht gepackt', () async {
      final soup = saved('02_how_to_step.html');
      List<int> padded(int size) => [...soup, ...List.filled(size - soup.length, 0x20)];
      answer(padded(3 << 20));
      expect((await site().fetch(page)).name, 'Linsensuppe');
      answer(padded((3 << 20) + 1));
      expect(await hitch(page), RecipeHitch.closed);

      final bomb = gzip.encode(Uint8List(30 << 20));
      expect(bomb.length, lessThan(3 << 20));
      serve = (request) => request.response
        ..headers.set(HttpHeaders.contentTypeHeader, 'text/html')
        ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
        ..add(bomb)
        ..close().ignore();
      expect(await hitch(page), RecipeHitch.closed);
    });

    test('schweigt die Seite oder tröpfelt sie, ist nach der Frist Schluss', () async {
      const soon = Duration(milliseconds: 300);
      serve = (_) {};
      expect(await hitch(page, within: soon), RecipeHitch.slow);

      late Timer drip;
      serve = (request) {
        request.response
          ..bufferOutput = false
          ..headers.set(HttpHeaders.contentTypeHeader, 'text/html');
        drip = Timer.periodic(const Duration(milliseconds: 50), (_) => request.response.write(' '));
        request.response.done.ignore();
      };
      expect(await hitch(page, within: soon), RecipeHitch.slow);
      drip.cancel();
    });

    test('drei Weiterleitungen gehen, vier nicht', () async {
      void chain(int length) => serve = (request) {
        final n = int.tryParse(request.uri.pathSegments.last) ?? 0;
        if (n < length) {
          request.response
            ..statusCode = [301, 302, 303, 307, 308][n]
            ..headers.set(HttpHeaders.locationHeader, '/${n + 1}');
        } else {
          request.response
            ..headers.set(HttpHeaders.contentTypeHeader, 'text/html')
            ..add(saved('02_how_to_step.html'));
        }
        request.response.close().ignore();
      };
      chain(3);
      expect((await site().fetch(page)).name, 'Linsensuppe');
      chain(4);
      expect(await hitch(page), RecipeHitch.closed);
    });

    test('nie ins Heimnetz oder aufs Handy, weder direkt noch weitergeleitet', () async {
      names.addAll({
        'router.example': [InternetAddress('192.168.178.1')],
        '192.168.178.1': [InternetAddress('192.168.178.1')],
        'localhost': [InternetAddress.loopbackIPv6, InternetAddress.loopbackIPv4],
        '::1': [InternetAddress.loopbackIPv6],
      });
      for (final host in ['router.example', '192.168.178.1', 'localhost', '[::1]']) {
        asked.clear();
        dialed.clear();
        expect(await hitch(Uri.parse('https://$host/')), RecipeHitch.closed, reason: host);
        expect(asked, isEmpty, reason: host);
        redirect((_) => 'https://$host/');
        expect(await hitch(page), RecipeHitch.closed, reason: host);
        expect(asked, hasLength(1), reason: host);
        expect(dialed, ['1.2.3.4'], reason: host);
      }
    });

    test('Weiterleitung auf http, eine andere Art Adresse, mit Passwort oder ins Leere: Schluss', () async {
      for (final to in [
        'http://kochen.example/',
        'file:///etc/hosts',
        'https://a:b@kochen.example/',
        'https://[',
        'https:///x',
      ]) {
        asked.clear();
        redirect((_) => to);
        expect(await hitch(page), RecipeHitch.closed, reason: to);
        expect(asked, hasLength(1), reason: to);
      }
      redirect((_) => 'https://kochen.example:70000/');
      expect(await hitch(page), RecipeHitch.closed);
      serve = (request) => request.response
        ..statusCode = 302
        ..close().ignore();
      expect(await hitch(page), RecipeHitch.closed);
    });

    test('zeigt ein Name nach drinnen und draußen, wird nur draußen gewählt', () async {
      names['kochen.example'] = [InternetAddress('192.168.178.1'), InternetAddress('::1'), outside];
      answer(saved('02_how_to_step.html'));
      await site().fetch(page);
      expect(dialed, ['1.2.3.4']);
    });

    test('geht eine Adresse nicht, kommt die nächste dran', () async {
      answer(saved('02_how_to_step.html'));
      final tried = <String>[];
      final draft = await WebRecipes(
        lookup: (_) async => [InternetAddress('2a00::1'), outside],
        dial: (at, _) {
          tried.add(at.address);
          if (at != outside) throw const SocketException('', osError: OSError('', 101));
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
        secure: (plain, _) async => plain,
      ).fetch(page);
      expect(draft.name, 'Linsensuppe');
      expect(tried, ['2a00::1', '1.2.3.4']);
    });

    test('nach der Frist wird nicht weiter gewählt, auch wenn der Handschlag stumm bleibt', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(silent.close);
      final lines = <Socket>[];
      silent.listen((socket) => lines.add(socket..listen((_) {})));
      final tried = <String>[];
      final site = WebRecipes(
        lookup: (_) async => [for (var n = 1; n < 10; n++) InternetAddress('1.2.3.$n')],
        dial: (at, _) {
          tried.add(at.address);
          return Socket.startConnect(InternetAddress.loopbackIPv4, silent.port);
        },
        within: const Duration(milliseconds: 300),
      );
      await expectLater(site.fetch(page), throwsA(isA<RecipeError>()));
      expect(lines, hasLength(1));
      lines.single.destroy();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(tried, ['1.2.3.1']);
    });

    test('nach der Frist wird auch ein Wählen abgebrochen, das noch läuft', () async {
      final cancelled = Completer<void>();
      final site = WebRecipes(
        lookup: (_) async => [outside, InternetAddress('1.2.3.5')],
        dial: (_, _) async => ConnectionTask.fromSocket(Completer<Socket>().future, cancelled.complete),
        within: const Duration(milliseconds: 100),
      );
      await expectLater(site.fetch(page), throwsA(isA<RecipeError>()));
      expect(cancelled.isCompleted, isTrue);
    });

    test('höchstens vier Adressen', () async {
      final tried = <String>[];
      final site = WebRecipes(
        lookup: (_) async => [for (var n = 1; n < 10; n++) InternetAddress('1.2.3.$n')],
        dial: (at, _) {
          tried.add(at.address);
          throw const SocketException('', osError: OSError('', 111));
        },
      );
      await expectLater(site.fetch(page), throwsA(isA<RecipeError>()));
      expect(tried, hasLength(4));
    });

    test('kommt der Name erst nach der Frist, wird nicht mehr gewählt', () async {
      final tried = <String>[];
      final site = WebRecipes(
        lookup: (_) => Future.delayed(const Duration(milliseconds: 200), () => [outside]),
        dial: (at, _) {
          tried.add(at.address);
          throw const SocketException('');
        },
        within: const Duration(milliseconds: 50),
      );
      await expectLater(site.fetch(page), throwsA(isA<RecipeError>()));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(tried, isEmpty);
    });

    test('Umlaut im Namen: ein eigener Satz, nichts wird nachgeschlagen', () async {
      expect(await hitch(linkIn('köche.example/suppe')!), RecipeHitch.umlaut);
      expect(dialed, isEmpty);
    });

    test('Flugmodus, keine Route, verweigert, unbekanntes Zertifikat', () async {
      names.clear();
      expect(await hitch(page), RecipeHitch.offline);
      for (final (Exception e, wanted) in [
        (const SocketException('', osError: OSError('', 101)), RecipeHitch.offline),
        (const SocketException('', osError: OSError('', 110)), RecipeHitch.slow),
        (const SocketException('', osError: OSError('', 111)), RecipeHitch.closed),
        (const HandshakeException(), RecipeHitch.closed),
      ]) {
        final broken = WebRecipes(lookup: (_) async => [outside], dial: (_, _) => Future.error(e));
        await expectLater(
          broken.fetch(page),
          throwsA(isA<RecipeError>().having((e) => e.hitch, 'hitch', wanted)),
          reason: '$e',
        );
      }
    });
  });
}
