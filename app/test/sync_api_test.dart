import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:schritt/sync/api.dart';

const secret = 'geheim-7731';
const push = PushReq(epoch: 'e', keyCheck: 'k', changes: []);
const pull = PullReq(epoch: 'e', keyCheck: 'k', cursor: 0);
const claim = ClaimReq(epoch: 'e', keyCheck: 'k', cursor: 9);

final models = <String, Map<String, Object?> Function(Object? json)>{
  'login_req': (json) => LoginReq.fromJson(json).toJson(),
  'session_resp': (json) => SessionResp.fromJson(json).toJson(),
  'refresh_req': (json) => RefreshReq.fromJson(json).toJson(),
  'tokens': (json) => Tokens.fromJson(json).toJson(),
  'key_check_req': (json) => KeyCheckReq.fromJson(json).toJson(),
  'push_req': (json) => PushReq.fromJson(json).toJson(),
  'push_resp': (json) => PushResp.fromJson(json).toJson(),
  'pull_req': (json) => PullReq.fromJson(json).toJson(),
  'pull_resp': (json) => PullResp.fromJson(json).toJson(),
  'error': (json) => ErrorResp.fromJson(json).toJson(),
  'meal_req': (json) => MealReq.fromJson(json).toJson(),
  'meal_resp': (json) => MealResp.fromJson(json).toJson(),
  'meal_guess_resp': (json) => MealResp.fromJson(json).toJson(),
  'recipe_req': (json) => RecipeReq.fromJson(json).toJson(),
  'recipe_resp': (json) => RecipeResp.fromJson(json).toJson(),
  'receipt_req': (json) => ReceiptReq.fromJson(json).toJson(),
  'receipt_resp': (json) => ReceiptResp.fromJson(json).toJson(),
  'flyer_req': (json) => FlyerReq.fromJson(json).toJson(),
  'image_req': (json) => ImageReq.fromJson(json).toJson(),
  'garment_resp': (json) => GarmentResp.fromJson(json).toJson(),
  'care_label_resp': (json) => CareLabelResp.fromJson(json).toJson(),
  'pack_resp': (json) => PackResp.fromJson(json).toJson(),
  'plant_req': (json) => PlantReq.fromJson(json).toJson(),
  'plant_species_resp': (json) => PlantResp.fromJson(json).toJson(),
  'plant_trouble_resp': (json) => PlantResp.fromJson(json).toJson(),
  'outfits_req': (json) => OutfitsReq.fromJson(json).toJson(),
  'outfits_resp': (json) => OutfitsResp.fromJson(json).toJson(),
  'outfit_check_req': (json) => OutfitCheckReq.fromJson(json).toJson(),
  'outfit_check_resp': (json) => OutfitCheckResp.fromJson(json).toJson(),
  'claim_req': (json) => ClaimReq.fromJson(json).toJson(),
  'claim_resp': (json) => ClaimResp.fromJson(json).toJson(),
  'passkey_new_resp': (json) => PasskeyTask.fromJson(json).toJson(),
  'passkey_save_req': (json) => PasskeyAnswer.fromJson(json).toJson(),
  'passkey_ask_resp': (json) => PasskeyTask.fromJson(json).toJson(),
  'passkey_login_req': (json) => PasskeyAnswer.fromJson(json).toJson(),
  'passkey_login_resp': (json) => PasskeySessionResp.fromJson(json).toJson(),
};

final pairModels = <String, Map<String, Object?> Function(Object? json)>{
  'pair_push_req': (json) => PairPushReq.fromJson(json).toJson(),
  'pair_push_resp': (json) => PairPushResp.fromJson(json).toJson(),
  'pair_pull_resp': (json) => PairPullResp.fromJson(json).toJson(),
};

Matcher refused(String code, [Duration? after]) =>
    throwsA(isA<ApiError>().having((e) => e.code, 'code', code).having((e) => e.retryAfter, 'retryAfter', after));

