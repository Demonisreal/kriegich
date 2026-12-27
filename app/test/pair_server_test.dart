import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/pair/ledger.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/api.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_server.dart';
import 'pair_test.dart' show Phone, pairDb;

// läuft nur gegen einen eigenen Testserver: SCHRITT_PROBESERVER=http://127.0.0.1:18080, SCHRITT_PROBEMARKE=<Zugang>
final _probe = Platform.environment['SCHRITT_PROBESERVER'];

class _Server extends FakeServer {
  final _api = ApiClient(Uri.parse('$_probe/'));

  @override
  Future<void> pairNew(String access, {required String markHash}) =>
      _api.pairNew(Platform.environment['SCHRITT_PROBEMARKE']!, markHash: markHash);

  @override
  Future<void> pairInvite(String mark, {required String secretHash}) => _api.pairInvite(mark, secretHash: secretHash);

  @override
  Future<void> pairJoin({required String secret, required String markHash}) =>
      _api.pairJoin(secret: secret, markHash: markHash);

  @override
  Future<PairPushResp> pairPush(String mark, PairPushReq req) => _api.pairPush(mark, req);

  @override
  Future<PairPullResp> pairPull(String mark, int cursor) => _api.pairPull(mark, cursor);

  @override
  Future<void> pairLeave(String mark) => _api.pairLeave(mark);
}

void main() {
  if (_probe == null) return test('Zu zweit gegen den Testserver', () {}, skip: 'SCHRITT_PROBESERVER fehlt');
  TestWidgetsFlutterBinding.ensureInitialized();
  late Phone mika;
  late Phone kim;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    // sonst antwortet der Testrahmen jedem Aufruf mit 400
    HttpOverrides.global = null;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    final server = _Server();
    mika = Phone(await pairDb(), server);
    kim = Phone(await pairDb(), server);
    mika.store.plugIn();
    await mika.account.login('', '');
  });
  tearDown(() async {
    mika.store.unplug();
    await mika.db.close();
    await kim.db.close();
  });

  Future<void> connect(Iterable<String> ids) async {
    final code = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: false, ids: ids))).code;
    await mika.run();
    expect(mika.together.joined, isFalse);
    await kim.use((t) => t.join(code));
    await mika.run();
    expect(mika.together.joined, isTrue);
    await mika.use((t) => t.confirm());
    await kim.use((t) => t.settleIn(label: 'Familie', sameHome: false, ids: []));
    await mika.run();
  }

  Future<void> both() async {
    for (final phone in [mika, kim, mika]) {
      await phone.run();
      expect(phone.together.trouble, isNull);
    }
  }

  test('verbinden, ändern, abhaken, löschen, beenden', () async {
    final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
    final bread = await mika.write('Brot');
    await mika.write('Tee');
    await connect([milk, bread]);
    expect(await kim.list, unorderedEquals(['Milch 1000 ml', 'Brot']));

    await mika.amount(milk, 2000);
    await kim.amount(await kim.idOf('Milch'), 3000);
    await both();
    expect(await mika.list, unorderedEquals(['Milch 3000 ml', 'Brot', 'Tee']));
    expect(await kim.list, unorderedEquals(['Milch 3000 ml', 'Brot']));

    await kim.db.tickItem(await kim.idOf('Milch'));
    await mika.db.deleteItem(bread);
    await both();
    expect(await mika.list, unorderedEquals(['x Milch 3000 ml', 'Tee']));
    expect(await kim.list, ['x Milch 3000 ml']);

    await kim.use((t) => t.leave());
    await mika.run();
    expect((await mika.ledger.pair())!.state, PairState.ended);
    expect(await mika.list, unorderedEquals(['x Milch 3000 ml', 'Tee']));
  });

  test('ein benutzter oder ersetzter Code gilt nicht mehr', () async {
    final old = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: false, ids: []))).code;
    final code = await mika.use((t) => t.inviteAgain());
    await expectLater(kim.use((t) => t.join(old)), throwsA(isA<InviteInvalid>()));
    await kim.use((t) => t.join(code));
    final third = Phone(await pairDb(), kim.server);
    await expectLater(third.use((t) => t.join(code)), throwsA(isA<InviteInvalid>()));
    await third.db.close();
  });

  test('230 Sachen kommen über mehrere Seiten an', () async {
    final ids = [for (var i = 0; i < 230; i++) await mika.write('Sache $i')];
    await connect(ids);
    await kim.run();
    expect(await kim.list, hasLength(230));
    expect([mika.together.trouble, kim.together.trouble], [null, null]);
  });
}
