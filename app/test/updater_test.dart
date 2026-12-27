import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/update/release.dart';
import 'package:schritt/update/sha256.dart';
import 'package:schritt/update/updater.dart';

String sum(List<int> bytes) => (Sha256()..add(bytes)).close();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('schritt/update');

  final apk = Uint8List.fromList([for (var i = 0; i < 300000; i++) i * 7 % 251]);
  Map<String, Object?> stand([Map<String, Object?> other = const {}]) => {
    'code': 13,
    'schema': 1,
    'name': '1.0.13',
    'file': 'schritt-13.apk',
    'size': apk.length,
    'sha256': sum(apk),
    'news': ['Der Verlauf lädt schneller.'],
    ...other,
  };
  Release parse(Map<String, Object?> json) => readStand(utf8.encode(jsonEncode(json)));
  Matcher fails(Hitch hitch) => throwsA(isA<UpdateError>().having((e) => e.hitch, 'hitch', hitch));

  test('Sha256 gegen die Beispiele aus FIPS 180-4 und sha256sum', () async {
    expect(sum([]), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(sum(ascii.encode('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(
      sum(ascii.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq')),
      '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    );
    final dir = Directory.systemTemp.createTempSync('schritt_sha_');
    final rnd = Random(3);
    for (final n in [55, 56, 63, 64, 65, 119, 120, 100003]) {
      final bytes = [for (var i = 0; i < n; i++) rnd.nextInt(256)];
      final f = File('${dir.path}/$n')..writeAsBytesSync(bytes);
      final sha = Sha256()
        ..add(bytes.sublist(0, n ~/ 3))
        ..add(bytes.sublist(n ~/ 3));
      expect(sha.close(), (Process.runSync('sha256sum', [f.path]).stdout as String).split(' ').first, reason: '$n');
    }
    dir.deleteSync(recursive: true);
  });

  group('stand.json', () {
    test('eine vollständige Datei wird gelesen', () {
      final release = parse(stand());
      expect((release.code, release.name, release.file, release.size), (13, '1.0.13', 'schritt-13.apk', apk.length));
      expect(release.news, ['Der Verlauf lädt schneller.']);
      expect(parse(stand({'size': 48211002})).mb, 46);
    });

    test('Kaputtes und Fremdes wird abgelehnt', () {
      for (final other in <Map<String, Object?>>[
        {'code': '13'},
        {'code': 0},
        {'code': null},
        {'file': '../schritt-13.apk'},
        {'file': 'https://example.com/schritt-13.apk'},
        {'file': 'schritt-13.apk\n'},
        {'file': 'schritt-12.apk'},
        {'file': 'schritt.apk'},
        {'size': 0},
        {'size': 300 * 1024 * 1024 + 1},
        {'size': 1.5},
        {'sha256': 'ab'},
        {'sha256': 'g' * 64},
        {'name': ''},
        {'name': '1.0.13 <b>'},
      ]) {
        expect(() => parse(stand(other)), throwsFormatException, reason: '$other');
      }
      for (final text in ['', '[]', '{', '"Kriegich"', 'null']) {
        expect(() => readStand(utf8.encode(text)), throwsFormatException, reason: text);
      }
      expect(() => readStand([0xff, 0xfe]), throwsFormatException);
      expect(() => parse(stand({'news': 'x' * maxStand})), throwsFormatException);
    });

    test('zu viele, zu lange oder fehlende Neuigkeiten halten kein Update auf', () {
      final long = parse(
        stand({
          'news': [7, '', 'ü' * 500, for (var i = 0; i < 20; i++) 'Zeile $i'],
        }),
      );
      expect(long.news, hasLength(10));
      expect(long.news.first.runes.length, 200);
      expect(parse(stand({'news': null})).news, isEmpty);
    });
  });

  test('Adresse: leer heißt aus, http nur im Debug-Build', () {
    expect(updateBase(''), isNull);
    expect(updateBase('http://10.0.2.2:8000/x/', debug: false), isNull);
    expect(updateBase('ftp://example.com/', debug: true), isNull);
    expect(updateBase('http://10.0.2.2:8000/x/', debug: true).toString(), 'http://10.0.2.2:8000/x/');
    expect(updateBase('https://example.com/abc', debug: false).toString(), 'https://example.com/abc/');
  });

  group('WebUpdater', () {
    late HttpServer server;
    late Directory dir;
    late WebUpdater web;
    late void Function(HttpRequest request) serve;
    final asked = <String>[];
    final calls = <MethodCall>[];
    PlatformException? refuse;

    setUp(() async {
      // die Testumgebung beantwortet sonst jede Anfrage selbst mit 400
      HttpOverrides.global = null;
      FlutterSecureStorage.setMockInitialValues({});
      asked.clear();
      calls.clear();
      refuse = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      serve = (request) {
        final reply = request.response;
        if (request.uri.path == '/x/stand.json') {
          reply.write(jsonEncode(stand()));
        } else {
          reply.contentLength = apk.length;
          reply.add(apk);
        }
        reply.close().ignore();
      };
      server.listen((request) {
        asked.add(request.uri.path);
        serve(request);
      });
      dir = Directory.systemTemp.createTempSync('schritt_update_');
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'state') return {'code': 12, 'mayInstall': true, 'metered': false, 'wakeSoon': false};
        if (call.method == 'install' && refuse != null) throw refuse!;
        return null;
      });
      web = WebUpdater(
        Uri.parse('http://127.0.0.1:${server.port}/x/'),
        dir: () async => dir,
        answerWithin: const Duration(milliseconds: 400),
        quietFor: const Duration(milliseconds: 400),
      );
    });
    tearDown(() async {
      await server.close(force: true);
      messenger.setMockMethodCallHandler(channel, null);
      dir.deleteSync(recursive: true);
    });

    List<String> files() => [for (final f in dir.listSync()) f.uri.pathSegments.last]..sort();
    final release = parse(stand());

    test('suchen liest stand.json und merkt sich Zeitpunkt und Version', () async {
      expect((await web.check()).code, 13);
      await pumpEventQueue();
      final kept = await const FlutterSecureStorage().readAll();
      expect(DateTime.parse(kept['update_searched']!).difference(DateTime.now()).inMinutes, 0);
      expect(kept['update_shown'], '13');
    });

    test('stand.json und APK kommen ungepackt', () async {
      final wants = <String?>[];
      final plain = serve;
      serve = (request) {
        wants.add(request.headers.value(HttpHeaders.acceptEncodingHeader));
        plain(request);
      };
      await web.download(await web.check(), (_) {});
      expect(wants, ['identity', 'identity']);
    });

    test('kaputte Antwort, zu große Antwort, 404', () async {
      serve = (request) => request.response
        ..write('<html>')
        ..close().ignore();
      await expectLater(web.check(), fails(Hitch.garbled));
      serve = (request) => request.response
        ..add(Uint8List(maxStand + 1))
        ..close().ignore();
      await expectLater(web.check(), fails(Hitch.garbled));
      serve = (request) => request.response
        ..statusCode = 404
        ..close().ignore();
      await expectLater(web.check(), fails(Hitch.server));
    });

    test('einer Weiterleitung wird nicht gefolgt', () async {
      serve = (request) => request.response
        ..statusCode = 302
        ..headers.set('location', '/anderswo/stand.json')
        ..close().ignore();
      await expectLater(web.check(), fails(Hitch.server));
      expect(asked, ['/x/stand.json']);
    });

    test('Server antwortet nicht oder ist weg, kein Netz ist etwas anderes', () async {
      serve = (request) {};
      await expectLater(web.check(), fails(Hitch.server));
      await server.close(force: true);
      await expectLater(web.check(), fails(Hitch.server));
      final nowhere = WebUpdater(Uri.parse('https://Kriegich.invalid/'), dir: () async => dir);
      await expectLater(nowhere.check(), fails(Hitch.offline));
    });

    test('laden meldet den Fortschritt und legt die fertige Datei ab', () async {
      final seen = <int>[];
      await web.download(release, seen.add);
      expect(seen, isNotEmpty);
      expect(seen.last, apk.length);
      expect(seen, orderedEquals([...seen]..sort()));
      expect(files(), ['schritt-13.apk']);
      expect(File('${dir.path}/schritt-13.apk').readAsBytesSync(), apk);
      expect(await web.loaded(release), isTrue);
      File('${dir.path}/schritt-13.apk').writeAsBytesSync([...apk]..[5] ^= 1);
      expect(await web.loaded(release), isFalse);
    });

    test('Abbruch, Stille, falsche Summe und zu viele Bytes lassen nichts liegen', () async {
      serve = (request) async {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.add(ascii.encode('HTTP/1.1 200 OK\r\ncontent-length: ${apk.length}\r\n\r\n'));
        socket.add(apk.sublist(0, 5000));
        await socket.flush();
        socket.destroy();
      };
      await expectLater(web.download(release, (_) {}), fails(Hitch.cut));
      expect(files(), isEmpty);

      serve = (request) async {
        request.response.contentLength = apk.length;
        request.response.add(apk.sublist(0, 5000));
        await request.response.flush();
      };
      await expectLater(web.download(release, (_) {}), fails(Hitch.cut));
      expect(files(), isEmpty);

      serve = (request) => request.response
        ..add([...apk]..[9] ^= 1)
        ..close().ignore();
      await expectLater(web.download(release, (_) {}), fails(Hitch.checksum));
      expect(files(), isEmpty);

      serve = (request) => request.response
        ..add([...apk, 1])
        ..close().ignore();
      await expectLater(web.download(release, (_) {}), fails(Hitch.checksum));
      expect(files(), isEmpty);
    });

    test('ein Schreibfehler heißt: zu wenig Platz', () async {
      // ein Ordner an dieser Stelle lässt sich nicht beschreiben
      Directory('${dir.path}/schritt-13.apk.part').createSync();
      await expectLater(web.download(release, (_) {}), fails(Hitch.noSpace));
    });

    test('Aufräumen: halbe und schon installierte weg, die neue und Fremdes bleiben', () async {
      for (final name in [
        'schritt-11.apk',
        'schritt-12.apk',
        'schritt-13.apk',
        'schritt-13.apk.part',
        'Kriegich-a.pdf',
      ]) {
        File('${dir.path}/$name').writeAsStringSync('x');
      }
      await web.tidy();
      expect(files(), ['Kriegich-a.pdf', 'schritt-13.apk']);
    });

    test('installieren reicht Pfad und Summe weiter und übersetzt die Fehler', () async {
      await web.install(release);
      expect(calls.last.arguments, {'path': '${dir.path}/schritt-13.apk', 'sha256': release.sha256});

      for (final (code, hitch) in [
        ('wakeSoon', Hitch.wakeSoon),
        ('notAllowed', Hitch.notAllowed),
        ('noSpace', Hitch.noSpace),
        ('failed', Hitch.failed),
      ]) {
        refuse = PlatformException(code: code);
        await expectLater(web.install(release), fails(hitch));
      }
      File('${dir.path}/schritt-13.apk').writeAsStringSync('kaputt');
      refuse = PlatformException(code: 'checksum');
      await expectLater(web.install(release), fails(Hitch.checksum));
      expect(files(), isEmpty);
    });

    test('Ergebnis aus Kotlin: abgebrochen ist kein Fehler, nur blocked und failed nennen Androids Text', () async {
      final told = <UpdateError?>[];
      final sub = web.outcomes.listen(told.add);
      for (final status in ['success', 'aborted', 'noSpace', 'wakeSoon', 'blocked', 'failed']) {
        await messenger.handlePlatformMessage(
          'schritt/update',
          const StandardMethodCodec().encodeMethodCall(MethodCall('result', {'status': status, 'message': '2: Text'})),
          (_) {},
        );
      }
      await pumpEventQueue();
      await sub.cancel();
      expect(
        [for (final e in told) (e?.hitch, e?.detail)],
        [
          (null, null),
          (Hitch.noSpace, null),
          (Hitch.wakeSoon, null),
          (Hitch.blocked, '2: Text'),
          (Hitch.failed, '2: Text'),
        ],
      );
    });
  });
}
