import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fake_server.dart';
import 'fakes.dart';

class _Counted extends Together {
  _Counted(AppDb db) : super(db, FakeServer(), FakeSealer());

  var runs = 0;

  Completer<void>? slow;
  Future<void>? _now;

  @override
  Future<void> get idle => _now ?? Future.value();

  @override
  Future<void> run() {
    if (_now case final now?) return now;
    runs++;
    return _now = (slow?.future ?? Future<void>.value()).whenComplete(() => _now = null);
  }
}

void main() {
  late AppDb db;
  late _Counted together;

  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));
  setUp(() async {
    db = await bareDb();
    together = _Counted(db);
  });
  tearDown(() => db.close());

  Future<void> write() => db.putOnList([(name: 'Brot', amount: null, unit: null, kind: GroceryKind.food, line: null)]);

  testWidgets('beim Öffnen einmal, bei offener Liste alle 15 Sekunden, im Hintergrund nicht', (tester) async {
    final pace = PairPace(together);
    unawaited(pace.refresh());
    await tester.pump(const Duration(minutes: 5));
    expect(together.runs, 1);
    pace.watch();
    await tester.pump(const Duration(seconds: 31));
    expect(together.runs, 4);
    pace.leave();
    await tester.pump(const Duration(minutes: 5));
    expect(together.runs, 4);
    unawaited(pace.refresh());
    pace.unwatch();
    await tester.pump(const Duration(minutes: 5));
    expect(together.runs, 5);
    pace.dispose();
  });

  testWidgets('fünf Sekunden nach einer Änderung, mehrere zusammen einmal', (tester) async {
    final pace = PairPace(together);
    await write();
    await tester.pump(const Duration(seconds: 2));
    await db.deleteItem((await db.shoppingList()).first.$1.id);
    await tester.pump(const Duration(seconds: 2));
    expect(together.runs, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(together.runs, 1);
    await tester.pump(const Duration(minutes: 1));
    expect(together.runs, 1);
    pace.dispose();
  });

  testWidgets('was sich während eines Laufs ändert, geht danach noch hinaus', (tester) async {
    final pace = PairPace(together);
    final slow = together.slow = Completer<void>();
    unawaited(pace.refresh());
    await write();
    await tester.pump(const Duration(seconds: 8));
    expect(together.runs, 1);
    together.slow = null;
    slow.complete();
    await tester.pump();
    await tester.pump();
    expect(together.runs, 2);
    await tester.pump(const Duration(minutes: 1));
    expect(together.runs, 2);
    pace.dispose();
  });

  testWidgets('ruht unter der Sperre und beim Einspielen, Entsperren hebt das Einspielen nicht auf', (tester) async {
    final pace = PairPace(together);
    pace.watch();
    pace.held = true;
    unawaited(pace.stop());
    pace.held = false;
    await tester.pump();
    final before = together.runs;
    await write();
    unawaited(pace.refresh());
    await tester.pump(const Duration(minutes: 5));
    expect((together.runs, together.held), (before, true));
    pace.resume();
    await tester.pump();
    expect((together.runs, together.held), (before + 1, false));
    pace.dispose();
  });
}