void main() {
  final asked = <http.Request>[];
  setUp(asked.clear);

  ApiClient api(FutureOr<http.Response> Function() answer) => ApiClient(
    Uri.parse('https://sicherung.example/app/'),
    client: () => MockClient((request) async {
      asked.add(request);
      return answer();
    }),
  );

  http.Response reply(Object? json, [int status = 200, Map<String, String> headers = const {}]) =>
      http.Response.bytes(utf8.encode(json is String ? json : jsonEncode(json)), status, headers: headers);

  Object? fixture(String name) => jsonDecode(File('../crates/api_types/fixtures/$name.json').readAsStringSync());

  group('Beispiele aus crates/api_types', () {
    final files = [
      for (final f in Directory('../crates/api_types/fixtures').listSync())
        f.uri.pathSegments.last.replaceFirst('.json', ''),
    ];

    test('jedes ist zugeordnet', () {
      expect(files, unorderedEquals(models.keys));
    });

    for (final name in models.keys) {
      test('$name kommt unverändert zurück', () => expect(models[name]!(fixture(name)), fixture(name)));
    }

    for (final (name, back) in [
      ('fridge_req', (Object? json) => ReceiptReq.fromJson(json).toJson()),
      ('fridge_resp', (Object? json) => FridgeResp.fromJson(json).toJson()),
      ('dishes_req', (Object? json) => DishesReq.fromJson(json).toJson()),
      ('dishes_resp', (Object? json) => DishesResp.fromJson(json).toJson()),
    ]) {
      test('$name vom Kühlschrank kommt unverändert zurück', () {
        final json = jsonDecode(File('../crates/api_types/fixtures_fridge/$name.json').readAsStringSync());
        expect(back(json), json);
      });
    }

    test('die Antwort zum Prospekt ist dieselbe Datei wie bei den Regeln', () {
      final json = jsonDecode(File('../crates/domain/fixtures/flyer/antwort.json').readAsStringSync());
      final flyer = FlyerResp.fromJson(json);
      expect(flyer.toJson(), json);
      final [butter, gouda] = flyer.offers;
      expect((butter.cents, butter.cardCents, butter.size, butter.basePer), (179, 149, 250, FlyerBase.kilo));
      expect((gouda.per, gouda.until?.day, gouda.fromWeekday), (FlyerPer.g100, 31, FlyerWeekday.tuesday));
      expect([for (final page in flyer.pages) (page.image, page.readable)], [(4, true), (5, false)]);

      final whole = ((json as Map)['offers'] as List).first as Map<String, Object?>;
      const must = {'image', 'raw', 'name', 'starts_at', 'for_packs', 'min_packs', 'per', 'sure'};
      for (final field in whole.keys) {
        final short = {...whole}..remove(field);
        if (must.contains(field)) {
          expect(() => FlyerRead.fromJson(short), throwsFormatException, reason: 'ohne $field');
        } else {
          expect(FlyerRead.fromJson({...whole, field: null}).toJson(), short, reason: 'ohne $field');
        }
        expect(() => FlyerRead.fromJson({...whole, field: const <Object?>[]}), throwsFormatException, reason: field);
      }
    });

    test('ein Pflichtfeld weniger oder mit falschem Typ fällt auf, ein unbekanntes nicht', () {
      const optional = {
        'login_req': {'code'},
        'session_resp': {'key_check'},
        'pull_req': {'limit'},
        'error': {'retry_after'},
        'meal_resp': {'ref', 'portions'},
        'meal_guess_resp': {'kcal_low', 'kcal_high', 'protein', 'fat', 'carbs', 'parts'},
        'recipe_resp': {'servings'},
        'receipt_resp': {'shop', 'date', 'time', 'number', 'total_cents'},
        'garment_resp': {'name', 'part', 'warmth', 'color', 'formal', 'delicate'},
        'care_label_resp': {'care'},
        'pack_resp': {
          'name', 'kcal100', 'protein100', 'fat100', 'carbs100', 'pack_amount', 'pack_unit', 'piece_g', 'piece_word', //
        },
        'passkey_login_resp': {'key_check'},
      };
      for (final name in models.keys) {
        final whole = fixture(name) as Map<String, Object?>;
        expect(models[name]!({...whole, 'neu': 1}), whole);
        for (final field in whole.keys) {
          final short = {...whole}..remove(field);
          if (optional[name]?.contains(field) ?? false) {
            expect(models[name]!(short), short);
          } else {
            expect(() => models[name]!(short), throwsFormatException, reason: '$name ohne $field');
            expect(() => models[name]!({...whole, field: 1.5}), throwsFormatException, reason: '$name, $field');
          }
        }
      }
    });

    test('ein Feld mit falschem Typ fällt auch in Listen und bei Freiwilligem auf', () {
      for (final broken in [
        () => GarmentResp.fromJson(const {'warmth': 'warm'}),
        () => GarmentResp.fromJson(const {'delicate': 1}),
        () => OutfitsResp.fromJson(const {
          'outfits': [
            {
              'numbers': [1],
              'why': 'Ja.',
              'style': '8',
            },
          ],
        }),
        () => CareLabelResp.fromJson(const {'care': 30}),
        () => PackResp.fromJson(const {'table': true, 'kcal100': '412'}),
        () => PackResp.fromJson(const {'table': true, 'pack_unit': 150}),
        () => PlantReq.fromJson(const {'image': 'x', 'mode': 'essbar'}),
        () => FlyerReq.fromJson(const {
          'images': [
            {'image': 1, 'part': '1', 'jpeg': 'x'},
          ],
        }),
        () => FlyerPage.fromJson(const {
          'image': 1,
          'readable': true,
          'until': {'day': 2},
        }),
        () => PlantResp.fromJson(const {
          'species': <Object?>[],
          'checks': [1],
        }),
        () => PlantResp.fromJson(const {
          'species': [
            {'name': 'Einblatt', 'summer_days': 'fünf'},
          ],
          'checks': <Object?>[],
        }),
        () => OutfitsResp.fromJson(const {
          'outfits': [
            {
              'numbers': [1, '2'],
              'why': 'Passt.',
            },
          ],
        }),
        () => OutfitsResp.fromJson(const {
          'outfits': [
            {
              'numbers': [1, 2],
            },
          ],
        }),
        () => OutfitsReq.fromJson(const {
          'pieces': <Object?>[],
          'avoid': [1],
        }),
      ]) {
        expect(broken, throwsFormatException);
      }
    });

    test('eine Packung ohne alles außer table, auch wenn der Rest als null dasteht', () {
      final bare = PackResp.fromJson(const {'table': false, 'name': null, 'kcal100': null, 'pack_unit': null});
      expect(bare.toJson(), {'table': false});
    });

    test('Passkeys behalten die Reihenfolge, so bekommt der Passwortmanager genau das vom Server', () {
      for (final name in models.keys.where((n) => n.startsWith('passkey_'))) {
        expect(jsonEncode(models[name]!(fixture(name))), jsonEncode(fixture(name)), reason: name);
      }
    });

    test('ein unbekannter Ablehnungsgrund lässt nur den Eintrag liegen', () {
      final one = PushResult.fromJson({'id': 'a', 'status': 'rejected', 'reason': 'quota'});
      expect((one.status, one.reason), (PushStatus.rejected, Reason.invalid));
      expect(() => PushResult.fromJson({'id': 'a', 'status': 'vielleicht'}), throwsFormatException);
    });
  });

  group('Zu zweit', () {
    Object? pair(String name) => jsonDecode(File('../crates/api_types/fixtures_pair/$name.json').readAsStringSync());

    test('die Beispiele kommen unverändert zurück, ein Pflichtfeld weniger fällt auf', () {
      for (final MapEntry(key: name, value: model) in pairModels.entries) {
        final whole = pair(name)! as Map<String, Object?>;
        expect(model({...whole, 'neu': 1}), whole, reason: name);
        for (final field in whole.keys) {
          expect(() => model({...whole}..remove(field)), throwsFormatException, reason: '$name ohne $field');
        }
      }
      expect(() => PairResult.fromJson(const {'id': 'a', 'status': 'vielleicht'}), throwsFormatException);
    });

    test('jeder Weg schickt genau sein Beispiel, beitreten geht ohne Marke', () async {
      final join = pair('pair_join_req')! as Map<String, Object?>;
      final hash = join['token_hash']! as String;
      await api(() => reply('', 204)).pairNew('zugang', markHash: hash);
      await api(() => reply('', 204)).pairInvite('marke', secretHash: hash);
      await api(() => reply('', 204)).pairJoin(secret: join['secret']! as String, markHash: hash);
      await api(() => reply(pair('pair_push_resp'))).pairPush('marke', PairPushReq.fromJson(pair('pair_push_req')));
      await api(() => reply(pair('pair_pull_resp'))).pairPull('marke', 16);
      await api(() => reply('', 204)).pairLeave('marke');
      expect(
        [for (final r in asked) '${r.method} ${r.url.path}'],
        [
          for (final way in ['new', 'invite', 'join', 'push', 'pull', 'leave']) 'POST /app/v1/pair/$way',
        ],
      );
      expect(
        [for (final r in asked) r.headers['Authorization']],
        ['Bearer zugang', 'Bearer marke', null, 'Bearer marke', 'Bearer marke', 'Bearer marke'],
      );
      expect(
        [for (final r in asked.take(5)) jsonDecode(r.body)],
        [
          for (final name in ['new', 'invite', 'join', 'push', 'pull']) pair('pair_${name}_req'),
        ],
      );
    });
  });

  group('Anfragen', () {
    test('Weg, Methode, Token und Inhalt', () async {
      final session = fixture('session_resp');
      await api(() => reply(session)).login(const LoginReq(email: 'a@example.org', password: 'pw', recoveryCode: 'rc'));
      await api(() => reply(fixture('tokens'))).refresh('r1');
      await api(() => reply('', 204)).logout('a1');
      await api(() => reply('', 204)).putKeyCheck('a1', 'k');
      await api(() => reply(fixture('push_resp'))).push('a1', push);
      await api(() => reply(fixture('pull_resp'))).pull('a1', pull);
      await api(() => reply({'epoch': 'neu'})).claim('a1', claim);
      await api(() => reply(fixture('meal_resp'))).meal('a1', MealReq.fromJson(fixture('meal_req')));
      final photo = ImageReq.fromJson(fixture('image_req'));
      await api(() => reply(fixture('garment_resp'))).garment('a1', photo);
      await api(() => reply(fixture('care_label_resp'))).careLabel('a1', photo);
      await api(() => reply(fixture('pack_resp'))).pack('a1', photo);
      await api(() => reply(fixture('plant_species_resp'))).plant('a1', PlantReq.fromJson(fixture('plant_req')));
      await api(() => reply(fixture('recipe_resp'))).recipe('a1', RecipeReq.fromJson(fixture('recipe_req')));
      await api(() => reply(fixture('receipt_resp'))).receipt('a1', ReceiptReq.fromJson(fixture('receipt_req')));
      await api(() => reply({'pages': <Object?>[], 'offers': <Object?>[]}))
          .flyer('a1', FlyerReq.fromJson(fixture('flyer_req')));
      await api(() => reply(fixture('outfits_resp'))).outfits('a1', OutfitsReq.fromJson(fixture('outfits_req')));
      await api(() => reply(fixture('outfit_check_resp')))
          .outfitCheck('a1', OutfitCheckReq.fromJson(fixture('outfit_check_req')));

      expect(
        [for (final r in asked) '${r.method} ${r.url}'],
        [
          for (final way in [
            'POST v1/login', 'POST v1/refresh', 'POST v1/logout', 'PUT v1/key_check', //
            'POST v1/sync/push', 'POST v1/sync/pull', 'POST v1/sync/claim', 'POST v1/ai/meal',
            'POST v1/ai/garment', 'POST v1/ai/care-label', 'POST v1/ai/pack', 'POST v1/ai/plant', 'POST v1/ai/recipe',
            'POST v1/ai/receipt', 'POST v1/ai/flyer', 'POST v1/ai/outfits', 'POST v1/ai/outfit-check',
          ])
            way.replaceFirst(' ', ' https://sicherung.example/app/'),
        ],
      );
      expect([for (final r in asked) r.headers['Authorization']], [null, null, ...List.filled(15, 'Bearer a1')]);
      expect(asked.map((r) => r.followRedirects), everyElement(isFalse));
      expect(
        [for (final r in asked) r.body.isEmpty ? null : jsonDecode(r.body)],
        [
          {'email': 'a@example.org', 'password': 'pw', 'recovery_code': 'rc'},
          {'refresh_token': 'r1'},
          null,
          {'key_check': 'k'},
          push.toJson(),
          pull.toJson(),
          claim.toJson(),
          fixture('meal_req'),
          fixture('image_req'),
          fixture('image_req'),
          fixture('image_req'),
          fixture('plant_req'),
          fixture('recipe_req'),
          fixture('receipt_req'),
          fixture('flyer_req'),
          fixture('outfits_req'),
          fixture('outfit_check_req'),
        ],
      );
      for (final r in asked.where((r) => r.body.isNotEmpty)) {
        expect(r.headers['Content-Type'], startsWith('application/json'));
      }
    });

    test('Passkey: anlegen mit Token, anmelden ohne', () async {
      await api(() => reply(fixture('passkey_new_resp'))).passkeyNew('a1');
      await api(() => reply('', 204)).passkeySave('a1', PasskeyAnswer.fromJson(fixture('passkey_save_req')));
      await api(() => reply(fixture('passkey_ask_resp'))).passkeyAsk();
      final login = PasskeyAnswer.fromJson(fixture('passkey_login_req'));
      final welcome = await api(() => reply(fixture('passkey_login_resp'))).passkeyLogin(login);
      expect((welcome.email, welcome.session.tokens.accessExpiresIn), ('test@example.org', 900));
      expect(
        [for (final r in asked) (r.method, r.url.path, r.headers['Authorization'])],
        [
          ('POST', '/app/v1/passkey/new', 'Bearer a1'),
          ('POST', '/app/v1/passkey/save', 'Bearer a1'),
          ('POST', '/app/v1/passkey/ask', null),
          ('POST', '/app/v1/passkey/login', null),
        ],
      );
      expect(
        [for (final r in asked) r.body.isEmpty ? null : jsonDecode(r.body)],
        [null, fixture('passkey_save_req'), null, fixture('passkey_login_req')],
      );
    });
  });

  group('Fehler', () {
    Future<void> asks(FutureOr<http.Response> Function() answer) => api(answer).push('a1', push);

    test('Codes des Servers kommen an, auch unbekannte', () async {
      for (final (status, code) in [
        (401, 'unauthorized'), (409, 'resync'), (409, 'key_mismatch'), (409, 'taken_over'), (409, 'behind'), //
        (413, 'too_large'), (429, 'too_many'), (500, 'internal'), (418, 'gibt_es_noch_nicht'), //
      ]) {
        await expectLater(asks(() => reply({'error': code}, status)), refused(code));
      }
    });

    test('Wartezeit aus der Antwort oder aus dem Kopf', () async {
      final told = fixture('error');
      await expectLater(asks(() => reply(told, 429)), refused('too_many', const Duration(minutes: 9)));
      await expectLater(
        asks(() => reply('voll', 429, {'retry-after': '30'})),
        refused('too_many', const Duration(seconds: 30)),
      );
      for (final odd in ['-5', 'Wed, 23 Dec 2026 10:00:00 GMT']) {
        await expectLater(asks(() => reply('voll', 429, {'retry-after': odd})), refused('too_many'));
      }
      await expectLater(asks(() => reply({'error': 'too_many', 'retry_after': 'bald'}, 429)), refused('too_many'));
    });

    test('antwortet etwas vor dem Server, entscheidet der Status, und niemand gilt als abgemeldet', () async {
      for (final (status, code) in [
        (302, ApiError.garbled), (401, ApiError.garbled), (404, ApiError.garbled), (413, 'too_large'), //
        (502, 'internal'), (503, 'internal'), //
      ]) {
        await expectLater(asks(() => reply('<html>$secret</html>', status)), refused(code), reason: '$status');
        await expectLater(asks(() => reply({'error': 'Token $secret'}, status)), refused(code), reason: '$status');
      }
    });

    test('kaputtes oder fremdes JSON bei 200', () async {
      for (final odd in ['', '{"results":', '[]', 'null', '{"results":[{"id":1}]}', '<html>']) {
        await expectLater(asks(() => reply(odd)), refused(ApiError.garbled), reason: odd);
      }
      await expectLater(asks(() => http.Response.bytes([0xff, 0xfe], 200)), refused(ApiError.garbled));
    });

    test('Netz weg', () async {
      for (final gone in [
        const SocketException('Failed host lookup'),
        const HandshakeException(),
        http.ClientException('Connection closed'),
      ]) {
        await expectLater(asks(() => throw gone), throwsA(isA<Offline>()));
      }
    });

    test('ein Zertifikat, das nicht gilt, ist etwas anderes als kein Netz', () async {
      const expired = HandshakeException('', OSError('CERTIFICATE_VERIFY_FAILED: certificate has expired'));
      await expectLater(asks(() => throw expired), throwsA(isA<Untrusted>()));
      await expectLater(asks(() => throw const HandshakeException()), throwsA(isNot(isA<Untrusted>())));
    });

    test('die Uhr des Servers kommt mit, wenn sie lesbar ist', () async {
      Future<DateTime?> clockOf(Map<String, String> head) async {
        try {
          await asks(() => reply({'error': 'bad_login'}, 401, head));
        } on ApiError catch (e) {
          return e.at;
        }
        return fail('kein Fehler');
      }

      expect(await clockOf({'date': 'Wed, 23 Dec 2026 10:00:00 GMT'}), DateTime.utc(2026, 12, 23, 10));
      expect(await clockOf({'date': 'gestern'}), isNull);
      expect(await clockOf({}), isNull);
    });

    test('kein Fehler nennt Token, Passwort oder E-Mail', () async {
      Future<void> login(ApiClient api) =>
          api.login(const LoginReq(email: '$secret@example.org', password: secret, code: secret));
      for (final answer in <http.Response Function()>[
        () => reply({'error': 'bad_login', 'email': secret}, 401),
        () => reply({'error': secret}, 400),
        () => reply(secret),
        () => reply({'user_id': secret}),
        () => throw http.ClientException(secret, Uri.parse('https://example.org/$secret')),
      ]) {
        final e = await login(api(answer)).then<Object?>((_) => null, onError: (Object e) => e);
        expect(e, isNotNull);
        expect('$e', isNot(contains(secret)));
      }
      for (final model in [
        const LoginReq(email: secret, password: secret),
        const Tokens(accessToken: secret, accessExpiresIn: 900, refreshToken: secret),
        const KeyCheckReq(keyCheck: secret),
      ]) {
        expect('$model', isNot(contains(secret)));
      }
    });
  });

  group('mit einem echten Server', () {
    late HttpServer server;
    late ApiClient api;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      api = ApiClient(
        Uri.parse('http://127.0.0.1:${server.port}/'),
        within: const Duration(milliseconds: 400),
        syncWithin: const Duration(milliseconds: 400),
      );
    });
    tearDown(() => server.close(force: true));

    test('eine Seite Umlaute kommt heil an', () async {
      server.listen((r) async {
        final sent = jsonDecode(await utf8.decodeStream(r)) as Map<String, Object?>;
        expect(sent['email'], 'jörg@example.org');
        r.response.write(jsonEncode(fixture('session_resp')));
        await r.response.close();
      });
      final session = await api.login(const LoginReq(email: 'jörg@example.org', password: 'pw'));
      expect(session.toJson(), fixture('session_resp'));
    });

    test('keine Antwort in der Zeit und Server aus', () async {
      server.listen((r) => r.drain<void>().ignore());
      await expectLater(api.refresh('r1'), throwsA(isA<NoAnswer>()));

      await server.close(force: true);
      await expectLater(api.refresh('r1'), throwsA(isA<Offline>().having((e) => e is NoAnswer, 'NoAnswer', isFalse)));
    });

    test('abgerissen ist Offline, endlos ist garbled', () async {
      server.listen((r) async {
        if (r.uri.path == '/v1/refresh') {
          r.response.contentLength = 500;
          final socket = await r.response.detachSocket();
          socket.write('{"access_token":');
          await socket.flush();
          socket.destroy();
        } else {
          r.response.write(jsonEncode(fixture('pull_resp')) + ' ' * (9 << 20));
          await r.response.close().catchError((_) => null);
        }
      });
      await expectLater(api.refresh('r1'), throwsA(isA<Offline>()));
      final slow = ApiClient(Uri.parse('http://127.0.0.1:${server.port}/'));
      await expectLater(slow.pull('a1', pull), refused(ApiError.garbled));
    });

    test('ein abgebrochenes Foto ist Offline, und der Server merkt es', () async {
      final asked = Completer<void>();
      final gone = Completer<void>();
      server.listen((r) async {
        await r.drain<void>();
        final socket = await r.response.detachSocket(writeHeaders: false);
        socket.listen((_) {}, onDone: gone.complete);
        asked.complete();
      });
      final stop = Completer<void>();
      final seen = api.meal('a1', MealReq.fromJson(fixture('meal_req')), stop: stop.future);
      await asked.future;
      stop.complete();
      await expectLater(seen, throwsA(isA<Offline>()));
      await gone.future.timeout(const Duration(seconds: 5));
    });

    test('schon vorher abgebrochen geht kein Foto hinaus', () async {
      final bodies = <int>[];
      server.listen((r) async {
        try {
          bodies.add(await r.fold(0, (sum, piece) => sum + piece.length));
        } on HttpException {
          // abgerissen, bevor etwas ankam
        }
      });
      final req = MealReq(image: 'A' * 100000, pots: const []);
      await expectLater(api.meal('a1', req, stop: Future.value()), throwsA(isA<Offline>()));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(bodies, isEmpty);
    });

    test('ein Zeilenumbruch im Token wird nicht zur Meldung', () async {
      server.listen((r) => r.response.close());
      final e = await api.logout('$secret\r\nX: 1').then<Object?>((_) => null, onError: (Object e) => e);
      expect(e, isA<ApiError>());
      expect('$e', isNot(contains(secret)));
    });
  });

  test('ohne Adresse im Bau gibt es keinen Server, ohne https nur beim Entwickeln', () {
    expect(serverBase(serverUrl), isNull);
    expect(serverBase('https://sicherung.example/app', debug: false), Uri.parse('https://sicherung.example/app/'));
    expect(serverBase('http://10.0.2.2:8080', debug: true), Uri.parse('http://10.0.2.2:8080/'));
    expect(serverBase('http://10.0.2.2:8080', debug: false), isNull);
  });
}
