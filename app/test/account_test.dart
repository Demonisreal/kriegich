import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';

import 'keystore.dart';

// so viel vom Server, wie eine Sitzung braucht; Tokens gelten einmal wie dort
class Sessions {
  var n = 0;
  String? refresh;
  String? access;
  final refreshes = <String>[];
  final logouts = <String>[];
  // je Aufruf von /v1/refresh: was stattdessen passiert
  final hitches = <FutureOr<http.Response?> Function()>[];
  // die Antwort kommt nicht an, gedreht ist das Token trotzdem
  var lost = 0;
  Completer<void>? hold;
  String? used;

  static http.Response reply(Object? json, [int status = 200]) => http.Response(jsonEncode(json), status);

  Map<String, Object?> _turn() {
    n++;
    return {'access_token': access = 'a$n', 'access_expires_in': 900, 'refresh_token': refresh = 'r$n'};
  }

  Future<http.Response> answer(http.Request request) async {
    final bearer = request.headers['Authorization']?.replaceFirst('Bearer ', '');
    switch (request.url.path) {
      case '/v1/login':
        return reply({'user_id': 'u', 'epoch': 'e1', 'tokens': _turn()});
      case '/v1/refresh':
        final token = (jsonDecode(request.body) as Map)['refresh_token'] as String;
        refreshes.add(token);
        await hold?.future;
        if (hitches.isNotEmpty) {
          if (await hitches.removeAt(0)() case final instead?) return instead;
        }
        if (token != refresh && token != used) return reply({'error': 'session_revoked'}, 401);
        used = token;
        final tokens = _turn();
        if (lost > 0) {
          lost--;
          throw http.ClientException('Connection closed');
        }
        return reply(tokens);
      case '/v1/logout':
        logouts.add(bearer!);
        return http.Response('', 204);
      default:
        return bearer == access ? http.Response('', 204) : reply({'error': 'unauthorized'}, 401);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Keystore store;
  late Sessions server;
  late DateTime now;
  late ApiClient api;
  late Account account;

  Account fresh() => Account(api, now: () => now, pauses: const [Duration.zero, Duration.zero]);

  setUp(() {
    store = Keystore()..plugIn();
    server = Sessions();
    now = DateTime.utc(2026, 12, 23, 10);
    api = ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.answer));
    account = fresh();
  });
  tearDown(() => store.unplug());

  Future<void> signIn() async {
    await account.login('a@example.org', 'pw', code: '123456');
    await account.keep();
  }

  Matcher refused(String code) => throwsA(isA<ApiError>().having((e) => e.code, 'code', code));

  test('gespeichert wird erst mit keep, und nur das Refresh-Token', () async {
    final session = await account.login('a@example.org', 'pw', code: '123456');
    expect((session.userId, session.keyCheck, session.epoch), ('u', null, 'e1'));
    expect(await account.access(), 'a1');
    expect(store.entries, isEmpty);
    await account.keep();
    expect(store.entries, {'sync_refresh': 'r1'});
    expect(server.refreshes, isEmpty);
  });

  test('nach dem Start holt es sich ein Token und behält es bis kurz vor Ablauf', () async {
    await signIn();
    account = fresh();
    expect(await account.access(), 'a2');
    expect(store.entries['sync_refresh'], 'r2');
    now = now.add(const Duration(minutes: 13, seconds: 59));
    expect(await account.access(), 'a2');
    now = now.add(const Duration(seconds: 1));
    expect(await account.access(), 'a3');
    expect(server.refreshes, ['r1', 'r2']);
  });

  test('zwei zugleich ergeben einen Refresh, auch wenn er scheitert', () async {
    await signIn();
    account = fresh();
    expect(await Future.wait([account.access(), account.access(), account.access()]), ['a2', 'a2', 'a2']);
    expect(server.refreshes, ['r1']);

    account = fresh();
    server.hitches.add(() => Sessions.reply({'error': 'too_many'}, 429));
    await Future.wait([
      expectLater(account.access(), refused('too_many')),
      expectLater(account.access(), refused('too_many')),
    ]);
    expect(server.refreshes, ['r1', 'r2']);
    expect(await account.access(), 'a3');
  });

  test('geht die Antwort verloren, fragt es gleich noch einmal mit demselben Token', () async {
    await signIn();
    account = fresh();
    server.lost = 2;
    expect(await account.access(), 'a4');
    expect(server.refreshes, ['r1', 'r1', 'r1']);
    expect(store.entries['sync_refresh'], 'r4');
    expect(await account.access(), 'a4');
  });

  test('ohne Netz, bei 5xx und bei kaputter Antwort bleibt die Anmeldung stehen', () async {
    await signIn();
    for (final (answer, matcher) in <(http.Response Function(), Matcher)>[
      (() => throw http.ClientException('weg'), throwsA(isA<Offline>())),
      (() => http.Response('<html>', 502), refused('internal')),
      (() => http.Response('{"access_token":', 200), refused(ApiError.garbled)),
      (() => http.Response('Anmelden', 401), refused(ApiError.garbled)),
      (() => Sessions.reply({'error': 'wartung'}, 503), refused('wartung')),
    ]) {
      account = fresh();
      server.hitches
        ..clear()
        ..addAll([answer, answer, answer]);
      await expectLater(account.access(), matcher);
      expect(store.entries['sync_refresh'], 'r1');
    }
    server.hitches.clear();
    expect(await account.access(), 'a2');
  });

  test('widerrufen: abgemeldet, das Token ist weg, ein zweites Mal fragt es nicht mehr', () async {
    await signIn();
    for (final code in ['session_revoked', 'refresh_invalid']) {
      store.entries['sync_refresh'] = 'r1';
      account = fresh();
      server.refreshes.clear();
      server.hitches.add(() => Sessions.reply({'error': code}, 401));
      await expectLater(account.access(), refused(code));
      expect(store.entries, isEmpty);
      await expectLater(account.access(), refused('refresh_invalid'));
      expect(server.refreshes, hasLength(1));
    }
  });

  test('ein unlesbarer Eintrag heißt nicht abgemeldet', () async {
    await signIn();
    account = fresh();
    store.sealed.add('sync_refresh');
    await expectLater(account.access(), throwsA(isA<KeyUnreadable>()));
    expect(server.refreshes, isEmpty);
    store.sealed.clear();
    expect(await account.access(), 'a2');
  });

  test('erst speichern, dann benutzen: klemmt der Keystore, bleibt das neue Token im Speicher', () async {
    await signIn();
    account = fresh();
    store.stuck.add('sync_refresh');
    await expectLater(account.access(), throwsA(isA<KeyUnreadable>()));
    store.stuck.clear();
    expect(await account.access(), 'a2');
    expect(store.entries['sync_refresh'], 'r2');
    expect(server.refreshes, ['r1']);
  });

  test('lehnt der Server das Token ab, einmal erneuern und noch einmal senden', () async {
    await signIn();
    server.access = 'anderes';
    await account.setKeyCheck('k');
    expect(server.refreshes, ['r1']);

    // auch das neue wird abgelehnt: dann ist Schluss
    var sent = 0;
    await expectLater(
      account.authed<void>((_) async {
        sent++;
        throw const ApiError('unauthorized');
      }),
      refused('unauthorized'),
    );
    expect(sent, 2);
    await expectLater(account.authed<void>((_) async => throw const ApiError('resync')), refused('resync'));
  });

  test('keep während eines Refresh speichert das neue Token', () async {
    await account.login('a@example.org', 'pw');
    now = now.add(const Duration(minutes: 20));
    server.hold = Completer();
    final access = account.access();
    final kept = account.keep();
    server.hold!.complete();
    expect(await access, 'a2');
    await kept;
    expect(store.entries['sync_refresh'], 'r2');
  });

  test('angemeldet heißt: ein Token liegt im Keystore, gefragt wird der Server dafür nicht', () async {
    expect(await account.signedIn(), isFalse);
    await account.login('a@example.org', 'pw');
    expect(await account.signedIn(), isFalse);
    await account.keep();
    expect(await account.signedIn(), isTrue);
    account = fresh();
    expect(await account.signedIn(), isTrue);
    store.sealed.add('sync_refresh');
    expect(await account.signedIn(), isFalse);
    store.sealed.clear();
    await account.signOut();
    expect(await account.signedIn(), isFalse);
    expect(server.refreshes, ['r1']);
  });

  test('abmelden: hier weg, dort beendet, auch ohne Netz', () async {
    await signIn();
    await account.signOut();
    expect(store.entries, isEmpty);
    expect(server.logouts, ['a1']);
    await expectLater(account.access(), refused('refresh_invalid'));

    await signIn();
    account = fresh();
    server.hitches.addAll(List.filled(3, () => throw http.ClientException('weg')));
    await account.signOut();
    expect(store.entries, isEmpty);
    expect(server.logouts, hasLength(1));
  });

  test('eine abgebrochene Anmeldung lässt die alte stehen', () async {
    await signIn();
    await account.login('a@example.org', 'pw');
    await account.signOut();
    expect(server.logouts, ['a2']);
    expect(store.entries, {'sync_refresh': 'r1'});
  });

  test('ein Refresh von vor der neuen Anmeldung überschreibt sie nicht', () async {
    await signIn();
    account = fresh();
    server.hold = Completer();
    final old = expectLater(account.access(), throwsA(isA<Offline>()));
    await pumpEventQueue();
    await account.login('a@example.org', 'pw');
    await account.keep();
    server
      ..used = 'r1'
      ..hold!.complete();
    await old;
    expect(await account.access(), 'a2');
    expect(store.entries['sync_refresh'], 'r2');
  });

  test('nichts nennt ein Token', () async {
    await signIn();
    expect('$account', "Instance of 'Account'");
  });
}
